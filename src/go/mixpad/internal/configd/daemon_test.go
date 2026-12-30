package configd

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"mixpad/internal/persistconf"
)

func TestDefaultsAndValidation(t *testing.T) {
	dir := t.TempDir()
	var events []string
	d := New(Options{
		ConfDir:   dir,
		SaveDelay: 50 * time.Millisecond,
		OnNamespaceChanged: func(ns string, _ map[string]string) {
			events = append(events, ns)
		},
	})

	dim, err := d.GetNamespace("dimmer")
	if err != nil {
		t.Fatal(err)
	}
	if dim["mode"] != "switch" || dim["min_on"] != "10" || dim["power_on"] != "restore" {
		t.Fatalf("unexpected dimmer defaults: %v", dim)
	}

	coord, err := d.GetNamespace("coordinator")
	if err != nil {
		t.Fatal(err)
	}
	if coord["listen_button"] != "true" || coord["hold_ramp_enabled"] != "true" {
		t.Fatalf("unexpected coordinator defaults: %v", coord)
	}

	// Valid config update persists immediately and emits NamespaceChanged.
	if err := d.Set("dimmer", map[string]string{"mode": "dimmer", "curve": "scurve", "min_on": "15"}); err != nil {
		t.Fatal(err)
	}
	if len(events) != 1 || events[0] != "dimmer" {
		t.Fatalf("expected NamespaceChanged(dimmer), got %v", events)
	}
	disk, err := persistconf.Load(filepath.Join(dir, "dimmer.json"), "mixpad_configd", "dimmer")
	if err != nil || disk["mode"] != "dimmer" || disk["curve"] != "scurve" || disk["min_on"] != "15" {
		t.Fatalf("expected immediate disk save, got %v (err=%v)", disk, err)
	}

	// Invalid updates are rejected atomically.
	bad := []struct {
		ns string
		m  map[string]string
	}{
		{"unknown", map[string]string{"a": "b"}},
		{"dimmer", map[string]string{"unknown_key": "1"}},
		{"dimmer", map[string]string{"mode": "turbo"}},
		{"dimmer", map[string]string{"min_step": "900", "max_step": "200"}},
		{"dimmer", map[string]string{"min_on": "0"}},
		{"display", map[string]string{"night_start": "25:99"}},
		{"display", map[string]string{"button_popup_enabled": "maybe"}},
		{"display", map[string]string{"button_popup_timeout_sec": "0"}},
		{"display", map[string]string{"button_popup_timeout_sec": "301"}},
		{"button", map[string]string{"click_timeout_ms": "50"}},
		{"syslog", map[string]string{"max_severity": "bogus"}},
		{"syslog", map[string]string{"port": "70000"}},
		{"network", map[string]string{"hostname": "bad host!"}},
		{"network", map[string]string{"dhcp": "false", "ip_address": "999.999.999.999"}},
		{"network", map[string]string{"dhcp": "false", "ip_address": "192.168.1.50", "netmask": "invalid"}},
		{"coordinator", map[string]string{"listen_button": "invalid"}},
		{"coordinator", map[string]string{"hold_ramp_enabled": "notabool"}},
		{"bluetooth", map[string]string{"connection_slots": "4"}},
		{"bluetooth", map[string]string{"scan_window_pct": "0"}},
		{"bluetooth", map[string]string{"scan_mode": "fast"}},
		{"bluetooth", map[string]string{"coex_policy": "never"}},
		{"bluetooth", map[string]string{"adv_deny": "AA:BB, not-an-entry"}},
		{"bluetooth", map[string]string{"proxy_enabled": "yes"}},
	}
	for _, tc := range bad {
		if err := d.Set(tc.ns, tc.m); err == nil {
			t.Errorf("expected error for %s %v", tc.ns, tc.m)
		}
	}

	// Verify BuildSyslogdArgs formatting for local-only and remote rsyslog.
	sysCfg, _ := d.GetNamespace("syslog")
	if got := BuildSyslogdArgs(sysCfg); got != "-n -s 5120 -b 2 -l 7" {
		t.Fatalf("unexpected default syslogd args: %q", got)
	}
	if err := d.Set("syslog", map[string]string{
		"enabled":      "true",
		"server":       "192.168.1.50",
		"port":         "514",
		"max_severity": "warning",
	}); err != nil {
		t.Fatal(err)
	}
	sysCfg, _ = d.GetNamespace("syslog")
	if got := BuildSyslogdArgs(sysCfg); got != "-n -s 5120 -b 2 -l 5 -L -R 192.168.1.50:514" {
		t.Fatalf("unexpected remote syslogd args: %q", got)
	}
}

func TestRuntimeKeysAreDebouncedAndRecoveredFromBackup(t *testing.T) {
	dir := t.TempDir()
	d := New(Options{ConfDir: dir, SaveDelay: 60 * time.Millisecond})

	// Initial config write creates dimmer.json
	if err := d.Set("dimmer", map[string]string{"mode": "dimmer"}); err != nil {
		t.Fatal(err)
	}

	// Runtime update (brightness/state only) is debounced, not written immediately.
	if err := d.Set("dimmer", map[string]string{"state": "on", "brightness": "33"}); err != nil {
		t.Fatal(err)
	}
	disk, _ := persistconf.Load(filepath.Join(dir, "dimmer.json"), "mixpad_configd", "dimmer")
	if disk["brightness"] == "33" {
		t.Fatal("runtime brightness change should be debounced, not written immediately")
	}

	time.Sleep(150 * time.Millisecond)
	disk, err := persistconf.Load(filepath.Join(dir, "dimmer.json"), "mixpad_configd", "dimmer")
	if err != nil || disk["brightness"] != "33" || disk["state"] != "on" {
		t.Fatalf("debounced runtime state was not written: %v (err=%v)", disk, err)
	}

	// Corrupt primary dimmer.json and verify recovery from its JSON backup.
	if err := os.WriteFile(filepath.Join(dir, "dimmer.json"), []byte("corrupted\x00data"), 0644); err != nil {
		t.Fatal(err)
	}
	d2 := New(Options{ConfDir: dir})
	dim, _ := d2.GetNamespace("dimmer")
	if dim["mode"] != "dimmer" {
		t.Fatalf("expected recovery from dimmer.json.bak (mode=dimmer), got %v", dim)
	}
}

func TestFlushCommitsDebouncedDimmerStateImmediately(t *testing.T) {
	dir := t.TempDir()
	d := New(Options{ConfDir: dir, SaveDelay: 10 * time.Second})
	if err := d.Set("dimmer", map[string]string{"mode": "dimmer", "curve": "linear"}); err != nil {
		t.Fatal(err)
	}
	if err := d.Set("dimmer", map[string]string{"state": "on", "brightness": "64"}); err != nil {
		t.Fatal(err)
	}

	diskBefore, _ := persistconf.Load(filepath.Join(dir, "dimmer.json"), "mixpad_configd", "dimmer")
	if diskBefore["brightness"] == "64" {
		t.Fatal("expected brightness to remain debounced prior to Flush")
	}

	d.Flush()
	diskAfter, err := persistconf.Load(filepath.Join(dir, "dimmer.json"), "mixpad_configd", "dimmer")
	if err != nil || diskAfter["brightness"] != "64" || diskAfter["state"] != "on" || diskAfter["mode"] != "dimmer" {
		t.Fatalf("Flush did not commit dimmer state immediately: %v (err=%v)", diskAfter, err)
	}

	// Turning OFF in switch mode emits state=off and brightness=0, which must also be accepted and flushed.
	if err := d.Set("dimmer", map[string]string{"mode": "switch", "state": "off", "brightness": "0"}); err != nil {
		t.Fatalf("switch mode off (brightness=0) must be accepted: %v", err)
	}
	d.Flush()
	diskAfterSwitchOff, err := persistconf.Load(filepath.Join(dir, "dimmer.json"), "mixpad_configd", "dimmer")
	if err != nil || diskAfterSwitchOff["brightness"] != "0" || diskAfterSwitchOff["state"] != "off" || diskAfterSwitchOff["mode"] != "switch" {
		t.Fatalf("Flush did not commit switch-off state: %v (err=%v)", diskAfterSwitchOff, err)
	}
}

