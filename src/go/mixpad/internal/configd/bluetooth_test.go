package configd

import "testing"

// The proxy is off on a new device (docs/architecture/ha_bluetooth_proxy_design.md §5), and a filter mixing every
// kind of entry is accepted.
func TestBluetoothNamespace(t *testing.T) {
	d := New(Options{ConfDir: t.TempDir()})
	bt, err := d.GetNamespace("bluetooth")
	if err != nil {
		t.Fatal(err)
	}
	if bt["proxy_enabled"] != "false" || bt["connection_slots"] != "2" || bt["scan_window_pct"] != "9" {
		t.Fatalf("unexpected defaults: %v", bt)
	}
	if err := d.Set("bluetooth", map[string]string{
		"proxy_enabled": "true", "connection_slots": "3", "scan_mode": "passive",
		"adv_deny": "AA:BB:CC:DD:EE:FF, 11:22, uuid:fe9f, uuid:0000fe9f-0000-1000-8000-00805f9b34fb, mfr:0x004c",
	}); err != nil {
		t.Fatal(err)
	}
}
