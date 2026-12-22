package device

import (
	"bufio"
	"bytes"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"math"
	"net"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"mixpad/internal/systime"
)

var (
	lightSensorPaths = []string{
		"/sys/class/sensor_class/light_value",
		"/sys/sensor_class/light_value",
	}
	backlightDir     = "/sys/class/backlight/backlight"
	gpioDebugPath    = "/sys/kernel/debug/gpio"
	gpio118ValuePath = "/sys/class/gpio/gpio118/value"
)

// roundFloat rounds a float64 to the specified number of decimal places.
func roundFloat(val float64, decimals int) float64 {
	pow := math.Pow(10, float64(decimals))
	return math.Round(val*pow) / pow
}

// readALS reads the ambient light level from the STK3311 driver sysfs node.
func readALS() map[string]any {
	var rawStr string
	for _, p := range lightSensorPaths {
		if b, err := os.ReadFile(p); err == nil {
			rawStr = strings.TrimSpace(string(b))
			break
		}
	}
	if rawStr == "" {
		return map[string]any{"available": false}
	}
	rawVal, err := strconv.ParseFloat(rawStr, 64)
	if err != nil {
		return map[string]any{"available": false, "raw": rawStr}
	}

	lux := roundFloat(rawVal*0.1, 1)
	cat := "normal"
	switch {
	case rawVal < 10:
		cat = "pitch_dark"
	case rawVal < 50:
		cat = "dim"
	case rawVal < 300:
		cat = "indoor"
	case rawVal < 1000:
		cat = "bright"
	default:
		cat = "very_bright"
	}
	return map[string]any{
		"available":       true,
		"illuminance_lux": lux,
		"raw_adc":         int64(rawVal),
		"category":        cat,
		"unit":            "lx",
	}
}

// readMicHardwareMuted checks if the physical top privacy mute latch is active
// (which physically cuts VDD bias to the MEMS microphones and illuminates the red LED, gpio-118 is hi).
func readMicHardwareMuted() bool {
	if b, err := os.ReadFile(gpio118ValuePath); err == nil {
		return strings.TrimSpace(string(b)) == "1"
	}
	if b, err := os.ReadFile(gpioDebugPath); err == nil {
		scanner := bufio.NewScanner(bytes.NewReader(b))
		for scanner.Scan() {
			line := scanner.Text()
			if strings.Contains(line, "gpio-118") || strings.Contains(line, "Mic Status") {
				if strings.Contains(line, " in  hi") || strings.Contains(line, " in hi") {
					return true
				}
				if strings.Contains(line, " in  lo") || strings.Contains(line, " in lo") {
					return false
				}
			}
		}
	}
	return false
}

