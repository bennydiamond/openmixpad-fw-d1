package webd

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"sync"
	"time"

	"mixpad/internal/device"
)

// A device is associated with at most one Home Assistant instance. The integration enrols it (ha.associate), which
// stores the instance's id and name in the ha_link config namespace; the association ends when the device is removed
// from Home Assistant (the integration tells the device), or when the user removes it in the web console. The
// integration identifies its connection with ha.hello, so the device knows whether the instance it is associated
// with is connected right now.
var (
	// A Home Assistant connection that says nothing for this long is dead (the integration pings every 5 s, and the
	// browser's own connection is not subject to this): this is what turns the console's pill red when Home
	// Assistant's host goes away without closing the connection.
	haReadTimeout = 20 * time.Second
	// How long the console waits for Home Assistant to confirm that it has removed the device.
	haDissociateWait = 8 * time.Second
)

// haTracker remembers which WebSocket connections are a Home Assistant integration, and the instance id each gave.
type haTracker struct {
	mu    sync.Mutex
	conns map[*wsConn]string
}

// set records that c is the integration of instance id.
func (t *haTracker) set(c *wsConn, id string) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.conns == nil {
		t.conns = make(map[*wsConn]string)
	}
	t.conns[c] = id
}

// drop forgets c and says whether it was a Home Assistant connection.
func (t *haTracker) drop(c *wsConn) bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	_, had := t.conns[c]
	delete(t.conns, c)
	return had
}

func (t *haTracker) isHA(c *wsConn) bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	_, ok := t.conns[c]
	return ok
}

// connectionsOf are the open connections of the integration of instance id.
func (t *haTracker) connectionsOf(id string) []*wsConn {
	t.mu.Lock()
	defer t.mu.Unlock()
	var out []*wsConn
	for c, cid := range t.conns {
		if id != "" && cid == id {
			out = append(out, c)
		}
	}
	return out
}

// haLink is the instance the device is associated with ("" when it is not).
func (s *Server) haLink() (id, name string) {
	if s.dev == nil {
		return "", ""
	}
	vals, _ := s.dev.GetConfigNamespace("ha_link")
	return strings.TrimSpace(vals["instance_id"]), vals["instance_name"]
}

// haStatus is what the console's pill shows: not associated (grey), associated and connected (green), or
// associated but not connected (red).
func (s *Server) haStatus() map[string]any {
	id, name := s.haLink()
	var dimCfg map[string]string
	if s.dev != nil {
		dimCfg, _ = s.dev.GetConfigNamespace("dimmer")
	}
	icon, iconSource := device.DimmerIconInfo(dimCfg)
	return map[string]any{
		"associated":        id != "",
		"instance_id":       id,
		"instance_name":     name,
		"connected":         id != "" && len(s.ha.connectionsOf(id)) > 0,
		"light_icon":        icon,
		"light_icon_source": iconSource,
	}
}

func (s *Server) broadcastHA() { s.broadcast("ha", s.haStatus()) }

func (s *Server) haClear() error {
	if err := s.dev.SetConfigNamespace("ha_link", map[string]string{"instance_id": "", "instance_name": ""}); err != nil {
		return err
	}
	s.broadcastHA()
	return nil
}

// handleHACommand runs the ha.* WebSocket commands, which need the connection they came in on.
func (s *Server) handleHACommand(ws *wsConn, cmd wsCommand) (any, error) {
	if s.dev == nil {
		return nil, errors.New("device unavailable")
	}
	switch cmd.Cmd {
	case "ha.hello":
		// The integration says which Home Assistant instance it is. This is what makes the connection count as
		// connected once the device is associated with that instance.
		id := strings.TrimSpace(cmd.InstanceID)
		if id == "" {
			return nil, errors.New("ha.hello needs an instance_id")
		}
		s.ha.set(ws, id)
		s.broadcastHA()
		return s.haStatus(), nil

	case "ha.associate":
		id, name := strings.TrimSpace(cmd.InstanceID), cmd.InstanceName
		if id == "" {
			return nil, errors.New("ha.associate needs an instance_id")
		}
		cur, curName := s.haLink()
		if cur != "" && cur != id {
			who := curName
			if who == "" {
				who = cur
			}
			return nil, fmt.Errorf("this device is associated with another Home Assistant (%s)", who)
		}
		if cur != id || curName != name {
			if err := s.dev.SetConfigNamespace("ha_link", map[string]string{"instance_id": id, "instance_name": name}); err != nil {
				return nil, err
			}
		}
		s.ha.set(ws, id)
		s.broadcastHA()
		return s.haStatus(), nil

	case "ha.status":
		return s.haStatus(), nil
	}
	return nil, fmt.Errorf("unknown command %q", cmd.Cmd)
}

