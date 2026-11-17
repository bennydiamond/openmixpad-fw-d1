package device

import (
	"testing"
	"time"
)

func TestTelemetryNormalization(t *testing.T) {
	// 1. Test normalizePowerMeter
	dim := map[string]any{
		"VoltageRms":        uint32(120),
		"PowerWatts":        float64(42),
		"RawConductionStep": uint32(768),
		"RelayClosed":       true,
		"AlarmRaw":          uint32(0),
		"AlarmStatus":       "ok",
		"DspRunning":        true,
		"DspVersion":        "2024-03-05:0x2A",
		"FaultActive":       false,
	}
	energy := map[string]any{
		"EnergyTodayWh":      142.5,
		"EnergyTodayKwh":     0.142,
		"EnergyYesterdayKwh": 0.310,
		"EnergyTotalKwh":     12.450,
	}

	pm := normalizePowerMeter(dim, energy)
	if pm["voltage_v"] != float64(120) {
		t.Fatalf("expected 120V, got %v", pm["voltage_v"])
	}
	if pm["active_power_w"] != float64(42) {
		t.Fatalf("expected 42W, got %v", pm["active_power_w"])
	}
	if pm["apparent_power_va"] != float64(42) {
		t.Fatalf("expected 42VA, got %v", pm["apparent_power_va"])
	}
	if pm["energy_today_wh"] != 142.5 {
		t.Fatalf("expected 142.5 Wh, got %v", pm["energy_today_wh"])
	}
	if pm["energy_today_kwh"] != 0.142 {
		t.Fatalf("expected 0.142 kWh, got %v", pm["energy_today_kwh"])
	}
	if pm["energy_yesterday_kwh"] != 0.310 {
		t.Fatalf("expected 0.310 kWh, got %v", pm["energy_yesterday_kwh"])
	}
	if pm["energy_total_kwh"] != 12.450 {
		t.Fatalf("expected 12.450 kWh, got %v", pm["energy_total_kwh"])
	}

	// 2. Test formatDisplayEntity
	disp := map[string]any{
		"state":                    "ON",
		"brightness":               uint32(204),
		"brightness_pct":           uint32(80),
		"asleep":                   false,
		"night_active":             true,
		"effective_brightness_pct": uint32(20),
	}
	formattedDisp := formatDisplayEntity(disp)
	if formattedDisp["state"] != "ON" {
		t.Fatalf("expected state ON, got %v", formattedDisp["state"])
	}
	if formattedDisp["brightness"] != uint32(204) {
		t.Fatalf("expected brightness 204, got %v", formattedDisp["brightness"])
	}
	if formattedDisp["brightness_pct"] != uint32(80) {
		t.Fatalf("expected brightness_pct 80, got %v", formattedDisp["brightness_pct"])
	}
	if formattedDisp["asleep"] != false {
		t.Fatalf("expected asleep false, got %v", formattedDisp["asleep"])
	}
	if formattedDisp["night_active"] != true {
		t.Fatalf("expected night_active true, got %v", formattedDisp["night_active"])
	}
	if formattedDisp["effective_brightness_pct"] != uint32(20) {
		t.Fatalf("expected effective_brightness_pct 20, got %v", formattedDisp["effective_brightness_pct"])
	}

	// 3. Test formatDimmerEntity
	dimState := map[string]any{
		"State":      true,
		"Brightness": uint32(75),
		"Mode":       "dimmer",
		"Curve":      "logarithmic",
	}
	formattedDim := formatDimmerEntity(dimState)
	if formattedDim["state"] != "ON" {
		t.Fatalf("expected ON, got %v", formattedDim["state"])
	}
	if formattedDim["brightness"] != 75 {
		t.Fatalf("expected 75, got %v", formattedDim["brightness"])
	}
	if formattedDim["brightness_255"] != 191 {
		t.Fatalf("expected 191, got %v", formattedDim["brightness_255"])
	}

	// 4. Test formatDimmerEntity in switch mode (ON -> 100%, OFF -> 0%)
	switchOn := map[string]any{
		"State":      true,
		"Brightness": uint32(50),
		"Mode":       "switch",
	}
	formattedSwitchOn := formatDimmerEntity(switchOn)
	if formattedSwitchOn["brightness"] != 100 || formattedSwitchOn["brightness_255"] != 255 {
		t.Fatalf("expected 100/255 in switch mode when ON, got %v/%v", formattedSwitchOn["brightness"], formattedSwitchOn["brightness_255"])
	}

	switchOff := map[string]any{
		"State":      false,
		"Brightness": uint32(50),
		"Mode":       "switch",
	}
	formattedSwitchOff := formatDimmerEntity(switchOff)
	if formattedSwitchOff["brightness"] != 0 || formattedSwitchOff["brightness_255"] != 0 {
		t.Fatalf("expected 0/0 in switch mode when OFF, got %v/%v", formattedSwitchOff["brightness"], formattedSwitchOff["brightness_255"])
	}
}