// readThermal reads the SoC and GPU temperature, prioritizing thermald's authoritative
// status snapshot with fallback to direct sysfs thermal zones.
func readThermal() map[string]any {
	// 1. Authoritative thermald status file
	statusPaths := []string{
		"/var/run/thermal_watchdog.status",
		"/run/thermal_watchdog.status",
		"/tmp/thermal_watchdog.status",
	}
	for _, p := range statusPaths {
		if data, err := os.ReadFile(p); err == nil {
			var st map[string]any
			if json.Unmarshal(data, &st) == nil {
				soc, _ := toFloat64(st["soc_temperature"])
				gpu, _ := toFloat64(st["gpu_temperature"])
				if soc > 0 {
					return map[string]any{
						"soc_temp_c":         roundFloat(soc, 1),
						"gpu_temp_c":         roundFloat(gpu, 1),
						"soc_temperature":    roundFloat(soc, 1),
						"gpu_temperature":    roundFloat(gpu, 1),
						"temperature":        roundFloat(math.Max(soc, gpu), 1),
						"target_temperature": st["target_temperature"],
						"throttle_level":     st["throttle_level"],
						"throttle_tier_name": st["throttle_tier_name"],
						"tier_name":          st["throttle_tier_name"],
						"active_cores":       st["active_cores"],
						"cpu_max_freq_khz":   st["cpu_max_freq_khz"],
						"cpu_cur_freq_khz":   st["cpu_cur_freq_khz"],
						"cpu_governor":       st["cpu_governor"],
						"watchdog_alive":     st["watchdog_alive"],
						"unit":               "°C",
						"source":             "thermald",
					}
				}
			}
		}
	}

	// 2. Direct sysfs fallback if thermald is offline
	var socTemp, gpuTemp float64
	var found bool
	if b, err := os.ReadFile("/sys/class/thermal/thermal_zone0/temp"); err == nil {
		if t, err := strconv.ParseFloat(strings.TrimSpace(string(b)), 64); err == nil {
			socTemp = roundFloat(t/1000.0, 1)
			found = true
		}
	}
	if b, err := os.ReadFile("/sys/class/thermal/thermal_zone1/temp"); err == nil {
		if t, err := strconv.ParseFloat(strings.TrimSpace(string(b)), 64); err == nil {
			gpuTemp = roundFloat(t/1000.0, 1)
		} else {
			gpuTemp = socTemp
		}
	} else {
		gpuTemp = socTemp
	}

	if !found {
		return map[string]any{"available": false}
	}
	return map[string]any{
		"soc_temp_c":         socTemp,
		"gpu_temp_c":         gpuTemp,
		"soc_temperature":    socTemp,
		"gpu_temperature":    gpuTemp,
		"temperature":        roundFloat(math.Max(socTemp, gpuTemp), 1),
		"throttle_level":     0,
		"throttle_tier_name": "Tier 0 (Normal)",
		"tier_name":          "Tier 0 (Normal)",
		"unit":               "°C",
		"source":             "sysfs",
	}
}

// readWiFiStats reads the current Wi-Fi link parameters.
// Uses wpa_cli -i wlan0 signal_poll for true RF values, falling back to /proc/net/wireless.
func readWiFiStats() (rssiDbm int, qualityPct int, speedMbps int) {
	qualityPct = 100
	rssiDbm = -50
	speedMbps = 0

	out, err := exec.Command("wpa_cli", "-i", "wlan0", "signal_poll").Output()
	if err == nil && len(out) > 0 {
		var foundRSSI bool
		for _, line := range strings.Split(string(out), "\n") {
			parts := strings.SplitN(line, "=", 2)
			if len(parts) == 2 {
				k := strings.TrimSpace(parts[0])
				v := strings.TrimSpace(parts[1])
				switch k {
				case "RSSI":
					if val, err := strconv.Atoi(v); err == nil {
						rssiDbm = val
						foundRSSI = true
					}
				case "LINKSPEED":
					if val, err := strconv.Atoi(v); err == nil {
						speedMbps = val
					}
				}
			}
		}
		if foundRSSI {
			switch {
			case rssiDbm <= -100:
				qualityPct = 0
			case rssiDbm >= -50:
				qualityPct = 100
			default:
				qualityPct = 2 * (rssiDbm + 100)
			}
			return rssiDbm, qualityPct, speedMbps
		}
	}

	b, err := os.ReadFile("/proc/net/wireless")
	if err != nil {
		return rssiDbm, qualityPct, speedMbps
	}
	lines := strings.Split(string(b), "\n")
	for _, l := range lines {
		if strings.Contains(l, "wlan0:") {
			fields := strings.Fields(l)
			if len(fields) >= 4 {
				qualStr := strings.TrimSuffix(fields[2], ".")
				levelStr := strings.TrimSuffix(fields[3], ".")
				if q, err := strconv.ParseFloat(qualStr, 64); err == nil {
					qualityPct = int(math.Round(q))
				}
				if lvl, err := strconv.ParseFloat(levelStr, 64); err == nil {
					if lvl > 0 && lvl <= 100 {
						rssiDbm = int(math.Round(lvl/2.0)) - 100
					} else {
						rssiDbm = int(math.Round(lvl))
					}
				}
			}
			break
		}
	}
	return rssiDbm, qualityPct, speedMbps
}

