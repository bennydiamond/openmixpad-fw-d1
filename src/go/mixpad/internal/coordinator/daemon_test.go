package coordinator

import (
	"path/filepath"
	"testing"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/persistconf"
	"mixpad/internal/pl7211"
)

func TestAvailabilityAndOutputSynchronization(t *testing.T) {
	d := New("", nil, nil)
	if d.Snapshot()["OutputSynchronized"].Value().(bool) {
		t.Fatal("output cannot be synchronized before dimmer state arrives")
	}

	d.setAvailability(dimmerName, true)
	d.setProperties(map[string]dbus.Variant{
		"DspRunning":        dbus.MakeVariant(true),
		"State":             dbus.MakeVariant(false),
		"RelayClosed":       dbus.MakeVariant(false),
		"RawConductionStep": dbus.MakeVariant(uint32(0)),
	})
	if !d.Snapshot()["OutputSynchronized"].Value().(bool) {
		t.Fatal("off state should synchronize with open relay and zero conduction")
	}

	curve, _ := pl7211.CurveID("logarithmic")
	step := pl7211.MapCurve(curve, 55, 150, 1024)
	d.setProperties(map[string]dbus.Variant{
		"Mode":              dbus.MakeVariant("dimmer"),
		"State":             dbus.MakeVariant(true),
		"Brightness":        dbus.MakeVariant(uint32(55)),
		"RelayClosed":       dbus.MakeVariant(true),
		"RawConductionStep": dbus.MakeVariant(uint32(step)),
	})
	if !d.Snapshot()["OutputSynchronized"].Value().(bool) {
		t.Fatal("matching dimmer output should synchronize")
	}
	d.setProperties(map[string]dbus.Variant{"RawConductionStep": dbus.MakeVariant(uint32(step + 1))})
	if d.Snapshot()["OutputSynchronized"].Value().(bool) {
		t.Fatal("mismatched conduction step must not be reported synchronized")
	}

	d.setAvailability(dimmerName, false)
	if d.Snapshot()["OutputSynchronized"].Value().(bool) {
		t.Fatal("output must become unsynchronized when dimmer disappears")
	}
}

func TestListenButtonConfigPersists(t *testing.T) {
	path := filepath.Join(t.TempDir(), "coordinator.json")
	d := New(path, nil, nil)
	if !d.Snapshot()["ListenButton"].Value().(bool) {
		t.Fatal("button listening should default to enabled")
	}
	if !d.Snapshot()["HoldRampEnabled"].Value().(bool) {
		t.Fatal("hold ramp should default to enabled")
	}
	if err := d.saveConfig(false, false); err != nil {
		t.Fatal(err)
	}
	reloaded := New(path, nil, nil)
	if reloaded.Snapshot()["ListenButton"].Value().(bool) {
		t.Fatal("disabled button policy did not survive reload")
	}
	if reloaded.Snapshot()["HoldRampEnabled"].Value().(bool) {
		t.Fatal("disabled hold ramp policy did not survive reload")
	}
	values, err := persistconf.Load(path, "mixpad_configd", "coordinator")
	if err != nil || values["listen_button"] != "false" || values["hold_ramp_enabled"] != "false" {
		t.Fatalf("unexpected saved config %v (err %v)", values, err)
	}
}

func TestLegacyListenButtonSettingMigrates(t *testing.T) {
	dir := t.TempDir()
	legacy := filepath.Join(dir, "dimmer.json")
	if _, err := persistconf.Save(legacy, "mixpad_configd", "dimmer",
		[]string{"listen_button"}, map[string]string{"listen_button": "false"}); err != nil {
		t.Fatal(err)
	}
	d := New(filepath.Join(dir, "dimmer_coordinator.json"), nil, nil)
	if d.Snapshot()["ListenButton"].Value().(bool) {
		t.Fatal("legacy disabled button policy was not restored")
	}
	if !d.Snapshot()["HoldRampEnabled"].Value().(bool) {
		t.Fatal("hold ramp should default to true on migration")
	}
	saved, err := persistconf.Load(filepath.Join(dir, "dimmer_coordinator.json"), "mixpad_configd", "coordinator")
	if err != nil || saved["listen_button"] != "false" {
		t.Fatalf("legacy policy was not persisted to coordinator config: %v (err %v)", saved, err)
	}
}

