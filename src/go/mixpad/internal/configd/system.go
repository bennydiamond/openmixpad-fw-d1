package configd

import (
	"fmt"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"syscall"
	"time"

	"mixpad/internal/devname"
	"mixpad/internal/logx"
	"mixpad/internal/systime"
)

const (
	syslogEnvPath       = "/tmp/syslogd.env"
	syslogAppliedPath   = "/tmp/syslogd.applied"
	hostnameTmpPath     = "/tmp/hostname"
	recoverySSIDTmpPath = "/tmp/recovery_ssid" // read by wifi_failover.sh when it opens the hotspot
	improvNameTmpPath   = "/tmp/improv_name"   // likewise
	s01LoggingScript    = "/etc/init.d/S01logging"
	backlightBrightPath = "/sys/class/backlight/backlight/brightness"
	backlightPowerPath  = "/sys/class/backlight/backlight/bl_power"
)

// BuildSyslogdArgs constructs the BusyBox syslogd command-line flags from the
// "syslog" configuration namespace.
func BuildSyslogdArgs(cfg map[string]string) string {
	sizeKB := cfg["local_size_kb"]
	if sizeKB == "" {
		sizeKB = "5120"
	}
	rot := cfg["local_rotate"]
	if rot == "" {
		rot = "2"
	}
	sev, ok := logx.ParseSeverity(cfg["max_severity"])
	if !ok {
		sev = logx.SevInfo
	}
	level := logx.BusyBoxLogLevel(sev)

	args := fmt.Sprintf("-n -s %s -b %s -l %d", sizeKB, rot, level)
	srv := strings.TrimSpace(cfg["server"])
	port := strings.TrimSpace(cfg["port"])
	if port == "" {
		port = "514"
	}
	if cfg["enabled"] == "true" && srv != "" {
		args += fmt.Sprintf(" -L -R %s:%s", srv, port)
	}
	return args
}

func (d *Daemon) applySystemTimeSettings() {
	sysCfg, err := d.GetNamespace("system")
	if err != nil {
		return
	}
	tz := strings.TrimSpace(sysCfg["timezone"])
	if tz != "" {
		if err := systime.ApplyTimezone(systime.DefaultLocaltimePath, systime.DefaultZoneinfoDir, tz); err != nil {
			d.o.Log.Printf("warning: apply timezone %q failed: %v", tz, err)
		}
	}
	ntpEnabled := sysCfg["ntp_enabled"] == "true"
	if err := systime.ApplyNTP(ntpEnabled, sysCfg["ntp_servers"]); err != nil {
		d.o.Log.Printf("warning: apply ntp (enabled=%v) failed: %v", ntpEnabled, err)
	}
}

// HostnameFor is the system hostname for a configuration: derived from the device name (system.device_name, or
// OpenMixPad- and the last three bytes of the Wi-Fi MAC when none is set), which is its sole owner. BusyBox's syslogd
// writes the system hostname as the host of every line (it has no option for another name), so syslog carries it too.
func HostnameFor(all map[string]map[string]string, mac string) string {
	return devname.HostnameOf(all["system"]["device_name"], mac)
}

// applyIdentityAndLogging sets the system hostname (from /tmp/hostname, S01logging puts it back at every start) and
// restarts syslogd when the hostname or its arguments changed, so that it writes the new name.
func (d *Daemon) applyIdentityAndLogging() {
	all := d.GetAllNamespaces()
	hostname := HostnameFor(all, devname.WifiMAC())

	if cur, err := os.Hostname(); err != nil || cur != hostname {
		if err := syscall.Sethostname([]byte(hostname)); err != nil {
			d.o.Log.Printf("warning: set hostname %q failed: %v", hostname, err)
		} else {
			d.o.Log.Printf("notice: system hostname set to %s", hostname)
		}
	}
	_ = os.WriteFile(hostnameTmpPath, []byte(hostname+"\n"), 0644)
	for path, name := range map[string]string{
		recoverySSIDTmpPath: devname.RecoverySSID(all["system"]["recovery_ssid"], hostname),
		improvNameTmpPath:   devname.ImprovName(all["system"]["improv_name"], hostname),
	} {
		if err := os.WriteFile(path+".tmp", []byte(name+"\n"), 0644); err == nil {
			_ = os.Rename(path+".tmp", path)
		}
	}

	args := BuildSyslogdArgs(all["syslog"])
	envContent := fmt.Sprintf("SYSLOGD_ARGS=%q\n", args)
	_ = os.WriteFile(syslogEnvPath, []byte(envContent), 0644)

	signature := fmt.Sprintf("hostname=%s\nargs=%s\n", hostname, args)
	if prev, err := os.ReadFile(syslogAppliedPath); err == nil && string(prev) == signature {
		return
	}
	_ = os.WriteFile(syslogAppliedPath, []byte(signature), 0644)

	if st, err := os.Stat(s01LoggingScript); err == nil && !st.IsDir() {
		if err := exec.Command(s01LoggingScript, "restart").Run(); err != nil {
			d.o.Log.Printf("warning: restart syslogd failed: %v", err)
		} else {
			d.o.Log.Printf("notice: syslogd updated (%s, hostname=%s)", args, hostname)
		}
	}
}