func TestNightModeScheduleAndTouchWake(t *testing.T) {
	dir := t.TempDir()
	curTime := time.Date(2026, 11, 11, 9, 59, 0, 0, time.UTC)
	var applied []int
	var powerEvents []bool

	d := New(Options{
		ConfDir:      dir,
		NowFunc:      func() time.Time { return curTime },
		WakeDuration: 30 * time.Second,
		WriteBacklightFunc: func(pct int) {
			applied = append(applied, pct)
		},
		OnDisplayPowerChanged: func(asleep bool, _ uint32, _ bool) {
			powerEvents = append(powerEvents, asleep)
		},
	})

	if err := d.Set("system", map[string]string{
		"timezone":    "UTC",
		"ntp_enabled": "true",
		"ntp_servers": "0.pool.ntp.org 1.pool.ntp.org",
	}); err != nil {
		t.Fatal(err)
	}
	if err := d.Set("display", map[string]string{
		"brightness":              "80",
		"night_mode_enabled":      "true",
		"night_start":             "10:00",
		"night_end":               "14:00",
		"night_brightness":        "15",
		"night_screen_off":        "false",
		"night_sleep_timeout_sec": "10",
		"night_wake_on_button":    "true",
	}); err != nil {
		t.Fatal(err)
	}

	// At 09:59 -> daytime brightness (80%)
	d.SyncDisplayBacklight()
	asleep, pct, nightActive := d.GetDisplayPowerState()
	if asleep || pct != 80 || nightActive {
		t.Fatalf("at 09:59 got asleep=%v pct=%d night=%v, want false/80/false", asleep, pct, nightActive)
	}

	// Advance to 10:00 with night_screen_off=false -> uses night_brightness (15%) all the time, stays awake
	curTime = time.Date(2026, 11, 11, 10, 0, 0, 0, time.UTC)
	d.SyncDisplayBacklight()
	asleep, pct, nightActive = d.GetDisplayPowerState()
	if asleep || pct != 15 || !nightActive {
		t.Fatalf("at 10:00 (screen_off=false) got asleep=%v pct=%d night=%v, want false/15/true", asleep, pct, nightActive)
	}

	// Enable turning off LCD completely during night mode (with 12s custom timeout)
	if err := d.Set("display", map[string]string{
		"night_screen_off":        "true",
		"night_sleep_timeout_sec": "12",
		"night_wake_on_button":    "false",
	}); err != nil {
		t.Fatal(err)
	}
	asleep, pct, nightActive = d.GetDisplayPowerState()
	if !asleep || pct != 0 || !nightActive {
		t.Fatalf("with night_screen_off=true got asleep=%v pct=%d night=%v, want true/0/true", asleep, pct, nightActive)
	}

	// Physical button must NOT wake screen when night_wake_on_button=false
	if woken, p := d.WakeDisplay("button"); woken || p != 0 {
		t.Fatalf("button wake should be ignored when night_wake_on_button=false, got woken=%v pct=%d", woken, p)
	}
	if a, p, _ := d.GetDisplayPowerState(); !a || p != 0 {
		t.Fatalf("expected display to remain asleep after ignored button wake, got asleep=%v pct=%d", a, p)
	}

	// Touch wakes screen to night_brightness (15%) for 12s
	woken, wakePct := d.WakeDisplay("touch")
	if !woken || wakePct != 15 {
		t.Fatalf("WakeDisplay(touch) returned woken=%v pct=%d, want true/15", woken, wakePct)
	}

	// Still awake at +8s; touch activity extends timeout by another 12s
	curTime = curTime.Add(8 * time.Second)
	d.SyncDisplayBacklight()
	if a, p, _ := d.GetDisplayPowerState(); a || p != 15 {
		t.Fatalf("expected display awake at +8s, got asleep=%v pct=%d", a, p)
	}
	d.TouchDisplayActivity()

	// Still awake +10s after activity (total +18s since initial wake)
	curTime = curTime.Add(10 * time.Second)
	d.SyncDisplayBacklight()
	if a, p, _ := d.GetDisplayPowerState(); a || p != 15 {
		t.Fatalf("expected display awake +10s after activity, got asleep=%v pct=%d", a, p)
	}

	// Returns to sleep +3s later (13s after last activity > 12s)
	curTime = curTime.Add(3 * time.Second)
	d.SyncDisplayBacklight()
	if a, p, n := d.GetDisplayPowerState(); !a || p != 0 || !n {
		t.Fatalf("expected display asleep again after timeout, got asleep=%v pct=%d night=%v", a, p, n)
	}

	// Enable wake on button and confirm button wakes screen to 15%
	if err := d.Set("display", map[string]string{"night_wake_on_button": "true"}); err != nil {
		t.Fatal(err)
	}
	if woken, p := d.WakeDisplay("button"); !woken || p != 15 {
		t.Fatalf("expected button wake to succeed when enabled, got woken=%v pct=%d", woken, p)
	}

	// Overnight window check: 22:00..07:00
	if !IsNightWindowActive(time.Date(2026, 11, 11, 23, 30, 0, 0, time.UTC), "22:00", "07:00") {
		t.Fatal("23:30 should be inside 22:00..07:00")
	}
	if !IsNightWindowActive(time.Date(2026, 11, 12, 6, 59, 0, 0, time.UTC), "22:00", "07:00") {
		t.Fatal("06:59 should be inside 22:00..07:00")
	}
	if IsNightWindowActive(time.Date(2026, 11, 12, 7, 0, 0, 0, time.UTC), "22:00", "07:00") {
		t.Fatal("07:00 should be outside 22:00..07:00")
	}

	if len(applied) == 0 || len(powerEvents) == 0 {
		t.Fatalf("expected backlight writes and power events, got applied=%v events=%v", applied, powerEvents)
	}
}

// A button press that wakes the display ends the deghoster; one on an awake screen, or one night_wake_on_button
// ignores, leaves it running.
func TestButtonWakeEndsTheDeghoster(t *testing.T) {
	curTime := time.Date(2026, 11, 11, 12, 0, 0, 0, time.UTC)
	d := New(Options{
		ConfDir:            t.TempDir(),
		NowFunc:            func() time.Time { return curTime },
		WakeDuration:       10 * time.Second,
		WriteBacklightFunc: func(int) {},
	})
	set := func(kv map[string]string) {
		t.Helper()
		if err := d.Set("display", kv); err != nil {
			t.Fatal(err)
		}
	}
	running := func() bool {
		t.Helper()
		cfg, err := d.GetNamespace("display")
		if err != nil {
			t.Fatal(err)
		}
		return cfg["lcd_deghoster"] == "true"
	}
	set(map[string]string{"brightness": "80", "night_wake_on_button": "true", "lcd_deghoster": "true"})
	d.SyncDisplayBacklight()

	d.ButtonPressed()
	if !running() {
		t.Fatal("a button press on an awake screen must not end the deghoster")
	}

	set(map[string]string{"night_wake_on_button": "false"})
	d.SleepDisplay()
	d.ButtonPressed()
	if a, _, _ := d.GetDisplayPowerState(); !a || !running() {
		t.Fatalf("an ignored button press must leave the screen asleep and the deghoster running, got asleep=%v running=%v", a, running())
	}

	set(map[string]string{"night_wake_on_button": "true"})
	d.ButtonPressed()
	if a, _, _ := d.GetDisplayPowerState(); a || running() {
		t.Fatalf("a button wake must wake the screen and end the deghoster, got asleep=%v running=%v", a, running())
	}
}