func TestSnapshotContainsCoordinatorAndDimmerProperties(t *testing.T) {
	d := New("", nil, nil)
	props := d.Snapshot()
	for _, name := range []string{
		"Mode", "State", "Brightness", "MinOnBrightness", "Curve", "RawConductionStep", "AlarmStatus",
		"ListenButton", "HoldRampEnabled", "RampDirection", "DimmerAvailable", "ButtonAvailable", "OutputSynchronized",
	} {
		if _, ok := props[name]; !ok {
			t.Errorf("missing property %s", name)
		}
	}
}

func TestHoldRampDisabledIgnoresHoldGestures(t *testing.T) {
	d := New("", nil, nil)
	d.setAvailability(dimmerName, true)
	d.setAvailability(buttonName, true)
	d.setProperties(map[string]dbus.Variant{
		"State":      dbus.MakeVariant(false),
		"Brightness": dbus.MakeVariant(uint32(80)),
	})

	// Disable hold ramping via ApplyNamespace
	d.ApplyNamespace(map[string]string{
		"listen_button":     "true",
		"hold_ramp_enabled": "false",
	}, false)

	if d.Snapshot()["HoldRampEnabled"].Value().(bool) {
		t.Fatal("HoldRampEnabled should be false")
	}

	// 1. When OFF, holding button for 5s (hardware mic cut toggle) must NOT turn ON light or change brightness
	d.HandleButtonAction(nil, "hold_start", 400)
	if d.isButtonHolding() {
		t.Fatal("isButtonHolding should be false when hold ramp is disabled")
	}
	if d.Snapshot()["State"].Value().(bool) {
		t.Fatal("hold_start must not turn light ON when hold ramp is disabled")
	}
	if b := d.Snapshot()["Brightness"].Value().(uint32); b != 80 {
		t.Fatalf("stored brightness must remain 80%%, got %d%%", b)
	}

	for _, ms := range []uint32{520, 640, 760, 1000, 2000, 3000, 5000} {
		d.HandleButtonAction(nil, "hold_tick", ms)
		if d.Snapshot()["State"].Value().(bool) {
			t.Fatal("hold_tick must not turn light ON when hold ramp is disabled")
		}
		if b := d.Snapshot()["Brightness"].Value().(uint32); b != 80 {
			t.Fatalf("hold_tick must not change brightness, got %d%%", b)
		}
	}

	// hold_release must not reverse ramp direction or change state
	d.HandleButtonAction(nil, "hold_release", 5100)
	if d.Snapshot()["State"].Value().(bool) {
		t.Fatal("hold_release must not turn light ON")
	}
	if b := d.Snapshot()["Brightness"].Value().(uint32); b != 80 {
		t.Fatalf("hold_release must not change brightness, got %d%%", b)
	}

	// 2. When ON, holding button must not ramp up or down
	d.setProperties(map[string]dbus.Variant{
		"State":      dbus.MakeVariant(true),
		"Brightness": dbus.MakeVariant(uint32(50)),
	})
	initialDir := d.Snapshot()["RampDirection"].Value().(string)

	d.HandleButtonAction(nil, "hold_start", 400)
	if d.isButtonHolding() {
		t.Fatal("isButtonHolding should be false")
	}
	for _, ms := range []uint32{520, 640, 1000, 3000, 5000} {
		d.HandleButtonAction(nil, "hold_tick", ms)
		if b := d.Snapshot()["Brightness"].Value().(uint32); b != 50 {
			t.Fatalf("hold_tick must not change brightness while ON, got %d%%", b)
		}
	}
	d.HandleButtonAction(nil, "hold_release", 5100)
	if dir := d.Snapshot()["RampDirection"].Value().(string); dir != initialDir {
		t.Fatalf("ramp direction should not change on hold_release when hold ramp is disabled, got %s want %s", dir, initialDir)
	}
	if b := d.Snapshot()["Brightness"].Value().(uint32); b != 50 {
		t.Fatalf("brightness must remain 50%% after release, got %d%%", b)
	}

	// 3. Single click must still toggle normally
	d.HandleButtonAction(nil, "single_click", 50)
	// single_click with nil conn toggles via Toggle call; since c==nil, it doesn't crash
}

