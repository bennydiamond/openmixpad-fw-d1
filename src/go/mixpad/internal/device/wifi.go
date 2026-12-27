package device

import (
	"bytes"
	"encoding/hex"
	"fmt"
	"os"
	"os/exec"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"

	"mixpad/internal/devname"
	"mixpad/internal/persistconf"
)

// WiFiNetwork represents an access point discovered during a scan.
type WiFiNetwork struct {
	SSID      string `json:"ssid"`
	BSSID     string `json:"bssid"`
	RSSI      int    `json:"rssi"`
	Bars      int    `json:"bars"`
	Flags     string `json:"flags"`
	Security  string `json:"security"`
	Frequency int    `json:"frequency"`
}

var (
	wifiScanMu    sync.Mutex
	lastScanTime  time.Time
	lastScanCache []map[string]any
)

// unescapeSSID unescapes \xHH hex sequences produced by iw/wpa_supplicant for UTF-8 SSIDs.
func unescapeSSID(raw string) string {
	var b bytes.Buffer
	for i := 0; i < len(raw); {
		if i+3 < len(raw) && raw[i] == '\\' && raw[i+1] == 'x' {
			if h, err := hex.DecodeString(raw[i+2 : i+4]); err == nil {
				b.Write(h)
				i += 4
				continue
			}
		}
		b.WriteByte(raw[i])
		i++
	}
	return b.String()
}

// rssiToBars converts RSSI (dBm) to a 0..4 bar metric.
func rssiToBars(rssi int) int {
	switch {
	case rssi >= -55:
		return 4
	case rssi >= -67:
		return 3
	case rssi >= -78:
		return 2
	case rssi >= -88:
		return 1
	default:
		return 0
	}
}

// parseSecurity categorizes Wi-Fi flags into human-friendly security types.
func parseSecurity(flags string) string {
	switch {
	case strings.Contains(flags, "WPA3") || strings.Contains(flags, "SAE"):
		return "WPA3"
	case strings.Contains(flags, "WPA2"):
		return "WPA2"
	case strings.Contains(flags, "WPA"):
		return "WPA"
	case strings.Contains(flags, "WEP"):
		return "WEP"
	default:
		return "Open"
	}
}

// GetWiFiStatus queries wpa_cli -i wlan0 status and parses current link metrics.
func (m *Manager) GetWiFiStatus() map[string]any {
	res := map[string]any{
		"connected":   false,
		"wpa_state":   "DISCONNECTED",
		"ssid":        "",
		"bssid":       "",
		"ip":          "",
		"mac":         "",
		"netmask":     "255.255.255.0",
		"gateway":     "",
		"dns":         "",
		"rssi":        -100,
		"quality_pct": 0,
		"speed_mbps":  0,
		"freq":        0,
		"key_mgmt":    "",
	}

	// The names of the recovery hotspot and of the Bluetooth setup while the user has not set any: the Wi-Fi tab shows
	// them as the placeholders.
	sys, _ := m.GetConfigNamespace("system")
	hostname := devname.HostnameOf(sys["device_name"], devname.WifiMAC())
	res["default_recovery_ssid"] = devname.DefaultRecoverySSID(hostname)
	res["default_improv_name"] = devname.DefaultImprovName(hostname)

	ip, mac, netmask := readNetworkDetails()
	res["ip"] = ip
	res["mac"] = mac
	res["netmask"] = netmask
	res["gateway"] = readDefaultGateway()
	res["dns"] = readDNSServers()

	rssi, qual, speed := readWiFiStats()
	res["rssi"] = rssi
	res["quality_pct"] = qual
	res["speed_mbps"] = speed

	out, err := exec.Command("wpa_cli", "-i", "wlan0", "status").Output()
	if err == nil {
		lines := strings.Split(string(out), "\n")
		for _, line := range lines {
			parts := strings.SplitN(strings.TrimSpace(line), "=", 2)
			if len(parts) == 2 {
				k, v := parts[0], parts[1]
				switch k {
				case "wpa_state":
					res["wpa_state"] = v
					if v == "COMPLETED" {
						res["connected"] = true
					}
				case "ssid":
					res["ssid"] = unescapeSSID(v)
				case "bssid":
					res["bssid"] = v
				case "ip_address":
					if v != "" {
						res["ip"] = v
					}
				case "address":
					if v != "" {
						res["mac"] = v
					}
				case "freq":
					if f, err := strconv.Atoi(v); err == nil {
						res["freq"] = f
					}
				case "key_mgmt":
					res["key_mgmt"] = v
				}
			}
		}
	}

	return res
}

