package device

import "mixpad/internal/devname"

// DeviceName is the name this device goes by (see devname.Effective): the device name from System & Time, or
// OpenMixPad- and the last three bytes of the Wi-Fi MAC.
func (m *Manager) DeviceName() string {
	vals, _ := m.GetConfigNamespace("system")
	return devname.Effective(vals["device_name"], devname.WifiMAC())
}
