// Package webd RFC 6455 WebSocket server implementation (/api/ws) for real-time
// bi-directional Home Assistant integration and web console control.
package webd

import (
	"bufio"
	"crypto/sha1"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"mixpad/internal/device"
)

const (
	wsGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

	wsOpContinuation = 0x0
	wsOpText         = 0x1
	wsOpBinary       = 0x2
	wsOpClose        = 0x8
	wsOpPing         = 0x9
	wsOpPong         = 0xA

	maxWSFramePayload = 64 * 1024
)

// wsConn represents an upgraded RFC 6455 WebSocket connection.
type wsConn struct {
	conn net.Conn
	rw   *bufio.ReadWriter
	wmu  sync.Mutex

	// readTimeout is how long a read waits for the peer; zero means wsDefaultReadTimeout. A Home Assistant
	// connection gets a shorter one (haReadTimeout) once it has said hello.
	readTimeout time.Duration
	haAuthed    atomic.Bool // the reader sets it, the writer reads it when the sessions end
}

// wsDefaultReadTimeout is how long a connection may be silent before the device drops it (the web console reconnects).
const wsDefaultReadTimeout = 90 * time.Second

func upgradeWebSocket(w http.ResponseWriter, r *http.Request) (*wsConn, error) {
	if !headerContainsToken(r.Header, "Connection", "upgrade") ||
		!headerContainsToken(r.Header, "Upgrade", "websocket") {
		http.Error(w, "websocket upgrade required", http.StatusUpgradeRequired)
		return nil, errors.New("not a websocket upgrade request")
	}
	key := strings.TrimSpace(r.Header.Get("Sec-WebSocket-Key"))
	if key == "" {
		http.Error(w, "missing Sec-WebSocket-Key", http.StatusBadRequest)
		return nil, errors.New("missing Sec-WebSocket-Key")
	}

	hj, ok := w.(http.Hijacker)
	if !ok {
		http.Error(w, "hijacking unsupported", http.StatusInternalServerError)
		return nil, errors.New("hijacking unsupported")
	}

	sum := sha1.Sum([]byte(key + wsGUID))
	accept := base64.StdEncoding.EncodeToString(sum[:])

	netConn, brw, err := hj.Hijack()
	if err != nil {
		return nil, err
	}

	resp := "HTTP/1.1 101 Switching Protocols\r\n" +
		"Upgrade: websocket\r\n" +
		"Connection: Upgrade\r\n" +
		"Sec-WebSocket-Accept: " + accept + "\r\n\r\n"
	if _, err := brw.WriteString(resp); err != nil {
		_ = netConn.Close()
		return nil, err
	}
	if err := brw.Flush(); err != nil {
		_ = netConn.Close()
		return nil, err
	}

	return &wsConn{conn: netConn, rw: brw}, nil
}

func headerContainsToken(h http.Header, key, token string) bool {
	for _, v := range h.Values(key) {
		for _, part := range strings.Split(v, ",") {
			if strings.EqualFold(strings.TrimSpace(part), token) {
				return true
			}
		}
	}
	return false
}

func (c *wsConn) Close() error {
	return c.conn.Close()
}

func (c *wsConn) writeFrame(opcode byte, payload []byte) error {
	c.wmu.Lock()
	defer c.wmu.Unlock()

	_ = c.conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
	var hdr [10]byte
	hdr[0] = 0x80 | (opcode & 0x0F) // FIN=1
	n := len(payload)
	hdrLen := 2
	switch {
	case n < 126:
		hdr[1] = byte(n)
	case n <= 65535:
		hdr[1] = 126
		binary.BigEndian.PutUint16(hdr[2:4], uint16(n))
		hdrLen = 4
	default:
		hdr[1] = 127
		binary.BigEndian.PutUint64(hdr[2:10], uint64(n))
		hdrLen = 10
	}

	if _, err := c.rw.Write(hdr[:hdrLen]); err != nil {
		return err
	}
	if n > 0 {
		if _, err := c.rw.Write(payload); err != nil {
			return err
		}
	}
	return c.rw.Flush()
}

func (c *wsConn) writeJSON(v any) error {
	b, err := json.Marshal(v)
	if err != nil {
		return err
	}
	return c.writeFrame(wsOpText, b)
}

