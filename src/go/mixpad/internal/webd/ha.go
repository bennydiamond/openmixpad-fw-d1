package webd

import (
	"context"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"sort"
	"strings"
	"sync"
	"time"

	"mixpad/internal/device"
)

// HAEntityInfo mirrors a Home Assistant entity snapshot pushed by the openmixpad integration.
type HAEntityInfo struct {
	EntityID    string         `json:"entity_id"`
	Name        string         `json:"name,omitempty"`
	State       string         `json:"state"`
	Unit        string         `json:"unit,omitempty"`
	DeviceClass string         `json:"device_class,omitempty"`
	StateClass  string         `json:"state_class,omitempty"`
	Icon        string         `json:"icon,omitempty"`
	IconSVG     string         `json:"icon_svg,omitempty"`
	Attributes  map[string]any `json:"attributes,omitempty"`
	LastChanged string         `json:"last_changed,omitempty"`
	// Labels are Home Assistant's own words for the entity's state and the attributes whose value is a word (`state`,
	// `hvac_action`, `action`), in the language the device asked for. The integration leaves a key out when it has no word,
	// and sends none at all for English: the cards then draw their built-in text. The state itself stays the raw key.
	Labels          map[string]string `json:"labels,omitempty"`
	ReadonlyAllowed *bool             `json:"readonly_allowed,omitempty"`
	Controllable    bool              `json:"controllable,omitempty"`
	Capabilities    []string          `json:"capabilities,omitempty"`
}

// HALocale is what the integration tells the device about the instance it belongs to (the ha.locale command): the
// language the device follows by default, and the country, time zone and unit names.
type HALocale struct {
	Language        string `json:"language"`
	Country         string `json:"country,omitempty"`
	TimeZone        string `json:"time_zone,omitempty"`
	TemperatureUnit string `json:"temperature_unit,omitempty"`
	LengthUnit      string `json:"length_unit,omitempty"`
}

// A device is associated with at most one Home Assistant instance. The integration enrols it (ha.associate), which
// stores the instance's id and name in the ha_link config namespace; the association ends when the device is removed
// from Home Assistant (the integration tells the device), or when the user removes it in the web console. The
// integration identifies its connection with ha.hello, so the device knows whether the instance it is associated
// with is connected right now.
var (
	// A Home Assistant connection that says nothing for this long is dead (the integration pings every 5 s, and the
	// browser's own connection is not subject to this): this is what turns the console's pill red when Home
	// Assistant's host goes away without closing the connection.
	haReadTimeout = 12 * time.Second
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

func (t *haTracker) hasConnections() bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	return len(t.conns) > 0
}

func (t *haTracker) dropAll() []*wsConn {
	t.mu.Lock()
	defer t.mu.Unlock()
	if len(t.conns) == 0 {
		return nil
	}
	out := make([]*wsConn, 0, len(t.conns))
	for c := range t.conns {
		out = append(out, c)
	}
	clear(t.conns)
	return out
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
	st := map[string]any{
		"associated":        id != "",
		"instance_id":       id,
		"instance_name":     name,
		"connected":         id != "" && len(s.ha.connectionsOf(id)) > 0,
		"light_icon":        icon,
		"light_icon_source": iconSource,
	}
	if loc, ok := s.haLocaleSnapshot(); ok {
		st["locale"] = loc
	}
	return st
}

// haLocaleSnapshot is the instance's locale as last reported by the integration (false when it has not reported one).
func (s *Server) haLocaleSnapshot() (HALocale, bool) {
	s.haLocaleMu.RLock()
	defer s.haLocaleMu.RUnlock()
	return s.haLocale, s.haLocale.Language != ""
}

func (s *Server) broadcastHA() {
	st := s.haStatus()
	if s.dev != nil {
		assoc, _ := st["associated"].(bool)
		conn, _ := st["connected"].(bool)
		s.dev.SetHAStatus(assoc, conn)
	}
	s.broadcast("ha", st)
}

func (s *Server) haToken() string {
	if s.dev == nil {
		return ""
	}
	vals, _ := s.dev.GetConfigNamespace("ha_link")
	return strings.TrimSpace(vals["ha_token"])
}

func (s *Server) hasValidHAToken(r *http.Request) bool {
	tok := s.haToken()
	if tok == "" {
		return false
	}
	auth := strings.TrimSpace(r.Header.Get("Authorization"))
	const prefix = "Bearer "
	if len(auth) <= len(prefix) || !strings.EqualFold(auth[:len(prefix)], prefix) {
		return false
	}
	presented := strings.TrimSpace(auth[len(prefix):])
	return subtle.ConstantTimeCompare([]byte(presented), []byte(tok)) == 1
}

