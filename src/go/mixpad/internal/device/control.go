package device

import (
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"net"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/configd"
	"mixpad/internal/coordinator"
	"mixpad/internal/devname"
	"mixpad/internal/sysreboot"
	"mixpad/internal/systime"
	"mixpad/internal/uid"
)

// dimmerTargetPct turns the brightness field a client used into the dimmer's 0..100 percentage, or nil
// when the request sets no brightness. The three fields name one setting, so more than one is an
// error rather than a guess about which wins. 0 means off; any other 0..255 value is at least 1%.
func dimmerTargetPct(ctrl DimmerControl) (*uint32, error) {
	given := 0
	for _, f := range []*uint32{ctrl.Brightness, ctrl.BrightnessPct, ctrl.Brightness255} {
		if f != nil {
			given++
		}
	}
	if given > 1 {
		return nil, errors.New("set only one of brightness, brightness_pct and brightness_255")
	}
	if ctrl.BrightnessPct != nil {
		p := min(*ctrl.BrightnessPct, 100)
		return &p, nil
	}
	b255 := ctrl.Brightness255
	if b255 == nil {
		b255 = ctrl.Brightness
	}
	if b255 == nil {
		return nil, nil
	}
	b := min(*b255, 255)
	p := uint32(math.Round(float64(b) * 100.0 / 255.0))
	if p == 0 && b > 0 {
		p = 1
	}
	return &p, nil
}

// SetDimmer controls the dimmer using high-level state, brightness, or mode parameters.
func (m *Manager) SetDimmer(ctrl DimmerControl) (map[string]any, error) {
	// Refuse an ambiguous request before changing anything, so a rejected request has no effect.
	targetPct, err := dimmerTargetPct(ctrl)
	if err != nil {
		return nil, err
	}
	if m.conn == nil {
		return nil, errors.New("dbus unavailable")
	}
	obj := m.conn.Object(coordinator.BusName, coordinator.Path)

	// Mode change
	if ctrl.Mode != "" {
		call := obj.Call(coordinator.Iface+".SetMode", 0, ctrl.Mode)
		if call.Err != nil {
			return nil, call.Err
		}
	}

	// Curve change
	if ctrl.Curve != "" {
		call := obj.Call(coordinator.Iface+".SetCurve", 0, ctrl.Curve)
		if call.Err != nil {
			return nil, call.Err
		}
	}

	// Step delta
	if ctrl.Delta != nil {
		call := obj.Call(coordinator.Iface+".StepBrightness", 0, *ctrl.Delta)
		if call.Err != nil {
			return nil, call.Err
		}
		return m.GetDimmer(), nil
	}

	// State toggle
	if strings.EqualFold(ctrl.State, "TOGGLE") {
		call := obj.Call(coordinator.Iface+".Toggle", 0)
		if call.Err != nil {
			return nil, call.Err
		}
		return m.GetDimmer(), nil
	}

	// Turn OFF
	if strings.EqualFold(ctrl.State, "OFF") || (ctrl.Powered != nil && !*ctrl.Powered) {
		call := obj.Call(coordinator.Iface+".TurnOff", 0)
		if call.Err != nil {
			return nil, call.Err
		}
		return m.GetDimmer(), nil
	}

	// Turn ON / Set Brightness (validated above, before anything was changed)
	currentDim := m.fetchDimmerMap()
	curMode, _ := currentDim["Mode"].(string)
	if ctrl.Mode != "" {
		curMode = ctrl.Mode
	}
	if strings.EqualFold(curMode, "switch") && targetPct != nil {
		if *targetPct > 0 {
			v := uint32(100)
			targetPct = &v
		} else {
			v := uint32(0)
			targetPct = &v
		}
	}

	if targetPct != nil {
		call := obj.Call(coordinator.Iface+".SetBrightness", 0, *targetPct)
		if call.Err != nil {
			return nil, call.Err
		}
	} else if strings.EqualFold(ctrl.State, "ON") || (ctrl.Powered != nil && *ctrl.Powered) {
		call := obj.Call(coordinator.Iface+".TurnOn", 0)
		if call.Err != nil {
			return nil, call.Err
		}
	}

	return m.GetDimmer(), nil
}