func (c *wsConn) readMessage() (byte, []byte, error) {
	var msgBuf []byte
	var msgOp byte

	for {
		timeout := c.readTimeout
		if timeout == 0 {
			timeout = wsDefaultReadTimeout
		}
		_ = c.conn.SetReadDeadline(time.Now().Add(timeout))
		var b2 [2]byte
		if _, err := io.ReadFull(c.rw, b2[:]); err != nil {
			return 0, nil, err
		}
		fin := (b2[0] & 0x80) != 0
		opcode := b2[0] & 0x0F
		masked := (b2[1] & 0x80) != 0
		length := uint64(b2[1] & 0x7F)

		switch length {
		case 126:
			var ext [2]byte
			if _, err := io.ReadFull(c.rw, ext[:]); err != nil {
				return 0, nil, err
			}
			length = uint64(binary.BigEndian.Uint16(ext[:]))
		case 127:
			var ext [8]byte
			if _, err := io.ReadFull(c.rw, ext[:]); err != nil {
				return 0, nil, err
			}
			length = binary.BigEndian.Uint64(ext[:])
		}

		if length > maxWSFramePayload || uint64(len(msgBuf))+length > maxWSFramePayload {
			return 0, nil, errors.New("websocket frame too large")
		}

		var maskKey [4]byte
		if masked {
			if _, err := io.ReadFull(c.rw, maskKey[:]); err != nil {
				return 0, nil, err
			}
		}

		payload := make([]byte, length)
		if length > 0 {
			if _, err := io.ReadFull(c.rw, payload); err != nil {
				return 0, nil, err
			}
			if masked {
				for i := range payload {
					payload[i] ^= maskKey[i&3]
				}
			}
		}

		switch opcode {
		case wsOpClose:
			_ = c.writeFrame(wsOpClose, nil)
			return wsOpClose, nil, io.EOF
		case wsOpPing:
			_ = c.writeFrame(wsOpPong, payload)
			continue
		case wsOpPong:
			continue
		case wsOpText, wsOpBinary:
			msgOp = opcode
			msgBuf = append(msgBuf[:0], payload...)
			if fin {
				return msgOp, msgBuf, nil
			}
		case wsOpContinuation:
			msgBuf = append(msgBuf, payload...)
			if fin {
				return msgOp, msgBuf, nil
			}
		default:
			return 0, nil, fmt.Errorf("unsupported websocket opcode %d", opcode)
		}
	}
}

// wsCommand represents an incoming JSON RPC command over /api/ws.
type haNotifyAction struct {
	ID       string `json:"id"`
	Title    string `json:"title"`
	EntityID string `json:"entity_id,omitempty"`
}