func (s *Server) haClear() error {
	if err := s.dev.SetConfigNamespace("ha_link", map[string]string{"instance_id": "", "instance_name": "", "ha_token": "", "instance_language": ""}); err != nil {
		return err
	}
	s.stripHAWidgetsFromUI()
	s.replaceHAEntities(nil)
	s.broadcastHA()
	return nil
}

// stripHAWidgetsFromUI removes every widget slot referencing a Home Assistant entity_id from
// ui.main_page and ui.pages when the device is dissociated from Home Assistant.
func (s *Server) stripHAWidgetsFromUI() {
	if s.dev == nil {
		return
	}
	uiCfg, ok := s.dev.GetConfigNamespace("ui")
	if !ok {
		return
	}
	updates := map[string]string{}
	if mpRaw := strings.TrimSpace(uiCfg["main_page"]); mpRaw != "" {
		var mp map[string]any
		if json.Unmarshal([]byte(mpRaw), &mp) == nil && mp != nil {
			if filterNonHASlots(mp) {
				if b, err := json.Marshal(mp); err == nil {
					updates["main_page"] = string(b)
				}
			}
		}
	}
	if pagesRaw := strings.TrimSpace(uiCfg["pages"]); pagesRaw != "" {
		var pages []map[string]any
		if json.Unmarshal([]byte(pagesRaw), &pages) == nil {
			changed := false
			for _, page := range pages {
				if filterNonHASlots(page) {
					changed = true
				}
			}
			if changed {
				if b, err := json.Marshal(pages); err == nil {
					updates["pages"] = string(b)
				}
			}
		}
	}
	if len(updates) > 0 {
		_ = s.dev.SetConfigNamespace("ui", updates)
		s.invalidateUIReferencedEntities()
	}
}

