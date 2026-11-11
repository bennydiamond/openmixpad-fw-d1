package configd

import (
	"os"
	"path/filepath"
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
		{"button", map[string]string{"click_timeout_ms": "50"}},
		{"syslog", map[string]string{"max_severity": "bogus"}},
		{"syslog", map[string]string{"port": "70000"}},
		{"network", map[string]string{"hostname": "bad host!"}},
		{"network", map[string]string{"dhcp": "false", "ip_address": "999.999.999.999"}},
		{"network", map[string]string{"dhcp": "false", "ip_address": "192.168.1.50", "netmask": "invalid"}},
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
}
