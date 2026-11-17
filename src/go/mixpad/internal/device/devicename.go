package device

import "strings"

// EffectiveDeviceName is the name the device goes by: what the user typed in System & Time (system.device_name),
// or, when that is empty, "OpenMixPad-" and the last three bytes of the Wi-Fi MAC ("00:11:22:12:34:56" gives
// "OpenMixPad-123456"). Home Assistant builds its device name, and so the entity ids, from it. The light's own
// name (dimmer.name) is a different thing: it is what the touch screen shows.
func EffectiveDeviceName(userSet, mac string) string {
	if name := strings.TrimSpace(userSet); name != "" {
		return name
	}
	return DefaultDeviceName(mac)
}

// DefaultDeviceName is the name used while the user has not set one.
func DefaultDeviceName(mac string) string {
	hex := strings.ToUpper(strings.NewReplacer(":", "", "-", "").Replace(strings.TrimSpace(mac)))
	if len(hex) < 6 {
		return "OpenMixPad"
	}
	return "OpenMixPad-" + hex[len(hex)-6:]
}

// DeviceName is EffectiveDeviceName for this device.
func (m *Manager) DeviceName() string {
	vals, _ := m.GetConfigNamespace("system")
	return EffectiveDeviceName(vals["device_name"], macAddr())
}