// Something else (the recovery LCD during an update) can turn the backlight on while configd still holds "asleep, 0%".
// SyncDisplayBacklight, which only writes when its own level changes, never undoes it; ReapplyDisplayBacklight does.
func TestReapplyDisplayBacklightRewritesHardware(t *testing.T) {
	dir := t.TempDir()
	curTime := time.Date(2026, 11, 11, 23, 0, 0, 0, time.UTC)
	var applied []int
	var events []bool

	d := New(Options{
		ConfDir:      dir,
		NowFunc:      func() time.Time { return curTime },
		WakeDuration: 10 * time.Second,
		WriteBacklightFunc: func(pct int) {
			applied = append(applied, pct)
		},
		OnDisplayPowerChanged: func(asleep bool, _ uint32, _ bool) {
			events = append(events, asleep)
		},
	})
	if err := d.Set("display", map[string]string{
		"brightness":              "80",
		"night_mode_enabled":      "true",
		"night_start":             "22:00",
		"night_end":               "07:00",
		"night_brightness":        "20",
		"night_screen_off":        "true",
		"night_sleep_timeout_sec": "10",
		"night_wake_on_button":    "true",
	}); err != nil {
		t.Fatal(err)
	}

	d.SyncDisplayBacklight()
	if asleep, pct, night := d.GetDisplayPowerState(); !asleep || pct != 0 || !night {
		t.Fatalf("at 23:00 got asleep=%v pct=%d night=%v, want true/0/true", asleep, pct, night)
	}
	writes := len(applied)
	if writes == 0 || applied[writes-1] != 0 {
		t.Fatalf("expected the backlight to have been written to 0, got %v", applied)
	}

	// Nothing changed for configd, so a plain sync writes nothing: this is the bug.
	d.SyncDisplayBacklight()
	if len(applied) != writes {
		t.Fatalf("a sync with no change should not write the backlight, got %v", applied)
	}

	// Reapplying writes it again, and reports the same state.
	eventsBefore := len(events)
	asleep, pct, night := d.ReapplyDisplayBacklight()
	if !asleep || pct != 0 || !night {
		t.Fatalf("ReapplyDisplayBacklight returned asleep=%v pct=%d night=%v, want true/0/true", asleep, pct, night)
	}
	if len(applied) != writes+1 || applied[len(applied)-1] != 0 {
		t.Fatalf("expected one more write of 0, got %v", applied)
	}
	if len(events) != eventsBefore {
		t.Fatalf("a reapply that changes no state should not emit DisplayPowerChanged, got %d new events", len(events)-eventsBefore)
	}
}

// The device name (system.device_name) is what Home Assistant names the device and its entities after; it may be
// empty (the device then names itself from its MAC), and otherwise must be a short printable string.
func TestDeviceNameSetting(t *testing.T) {
	d := New(Options{ConfDir: t.TempDir(), SaveDelay: 50 * time.Millisecond})

	sys, err := d.GetNamespace("system")
	if err != nil {
		t.Fatal(err)
	}
	if name, ok := sys["device_name"]; !ok || name != "" {
		t.Fatalf("device_name should exist and default to empty, got %q (present: %v)", name, ok)
	}

	if err := d.Set("system", map[string]string{"device_name": "Cuisine"}); err != nil {
		t.Fatalf("a plain name was refused: %v", err)
	}
	if err := d.Set("system", map[string]string{"device_name": "Salle à manger ✓"}); err != nil {
		t.Fatalf("a name with accents was refused: %v", err)
	}
	if err := d.Set("system", map[string]string{"device_name": ""}); err != nil {
		t.Fatalf("clearing the name was refused: %v", err)
	}
	for name, bad := range map[string]string{
		"too long":      strings.Repeat("a", 65),
		"control chars": "Kitchen\nBedroom",
		"tab":           "Kit\tchen",
	} {
		if err := d.Set("system", map[string]string{"device_name": bad}); err == nil {
			t.Errorf("%s: %q was accepted", name, bad)
		}
	}
	sys, _ = d.GetNamespace("system")
	if sys["device_name"] != "" {
		t.Fatalf("a refused name changed the setting: %q", sys["device_name"])
	}
}

// The minimum and maximum number of seconds between two reports of each sensor to Home Assistant.
func TestHomeAssistantSensorIntervals(t *testing.T) {
	d := New(Options{ConfDir: t.TempDir(), SaveDelay: 50 * time.Millisecond})

	ha, err := d.GetNamespace("homeassistant")
	if err != nil {
		t.Fatal(err)
	}
	for _, sn := range []string{"power", "voltage", "current", "energy", "illuminance", "wifi_signal", "soc_temperature"} {
		if ha[sn+"_min_sec"] == "" || ha[sn+"_max_sec"] == "" {
			t.Errorf("%s has no default interval: %v", sn, ha)
		}
	}
	if ha["power_min_sec"] != "10" || ha["power_max_sec"] != "30" {
		t.Fatalf("power defaults = %s..%s, want 10..30 (the dimmer measures it every 10 s)", ha["power_min_sec"], ha["power_max_sec"])
	}

	// Both ends are set together, as the web console does.
	if err := d.Set("homeassistant", map[string]string{"power_min_sec": "0", "power_max_sec": "5"}); err != nil {
		t.Fatalf("0..5 refused: %v", err)
	}
	if err := d.Set("homeassistant", map[string]string{"power_min_sec": "3600", "power_max_sec": "3600"}); err != nil {
		t.Fatalf("3600..3600 refused: %v", err)
	}
	for name, bad := range map[string]map[string]string{
		"max below 5":              {"power_max_sec": "4", "power_min_sec": "0"},
		"max above 3600":           {"power_max_sec": "3601"},
		"min above 3600":           {"power_min_sec": "3601", "power_max_sec": "3600"},
		"negative":                 {"voltage_min_sec": "-1"},
		"not a number":             {"voltage_max_sec": "soon"},
		"min above its max":        {"current_min_sec": "40", "current_max_sec": "30"},
		"max below its min":        {"energy_min_sec": "20", "energy_max_sec": "10"},
		"min above the stored max": {"illuminance_min_sec": "31"}, // its max is still 30
	} {
		if err := d.Set("homeassistant", bad); err == nil {
			t.Errorf("%s: %v was accepted", name, bad)
		}
	}
	ha, _ = d.GetNamespace("homeassistant")
	if ha["power_min_sec"] != "3600" || ha["current_min_sec"] != "10" || ha["illuminance_min_sec"] != "5" {
		t.Fatalf("a refused change altered the settings: %v", ha)
	}
}