type wsCommand struct {
	ID               any               `json:"id,omitempty"`
	Cmd              string            `json:"cmd"`                      // e.g. "dimmer", "display", "config.set", "config.reset", "screen", "get_state", "get_sensors", "ping"
	Action           string            `json:"action,omitempty"`         // Dimmer action ("on", "off", "toggle", "brightness", "step", "mode", "curve", "reset_chip")
	State            string            `json:"state,omitempty"`          // "ON" | "OFF" | "TOGGLE"
	Powered          *bool             `json:"powered,omitempty"`        // true | false
	Value            *uint32           `json:"value,omitempty"`          // 0..100
	Brightness       *uint32           `json:"brightness,omitempty"`     // 0..255, same as brightness_255
	BrightnessPct    *uint32           `json:"brightness_pct,omitempty"` // 0..100
	Brightness255    *uint32           `json:"brightness_255,omitempty"`
	Delta            *int32            `json:"delta,omitempty"`
	Mode             string            `json:"mode,omitempty"`
	Curve            string            `json:"curve,omitempty"`
	Namespace        string            `json:"namespace,omitempty"`
	Settings         map[string]string `json:"settings,omitempty"`
	Command          string            `json:"command,omitempty"` // Screen orchestrator command
	AutoBrightness   *bool             `json:"auto_brightness,omitempty"`
	NightModeEnabled *bool             `json:"night_mode_enabled,omitempty"`
	InstanceID       string            `json:"instance_id,omitempty"`     // ha.hello, ha.associate: the Home Assistant instance
	InstanceName     string            `json:"instance_name,omitempty"`   // ha.associate
	HAPort           int               `json:"ha_port,omitempty"`         // ha.hello: where Home Assistant serves its web pages
	HASSL            bool              `json:"ha_ssl,omitempty"`          // ha.hello: whether that is https
	Entities         []HAEntityInfo    `json:"entities,omitempty"`        // ha.entities, ha.entity_states
	Locale           *HALocale         `json:"locale,omitempty"`          // ha.locale: the instance's language, country, time zone
	EntityID         string            `json:"entity_id,omitempty"`       // ha.stream: the camera
	StreamURL        string            `json:"url,omitempty"`             // ha.stream: where its stream can be played from
	StreamError      string            `json:"error,omitempty"`           // ha.stream / ha.action_result: error message
	ReqID            string            `json:"req_id,omitempty"`          // ha.action_result: correlation id
	OK               bool              `json:"ok,omitempty"`              // ha.action_result: whether action succeeded
	Tag              string            `json:"tag,omitempty"`             // ha.notify / ha.notify_clear: replacement/clear tag
	Title            string            `json:"title,omitempty"`           // ha.notify: notification title
	Message          string            `json:"message,omitempty"`         // ha.notify: notification body
	Severity         string            `json:"severity,omitempty"`        // ha.notify: critical | normal | background | silent
	Color            string            `json:"color,omitempty"`           // ha.notify: optional #RRGGBB accent color
	TTL              *int              `json:"ttl,omitempty"`             // ha.notify: auto-expiry seconds
	Actions          []haNotifyAction  `json:"actions,omitempty"`         // ha.notify: optional custom action buttons
	Sound            string            `json:"sound,omitempty"`           // ha.notify: optional chime/sound name, path, or URL
	Volume           *int              `json:"volume,omitempty"`          // ha.notify: optional chime volume (0..100)
	WakeScreen       *bool             `json:"wake_screen,omitempty"`     // ha.notify: wake LCD on arrival
	KeepAwake        *bool             `json:"keep_awake,omitempty"`      // ha.notify: keep LCD awake while in foreground
	Sticky           *bool             `json:"sticky,omitempty"`          // ha.notify: cannot be dismissed on device; requires clear_notification
	HoldToConfirm    *bool             `json:"hold_to_confirm,omitempty"` // ha.notify: require press-and-hold on Dismiss
	Image            string            `json:"image,omitempty"`           // ha.notify: optional HA image path / snapshot URL
	VolumeLevel      *float64          `json:"volume_level,omitempty"`
	IsVolumeMuted    *bool             `json:"is_volume_muted,omitempty"`
	MediaContentID   string            `json:"media_content_id,omitempty"`
	MediaContentType string            `json:"media_content_type,omitempty"`
	MediaEntityID    string            `json:"media_entity_id,omitempty"`
	MediaTitle       string            `json:"media_title,omitempty"`
	MediaArtist      string            `json:"media_artist,omitempty"`
	MediaAlbumName   string            `json:"media_album_name,omitempty"`
	Shuffle          *bool             `json:"shuffle,omitempty"`
	Repeat           string            `json:"repeat,omitempty"`
	Page             *uint32           `json:"page,omitempty"`
}

