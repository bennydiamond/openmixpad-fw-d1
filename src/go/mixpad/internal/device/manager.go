package device

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"math"
	"os"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/configd"
	"mixpad/internal/coordinator"
	"mixpad/internal/dimmerd"
	"mixpad/internal/energyd"
	"mixpad/internal/uid"
)

// Manager implements the Device interface, aggregating D-Bus daemons, hardware sensors,
// and state subscriptions.
type Manager struct {
	o    Options
	conn *dbus.Conn

	btnMu              sync.RWMutex
	lastButtonGesture  string
	lastButtonDuration uint32
	lastButtonTime     time.Time
	pressCount         uint32

	subMu       sync.Mutex
	subscribers map[chan Event]struct{}

	// Cached dimmer entity name (configd "dimmer" namespace, key "name").
	// StateChanged arrives many times per second during a brightness drag, so
	// the name must not cost a configd round-trip per signal. The cache is
	// dropped whenever configd announces a change to the "dimmer" namespace.
	nameMu     sync.Mutex
	dimName    string
	dimNameSet bool

	thermalCache readingCache
	loadCache    readingCache
	wifiCache    readingCache
}

// NewManager creates an initialized Device Manager connected to D-Bus.
func NewManager(ctx context.Context, o Options) (*Manager, error) {
	if o.Log == nil {
		o.Log = log.Default()
	}
	if o.ScreenSock == "" {
		o.ScreenSock = "/tmp/mixpad_screen.sock"
	}
	if o.LogPath == "" {
		o.LogPath = "/var/log/messages"
	}

	var conn *dbus.Conn
	var err error
	if o.Bus == "session" {
		conn, err = dbus.ConnectSessionBus()
	} else {
		conn, err = dbus.ConnectSystemBus()
	}
	if err != nil {
		return nil, fmt.Errorf("connect dbus: %w", err)
	}

	m := &Manager{
		o:           o,
		conn:        conn,
		subscribers: make(map[chan Event]struct{}),
	}

	if err := m.subscribeSignals(ctx); err != nil {
		_ = conn.Close()
		return nil, err
	}

	return m, nil
}

// Close closes the underlying D-Bus connection.
func (m *Manager) Close() error {
	if m.conn != nil {
		return m.conn.Close()
	}
	return nil
}

// Subscribe returns an Event channel receiving all normalized state changes and a cancel function.
func (m *Manager) Subscribe() (<-chan Event, func()) {
	ch := make(chan Event, 32)
	m.subMu.Lock()
	m.subscribers[ch] = struct{}{}
	m.subMu.Unlock()

	cancel := func() {
		m.subMu.Lock()
		delete(m.subscribers, ch)
		m.subMu.Unlock()
	}
	return ch, cancel
}

func (m *Manager) broadcast(ev Event) {
	m.subMu.Lock()
	defer m.subMu.Unlock()
	for ch := range m.subscribers {
		select {
		case ch <- ev:
		default:
		}
	}
}