// The change that is reported to Home Assistant at once is at least the sensor's minimum delta, in its own unit.
func TestHomeAssistantSensorDeltas(t *testing.T) {
	d := New(Options{ConfDir: t.TempDir(), SaveDelay: 50 * time.Millisecond})

	ha, err := d.GetNamespace("homeassistant")
	if err != nil {
		t.Fatal(err)
	}
	for sn, want := range map[string]string{
		"power": "0.02", "voltage": "0.2", "current": "0.005", "energy": "0.001",
		"illuminance": "1", "wifi_signal": "3", "soc_temperature": "1",
	} {
		if ha[sn+"_delta"] != want {
			t.Errorf("%s default delta = %s, want %s", sn, ha[sn+"_delta"], want)
		}
	}
	// The percentage that used to be a setting is gone.
	for key := range ha {
		if strings.HasSuffix(key, "_delta_pct") {
			t.Errorf("%s is still a setting", key)
		}
	}
	if len(ha) != 21 {
		t.Errorf("the namespace has %d keys, want 21 (7 sensors x min, max, delta)", len(ha))
	}

	for _, ok := range []map[string]string{
		{"power_delta": "0.015"},
		{"power_delta": "0"}, // every change counts
		{"voltage_delta": "100000"},
		{"energy_delta": " 0.5 "},
	} {
		if err := d.Set("homeassistant", ok); err != nil {
			t.Errorf("%v refused: %v", ok, err)
		}
	}
	for name, bad := range map[string]map[string]string{
		"negative delta":  {"power_delta": "-0.1"},
		"not a number":    {"power_delta": "lots"},
		"empty":           {"current_delta": ""},
		"NaN":             {"power_delta": "NaN"},
		"infinite":        {"power_delta": "Inf"},
		"too big a delta": {"power_delta": "100001"},
	} {
		if err := d.Set("homeassistant", bad); err == nil {
			t.Errorf("%s: %v was accepted", name, bad)
		}
	}
	ha, _ = d.GetNamespace("homeassistant")
	if ha["power_delta"] != "0" || ha["voltage_delta"] != "100000" {
		t.Fatalf("a refused change altered the settings: %v", ha)
	}
}

// The hostname comes from the device name (system.device_name), and syslog writes it as the host of every line.
func TestHostnameFollowsTheDeviceName(t *testing.T) {
	const mac = "00:11:22:12:34:56"
	for _, c := range []struct{ name, deviceName, want string }{
		{"nothing set: the default name", "", "OpenMixPad-123456"},
		{"a device name", "Salle à manger", "Salle-a-manger"},
		{"a blank name is not a name", "   ", "OpenMixPad-123456"},
		{"a name with nothing usable in it uses the default hostname", "リビング", "OpenMixPad-123456"},
	} {
		t.Run(c.name, func(t *testing.T) {
			got := HostnameFor(map[string]map[string]string{"system": {"device_name": c.deviceName}}, mac)
			if got != c.want {
				t.Fatalf("HostnameFor = %q, want %q", got, c.want)
			}
		})
	}
}

// A syslog name of its own was a setting for a while: a file that still has it must load, and the key must be gone.
func TestAnOldSyslogFileWithAHostnameStillLoads(t *testing.T) {
	dir := t.TempDir()
	d := New(Options{ConfDir: dir, SaveDelay: 20 * time.Millisecond})
	if err := d.Set("syslog", map[string]string{"server": "10.0.0.9"}); err != nil {
		t.Fatal(err)
	}
	d.Flush()

	path := filepath.Join(dir, "syslog.json")
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var doc map[string]any
	if err := json.Unmarshal(raw, &doc); err != nil {
		t.Fatal(err)
	}
	doc["data"].(map[string]any)["hostname"] = "old-syslog-name"
	raw, _ = json.Marshal(doc)
	if err := os.WriteFile(path, raw, 0o644); err != nil {
		t.Fatal(err)
	}

	d2 := New(Options{ConfDir: dir, SaveDelay: 20 * time.Millisecond})
	sys, err := d2.GetNamespace("syslog")
	if err != nil {
		t.Fatal(err)
	}
	if sys["server"] != "10.0.0.9" {
		t.Fatalf("the other settings were lost: %v", sys)
	}
	if _, ok := sys["hostname"]; ok {
		t.Fatalf("syslog.hostname is back: %v", sys)
	}
}

// Devices already in service have a hostname in network.json. It is no longer a setting: reading the file must not
// fail, must keep the other settings, and must not bring the key back.
func TestAnOldNetworkFileWithAHostnameStillLoads(t *testing.T) {
	dir := t.TempDir()
	d := New(Options{ConfDir: dir, SaveDelay: 20 * time.Millisecond})
	if err := d.Set("network", map[string]string{"dns": "9.9.9.9"}); err != nil {
		t.Fatal(err)
	}
	d.Flush()

	path := filepath.Join(dir, "network.json")
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var doc map[string]any
	if err := json.Unmarshal(raw, &doc); err != nil {
		t.Fatal(err)
	}
	doc["data"].(map[string]any)["hostname"] = "old-name"
	raw, _ = json.Marshal(doc)
	if err := os.WriteFile(path, raw, 0o644); err != nil {
		t.Fatal(err)
	}

	d2 := New(Options{ConfDir: dir, SaveDelay: 20 * time.Millisecond})
	net, err := d2.GetNamespace("network")
	if err != nil {
		t.Fatal(err)
	}
	if net["dns"] != "9.9.9.9" {
		t.Fatalf("the other settings were lost: %v", net)
	}
	if _, ok := net["hostname"]; ok {
		t.Fatalf("network.hostname is back: %v", net)
	}
	if err := d2.Set("network", map[string]string{"hostname": "x"}); err == nil {
		// Unknown keys are refused or ignored; either way the namespace must not hold one.
		if again, _ := d2.GetNamespace("network"); again["hostname"] != "" {
			t.Fatalf("a hostname was stored in network: %v", again)
		}
	}
}

// Which Home Assistant instance the device is associated with: empty (none) or an id, with a name.
func TestHALinkSetting(t *testing.T) {
	d := New(Options{ConfDir: t.TempDir(), SaveDelay: 20 * time.Millisecond})
	link, err := d.GetNamespace("ha_link")
	if err != nil {
		t.Fatal(err)
	}
	if link["instance_id"] != "" || link["instance_name"] != "" || link["ha_token"] != "" || link["instance_language"] != "" || len(link) != 4 {
		t.Fatalf("a new device is not associated: %v", link)
	}

	if err := d.Set("ha_link", map[string]string{"instance_id": "0123456789abcdef0123456789ABCDEF", "instance_name": "Maison ✓"}); err != nil {
		t.Fatalf("a real instance id and a name with an accent were refused: %v", err)
	}
	if err := d.Set("ha_link", map[string]string{"instance_id": "", "instance_name": ""}); err != nil {
		t.Fatalf("clearing the association was refused: %v", err)
	}
	for name, bad := range map[string]map[string]string{
		"a space in the id":       {"instance_id": "has space", "instance_name": "x"},
		"a slash in the id":       {"instance_id": "a/b", "instance_name": "x"},
		"an id that is too long":  {"instance_id": strings.Repeat("a", 65), "instance_name": "x"},
		"a name that is too long": {"instance_id": "abc", "instance_name": strings.Repeat("n", 65)},
		"a control character":     {"instance_id": "abc", "instance_name": "a\nb"},
		"a name without an id":    {"instance_id": "", "instance_name": "Maison"},
	} {
		if err := d.Set("ha_link", bad); err == nil {
			t.Errorf("%s: %v was accepted", name, bad)
		}
	}
	link, _ = d.GetNamespace("ha_link")
	if link["instance_id"] != "" {
		t.Fatalf("a refused change altered the link: %v", link)
	}
}

