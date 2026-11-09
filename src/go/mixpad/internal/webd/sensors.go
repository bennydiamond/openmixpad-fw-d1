package webd

import (
	"mixpad/internal/device"
)

// normalizePowerMeter forwards to device.NormalizePowerMeter for backward compatibility.
func normalizePowerMeter(dim map[string]any, energy map[string]any) map[string]any {
	return device.NormalizePowerMeter(dim, energy)
}

// collectDisplayHardware forwards to device.CollectDisplayHardware.
func collectDisplayHardware() map[string]any {
	return device.CollectDisplayHardware()
}

// collectStorageMetrics forwards to device.CollectStorageMetrics.
func collectStorageMetrics() (map[string]any, []map[string]any) {
	return device.CollectStorageMetrics()
}

// collectSystemMetrics forwards to device.CollectSystemMetrics.
func collectSystemMetrics() map[string]any {
	return device.CollectSystemMetrics()
}

// formatDimmerEntity forwards to device.FormatDimmerEntity.
func formatDimmerEntity(dim map[string]any) map[string]any {
	return device.FormatDimmerEntity(dim)
}

// formatDisplayEntity forwards to device.FormatDisplayEntity.
func formatDisplayEntity(disp map[string]any) map[string]any {
	return device.FormatDisplayEntity(disp)
}