func (m *Manager) subscribeSignals(ctx context.Context) error {
	if m.conn == nil {
		return nil
	}

	rules := []string{
		"type='signal',sender='" + coordinator.BusName + "',interface='" + coordinator.Iface + "',member='StateChanged'",
		"type='signal',sender='" + dimmerd.BusName + "',interface='" + dimmerd.Iface + "',member='StateChanged'",
		"type='signal',sender='" + dimmerd.BusName + "',interface='" + dimmerd.Iface + "',member='HardwareFault'",
		"type='signal',sender='org.mixpad.Button',interface='org.mixpad.Button',member='Action'",
		"type='signal',sender='org.mixpad.Button',interface='org.mixpad.Button',member='StateChanged'",
		"type='signal',sender='" + energyd.BusName + "',interface='" + energyd.Iface + "',member='StateChanged'",
		"type='signal',sender='" + configd.BusName + "',interface='" + configd.Iface + "',member='NamespaceChanged'",
		"type='signal',sender='" + uid.BusName + "',interface='" + uid.Iface + "',member='MediaVolumeRequested'",
		"type='signal',sender='" + uid.BusName + "',interface='" + uid.Iface + "',member='MediaStateChanged'",
		"type='signal',sender='" + uid.BusName + "',interface='" + uid.Iface + "',member='CameraStreamRequested'",
		"type='signal',sender='" + uid.BusName + "',interface='" + uid.Iface + "',member='HAActionRequested'",
		"type='signal',sender='" + uid.BusName + "',interface='" + uid.Iface + "',member='HANotificationEvent'",
		"type='signal',sender='" + uid.BusName + "',interface='" + uid.Iface + "',member='HANotificationStateChanged'",
		"type='signal',sender='" + uid.BusName + "',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged'",
		"type='signal',sender='org.mixpad.Voice',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged'",
	}

	for _, rule := range rules {
		call := m.conn.BusObject().Call("org.freedesktop.DBus.AddMatch", 0, rule)
		if call.Err != nil {
			m.o.Log.Printf("warning: dbus AddMatch %q failed: %v", rule, call.Err)
		}
	}

	dbusChan := make(chan *dbus.Signal, 64)
	m.conn.Signal(dbusChan)

	go func() {
		for {
			select {
			case <-ctx.Done():
				return
			case sig, ok := <-dbusChan:
				if !ok || sig == nil {
					return
				}
				m.handleDBusSignal(sig)
			}
		}
	}()

	return nil
}

