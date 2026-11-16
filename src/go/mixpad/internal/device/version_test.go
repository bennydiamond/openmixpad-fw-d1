package device

import (
	"os"
	"path/filepath"
	"testing"

	"mixpad/internal/buildinfo"
)

// sw_version used to be the constant "1.1.0", whatever was installed.
func TestSoftwareVersion(t *testing.T) {
	root := t.TempDir()
	if got := SoftwareVersion(root); got != buildinfo.Version {
		t.Fatalf("no package installed: got %q, want the build version %q", got, buildinfo.Version)
	}
	if err := os.MkdirAll(filepath.Join(root, "userdata"), 0o755); err != nil {
		t.Fatal(err)
	}
	manifest := `{"version":"2026.11.16h","files":[{"path":"/oem/mixpad_webd","mode":493,"size":1,"sha256":"` +
		`0000000000000000000000000000000000000000000000000000000000000000"}]}`
	if err := os.WriteFile(filepath.Join(root, "userdata", "update-manifest.json"), []byte(manifest), 0o644); err != nil {
		t.Fatal(err)
	}
	if got := SoftwareVersion(root); got != "2026.11.16h" {
		t.Fatalf("package installed: got %q, want 2026.11.16h", got)
	}
}