func filterNonHASlots(page map[string]any) bool {
	rawSlots, ok := page["slots"].([]any)
	if !ok {
		return false
	}
	kept := make([]any, 0, len(rawSlots))
	changed := false
	for _, item := range rawSlots {
		slot, ok := item.(map[string]any)
		if !ok {
			kept = append(kept, item)
			continue
		}
		eid, _ := slot["entity_id"].(string)
		wt, _ := slot["widget_type"].(string)
		trimmedEID := strings.TrimSpace(eid)
		if wt == "local_control" || wt == "local_sensor" || strings.HasPrefix(trimmedEID, "openmixpad.") {
			kept = append(kept, item)
			continue
		}
		if trimmedEID != "" || wt == "ha_control" {
			changed = true
			continue
		}
		kept = append(kept, item)
	}
	if changed {
		page["slots"] = kept
	}
	return changed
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
		if s.haToken() != "" && !ws.haAuthed.Load() {
			return nil, errors.New("unauthorized Home Assistant token")
		}
		s.ha.set(ws, id)
		if ws.conn != nil {
			s.picBase.set(ws.conn.RemoteAddr(), cmd.HAPort, cmd.HASSL)
		}
		s.broadcastHA()
		s.forwardSubscribedEntitiesToUI() // relative picture addresses can be resolved now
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
		tok := s.haToken()
		if cur == id && tok != "" && !ws.haAuthed.Load() {
			return nil, errors.New("unauthorized Home Assistant token")
		}
		generated := ""
		if tok == "" {
			var err error
			tok, err = GenerateRandomHex(32)
			if err != nil {
				return nil, err
			}
			generated = tok
		}
		if cur != id || curName != name || generated != "" {
			if err := s.dev.SetConfigNamespace("ha_link", map[string]string{
				"instance_id":   id,
				"instance_name": name,
				"ha_token":      tok,
			}); err != nil {
				return nil, err
			}
		}
		ws.haAuthed.Store(true)
		s.ha.set(ws, id)
		s.broadcastHA()
		st := s.haStatus()
		if generated != "" {
			st["ha_token"] = generated
		}
		return st, nil

	case "ha.status":
		return s.haStatus(), nil

	case "ha.entities":
		if s.haToken() != "" && !ws.haAuthed.Load() {
			return nil, errors.New("unauthorized Home Assistant token")
		}
		s.replaceHAEntities(cmd.Entities)
		return map[string]any{"count": len(cmd.Entities)}, nil

	case "ha.entity_states":
		if s.haToken() != "" && !ws.haAuthed.Load() {
			return nil, errors.New("unauthorized Home Assistant token")
		}
		s.mergeHAEntities(cmd.Entities)
		return map[string]any{"count": len(cmd.Entities)}, nil

	case "ha.locale":
		if s.haToken() != "" && !ws.haAuthed.Load() {
			return nil, errors.New("unauthorized Home Assistant token")
		}
		if cmd.Locale == nil || strings.TrimSpace(cmd.Locale.Language) == "" {
			return nil, errors.New("locale needs a language")
		}
		loc := *cmd.Locale
		loc.Language = strings.TrimSpace(loc.Language)
		s.haLocaleMu.Lock()
		s.haLocale = loc
		s.haLocaleMu.Unlock()
		s.rememberInstanceLanguage(loc.Language)
		s.broadcastHA()
		return map[string]any{"language": loc.Language}, nil

	case "ha.stream":
		if s.haToken() != "" && !ws.haAuthed.Load() {
			return nil, errors.New("unauthorized Home Assistant token")
		}
		return s.playCameraStream(cmd.EntityID, cmd.StreamURL, cmd.StreamError)

	case "ha.action_result":
		if s.haToken() != "" && !ws.haAuthed.Load() {
			return nil, errors.New("unauthorized Home Assistant token")
		}
		if s.dev != nil {
			s.dev.SendHAActionResult(cmd.ReqID, cmd.OK, cmd.StreamError)
		}
		return map[string]any{"ok": true}, nil

	case "ha.notify":
		if s.haToken() != "" && !ws.haAuthed.Load() {
			return nil, errors.New("unauthorized Home Assistant token")
		}
		msg := strings.TrimSpace(cmd.Message)
		if msg == "" {
			return nil, errors.New("ha.notify requires a non-empty message")
		}
		sev := strings.ToLower(strings.TrimSpace(cmd.Severity))
		if sev != "critical" && sev != "normal" && sev != "background" && sev != "silent" {
			sev = "normal"
		}
		notifyMap := map[string]any{
			"title":    strings.TrimSpace(cmd.Title),
			"message":  msg,
			"severity": sev,
		}
		if tag := strings.TrimSpace(cmd.Tag); tag != "" {
			notifyMap["tag"] = tag
		}
		if cmd.TTL != nil && *cmd.TTL > 0 {
			notifyMap["ttl"] = *cmd.TTL
		}
		if color := strings.TrimSpace(cmd.Color); color != "" {
			notifyMap["color"] = color
		}
		if len(cmd.Actions) > 0 {
			var actions []haNotifyAction
			for _, a := range cmd.Actions {
				id := strings.TrimSpace(a.ID)
				title := strings.TrimSpace(a.Title)
				if id != "" && title != "" {
					actions = append(actions, haNotifyAction{
						ID:       id,
						Title:    title,
						EntityID: strings.TrimSpace(a.EntityID),
					})
				}
			}
			if len(actions) > 0 {
				notifyMap["actions"] = actions
			}
		}
		if sound := strings.TrimSpace(cmd.Sound); sound != "" {
			notifyMap["sound"] = sound
		}
		if cmd.Volume != nil && *cmd.Volume >= 0 && *cmd.Volume <= 100 {
			notifyMap["volume"] = *cmd.Volume
		}
		if cmd.WakeScreen != nil && *cmd.WakeScreen {
			notifyMap["wake_screen"] = true
		}
		if cmd.KeepAwake != nil && *cmd.KeepAwake {
			notifyMap["keep_awake"] = true
		}
		if cmd.Sticky != nil && *cmd.Sticky {
			notifyMap["sticky"] = true
		}
		if cmd.HoldToConfirm != nil && *cmd.HoldToConfirm {
			notifyMap["hold_to_confirm"] = true
		}
		if img := strings.TrimSpace(cmd.Image); img != "" {
			fetchCtx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
			if path := s.fetchNotifyPicture(fetchCtx, img); path != "" {
				notifyMap["image_file"] = path
			}
			cancel()
		}
		payload, err := json.Marshal(notifyMap)
		if err != nil {
			return nil, err
		}
		if s.dev != nil {
			s.dev.SendHANotify(string(payload))
		}
		return map[string]any{"ok": true}, nil
	case "ha.notify_clear":
		if s.dev != nil {
			s.dev.SendHANotifyClear(strings.TrimSpace(cmd.Tag))
		}
		return map[string]any{"ok": true}, nil
	}
	return nil, fmt.Errorf("unknown command %q", cmd.Cmd)
}