func (m *Manager) handleDBusSignal(sig *dbus.Signal) {
	switch sig.Path {
	case coordinator.Path, dimmerd.Path:
		if sig.Name == coordinator.Iface+".StateChanged" {
			var dim map[string]any
			if len(sig.Body) > 0 {
				if props, ok := sig.Body[0].(map[string]dbus.Variant); ok {
					dim = make(map[string]any, len(props)+1)
					for k, v := range props {
						dim[k] = v.Value()
					}
					if n, ok := dim["Name"].(string); !ok || strings.TrimSpace(n) == "" {
						if name := m.dimmerName(); name != "" {
							dim["Name"] = name
						}
					}
				}
			}
			if dim == nil {
				dim = m.fetchDimmerMap()
			}
			m.broadcast(Event{
				Type: "dimmer",
				Data: formatDimmerEntity(dim),
			})
		} else if sig.Name == dimmerd.Iface+".HardwareFault" && len(sig.Body) >= 2 {
			alarmRaw, _ := sig.Body[0].(uint32)
			alarmStatus, _ := sig.Body[1].(string)
			m.broadcast(Event{
				Type: "fault",
				Data: map[string]any{
					"alarm_raw":    alarmRaw,
					"alarm_status": alarmStatus,
				},
			})
		}

	case uid.Path:
		if sig.Name == uid.Iface+".MediaStateChanged" && len(sig.Body) >= 1 {
			if raw, ok := sig.Body[0].(string); ok && raw != "" {
				var st map[string]any
				if json.Unmarshal([]byte(raw), &st) == nil {
					m.broadcast(Event{
						Type: "media",
						Data: st,
					})
				}
			}
		} else if sig.Name == uid.Iface+".MediaVolumeRequested" && len(sig.Body) >= 3 {
			action, _ := sig.Body[0].(string)
			volPct, _ := sig.Body[1].(uint32)
			muted, _ := sig.Body[2].(bool)
			m.broadcast(Event{
				Type: "ui_media",
				Data: map[string]any{
					"action":     action,
					"volume_pct": volPct,
					"muted":      muted,
				},
			})
		} else if sig.Name == uid.Iface+".CameraStreamRequested" && len(sig.Body) >= 1 {
			if id, ok := sig.Body[0].(string); ok && id != "" {
				m.broadcast(Event{Type: "ui_camera_stream", Data: map[string]any{"entity_id": id}})
			}
		} else if sig.Name == uid.Iface+".HAActionRequested" && len(sig.Body) >= 4 {
			reqID, _ := sig.Body[0].(string)
			eid, _ := sig.Body[1].(string)
			svc, _ := sig.Body[2].(string)
			dataJSON, _ := sig.Body[3].(string)
			if eid != "" && svc != "" {
				m.broadcast(Event{
					Type: "ui_ha_action",
					Data: map[string]any{
						"req_id":    reqID,
						"entity_id": eid,
						"service":   svc,
						"data_json": dataJSON,
					},
				})
			}
		} else if sig.Name == uid.Iface+".HANotificationEvent" && len(sig.Body) >= 3 {
			tag, _ := sig.Body[0].(string)
			action, _ := sig.Body[1].(string)
			severity, _ := sig.Body[2].(string)
			if action != "" {
				m.broadcast(Event{
					Type: "ui_ha_notify_event",
					Data: map[string]any{
						"tag":      tag,
						"action":   action,
						"severity": severity,
					},
				})
			}
		} else if sig.Name == uid.Iface+".HANotificationStateChanged" && len(sig.Body) >= 2 {
			active, _ := sig.Body[0].(int32)
			critical, _ := sig.Body[1].(int32)
			m.broadcast(Event{
				Type: "ui_ha_notify_state",
				Data: map[string]any{
					"active":   int(active),
					"critical": int(critical),
				},
			})
		} else if sig.Name == "org.freedesktop.DBus.Properties.PropertiesChanged" && len(sig.Body) >= 2 {
			if changed, ok := sig.Body[1].(map[string]dbus.Variant); ok {
				if v, ok := changed["CurrentPage"]; ok {
					if page, ok := v.Value().(uint32); ok {
						m.broadcast(Event{
							Type: "display",
							Data: map[string]any{
								"current_page": page,
							},
						})
					}
				}
			}
		}

	case dbus.ObjectPath("/org/mixpad/Button"):
		if sig.Name == "org.mixpad.Button.Action" && len(sig.Body) >= 2 {
			gesture, _ := sig.Body[0].(string)
			dur, _ := sig.Body[1].(uint32)
			m.btnMu.Lock()
			m.lastButtonGesture = gesture
			m.lastButtonDuration = dur
			m.lastButtonTime = time.Now()
			m.pressCount++
			m.btnMu.Unlock()

			m.broadcast(Event{
				Type: "button",
				Data: map[string]any{
					"last_gesture":     gesture,
					"last_duration_ms": dur,
					"press_count":      m.pressCount,
					"pressed":          buttonHeldAfter(gesture),
				},
			})
		}

	case dbus.ObjectPath("/org/mixpad/Voice"):
		if sig.Name == "org.freedesktop.DBus.Properties.PropertiesChanged" && len(sig.Body) >= 2 {
			if changed, ok := sig.Body[1].(map[string]dbus.Variant); ok {
				_, hasState := changed["State"]
				_, hasEn := changed["Enabled"]
				_, hasHA := changed["HAConnected"]
				_, hasPort := changed["ListenPort"]
				if hasState || hasEn || hasHA || hasPort {
					m.broadcast(Event{
						Type: "voice_status",
						Data: m.GetVoiceStatus(),
					})
				}
			}
		}

	case energyd.Path:
		if sig.Name == energyd.Iface+".StateChanged" {
			energy := m.fetchEnergyMap()
			m.broadcast(Event{
				Type: "energy",
				Data: energy,
			})
		}

	case configd.Path:
		if sig.Name == configd.Iface+".DisplayPowerChanged" {
			disp := m.fetchDisplayMap()
			m.broadcast(Event{
				Type: "display",
				Data: formatDisplayEntity(disp),
			})
		} else if sig.Name == configd.Iface+".NamespaceChanged" && len(sig.Body) >= 1 {
			ns, _ := sig.Body[0].(string)
			if ns == "dimmer" {
				m.invalidateDimmerName()
			}
			if ns == "display" {
				disp := m.fetchDisplayMap()
				m.broadcast(Event{
					Type: "display",
					Data: formatDisplayEntity(disp),
				})
			} else {
				if vals, ok := m.GetConfigNamespace(ns); ok {
					m.broadcast(Event{
						Type: "config",
						Data: map[string]any{
							"namespace": ns,
							"settings":  vals,
						},
					})
				}
			}
		}
	}
}