// readNetworkDetails returns the active IPv4 address, MAC address, and subnet mask.
func readNetworkDetails() (ip string, mac string, netmask string) {
	ip = "127.0.0.1"
	mac = ""
	netmask = "255.255.255.0"
	if iface, err := net.InterfaceByName("wlan0"); err == nil {
		mac = iface.HardwareAddr.String()
		if addrs, err := iface.Addrs(); err == nil {
			for _, addr := range addrs {
				if ipnet, ok := addr.(*net.IPNet); ok && !ipnet.IP.IsLoopback() {
					if ip4 := ipnet.IP.To4(); ip4 != nil {
						ip = ip4.String()
						if len(ipnet.Mask) == 4 {
							netmask = net.IP(ipnet.Mask).String()
						}
						break
					}
				}
			}
		}
	}
	return ip, strings.ToUpper(mac), netmask
}

// readNetworkInterfaces returns the active IP and MAC address of wlan0 or default interface.
func readNetworkInterfaces() (ip string, mac string) {
	ip, mac, _ = readNetworkDetails()
	return ip, mac
}

// parseGatewayHex decodes an 8-character little-endian IPv4 hex string from /proc/net/route.
func parseGatewayHex(gwHex string) string {
	if len(gwHex) == 8 {
		if d, err := hex.DecodeString(gwHex); err == nil && len(d) == 4 {
			return fmt.Sprintf("%d.%d.%d.%d", d[3], d[2], d[1], d[0])
		}
	}
	return ""
}

// readDefaultGateway parses /proc/net/route to find the active default gateway IP.
func readDefaultGateway() string {
	b, err := os.ReadFile("/proc/net/route")
	if err != nil {
		return ""
	}
	var bestGW string
	lines := strings.Split(string(b), "\n")
	for _, line := range lines {
		fields := strings.Fields(line)
		if len(fields) >= 4 && fields[1] == "00000000" {
			gw := parseGatewayHex(fields[2])
			if gw != "" && gw != "0.0.0.0" {
				if fields[0] == "wlan0" {
					return gw
				}
				if bestGW == "" {
					bestGW = gw
				}
			}
		}
	}
	return bestGW
}

// readDNSServers parses /tmp/resolv.conf and /etc/resolv.conf for the active primary DNS resolver.
func readDNSServers() string {
	for _, p := range []string{"/tmp/resolv.conf", "/etc/resolv.conf"} {
		b, err := os.ReadFile(p)
		if err != nil {
			continue
		}
		for _, line := range strings.Split(string(b), "\n") {
			line = strings.TrimSpace(line)
			if strings.HasPrefix(line, "nameserver") {
				fields := strings.Fields(line)
				if len(fields) >= 2 {
					ns := fields[1]
					if ip := net.ParseIP(ns); ip != nil && !ip.IsLoopback() {
						return ns
					}
				}
			}
		}
	}
	return ""
}

// CollectDisplayHardware reads current hardware backlight state directly.
func CollectDisplayHardware() map[string]any {
	curBrightness255 := uint32(204)
	if b, err := os.ReadFile(backlightDir + "/brightness"); err == nil {
		if val, err := strconv.Atoi(strings.TrimSpace(string(b))); err == nil {
			curBrightness255 = uint32(val)
		}
	}
	curPct := uint32(math.Round(float64(curBrightness255) * 100.0 / 255.0))
	state := "ON"
	if curBrightness255 == 0 {
		state = "OFF"
	}
	return map[string]any{
		"state":          state,
		"brightness":     curBrightness255,
		"brightness_pct": curPct,
		"max_brightness": uint32(255),
	}
}