// ExecuteDimmerAction executes a discrete named dimmer action.
func (m *Manager) ExecuteDimmerAction(action string, val *uint32, delta *int32, mode, curve string) (map[string]any, error) {
	if m.conn == nil {
		return nil, errors.New("dbus unavailable")
	}
	obj := m.conn.Object(coordinator.BusName, coordinator.Path)
	var call *dbus.Call

	switch strings.ToLower(action) {
	case "on", "turn_on":
		call = obj.Call(coordinator.Iface+".TurnOn", 0)
	case "off", "turn_off":
		call = obj.Call(coordinator.Iface+".TurnOff", 0)
	case "toggle":
		call = obj.Call(coordinator.Iface+".Toggle", 0)
	case "brightness", "set_brightness":
		target := uint32(0)
		if val != nil {
			target = *val
		}
		currentDim := m.fetchDimmerMap()
		curMode, _ := currentDim["Mode"].(string)
		if strings.EqualFold(curMode, "switch") {
			if target > 0 {
				target = 100
			} else {
				target = 0
			}
		}
		call = obj.Call(coordinator.Iface+".SetBrightness", 0, target)
	case "step", "step_brightness":
		d := int32(0)
		if delta != nil {
			d = *delta
		}
		call = obj.Call(coordinator.Iface+".StepBrightness", 0, d)
	case "mode", "set_mode":
		call = obj.Call(coordinator.Iface+".SetMode", 0, mode)
	case "curve", "set_curve":
		call = obj.Call(coordinator.Iface+".SetCurve", 0, curve)
	case "reset_chip":
		call = obj.Call(coordinator.Iface+".ResetChip", 0)
	default:
		return nil, fmt.Errorf("unknown dimmer action %q", action)
	}

	if call.Err != nil {
		return nil, call.Err
	}
	return m.GetDimmer(), nil
}

// SetDisplay controls LCD power, backlight brightness, and night mode settings.
func (m *Manager) SetDisplay(ctrl DisplayControl) (map[string]any, error) {
	if ctrl.ScreenCommand != "" {
		if err := m.SendScreenCommand(ctrl.ScreenCommand); err != nil {
			return nil, err
		}
	}

	var targetBrightness255 *uint32
	if ctrl.Brightness != nil {
		b := *ctrl.Brightness
		if b > 255 {
			b = 255
		}
		targetBrightness255 = &b
	} else if ctrl.BrightnessPct != nil {
		p := *ctrl.BrightnessPct
		if p > 100 {
			p = 100
		}
		b := uint32(math.Round(float64(p) * 255.0 / 100.0))
		targetBrightness255 = &b
	}

	if strings.EqualFold(ctrl.State, "OFF") || (ctrl.Powered != nil && !*ctrl.Powered) {
		zero := uint32(0)
		targetBrightness255 = &zero
	} else if strings.EqualFold(ctrl.State, "ON") || (ctrl.Powered != nil && *ctrl.Powered) {
		_ = m.WakeDisplay()
		if targetBrightness255 == nil {
			defaultBr := uint32(204)
			targetBrightness255 = &defaultBr
		}
	}

	if targetBrightness255 != nil {
		if *targetBrightness255 == 0 {
			_ = os.WriteFile(backlightDir+"/brightness", []byte("0\n"), 0644)
			_ = os.WriteFile(backlightDir+"/bl_power", []byte("4\n"), 0644)
		} else {
			_ = os.WriteFile(backlightDir+"/bl_power", []byte("0\n"), 0644)
			valStr := strconv.Itoa(int(*targetBrightness255))
			_ = os.WriteFile(backlightDir+"/brightness", []byte(valStr+"\n"), 0644)
		}
	}

	// Update display.json settings via configd
	if m.conn != nil {
		updates := make(map[string]string)
		if ctrl.AutoBrightness != nil {
			v := "false"
			if *ctrl.AutoBrightness {
				v = "true"
			}
			updates["auto_brightness"] = v
		}
		if ctrl.NightModeEnabled != nil {
			v := "false"
			if *ctrl.NightModeEnabled {
				v = "true"
			}
			updates["night_mode_enabled"] = v
		}
		if ctrl.NightBrightness != nil {
			updates["night_brightness"] = strconv.Itoa(*ctrl.NightBrightness)
		}
		if ctrl.NightScreenOff != nil {
			v := "false"
			if *ctrl.NightScreenOff {
				v = "true"
			}
			updates["night_screen_off"] = v
		}
		if ctrl.NightSleepTimeoutSec != nil {
			updates["night_sleep_timeout_sec"] = strconv.Itoa(*ctrl.NightSleepTimeoutSec)
		}
		if ctrl.NightWakeOnButton != nil {
			v := "false"
			if *ctrl.NightWakeOnButton {
				v = "true"
			}
			updates["night_wake_on_button"] = v
		}
		if ctrl.NightStart != "" {
			updates["night_start"] = ctrl.NightStart
		}
		if ctrl.NightEnd != "" {
			updates["night_end"] = ctrl.NightEnd
		}
		if ctrl.AutoHomeEnabled != nil {
			v := "false"
			if *ctrl.AutoHomeEnabled {
				v = "true"
			}
			updates["auto_home_enabled"] = v
		}
		if ctrl.AutoHomeTimeoutSec != nil {
			updates["auto_home_timeout_sec"] = strconv.Itoa(*ctrl.AutoHomeTimeoutSec)
		}
		if targetBrightness255 != nil && *targetBrightness255 > 0 {
			pct := int(math.Round(float64(*targetBrightness255) * 100.0 / 255.0))
			updates["brightness"] = strconv.Itoa(pct)
		}
		if len(updates) > 0 {
			obj := m.conn.Object(configd.BusName, configd.Path)
			var ok bool
			_ = obj.Call(configd.Iface+".Set", 0, "display", updates).Store(&ok)
		}
	}

	return m.GetDisplay(), nil
}

