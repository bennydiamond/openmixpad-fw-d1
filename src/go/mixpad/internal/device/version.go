package device

import (
	"mixpad/internal/buildinfo"
	"mixpad/internal/updatepkg"
)

// SoftwareVersion is the version of the software installed on the device: the update package's version
// (what the update page shows), or this program's own build version when no package has been installed
// (a development build, or a device that was never updated). root is the device root, "/" on the device.
func SoftwareVersion(root string) string {
	if m, err := updatepkg.InstalledManifest(root); err == nil && m.Version != "" {
		return m.Version
	}
	return buildinfo.Version
}