// CollectStorageMetrics reads /proc/mounts to identify all writable (non-ro),
// persistent physical block filesystems on the device (such as /userdata and /orb_data)
// and queries statfs for capacity and available space.
func CollectStorageMetrics() (map[string]any, []map[string]any) {
	return collectStorageMetrics()
}

// CollectSystemMetrics returns overall system health, storage, and wireless telemetry.
func CollectSystemMetrics() map[string]any {
	return collectSystemMetrics()
}

// NormalizePowerMeter converts PL7211 dimmer state values and org.mixpad.Energy
// into a normalized power meter entity compliant with Home Assistant energy and sensor schemas.
func NormalizePowerMeter(dim map[string]any, energy map[string]any) map[string]any {
	return normalizePowerMeter(dim, energy)
}

// FormatDimmerEntity formats the dimmer state with Home Assistant friendly fields.
func FormatDimmerEntity(dim map[string]any) map[string]any {
	return formatDimmerEntity(dim)
}

// FormatDisplayEntity formats the BCT3220 display and backlight settings for Home Assistant.
func FormatDisplayEntity(disp map[string]any) map[string]any {
	return formatDisplayEntity(disp)
}

func collectStorageMetrics() (map[string]any, []map[string]any) {
	mounts := []map[string]any{}
	b, err := os.ReadFile("/proc/mounts")
	if err != nil {
		return map[string]any{}, mounts
	}

	seen := map[string]bool{}
	var userdataTotalMB, userdataAvailMB, userdataUsedMB int64
	var userdataUsedPct float64

	for _, line := range strings.Split(string(b), "\n") {
		fields := strings.Fields(line)
		if len(fields) < 4 {
			continue
		}
		dev, target, fstype, opts := fields[0], fields[1], fields[2], fields[3]

		// Only inspect physical block devices
		if !strings.HasPrefix(dev, "/dev/") {
			continue
		}

		// Skip pseudo/virtual and tmp filesystems
		switch fstype {
		case "tmpfs", "devtmpfs", "proc", "sysfs", "debugfs", "pstore", "cgroup",
			"configfs", "functionfs", "squashfs", "overlay", "overlayfs", "devpts", "tracefs":
			continue
		}
		// Skip /tmp, /dev, /run, /root, /sys, /proc
		if strings.HasPrefix(target, "/tmp") || strings.HasPrefix(target, "/dev") ||
			strings.HasPrefix(target, "/run") || strings.HasPrefix(target, "/sys") ||
			strings.HasPrefix(target, "/proc") || target == "/rom" {
			continue
		}
		// Skip read-only mounts
		optList := strings.Split(opts, ",")
		isRO := false
		for _, o := range optList {
			if o == "ro" {
				isRO = true
				break
			}
		}
		if isRO {
			continue
		}
		// Skip if target is a file rather than directory (e.g. bind mounts)
		if fi, err := os.Stat(target); err != nil || !fi.IsDir() {
			continue
		}
		if seen[target] {
			continue
		}
		seen[target] = true

		var st syscall.Statfs_t
		if err := syscall.Statfs(target, &st); err != nil {
			continue
		}
		bsize := uint64(st.Bsize)
		totalMB := int64((st.Blocks * bsize) / (1024 * 1024))
		if totalMB <= 0 {
			continue
		}
		availMB := int64((st.Bavail * bsize) / (1024 * 1024))
		freeMB := int64((st.Bfree * bsize) / (1024 * 1024))
		usedMB := totalMB - freeMB
		if usedMB < 0 {
			usedMB = 0
		}
		var usedPct float64
		if totalMB > 0 {
			usedPct = roundFloat(float64(usedMB)*100.0/float64(totalMB), 1)
		}

		item := map[string]any{
			"mount":      target,
			"filesystem": dev,
			"fstype":     fstype,
			"total_mb":   totalMB,
			"avail_mb":   availMB,
			"used_mb":    usedMB,
			"used_pct":   usedPct,
		}
		mounts = append(mounts, item)

		if target == "/userdata" {
			userdataTotalMB = totalMB
			userdataAvailMB = availMB
			userdataUsedMB = usedMB
			userdataUsedPct = usedPct
		}
	}

	summary := map[string]any{
		"disk_total_mb": userdataTotalMB,
		"disk_avail_mb": userdataAvailMB,
		"disk_used_mb":  userdataUsedMB,
		"disk_used_pct": userdataUsedPct,
	}
	return summary, mounts
}

