package device

import (
	"encoding/json"
	"fmt"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/btd"
)

// GetBluetooth returns mixpad_btd's state (the org.mixpad.Bluetooth properties) with "available" saying whether the
// daemon answered. Without it, the proxy reads as off.
func (m *Manager) GetBluetooth() map[string]any {
	out := map[string]any{
		"available":           false,
		"State":               btd.StateOff,
		"Detail":              "",
		"Enabled":             false,
		"RadioOwner":          btd.OwnerNone,
		"Pid":                 int32(0),
		"HAClients":           int32(0),
		"Connections":         int32(0),
		"ConnectionSlots":     int32(0),
		"AdvertRate":          0.0,
		"ScanFailed":          false,
		"Restarts":            uint32(0),
		"LastError":           "",
		"Version":             "",
		"RadioPressure":       btd.PressureNormal,
		"RadioPressureReason": "",
		"ScanReduced":         false,
		"ScanPaused":          false,
	}
	if m.conn == nil {
		return out
	}
	var props map[string]dbus.Variant
	if err := m.conn.Object(btd.BusName, btd.Path).
		Call("org.freedesktop.DBus.Properties.GetAll", 0, btd.Iface).Store(&props); err != nil {
		return out
	}
	for k, v := range props {
		out[k] = v.Value()
	}
	out["available"] = true
	return out
}

// SetRadioPressure reports a consumer's radio pressure level to mixpad_btd.
func (m *Manager) SetRadioPressure(source, level, reason string) {
	if m.conn == nil {
		return
	}
	_ = m.conn.Object(btd.BusName, btd.Path).Call(btd.Iface+".SetRadioPressure", 0, source, level, reason).Err
}

// GetBluetoothDevices returns the passive nearby-device table from mixpad_btd.
func (m *Manager) GetBluetoothDevices() (btd.DevicesSnapshot, error) {
	var snap btd.DevicesSnapshot
	if m.conn == nil {
		return snap, fmt.Errorf("dbus not connected")
	}
	var raw string
	if err := m.conn.Object(btd.BusName, btd.Path).Call(btd.Iface+".GetDevices", 0).Store(&raw); err != nil {
		return snap, err
	}
	if err := json.Unmarshal([]byte(raw), &snap); err != nil {
		return snap, err
	}
	return snap, nil
}