// Resetting the Home Assistant update settings must not drop the association: they are different namespaces.
func TestResettingTheIntervalsKeepsTheAssociation(t *testing.T) {
	d := New(Options{ConfDir: t.TempDir(), SaveDelay: 20 * time.Millisecond})
	if err := d.Set("ha_link", map[string]string{"instance_id": "abc123", "instance_name": "Maison"}); err != nil {
		t.Fatal(err)
	}
	if err := d.Set("homeassistant", map[string]string{"power_min_sec": "20", "power_max_sec": "40"}); err != nil {
		t.Fatal(err)
	}
	if err := d.ResetNamespace("homeassistant"); err != nil {
		t.Fatal(err)
	}
	link, _ := d.GetNamespace("ha_link")
	if link["instance_id"] != "abc123" || link["instance_name"] != "Maison" {
		t.Fatalf("the association was lost: %v", link)
	}
	ha, _ := d.GetNamespace("homeassistant")
	if ha["power_min_sec"] != "10" {
		t.Fatalf("the intervals were not reset: %v", ha)
	}
}

// A new or reset device has page 0 only: the performance test page is no longer in the default layout, but a layout that
// asks for it (a device that already had it) is still accepted.
func TestUIDefaultHasNoPerformanceTestPage(t *testing.T) {
	d := New(Options{ConfDir: t.TempDir(), SaveDelay: 20 * time.Millisecond})
	ui, err := d.GetNamespace("ui")
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.TrimSpace(ui["pages"]); got != "[]" {
		t.Fatalf("default ui.pages = %q, want []", got)
	}
	if err := validateUI(ui); err != nil {
		t.Fatalf("the default ui namespace does not validate: %v", err)
	}
	perf := `[{"id":"page_perf","title":"Perf Test","layout":"test_slider","justify":"top","slots":[]}]`
	if err := d.Set("ui", map[string]string{"pages": perf}); err != nil {
		t.Fatalf("a layout with the performance test page is no longer accepted: %v", err)
	}
}

func TestUIPagesValidation(t *testing.T) {
	d := New(Options{ConfDir: t.TempDir(), SaveDelay: 20 * time.Millisecond})

	// Valid combinations: 3 small, 1 small + 1 medium, 1 large
	valid := `[{"id":"p1","title":"Three Small","layout":"widgets","slots":[{"widget_type":"ha_sensor","size":"small","title":"A"},{"widget_type":"ha_control","size":"small","title":"B"},{"widget_type":"local_sensor","entity_id":"openmixpad.power","size":"small","title":"C"}]},{"id":"p2","title":"Small + Med","layout":"widgets","slots":[{"widget_type":"ha_control","size":"small","title":"D"},{"widget_type":"ha_sensor","size":"medium","title":"E"}]},{"id":"p3","title":"Large","layout":"widgets","slots":[{"widget_type":"ha_control","size":"large","title":"F"}]}]`
	if err := d.Set("ui", map[string]string{"pages": valid}); err != nil {
		t.Fatalf("valid ui.pages rejected: %v", err)
	}

	// Over capacity: medium + medium = 4 units > 3
	overCap := `[{"id":"p1","title":"Too Big","layout":"widgets","slots":[{"widget_type":"ha_sensor","size":"medium","title":"A"},{"widget_type":"ha_control","size":"medium","title":"B"}]}]`
	if err := d.Set("ui", map[string]string{"pages": overCap}); err == nil {
		t.Fatal("expected over-capacity ui.pages to be rejected")
	}

	// Invalid and legacy widget_types
	for _, legacy := range []string{"bogus", "sensor", "main_switch", "local_media_player", "control", "switch", "light", "climate", "cover"} {
		badType := fmt.Sprintf(`[{"id":"p1","title":"Bad","layout":"widgets","slots":[{"widget_type":%q,"size":"small","title":"A"}]}]`, legacy)
		if err := d.Set("ui", map[string]string{"pages": badType}); err == nil {
			t.Fatalf("expected widget_type %q to be rejected", legacy)
		}
	}
	// Invalid entity_id on local_control / local_sensor
	for _, badLocal := range []string{
		`[{"id":"p1","title":"Bad","layout":"widgets","slots":[{"widget_type":"local_control","entity_id":"","size":"small"}]}]`,
		`[{"id":"p1","title":"Bad","layout":"widgets","slots":[{"widget_type":"local_control","entity_id":"light.kitchen","size":"small"}]}]`,
		`[{"id":"p1","title":"Bad","layout":"widgets","slots":[{"widget_type":"local_sensor","entity_id":"sensor.temp","size":"small"}]}]`,
	} {
		if err := d.Set("ui", map[string]string{"pages": badLocal}); err == nil {
			t.Fatalf("expected invalid local entity_id to be rejected: %s", badLocal)
		}
	}

	// Invalid justify
	badJustify := `[{"id":"p1","title":"Bad","layout":"widgets","justify":"diagonal","slots":[]}]`
	if err := d.Set("ui", map[string]string{"pages": badJustify}); err == nil {
		t.Fatal("expected invalid justify to be rejected")
	}

	// Page cap: 9 extra pages (10 total including main page) allowed; 10 extra pages rejected.
	ninePages := make([]string, 9)
	for i := range ninePages {
		ninePages[i] = fmt.Sprintf(`{"id":"p%d","title":"Page %d","layout":"widgets","slots":[]}`, i+1, i+1)
	}
	if err := d.Set("ui", map[string]string{"pages": "[" + strings.Join(ninePages, ",") + "]"}); err != nil {
		t.Fatalf("9 extra ui.pages rejected: %v", err)
	}
	tenPages := append(ninePages, `{"id":"p10","title":"Page 10","layout":"widgets","slots":[]}`)
	if err := d.Set("ui", map[string]string{"pages": "[" + strings.Join(tenPages, ",") + "]"}); err == nil {
		t.Fatal("expected >9 extra ui.pages (11 total) to be rejected")
	}

	// The local light widget (local_control + openmixpad.light) is optional and repeatable, and allowed on any page, Page 0 included.
	noLight := `{"id":"page_0","title":"","layout":"widgets","justify":"center","slots":[{"widget_type":"ha_sensor","size":"small","title":"T"}]}`
	if err := d.Set("ui", map[string]string{"pages": valid, "main_page": noLight}); err != nil {
		t.Fatalf("main_page without a light widget rejected: %v", err)
	}
	emptyMain := `{"id":"page_0","title":"","layout":"widgets","justify":"center","slots":[]}`
	if err := d.Set("ui", map[string]string{"pages": valid, "main_page": emptyMain}); err != nil {
		t.Fatalf("an empty main_page rejected: %v", err)
	}
	twoLights := `{"id":"page_0","title":"","layout":"widgets","justify":"split","slots":[{"entity_id":"openmixpad.light","widget_type":"local_control","size":"medium","title":""},{"entity_id":"openmixpad.light","widget_type":"local_control","size":"small","title":"","accent":"sky"}]}`
	if err := d.Set("ui", map[string]string{"pages": valid, "main_page": twoLights}); err != nil {
		t.Fatalf("two light widgets on main_page rejected: %v", err)
	}
	lightOnExtra := `[{"id":"p1","title":"Lights","layout":"widgets","slots":[{"entity_id":"openmixpad.light","widget_type":"local_control","size":"small","title":""},{"entity_id":"openmixpad.light","widget_type":"local_control","size":"small","title":""},{"widget_type":"ha_sensor","size":"small","title":"T"}]}]`
	if err := d.Set("ui", map[string]string{"pages": lightOnExtra}); err != nil {
		t.Fatalf("light widgets on an extra page rejected: %v", err)
	}
	localMediaPage := `[{"id":"p1","title":"Media","layout":"widgets","slots":[{"entity_id":"openmixpad.media_player","widget_type":"local_control","size":"medium","title":"Speaker","accent":"emerald"},{"entity_id":"openmixpad.media_player","widget_type":"local_control","size":"small","title":""}]}]`
	if err := d.Set("ui", map[string]string{"pages": localMediaPage}); err != nil {
		t.Fatalf("local_control media_player widgets rejected: %v", err)
	}
	// Still limited by the page's 3 units, whatever the widget.
	fourLights := `[{"id":"p1","title":"Too many","layout":"widgets","slots":[{"entity_id":"openmixpad.light","widget_type":"local_control","size":"medium","title":""},{"entity_id":"openmixpad.light","widget_type":"local_control","size":"medium","title":""}]}]`
	if err := d.Set("ui", map[string]string{"pages": fourLights}); err == nil {
		t.Fatal("expected light widgets over 3 units to be rejected")
	}

	badAccent := `[{"id":"p1","title":"Bad","layout":"widgets","slots":[{"widget_type":"ha_sensor","size":"small","title":"A","accent":"neon_green"}]}]`
	if err := d.Set("ui", map[string]string{"pages": badAccent}); err == nil {
		t.Fatal("expected invalid accent to be rejected")
	}

	for size, layouts := range uiSlotLayouts {
		for _, layout := range layouts {
			page := fmt.Sprintf(`[{"id":"p1","title":"L","layout":"widgets","slots":[{"widget_type":"ha_sensor","size":%q,"title":"A","layout":%q}]}]`, size, layout)
			if err := d.Set("ui", map[string]string{"pages": page}); err != nil {
				t.Fatalf("layout %s rejected for %s: %v", layout, size, err)
			}
		}
	}
	for _, slot := range []string{`"size":"small","layout":"giant"`, `"size":"large","layout":"row"`, `"layout":"table"`, `"size":"medium","layout":"sideways"`} {
		page := `[{"id":"p1","title":"L","layout":"widgets","slots":[{"widget_type":"ha_sensor","title":"A",` + slot + `}]}]`
		if err := d.Set("ui", map[string]string{"pages": page}); err == nil {
			t.Fatalf("expected the layout to be rejected: %s", slot)
		}
	}

	hexAccent := `[{"id":"p1","title":"Hex","layout":"widgets","slots":[{"widget_type":"ha_sensor","size":"small","title":"A","accent":"#1E90FF"}]}]`
	if err := d.Set("ui", map[string]string{"pages": hexAccent}); err != nil {
		t.Fatalf("valid hex accent rejected: %v", err)
	}

	validPresets := `[{"id":"coral","name":"Coral","color":"#ff6b6b"},{"id":"slate","name":"Slate","color":"#64748b"}]`
	if err := d.Set("ui", map[string]string{"color_presets": validPresets}); err != nil {
		t.Fatalf("valid color_presets rejected: %v", err)
	}
	if err := d.Set("ui", map[string]string{"color_presets": `[]`}); err != nil {
		t.Fatalf("empty color_presets array rejected: %v", err)
	}

	validBundles := `{"camera.front":{"show_on_3u":true,"slots":[{"entity_id":"light.porch","label":"Porch"},{"entity_id":"lock.front_door"}]}}`
	if err := d.Set("ui", map[string]string{"camera_bundles": validBundles}); err != nil {
		t.Fatalf("valid camera_bundles rejected: %v", err)
	}
	if err := d.Set("ui", map[string]string{"camera_bundles": `{"camera.front":{"slots":[{"entity_id":"light.a"},{"entity_id":"light.b"},{"entity_id":"light.c"}]}}`}); err == nil {
		t.Fatal("expected >2 slots in camera_bundles to be rejected")
	}
	if err := d.Set("ui", map[string]string{"camera_bundles": `{"not_an_entity":{"slots":[{"entity_id":"light.a"}]}}`}); err == nil {
		t.Fatal("expected invalid entity_id key in camera_bundles to be rejected")
	}
	for name, bad := range map[string]string{
		"not json":      `{`,
		"empty id":      `[{"id":"","name":"X","color":"#112233"}]`,
		"duplicate id":  `[{"id":"a","name":"A","color":"#112233"},{"id":"A","name":"B","color":"#445566"}]`,
		"empty name":    `[{"id":"a","name":"  ","color":"#112233"}]`,
		"invalid color": `[{"id":"a","name":"A","color":"sky"}]`,
	} {
		if err := d.Set("ui", map[string]string{"color_presets": bad}); err == nil {
			t.Errorf("%s: expected invalid color_presets to be rejected", name)
		}
	}
}

