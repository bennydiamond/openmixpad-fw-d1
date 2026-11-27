package webd

import (
	"bufio"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

// haRig is a web daemon on a real port, so that Home Assistant's connections can be real WebSockets.
type haRig struct {
	t       *testing.T
	ts      *httptest.Server
	s       *Server
	mock    *mockDevice
	haToken string
}

func newHARig(t *testing.T) *haRig {
	t.Helper()
	mock := newMockDevice()
	s := newTestServer(t, Options{Device: mock})
	ts := httptest.NewServer(s.Handler())
	t.Cleanup(ts.Close)
	return &haRig{t: t, ts: ts, s: s, mock: mock}
}

// dial opens /api/ws as a client would and returns it after the initial state frame.
func (r *haRig) dial() *wsConn {
	r.t.Helper()
	conn, err := net.Dial("tcp", r.ts.Listener.Addr().String())
	if err != nil {
		r.t.Fatal(err)
	}
	r.t.Cleanup(func() { conn.Close() })
	authHdr := ""
	if r.haToken != "" {
		authHdr = "Authorization: Bearer " + r.haToken + "\r\n"
	}
	hs := "GET /api/ws HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" +
		authHdr +
		"Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"
	if _, err := conn.Write([]byte(hs)); err != nil {
		r.t.Fatal(err)
	}
	brw := bufio.NewReadWriter(bufio.NewReader(conn), bufio.NewWriter(conn))
	resp, err := http.ReadResponse(brw.Reader, nil)
	if err != nil || resp.StatusCode != http.StatusSwitchingProtocols {
		r.t.Fatalf("websocket upgrade: %v %v", resp, err)
	}
	c := &wsConn{conn: conn, rw: brw}
	if _, first, err := c.readMessage(); err != nil || !strings.Contains(string(first), `"type":"state"`) {
		r.t.Fatalf("first frame: %s %v", first, err)
	}
	return c
}

// call sends a command and returns its result frame (skipping pushed frames).
func (r *haRig) call(c *wsConn, cmd map[string]any) map[string]any {
	r.t.Helper()
	cmd["id"] = 1
	if err := c.writeJSON(cmd); err != nil {
		r.t.Fatal(err)
	}
	_ = c.conn.SetReadDeadline(time.Now().Add(3 * time.Second))
	defer c.conn.SetReadDeadline(time.Time{})
	for {
		_, b, err := c.readMessage()
		if err != nil {
			r.t.Fatalf("no result for %v: %v", cmd["cmd"], err)
		}
		var m map[string]any
		_ = json.Unmarshal(b, &m)
		if m["type"] == "result" {
			if cmd["cmd"] == "ha.associate" {
				if res, ok := m["result"].(map[string]any); ok {
					if tok, ok := res["ha_token"].(string); ok && tok != "" {
						r.haToken = tok
					}
				}
			}
			return m
		}
	}
}

func (r *haRig) status() map[string]any {
	r.t.Helper()
	resp, err := http.Get(r.ts.URL + "/api/ha")
	if err != nil {
		r.t.Fatal(err)
	}
	defer resp.Body.Close()
	var m map[string]any
	_ = json.NewDecoder(resp.Body).Decode(&m)
	return m
}

func (r *haRig) post(path string, body string) (int, map[string]any) {
	r.t.Helper()
	req, err := http.NewRequest(http.MethodPost, r.ts.URL+path, strings.NewReader(body))
	if err != nil {
		r.t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json")
	if r.haToken != "" {
		req.Header.Set("Authorization", "Bearer "+r.haToken)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		r.t.Fatal(err)
	}
	defer resp.Body.Close()
	var m map[string]any
	_ = json.NewDecoder(resp.Body).Decode(&m)
	return resp.StatusCode, m
}

func (r *haRig) waitStatus(want func(map[string]any) bool, what string) map[string]any {
	r.t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for {
		st := r.status()
		if want(st) {
			return st
		}
		if time.Now().After(deadline) {
			r.t.Fatalf("timed out waiting for %s; status is %v", what, st)
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func TestANewDeviceIsNotAssociated(t *testing.T) {
	r := newHARig(t)
	st := r.status()
	if st["associated"] != false || st["connected"] != false || st["instance_id"] != "" {
		t.Fatalf("a new device is not associated: %v", st)
	}
}

func TestEnrollingAssociatesAndConnectionTracksTheIntegration(t *testing.T) {
	r := newHARig(t)
	ha := r.dial()

	// Just saying hello is not an association.
	res := r.call(ha, map[string]any{"cmd": "ha.hello", "instance_id": "abc123"})
	if res["ok"] != true {
		t.Fatalf("ha.hello: %v", res)
	}
	if st := r.status(); st["associated"] != false {
		t.Fatalf("hello must not associate: %v", st)
	}

	// Enrolling does: the instance's id and name are kept on the device, and it counts as connected (green).
	res = r.call(ha, map[string]any{"cmd": "ha.associate", "instance_id": "abc123", "instance_name": "Maison"})
	if res["ok"] != true {
		t.Fatalf("ha.associate: %v", res)
	}
	st := r.status()
	if st["associated"] != true || st["connected"] != true || st["instance_id"] != "abc123" || st["instance_name"] != "Maison" {
		t.Fatalf("after enrolling: %v", st)
	}
	link, _ := r.mock.GetConfigNamespace("ha_link")
	if link["instance_id"] != "abc123" || link["instance_name"] != "Maison" {
		t.Fatalf("the association is not stored on the device: %v", link)
	}

	// The integration's connection goes away: associated but not connected (red).
	ha.Close()
	st = r.waitStatus(func(m map[string]any) bool { return m["connected"] == false }, "the pill to turn red")
	if st["associated"] != true {
		t.Fatalf("losing the connection must not end the association: %v", st)
	}

	// It reconnects and says hello again: green.
	ha2 := r.dial()
	r.call(ha2, map[string]any{"cmd": "ha.hello", "instance_id": "abc123"})
	r.waitStatus(func(m map[string]any) bool { return m["connected"] == true }, "the pill to turn green again")
}

func TestABrowserConnectionIsNotHomeAssistant(t *testing.T) {
	r := newHARig(t)
	ha := r.dial()
	r.call(ha, map[string]any{"cmd": "ha.associate", "instance_id": "abc123", "instance_name": "Maison"})
	ha.Close()
	r.waitStatus(func(m map[string]any) bool { return m["connected"] == false }, "red")
	// A browser's console connection (no hello) does not make Home Assistant connected.
	r.dial()
	time.Sleep(100 * time.Millisecond)
	if st := r.status(); st["connected"] != false {
		t.Fatalf("a connection that never said hello counts as Home Assistant: %v", st)
	}
}

func TestAnotherInstanceCannotEnrolAnAssociatedDevice(t *testing.T) {
	r := newHARig(t)
	a := r.dial()
	r.call(a, map[string]any{"cmd": "ha.associate", "instance_id": "instance-a", "instance_name": "Maison"})
	b := r.dial()
	res := r.call(b, map[string]any{"cmd": "ha.associate", "instance_id": "instance-b", "instance_name": "Chalet"})
	if res["ok"] != false || !strings.Contains(res["error"].(string), "Maison") {
		t.Fatalf("a second instance took the device over: %v", res)
	}
	if st := r.status(); st["instance_id"] != "instance-a" {
		t.Fatalf("the association changed: %v", st)
	}
	// The same instance can enrol again (a reconnect) and rename itself.
	res = r.call(a, map[string]any{"cmd": "ha.associate", "instance_id": "instance-a", "instance_name": "Maison 2"})
	if res["ok"] != true || r.status()["instance_name"] != "Maison 2" {
		t.Fatalf("re-enrolling failed: %v", res)
	}
}

func TestHomeAssistantRemovingTheDeviceEndsTheAssociation(t *testing.T) {
	r := newHARig(t)
	ha := r.dial()
	r.call(ha, map[string]any{"cmd": "ha.associate", "instance_id": "abc123", "instance_name": "Maison"})

	// Another instance cannot end it.
	if code, _ := r.post("/api/ha/dissociate", `{"instance_id":"someone-else"}`); code != http.StatusConflict {
		t.Fatalf("a different instance ended the association: %d", code)
	}
	if r.status()["associated"] != true {
		t.Fatal("the association was cleared by another instance")
	}
	// The instance itself can (it was removed in Home Assistant).
	if code, body := r.post("/api/ha/dissociate", `{"instance_id":"abc123"}`); code != http.StatusOK || body["ok"] != true {
		t.Fatalf("removal by Home Assistant: %d %v", code, body)
	}
	if st := r.status(); st["associated"] != false || st["connected"] != false || st["instance_id"] != "" {
		t.Fatalf("still associated: %v", st)
	}
	// Idempotent: telling a device that is no longer associated is fine.
	if code, _ := r.post("/api/ha/dissociate", `{"instance_id":"abc123"}`); code != http.StatusOK {
		t.Fatalf("a repeated removal failed: %d", code)
	}
}

func TestRemovingTheAssociationOnTheDeviceAsksHomeAssistantWhenItIsConnected(t *testing.T) {
	r := newHARig(t)
	ha := r.dial()
	r.call(ha, map[string]any{"cmd": "ha.associate", "instance_id": "abc123", "instance_name": "Maison"})

	type result struct {
		code int
		body map[string]any
	}
	done := make(chan result, 1)
	go func() {
		code, body := r.post("/api/ha/dissociate", `{}`) // the user's button in the web console
		done <- result{code, body}
	}()

	// Home Assistant is asked to delete the device...
	_ = ha.conn.SetReadDeadline(time.Now().Add(3 * time.Second))
	for {
		_, b, err := ha.readMessage()
		if err != nil {
			t.Fatalf("Home Assistant was not asked: %v", err)
		}
		if strings.Contains(string(b), `"type":"ha_dissociate"`) {
			break
		}
	}
	// ... and the association is still there until it has done so.
	if r.status()["associated"] != true {
		t.Fatal("the association was cleared before Home Assistant removed the device")
	}
	// The integration removes its entry, which tells the device.
	if code, _ := r.post("/api/ha/dissociate", `{"instance_id":"abc123"}`); code != http.StatusOK {
		t.Fatalf("the integration's confirmation: %d", code)
	}
	select {
	case res := <-done:
		if res.code != http.StatusOK || res.body["via"] != "home_assistant" {
			t.Fatalf("the user's request: %d %v", res.code, res.body)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("the user's request never returned")
	}
	if r.status()["associated"] != false {
		t.Fatal("still associated")
	}
}

func TestTheUsersRemovalFailsWhenHomeAssistantDoesNotAnswer(t *testing.T) {
	old := haDissociateWait
	haDissociateWait = 300 * time.Millisecond
	defer func() { haDissociateWait = old }()

	r := newHARig(t)
	ha := r.dial()
	r.call(ha, map[string]any{"cmd": "ha.associate", "instance_id": "abc123", "instance_name": "Maison"})
	code, body := r.post("/api/ha/dissociate", `{}`) // connected, but nobody removes the device
	if code != http.StatusGatewayTimeout || body["error"] == nil {
		t.Fatalf("expected a timeout, got %d %v", code, body)
	}
	if r.status()["associated"] != true {
		t.Fatal("the association was dropped although Home Assistant never confirmed")
	}
}

func TestRemovingTheAssociationWhileHomeAssistantIsAwayNeedsConfirmation(t *testing.T) {
	r := newHARig(t)
	ha := r.dial()
	r.call(ha, map[string]any{"cmd": "ha.associate", "instance_id": "abc123", "instance_name": "Maison"})
	ha.Close()
	r.waitStatus(func(m map[string]any) bool { return m["connected"] == false }, "red")

	// Home Assistant cannot be told, and still considers the device its own: the removal is disregarded ...
	code, body := r.post("/api/ha/dissociate", `{}`)
	if code != http.StatusConflict || body["needs_confirm"] != true || !strings.Contains(body["error"].(string), "Maison") {
		t.Fatalf("expected a refusal that asks for confirmation, got %d %v", code, body)
	}
	if r.status()["associated"] != true {
		t.Fatal("the association was dropped without confirmation")
	}
	// ... unless the user insists. Then it goes (and Home Assistant, if it still has the device, enrols it again).
	code, body = r.post("/api/ha/dissociate", `{"force":true}`)
	if code != http.StatusOK || body["via"] != "local" {
		t.Fatalf("forced removal: %d %v", code, body)
	}
	if r.status()["associated"] != false {
		t.Fatal("still associated after a forced removal")
	}
	// ... which a returning integration does at once.
	ha2 := r.dial()
	r.call(ha2, map[string]any{"cmd": "ha.associate", "instance_id": "abc123", "instance_name": "Maison"})
	if st := r.status(); st["associated"] != true || st["connected"] != true {
		t.Fatalf("Home Assistant could not associate the device again: %v", st)
	}
}

func TestRemovingWhenNothingIsAssociatedIsHarmless(t *testing.T) {
	r := newHARig(t)
	if code, body := r.post("/api/ha/dissociate", `{}`); code != http.StatusOK || body["associated"] != false {
		t.Fatalf("%d %v", code, body)
	}
}

// A Home Assistant host that disappears does not close its connection; the device ends it after a silence, which is
// what turns the pill red. (The browser's connection is never cut this way.)
func TestSilentHomeAssistantConnectionIsEnded(t *testing.T) {
	old := haReadTimeout
	haReadTimeout = 300 * time.Millisecond
	defer func() { haReadTimeout = old }()

	r := newHARig(t)
	ha := r.dial()
	r.call(ha, map[string]any{"cmd": "ha.associate", "instance_id": "abc123", "instance_name": "Maison"})
	if r.status()["connected"] != true {
		t.Fatal("not connected")
	}
	// ... and then it says nothing.
	r.waitStatus(func(m map[string]any) bool { return m["connected"] == false }, "the silent connection to be ended")

	// A connection that keeps talking stays.
	ha2 := r.dial()
	r.call(ha2, map[string]any{"cmd": "ha.associate", "instance_id": "abc123", "instance_name": "Maison"})
	for i := 0; i < 6; i++ {
		r.call(ha2, map[string]any{"cmd": "ping"})
		time.Sleep(100 * time.Millisecond)
	}
	if r.status()["connected"] != true {
		t.Fatal("a connection that keeps pinging was ended")
	}

	// A browser that says nothing is left alone (it keeps the longer default).
	browser := r.dial()
	time.Sleep(600 * time.Millisecond)
	res := r.call(browser, map[string]any{"cmd": "ping"})
	if res["ok"] != true {
		t.Fatalf("the browser's connection was cut after a silence: %v", res)
	}
}

func TestInfoAndTheFirstStateFrameCarryTheAssociation(t *testing.T) {
	r := newHARig(t)
	ha := r.dial()
	r.call(ha, map[string]any{"cmd": "ha.associate", "instance_id": "abc123", "instance_name": "Maison"})

	resp, err := http.Get(r.ts.URL + "/api/info")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var info map[string]any
	_ = json.NewDecoder(resp.Body).Decode(&info)
	if info["ha_instance_id"] != "abc123" || info["ha_instance_name"] != "Maison" {
		t.Fatalf("/api/info does not say who the device is associated with: %v", info)
	}

	// A console that connects later learns the state at once, in its first frame.
	conn, err := net.Dial("tcp", r.ts.Listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	hs := "GET /api/ws HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"
	_, _ = conn.Write([]byte(hs))
	brw := bufio.NewReadWriter(bufio.NewReader(conn), bufio.NewWriter(conn))
	if _, err := http.ReadResponse(brw.Reader, nil); err != nil {
		t.Fatal(err)
	}
	c := &wsConn{conn: conn, rw: brw}
	_, first, _ := c.readMessage()
	var frame struct {
		Data struct {
			HA map[string]any `json:"ha"`
		} `json:"data"`
	}
	_ = json.Unmarshal(first, &frame)
	if frame.Data.HA["associated"] != true || frame.Data.HA["connected"] != true {
		t.Fatalf("the first frame does not carry the association: %s", first)
	}
}

func TestHAStatusReportsLightIconAndSource(t *testing.T) {
	r := newHARig(t)
	st := r.status()
	if st["light_icon"] != "power_settings_new" || st["light_icon_source"] != "builtin" {
		t.Fatalf("default status = (%v, %v), want (power_settings_new, builtin)", st["light_icon"], st["light_icon_source"])
	}

	_ = r.mock.SetConfigNamespace("dimmer", map[string]string{
		"icon":     "mdi:sail-boat",
		"icon_svg": "M3 13.5L11 2.03V13.5H3Z",
	})
	st = r.status()
	if st["light_icon"] != "mdi:sail-boat" || st["light_icon_source"] != "home_assistant" {
		t.Fatalf("after HA icon = (%v, %v), want (mdi:sail-boat, home_assistant)", st["light_icon"], st["light_icon_source"])
	}
}

func TestHAEntityCatalogAndStates(t *testing.T) {
	r := newHARig(t)
	ha := r.dial()
	defer ha.Close()

	res := r.call(ha, map[string]any{"cmd": "ha.associate", "instance_id": "ha-1", "instance_name": "Home"})
	if ok, _ := res["ok"].(bool); !ok {
		t.Fatalf("associate failed: %v", res)
	}

	res = r.call(ha, map[string]any{
		"cmd": "ha.entities",
		"entities": []map[string]any{
			{
				"entity_id":    "sensor.living_co2",
				"name":         "Living CO2",
				"state":        "540",
				"unit":         "ppm",
				"device_class": "carbon_dioxide",
				"icon":         "mdi:molecule-co2",
				"icon_svg":     "M3 13.5L11 2.03V13.5H3Z",
			},
			{
				"entity_id":    "binary_sensor.garage_door",
				"name":         "Garage Door",
				"state":        "off",
				"device_class": "garage_door",
			},
		},
	})
	if ok, _ := res["ok"].(bool); !ok {
		t.Fatalf("ha.entities failed: %v", res)
	}

	resp, err := http.Get(r.ts.URL + "/api/ha/entities")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("GET /api/ha/entities status = %d", resp.StatusCode)
	}
	var payload struct {
		Entities []HAEntityInfo `json:"entities"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&payload); err != nil {
		t.Fatal(err)
	}
	if len(payload.Entities) != 2 {
		t.Fatalf("entities len = %d, want 2", len(payload.Entities))
	}

	res = r.call(ha, map[string]any{
		"cmd": "ha.entity_states",
		"entities": []map[string]any{
			{"entity_id": "binary_sensor.garage_door", "state": "on"},
		},
	})
	if ok, _ := res["ok"].(bool); !ok {
		t.Fatalf("ha.entity_states failed: %v", res)
	}

	list := r.s.listHAEntities()
	var garage HAEntityInfo
	for _, e := range list {
		if e.EntityID == "binary_sensor.garage_door" {
			garage = e
		}
	}
	if garage.State != "on" || garage.Name != "Garage Door" || garage.DeviceClass != "garage_door" {
		t.Fatalf("merged garage state = %+v", garage)
	}
}

func TestHAEntityStatesEmptyAttributesClearAndMissingAttributesKeep(t *testing.T) {
	r := newHARig(t)
	ha := r.dial()
	defer ha.Close()
	if res := r.call(ha, map[string]any{"cmd": "ha.associate", "instance_id": "ha-1", "instance_name": "Home"}); res["ok"] != true {
		t.Fatalf("associate failed: %v", res)
	}
	push := func(e map[string]any) {
		t.Helper()
		if res := r.call(ha, map[string]any{"cmd": "ha.entity_states", "entities": []map[string]any{e}}); res["ok"] != true {
			t.Fatalf("ha.entity_states failed: %v", res)
		}
	}
	attrsOf := func() map[string]any {
		for _, e := range r.s.listHAEntities() {
			if e.EntityID == "media_player.kitchen" {
				return e.Attributes
			}
		}
		t.Fatal("entity not found")
		return nil
	}

	push(map[string]any{
		"entity_id": "media_player.kitchen", "state": "playing",
		"attributes": map[string]any{"media_title": "Song", "entity_picture": "/x?cache=1"},
	})
	if attrsOf()["media_title"] != "Song" {
		t.Fatalf("attributes = %v", attrsOf())
	}

	// No attributes key at all: a state-only update keeps what is known.
	push(map[string]any{"entity_id": "media_player.kitchen", "state": "paused"})
	if attrsOf()["media_title"] != "Song" {
		t.Fatalf("a state-only update lost the attributes: %v", attrsOf())
	}

	// An empty attributes object is what Home Assistant sends for a player that was switched off.
	push(map[string]any{"entity_id": "media_player.kitchen", "state": "off", "attributes": map[string]any{}})
	if got := attrsOf(); len(got) != 0 {
		t.Fatalf("a switched-off player kept its attributes: %v", got)
	}
}

func TestHADissociateRemovesHAWidgets(t *testing.T) {
	r := newHARig(t)
	ha := r.dial()
	defer ha.Close()

	res := r.call(ha, map[string]any{"cmd": "ha.associate", "instance_id": "ha-1", "instance_name": "Home"})
	if ok, _ := res["ok"].(bool); !ok {
		t.Fatalf("associate failed: %v", res)
	}

	_ = r.mock.SetConfigNamespace("ui", map[string]string{
		"main_page": `{"id":"page_0","title":"","layout":"widgets","slots":[{"entity_id":"openmixpad.light","widget_type":"local_control","size":"medium","title":""},{"entity_id":"sensor.living_temp","widget_type":"ha_sensor","size":"small","title":"Temp"}]}`,
		"pages":     `[{"id":"page_1","title":"Sensors","layout":"widgets","slots":[{"entity_id":"binary_sensor.garage_door","widget_type":"ha_sensor","size":"small","title":"Garage"},{"entity_id":"openmixpad.media_player","widget_type":"local_control","size":"small","title":"Speaker"},{"entity_id":"openmixpad.power","widget_type":"local_sensor","size":"small","title":"Power"}]}]`,
	})
	_ = r.call(ha, map[string]any{
		"cmd":      "ha.entities",
		"entities": []map[string]any{{"entity_id": "sensor.living_temp", "state": "21"}},
	})

	if code, body := r.post("/api/ha/dissociate", `{"instance_id":"ha-1"}`); code != http.StatusOK {
		t.Fatalf("dissociate = %d %s", code, body)
	}

	if got := r.s.listHAEntities(); len(got) != 0 {
		t.Fatalf("expected HA entities cleared on dissociate, got %d", len(got))
	}
	uiCfg, _ := r.mock.GetConfigNamespace("ui")
	if strings.Contains(uiCfg["main_page"], "sensor.living_temp") {
		t.Fatalf("expected HA widget removed from main_page, got %s", uiCfg["main_page"])
	}
	if !strings.Contains(uiCfg["main_page"], "openmixpad.light") {
		t.Fatalf("expected openmixpad.light preserved in main_page, got %s", uiCfg["main_page"])
	}
	if strings.Contains(uiCfg["pages"], "binary_sensor.garage_door") {
		t.Fatalf("expected HA widget removed from pages, got %s", uiCfg["pages"])
	}
	if !strings.Contains(uiCfg["pages"], "openmixpad.media_player") || !strings.Contains(uiCfg["pages"], "openmixpad.power") {
		t.Fatalf("expected local_control and local_sensor widgets preserved in pages, got %s", uiCfg["pages"])
	}
}

func TestHALocaleIsStoredAndReported(t *testing.T) {
	r := newHARig(t)
	ha := r.dial()
	defer ha.Close()
	res := r.call(ha, map[string]any{"cmd": "ha.associate", "instance_id": "ha-1", "instance_name": "Home"})
	if ok, _ := res["ok"].(bool); !ok {
		t.Fatalf("associate failed: %v", res)
	}
	if st := r.s.haStatus(); st["locale"] != nil {
		t.Fatalf("a device that has been told nothing reports a locale: %v", st["locale"])
	}
	res = r.call(ha, map[string]any{"cmd": "ha.locale", "locale": map[string]any{
		"language": " fr ", "country": "CA", "time_zone": "America/Toronto", "temperature_unit": "°C", "length_unit": "km",
	}})
	if ok, _ := res["ok"].(bool); !ok {
		t.Fatalf("ha.locale failed: %v", res)
	}
	loc, _ := r.s.haStatus()["locale"].(HALocale)
	if loc.Language != "fr" || loc.Country != "CA" || loc.TimeZone != "America/Toronto" || loc.TemperatureUnit != "°C" {
		t.Fatalf("locale = %+v", loc)
	}
	// A locale with no language is refused and changes nothing.
	res = r.call(ha, map[string]any{"cmd": "ha.locale", "locale": map[string]any{"country": "US"}})
	if ok, _ := res["ok"].(bool); ok {
		t.Fatalf("a locale with no language was accepted: %v", res)
	}
	if loc, _ := r.s.haStatus()["locale"].(HALocale); loc.Language != "fr" {
		t.Fatalf("a refused locale changed the stored one: %+v", loc)
	}
}

func TestHAEntityLabelsAreKeptAndReplacedByTheNextState(t *testing.T) {
	r := newHARig(t)
	ha := r.dial()
	defer ha.Close()
	r.call(ha, map[string]any{"cmd": "ha.associate", "instance_id": "ha-1", "instance_name": "Home"})
	r.call(ha, map[string]any{"cmd": "ha.entities", "entities": []map[string]any{
		{"entity_id": "lock.front", "name": "Front", "state": "locked", "labels": map[string]string{"state": "Verrouillé"}},
	}})
	get := func() HAEntityInfo {
		r.s.haEntitiesMu.RLock()
		defer r.s.haEntitiesMu.RUnlock()
		return r.s.haEntities["lock.front"]
	}
	if got := get().Labels["state"]; got != "Verrouillé" {
		t.Fatalf("labels after the catalogue = %v", get().Labels)
	}
	// The next state brings its own words: the old ones are not kept (they described the old state).
	r.call(ha, map[string]any{"cmd": "ha.entity_states", "entities": []map[string]any{
		{"entity_id": "lock.front", "state": "unlocked", "labels": map[string]string{"state": "Déverrouillé"}},
	}})
	if got := get().Labels["state"]; got != "Déverrouillé" {
		t.Fatalf("labels after a state = %v", get().Labels)
	}
	// A state with no word clears them: a stale word must never describe a new state.
	r.call(ha, map[string]any{"cmd": "ha.entity_states", "entities": []map[string]any{
		{"entity_id": "lock.front", "state": "unavailable"},
	}})
	if got := get().Labels; len(got) != 0 {
		t.Fatalf("labels survived a state with no word: %v", got)
	}
}

func TestHAActionDispatchAndCapabilities(t *testing.T) {
	r := newHARig(t)
	ha := r.dial()
	defer ha.Close()
	r.call(ha, map[string]any{"cmd": "ha.associate", "instance_id": "ha-1", "instance_name": "Home"})

	roFalse := false
	r.call(ha, map[string]any{
		"cmd": "ha.entities",
		"entities": []map[string]any{
			{
				"entity_id":        "media_player.tv",
				"name":             "TV",
				"state":            "playing",
				"readonly_allowed": roFalse,
				"controllable":     true,
				"capabilities":     []string{"play", "pause"},
			},
			{
				"entity_id":    "sensor.temp",
				"name":         "Temp",
				"state":        "21",
				"controllable": false,
			},
		},
	})

	r.s.haEntitiesMu.RLock()
	tv := r.s.haEntities["media_player.tv"]
	r.s.haEntitiesMu.RUnlock()
	if !tv.Controllable || len(tv.Capabilities) != 2 || tv.Capabilities[0] != "play" {
		t.Fatalf("tv entity = %+v", tv)
	}

	// Non-controllable entity must not be forwarded over WS.
	r.s.dispatchHAAction("req-0", "sensor.temp", "turn_on", `{}`)

	// Controllable entity forwards ha_action over WS.
	r.s.dispatchHAAction("req-1", "media_player.tv", "media_play", `{"volume_level":0.5}`)
	_ = ha.conn.SetReadDeadline(time.Now().Add(2 * time.Second))
	var frame map[string]any
	for {
		_, b, err := ha.readMessage()
		if err != nil {
			t.Fatalf("read ha_action frame: %v", err)
		}
		if err := json.Unmarshal(b, &frame); err == nil && frame["type"] == "ha_action" {
			break
		}
	}
	data, _ := frame["data"].(map[string]any)
	if data["req_id"] != "req-1" || data["entity_id"] != "media_player.tv" || data["service"] != "media_play" {
		t.Fatalf("ha_action data = %v", data)
	}

	r.call(ha, map[string]any{"cmd": "ha.action_result", "req_id": "req-1", "ok": true})
}