func (d *Daemon) applySystemSettings() {
	d.applySystemTimeSettings()
	d.SyncDisplayBacklight()

	if st, err := os.Stat("/oem/apply_network.sh"); err == nil && !st.IsDir() {
		if err := exec.Command("/oem/apply_network.sh").Run(); err != nil {
			d.o.Log.Printf("warning: apply_network.sh failed: %v", err)
		} else {
			d.o.Log.Printf("notice: network IP configuration applied live")
		}
	}

	d.applyIdentityAndLogging()
}

func writeHardwareBacklightPct(pct int) {
	if pct < 0 {
		pct = 0
	}
	if pct > 100 {
		pct = 100
	}
	raw := (pct*255 + 50) / 100
	if _, err := os.Stat(backlightBrightPath); err == nil {
		if raw == 0 {
			_ = os.WriteFile(backlightBrightPath, []byte("0\n"), 0644)
			_ = os.WriteFile(backlightPowerPath, []byte("4\n"), 0644)
		} else {
			_ = os.WriteFile(backlightPowerPath, []byte("0\n"), 0644)
			_ = os.WriteFile(backlightBrightPath, []byte(fmt.Sprintf("%d\n", raw)), 0644)
		}
	}
}

func parseHHMM(s string) (int, bool) {
	parts := strings.Split(strings.TrimSpace(s), ":")
	if len(parts) != 2 {
		return 0, false
	}
	h, err1 := strconv.Atoi(parts[0])
	m, err2 := strconv.Atoi(parts[1])
	if err1 != nil || err2 != nil || h < 0 || h > 23 || m < 0 || m > 59 {
		return 0, false
	}
	return h*60 + m, true
}

// IsNightWindowActive reports whether t falls inside [startHHMM, endHHMM).
// Overnight windows (e.g. 22:00 to 07:00) wrap cleanly past midnight.
func IsNightWindowActive(t time.Time, startHHMM, endHHMM string) bool {
	sMin, ok1 := parseHHMM(startHHMM)
	eMin, ok2 := parseHHMM(endHHMM)
	if !ok1 || !ok2 || sMin == eMin {
		return false
	}
	curMin := t.Hour()*60 + t.Minute()
	if sMin < eMin {
		return curMin >= sMin && curMin < eMin
	}
	return curMin >= sMin || curMin < eMin
}

func (d *Daemon) currentLocalTime() time.Time {
	now := d.o.NowFunc()
	sysCfg, err := d.GetNamespace("system")
	if err == nil {
		if tz := strings.TrimSpace(sysCfg["timezone"]); tz != "" {
			if loc, lerr := systime.LoadLocation(systime.DefaultZoneinfoDir, tz); lerr == nil && loc != nil {
				return now.In(loc)
			}
		}
	}
	return now
}

func parseNightBrightnessPct(displayCfg map[string]string) int {
	v, err := strconv.Atoi(strings.TrimSpace(displayCfg["night_brightness"]))
	if err != nil || v < 1 || v > 100 {
		return 20
	}
	return v
}

func parseNightSleepTimeout(displayCfg map[string]string, fallback time.Duration) time.Duration {
	v, err := strconv.Atoi(strings.TrimSpace(displayCfg["night_sleep_timeout_sec"]))
	if err == nil && v >= 1 && v <= 3600 {
		return time.Duration(v) * time.Second
	}
	if fallback > 0 {
		return fallback
	}
	return 10 * time.Second
}