// dispatchHAAction forwards an interactive widget service call from the UI to the connected Home Assistant integration.
func (s *Server) dispatchHAAction(reqID, entityID, service, dataJSON string) {
	entityID = strings.TrimSpace(entityID)
	service = strings.TrimSpace(service)
	fail := func(msg string) {
		if s.dev != nil && reqID != "" {
			s.dev.SendHAActionResult(reqID, false, msg)
		}
	}
	s.haEntitiesMu.RLock()
	ent, known := s.haEntities[entityID]
	s.haEntitiesMu.RUnlock()
	if !known || !ent.Controllable {
		s.o.Log.Printf("warn: ha_action %s on %q rejected (not controllable)", service, entityID)
		fail("entity is not controllable")
		return
	}
	link, _ := s.haLink()
	conns := s.ha.connectionsOf(link)
	if link == "" || len(conns) == 0 {
		s.o.Log.Printf("warn: ha_action %s on %q skipped (Home Assistant not connected)", service, entityID)
		fail("ha not connected")
		return
	}
	var data map[string]any
	if strings.TrimSpace(dataJSON) != "" {
		if err := json.Unmarshal([]byte(dataJSON), &data); err != nil {
			fail("invalid action data")
			return
		}
	}
	if data == nil {
		data = map[string]any{}
	}
	frame := map[string]any{
		"type": "ha_action",
		"data": map[string]any{
			"req_id":    reqID,
			"entity_id": entityID,
			"service":   service,
			"data":      data,
		},
	}
	for _, c := range conns {
		_ = c.writeJSON(frame)
	}
}

