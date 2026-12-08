package btd

import (
	"math"
	"strconv"
	"strings"
)

// Settings is the "bluetooth" namespace, as mixpad_configd validated it.
type Settings struct {
	Enabled       bool
	Slots         int
	ScanWindowPct int    // 1..100, default 9
	ScanMode      string // auto, passive or active
	CoexPolicy    string // ignore, reduce or pause
	AdvDeny       string // comma-separated btproxy filter entries
	AdvDenyRandom bool
	AvoidWiFi     bool
	FriendlyName  string
}

// ParseSettings reads the namespace's values. A missing or bad value falls back to the namespace's default, so a
// partial map never enables the proxy by mistake.
func ParseSettings(v map[string]string) Settings {
	s := Settings{
		Enabled:       v["proxy_enabled"] == "true",
		Slots:         2,
		ScanWindowPct: 9,
		ScanMode:      "auto",
		CoexPolicy:    "reduce",
		AdvDeny:       strings.ReplaceAll(v["adv_deny"], " ", ""),
		AdvDenyRandom: v["adv_deny_random"] == "true",
		AvoidWiFi:     v["avoid_wifi"] != "false",
		FriendlyName:  v["friendly_name"],
	}
	if n, err := strconv.Atoi(v["connection_slots"]); err == nil && n >= 1 && n <= 3 {
		s.Slots = n
	}
	if n, err := strconv.Atoi(v["scan_window_pct"]); err == nil && n >= 1 && n <= 100 {
		s.ScanWindowPct = n
	}
	switch v["scan_mode"] {
	case "passive", "active":
		s.ScanMode = v["scan_mode"]
	}
	switch v["coex_policy"] {
	case "ignore", "reduce", "pause":
		s.CoexPolicy = v["coex_policy"]
	}
	return s
}

// Facts are what btproxy's flags need from the device.
type Facts struct {
	Hostname    string
	MAC         string // wlan0's, so that Home Assistant puts the proxy on the MixPad's device page (§4.1)
	WiFiChannel int    // 0 when unknown
}

// Paths are the files btproxy is given.
type Paths struct {
	KeyFile       string
	BondDir       string
	StatusFile    string
	ControlSocket string
}

// scanWindowMS converts a percentage (1..100) of the 320 ms scan interval to milliseconds.
func scanWindowMS(pct int) int {
	if pct < 1 {
		pct = 1
	}
	if pct > 100 {
		pct = 100
	}
	ms := int(math.Round(float64(pct) * 320.0 / 100.0))
	if ms < 3 {
		ms = 3
	}
	return ms
}

// Args builds btproxy's command line (§5). The fixed part makes it the MixPad's proxy: the kernel backend on hci0,
// the API on wlan0 only, no update check (the update package carries btproxy), and no Scanning switch or restart
// buttons next to our own on/off switch.
func Args(s Settings, f Facts, p Paths) []string {
	a := []string{
		"-backend", "kernel",
		"-adapter", "hci0",
		"-listen", ":6053",
		"-mdns-iface", "wlan0",
		"-name", nodeName(f.Hostname),
		"-bond-dir", p.BondDir,
		"-encryption-key-file", p.KeyFile,
		"-update-check=false",
		"-ha-controls=false",
		"-status-file", p.StatusFile,
		"-connections", strconv.Itoa(s.Slots),
		"-scan-interval", "320ms",
		"-scan-window", strconv.Itoa(scanWindowMS(s.ScanWindowPct)) + "ms",
		"-connection-scan-window", "30ms",
	}
	if p.ControlSocket != "" {
		a = append(a, "-control-socket", p.ControlSocket)
	}
	if f.MAC != "" {
		a = append(a, "-mac", f.MAC)
	}
	if s.ScanMode != "auto" {
		a = append(a, "-scan-mode", s.ScanMode, "-pin-scan-mode")
	}
	if s.AdvDeny != "" {
		a = append(a, "-adv-deny", s.AdvDeny)
	}
	if s.AdvDenyRandom {
		a = append(a, "-adv-deny-random=true")
	}
	if s.AvoidWiFi && f.WiFiChannel >= 1 && f.WiFiChannel <= 14 {
		a = append(a, "-avoid-wifi", strconv.Itoa(f.WiFiChannel))
	}
	if s.FriendlyName != "" {
		a = append(a, "-friendly-name", s.FriendlyName)
	}
	return a
}

// nodeName is the proxy's ESPHome node name: the hostname in btproxy's alphabet (lower case, digits and dashes),
// with -ble after it.
func nodeName(host string) string {
	var b strings.Builder
	for _, r := range strings.ToLower(strings.Split(host, ".")[0]) {
		switch {
		case r >= 'a' && r <= 'z', r >= '0' && r <= '9':
			b.WriteRune(r)
		case b.Len() > 0 && !strings.HasSuffix(b.String(), "-"):
			b.WriteByte('-')
		}
	}
	name := strings.Trim(b.String(), "-")
	if name == "" {
		name = "mixpad"
	}
	return name + "-ble"
}
