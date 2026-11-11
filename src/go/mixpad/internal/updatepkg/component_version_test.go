package updatepkg

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func TestFormatComponentVersion(t *testing.T) {
	tests := []struct {
		name     string
		base     string
		metadata BuildMetadata
		want     string
		wantErr  bool
	}{
		{
			name: "clean build",
			base: "1.2.3",
			metadata: BuildMetadata{
				GitHash: "ABCDEF123456",
			},
			want: "1.2.3+gabcdef123456",
		},
		{
			name: "dirty prerelease build",
			base: "2.0.0-rc.1",
			metadata: BuildMetadata{
				GitHash: "abcdef123456",
				Dirty:   true,
			},
			want: "2.0.0-rc.1+gabcdef123456.dirty",
		},
		{
			name:    "invalid SemVer",
			base:    "v1.2",
			wantErr: true,
		},
		{
			name:    "invalid numeric prerelease",
			base:    "1.2.3-01",
			wantErr: true,
		},
		{
			name: "invalid Git hash",
			base: "1.2.3",
			metadata: BuildMetadata{
				GitHash: "not-a-hash",
			},
			wantErr: true,
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got, err := FormatComponentVersion(tt.base, tt.metadata)
			if (err != nil) != tt.wantErr {
				t.Fatalf("FormatComponentVersion() error = %v, wantErr %v", err, tt.wantErr)
			}
			if got != tt.want {
				t.Fatalf("FormatComponentVersion() = %q, want %q", got, tt.want)
			}
		})
	}
}

func TestComponentVersionUsesComponentSemVerAndBuildMetadata(t *testing.T) {
	specPath := filepath.Join(t.TempDir(), "package.json")
	spec := PackageSpec{
		Version: "release-label",
		Files: []SpecFile{
			{Component: "first", Version: "1.4.2"},
			{Component: "second", Version: "3.0.0"},
		},
	}
	data, err := json.Marshal(spec)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(specPath, data, 0600); err != nil {
		t.Fatal(err)
	}

	got, err := ComponentVersion(specPath, "first", BuildMetadata{
		GitHash: "abcdef123456",
		Dirty:   true,
	})
	if err != nil {
		t.Fatal(err)
	}
	if want := "1.4.2+gabcdef123456.dirty"; got != want {
		t.Fatalf("ComponentVersion() = %q, want %q", got, want)
	}
}

func TestInstalledComponentVersion(t *testing.T) {
	root := t.TempDir()
	stateDir := filepath.Join(root, "userdata")
	if err := os.MkdirAll(stateDir, 0755); err != nil {
		t.Fatal(err)
	}
	manifest := Manifest{
		Version: "release-1",
		Files: []FileEntry{
			{
				Path: "/oem/mixpad_webd", Mode: 0755,
				SHA256:    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
				Component: "mixpad_webd", Version: "1.2.3+gabcdef123456",
			},
			{
				Path: "/oem/mixpad_uid", Mode: 0755,
				SHA256:    "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
				Component: "mixpad_uid", Version: "2.0.0+gabcdef123456",
			},
		},
	}
	data, err := json.Marshal(manifest)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(stateDir, "update-manifest.json"), data, 0600); err != nil {
		t.Fatal(err)
	}

	got, err := InstalledComponentVersion(root, "mixpad_webd")
	if err != nil {
		t.Fatal(err)
	}
	if want := "1.2.3+gabcdef123456"; got != want {
		t.Fatalf("InstalledComponentVersion() = %q, want %q", got, want)
	}
}