func TestHoldFromOffWithHighStoredBrightnessRampsUp(t *testing.T) {
	d := New("", nil, nil)
	d.setAvailability(dimmerName, true)
	d.setAvailability(buttonName, true)
	// Light is OFF (State=false), and remembered Brightness is 95% (>= 90%) in dimmer mode.
	d.setProperties(map[string]dbus.Variant{
		"Mode":       dbus.MakeVariant("dimmer"),
		"State":      dbus.MakeVariant(false),
		"Brightness": dbus.MakeVariant(uint32(95)),
	})

	// hold_start from OFF must override previous brightness, turn ON at 1%, and set direction "up".
	d.HandleButtonAction(nil, "hold_start", 400)
	snap := d.Snapshot()
	if dir := snap["RampDirection"].Value().(string); dir != "up" {
		t.Fatalf("holding while light is OFF with stored brightness 95%% must ramp up, got %q", dir)
	}
	if on := snap["State"].Value().(bool); !on {
		t.Fatal("hold_start from OFF must turn light ON immediately at 1%")
	}
	if b := snap["Brightness"].Value().(uint32); b != 1 {
		t.Fatalf("hold_start from OFF must override stored brightness to 1%%, got %d%%", b)
	}

	// During the 500ms energize pause (durationMs 500..800 < 400+500), brightness must stay at 1%.
	for _, ms := range []uint32{500, 600, 700, 800} {
		d.HandleButtonAction(nil, "hold_tick", ms)
		if b := d.Snapshot()["Brightness"].Value().(uint32); b != 1 {
			t.Fatalf("at %dms (<500ms pause), brightness must remain at 1%% to energize bulb, got %d%%", ms, b)
		}
	}

	// Once 500ms has elapsed since hold_start (900ms - 400ms == 500ms), hold_tick starts ramping up from 1%.
	d.HandleButtonAction(nil, "hold_tick", 900)
	if b := d.Snapshot()["Brightness"].Value().(uint32); b != 6 {
		t.Fatalf("at 900ms (>=500ms pause), brightness must step up from 1%% to 6%%, got %d%%", b)
	}
	d.HandleButtonAction(nil, "hold_tick", 1000)
	if b := d.Snapshot()["Brightness"].Value().(uint32); b != 11 {
		t.Fatalf("at 1000ms, brightness must step up to 11%%, got %d%%", b)
	}

	d.HandleButtonAction(nil, "hold_release", 1100)
}

func TestHoldDirectionDoesNotReverseMidHoldAtBoundary(t *testing.T) {
	d := New("", nil, nil)
	d.setAvailability(dimmerName, true)
	d.setAvailability(buttonName, true)
	d.setProperties(map[string]dbus.Variant{
		"Mode":       dbus.MakeVariant("dimmer"),
		"State":      dbus.MakeVariant(true),
		"Brightness": dbus.MakeVariant(uint32(85)),
	})

	// Start hold at 85% going up.
	d.HandleButtonAction(nil, "hold_start", 400)
	if dir := d.Snapshot()["RampDirection"].Value().(string); dir != "up" {
		t.Fatalf("expected initial ramp direction up, got %q", dir)
	}

	// Simulate dimmer reaching 90%, 95%, 100% during ticks of the same hold.
	for _, b := range []uint32{90, 95, 100} {
		d.setProperties(map[string]dbus.Variant{"Brightness": dbus.MakeVariant(b)})
		d.HandleButtonAction(nil, "hold_tick", 520)
		if dir := d.Snapshot()["RampDirection"].Value().(string); dir != "up" {
			t.Fatalf("ramp direction reversed mid-hold at brightness %d%%: got %q, want \"up\"", b, dir)
		}
	}

	// Only on hold_release at >=90% should RampDirection switch to "down" for the next hold.
	d.HandleButtonAction(nil, "hold_release", 1000)
	if dir := d.Snapshot()["RampDirection"].Value().(string); dir != "down" {
		t.Fatalf("expected ramp direction down after release at 100%%, got %q", dir)
	}
}