// buttonHeldAfter says whether the button is physically down once this gesture has been reported: it goes down
// at "press" and stays down through the hold, and is up from "release" on (the click gestures are reported
// after the release that completed them). The frame used to say false for all of them, even for "press".
func buttonHeldAfter(gesture string) bool {
	switch gesture {
	case "press", "hold_start", "hold_tick":
		return true
	}
	return false
}

// GetSensors returns the complete aggregated sensor snapshot across all physical subsystems.
func (m *Manager) GetSensors() map[string]any {
	dim := m.fetchDimmerMap()
	energy := m.fetchEnergyMap()
	disp := m.fetchDisplayMap()
	btn := m.fetchButtonMap()
	therm := m.thermalCache.get(thermalReadInterval, m.fetchThermalMap)
	micMuted := readMicHardwareMuted()

	return map[string]any{
		"power_meter":        normalizePowerMeter(dim, energy),
		"ambient_light":      readALS(),
		"thermal":            therm,
		"display":            formatDisplayEntity(disp),
		"button":             btn,
		"dimmer":             formatDimmerEntity(dim),
		"system":             m.systemMetrics(),
		"mic_hardware_muted": micMuted,
	}
}

// systemMetrics is collectSystemMetrics with the Wi-Fi signal, load, memory and storage parts read at most every
// wifiReadInterval and loadReadInterval.
func (m *Manager) systemMetrics() map[string]any {
	return mergeMaps(collectIdentityMetrics(),
		m.wifiCache.get(wifiReadInterval, collectWiFiMetrics),
		m.loadCache.get(loadReadInterval, collectLoadMetrics))
}

// GetState returns the full state snapshot for initial client sync.
func (m *Manager) GetState() map[string]any {
	dim := m.fetchDimmerMap()
	energy := m.fetchEnergyMap()
	disp := m.fetchDisplayMap()
	btn := m.fetchButtonMap()
	cfgs := m.fetchConfigNamespaces()
	therm := m.thermalCache.get(thermalReadInterval, m.fetchThermalMap)
	micMuted := readMicHardwareMuted()
	formattedDim := formatDimmerEntity(dim)
	dimIcon, dimIconSource := DimmerIconInfo(cfgs["dimmer"])
	formattedDim["icon"] = dimIcon
	formattedDim["icon_source"] = dimIconSource
	formattedDisp := formatDisplayEntity(disp)
	sys := m.systemMetrics()

	deviceID, _ := sys["device_id"].(string)
	hostname, _ := sys["hostname"].(string)

	return map[string]any{
		"device_id":    deviceID,
		"hostname":     hostname,
		"device_name":  m.DeviceName(),
		"model":        "MixPad D1",
		"manufacturer": "Orvibo",
		"sw_version":   SoftwareVersion("/"),
		"dimmer":       formattedDim,
		"energy":       energy,
		"button":       btn,
		"display":      formattedDisp,
		"thermal":      therm,
		"sensors": map[string]any{
			"power_meter":        normalizePowerMeter(dim, energy),
			"ambient_light":      readALS(),
			"thermal":            therm,
			"display":            formattedDisp,
			"button":             btn,
			"dimmer":             formattedDim,
			"system":             sys,
			"mic_hardware_muted": micMuted,
		},
		"config":             cfgs,
		"system":             sys,
		"mic_hardware_muted": micMuted,
	}
}

// GetInfo returns system discovery and network telemetry.
func (m *Manager) GetInfo() map[string]any {
	info := collectSystemMetrics()
	info["device_name"] = m.DeviceName()
	return info
}

// GetDimmer returns the dimmer state map.
//
// It is the same entity the WebSocket state carries: the dimmer's own fields (State, Brightness, ...)
// plus the Home Assistant style ones (state "ON"/"OFF", brightness in percent, brightness_255, mode,
// curve), and the power meter. The raw fields stay, so existing readers keep working.
func (m *Manager) GetDimmer() map[string]any {
	raw := m.fetchDimmerMap()
	dim := formatDimmerEntity(raw)
	dimCfg, _ := m.GetConfigNamespace("dimmer")
	icon, source := DimmerIconInfo(dimCfg)
	dim["icon"] = icon
	dim["icon_source"] = source
	dim["power_meter"] = normalizePowerMeter(raw, m.fetchEnergyMap())
	return dim
}