// ScanWiFi performs or returns cached wpa_cli wlan0 scan results.
func (m *Manager) ScanWiFi(refresh bool) ([]map[string]any, error) {
	wifiScanMu.Lock()
	defer wifiScanMu.Unlock()

	now := time.Now()
	if !refresh && len(lastScanCache) > 0 && now.Sub(lastScanTime) < 15*time.Second {
		return lastScanCache, nil
	}

	// Trigger live scan
	if refresh || len(lastScanCache) == 0 || now.Sub(lastScanTime) >= 30*time.Second {
		_ = exec.Command("wpa_cli", "-i", "wlan0", "scan").Run()
		// Allow wpa_supplicant time to listen to beacon probe responses
		time.Sleep(1500 * time.Millisecond)
	}

	out, err := exec.Command("wpa_cli", "-i", "wlan0", "scan_results").Output()
	if err != nil {
		if len(lastScanCache) > 0 {
			return lastScanCache, nil
		}
		return nil, fmt.Errorf("wpa_cli scan_results: %w", err)
	}

	// Parse scan_results
	// Header: bssid / frequency / signal level / flags / ssid
	lines := strings.Split(string(out), "\n")
	bySSID := make(map[string]WiFiNetwork)

	for i, line := range lines {
		if i == 0 {
			continue // skip header
		}
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		fields := strings.Split(line, "\t")
		if len(fields) < 5 {
			continue
		}

		bssid := fields[0]
		freq, _ := strconv.Atoi(fields[1])
		signal, _ := strconv.Atoi(fields[2])
		flags := fields[3]
		rawSSID := strings.TrimSpace(strings.Join(fields[4:], "\t"))

		cleanSSID := unescapeSSID(rawSSID)
		// Skip empty and hidden names
		if cleanSSID == "" || cleanSSID == "\\x00" || strings.HasPrefix(cleanSSID, "\x00") {
			continue
		}

		sec := parseSecurity(flags)
		bars := rssiToBars(signal)

		// Deduplicate: keep highest RSSI per SSID
		existing, ok := bySSID[cleanSSID]
		if !ok || signal > existing.RSSI {
			bySSID[cleanSSID] = WiFiNetwork{
				SSID:      cleanSSID,
				BSSID:     bssid,
				RSSI:      signal,
				Bars:      bars,
				Flags:     flags,
				Security:  sec,
				Frequency: freq,
			}
		}
	}

	var list []WiFiNetwork
	for _, net := range bySSID {
		list = append(list, net)
	}

	// Sort by RSSI descending (strongest signal first)
	sort.Slice(list, func(i, j int) bool {
		return list[i].RSSI > list[j].RSSI
	})

	var result []map[string]any
	for _, net := range list {
		result = append(result, map[string]any{
			"ssid":      net.SSID,
			"bssid":     net.BSSID,
			"rssi":      net.RSSI,
			"bars":      net.Bars,
			"flags":     net.Flags,
			"security":  net.Security,
			"frequency": net.Frequency,
		})
	}

	lastScanTime = now
	lastScanCache = result
	return result, nil
}

// ConnectWiFi writes /userdata/cfg/wpa_supplicant.conf and triggers wpa_cli reconfigure.
func (m *Manager) ConnectWiFi(ssid, password string) error {
	ssid = strings.TrimSpace(ssid)
	if ssid == "" {
		return fmt.Errorf("SSID cannot be empty")
	}
	if len(ssid) > 64 {
		return fmt.Errorf("SSID length exceeds 64 characters")
	}
	if len(password) > 64 {
		return fmt.Errorf("password length exceeds 64 characters")
	}
	// A line break would add settings of the sender's choice to wpa_supplicant.conf.
	if strings.ContainsFunc(ssid+password, unicode.IsControl) {
		return fmt.Errorf("the SSID and the password cannot contain line breaks or control characters")
	}

	// Escape double-quotes and backslashes for wpa_supplicant.conf syntax
	escapedSSID := strings.ReplaceAll(strings.ReplaceAll(ssid, "\\", "\\\\"), "\"", "\\\"")
	escapedPass := strings.ReplaceAll(strings.ReplaceAll(password, "\\", "\\\\"), "\"", "\\\"")

	var conf strings.Builder
	conf.WriteString("ctrl_interface=/var/run/wpa_supplicant\n")
	conf.WriteString("update_config=1\n")
	conf.WriteString("bgscan=\"\"\n\n")
	conf.WriteString("network={\n")
	fmt.Fprintf(&conf, "    ssid=\"%s\"\n", escapedSSID)
	conf.WriteString("    scan_ssid=1\n")
	if password != "" {
		fmt.Fprintf(&conf, "    psk=\"%s\"\n", escapedPass)
		conf.WriteString("    key_mgmt=WPA-PSK\n")
	} else {
		conf.WriteString("    key_mgmt=NONE\n")
	}
	conf.WriteString("    priority=10\n")
	conf.WriteString("}\n")

	confPath := "/userdata/cfg/wpa_supplicant.conf"
	dir := "/userdata/cfg"
	if err := os.MkdirAll(dir, 0755); err != nil {
		return fmt.Errorf("create Wi-Fi config directory: %w", err)
	}
	unlock, err := persistconf.AcquireLock(confPath)
	if err != nil {
		return fmt.Errorf("lock Wi-Fi config: %w", err)
	}

	tmpPath := confPath + ".tmp"
	if err := os.WriteFile(tmpPath, []byte(conf.String()), 0600); err != nil {
		unlock()
		return fmt.Errorf("write temp wpa_supplicant config: %w", err)
	}

	if err := os.Rename(tmpPath, confPath); err != nil {
		_ = os.Remove(tmpPath)
		unlock()
		return fmt.Errorf("commit wpa_supplicant config: %w", err)
	}
	unlock()

	_ = exec.Command("sync").Run()

	// Apply configuration via wpa_cli reconfigure
	out, err := exec.Command("wpa_cli", "-i", "wlan0", "reconfigure").CombinedOutput()
	if err != nil {
		return fmt.Errorf("wpa_cli reconfigure failed (%v): %s", err, string(out))
	}

	if m.o.Log != nil {
		m.o.Log.Printf("notice: Wi-Fi credentials updated for SSID '%s'; reconfigured wpa_supplicant", ssid)
	}

	// In background, rebind DHCP after link negotiation
	go func() {
		time.Sleep(2 * time.Second)
		_ = exec.Command("/sbin/dhcpcd", "-n", "wlan0").Run()
	}()

	return nil
}
