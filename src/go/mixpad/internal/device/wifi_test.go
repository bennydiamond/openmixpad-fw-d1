package device

import (
	"strings"
	"testing"
)

func TestUnescapeSSID(t *testing.T) {
	cases := []struct {
		input    string
		expected string
	}{
		{"MyHomeWiFi", "MyHomeWiFi"},
		{"my-wifi-invit\\xc3\\xa9s", "my-wifi-invités"},
		{"Caf\\xc3\\xa9-Guest", "Café-Guest"},
		{"Simple_SSID_123", "Simple_SSID_123"},
	}

	for _, c := range cases {
		got := unescapeSSID(c.input)
		if got != c.expected {
			t.Errorf("unescapeSSID(%q) = %q; want %q", c.input, got, c.expected)
		}
	}
}

func TestRssiToBars(t *testing.T) {
	if rssiToBars(-45) != 4 {
		t.Errorf("expected 4 bars for -45 dBm, got %d", rssiToBars(-45))
	}
	if rssiToBars(-60) != 3 {
		t.Errorf("expected 3 bars for -60 dBm, got %d", rssiToBars(-60))
	}
	if rssiToBars(-72) != 2 {
		t.Errorf("expected 2 bars for -72 dBm, got %d", rssiToBars(-72))
	}
	if rssiToBars(-82) != 1 {
		t.Errorf("expected 1 bar for -82 dBm, got %d", rssiToBars(-82))
	}
	if rssiToBars(-95) != 0 {
		t.Errorf("expected 0 bars for -95 dBm, got %d", rssiToBars(-95))
	}
}

func TestParseSecurity(t *testing.T) {
	if parseSecurity("[WPA2-PSK-CCMP][ESS]") != "WPA2" {
		t.Errorf("expected WPA2, got %s", parseSecurity("[WPA2-PSK-CCMP][ESS]"))
	}
	if parseSecurity("[WPA3-SAE-CCMP][ESS]") != "WPA3" {
		t.Errorf("expected WPA3, got %s", parseSecurity("[WPA3-SAE-CCMP][ESS]"))
	}
	if parseSecurity("[WEP][ESS]") != "WEP" {
		t.Errorf("expected WEP, got %s", parseSecurity("[WEP][ESS]"))
	}
	if parseSecurity("[ESS]") != "Open" {
		t.Errorf("expected Open, got %s", parseSecurity("[ESS]"))
	}
}

func TestParseGatewayHex(t *testing.T) {
	if parseGatewayHex("0101A8C0") != "192.168.1.1" {
		t.Errorf("expected 192.168.1.1, got %q", parseGatewayHex("0101A8C0"))
	}
	if parseGatewayHex("0300A8C0") != "192.168.0.3" {
		t.Errorf("expected 192.168.0.3, got %q", parseGatewayHex("0300A8C0"))
	}
	if parseGatewayHex("invalid") != "" {
		t.Errorf("expected empty string for invalid hex, got %q", parseGatewayHex("invalid"))
	}
}

func TestConnectWiFiRefusesControlCharacters(t *testing.T) {
	for _, c := range [][2]string{{"Home\n}", "secret 1"}, {"Home", "x\"\nkey=1"}, {"Home", "secret\r1"}, {"Ho\x00me", ""}} {
		err := (&Manager{}).ConnectWiFi(c[0], c[1])
		if err == nil || !strings.Contains(err.Error(), "control characters") {
			t.Errorf("ConnectWiFi(%q, %q) = %v, want a refusal", c[0], c[1], err)
		}
	}
}