func TestButtonHoldRejectsExternalControlWithoutQueuing(t *testing.T) {
	d := New("", nil, nil)
	d.setAvailability(dimmerName, true)
	d.setAvailability(buttonName, true)
	d.setProperties(map[string]dbus.Variant{
		"Mode":       dbus.MakeVariant("dimmer"),
		"State":      dbus.MakeVariant(true),
		"Brightness": dbus.MakeVariant(uint32(50)),
	})

	d.HandleButtonAction(nil, "hold_start", 400)
	if !d.isButtonHolding() {
		t.Fatal("expected button hold to be active after hold_start")
	}

	// External invoke / Configure calls must be immediately rejected with Busy.
	if _, err := d.invoke("TurnOff"); err == nil {
		t.Fatal("expected TurnOff during button hold to be rejected")
	} else if dbusErr := toDBus(err); dbusErr == nil || dbusErr.Name != "org.mixpad.Error.Busy" {
		t.Fatalf("expected org.mixpad.Error.Busy, got %v", dbusErr)
	}

	if err := d.Configure(map[string]dbus.Variant{"Brightness": dbus.MakeVariant(uint32(25))}); err == nil {
		t.Fatal("expected Configure during button hold to be rejected")
	} else if dbusErr := toDBus(err); dbusErr == nil || dbusErr.Name != "org.mixpad.Error.Busy" {
		t.Fatalf("expected org.mixpad.Error.Busy, got %v", dbusErr)
	}

	// Release clears the hold ownership immediately.
	d.HandleButtonAction(nil, "hold_release", 900)
	if d.isButtonHolding() {
		t.Fatal("expected button hold to be cleared after hold_release")
	}
}

func TestHoldDownAtOnePercentTurnsOffAfter1500Ms(t *testing.T) {
	d := New("", nil, nil)
	d.setAvailability(dimmerName, true)
	d.setAvailability(buttonName, true)
	d.setProperties(map[string]dbus.Variant{
		"Mode":       dbus.MakeVariant("dimmer"),
		"State":      dbus.MakeVariant(true),
		"Brightness": dbus.MakeVariant(uint32(95)),
	})

	// Start hold at 95% -> direction "down".
	d.HandleButtonAction(nil, "hold_start", 400)
	if dir := d.Snapshot()["RampDirection"].Value().(string); dir != "down" {
		t.Fatalf("expected ramp direction down, got %q", dir)
	}

	// Simulate reaching 1% at durationMs=1000.
	d.setProperties(map[string]dbus.Variant{"Brightness": dbus.MakeVariant(uint32(1))})
	d.HandleButtonAction(nil, "hold_tick", 1000)
	if !d.Snapshot()["State"].Value().(bool) {
		t.Fatal("light must remain ON when first reaching 1%")
	}

	// Holding for < 1.5s at 1% (e.g. +1400ms -> 2400ms) keeps light ON at 1%.
	d.HandleButtonAction(nil, "hold_tick", 2400)
	if !d.Snapshot()["State"].Value().(bool) {
		t.Fatal("light must remain ON before 1.5s has elapsed at 1%")
	}

	// At >= 1.5s after reaching 1% (2500ms - 1000ms = 1500ms), light turns OFF.
	d.HandleButtonAction(nil, "hold_tick", 2500)
	if d.Snapshot()["State"].Value().(bool) {
		t.Fatal("light must turn OFF after holding at 1% for 1.5s")
	}

	// Releasing after auto-off sets next ramp direction to "up".
	d.HandleButtonAction(nil, "hold_release", 2600)
	if dir := d.Snapshot()["RampDirection"].Value().(string); dir != "up" {
		t.Fatalf("expected ramp direction up after turning off at 1%%, got %q", dir)
	}
}

func TestSwitchModeIgnoresHoldGestures(t *testing.T) {
	d := New("", nil, nil)
	d.setAvailability(dimmerName, true)
	d.setAvailability(buttonName, true)
	d.setProperties(map[string]dbus.Variant{
		"Mode":       dbus.MakeVariant("switch"),
		"State":      dbus.MakeVariant(false),
		"Brightness": dbus.MakeVariant(uint32(0)),
	})

	d.HandleButtonAction(nil, "hold_start", 400)
	if d.isButtonHolding() {
		t.Fatal("isButtonHolding should be false in switch mode")
	}
	if d.Snapshot()["State"].Value().(bool) {
		t.Fatal("switch mode must not turn light ON during hold")
	}
	d.HandleButtonAction(nil, "hold_tick", 1000)
	if d.Snapshot()["State"].Value().(bool) {
		t.Fatal("switch mode must not turn light ON during hold_tick")
	}
	d.HandleButtonAction(nil, "hold_release", 1500)
	if d.Snapshot()["State"].Value().(bool) {
		t.Fatal("switch mode must not turn light ON on hold_release")
	}
}
