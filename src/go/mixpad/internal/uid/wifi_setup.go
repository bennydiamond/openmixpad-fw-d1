package uid

// The Wi-Fi setup state of the LCD: what wifi_failover.sh is doing (it writes /tmp/wifi_setup_state), passed to the
// UI as the "wifi_setup" message, and the UI's two buttons passed back as the triggers the supervisor reads. The
// design is docs/architecture/wifi_recovery_and_provisioning.md, section 6.

import (
	"os"
	"strconv"
	"strings"
)

const (
	defaultWiFiStatePath    = "/tmp/wifi_setup_state"
	defaultWiFiForceAPPath  = "/tmp/wifi_force_ap"  // the full setup mode: the UI killed, as 7 button presses
	defaultWiFiForceSTAPath = "/tmp/wifi_force_sta" // try the configured network now
)

// WiFiSetup is the supervisor's state as the UI needs it.
type WiFiSetup struct {
	Mode       string // sta, lost, silent_ap, probe, full_ap
	Page       bool   // the LCD's Wi-Fi page is due
	Configured bool   // a network is configured
	Network    string // its name
	APSSID     string // the setup hotspot
	ImprovName string // the Bluetooth setup
	APIP       string
	NextProbe  int  // seconds until the next try of the network (silent_ap), -1 when none
	HotspotIn  int  // seconds until the setup hotspot opens (lost), -1 when none
	Client     bool // a device is connected to the hotspot: the next try waits for it to leave
}

// ParseWiFiSetup reads the key=value state file. It returns false when the text holds no mode.
func ParseWiFiSetup(text string) (WiFiSetup, bool) {
	w := WiFiSetup{NextProbe: -1, HotspotIn: -1}
	num := func(v string) int {
		n, err := strconv.Atoi(v)
		if err != nil || n < 0 {
			return -1
		}
		return n
	}
	for _, line := range strings.Split(text, "\n") {
		k, v, ok := strings.Cut(strings.TrimSpace(line), "=")
		if !ok {
			continue
		}
		switch k {
		case "mode":
			w.Mode = v
		case "page":
			w.Page = v == "1"
		case "configured":
			w.Configured = v == "1"
		case "network":
			w.Network = v
		case "ap_ssid":
			w.APSSID = v
		case "improv_name":
			w.ImprovName = v
		case "ap_ip":
			w.APIP = v
		case "next_probe":
			w.NextProbe = num(v)
		case "hotspot_in":
			w.HotspotIn = num(v)
		case "client":
			w.Client = v == "1"
		}
	}
	return w, w.Mode != ""
}

// ReadWiFiSetup reads the supervisor's state file; false when there is none (a supervisor from before section 6).
func ReadWiFiSetup(path string) (WiFiSetup, bool) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return WiFiSetup{}, false
	}
	return ParseWiFiSetup(string(raw))
}

func (w WiFiSetup) message() map[string]any {
	return map[string]any{
		"cmd":         "wifi_setup",
		"mode":        w.Mode,
		"page":        w.Page,
		"configured":  w.Configured,
		"network":     w.Network,
		"ap_ssid":     w.APSSID,
		"improv_name": w.ImprovName,
		"ap_ip":       w.APIP,
		"next_probe":  w.NextProbe,
		"hotspot_in":  w.HotspotIn,
		"client":      w.Client,
	}
}

func (d *Daemon) wifiStatePath() string {
	if d.o.WiFiStatePath != "" {
		return d.o.WiFiStatePath
	}
	return defaultWiFiStatePath
}

// SetWiFiSetup records the supervisor's state and tells the UI when it changed.
func (d *Daemon) SetWiFiSetup(w WiFiSetup) {
	d.mu.Lock()
	if d.wifiSetupKnown && d.wifiSetup == w {
		d.mu.Unlock()
		return
	}
	d.wifiSetup, d.wifiSetupKnown = w, true
	d.mu.Unlock()
	d.broadcast(w.message())
}

// PollWiFiSetup reads the state file and passes it on; nothing when there is no file.
func (d *Daemon) PollWiFiSetup() {
	if w, ok := ReadWiFiSetup(d.wifiStatePath()); ok {
		d.SetWiFiSetup(w)
	}
}

// requestWiFi passes one of the UI's Wi-Fi buttons to the supervisor, which reads the trigger within a second.
func (d *Daemon) requestWiFi(cmd string) {
	path := d.o.WiFiForceSTAPath
	if path == "" {
		path = defaultWiFiForceSTAPath
	}
	what := "a try of the configured Wi-Fi"
	if cmd == "wifi_setup_full" {
		path = d.o.WiFiForceAPPath
		if path == "" {
			path = defaultWiFiForceAPPath
		}
		what = "the full Wi-Fi setup mode"
	}
	if err := os.WriteFile(path, nil, 0o644); err != nil {
		d.o.Log.Printf("warning: could not ask for %s: %v", what, err)
		return
	}
	d.o.Log.Printf("the screen asked for %s", what)
}
