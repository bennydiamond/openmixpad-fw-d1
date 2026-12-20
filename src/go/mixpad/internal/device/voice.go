package device

import (
	"github.com/godbus/dbus/v5"

	"mixpad/internal/voiced"
)

// GetVoiceStatus returns mixpad_voiced's live state from org.mixpad.Voice.
func (m *Manager) GetVoiceStatus() map[string]any {
	out := map[string]any{
		"available":    false,
		"enabled":      false,
		"state":        string(voiced.StateDisabled),
		"ha_connected": false,
		"port":         uint32(10700),
	}
	if m.conn == nil {
		return out
	}
	var props map[string]dbus.Variant
	err := m.conn.Object(voiced.BusName, voiced.Path).
		Call("org.freedesktop.DBus.Properties.GetAll", 0, voiced.Iface).
		Store(&props)
	if err != nil {
		return out
	}
	out["available"] = true
	if v, ok := props["Enabled"].Value().(bool); ok {
		out["enabled"] = v
	}
	if v, ok := props["State"].Value().(string); ok && v != "" {
		out["state"] = v
	}
	if v, ok := props["HAConnected"].Value().(bool); ok {
		out["ha_connected"] = v
	}
	if v, ok := props["ListenPort"].Value().(uint32); ok && v > 0 {
		out["port"] = v
	}
	return out
}
