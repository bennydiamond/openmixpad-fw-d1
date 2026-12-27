package uid

import (
	"context"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// What wifi_failover.sh's publish_state writes.
const silentAPState = "mode=silent_ap\nsince=4242\npage=1\nconfigured=1\nnetwork=my-wifi-iot\n" +
	"ap_ssid=MixPad-D1-Recovery\nimprov_name=Kitchen\nap_ip=10.201.126.1\nnext_probe=135\nhotspot_in=\n"

func TestParseWiFiSetup(t *testing.T) {
	w, ok := ParseWiFiSetup(silentAPState)
	want := WiFiSetup{Mode: "silent_ap", Page: true, Configured: true, Network: "my-wifi-iot",
		APSSID: "MixPad-D1-Recovery", ImprovName: "Kitchen", APIP: "10.201.126.1", NextProbe: 135, HotspotIn: -1}
	if !ok || w != want {
		t.Fatalf("parsed %+v, %v; want %+v", w, ok, want)
	}
	if _, ok := ParseWiFiSetup("page=1\n"); ok {
		t.Fatal("a state with no mode was accepted")
	}
	if w, _ := ParseWiFiSetup("mode=lost\nhotspot_in=x\n"); w.HotspotIn != -1 || w.Page {
		t.Fatalf("bad numbers and a missing page: %+v", w)
	}
}

// A UI client on a test daemon whose Wi-Fi files are in a temporary directory.
func wifiTestDaemon(t *testing.T) (*Daemon, string, func() net.Conn) {
	t.Helper()
	dir := t.TempDir()
	sock := filepath.Join(dir, "ui.sock")
	d := New(Options{UnixPath: sock, WiFiStatePath: filepath.Join(dir, "state"),
		WiFiForceAPPath: filepath.Join(dir, "force_ap"), WiFiForceSTAPath: filepath.Join(dir, "force_sta")})
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	go d.Run(ctx)
	time.Sleep(50 * time.Millisecond)
	dial := func() net.Conn {
		c, err := net.Dial("unix", sock)
		if err != nil {
			t.Fatalf("connect: %v", err)
		}
		t.Cleanup(func() { c.Close() })
		return c
	}
	return d, dir, dial
}

// The wifi_setup messages a client receives within the wait.
func wifiMessages(t *testing.T, c net.Conn, wait time.Duration) []map[string]any {
	t.Helper()
	_ = c.SetReadDeadline(time.Now().Add(wait))
	dec := json.NewDecoder(c)
	var out []map[string]any
	for {
		var m map[string]any
		if err := dec.Decode(&m); err != nil {
			return out
		}
		if m["cmd"] == "wifi_setup" {
			out = append(out, m)
		}
	}
}

func TestWiFiSetupReachesTheUI(t *testing.T) {
	d, dir, dial := wifiTestDaemon(t)
	ui := dial()
	time.Sleep(50 * time.Millisecond)

	d.PollWiFiSetup() // no state file: a supervisor from before section 6
	if got := wifiMessages(t, ui, 200*time.Millisecond); len(got) != 0 {
		t.Fatalf("a message without a state file: %v", got)
	}

	if err := os.WriteFile(filepath.Join(dir, "state"), []byte(silentAPState), 0o644); err != nil {
		t.Fatal(err)
	}
	d.PollWiFiSetup()
	d.PollWiFiSetup() // unchanged: not sent twice
	got := wifiMessages(t, ui, 300*time.Millisecond)
	if len(got) != 1 {
		t.Fatalf("got %d wifi_setup messages, want 1: %v", len(got), got)
	}
	m := got[0]
	if m["mode"] != "silent_ap" || m["page"] != true || m["network"] != "my-wifi-iot" || m["next_probe"] != float64(135) ||
		m["ap_ssid"] != "MixPad-D1-Recovery" || m["improv_name"] != "Kitchen" || m["hotspot_in"] != float64(-1) {
		t.Fatalf("message %v", m)
	}

	// A UI that connects later (a restarted UI) is told at once.
	late := dial()
	if got := wifiMessages(t, late, 300*time.Millisecond); len(got) != 1 || got[0]["mode"] != "silent_ap" {
		t.Fatalf("a new client got %v", got)
	}
}

func TestWiFiButtonsReachTheSupervisor(t *testing.T) {
	_, dir, dial := wifiTestDaemon(t)
	ui := dial()
	waitFile := func(name string) bool {
		deadline := time.Now().Add(2 * time.Second)
		for time.Now().Before(deadline) {
			if _, err := os.Stat(filepath.Join(dir, name)); err == nil {
				return true
			}
			time.Sleep(10 * time.Millisecond)
		}
		return false
	}
	if _, err := ui.Write([]byte(`{"cmd":"wifi_try_now"}` + "\n")); err != nil {
		t.Fatal(err)
	}
	if !waitFile("force_sta") {
		t.Fatal("Try my Wi-Fi now did not reach the supervisor")
	}
	if _, err := os.Stat(filepath.Join(dir, "force_ap")); err == nil {
		t.Fatal("Try now asked for the full mode")
	}
	if _, err := ui.Write([]byte(`{"cmd":"wifi_setup_full"}` + "\n")); err != nil {
		t.Fatal(err)
	}
	if !waitFile("force_ap") {
		t.Fatal("Set up Wi-Fi did not reach the supervisor")
	}
}

func TestParseWiFiSetupClient(t *testing.T) {
	w, _ := ParseWiFiSetup(silentAPState + "client=1\n")
	if !w.Client || w.message()["client"] != true {
		t.Fatalf("a device on the hotspot was not reported: %+v", w)
	}
	if w, _ := ParseWiFiSetup(silentAPState); w.Client {
		t.Fatal("no client key must mean no client")
	}
}