// DimmerIconInfo returns the active LCD light icon name and its source ("home_assistant" or "builtin")
// from the dimmer config namespace.
func DimmerIconInfo(dimCfg map[string]string) (icon, source string) {
	if strings.TrimSpace(dimCfg["icon_svg"]) != "" {
		name := strings.TrimSpace(dimCfg["icon"])
		if name == "" {
			name = "custom"
		}
		return name, "home_assistant"
	}
	return "power_settings_new", "builtin"
}

// GetDisplay returns the display state map.
func (m *Manager) GetDisplay() map[string]any {
	return m.fetchDisplayMap()
}

// GetButton returns the button state map.
func (m *Manager) GetButton() map[string]any {
	return m.fetchButtonMap()
}

// GetConfig returns all configuration namespaces.
func (m *Manager) GetConfig() map[string]map[string]string {
	return m.fetchConfigNamespaces()
}

// GetConfigNamespace returns a single configuration namespace.
func (m *Manager) GetConfigNamespace(ns string) (map[string]string, bool) {
	if m.conn == nil {
		return nil, false
	}
	return configd.FetchNamespaceConn(m.conn, ns)
}

// dimmerName returns the configured dimmer entity name, or "" when none is
// set. A successful configd lookup is cached until the "dimmer" namespace
// changes; a failed lookup is not cached, so it is retried on the next call.
func (m *Manager) dimmerName() string {
	m.nameMu.Lock()
	if m.dimNameSet {
		name := m.dimName
		m.nameMu.Unlock()
		return name
	}
	m.nameMu.Unlock()

	cfg, ok := m.GetConfigNamespace("dimmer")
	if !ok {
		return ""
	}
	name := strings.TrimSpace(cfg["name"])
	m.nameMu.Lock()
	m.dimName, m.dimNameSet = name, true
	m.nameMu.Unlock()
	return name
}

func (m *Manager) invalidateDimmerName() {
	m.nameMu.Lock()
	m.dimNameSet = false
	m.nameMu.Unlock()
}

func (m *Manager) fetchDimmerMap() map[string]any {
	out := map[string]any{
		"State":             false,
		"Brightness":        uint32(0),
		"Mode":              "dimmer",
		"Curve":             "logarithmic",
		"VoltageRms":        float64(120),
		"PowerWatts":        float64(0),
		"RawConductionStep": uint32(0),
		"RelayClosed":       false,
		"AlarmRaw":          uint32(0),
		"AlarmStatus":       "ok",
		"DspRunning":        true,
		"DspVersion":        "unknown",
		"FaultActive":       false,
		"Name":              "Living Room",
	}
	if m.conn == nil {
		return out
	}

	if name := m.dimmerName(); name != "" {
		out["Name"] = name
	}

	obj := m.conn.Object(coordinator.BusName, coordinator.Path)
	var props map[string]dbus.Variant
	err := obj.Call("org.freedesktop.DBus.Properties.GetAll", 0, coordinator.Iface).Store(&props)
	if err != nil {
		dimObj := m.conn.Object(dimmerd.BusName, dimmerd.Path)
		_ = dimObj.Call("org.freedesktop.DBus.Properties.GetAll", 0, dimmerd.Iface).Store(&props)
	}
	for k, v := range props {
		out[k] = v.Value()
	}
	return out
}

func (m *Manager) fetchEnergyMap() map[string]any {
	out := map[string]any{
		"EnergyTodayWh":      0.0,
		"EnergyTodayKwh":     0.0,
		"EnergyYesterdayKwh": 0.0,
		"EnergyTotalKwh":     0.0,
	}
	if m.conn == nil {
		return out
	}
	obj := m.conn.Object(energyd.BusName, energyd.Path)
	var props map[string]dbus.Variant
	if err := obj.Call("org.freedesktop.DBus.Properties.GetAll", 0, energyd.Iface).Store(&props); err == nil {
		for k, v := range props {
			out[k] = v.Value()
		}
	}
	return out
}