func TestUIColorRulesValidation(t *testing.T) {
	slot := func(widgetType, colors string) []byte {
		return []byte(`{"widget_type":"` + widgetType + `","size":"small","entity_id":"sensor.x","colors":` + colors + `}`)
	}
	ok := []string{
		`{"bands":[{"color":"emerald"}]}`,
		`{"bands":[{"color":"emerald"},{"at":12,"color":"#FFD60A"},{"at":35.4,"color":"rose"}],"tint":true}`,
		`{"bands":[{"color":"rose"},{"at":-5,"color":"sky"},{"at":0,"color":"emerald"}]}`,
	}
	for _, c := range ok {
		if err := ValidateWidgetSlot(slot("ha_sensor", c)); err != nil {
			t.Errorf("%s rejected: %v", c, err)
		}
	}
	bad := map[string]string{
		"no bands":            `{"bands":[]}`,
		"seven bands":         `{"bands":[{"color":"sky"},{"at":1,"color":"sky"},{"at":2,"color":"sky"},{"at":3,"color":"sky"},{"at":4,"color":"sky"},{"at":5,"color":"sky"},{"at":6,"color":"sky"}]}`,
		"first band has at":   `{"bands":[{"at":1,"color":"sky"}]}`,
		"later band no at":    `{"bands":[{"color":"sky"},{"color":"rose"}]}`,
		"at not increasing":   `{"bands":[{"color":"sky"},{"at":5,"color":"rose"},{"at":5,"color":"amber"}]}`,
		"at decreasing":       `{"bands":[{"color":"sky"},{"at":5,"color":"rose"},{"at":2,"color":"amber"}]}`,
		"auto is not a color": `{"bands":[{"color":""}]}`,
		"default not a color": `{"bands":[{"color":"default"}]}`,
		"unknown color":       `{"bands":[{"color":"neon_green"}]}`,
		"huge at":             `{"bands":[{"color":"sky"},{"at":1e300,"color":"rose"}]}`,
	}
	for name, c := range bad {
		if err := ValidateWidgetSlot(slot("ha_sensor", c)); err == nil {
			t.Errorf("%s: %s was accepted", name, c)
		}
	}
	// Sensor, ha_control, and local_sensor widgets may have colour rules; local_control may not.
	if err := ValidateWidgetSlot(slot("ha_control", `{"bands":[{"color":"sky"}]}`)); err != nil {
		t.Errorf("colors on ha_control rejected: %v", err)
	}
	if err := ValidateWidgetSlot([]byte(`{"widget_type":"local_control","entity_id":"openmixpad.light","size":"small","colors":{"bands":[{"color":"sky"}]}}`)); err == nil {
		t.Error("colors on local_control was accepted")
	}
}

