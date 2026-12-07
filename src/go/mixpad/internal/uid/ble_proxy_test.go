package uid

import (
	"encoding/json"
	"net"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
)

func TestBLEProxyFromProperties(t *testing.T) {
	got := BLEProxyFromProperties(map[string]dbus.Variant{
		"State": dbus.MakeVariant("running"), "HAClients": dbus.MakeVariant(int32(1)),
		"Connections": dbus.MakeVariant(int32(2)), "ScanFailed": dbus.MakeVariant(false),
		"AdvertRate": dbus.MakeVariant(12.5),
	})
	if want := (BLEProxy{State: "running", HAClients: 1, Connections: 2}); got != want {
		t.Fatalf("%+v, want %+v", got, want)
	}
}

func bleMessages(t *testing.T, c net.Conn, wait time.Duration) []map[string]any {
	t.Helper()
	_ = c.SetReadDeadline(time.Now().Add(wait))
	dec := json.NewDecoder(c)
	var out []map[string]any
	for {
		var m map[string]any
		if err := dec.Decode(&m); err != nil {
			return out
		}
		if m["cmd"] == "ble_proxy_status" {
			out = append(out, m)
		}
	}
}

func TestBLEProxyReachesTheUI(t *testing.T) {
	d, _, dial := wifiTestDaemon(t)
	ui := dial()
	time.Sleep(50 * time.Millisecond)

	running := BLEProxy{State: "running", HAClients: 1, Connections: 1}
	d.SetBLEProxy(running)
	d.SetBLEProxy(running) // unchanged: not sent twice
	got := bleMessages(t, ui, 300*time.Millisecond)
	if len(got) != 1 || got[0]["state"] != "running" || got[0]["ha_clients"] != float64(1) ||
		got[0]["connections"] != float64(1) || got[0]["scan_failed"] != false {
		t.Fatalf("got %v", got)
	}

	// A UI that connects later (a restarted UI) is told at once.
	late := dial()
	if got := bleMessages(t, late, 300*time.Millisecond); len(got) != 1 || got[0]["state"] != "running" {
		t.Fatalf("a new client got %v", got)
	}
}