// SetConfigKey updates a single key in a configuration namespace.
func (m *Manager) SetConfigKey(namespace, key, value string) error {
	return m.SetConfigNamespace(namespace, map[string]string{key: value})
}

// SetConfigNamespace updates multiple keys in a namespace atomically.
func (m *Manager) SetConfigNamespace(namespace string, settings map[string]string) error {
	if m.conn == nil {
		return errors.New("dbus unavailable")
	}
	obj := m.conn.Object(configd.BusName, configd.Path)
	var ok bool
	if err := obj.Call(configd.Iface+".Set", 0, namespace, settings).Store(&ok); err != nil {
		return err
	}
	return nil
}

// ResetConfigNamespace resets a configuration namespace to factory defaults.
func (m *Manager) ResetConfigNamespace(namespace string) error {
	if m.conn == nil {
		return errors.New("dbus unavailable")
	}
	obj := m.conn.Object(configd.BusName, configd.Path)
	var ok bool
	if err := obj.Call(configd.Iface+".ResetNamespace", 0, namespace).Store(&ok); err != nil {
		return err
	}
	return nil
}

// WakeDisplay asks mixpad_configd to wake the LCD out of Night Mode or manual sleep.
func (m *Manager) WakeDisplay() error {
	if m.conn == nil {
		return errors.New("dbus unavailable")
	}
	var woken bool
	return m.conn.Object(configd.BusName, configd.Path).Call(configd.Iface+".WakeDisplay", 0).Store(&woken)
}