// handleWebSocket upgrades GET /api/ws to a full-duplex WebSocket connection.
// Server pushes:
//
//	{"type": "state"|"dimmer"|"button"|"display"|"sensors"|"config"|"fault", "data": ...}
//
// Client sends commands:
//
//	{"id": 1, "cmd": "dimmer", "state": "ON", "brightness": 75}
//
// Server replies:
//
//	{"id": 1, "type": "result", "ok": true, "result": ...}
func (s *Server) handleWebSocket(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}

	ws, err := upgradeWebSocket(w, r)
	if err != nil {
		return
	}
	ws.haAuthed.Store(s.hasValidHAToken(r))
	var ended <-chan struct{}
	if !isLoopbackRequest(r) {
		ended = s.sessionsEndedChan()
	}
	defer ws.Close()
	defer func() {
		if s.ha.drop(ws) {
			s.broadcastHA() // the integration is gone: the console's pill turns red
		}
	}()

	ch := make(chan sseEvent, 32)
	s.mu.Lock()
	s.clients[ch] = struct{}{}
	s.mu.Unlock()
	s.sseActive.Add(1)
	defer func() {
		s.sseActive.Add(-1)
		s.mu.Lock()
		delete(s.clients, ch)
		s.mu.Unlock()
	}()

	// Send initial full state snapshot on connect
	_ = ws.writeJSON(map[string]any{
		"type": "state",
		"data": s.collectState(),
	})

	done := make(chan struct{})

	// Writer goroutine: pushes D-Bus events, periodic sensor updates, and WebSocket pings
	go func() {
		sensorFrames, unsubscribe := s.subscribeSensors()
		pingTicker := time.NewTicker(30 * time.Second)
		defer unsubscribe()
		defer pingTicker.Stop()

		for {
			select {
			case <-done:
				return
			case <-r.Context().Done():
				_ = ws.Close()
				return
			case <-ended:
				if !ws.haAuthed.Load() {
					_ = ws.Close()
					return
				}
				ended = nil
			case ev := <-ch:
				var parsed any
				if err := json.Unmarshal(ev.Data, &parsed); err == nil {
					if err := ws.writeJSON(map[string]any{
						"type": ev.Event,
						"data": parsed,
					}); err != nil {
						_ = ws.Close()
						return
					}
				}
			case sensors := <-sensorFrames:
				if err := ws.writeJSON(map[string]any{
					"type": "sensors",
					"data": sensors,
				}); err != nil {
					_ = ws.Close()
					return
				}
			case <-pingTicker.C:
				if err := ws.writeFrame(wsOpPing, []byte("hb")); err != nil {
					_ = ws.Close()
					return
				}
			}
		}
	}()

	// Reader loop: processes incoming RPC commands from Home Assistant or Web UI
	for {
		// A Home Assistant connection must keep talking (the integration pings every 5 s); silence means its host
		// went away without closing the connection. A browser's connection keeps the longer default.
		if s.ha.isHA(ws) {
			ws.readTimeout = haReadTimeout
		}
		_, payload, err := ws.readMessage()
		if err != nil {
			close(done)
			return
		}
		var cmd wsCommand
		if err := json.Unmarshal(payload, &cmd); err != nil {
			_ = ws.writeJSON(map[string]any{
				"type":  "result",
				"ok":    false,
				"error": "invalid JSON command",
			})
			continue
		}
		var (
			res    any
			cmdErr error
		)
		if strings.HasPrefix(cmd.Cmd, "ha.") {
			res, cmdErr = s.handleHACommand(ws, cmd)
		} else if cmd.Cmd == "media" {
			res, cmdErr = s.executeMediaCommand(cmd)
		} else {
			res, cmdErr = s.executeWSCommand(cmd)
		}
		reply := map[string]any{
			"type": "result",
			"ok":   cmdErr == nil,
		}
		if cmd.ID != nil {
			reply["id"] = cmd.ID
		}
		if cmdErr != nil {
			reply["error"] = cmdErr.Error()
		} else if res != nil {
			reply["result"] = res
		}
		if err := ws.writeJSON(reply); err != nil {
			close(done)
			return
		}
	}
}

func (s *Server) executeWSCommand(cmd wsCommand) (any, error) {
	if s.dev == nil {
		return nil, errors.New("device unavailable")
	}
	if err := checkConfigWrite(cmd.Namespace, cmd.Settings); err != nil {
		return nil, err
	}
	devCmd := device.WSCommand{
		ID:               cmd.ID,
		Cmd:              cmd.Cmd,
		Action:           cmd.Action,
		State:            cmd.State,
		Powered:          cmd.Powered,
		Value:            cmd.Value,
		Brightness:       cmd.Brightness,
		BrightnessPct:    cmd.BrightnessPct,
		Brightness255:    cmd.Brightness255,
		Delta:            cmd.Delta,
		Mode:             cmd.Mode,
		Curve:            cmd.Curve,
		Namespace:        cmd.Namespace,
		Settings:         cmd.Settings,
		Command:          cmd.Command,
		AutoBrightness:   cmd.AutoBrightness,
		NightModeEnabled: cmd.NightModeEnabled,
		Page:             cmd.Page,
	}
	res, err := s.dev.ExecuteWSCommand(devCmd)
	switch v := res.(type) {
	case map[string]string: // config.set, config.reset: the namespace's settings
		res = sanitizeNamespace(cmd.Namespace, v)
	case map[string]any: // get_state
		res = sanitizeState(v)
	}
	return res, err
}