func TestUIColourStatesValidation(t *testing.T) {
	slot := func(entity, colors string) []byte {
		return []byte(`{"widget_type":"ha_sensor","size":"small","entity_id":"` + entity + `","colors":` + colors + `}`)
	}
	ok := map[string][]string{
		"binary_sensor.door":  {`{"states":{"on":"rose","off":"emerald"}}`, `{"states":{"on":"#FF6600"},"tint":true}`, `{"states":{"off":"sky"}}`},
		"input_boolean.guest": {`{"states":{"on":"amber","off":"violet"}}`},
		"siren.alarm":         {`{"states":{"on":"rose"}}`},
		"remote.tv":           {`{"states":{"on":"sky","off":"cyan"}}`},
		"update.core":         {`{"states":{"on":"amber","off":"emerald","installing":"sky"}}`},
		"sensor.mode":         {`{"states":{"charging":"emerald","idle":"sky","Fully Charged":"cyan"}}`}, // an enum sensor's options
		"sensor.temp":         {`{"bands":[{"color":"sky"},{"at":20,"color":"rose"}]}`, `{"bands":[{"color":"sky"},{"at":20,"color":"rose"}],"source":"state"}`},
		"air_quality.home":    {`{"bands":[{"color":"emerald"},{"at":10,"color":"rose"}]}`},
		// the cards of their own (phase 2)
		"lock.front":              {`{"states":{"locked":"emerald","unlocked":"rose","jammed":"#FF0000"}}`},
		"cover.garage":            {`{"states":{"open":"amber","closed":"emerald","opening":"sky","closing":"cyan"}}`},
		"valve.water":             {`{"states":{"open":"sky","closed":"violet"}}`},
		"alarm_control_panel.pad": {`{"states":{"disarmed":"emerald","armed_away":"rose","triggered":"#FF0000","pending":"amber"}}`},
		"vacuum.robot":            {`{"states":{"cleaning":"sky","docked":"emerald","error":"rose"}}`},
		"lawn_mower.mower":        {`{"states":{"mowing":"emerald","error":"rose"}}`},
		"media_player.tv":         {`{"states":{"playing":"emerald","paused":"amber","off":"violet"}}`},
		"person.me":               {`{"states":{"home":"emerald","not_home":"amber","other":"sky"}}`},
		"device_tracker.phone":    {`{"states":{"home":"emerald","other":"sky"}}`},
		"camera.porch":            {`{"states":{"idle":"sky","recording":"rose","streaming":"emerald"}}`},
		"calendar.family":         {`{"states":{"on":"amber","off":"violet"}}`},
		// bands on another reading, and states beside them (phase 3)
		"climate.ecobee":     {`{"states":{"heating":"rose","cooling":"sky","heat":"amber"}}`, `{"bands":[{"color":"sky"},{"at":18,"color":"emerald"},{"at":26,"color":"rose"}],"source":"current_temperature"}`, `{"states":{"idle":"violet"},"bands":[{"color":"sky"},{"at":21,"color":"rose"}],"source":"temperature"}`},
		"fan.living":         {`{"states":{"on":"emerald","off":"violet"}}`, `{"bands":[{"color":"sky"},{"at":50,"color":"rose"}],"source":"percentage"}`},
		"humidifier.bedroom": {`{"states":{"humidifying":"sky","drying":"amber"}}`, `{"bands":[{"color":"rose"},{"at":30,"color":"emerald"},{"at":60,"color":"sky"}],"source":"current_humidity"}`},
		"water_heater.tank":  {`{"states":{"eco":"emerald","performance":"rose"}}`, `{"bands":[{"color":"sky"},{"at":45,"color":"rose"}],"source":"current_temperature"}`},
		"cover.garage2":      {`{"bands":[{"color":"rose"},{"at":50,"color":"emerald"}],"source":"current_position"}`},
		"valve.water2":       {`{"bands":[{"color":"rose"},{"at":50,"color":"emerald"}],"source":"current_position"}`},
		"geo_location.quake": {`{"bands":[{"color":"rose"},{"at":50,"color":"emerald"}]}`, `{"states":{"Advice":"sky","Emergency Warning":"rose"},"tint":true}`, `{"bands":[{"color":"rose"},{"at":50,"color":"sky"}],"states":{"Watch and Act":"amber"}}`},
		"todo.shopping":      {`{"states":{"open":"sky","overdue":"rose","done":"emerald"}}`},
		"air_quality.co2":    {`{"bands":[{"color":"emerald"},{"at":1000,"color":"rose"}],"source":"carbon_dioxide"}`, `{"bands":[{"color":"emerald"},{"at":10,"color":"rose"}],"source":"state"}`},
	}
	for entity, list := range ok {
		for _, c := range list {
			if err := ValidateWidgetSlot(slot(entity, c)); err != nil {
				t.Errorf("%s %s rejected: %v", entity, c, err)
			}
		}
	}
	bad := map[string][2]string{
		"unavailable is never coloured":      {"binary_sensor.door", `{"states":{"unavailable":"rose"}}`},
		"unknown is never coloured":          {"binary_sensor.door", `{"states":{"unknown":"rose"}}`},
		"not a state of the domain":          {"binary_sensor.door", `{"states":{"open":"rose"}}`},
		"states on a number":                 {"number.n", `{"states":{"on":"rose"}}`},
		"bands on a binary sensor":           {"binary_sensor.door", `{"bands":[{"color":"sky"}]}`},
		"default is not a colour":            {"binary_sensor.door", `{"states":{"on":"default"}}`},
		"empty is not a colour":              {"binary_sensor.door", `{"states":{"on":""}}`},
		"unknown colour":                     {"binary_sensor.door", `{"states":{"on":"neon"}}`},
		"neither bands nor states":           {"binary_sensor.door", `{"tint":true}`},
		"a domain not coloured yet":          {"weather.home", `{"bands":[{"color":"sky"}]}`},
		"another domain not yet":             {"select.mode", `{"states":{"a":"rose"}}`},
		"a state a todo does not have":       {"todo.shopping", `{"states":{"on":"rose"}}`},
		"tint on a todo":                     {"todo.shopping", `{"states":{"done":"rose"},"tint":true}`},
		"bands on a todo":                    {"todo.shopping", `{"bands":[{"color":"sky"}]}`},
		"unavailable alert level":            {"geo_location.quake", `{"states":{"unavailable":"rose"}}`},
		"a reading on a geo location":        {"geo_location.quake", `{"bands":[{"color":"sky"}],"source":"magnitude"}`},
		"a state the lock does not have":     {"lock.front", `{"states":{"on":"rose"}}`},
		"unavailable on a lock":              {"lock.front", `{"states":{"unavailable":"rose"}}`},
		"a zone name on a person":            {"person.me", `{"states":{"work":"rose"}}`},
		"tint on a card of its own":          {"lock.front", `{"states":{"locked":"rose"},"tint":true}`},
		"bands on a cover need a source":     {"cover.garage", `{"bands":[{"color":"sky"}]}`},
		"a source the cover lacks":           {"cover.garage", `{"bands":[{"color":"sky"}],"source":"tilt"}`},
		"state is not a number on a climate": {"climate.ecobee", `{"bands":[{"color":"sky"}],"source":"state"}`},
		"tint on a climate":                  {"climate.ecobee", `{"states":{"heating":"rose"},"tint":true}`},
		"a mode on a fan":                    {"fan.living", `{"states":{"heating":"rose"}}`},
		"unavailable on a climate":           {"climate.ecobee", `{"states":{"unavailable":"rose"}}`},
		"weather has no colour rules":        {"weather.home", `{"bands":[{"color":"sky"}],"source":"temperature"}`},
		"image is not coloured":              {"image.cam", `{"states":{"idle":"rose"}}`},
		"source that is not a reading":       {"sensor.temp", `{"bands":[{"color":"sky"}],"source":"current_temperature"}`},
		"source without bands":               {"binary_sensor.door", `{"states":{"on":"rose"},"source":"state"}`},
		"enum key too long":                  {"sensor.mode", `{"states":{"` + strings.Repeat("a", 65) + `":"rose"}}`},
	}
	for name, c := range bad {
		if err := ValidateWidgetSlot(slot(c[0], c[1])); err == nil {
			t.Errorf("%s: %s on %s was accepted", name, c[1], c[0])
		}
	}
	// More than the limit of colours per state.
	var many []string
	for i := 0; i < 17; i++ {
		many = append(many, fmt.Sprintf(`"s%d":"sky"`, i))
	}
	if err := ValidateWidgetSlot(slot("sensor.mode", `{"states":{`+strings.Join(many, ",")+`}}`)); err == nil {
		t.Error("17 states were accepted")
	}
}