// collectSystemMetrics returns overall system health, storage, and wireless telemetry.
func collectSystemMetrics() map[string]any {
	return mergeMaps(collectIdentityMetrics(), collectWiFiMetrics(), collectLoadMetrics())
}

// collectIdentityMetrics returns the time and network part of the system metrics.
func collectIdentityMetrics() map[string]any {
	var uptimeSec int64
	if b, err := os.ReadFile("/proc/uptime"); err == nil {
		fields := strings.Fields(string(b))
		if len(fields) > 0 {
			if up, err := strconv.ParseFloat(fields[0], 64); err == nil {
				uptimeSec = int64(up)
			}
		}
	}

	ip, mac, netmask := readNetworkDetails()
	gw := readDefaultGateway()
	dns := readDNSServers()
	hostname, _ := os.Hostname()
	if hostname == "" {
		hostname = "mixpad-d1"
	}

	cleanMac := strings.ToLower(strings.ReplaceAll(mac, ":", ""))
	deviceID := "mixpad_d1_" + cleanMac
	if cleanMac == "" {
		deviceID = "mixpad_d1"
	}

	tz := systime.DetectTimezone("", "")
	nowLocal := systime.CurrentTime("", tz)

	return map[string]any{
		"hostname":    hostname,
		"uptime_sec":  uptimeSec,
		"time_iso":    nowLocal.Format(time.RFC3339),
		"date":        nowLocal.Format("2006-01-02"),
		"time":        nowLocal.Format("15:04:05"),
		"time_hhmm":   nowLocal.Format("15:04"),
		"timezone":    tz,
		"offset":      nowLocal.Format("-07:00"),
		"ntp_running": systime.IsNTPRunning(),
		"ip_addr":     ip,
		"mac_addr":    mac,
		"netmask":     netmask,
		"gateway":     gw,
		"dns":         dns,
		"device_id":   deviceID,
	}
}

// collectWiFiMetrics returns the Wi-Fi part of the system metrics: the network the device is connected to and the
// signal.
func collectWiFiMetrics() map[string]any {
	rssi, qual, speed := readWiFiStats()
	ssid := ""
	if out, err := exec.Command("wpa_cli", "-i", "wlan0", "status").Output(); err == nil {
		ssid = connectedSSID(out)
	}
	return map[string]any{
		"ssid":                 ssid,
		"wifi_rssi_dbm":        rssi,
		"wifi_signal_pct":      qual,
		"wifi_link_quality":    qual,
		"wifi_link_speed_mbps": speed,
	}
}

// connectedSSID is the network name in `wpa_cli status` output, or "" unless the link is up (wpa_state=COMPLETED).
func connectedSSID(status []byte) string {
	ssid, completed := "", false
	for _, line := range strings.Split(string(status), "\n") {
		k, v, ok := strings.Cut(strings.TrimSpace(line), "=")
		if !ok {
			continue
		}
		switch k {
		case "wpa_state":
			completed = v == "COMPLETED"
		case "ssid":
			ssid = unescapeSSID(v)
		}
	}
	if !completed {
		return ""
	}
	return ssid
}