// GET /api/ha: the association and whether Home Assistant is connected.
func (s *Server) handleHA(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	writeJSON(w, http.StatusOK, s.haStatus())
}

// POST /api/ha/dissociate removes the association.
//
//   - {"instance_id": "..."}: Home Assistant says it has let go of this device (it was removed there). Cleared if the id
//     is the one the device is associated with.
//   - {}: the user, in the web console. Home Assistant still considers the device its own, so the removal is carried
//     out there: the integration is asked to delete the device from Home Assistant, which tells the device back. If
//     Home Assistant is not connected it cannot be asked, and the removal is disregarded (409, needs_confirm) unless
//     the user insists ({"force": true}); then it is cleared here, and Home Assistant, if it still has the device,
//     associates it again when it reconnects.
func (s *Server) handleHADissociate(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST, OPTIONS")
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	if s.dev == nil {
		writeError(w, http.StatusServiceUnavailable, "device engine unavailable")
		return
	}
	var req struct {
		InstanceID string `json:"instance_id"`
		Force      bool   `json:"force"`
	}
	if r.Body != nil {
		_ = json.NewDecoder(r.Body).Decode(&req) // an empty body is the user's plain request
	}
	id, name := s.haLink()
	if id == "" {
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "associated": false})
		return
	}

	if req.InstanceID != "" { // Home Assistant says it has removed the device
		if req.InstanceID != id {
			writeError(w, http.StatusConflict, "this device is associated with a different Home Assistant")
			return
		}
		if err := s.haClear(); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "via": "home_assistant"})
		return
	}

	if conns := s.ha.connectionsOf(id); len(conns) > 0 {
		for _, c := range conns {
			_ = c.writeJSON(map[string]any{"type": "ha_dissociate", "data": map[string]any{}})
		}
		deadline := time.Now().Add(haDissociateWait)
		for time.Now().Before(deadline) {
			if cur, _ := s.haLink(); cur != id {
				writeJSON(w, http.StatusOK, map[string]any{"ok": true, "via": "home_assistant"})
				return
			}
			time.Sleep(100 * time.Millisecond)
		}
		writeError(w, http.StatusGatewayTimeout, "Home Assistant did not confirm the removal: try again, or remove the device in Home Assistant")
		return
	}

	if !req.Force {
		writeJSON(w, http.StatusConflict, map[string]any{
			"error": fmt.Sprintf("Home Assistant (%s) is not connected, so it cannot be told to remove this device; "+
				"the association is kept", orID(name, id)),
			"needs_confirm": true,
		})
		return
	}
	if err := s.haClear(); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "via": "local"})
}

// POST /api/ha/request_icon asks the connected Home Assistant instance to re-push the light's icon.
func (s *Server) handleHARequestIcon(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST, OPTIONS")
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	if s.dev == nil {
		writeError(w, http.StatusServiceUnavailable, "device engine unavailable")
		return
	}
	id, _ := s.haLink()
	if id == "" {
		writeError(w, http.StatusConflict, "device is not associated with Home Assistant")
		return
	}
	conns := s.ha.connectionsOf(id)
	if len(conns) == 0 {
		writeError(w, http.StatusConflict, "Home Assistant is not connected")
		return
	}
	for _, c := range conns {
		_ = c.writeJSON(map[string]any{"type": "ha_request_icon", "data": map[string]any{}})
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func orID(name, id string) string {
	if name != "" {
		return name
	}
	return id
}
