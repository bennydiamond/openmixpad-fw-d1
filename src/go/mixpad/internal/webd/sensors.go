// Package webd sensor collection and hardware sysfs readers for REST API,
// Home Assistant integration, and Prometheus metrics.
package webd

import (
	"fmt"
	"math"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
)

var (
	lightSensorPaths = []string{
		"/sys/class/sensor_class/light_value",
		"/sys/sensor_class/light_value",
	}
	backlightDir = "/sys/class/backlight/backlight"
)

// roundFloat rounds a float64 to the specified number of decimal places.
func roundFloat(val float64, decimals int) float64 {
	pow := math.Pow(10, float64(decimals))
	return math.Round(val*pow) / pow
}

// readSysfsInt reads and parses a trimmed integer from a sysfs file.
func readSysfsInt(path string) (int64, bool) {
	b, err := os.ReadFile(path)
	if err != nil {
		return 0, false
	}
	s := strings.TrimSpace(string(b))
	// Some vendor sysfs nodes return "light_value = 1234" or plain "1234"
	if idx := strings.LastIndexAny(s, "=: \t"); idx >= 0 && idx+1 < len(s) {
		if v, err := strconv.ParseInt(strings.TrimSpace(s[idx+1:]), 10, 64); err == nil {
			return v, true
		}
	}
	v, err := strconv.ParseInt(s, 10, 64)
	if err != nil {
		return 0, false
	}
	return v, true
}

// collectAmbientLight reads the Sensortek STK3311-X ambient light sensor.
// Kernel driver outputs unscaled 16-bit ADC counts at Gain x64 (0.100 lux/count).
func collectAmbientLight() map[string]any {
	for _, p := range lightSensorPaths {
		if raw, ok := readSysfsInt(p); ok {
			lux := roundFloat(float64(raw)*0.100, 1)
			return map[string]any{
				"available":       true,
				"illuminance_lux": lux,
				"raw_adc":         raw,
				"category":        lightCategory(lux),
				"unit":            "lx",
			}
		}
	}
	return map[string]any{
		"available":       false,
		"illuminance_lux": 0.0,
		"raw_adc":         0,
		"category":        "unavailable",
		"unit":            "lx",
	}
}

func lightCategory(lux float64) string {
	switch {
	case lux < 2.0:
		return "pitch_dark"
	case lux < 25.0:
		return "very_dim"
	case lux < 100.0:
		return "dim_ambient"
	case lux < 400.0:
		return "normal_indoor"
	case lux < 1000.0:
		return "bright_indoor"
	default:
		return "daylight"
	}
}

// collectThermal reads Rockchip PX30/RK3326 TSADC thermal zones (millidegrees C).
func collectThermal() map[string]any {
	out := map[string]any{
		"unit": "°C",
	}
	if t0, ok := readSysfsInt("/sys/class/thermal/thermal_zone0/temp"); ok {
		out["soc_temp_c"] = roundFloat(float64(t0)/1000.0, 1)
	}
	if t1, ok := readSysfsInt("/sys/class/thermal/thermal_zone1/temp"); ok {
		out["gpu_temp_c"] = roundFloat(float64(t1)/1000.0, 1)
	}
	return out
}

// collectDisplayHardware reads the BCT3220 LCD backlight hardware state from sysfs.
func collectDisplayHardware() map[string]any {
	maxBr, okMax := readSysfsInt(filepath.Join(backlightDir, "max_brightness"))
	if !okMax || maxBr <= 0 {
		maxBr = 255
	}
	rawBr, okBr := readSysfsInt(filepath.Join(backlightDir, "actual_brightness"))
	if !okBr {
		rawBr, _ = readSysfsInt(filepath.Join(backlightDir, "brightness"))
	}
	blPower, _ := readSysfsInt(filepath.Join(backlightDir, "bl_power"))

	pct := int64((rawBr*100 + maxBr/2) / maxBr)
	if pct < 0 {
		pct = 0
	} else if pct > 100 {
		pct = 100
	}
	powered := blPower == 0 && rawBr > 0
	stateStr := "OFF"
	if powered {
		stateStr = "ON"
	}

	return map[string]any{
		"state":          stateStr,
		"powered":        powered,
		"brightness":     pct,
		"brightness_255": rawBr,
		"max_brightness": maxBr,
		"bl_power":       blPower,
	}
}

// normalizePowerMeter converts PL7211 dimmer state values into structured telemetry
// for Home Assistant and REST clients.
func normalizePowerMeter(dim map[string]any) map[string]any {
	voltageV, _ := toFloat64(dim["VoltageRms"])
	powerW, _ := toFloat64(dim["PowerWatts"])
	step, _ := toFloat64(dim["RawConductionStep"])
	relayClosed, _ := dim["RelayClosed"].(bool)
	dspRunning, _ := dim["DspRunning"].(bool)
	dspVer, _ := dim["DspVersion"].(string)
	alarmRaw, _ := toFloat64(dim["AlarmRaw"])
	alarmStatus, _ := dim["AlarmStatus"].(string)
	if alarmStatus == "" {
		alarmStatus = "ok"
	}
	var currentEstA float64
	if voltageV > 0 && powerW > 0 {
		currentEstA = roundFloat(powerW/voltageV, 3)
	}

	return map[string]any{
		"voltage_v":          voltageV,
		"active_power_w":     powerW,
		"estimated_current_a": currentEstA,
		"conduction_step":    int64(step),
		"conduction_pct":     roundFloat(step*100.0/1024.0, 1),
		"relay_closed":       relayClosed,
		"dsp_running":        dspRunning,
		"dsp_version":        dspVer,
		"alarm_raw":          int64(alarmRaw),
		"alarm_status":       alarmStatus,
		"fault_active":       int64(alarmRaw) != 0 || (alarmStatus != "ok" && alarmStatus != "normal"),
	}
}

