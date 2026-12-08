package btd

import (
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"
)

func TestArgs(t *testing.T) {
	p := Paths{KeyFile: "/userdata/cfg/btproxy.key", BondDir: "/userdata/lib/btproxy", StatusFile: "/tmp/s.json",
		ControlSocket: "/tmp/btproxy.sock"}
	f := Facts{Hostname: "MixPad-Kitchen.local", MAC: "aa:bb:cc:dd:ee:ff", WiFiChannel: 6}

	got := Args(ParseSettings(map[string]string{"proxy_enabled": "true"}), f, p)
	want := []string{"-backend", "kernel", "-adapter", "hci0", "-listen", ":6053", "-mdns-iface", "wlan0",
		"-name", "mixpad-kitchen-ble", "-bond-dir", "/userdata/lib/btproxy",
		"-encryption-key-file", "/userdata/cfg/btproxy.key", "-update-check=false", "-ha-controls=false",
		"-status-file", "/tmp/s.json", "-connections", "2", "-scan-interval", "320ms",
		"-scan-window", "29ms", "-connection-scan-window", "30ms", "-control-socket", "/tmp/btproxy.sock",
		"-mac", "aa:bb:cc:dd:ee:ff", "-avoid-wifi", "6"}
	if !slices.Equal(got, want) {
		t.Errorf("defaults:\n got %q\nwant %q", got, want)
	}

	got = Args(ParseSettings(map[string]string{"proxy_enabled": "true", "connection_slots": "3",
		"scan_mode": "passive", "adv_deny": "AA:BB, mfr:0x004c", "adv_deny_random": "true", "avoid_wifi": "false",
		"friendly_name": "Kitchen proxy"}), Facts{Hostname: "x"}, p)
	for _, w := range [][]string{{"-connections", "3"}, {"-scan-mode", "passive"}, {"-adv-deny", "AA:BB,mfr:0x004c"},
		{"-adv-deny-random=true"}, {"-friendly-name", "Kitchen proxy"}} {
		if i := slices.Index(got, w[0]); i < 0 || (len(w) == 2 && got[i+1] != w[1]) {
			t.Errorf("missing %q in %q", w, got)
		}
	}
	for _, absent := range []string{"-avoid-wifi", "-mac"} {
		if slices.Contains(got, absent) {
			t.Errorf("%s in %q", absent, got)
		}
	}
}

func TestParseSettingsFallsBackToDefaults(t *testing.T) {
	s := ParseSettings(map[string]string{"connection_slots": "9", "scan_mode": "turbo",
		"scan_window_pct": "0", "coex_policy": "bogus"})
	if s.Enabled || s.Slots != 2 || s.ScanMode != "auto" || !s.AvoidWiFi || s.ScanWindowPct != 9 || s.CoexPolicy != "reduce" {
		t.Errorf("%+v", s)
	}
}

func TestNodeName(t *testing.T) {
	for in, want := range map[string]string{"MixPad-Kitchen": "mixpad-kitchen-ble", "a_b..c": "a-b-ble",
		"": "mixpad-ble", "--x--": "x-ble"} {
		if got := nodeName(in); got != want {
			t.Errorf("%q: %q, want %q", in, got, want)
		}
	}
}

func TestChannelFromStatus(t *testing.T) {
	for out, want := range map[string]int{"wpa_state=COMPLETED\nfreq=2417\n": 2, "freq=2484": 14,
		"freq=5180": 0, "": 0} {
		if got := channelFromStatus([]byte(out)); got != want {
			t.Errorf("%q: %d, want %d", out, got, want)
		}
	}
}

func TestReadProxyStatus(t *testing.T) {
	path := filepath.Join(t.TempDir(), "s.json")
	now := time.Unix(1_764_439_200, 0)
	if _, ok := ReadProxyStatus(path, now); ok {
		t.Error("no file")
	}
	os.WriteFile(path, []byte(`{"updated":1764439195,"clients":1,"connections":2,"advert_rate":42.5,"scan_failed":false,"status":[]}`), 0o644)
	st, ok := ReadProxyStatus(path, now)
	if !ok || st.Clients != 1 || st.Connections != 2 || st.AdvertRate != 42.5 {
		t.Errorf("%+v %v", st, ok)
	}
	if _, ok := ReadProxyStatus(path, now.Add(time.Minute)); ok {
		t.Error("a stale file counts")
	}
}