func TestPubSubBroadcasting(t *testing.T) {
	m := &Manager{
		subscribers: make(map[chan Event]struct{}),
	}

	ch, cancel := m.Subscribe()
	defer cancel()

	testEv := Event{
		Type: "dimmer",
		Data: map[string]any{"state": "ON", "brightness": 100},
	}
	m.broadcast(testEv)

	select {
	case received := <-ch:
		if received.Type != "dimmer" {
			t.Fatalf("expected type dimmer, got %q", received.Type)
		}
	case <-time.After(100 * time.Millisecond):
		t.Fatalf("timed out waiting for broadcast event")
	}

	cancel()
	m.subMu.Lock()
	count := len(m.subscribers)
	m.subMu.Unlock()
	if count != 0 {
		t.Fatalf("expected 0 subscribers after cancel, got %d", count)
	}
}

func TestWSCommandExecution(t *testing.T) {
	m := &Manager{
		subscribers: make(map[chan Event]struct{}),
	}

	// Ping command
	res, err := m.ExecuteWSCommand(WSCommand{Cmd: "ping"})
	if err != nil {
		t.Fatalf("ping failed: %v", err)
	}
	resMap, ok := res.(map[string]any)
	if !ok || resMap["pong"] == nil {
		t.Fatalf("expected pong in result, got %v", res)
	}

	// Unknown command
	_, err = m.ExecuteWSCommand(WSCommand{Cmd: "invalid_command"})
	if err == nil {
		t.Fatalf("expected error on invalid command, got nil")
	}
}

// GET /api/dimmer and the reply to every dimmer command used to return only the raw fields (State true,
// Brightness 75), while the API document and the WebSocket state promise state "ON" and brightness_255.
func TestGetDimmerIsTheDocumentedEntity(t *testing.T) {
	got := (&Manager{}).GetDimmer()
	for _, key := range []string{"state", "powered", "brightness", "brightness_255", "mode", "curve", "power_meter", "icon", "icon_source"} {
		if _, ok := got[key]; !ok {
			t.Errorf("GetDimmer has no %q", key)
		}
	}
	if got["icon"] != "power_settings_new" || got["icon_source"] != "builtin" {
		t.Errorf("default icon/icon_source = (%v, %v), want (power_settings_new, builtin)", got["icon"], got["icon_source"])
	}
	for _, key := range []string{"State", "Brightness", "Mode", "Curve"} { // what existing readers use
		if _, ok := got[key]; !ok {
			t.Errorf("GetDimmer lost the raw field %q", key)
		}
	}
	if got["state"] != "OFF" {
		t.Errorf("state = %v, want OFF for the default (off) dimmer", got["state"])
	}
}

func TestDimmerIconInfo(t *testing.T) {
	icon, src := DimmerIconInfo(nil)
	if icon != "power_settings_new" || src != "builtin" {
		t.Fatalf("nil config = (%q, %q), want (power_settings_new, builtin)", icon, src)
	}
	icon, src = DimmerIconInfo(map[string]string{"icon": "mdi:sail-boat", "icon_svg": "M3 13.5Z"})
	if icon != "mdi:sail-boat" || src != "home_assistant" {
		t.Fatalf("HA icon = (%q, %q), want (mdi:sail-boat, home_assistant)", icon, src)
	}
	icon, src = DimmerIconInfo(map[string]string{"icon": "", "icon_svg": "M3 13.5Z"})
	if icon != "custom" || src != "home_assistant" {
		t.Fatalf("nameless SVG = (%q, %q), want (custom, home_assistant)", icon, src)
	}
}

func TestButtonHeldAfter(t *testing.T) {
	for gesture, want := range map[string]bool{
		"press": true, "hold_start": true, "hold_tick": true,
		"release": false, "hold_release": false, "single_click": false, "double_click": false, "triple_click": false,
		"none": false, "": false,
	} {
		if got := buttonHeldAfter(gesture); got != want {
			t.Errorf("buttonHeldAfter(%q) = %v, want %v", gesture, got, want)
		}
	}
}
