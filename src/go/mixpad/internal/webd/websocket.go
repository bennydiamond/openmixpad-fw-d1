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
	"math"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/configd"
	"mixpad/internal/coordinator"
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
}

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
		_ = c.conn.SetReadDeadline(time.Now().Add(90 * time.Second))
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
type wsCommand struct {
	ID               any               `json:"id,omitempty"`
	Cmd              string            `json:"cmd"`                  // e.g. "dimmer", "display", "config.set", "config.reset", "screen", "get_state", "get_sensors", "ping"
	Action           string            `json:"action,omitempty"`     // Dimmer action ("on", "off", "toggle", "brightness", "step", "mode", "curve", "reset_chip")
	State            string            `json:"state,omitempty"`      // "ON" | "OFF" | "TOGGLE"
	Powered          *bool             `json:"powered,omitempty"`    // true | false
	Value            *uint32           `json:"value,omitempty"`          // 0..100
	Brightness       *uint32           `json:"brightness,omitempty"`     // 0..255 (HA) or 0..100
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
}

// handleWebSocket upgrades GET /api/ws to a full-duplex WebSocket connection.
// Server pushes:
//   {"type": "state"|"dimmer"|"button"|"display"|"sensors"|"config"|"fault", "data": ...}
// Client sends commands:
//   {"id": 1, "cmd": "dimmer", "state": "ON", "brightness": 75}
// Server replies:
//   {"id": 1, "type": "result", "ok": true, "result": ...}
func (s *Server) handleWebSocket(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}

	ws, err := upgradeWebSocket(w, r)
	if err != nil {
		return
	}
	defer ws.Close()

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
		sensorTicker := time.NewTicker(5 * time.Second)
		pingTicker := time.NewTicker(30 * time.Second)
		defer sensorTicker.Stop()
		defer pingTicker.Stop()

		for {
			select {
			case <-done:
				return
			case <-r.Context().Done():
				_ = ws.Close()
				return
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
			case <-sensorTicker.C:
				sensors := s.collectSensors()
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
		res, cmdErr := s.executeWSCommand(cmd)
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
	switch strings.ToLower(strings.TrimSpace(cmd.Cmd)) {
	case "ping":
		return map[string]any{"pong": time.Now().UnixMilli()}, nil

	case "get_state", "state":
		return s.collectState(), nil

	case "get_sensors", "sensors":
		return s.collectSensors(), nil

	case "get_info", "info":
		sys := collectSystemMetrics()
		return sys, nil

	case "dimmer":
		if s.conn == nil {
			return nil, errors.New("dbus unavailable")
		}
		obj := s.conn.Object(coordinator.BusName, coordinator.Path)
		if cmd.Action != "" {
			var call *dbus.Call
			switch strings.ToLower(cmd.Action) {
			case "on", "turn_on":
				call = obj.Call(coordinator.Iface+".TurnOn", 0)
			case "off", "turn_off":
				call = obj.Call(coordinator.Iface+".TurnOff", 0)
			case "toggle":
				call = obj.Call(coordinator.Iface+".Toggle", 0)
			case "brightness", "set_brightness":
				val := uint32(0)
				if cmd.Value != nil {
					val = *cmd.Value
				} else if cmd.Brightness != nil {
					val = *cmd.Brightness
				}
				call = obj.Call(coordinator.Iface+".SetBrightness", 0, val)
			case "step", "step_brightness":
				delta := int32(0)
				if cmd.Delta != nil {
					delta = *cmd.Delta
				}
				call = obj.Call(coordinator.Iface+".StepBrightness", 0, delta)
			case "mode", "set_mode":
				call = obj.Call(coordinator.Iface+".SetMode", 0, cmd.Mode)
			case "curve", "set_curve":
				call = obj.Call(coordinator.Iface+".SetCurve", 0, cmd.Curve)
			case "reset_chip":
				call = obj.Call(coordinator.Iface+".ResetChip", 0)
			default:
				return nil, fmt.Errorf("unknown dimmer action %q", cmd.Action)
			}
			if call.Err != nil {
				return nil, call.Err
			}
			return s.fetchDimmerMap(), nil
		}

		// Declarative HA style over WebSocket
		if cmd.Mode != "" {
			if call := obj.Call(coordinator.Iface+".SetMode", 0, cmd.Mode); call.Err != nil {
				return nil, call.Err
			}
		}
		if cmd.Curve != "" {
			if call := obj.Call(coordinator.Iface+".SetCurve", 0, cmd.Curve); call.Err != nil {
				return nil, call.Err
			}
		}
		var targetPct *uint32
		if cmd.Brightness != nil {
			v := *cmd.Brightness
			if v > 100 {
				v = 100
			}
			targetPct = &v
		} else if cmd.Brightness255 != nil {
			v255 := *cmd.Brightness255
			if v255 > 255 {
				v255 = 255
			}
			pct := uint32(math.Round(float64(v255) * 100.0 / 255.0))
			targetPct = &pct
		} else if cmd.Value != nil {
			v := *cmd.Value
			if v > 100 {
				v = 100
			}
			targetPct = &v
		}

		stateUpper := strings.ToUpper(strings.TrimSpace(cmd.State))
		if cmd.Powered != nil {
			if *cmd.Powered {
				stateUpper = "ON"
			} else {
				stateUpper = "OFF"
			}
		}
		switch stateUpper {
		case "OFF":
			if call := obj.Call(coordinator.Iface+".TurnOff", 0); call.Err != nil {
				return nil, call.Err
			}
		case "TOGGLE":
			if call := obj.Call(coordinator.Iface+".Toggle", 0); call.Err != nil {
				return nil, call.Err
			}
		case "ON":
			if targetPct != nil {
				if call := obj.Call(coordinator.Iface+".SetBrightness", 0, *targetPct); call.Err != nil {
					return nil, call.Err
				}
			} else {
				if call := obj.Call(coordinator.Iface+".TurnOn", 0); call.Err != nil {
					return nil, call.Err
				}
			}
		default:
			if targetPct != nil {
				if call := obj.Call(coordinator.Iface+".SetBrightness", 0, *targetPct); call.Err != nil {
					return nil, call.Err
				}
			}
		}
		return s.fetchDimmerMap(), nil

	case "display":
		if s.conn == nil {
			return nil, errors.New("dbus unavailable")
		}
		updates := map[string]string{}
		stateUpper := strings.ToUpper(strings.TrimSpace(cmd.State))
		if cmd.BrightnessPct != nil {
			v := *cmd.BrightnessPct
			if v > 100 {
				v = 100
			}
			updates["brightness"] = strconv.FormatUint(uint64(v), 10)
		} else if cmd.Brightness != nil {
			v := *cmd.Brightness
			var pct uint32
			if v > 100 {
				if v > 255 {
					v = 255
				}
				pct = uint32(math.Round(float64(v) * 100.0 / 255.0))
			} else {
				pct = v
			}
			updates["brightness"] = strconv.FormatUint(uint64(pct), 10)
		} else if stateUpper == "OFF" {
			updates["brightness"] = "0"
		} else if stateUpper == "ON" {
			hw := collectDisplayHardware()
			if curPct, _ := toFloat64(hw["brightness_pct"]); curPct == 0 {
				updates["brightness"] = "80"
			}
		}
		if cmd.AutoBrightness != nil {
			updates["auto_brightness"] = strconv.FormatBool(*cmd.AutoBrightness)
		}
		if cmd.NightModeEnabled != nil {
			updates["night_mode_enabled"] = strconv.FormatBool(*cmd.NightModeEnabled)
		}
		if len(updates) > 0 {
			var ok bool
			obj := s.conn.Object(configd.BusName, configd.Path)
			if err := obj.Call(configd.Iface+".Set", 0, "display", updates).Store(&ok); err != nil {
				return nil, err
			}
		}
		if cmd.Command != "" {
			if _, err := s.sendScreenCommand(cmd.Command); err != nil {
				return nil, err
			}
		}
		return s.collectDisplayEntity(nil), nil

	case "config.set", "config":
		if s.conn == nil {
			return nil, errors.New("dbus unavailable")
		}
		if cmd.Namespace == "" || len(cmd.Settings) == 0 {
			return nil, errors.New("namespace and settings required")
		}
		var ok bool
		obj := s.conn.Object(configd.BusName, configd.Path)
		if err := obj.Call(configd.Iface+".Set", 0, cmd.Namespace, cmd.Settings).Store(&ok); err != nil {
			return nil, err
		}
		vals, _ := configd.FetchNamespaceConn(s.conn, cmd.Namespace)
		return map[string]any{"namespace": cmd.Namespace, "settings": vals}, nil

	case "config.reset":
		if s.conn == nil {
			return nil, errors.New("dbus unavailable")
		}
		if cmd.Namespace == "" {
			return nil, errors.New("namespace required")
		}
		var ok bool
		obj := s.conn.Object(configd.BusName, configd.Path)
		if err := obj.Call(configd.Iface+".ResetNamespace", 0, cmd.Namespace).Store(&ok); err != nil {
			return nil, err
		}
		vals, _ := configd.FetchNamespaceConn(s.conn, cmd.Namespace)
		return map[string]any{"namespace": cmd.Namespace, "settings": vals}, nil

	case "screen":
		if strings.TrimSpace(cmd.Command) == "" {
			return nil, errors.New("command required")
		}
		resp, err := s.sendScreenCommand(cmd.Command)
		if err != nil {
			return nil, err
		}
		return map[string]any{"response": resp}, nil

	default:
		return nil, fmt.Errorf("unknown websocket cmd %q", cmd.Cmd)
	}
}