// SendScreenCommand sends a navigation command to the UI coordinator via D-Bus or socket.
func (m *Manager) SendScreenCommand(command string) error {
	cmd := strings.TrimSpace(command)
	if cmd == "" {
		return errors.New("empty command")
	}
	if strings.EqualFold(cmd, "wake") {
		return m.WakeDisplay()
	}

	// 1. D-Bus: org.mixpad.UI.Navigate
	if m.conn != nil {
		obj := m.conn.Object(uid.BusName, uid.Path)
		var ok bool
		call := obj.Call(uid.Iface+".Navigate", 0, cmd)
		if call.Err == nil {
			_ = call.Store(&ok)
			return nil
		}
	}

	// 2. Unix socket fallback (uid.UnixSocket or m.o.ScreenSock)
	sockPath := uid.UnixSocket
	if m.o.ScreenSock != "" {
		sockPath = m.o.ScreenSock
	}
	conn, err := net.DialTimeout("unix", sockPath, 2*time.Second)
	if err != nil {
		// 3. Fallback to TCP :9090
		conn, err = net.DialTimeout("tcp", "127.0.0.1:9090", 2*time.Second)
		if err != nil {
			return fmt.Errorf("screen service unavailable: %w", err)
		}
	}
	defer conn.Close()

	_ = conn.SetDeadline(time.Now().Add(2 * time.Second))
	if !strings.HasSuffix(cmd, "\n") {
		cmd += "\n"
	}
	if _, err := conn.Write([]byte(cmd)); err != nil {
		return fmt.Errorf("screen socket write: %w", err)
	}
	return nil
}

// SetUIPage jumps the LCD UI directly to the given logical page index via org.mixpad.UI.SetPage.
func (m *Manager) SetUIPage(page uint32) error {
	if m.conn != nil {
		obj := m.conn.Object(uid.BusName, uid.Path)
		var ok bool
		call := obj.Call(uid.Iface+".SetPage", 0, page)
		if call.Err == nil {
			_ = call.Store(&ok)
			return nil
		}
	}

	sockPath := uid.UnixSocket
	if m.o.ScreenSock != "" {
		sockPath = m.o.ScreenSock
	}
	conn, err := net.DialTimeout("unix", sockPath, 2*time.Second)
	if err != nil {
		conn, err = net.DialTimeout("tcp", "127.0.0.1:9090", 2*time.Second)
		if err != nil {
			return fmt.Errorf("ui service unavailable: %w", err)
		}
	}
	defer conn.Close()

	_ = conn.SetDeadline(time.Now().Add(2 * time.Second))
	payload := fmt.Sprintf("{\"cmd\":\"set_page\",\"page\":%d}\n", page)
	if _, err := conn.Write([]byte(payload)); err != nil {
		return fmt.Errorf("ui socket write: %w", err)
	}
	return nil
}

// PreviewWidget asks the UI to draw a draft widget offscreen through org.mixpad.UI.PreviewWidget. entitiesJSON is the
// state of the entity the draft shows (a map by entity id, or empty), because the UI only holds the states of entities
// that are on a page; an empty slotJSON deletes the picture. There is no fallback: a preview is only useful while the UI daemon is there to show it.
func (m *Manager) PreviewWidget(slotJSON, entitiesJSON string) error {
	if m.conn == nil {
		return errors.New("dbus unavailable")
	}
	var ok bool
	call := m.conn.Object(uid.BusName, uid.Path).Call(uid.Iface+".PreviewWidget", 0, slotJSON, entitiesJSON)
	if call.Err != nil {
		return fmt.Errorf("ui service unavailable: %w", call.Err)
	}
	_ = call.Store(&ok)
	return nil
}

// SendScreenClick sends simulated tap coordinates to the UI coordinator via D-Bus or socket.
func (m *Manager) SendScreenClick(x, y int32) error {
	return m.sendScreenInput("Click", "click", x, y)
}

// SendScreenLongPress sends simulated long-press coordinates to the UI coordinator via D-Bus or socket.
func (m *Manager) SendScreenLongPress(x, y int32) error {
	return m.sendScreenInput("LongPress", "long_press", x, y)
}