// The instance's language is kept with the association: only with an instance, and as a language code.
func TestHALinkInstanceLanguage(t *testing.T) {
	d := New(Options{ConfDir: t.TempDir(), SaveDelay: 20 * time.Millisecond})
	if err := d.Set("ha_link", map[string]string{"instance_id": "abc", "instance_name": "Maison", "instance_language": "fr"}); err != nil {
		t.Fatalf("a language with an instance was refused: %v", err)
	}
	if err := d.Set("ha_link", map[string]string{"instance_language": "pt-BR"}); err != nil {
		t.Fatalf("pt-BR was refused: %v", err)
	}
	for name, lang := range map[string]string{"a word": "french", "a path": "../fr", "too long": "fr-abcdefghij", "a digit": "f1"} {
		if err := d.Set("ha_link", map[string]string{"instance_language": lang}); err == nil {
			t.Errorf("%s: %q was accepted", name, lang)
		}
	}
	// clearing the association clears the language, and a language needs an instance
	if err := d.Set("ha_link", map[string]string{"instance_id": "", "instance_name": "", "instance_language": ""}); err != nil {
		t.Fatalf("clearing was refused: %v", err)
	}
	if err := d.Set("ha_link", map[string]string{"instance_language": "fr"}); err == nil {
		t.Error("a language with no instance was accepted")
	}
}

// Which language the LCD and the web console speak: auto by default, or a language the device has a table for.
func TestLocaleSetting(t *testing.T) {
	d := New(Options{ConfDir: t.TempDir(), SaveDelay: 20 * time.Millisecond})
	loc, err := d.GetNamespace("locale")
	if err != nil {
		t.Fatal(err)
	}
	if loc["language_lcd"] != "auto" || loc["language_web"] != "auto" || len(loc) != 2 {
		t.Fatalf("a new device follows Home Assistant: %v", loc)
	}
	for _, ok := range []map[string]string{{"language_lcd": "fr"}, {"language_web": "fr"}, {"language_lcd": "en", "language_web": "auto"}, {"language_lcd": "auto"}} {
		if err := d.Set("locale", ok); err != nil {
			t.Errorf("%v was refused: %v", ok, err)
		}
	}
	if err := d.Set("locale", map[string]string{"language_lcd": "fr", "language_web": "en"}); err != nil {
		t.Fatal(err)
	}
	for name, bad := range map[string]map[string]string{
		"a language with no table": {"language_lcd": "de"},
		"an empty setting":         {"language_web": ""},
		"a regional variant":       {"language_lcd": "fr-CA"},
		"an upper-case code":       {"language_lcd": "FR"},
		"a path":                   {"language_web": "../fr"},
		"an unknown key":           {"language_other": "fr"},
	} {
		if err := d.Set("locale", bad); err == nil {
			t.Errorf("%s: %v was accepted", name, bad)
		}
	}
	loc, _ = d.GetNamespace("locale")
	if loc["language_lcd"] != "fr" || loc["language_web"] != "en" {
		t.Fatalf("a refused change altered the setting: %v", loc)
	}
}

func TestVoiceNamespaceDefaultsAndValidation(t *testing.T) {
	d := New(Options{ConfDir: t.TempDir()})
	v, err := d.GetNamespace("voice")
	if err != nil {
		t.Fatalf("GetNamespace(voice): %v", err)
	}
	if v["enabled"] != "false" || v["wake_word"] != "okay_nabu" || v["visualizer"] != "soundwave" {
		t.Fatalf("unexpected voice defaults: %v", v)
	}
	if err := d.Set("voice", map[string]string{"enabled": "true", "volume": "65", "visualizer": "pulse_orb"}); err != nil {
		t.Fatalf("valid voice update failed: %v", err)
	}
	for _, bad := range []map[string]string{
		{"enabled": "yes"},
		{"sensitivity": "1.5"},
		{"vad_silence_ms": "100"},
		{"volume": "150"},
		{"visualizer": "unknown"},
	} {
		if err := d.Set("voice", bad); err == nil {
			t.Fatalf("expected invalid voice update %v to fail", bad)
		}
	}
}

func TestResettingTheSystemSettingsKeepsThePassword(t *testing.T) {
	d := New(Options{ConfDir: t.TempDir(), SaveDelay: 20 * time.Millisecond})
	if err := d.Set("system", map[string]string{"web_password_hash": "hash", "device_name": "Hall"}); err != nil {
		t.Fatal(err)
	}
	if err := d.ResetNamespace("system"); err != nil {
		t.Fatal(err)
	}
	sys, _ := d.GetNamespace("system")
	if sys["web_password_hash"] != "hash" || sys["device_name"] == "Hall" {
		t.Fatalf("after a reset: %v", sys)
	}
}

// The names of the recovery hotspot and of the Bluetooth setup: empty for the default, or what fits in an SSID or an
// advertisement and on the LCD.
func TestSetupNameSettings(t *testing.T) {
	for key, maxLen := range map[string]int{"recovery_ssid": 32, "improv_name": 29} {
		t.Run(key, func(t *testing.T) {
			d := New(Options{ConfDir: t.TempDir(), SaveDelay: 50 * time.Millisecond})
			if name, ok := mustNamespace(t, d, "system")[key]; !ok || name != "" {
				t.Fatalf("should exist and default to empty, got %q (present: %v)", name, ok)
			}
			for _, good := range []string{"Kitchen setup (D1)", strings.Repeat("a", maxLen), ""} {
				if err := d.Set("system", map[string]string{key: good}); err != nil {
					t.Errorf("%q was refused: %v", good, err)
				}
			}
			for _, bad := range []string{strings.Repeat("a", maxLen+1), "Kitchen\nwpa=2", "Cuisine d’été"} {
				if err := d.Set("system", map[string]string{key: bad}); err == nil {
					t.Errorf("%q was accepted", bad)
				}
			}
			if name := mustNamespace(t, d, "system")[key]; name != "" {
				t.Fatalf("a refused name changed the setting: %q", name)
			}
		})
	}
}

func mustNamespace(t *testing.T, d *Daemon, ns string) map[string]string {
	t.Helper()
	vals, err := d.GetNamespace(ns)
	if err != nil {
		t.Fatal(err)
	}
	return vals
}
