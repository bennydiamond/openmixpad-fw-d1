package webd

import (
	"errors"
	"mixpad/internal/btd"
	"mixpad/internal/device"
	"os"
	"sync"
)

type mockDevice struct {
	mu           sync.Mutex
	subscribers  map[chan device.Event]struct{}
	rebootCalled bool
	committed    int
	cfg          map[string]map[string]string // settings written through SetConfigNamespace
	lastDimmer   device.DimmerControl         // what SetDimmer last received
	lastWS       device.WSCommand             // what ExecuteWSCommand last received
	updateNotice string                       // what SetUpdateNotice last received
	previews     []string                     // what PreviewWidget received, "" for an end
	previewEnts  []string                     // the entity states that came with each
	previewErr   error                        // what PreviewWidget returns
	previewPNG   []byte                       // written to previewPNGPath when a draft arrives (the UI's part)
	uiNotReady   bool                         // what UIReady answers, inverted so that the zero value is a running UI
}

func newMockDevice() *mockDevice {
	return &mockDevice{
		subscribers: make(map[chan device.Event]struct{}),
	}
}

func (m *mockDevice) GetSensors() map[string]any {
	return map[string]any{
		"power_meter": map[string]any{
			"voltage_v":            120.0,
			"active_power_w":       42.0,
			"energy_today_kwh":     0.142,
			"energy_today_wh":      142.0,
			"energy_yesterday_kwh": 0.310,
			"energy_total_kwh":     12.450,
			"power_factor":         1.0,
			"relay_closed":         true,
		},
		"ambient_light": map[string]any{
			"available":       true,
			"illuminance_lux": 150.0,
			"raw_adc":         1500,
			"category":        "indoor",
		},
		"thermal": map[string]any{
			"soc_temp_c": 50.0,
			"gpu_temp_c": 50.0,
			"unit":       "°C",
		},
		"display": map[string]any{
			"state":                    "ON",
			"brightness":               uint32(204),
			"brightness_pct":           uint32(80),
			"effective_brightness_pct": uint32(80),
			"asleep":                   false,
			"night_active":             false,
			"max_brightness":           uint32(255),
		},
		"button": map[string]any{
			"pressed":            false,
			"last_gesture":       "single_click",
			"last_duration_ms":   120,
			"press_count":        1,
			"mic_hardware_muted": false,
		},
		"dimmer": map[string]any{
			"state":          "ON",
			"brightness":     75,
			"brightness_255": 191,
		},
		"system":             collectSystemMetrics(),
		"mic_hardware_muted": false,
	}
}

func (m *mockDevice) GetState() map[string]any {
	return map[string]any{
		"device_id":    "mixpad_d1",
		"model":        "MixPad D1",
		"manufacturer": "Orvibo",
		"sw_version":   "1.1.0",
		"dimmer": map[string]any{
			"state":          "ON",
			"brightness":     75,
			"brightness_255": 191,
			"mode":           "dimmer",
			"curve":          "logarithmic",
			"voltage_v":      120,
			"power_w":        42,
		},
		"button":             m.GetButton(),
		"display":            m.GetDisplay(),
		"sensors":            m.GetSensors(),
		"config":             m.GetConfig(),
		"system":             collectSystemMetrics(),
		"mic_hardware_muted": false,
	}
}

func (m *mockDevice) GetInfo() map[string]any {
	info := collectSystemMetrics()
	info["device_name"] = "OpenMixPad-123456"
	return info
}

func (m *mockDevice) GetDimmer() map[string]any {
	return map[string]any{
		"state":          "ON",
		"brightness":     75,
		"brightness_255": 191,
		"power_meter": map[string]any{
			"voltage_v":      120.0,
			"active_power_w": 42.0,
		},
	}
}

func (m *mockDevice) GetDisplay() map[string]any {
	return map[string]any{
		"state":                    "ON",
		"brightness":               uint32(204),
		"brightness_pct":           uint32(80),
		"effective_brightness_pct": uint32(80),
		"asleep":                   false,
		"night_active":             false,
		"max_brightness":           uint32(255),
	}
}

func (m *mockDevice) GetButton() map[string]any {
	return map[string]any{
		"pressed":            false,
		"last_gesture":       "none",
		"last_duration_ms":   0,
		"press_count":        0,
		"mic_hardware_muted": false,
	}
}

func (m *mockDevice) GetConfig() map[string]map[string]string {
	out := map[string]map[string]string{
		"dimmer":  {"mode": "dimmer", "curve": "logarithmic"},
		"display": {"brightness": "80", "auto_brightness": "true"},
	}
	m.mu.Lock()
	for ns, vals := range m.cfg {
		cp := make(map[string]string, len(vals))
		for k, v := range vals {
			cp[k] = v
		}
		out[ns] = cp
	}
	m.mu.Unlock()
	return out
}