func (m *Manager) sendScreenInput(dbusMethod, cmd string, x, y int32) error {
	if m.conn != nil {
		obj := m.conn.Object(uid.BusName, uid.Path)
		var ok bool
		call := obj.Call(uid.Iface+"."+dbusMethod, 0, x, y)
		if call.Err == nil {
			_ = call.Store(&ok)
			return nil
		}
	}

	sockPath := uid.UnixSocket
	if m.o.ScreenSock != "" {
		sockPath = m.o.ScreenSock
	}
	conn, err := net.DialTimeout("unix", sockPath, 2*time.Second)
	if err != nil {
		conn, err = net.DialTimeout("tcp", "127.0.0.1:9090", 2*time.Second)
		if err != nil {
			return fmt.Errorf("screen service unavailable: %w", err)
		}
	}
	defer conn.Close()

	payload := fmt.Sprintf(`{"cmd":%q,"x":%d,"y":%d}`+"\n", cmd, x, y)
	_ = conn.SetDeadline(time.Now().Add(2 * time.Second))
	if _, err := conn.Write([]byte(payload)); err != nil {
		return fmt.Errorf("screen %s write: %w", cmd, err)
	}
	return nil
}

// SetHAStatus forwards the Home Assistant association/connection state to org.mixpad.UI.
func (m *Manager) SetHAStatus(associated, connected bool) {
	if m.conn == nil {
		return
	}
	obj := m.conn.Object(uid.BusName, uid.Path)
	_ = obj.Call(uid.Iface+".SetHAStatus", 0, associated, connected).Err
}

// SetHAEntityStates forwards the Home Assistant widget entity states JSON to org.mixpad.UI.
func (m *Manager) SetHAEntityStates(entitiesJSON string) {
	if m.conn == nil || entitiesJSON == "" {
		return
	}
	obj := m.conn.Object(uid.BusName, uid.Path)
	_ = obj.Call(uid.Iface+".SetEntityStates", 0, entitiesJSON).Err
}

// SendHAActionResult forwards the outcome of a ha_action request to org.mixpad.UI.
func (m *Manager) SendHAActionResult(reqID string, ok bool, errMsg string) {
	if m.conn == nil {
		return
	}
	obj := m.conn.Object(uid.BusName, uid.Path)
	_ = obj.Call(uid.Iface+".HAActionResult", 0, reqID, ok, errMsg).Err
}

// SendHANotify forwards a Home Assistant notification payload to org.mixpad.UI.
func (m *Manager) SendHANotify(payloadJSON string) {
	if m.conn == nil || payloadJSON == "" {
		return
	}
	obj := m.conn.Object(uid.BusName, uid.Path)
	_ = obj.Call(uid.Iface+".HANotify", 0, payloadJSON).Err
}

// SendHANotifyClear forwards a notification clear request (by tag, or all when empty) to org.mixpad.UI.
func (m *Manager) SendHANotifyClear(tag string) {
	if m.conn == nil {
		return
	}
	obj := m.conn.Object(uid.BusName, uid.Path)
	_ = obj.Call(uid.Iface+".HANotifyClear", 0, tag).Err
}

// SetUpdateNotice tells org.mixpad.UI which new release to show in its drawer; empty for none.
func (m *Manager) SetUpdateNotice(version string) {
	if m.conn == nil {
		return
	}
	obj := m.conn.Object(uid.BusName, uid.Path)
	_ = obj.Call(uid.Iface+".SetUpdateNotice", 0, version).Err
}

// ResetUpdateNotice removes the drawer's notice of a new release and forgets that it was dismissed.
func (m *Manager) ResetUpdateNotice() {
	if m.conn == nil {
		return
	}
	obj := m.conn.Object(uid.BusName, uid.Path)
	_ = obj.Call(uid.Iface+".ResetUpdateNotice", 0).Err
}

// SetMediaState forwards the speaker volume/mute/video state to org.mixpad.UI.
func (m *Manager) SetMediaState(volumePct uint32, muted, videoActive bool) {
	if m.conn == nil {
		return
	}
	obj := m.conn.Object(uid.BusName, uid.Path)
	_ = obj.Call(uid.Iface+".SetMediaState", 0, volumePct, muted, videoActive).Err
}

// UIReady reports whether the touch UI has its first frame on the LCD (org.mixpad.UI's UIReady property).
func (m *Manager) UIReady() (bool, error) {
	if m.conn == nil {
		return false, fmt.Errorf("no dbus connection")
	}
	v, err := m.conn.Object(uid.BusName, uid.Path).GetProperty(uid.Iface + ".UIReady")
	if err != nil {
		return false, err
	}
	ready, _ := v.Value().(bool)
	return ready, nil
}