// collectLoadMetrics returns the load, CPU usage, memory and storage part of the system metrics.
func collectLoadMetrics() map[string]any {
	var load1, load5, load15 float64
	if b, err := os.ReadFile("/proc/loadavg"); err == nil {
		load1, load5, load15 = parseLoadAvg(string(b))
	}
	cpuUsagePct := sampleCPUUsage()

	var memTotal, memAvail int64
	if b, err := os.ReadFile("/proc/meminfo"); err == nil {
		lines := strings.Split(string(b), "\n")
		for _, l := range lines {
			if strings.HasPrefix(l, "MemTotal:") {
				fields := strings.Fields(l)
				if len(fields) >= 2 {
					memTotal, _ = strconv.ParseInt(fields[1], 10, 64)
				}
			} else if strings.HasPrefix(l, "MemAvailable:") {
				fields := strings.Fields(l)
				if len(fields) >= 2 {
					memAvail, _ = strconv.ParseInt(fields[1], 10, 64)
				}
			}
		}
	}
	memTotalMB := memTotal / 1024
	memAvailMB := memAvail / 1024
	memUsedPct := float64(0)
	if memTotalMB > 0 {
		memUsedPct = roundFloat(float64(memTotalMB-memAvailMB)*100.0/float64(memTotalMB), 1)
	}

	diskSummary, storageList := collectStorageMetrics()
	return map[string]any{
		"load_avg_1m":   roundFloat(load1, 2),
		"load_avg_5m":   roundFloat(load5, 2),
		"load_avg_15m":  roundFloat(load15, 2),
		"cpu_usage_pct": cpuUsagePct,
		"mem_total_mb":  memTotalMB,
		"mem_avail_mb":  memAvailMB,
		"mem_used_pct":  memUsedPct,
		"disk_total_mb": diskSummary["disk_total_mb"],
		"disk_avail_mb": diskSummary["disk_avail_mb"],
		"disk_used_mb":  diskSummary["disk_used_mb"],
		"disk_used_pct": diskSummary["disk_used_pct"],
		"storage":       storageList,
	}
}

func mergeMaps(maps ...map[string]any) map[string]any {
	n := 0
	for _, m := range maps {
		n += len(m)
	}
	out := make(map[string]any, n)
	for _, m := range maps {
		for k, v := range m {
			out[k] = v
		}
	}
	return out
}