func (d *Daemon) computeEffectiveDisplayLocked(now time.Time, displayCfg map[string]string) (pct int, nightActive bool, woken bool, asleep bool) {
	nightEnabled := displayCfg["night_mode_enabled"] == "true"
	inNight := nightEnabled && IsNightWindowActive(now, displayCfg["night_start"], displayCfg["night_end"])
	if d.manualDisplayOff {
		return 0, inNight, false, true
	}
	dayPct, err := strconv.Atoi(strings.TrimSpace(displayCfg["brightness"]))
	if err != nil || dayPct < 0 || dayPct > 100 {
		dayPct = 80
	}
	if !inNight {
		return dayPct, false, false, dayPct == 0
	}

	nightPct := parseNightBrightnessPct(displayCfg)
	if displayCfg["night_screen_off"] != "true" {
		return nightPct, true, false, false
	}
	if !d.wakeUntil.IsZero() && now.Before(d.wakeUntil) {
		return nightPct, true, true, false
	}
	return 0, true, false, true
}

// SleepDisplay turns the LCD backlight off until WakeDisplay is called (e.g. on touch).
func (d *Daemon) SleepDisplay() {
	d.dispMu.Lock()
	d.manualDisplayOff = true
	d.wakeUntil = time.Time{}
	d.dispMu.Unlock()
	d.SyncDisplayBacklight()
}

// ClearDisplayWake clears any active Night Mode temporary wake timeout.
func (d *Daemon) ClearDisplayWake() {
	d.dispMu.Lock()
	d.wakeUntil = time.Time{}
	d.dispMu.Unlock()
}

// TouchDisplayActivity extends the Night Mode sleep timeout only if the display
// is already temporarily awake (e.g., while sliding controls or lifting a finger).
func (d *Daemon) TouchDisplayActivity() {
	now := d.currentLocalTime()
	displayCfg, err := d.GetNamespace("display")
	if err != nil {
		return
	}
	if displayCfg["night_mode_enabled"] != "true" ||
		displayCfg["night_screen_off"] != "true" ||
		!IsNightWindowActive(now, displayCfg["night_start"], displayCfg["night_end"]) {
		return
	}
	timeout := parseNightSleepTimeout(displayCfg, d.o.WakeDuration)

	d.dispMu.Lock()
	if !d.lastDisplayAsleep && !d.wakeUntil.IsZero() && now.Before(d.wakeUntil) {
		d.wakeUntil = now.Add(timeout)
	}
	d.dispMu.Unlock()
}

// WakeDisplay temporarily restores night_brightness during Night Mode screen-off
// sleep, honoring night_sleep_timeout_sec and night_wake_on_button.
func (d *Daemon) WakeDisplay(reason string) (bool, uint32) {
	now := d.currentLocalTime()
	displayCfg, err := d.GetNamespace("display")
	if err != nil {
		return false, 80
	}

	if reason == "button" && displayCfg["night_wake_on_button"] == "false" {
		d.dispMu.Lock()
		curPct := d.lastAppliedPct
		d.dispMu.Unlock()
		if curPct < 0 {
			curPct = 0
		}
		return false, uint32(curPct)
	}

	timeout := parseNightSleepTimeout(displayCfg, d.o.WakeDuration)
	inNight := displayCfg["night_mode_enabled"] == "true" &&
		IsNightWindowActive(now, displayCfg["night_start"], displayCfg["night_end"])
	screenOff := displayCfg["night_screen_off"] == "true"

	d.dispMu.Lock()
	wasAsleep := d.lastDisplayAsleep
	prevPct := d.lastAppliedPct
	d.manualDisplayOff = false
	if inNight && screenOff {
		d.wakeUntil = now.Add(timeout)
	}
	d.dispMu.Unlock()

	if inNight && screenOff && (wasAsleep || prevPct <= 0) && reason != "" {
		d.o.Log.Printf("display: waking from night mode (%s) for %s", reason, timeout)
	}
	d.SyncDisplayBacklight()

	d.dispMu.Lock()
	curPct := d.lastAppliedPct
	d.dispMu.Unlock()
	if curPct < 0 {
		curPct = 0
	}
	return wasAsleep && curPct > 0, uint32(curPct)
}