// GetMediaStatus queries the current media status from org.mixpad.UI.
func (m *Manager) GetMediaStatus() (map[string]any, error) {
	if m.conn == nil {
		return nil, fmt.Errorf("no dbus connection")
	}
	obj := m.conn.Object(uid.BusName, uid.Path)
	var raw string
	if err := obj.Call(uid.Iface+".GetMediaStatus", 0).Store(&raw); err != nil {
		return nil, err
	}
	var out map[string]any
	if err := json.Unmarshal([]byte(raw), &out); err != nil {
		return nil, err
	}
	return out, nil
}

// MediaControl forwards a media control command JSON payload to org.mixpad.UI.
func (m *Manager) MediaControl(cmdJSON string) (map[string]any, error) {
	if m.conn == nil {
		return nil, fmt.Errorf("no dbus connection")
	}
	obj := m.conn.Object(uid.BusName, uid.Path)
	var raw string
	if err := obj.Call(uid.Iface+".MediaControl", 0, cmdJSON).Store(&raw); err != nil {
		return nil, err
	}
	var out map[string]any
	if err := json.Unmarshal([]byte(raw), &out); err != nil {
		return nil, err
	}
	return out, nil
}

// Reboot commits daemon/filesystem state and executes a graceful system reboot.
func (m *Manager) Reboot() error {
	m.o.Log.Printf("notice: system reboot requested via API")
	sysreboot.Trigger(m.conn, m.o.Log.Printf, nil)
	return nil
}

// CommitSettings flushes mixpad_configd's debounced writes and mixpad_energyd's counters to flash, so a
// settings backup reads current files.
func (m *Manager) CommitSettings() error {
	sysreboot.CommitState(m.conn, m.o.Log.Printf)
	return nil
}

// GetTime returns current system clock, timezone, NTP status, and installed timezones.
func (m *Manager) GetTime() map[string]any {
	tz := systime.DetectTimezone("", "")
	ntpEnabled := true
	ntpServers := systime.DefaultNTPServers

	if vals, ok := m.GetConfigNamespace("system"); ok {
		if v := strings.TrimSpace(vals["timezone"]); v != "" {
			tz = v
		}
		if v, ok := vals["ntp_enabled"]; ok {
			ntpEnabled = strings.EqualFold(v, "true") || v == "1"
		}
		if v := strings.TrimSpace(vals["ntp_servers"]); v != "" {
			ntpServers = v
		}
	}

	now := systime.CurrentTime("", tz)
	_, rtcErr := os.Stat("/dev/rtc0")
	if rtcErr != nil {
		_, rtcErr = os.Stat("/sys/class/rtc/rtc0")
	}

	return map[string]any{
		// What the device calls itself when no name is set: the System & Time tab shows it as the placeholder.
		"default_device_name": devname.Default(devname.WifiMAC()),
		"iso":                 now.Format(time.RFC3339),
		"date":                now.Format("2006-01-02"),
		"time":                now.Format("15:04:05"),
		"time_hhmm":           now.Format("15:04"),
		"timezone":            tz,
		"offset":              now.Format("-07:00"),
		"zone_abbr":           now.Format("MST"),
		"unix":                now.Unix(),
		"ntp_enabled":         ntpEnabled,
		"ntp_servers":         ntpServers,
		"ntpd_running":        systime.IsNTPRunning(),
		"rtc_available":       rtcErr == nil,
		"timezones":           systime.ListTimezones(""),
	}
}