// GetThermal returns live thermal status and supervisor metrics.
func (m *Manager) GetThermal() map[string]any {
	therm := m.fetchThermalMap()
	m.thermalCache.put(therm)
	return therm
}

func (m *Manager) fetchThermalMap() map[string]any {
	out := map[string]any{
		"temperature":        45.0,
		"soc_temperature":    45.0,
		"gpu_temperature":    45.0,
		"soc_temp_c":         45.0,
		"gpu_temp_c":         45.0,
		"target_temperature": 65.0,
		"target_temp_c":      65.0,
		"throttle_level":     0,
		"tier":               0,
		"throttle_tier_name": "Tier 0 (Normal)",
		"tier_name":          "Tier 0 (Normal)",
		"manual_override":    -1,
		"active_cores":       4,
		"cpu_max_freq_khz":   1512000,
		"cpu_cur_freq_khz":   1512000,
		"cpu_governor":       "interactive",
		"gpu_max_freq_hz":    520000000,
		"gpu_cur_freq_hz":    520000000,
		"backlight_clamped":  false,
		"pid_error":          0.0,
		"pid_err":            0.0,
		"pid_p":              0.0,
		"pid_i":              0.0,
		"pid_d":              0.0,
		"pid_output":         0.0,
		"last_action":        "Monitoring",
		"watchdog_alive":     false,
		"watchdog_running":   false,
		"supervisor_alive":   false,
		"supervisor_running": false,
		"failsafe_active":    false,
		"alive_age_sec":      -1.0,
		"unit":               "°C",
	}

	// 1. First attempt fast D-Bus query to org.mixpad.Thermal
	gotData := false
	if m.conn != nil {
		obj := m.conn.Object("org.mixpad.Thermal", "/org/mixpad/Thermal")
		var statusMap map[string]dbus.Variant
		if err := obj.Call("org.mixpad.Thermal.GetStatus", 0).Store(&statusMap); err == nil {
			for k, v := range statusMap {
				out[k] = v.Value()
			}
			out["watchdog_alive"] = true
			out["watchdog_running"] = true
			gotData = true
		}
	}

	// 2. Fallback to status file on disk if D-Bus is unreachable or returned partial
	if !gotData {
		statusPaths := []string{
			"/var/run/thermal_watchdog.status",
			"/run/thermal_watchdog.status",
			"/tmp/thermal_watchdog.status",
		}
		for _, p := range statusPaths {
			if data, err := os.ReadFile(p); err == nil {
				var diskStatus map[string]any
				if json.Unmarshal(data, &diskStatus) == nil {
					for k, v := range diskStatus {
						out[k] = v
					}
					out["watchdog_alive"] = true
					out["watchdog_running"] = true
					gotData = true
					break
				}
			}
		}
	}

	// 3. Check alive heartbeat file timestamp to determine exact freshness
	alivePaths := []string{
		"/var/run/thermal_watchdog.alive",
		"/run/thermal_watchdog.alive",
		"/tmp/thermal_watchdog.alive",
	}
	for _, ap := range alivePaths {
		if fi, err := os.Stat(ap); err == nil {
			ageSec := roundFloat(time.Since(fi.ModTime()).Seconds(), 1)
			out["alive_age_sec"] = ageSec
			if ageSec <= 3.5 {
				out["watchdog_alive"] = true
				out["watchdog_running"] = true
			} else {
				out["watchdog_alive"] = false
				out["watchdog_running"] = false
			}
			break
		}
	}

	// 4. Normalize types and aliases for backward and forward compatibility
	if soc, ok := toFloat64(out["soc_temperature"]); ok {
		out["soc_temp_c"] = soc
	}
	if gpu, ok := toFloat64(out["gpu_temperature"]); ok {
		out["gpu_temp_c"] = gpu
	}
	if target, ok := toFloat64(out["target_temperature"]); ok {
		out["target_temp_c"] = target
	}
	if tierName, ok := out["throttle_tier_name"].(string); ok {
		out["tier_name"] = tierName
	}
	if lvl, ok := toFloat64(out["throttle_level"]); ok {
		out["tier"] = int(lvl)
	}
	if p, ok := toFloat64(out["pid_p"]); ok {
		out["pid_p"] = p
	}
	if i, ok := toFloat64(out["pid_i"]); ok {
		out["pid_i"] = i
	}
	if d, ok := toFloat64(out["pid_d"]); ok {
		out["pid_d"] = d
	}
	if errVal, ok := toFloat64(out["pid_error"]); ok {
		out["pid_error"] = errVal
		out["pid_err"] = errVal
	} else if errVal, ok := toFloat64(out["pid_err"]); ok {
		out["pid_error"] = errVal
		out["pid_err"] = errVal
	}

	supAlive := isThermalSupervisorRunning()
	out["supervisor_alive"] = supAlive
	out["supervisor_running"] = supAlive
	out["unit"] = "°C"
	return out
}