func (m *mockDevice) GetConfigNamespace(ns string) (map[string]string, bool) {
	m.mu.Lock()
	if written, ok := m.cfg[ns]; ok {
		out := make(map[string]string, len(written))
		for k, v := range written {
			out[k] = v
		}
		m.mu.Unlock()
		return out, true
	}
	m.mu.Unlock()
	cfgs := m.GetConfig()
	val, ok := cfgs[ns]
	return val, ok
}

func (m *mockDevice) SetDimmer(ctrl device.DimmerControl) (map[string]any, error) {
	m.mu.Lock()
	m.lastDimmer = ctrl
	m.mu.Unlock()
	return m.GetDimmer(), nil
}

func (m *mockDevice) ExecuteDimmerAction(action string, val *uint32, delta *int32, mode, curve string) (map[string]any, error) {
	return m.GetDimmer(), nil
}

func (m *mockDevice) SetDisplay(ctrl device.DisplayControl) (map[string]any, error) {
	return m.GetDisplay(), nil
}

func (m *mockDevice) SetConfigKey(namespace, key, value string) error {
	return nil
}

func (m *mockDevice) SetConfigNamespace(namespace string, settings map[string]string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.cfg == nil {
		m.cfg = make(map[string]map[string]string)
	}
	if m.cfg[namespace] == nil {
		m.cfg[namespace] = make(map[string]string)
	}
	for k, v := range settings {
		m.cfg[namespace][k] = v
	}
	return nil
}

func (m *mockDevice) ResetConfigNamespace(namespace string) error {
	return nil
}

func (m *mockDevice) SendScreenCommand(command string) error {
	return nil
}

func (m *mockDevice) SendScreenClick(x, y int32) error {
	return nil
}

func (m *mockDevice) SendScreenLongPress(x, y int32) error {
	return nil
}

func (m *mockDevice) UIReady() (bool, error) {
	return !m.uiNotReady, nil
}

func (m *mockDevice) SetUIPage(page uint32) error {
	return nil
}

func (m *mockDevice) PreviewWidget(slotJSON, entitiesJSON string) error {
	m.previews = append(m.previews, slotJSON)
	m.previewEnts = append(m.previewEnts, entitiesJSON)
	if slotJSON != "" && m.previewPNG != nil {
		_ = os.WriteFile(previewPNGPath, m.previewPNG, 0o644)
	}
	return m.previewErr
}

func (m *mockDevice) SetHAStatus(associated, connected bool)                  {}
func (m *mockDevice) SetHAEntityStates(entitiesJSON string)                   {}
func (m *mockDevice) SendHAActionResult(reqID string, ok bool, errMsg string) {}
func (m *mockDevice) SendHANotify(payloadJSON string)                         {}
func (m *mockDevice) SendHANotifyClear(tag string)                            {}
func (m *mockDevice) ResetUpdateNotice() {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.updateNotice = ""
}
func (m *mockDevice) SetUpdateNotice(version string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.updateNotice = version
}
func (m *mockDevice) SetMediaState(volumePct uint32, muted, videoActive bool) {}
func (m *mockDevice) GetMediaStatus() (map[string]any, error)                 { return nil, errors.New("mock") }
func (m *mockDevice) MediaControl(cmdJSON string) (map[string]any, error) {
	return nil, errors.New("mock")
}

func (m *mockDevice) CommitSettings() error {
	m.mu.Lock()
	m.committed++
	m.mu.Unlock()
	return nil
}

func (m *mockDevice) Reboot() error {
	m.mu.Lock()
	m.rebootCalled = true
	m.mu.Unlock()
	return nil
}

func (m *mockDevice) GetTime() map[string]any {
	return map[string]any{
		"iso":           "2026-11-11T10:30:00-05:00",
		"date":          "2026-11-11",
		"time":          "10:30:00",
		"time_hhmm":     "10:30",
		"timezone":      "America/New_York",
		"offset":        "-05:00",
		"zone_abbr":     "EST",
		"unix":          int64(1794411000),
		"ntp_enabled":   true,
		"ntp_servers":   "0.pool.ntp.org 1.pool.ntp.org",
		"ntpd_running":  true,
		"rtc_available": true,
		"timezones":     []string{"America/New_York", "Etc/GMT+5", "UTC"},
	}
}

func (m *mockDevice) SetTime(ctrl device.TimeControl) (map[string]any, error) {
	st := m.GetTime()
	if ctrl.Timezone != "" {
		st["timezone"] = ctrl.Timezone
	}
	if ctrl.NTPEnabled != nil {
		st["ntp_enabled"] = *ctrl.NTPEnabled
	}
	if ctrl.NTPServers != "" {
		st["ntp_servers"] = ctrl.NTPServers
	}
	return st, nil
}