// normalizePowerMeter converts PL7211 dimmer state values and org.mixpad.Energy
// into a normalized power meter entity compliant with Home Assistant energy and sensor schemas.
func normalizePowerMeter(dim map[string]any, energy map[string]any) map[string]any {
	v, _ := toFloat64(dim["VoltageRms"])
	p, _ := toFloat64(dim["PowerWatts"])
	step, _ := toFloat64(dim["RawConductionStep"])
	relay, _ := dim["RelayClosed"].(bool)
	alarm, _ := toFloat64(dim["AlarmRaw"])
	alarmStatus, _ := dim["AlarmStatus"].(string)
	dspRunning, _ := dim["DspRunning"].(bool)
	dspVersion, _ := dim["DspVersion"].(string)
	faultActive, _ := dim["FaultActive"].(bool)

	condPct := roundFloat((step/1024.0)*100.0, 1)
	if condPct > 100.0 {
		condPct = 100.0
	}

	var estCurrent float64
	if v > 0 && p > 0 {
		estCurrent = roundFloat(p/v, 3)
	}

	apparentPower := roundFloat(p, 1)
	powerFactor := 1.0
	reactivePower := 0.0

	var todayWh, todayKWh, yesterdayKWh, totalKWh float64
	if energy != nil {
		todayWh, _ = toFloat64(energy["EnergyTodayWh"])
		todayKWh, _ = toFloat64(energy["EnergyTodayKwh"])
		yesterdayKWh, _ = toFloat64(energy["EnergyYesterdayKwh"])
		totalKWh, _ = toFloat64(energy["EnergyTotalKwh"])
	}
	todayWh = roundFloat(todayWh, 1)
	todayKWh = roundFloat(todayKWh, 3)
	yesterdayKWh = roundFloat(yesterdayKWh, 3)
	totalKWh = roundFloat(totalKWh, 3)

	return map[string]any{
		"voltage_v":            v,
		"active_power_w":       p,
		"apparent_power_va":    apparentPower,
		"reactive_power_var":   reactivePower,
		"power_factor":         powerFactor,
		"estimated_current_a":  estCurrent,
		"relay_closed":         relay,
		"conduction_step":      int(step),
		"conduction_pct":       condPct,
		"alarm_raw":            int(alarm),
		"alarm_status":         alarmStatus,
		"dsp_running":          dspRunning,
		"dsp_version":          dspVersion,
		"fault_active":         faultActive,
		"energy_today_kwh":     todayKWh,
		"energy_yesterday_kwh": yesterdayKWh,
		"energy_total_kwh":     totalKWh,
		"energy_today_wh":      todayWh,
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
	mode, _ := dim["Mode"].(string)
	if mode == "" {
		mode, _ = dim["mode"].(string)
	}
	if strings.EqualFold(mode, "switch") {
		if powered {
			brPct = 100
			br255 = 255
			out["Brightness"] = uint32(100)
		} else {
			brPct = 0
			br255 = 0
			out["Brightness"] = uint32(0)
		}
	}
	out["state"] = stateStr
	out["powered"] = powered
	out["brightness"] = int(brPct)
	out["brightness_255"] = br255
	if mode != "" {
		out["mode"] = mode
	}
	if curve, ok := dim["Curve"].(string); ok {
		out["curve"] = curve
	}
	return out
}

// formatDisplayEntity formats the BCT3220 display and backlight settings for Home Assistant.
func formatDisplayEntity(disp map[string]any) map[string]any {
	out := make(map[string]any)
	state := "ON"
	if s, ok := disp["state"].(string); ok && strings.EqualFold(s, "OFF") {
		state = "OFF"
	}
	out["state"] = state

	br255 := uint32(204)
	if b, ok := disp["brightness"].(uint32); ok {
		br255 = b
	} else if bf, ok := disp["brightness"].(float64); ok {
		br255 = uint32(bf)
	} else if bi, ok := disp["brightness"].(int); ok {
		br255 = uint32(bi)
	}
	out["brightness"] = br255

	brPct := uint32(math.Round(float64(br255) * 100.0 / 255.0))
	if bp, ok := disp["brightness_pct"].(uint32); ok {
		brPct = bp
	} else if bpf, ok := disp["brightness_pct"].(float64); ok {
		brPct = uint32(bpf)
	} else if bpi, ok := disp["brightness_pct"].(int); ok {
		brPct = uint32(bpi)
	}
	out["brightness_pct"] = brPct
	out["max_brightness"] = uint32(255)

	if ab, ok := disp["auto_brightness"].(bool); ok {
		out["auto_brightness"] = ab
	}
	if nm, ok := disp["night_mode_enabled"].(bool); ok {
		out["night_mode_enabled"] = nm
	}
	if nb, ok := disp["night_brightness"].(int); ok {
		out["night_brightness"] = nb
	}
	if nso, ok := disp["night_screen_off"].(bool); ok {
		out["night_screen_off"] = nso
	}
	if nst, ok := disp["night_sleep_timeout_sec"].(int); ok {
		out["night_sleep_timeout_sec"] = nst
	}
	if nwb, ok := disp["night_wake_on_button"].(bool); ok {
		out["night_wake_on_button"] = nwb
	}
	if ns, ok := disp["night_start"].(string); ok {
		out["night_start"] = ns
	}
	if ne, ok := disp["night_end"].(string); ok {
		out["night_end"] = ne
	}
	if ahe, ok := disp["auto_home_enabled"].(bool); ok {
		out["auto_home_enabled"] = ahe
	}
	if aht, ok := disp["auto_home_timeout_sec"].(int); ok {
		out["auto_home_timeout_sec"] = aht
	}
	if cb, ok := disp["configured_brightness"].(int); ok {
		out["configured_brightness"] = cb
	}
	if a, ok := disp["asleep"].(bool); ok {
		out["asleep"] = a
	}
	if na, ok := disp["night_active"].(bool); ok {
		out["night_active"] = na
	}
	if ep, ok := disp["effective_brightness_pct"].(uint32); ok {
		out["effective_brightness_pct"] = ep
	} else if epi, ok := disp["effective_brightness_pct"].(int); ok {
		out["effective_brightness_pct"] = uint32(epi)
	} else if epf, ok := disp["effective_brightness_pct"].(float64); ok {
		out["effective_brightness_pct"] = uint32(epf)
	}
	return out
}

func toFloat64(val any) (float64, bool) {
	switch v := val.(type) {
	case float64:
		return v, true
	case float32:
		return float64(v), true
	case int:
		return float64(v), true
	case int32:
		return float64(v), true
	case int64:
		return float64(v), true
	case uint:
		return float64(v), true
	case uint32:
		return float64(v), true
	case uint64:
		return float64(v), true
	case string:
		if f, err := strconv.ParseFloat(v, 64); err == nil {
			return f, true
		}
	}
	return 0, false
}

// parseLoadAvg extracts 1m, 5m, and 15m load averages from /proc/loadavg.
func parseLoadAvg(raw string) (load1, load5, load15 float64) {
	fields := strings.Fields(raw)
	if len(fields) >= 3 {
		load1, _ = strconv.ParseFloat(fields[0], 64)
		load5, _ = strconv.ParseFloat(fields[1], 64)
		load15, _ = strconv.ParseFloat(fields[2], 64)
	}
	return load1, load5, load15
}

// parseCPUStat parses the aggregate "cpu " line from /proc/stat into total and idle jiffies.
func parseCPUStat(raw string) (total, idle uint64, ok bool) {
	for _, line := range strings.Split(raw, "\n") {
		fields := strings.Fields(line)
		if len(fields) < 5 || fields[0] != "cpu" {
			continue
		}
		for i, f := range fields[1:] {
			v, err := strconv.ParseUint(f, 10, 64)
			if err != nil {
				return 0, 0, false
			}
			total += v
			if i == 3 || i == 4 { // idle + iowait
				idle += v
			}
		}
		return total, idle, total > 0
	}
	return 0, 0, false
}

type cpuUsageTracker struct {
	mu          sync.Mutex
	initialized bool
	prevTotal   uint64
	prevIdle    uint64
	lastPct     float64
}

func (t *cpuUsageTracker) update(total, idle uint64) float64 {
	t.mu.Lock()
	defer t.mu.Unlock()
	if total == 0 {
		return t.lastPct
	}
	if !t.initialized {
		t.initialized = true
		t.prevTotal = total
		t.prevIdle = idle
		if idle <= total {
			t.lastPct = roundFloat(float64(total-idle)*100.0/float64(total), 1)
		}
		return t.lastPct
	}
	if total <= t.prevTotal {
		return t.lastPct
	}
	deltaTotal := total - t.prevTotal
	var deltaIdle uint64
	if idle >= t.prevIdle {
		deltaIdle = idle - t.prevIdle
	}
	if deltaIdle > deltaTotal {
		deltaIdle = deltaTotal
	}
	t.prevTotal = total
	t.prevIdle = idle
	t.lastPct = roundFloat(float64(deltaTotal-deltaIdle)*100.0/float64(deltaTotal), 1)
	return t.lastPct
}

var globalCPUTracker cpuUsageTracker

func sampleCPUUsage() float64 {
	b, err := os.ReadFile("/proc/stat")
	if err != nil {
		return 0
	}
	total, idle, ok := parseCPUStat(string(b))
	if !ok {
		return 0
	}
	return globalCPUTracker.update(total, idle)
}