func isThermalSupervisorRunning() bool {
	pidPaths := []string{
		"/var/run/thermal_supervisor.pid",
		"/run/thermal_supervisor.pid",
		"/tmp/thermal_supervisor.pid",
	}
	for _, p := range pidPaths {
		if data, err := os.ReadFile(p); err == nil {
			pidStr := strings.TrimSpace(string(data))
			if pid, err := strconv.Atoi(pidStr); err == nil && pid > 0 {
				if err := syscall.Kill(pid, 0); err == nil {
					return true
				}
			}
		}
	}
	return false
}

func (m *Manager) fetchButtonMap() map[string]any {
	m.btnMu.RLock()
	lastGesture := m.lastButtonGesture
	lastDur := m.lastButtonDuration
	lastTime := m.lastButtonTime
	pressCnt := m.pressCount
	m.btnMu.RUnlock()

	if lastGesture == "" {
		lastGesture = "none"
	}
	var lastTimeStr string
	var lastEpochMs int64
	var lastSecAgo int64 = -1
	if !lastTime.IsZero() {
		lastTimeStr = lastTime.Format(time.RFC3339)
		lastEpochMs = lastTime.UnixMilli()
		lastSecAgo = int64(time.Since(lastTime).Seconds())
	}

	out := map[string]any{
		"pressed":               false,
		"last_gesture":          lastGesture,
		"last_duration_ms":      lastDur,
		"press_count":           pressCnt,
		"last_gesture_time":     lastTimeStr,
		"last_gesture_epoch_ms": lastEpochMs,
		"last_gesture_sec_ago":  lastSecAgo,
		"mic_hardware_muted":    readMicHardwareMuted(),
	}

	if m.conn != nil {
		obj := m.conn.Object("org.mixpad.Button", dbus.ObjectPath("/org/mixpad/Button"))
		var props map[string]dbus.Variant
		if err := obj.Call("org.freedesktop.DBus.Properties.GetAll", 0, "org.mixpad.Button").Store(&props); err == nil {
			if v, ok := props["Pressed"]; ok {
				if p, ok := v.Value().(bool); ok {
					out["pressed"] = p
				}
			}
		}
	}
	return out
}