// ButtonPressed handles a press of a physical button: it wakes the display as WakeDisplay("button") does, and a press
// that did wake it also ends the LCD deghoster. The deghoster may run on a sleeping screen, and its overlay otherwise
// ends only on a touch, so the button is the way to wake the screen out of it. A press on an awake screen, or one that
// night_wake_on_button ignores, leaves the deghoster running.
func (d *Daemon) ButtonPressed() {
	woken, _ := d.WakeDisplay("button")
	if !woken {
		return
	}
	if cfg, err := d.GetNamespace("display"); err != nil || cfg["lcd_deghoster"] != "true" {
		return
	}
	if err := d.Set("display", map[string]string{"lcd_deghoster": "false"}); err != nil {
		d.o.Log.Printf("display: could not end the LCD deghoster after a button wake: %v", err)
		return
	}
	d.o.Log.Printf("display: LCD deghoster ended by a button wake")
}

// GetDisplayPowerState returns the currently applied display sleep state,
// effective brightness percentage (0..100), and whether Night Mode window is active.
func (d *Daemon) GetDisplayPowerState() (asleep bool, brightnessPct uint32, nightActive bool) {
	d.dispMu.Lock()
	defer d.dispMu.Unlock()
	if !d.displayStateInit {
		now := d.currentLocalTime()
		displayCfg, _ := d.GetNamespace("display")
		pct, na, _, a := d.computeEffectiveDisplayLocked(now, displayCfg)
		return a, uint32(pct), na
	}
	pct := d.lastAppliedPct
	if pct < 0 {
		pct = 0
	}
	return d.lastDisplayAsleep, uint32(pct), d.lastNightActive
}

// ReapplyDisplayBacklight writes the effective backlight level to the hardware even when it is the level this daemon already
// believes it set, and returns the display state like GetDisplayPowerState.
//
// SyncDisplayBacklight only writes when its own remembered level changes, so anything else that changes the hardware is
// never undone. That happened after an update: the recovery LCD program turns the backlight up to show its progress and
// leaves it up when it exits, while this daemon still held "asleep, 0%". The UI then drew its black asleep veil over a lit
// screen until the next change of state. A UI that has just connected is the moment to put the hardware right.
func (d *Daemon) ReapplyDisplayBacklight() (asleep bool, brightnessPct uint32, nightActive bool) {
	now := d.currentLocalTime()
	displayCfg, err := d.GetNamespace("display")
	if err != nil {
		return d.GetDisplayPowerState()
	}

	d.dispMu.Lock()
	pct, night, _, sleeping := d.computeEffectiveDisplayLocked(now, displayCfg)
	if d.o.WriteBacklightFunc != nil {
		d.o.WriteBacklightFunc(pct)
	}
	stateChanged := !d.displayStateInit || pct != d.lastAppliedPct || sleeping != d.lastDisplayAsleep || night != d.lastNightActive
	d.lastAppliedPct = pct
	d.lastDisplayAsleep = sleeping
	d.lastNightActive = night
	d.displayStateInit = true
	cb := d.o.OnDisplayPowerChanged
	d.dispMu.Unlock()

	if stateChanged && cb != nil {
		cb(sleeping, uint32(pct), night)
	}
	return sleeping, uint32(pct), night
}

// SyncDisplayBacklight evaluates the current Night Mode schedule and wake timer,
// updates backlight sysfs only when the effective level changes, and notifies
// listeners whenever sleep/brightness/night state changes.
func (d *Daemon) SyncDisplayBacklight() {
	now := d.currentLocalTime()
	displayCfg, err := d.GetNamespace("display")
	if err != nil {
		return
	}

	d.dispMu.Lock()
	pct, nightActive, _, asleep := d.computeEffectiveDisplayLocked(now, displayCfg)
	pctChanged := pct != d.lastAppliedPct
	stateChanged := !d.displayStateInit || pctChanged || asleep != d.lastDisplayAsleep || nightActive != d.lastNightActive
	if pctChanged && d.o.WriteBacklightFunc != nil {
		d.o.WriteBacklightFunc(pct)
	}
	d.lastAppliedPct = pct
	d.lastDisplayAsleep = asleep
	d.lastNightActive = nightActive
	d.displayStateInit = true
	cb := d.o.OnDisplayPowerChanged
	d.dispMu.Unlock()

	if stateChanged && cb != nil {
		cb(asleep, uint32(pct), nightActive)
	}
}