// formatDimmerEntity formats the dimmer state with Home Assistant friendly fields
// (state: "ON"|"OFF", powered: bool, brightness: 0..100, brightness_255: 0..255) alongside all native fields.
func formatDimmerEntity(dim map[string]any) map[string]any {
	out := make(map[string]any, len(dim)+8)
	for k, v := range dim {
		out[k] = v
	}
	powered, ok := dim["State"].(bool)
	if !ok {
		powered, _ = dim["Powered"].(bool)
	}
	brPct, _ := toFloat64(dim["Brightness"])
	br255 := int(math.Round(brPct * 255.0 / 100.0))
	stateStr := "OFF"
	if powered {
		stateStr = "ON"
	}
	out["state"] = stateStr
	out["powered"] = powered
	out["brightness"] = int(brPct)
	out["brightness_255"] = br255
	if mode, ok := dim["Mode"].(string); ok {
		out["mode"] = mode
	}
	if curve, ok := dim["Curve"].(string); ok {
		out["curve"] = curve
	}
	return out
}

func collectSystemMetrics() map[string]any {
	m := map[string]any{}
	if h, err := os.Hostname(); err == nil {
		m["hostname"] = h
	}
	if b, err := os.ReadFile("/proc/uptime"); err == nil {
		fields := strings.Fields(string(b))
		if len(fields) > 0 {
			if sec, err := strconv.ParseFloat(fields[0], 64); err == nil {
				m["uptime_sec"] = int64(sec)
			}
		}
	}
	if b, err := os.ReadFile("/proc/loadavg"); err == nil {
		fields := strings.Fields(string(b))
		if len(fields) >= 3 {
			if l1, err := strconv.ParseFloat(fields[0], 64); err == nil {
				m["load_avg_1m"] = l1
			}
			if l5, err := strconv.ParseFloat(fields[1], 64); err == nil {
				m["load_avg_5m"] = l5
			}
		}
	}
	if b, err := os.ReadFile("/proc/meminfo"); err == nil {
		var totalKB, availKB int64
		for _, line := range strings.Split(string(b), "\n") {
			if strings.HasPrefix(line, "MemTotal:") {
				_, _ = fmt.Sscanf(line, "MemTotal: %d kB", &totalKB)
			} else if strings.HasPrefix(line, "MemAvailable:") {
				_, _ = fmt.Sscanf(line, "MemAvailable: %d kB", &availKB)
			}
		}
		if totalKB > 0 {
			m["mem_total_mb"] = totalKB / 1024
			m["mem_avail_mb"] = availKB / 1024
			usedPct := float64(totalKB-availKB) * 100.0 / float64(totalKB)
			m["mem_used_pct"] = roundFloat(usedPct, 1)
		}
	}
	if b, err := os.ReadFile("/sys/class/net/wlan0/address"); err == nil {
		mac := strings.ToUpper(strings.TrimSpace(string(b)))
		if mac != "" {
			m["mac_addr"] = mac
			m["device_id"] = "mixpad_d1_" + strings.ToLower(strings.ReplaceAll(mac, ":", ""))
		}
	}
	if ifc, err := net.InterfaceByName("wlan0"); err == nil {
		if addrs, err := ifc.Addrs(); err == nil {
			for _, a := range addrs {
				if ipnet, ok := a.(*net.IPNet); ok && ipnet.IP.To4() != nil {
					m["ip_addr"] = ipnet.IP.String()
					break
				}
			}
		}
	}
	if b, err := os.ReadFile("/proc/net/wireless"); err == nil {
		for _, line := range strings.Split(string(b), "\n") {
			line = strings.TrimSpace(line)
			if strings.HasPrefix(line, "wlan0:") {
				fields := strings.Fields(strings.TrimPrefix(line, "wlan0:"))
				if len(fields) >= 3 {
					qualStr := strings.TrimSuffix(fields[1], ".")
					lvlStr := strings.TrimSuffix(fields[2], ".")
					if q, err := strconv.Atoi(qualStr); err == nil {
						m["wifi_link_quality"] = q
					}
					if lvl, err := strconv.Atoi(lvlStr); err == nil {
						if lvl < 0 {
							m["wifi_rssi_dbm"] = lvl
						} else if lvl <= 100 {
							m["wifi_signal_pct"] = lvl
							// Approximate dBm from 0..100% scale if wpa_cli signal_poll doesn't override
							m["wifi_rssi_dbm"] = -100 + (lvl / 2)
						}
					}
				}
			}
		}
	}
	if out, err := exec.Command("wpa_cli", "-i", "wlan0", "signal_poll").Output(); err == nil {
		for _, line := range strings.Split(string(out), "\n") {
			if strings.HasPrefix(line, "RSSI=") {
				if rssi, err := strconv.Atoi(strings.TrimSpace(strings.TrimPrefix(line, "RSSI="))); err == nil && rssi < 0 {
					m["wifi_rssi_dbm"] = rssi
				}
			}
		}
	}
	if out, err := exec.Command("wpa_cli", "-i", "wlan0", "status").Output(); err == nil {
		for _, line := range strings.Split(string(out), "\n") {
			if strings.HasPrefix(line, "ssid=") {
				m["ssid"] = strings.TrimSpace(strings.TrimPrefix(line, "ssid="))
				break
			}
		}
	}
	return m
}