func (m *Manager) fetchDisplayMap() map[string]any {
	curBrightness255 := uint32(204)
	if b, err := os.ReadFile(backlightDir + "/brightness"); err == nil {
		if val, err := strconv.Atoi(strings.TrimSpace(string(b))); err == nil {
			curBrightness255 = uint32(val)
		}
	}
	maxBrightness := uint32(255)
	if b, err := os.ReadFile(backlightDir + "/max_brightness"); err == nil {
		if val, err := strconv.Atoi(strings.TrimSpace(string(b))); err == nil {
			maxBrightness = uint32(val)
		}
	}

	autoBrightness := true
	nightEnabled := false
	nightBrightness := 20
	nightScreenOff := false
	nightSleepTimeoutSec := 10
	nightWakeOnButton := true
	nightStart := "22:00"
	nightEnd := "07:00"
	autoHomeEnabled := false
	autoHomeTimeoutSec := 30
	cfgBrightness := 80

	if vals, ok := m.GetConfigNamespace("display"); ok {
		if v, ok := vals["auto_brightness"]; ok {
			autoBrightness = strings.EqualFold(v, "true") || v == "1"
		}
		if v, ok := vals["night_mode_enabled"]; ok {
			nightEnabled = strings.EqualFold(v, "true") || v == "1"
		}
		if v, ok := vals["night_brightness"]; ok {
			if n, err := strconv.Atoi(v); err == nil {
				nightBrightness = n
			}
		}
		if v, ok := vals["night_screen_off"]; ok {
			nightScreenOff = strings.EqualFold(v, "true") || v == "1"
		}
		if v, ok := vals["night_sleep_timeout_sec"]; ok {
			if n, err := strconv.Atoi(v); err == nil && n > 0 {
				nightSleepTimeoutSec = n
			}
		}
		if v, ok := vals["night_wake_on_button"]; ok {
			nightWakeOnButton = strings.EqualFold(v, "true") || v == "1"
		}
		if v, ok := vals["night_start"]; ok && v != "" {
			nightStart = v
		}
		if v, ok := vals["night_end"]; ok && v != "" {
			nightEnd = v
		}
		if v, ok := vals["auto_home_enabled"]; ok {
			autoHomeEnabled = strings.EqualFold(v, "true") || v == "1"
		}
		if v, ok := vals["auto_home_timeout_sec"]; ok {
			if n, err := strconv.Atoi(v); err == nil && n > 0 {
				autoHomeTimeoutSec = n
			}
		}
		if v, ok := vals["brightness"]; ok {
			if n, err := strconv.Atoi(v); err == nil {
				cfgBrightness = n
			}
		}
	}

	curPct := uint32(math.Round(float64(curBrightness255) * 100.0 / 255.0))
	state := "ON"
	if curBrightness255 == 0 {
		state = "OFF"
	}

	asleep := curBrightness255 == 0
	nightActive := false
	effectivePct := curPct
	currentPage := uint32(0)
	if m.conn != nil {
		var a, na bool
		var ep uint32
		if err := m.conn.Object(configd.BusName, configd.Path).Call(configd.Iface+".GetDisplayPowerState", 0).Store(&a, &ep, &na); err == nil {
			asleep = a
			effectivePct = ep
			nightActive = na
		}
		var cp dbus.Variant
		if err := m.conn.Object(uid.BusName, uid.Path).Call("org.freedesktop.DBus.Properties.Get", 0, uid.Iface, "CurrentPage").Store(&cp); err == nil {
			if p, ok := cp.Value().(uint32); ok {
				currentPage = p
			}
		}
	}

	return map[string]any{
		"state":                    state,
		"brightness":               curBrightness255,
		"brightness_pct":           curPct,
		"effective_brightness_pct": effectivePct,
		"asleep":                   asleep,
		"night_active":             nightActive,
		"current_page":             currentPage,
		"max_brightness":           maxBrightness,
		"auto_brightness":          autoBrightness,
		"night_mode_enabled":       nightEnabled,
		"night_brightness":         nightBrightness,
		"night_screen_off":         nightScreenOff,
		"night_sleep_timeout_sec":  nightSleepTimeoutSec,
		"night_wake_on_button":     nightWakeOnButton,
		"night_start":              nightStart,
		"night_end":                nightEnd,
		"auto_home_enabled":        autoHomeEnabled,
		"auto_home_timeout_sec":    autoHomeTimeoutSec,
		"configured_brightness":    cfgBrightness,
	}
}

func (m *Manager) fetchConfigNamespaces() map[string]map[string]string {
	out := make(map[string]map[string]string)
	if m.conn == nil {
		return out
	}
	for _, ns := range configd.NamespaceOrder {
		if vals, ok := configd.FetchNamespaceConn(m.conn, ns); ok {
			out[ns] = vals
		}
	}
	return out
}