func parseManualTimeInLocation(ctrl TimeControl, loc *time.Location) (time.Time, bool, error) {
	if loc == nil {
		loc = time.Local
	}
	raw := strings.TrimSpace(ctrl.DateTime)
	if raw == "" && (strings.TrimSpace(ctrl.Date) != "" || strings.TrimSpace(ctrl.Time) != "") {
		cur := time.Now().In(loc)
		d := strings.TrimSpace(ctrl.Date)
		if d == "" {
			d = cur.Format("2006-01-02")
		}
		tm := strings.TrimSpace(ctrl.Time)
		if tm == "" {
			tm = cur.Format("15:04:05")
		} else if len(tm) == 5 {
			tm += ":00"
		}
		raw = d + " " + tm
	}
	if raw == "" {
		return time.Time{}, false, nil
	}
	if t, err := time.Parse(time.RFC3339, raw); err == nil {
		return t, true, nil
	}
	for _, layout := range []string{"2006-01-02T15:04:05", "2006-01-02 15:04:05", "2006-01-02T15:04", "2006-01-02 15:04"} {
		if t, err := time.ParseInLocation(layout, raw, loc); err == nil {
			return t, true, nil
		}
	}
	return time.Time{}, true, fmt.Errorf("invalid date/time format %q (expected YYYY-MM-DD HH:MM:SS or RFC3339)", raw)
}

// SetTime updates timezone, NTP settings, and/or manual date & time.
func (m *Manager) SetTime(ctrl TimeControl) (map[string]any, error) {
	updates := make(map[string]string)
	if tz := strings.TrimSpace(ctrl.Timezone); tz != "" {
		updates["timezone"] = tz
	}
	if ctrl.NTPEnabled != nil {
		if *ctrl.NTPEnabled {
			updates["ntp_enabled"] = "true"
		} else {
			updates["ntp_enabled"] = "false"
		}
	}
	if srv := strings.TrimSpace(ctrl.NTPServers); srv != "" {
		updates["ntp_servers"] = srv
	}

	targetTZ := strings.TrimSpace(ctrl.Timezone)
	if targetTZ == "" {
		if vals, ok := m.GetConfigNamespace("system"); ok && strings.TrimSpace(vals["timezone"]) != "" {
			targetTZ = strings.TrimSpace(vals["timezone"])
		} else {
			targetTZ = systime.DetectTimezone("", "")
		}
	}
	loc, err := systime.LoadLocation("", targetTZ)
	if err != nil || loc == nil {
		loc = time.Local
	}

	manualTime, hasManual, err := parseManualTimeInLocation(ctrl, loc)
	if err != nil {
		return nil, err
	}
	if hasManual && ctrl.NTPEnabled == nil {
		// Disable NTP when user explicitly sets a manual date/time so ntpd does not overwrite it.
		updates["ntp_enabled"] = "false"
	}

	if len(updates) > 0 {
		if err := m.SetConfigNamespace("system", updates); err != nil {
			return nil, err
		}
	}
	if hasManual {
		if err := systime.SetManualTime(manualTime); err != nil {
			return nil, err
		}
	}
	return m.GetTime(), nil
}

// SyncTime triggers an immediate NTP sync using the configured servers.
func (m *Manager) SyncTime() (map[string]any, error) {
	servers := systime.DefaultNTPServers
	if vals, ok := m.GetConfigNamespace("system"); ok && strings.TrimSpace(vals["ntp_servers"]) != "" {
		servers = vals["ntp_servers"]
	}
	if err := systime.SyncNTPNow(servers); err != nil {
		return nil, fmt.Errorf("ntp sync failed: %w", err)
	}
	return m.GetTime(), nil
}

// SetThermal configures target ceiling temperature, manual override, or governor.
func (m *Manager) SetThermal(target *float64, override *int32, gov string) (map[string]any, error) {
	if m.conn != nil {
		obj := m.conn.Object("org.mixpad.Thermal", "/org/mixpad/Thermal")
		if target != nil {
			if err := obj.Call("org.mixpad.Thermal.SetTargetTemperature", 0, *target).Err; err != nil {
				return nil, fmt.Errorf("set target temperature: %w", err)
			}
		}
		if override != nil {
			if err := obj.Call("org.mixpad.Thermal.SetThrottleOverride", 0, *override).Err; err != nil {
				return nil, fmt.Errorf("set throttle override: %w", err)
			}
		}
		if gov != "" {
			if err := obj.Call("org.mixpad.Thermal.SetGovernor", 0, gov).Err; err != nil {
				return nil, fmt.Errorf("set governor: %w", err)
			}
		}
	}
	return m.GetThermal(), nil
}

