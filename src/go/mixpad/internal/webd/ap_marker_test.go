package webd

import (
	"os"
	"path/filepath"
	"strconv"
	"testing"
)

// The console treats the device as a setup hotspot, and asks for no password, while a marker of wifi_failover.sh names a
// live process: the full mode's marker, or the setup hotspot's, which also covers the silent mode.
func TestAPModeFollowsTheHotspotMarkers(t *testing.T) {
	dir := t.TempDir()
	full := filepath.Join(dir, "wifi_recovery_ap.pid")
	setup := filepath.Join(dir, "wifi_setup_ap.pid")
	saved := apMarkers
	apMarkers = []string{full, setup}
	t.Cleanup(func() { apMarkers = saved })

	s := newTestServer(t, Options{Device: newMockDevice()})
	live := []byte(strconv.Itoa(os.Getpid()) + "\n")
	// A process that is gone: a pid far above any the kernel has handed out here.
	dead := []byte("2147483646\n")

	if s.isAPModeActive() {
		t.Fatal("AP mode with no marker")
	}
	for _, c := range []struct {
		name, path string
		content    []byte
		want       bool
	}{
		{"the full mode's marker, live", full, live, true},
		{"the full mode's marker, stale", full, dead, false},
		{"the setup hotspot's marker, live", setup, live, true},
		{"the setup hotspot's marker, stale", setup, dead, false},
		{"a marker with no pid", setup, []byte("not a pid\n"), false},
	} {
		_ = os.Remove(full)
		_ = os.Remove(setup)
		if err := os.WriteFile(c.path, c.content, 0o644); err != nil {
			t.Fatal(err)
		}
		if got := s.isAPModeActive(); got != c.want {
			t.Fatalf("%s: AP mode = %v, want %v", c.name, got, c.want)
		}
	}

	// One stale and one live: live wins, in either order.
	_ = os.WriteFile(full, dead, 0o644)
	_ = os.WriteFile(setup, live, 0o644)
	if !s.isAPModeActive() {
		t.Fatal("a live marker after a stale one was ignored")
	}
}