func (m *mockDevice) SyncTime() (map[string]any, error) {
	return m.GetTime(), nil
}

func (m *mockDevice) GetWiFiStatus() map[string]any {
	return map[string]any{
		"connected":   true,
		"ssid":        "MockWiFi",
		"bssid":       "02:11:22:33:44:01",
		"ip":          "192.168.1.100",
		"mac":         "00:11:22:12:34:56",
		"netmask":     "255.255.255.0",
		"gateway":     "192.168.1.1",
		"dns":         "192.168.1.1",
		"wpa_state":   "COMPLETED",
		"rssi":        -52,
		"quality_pct": 96,
		"speed_mbps":  72,
		"freq":        2412,
		"key_mgmt":    "WPA2-PSK",
	}
}

func (m *mockDevice) ScanWiFi(refresh bool) ([]map[string]any, error) {
	return []map[string]any{
		{
			"ssid":      "MockWiFi",
			"bssid":     "02:11:22:33:44:01",
			"rssi":      -52,
			"bars":      4,
			"flags":     "[WPA2-PSK-CCMP][ESS]",
			"security":  "WPA2",
			"frequency": 2412,
		},
		{
			"ssid":      "GuestNetwork",
			"bssid":     "02:11:22:33:44:02",
			"rssi":      -70,
			"bars":      2,
			"flags":     "[WPA2-PSK-CCMP][ESS]",
			"security":  "WPA2",
			"frequency": 2437,
		},
	}, nil
}

func (m *mockDevice) ConnectWiFi(ssid, password string) error {
	return nil
}

func (m *mockDevice) ExecuteWSCommand(cmd device.WSCommand) (any, error) {
	m.mu.Lock()
	m.lastWS = cmd
	m.mu.Unlock()
	if cmd.Cmd == "ping" {
		return map[string]any{"pong": int64(123456789)}, nil
	}
	return map[string]any{"ok": true}, nil
}

func (m *mockDevice) Subscribe() (<-chan device.Event, func()) {
	ch := make(chan device.Event, 8)
	m.mu.Lock()
	m.subscribers[ch] = struct{}{}
	m.mu.Unlock()

	cancel := func() {
		m.mu.Lock()
		delete(m.subscribers, ch)
		m.mu.Unlock()
	}
	return ch, cancel
}

func (m *mockDevice) GetThermal() map[string]any {
	return map[string]any{
		"soc_temp_c":         55.4,
		"gpu_temp_c":         54.2,
		"target_temp_c":      65.0,
		"max_temp_c":         75.0,
		"tier":               0,
		"tier_name":          "Normal",
		"active_cores":       4,
		"cpu_max_freq_khz":   1512000,
		"cpu_governor":       "interactive",
		"gpu_max_freq_hz":    520000000,
		"backlight_clamp":    255,
		"watchdog_running":   true,
		"supervisor_running": true,
		"pid_err":            0.0,
		"pid_p":              0.0,
		"pid_i":              0.0,
		"pid_d":              0.0,
		"alive_age_sec":      1,
	}
}

func (m *mockDevice) GetBluetooth() map[string]any {
	return map[string]any{"available": true, "State": "running", "Detail": "Home Assistant connected",
		"Enabled": true, "RadioOwner": "btproxy", "HAClients": int32(1), "Connections": int32(1),
		"ConnectionSlots": int32(2), "AdvertRate": 12.5, "RadioPressure": "normal"}
}

func (m *mockDevice) SetRadioPressure(source, level, reason string) {}

func (m *mockDevice) GetVoiceStatus() map[string]any {
	return map[string]any{"available": false, "enabled": false, "state": "disabled", "ha_connected": false, "port": 10700}
}

func (m *mockDevice) GetBluetoothDevices() (btd.DevicesSnapshot, error) {
	return btd.DevicesSnapshot{
		Nearby: []btd.NearbyDevice{
			{
				Address:      "AA:BB:CC:DD:EE:01",
				AddressType:  0,
				Name:         "Sensor Tag",
				RSSI:         -58,
				AgeMS:        1200,
				Connectable:  true,
				Manufacturer: 0x004c,
				ServiceUUIDs: []string{"0000180f-0000-1000-8000-00805f9b34fb"},
			},
		},
	}, nil
}

func (m *mockDevice) SetThermal(targetTemp *float64, manualOverride *int32, governor string) (map[string]any, error) {
	st := m.GetThermal()
	if targetTemp != nil {
		st["target_temp_c"] = *targetTemp
	}
	if governor != "" {
		st["cpu_governor"] = governor
	}
	return st, nil
}

func (m *mockDevice) Close() error {
	return nil
}