// dimmerControlFromWS maps a WebSocket "dimmer" command onto the fields SetDimmer acts on. Every
// field a client may send must be listed here: one left out is silently ignored.
func dimmerControlFromWS(cmd WSCommand) DimmerControl {
	return DimmerControl{
		State:         cmd.State,
		Powered:       cmd.Powered,
		Brightness:    cmd.Brightness,
		BrightnessPct: cmd.BrightnessPct,
		Brightness255: cmd.Brightness255,
		Delta:         cmd.Delta,
		Mode:          cmd.Mode,
		Curve:         cmd.Curve,
	}
}

// ExecuteWSCommand executes an incoming WebSocket RPC command.
func (m *Manager) ExecuteWSCommand(cmd WSCommand) (any, error) {
	switch strings.ToLower(strings.TrimSpace(cmd.Cmd)) {
	case "ping":
		return map[string]any{"pong": time.Now().UnixMilli()}, nil

	case "get_state", "state":
		return m.GetState(), nil

	case "get_sensors", "sensors":
		return m.GetSensors(), nil

	case "get_info", "info":
		return m.GetInfo(), nil

	case "dimmer":
		if cmd.Action != "" {
			return m.ExecuteDimmerAction(cmd.Action, cmd.Value, cmd.Delta, cmd.Mode, cmd.Curve)
		}
		return m.SetDimmer(dimmerControlFromWS(cmd))

	case "display":
		ctrl := DisplayControl{
			State:            cmd.State,
			Powered:          cmd.Powered,
			Brightness:       cmd.Brightness,
			BrightnessPct:    cmd.BrightnessPct,
			AutoBrightness:   cmd.AutoBrightness,
			NightModeEnabled: cmd.NightModeEnabled,
			ScreenCommand:    cmd.Command,
		}
		return m.SetDisplay(ctrl)

	case "config.set", "set_config":
		if cmd.Namespace == "" {
			return nil, errors.New("missing namespace")
		}
		if cmd.Settings == nil {
			return nil, errors.New("missing settings")
		}
		if err := m.SetConfigNamespace(cmd.Namespace, cmd.Settings); err != nil {
			return nil, err
		}
		vals, _ := m.GetConfigNamespace(cmd.Namespace)
		return vals, nil

	case "config.reset", "reset_config":
		if cmd.Namespace == "" {
			return nil, errors.New("missing namespace")
		}
		if err := m.ResetConfigNamespace(cmd.Namespace); err != nil {
			return nil, err
		}
		vals, _ := m.GetConfigNamespace(cmd.Namespace)
		return vals, nil

	case "display.wake":
		if err := m.WakeDisplay(); err != nil {
			return nil, err
		}
		return map[string]any{"ok": true, "command": "wake"}, nil

	case "screen":
		if cmd.Command == "" {
			return nil, errors.New("missing command")
		}
		if strings.EqualFold(cmd.Command, "click") {
			x := int32(0)
			y := int32(0)
			if cmd.X != nil {
				x = *cmd.X
			}
			if cmd.Y != nil {
				y = *cmd.Y
			}
			if err := m.SendScreenClick(x, y); err != nil {
				return nil, err
			}
			return map[string]any{"ok": true, "command": "click", "x": x, "y": y}, nil
		}
		if err := m.SendScreenCommand(cmd.Command); err != nil {
			return nil, err
		}
		return map[string]any{"ok": true, "command": cmd.Command}, nil

	case "ui.set_page", "set_page":
		if cmd.Page == nil {
			return nil, errors.New("missing page")
		}
		if err := m.SetUIPage(*cmd.Page); err != nil {
			return nil, err
		}
		return map[string]any{"ok": true, "page": *cmd.Page}, nil

	case "reboot", "system.reboot":
		if err := m.Reboot(); err != nil {
			return nil, err
		}
		return map[string]any{"ok": true, "rebooting": true, "committed": true}, nil

	default:
		return nil, fmt.Errorf("unknown command %q", cmd.Cmd)
	}
}