// dispatchHANotifyEvent forwards a notification lifecycle event (ack/dismiss) to the associated Home Assistant.
func (s *Server) dispatchHANotifyEvent(tag, action, severity string) {
	if action == "" {
		return
	}
	link, _ := s.haLink()
	conns := s.ha.connectionsOf(link)
	if link == "" || len(conns) == 0 {
		return
	}
	frame := map[string]any{
		"type": "ha_notification_action",
		"data": map[string]any{
			"tag":      tag,
			"action":   action,
			"severity": severity,
		},
	}
	for _, c := range conns {
		_ = c.writeJSON(frame)
	}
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
		if s.haToken() != "" && !s.hasValidHAToken(r) {
			writeError(w, http.StatusUnauthorized, "unauthorized Home Assistant token")
			return
		}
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

func (s *Server) replaceHAEntities(entities []HAEntityInfo) {
	m := make(map[string]HAEntityInfo, len(entities))
	for _, e := range entities {
		id := strings.TrimSpace(e.EntityID)
		if id == "" {
			continue
		}
		e.EntityID = id
		m[id] = e
	}
	s.haEntitiesMu.Lock()
	s.haEntities = m
	s.haEntitiesMu.Unlock()
	s.broadcastHAEntities("ha_entities")
	s.forwardSubscribedEntitiesToUI()
}

func (s *Server) mergeHAEntities(entities []HAEntityInfo) {
	if len(entities) == 0 {
		return
	}
	s.haEntitiesMu.Lock()
	if s.haEntities == nil {
		s.haEntities = make(map[string]HAEntityInfo, len(entities))
	}
	for _, e := range entities {
		id := strings.TrimSpace(e.EntityID)
		if id == "" {
			continue
		}
		e.EntityID = id
		if prev, ok := s.haEntities[id]; ok {
			if e.Name == "" {
				e.Name = prev.Name
			}
			if e.Unit == "" {
				e.Unit = prev.Unit
			}
			if e.DeviceClass == "" {
				e.DeviceClass = prev.DeviceClass
			}
			if e.StateClass == "" {
				e.StateClass = prev.StateClass
			}
			if e.Icon == "" {
				e.Icon = prev.Icon
			}
			if e.IconSVG == "" {
				e.IconSVG = prev.IconSVG
			}
			// An update that leaves the attributes out keeps the old ones. One that sends none (`{}`) clears them:
			// a media player that was switched off has lost its title, its volume and its picture.
			if e.Attributes == nil && len(prev.Attributes) > 0 {
				e.Attributes = prev.Attributes
			}
		}
		s.haEntities[id] = e
	}
	s.haEntitiesMu.Unlock()
	s.broadcastHAEntities("ha_entity_states")
	s.forwardSubscribedEntitiesToUI()
}

func (s *Server) listHAEntities() []HAEntityInfo {
	s.haEntitiesMu.RLock()
	defer s.haEntitiesMu.RUnlock()
	out := make([]HAEntityInfo, 0, len(s.haEntities))
	for _, e := range s.haEntities {
		out = append(out, e)
	}
	sort.Slice(out, func(i, j int) bool {
		ni := strings.ToLower(orID(out[i].Name, out[i].EntityID))
		nj := strings.ToLower(orID(out[j].Name, out[j].EntityID))
		if ni != nj {
			return ni < nj
		}
		return out[i].EntityID < out[j].EntityID
	})
	return out
}

func (s *Server) broadcastHAEntities(eventType string) {
	s.broadcast(eventType, s.listHAEntities())
}

func (s *Server) forwardSubscribedEntitiesToUI() {
	if s.dev == nil {
		return
	}
	referenced := s.uiReferencedEntities()
	s.haEntitiesMu.RLock()
	tileEntities := make(map[string]HAEntityInfo, len(referenced))
	allEntities := make(map[string]HAEntityInfo, len(s.haEntities))
	for id, e := range s.haEntities {
		allEntities[id] = e
		if _, ok := referenced[id]; ok {
			tileEntities[id] = e
		}
	}
	s.haEntitiesMu.RUnlock()
	for id, e := range s.withPictures(tileEntities) {
		allEntities[id] = e
	}
	if b, err := json.Marshal(allEntities); err == nil {
		s.dev.SetHAEntityStates(string(b))
	}
}

func (s *Server) invalidateUIReferencedEntities() {
	s.uiRefsMu.Lock()
	s.uiRefs = nil
	s.uiRefsMu.Unlock()
}

// uiReferencedEntities returns the ids the pages show. The map is shared: callers must not change it.
func (s *Server) uiReferencedEntities() map[string]struct{} {
	s.uiRefsMu.Lock()
	defer s.uiRefsMu.Unlock()
	if s.uiRefs != nil {
		return s.uiRefs
	}
	out := make(map[string]struct{})
	if s.dev == nil {
		return out
	}
	uiCfg, ok := s.dev.GetConfigNamespace("ui")
	if !ok {
		return out
	}
	s.uiRefs = out
	type slotStub struct {
		EntityID string `json:"entity_id"`
	}
	type pageStub struct {
		Slots []slotStub `json:"slots"`
	}
	addSlots := func(slots []slotStub) {
		for _, sl := range slots {
			if id := strings.TrimSpace(sl.EntityID); id != "" {
				out[id] = struct{}{}
			}
		}
	}
	if mpRaw := strings.TrimSpace(uiCfg["main_page"]); mpRaw != "" {
		var mp pageStub
		if json.Unmarshal([]byte(mpRaw), &mp) == nil {
			addSlots(mp.Slots)
		}
	}
	if pagesRaw := strings.TrimSpace(uiCfg["pages"]); pagesRaw != "" {
		var pages []pageStub
		if json.Unmarshal([]byte(pagesRaw), &pages) == nil {
			for _, p := range pages {
				addSlots(p.Slots)
			}
		}
	}
	return out
}

// GET /api/ha/entities returns the cached Home Assistant sensor/binary_sensor catalog.
func (s *Server) handleHAEntities(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	st := s.haStatus()
	writeJSON(w, http.StatusOK, map[string]any{
		"associated": st["associated"],
		"connected":  st["connected"],
		"entities":   s.listHAEntities(),
	})
}

// POST /api/ha/request_entities asks the connected Home Assistant instance to push its sensor catalog.
func (s *Server) handleHARequestEntities(w http.ResponseWriter, r *http.Request) {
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
		_ = c.writeJSON(map[string]any{"type": "ha_request_entities", "data": map[string]any{}})
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func orID(name, id string) string {
	if name != "" {
		return name
	}
	return id
}

func (s *Server) startHAWiFiWatch(ctx context.Context) {
	go func() {
		t := time.NewTicker(time.Second)
		defer t.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-t.C:
				s.dropHAIfWiFiDown()
			}
		}
	}()
}

func (s *Server) dropHAIfWiFiDown() {
	if !s.ha.hasConnections() || !s.wifiDownForHA() {
		return
	}
	for _, c := range s.ha.dropAll() {
		_ = c.Close()
	}
	s.broadcastHA()
}

func (s *Server) wifiDownForHA() bool {
	if s.o.WiFiUp != nil {
		return !s.o.WiFiUp()
	}
	if b, err := os.ReadFile("/sys/class/net/wlan0/operstate"); err == nil {
		if strings.TrimSpace(string(b)) != "up" {
			return true
		}
	}
	if b, err := os.ReadFile("/tmp/wifi_setup_state"); err == nil {
		for _, line := range strings.Split(string(b), "\n") {
			if mode, ok := strings.CutPrefix(strings.TrimSpace(line), "mode="); ok && mode != "sta" {
				return true
			}
		}
	}
	return false
}
