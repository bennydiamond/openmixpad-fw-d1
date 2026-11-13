package updatepkg

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// writeSpec creates source files and a spec; entries are (path, role) pairs.
func writeCompleteSpec(t *testing.T, dir string, complete bool, omit ...string) string {
	t.Helper()
	omitted := map[string]bool{}
	for _, o := range omit {
		omitted[o] = true
	}
	spec := PackageSpec{Version: "rel-2"}
	add := func(path, role string) {
		if omitted[path] {
			return
		}
		src := filepath.Join(dir, "src-"+strings.ReplaceAll(strings.TrimPrefix(path, "/"), "/", "_"))
		if err := os.WriteFile(src, []byte("new "+path), 0755); err != nil {
			t.Fatal(err)
		}
		spec.Files = append(spec.Files, SpecFile{Source: src, Path: path, Mode: 0755, Component: filepath.Base(path), Role: role})
	}
	for _, p := range []string{"/oem/system_init.sh", "/oem/user_services.sh", "/oem/wifi_failover.sh", "/oem/mixpad_conf2d"} {
		add(p, "")
	}
	if complete {
		add(releaseStampPath, "")
		spec.Files[len(spec.Files)-1].Component = "release_stamp"
	}
	for _, p := range []string{"mixpad_updater", "mixpad_recovery_web", "mixpad_recovery_lcd"} {
		add(recoveryPrefix+p, "recovery")
	}
	data, _ := json.Marshal(spec)
	specPath := filepath.Join(dir, "spec.json")
	if err := os.WriteFile(specPath, data, 0600); err != nil {
		t.Fatal(err)
	}
	return specPath
}

func TestCompletePackageRequiresBootAndRecoveryChain(t *testing.T) {
	for _, missing := range []string{"/oem/system_init.sh", recoveryPrefix + "mixpad_recovery_web"} {
		dir := t.TempDir()
		spec := writeCompleteSpec(t, dir, true, missing)
		err := CreateProfilePackageWithBuildMetadata(spec, filepath.Join(dir, "p.tar.gz"), "", ProfileFull, nil, BuildMetadata{})
		if err == nil || !strings.Contains(err.Error(), missing) {
			t.Fatalf("missing %s: err = %v, want rejection naming it", missing, err)
		}
	}
}

func TestCompleteFlagOnlyForUnfilteredFullBuilds(t *testing.T) {
	dir := t.TempDir()
	spec := writeCompleteSpec(t, dir, true)
	cases := []struct {
		name     string
		profile  string
		selected []string
		want     bool
	}{
		{"unfiltered full", ProfileFull, nil, true},
		{"filtered full", ProfileFull, []string{"mixpad_conf2d"}, false},
	}
	for _, c := range cases {
		out := filepath.Join(dir, strings.ReplaceAll(c.name, " ", "_")+".tar.gz")
		if err := CreateProfilePackageWithBuildMetadata(spec, out, "", c.profile, c.selected, BuildMetadata{}); err != nil {
			t.Fatalf("%s: %v", c.name, err)
		}
		m, err := InspectPackage(out)
		if err != nil {
			t.Fatalf("%s: %v", c.name, err)
		}
		if m.IsCompleteRelease() != c.want {
			t.Fatalf("%s: IsCompleteRelease = %v, want %v", c.name, m.IsCompleteRelease(), c.want)
		}
	}
	// A spec without the release stamp never produces a complete package.
	plain := writeCompleteSpec(t, t.TempDir(), false)
	out := filepath.Join(dir, "plain.tar.gz")
	if err := CreateProfilePackageWithBuildMetadata(plain, out, "", ProfileFull, nil, BuildMetadata{}); err != nil {
		t.Fatal(err)
	}
	if m, _ := InspectPackage(out); m.IsCompleteRelease() {
		t.Fatal("undeclared spec produced a complete package")
	}
}

func TestCompleteApplyRemovesOnlyTrackedStaleFiles(t *testing.T) {
	dir := t.TempDir()
	spec := writeCompleteSpec(t, dir, true)
	archive := filepath.Join(dir, "p.tar.gz")
	if err := CreateProfilePackageWithBuildMetadata(spec, archive, "", ProfileFull, nil, BuildMetadata{}); err != nil {
		t.Fatal(err)
	}

	root := filepath.Join(dir, "root")
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	must(os.MkdirAll(filepath.Join(root, "oem"), 0755))
	must(os.MkdirAll(filepath.Join(root, "userdata"), 0755))
	// Previous release shipped mixpad_configd (tracked); an operator also dropped an untracked file.
	must(os.WriteFile(filepath.Join(root, "oem", "mixpad_configd"), []byte("old"), 0755))
	must(os.WriteFile(filepath.Join(root, "oem", "operator_note"), []byte("keep"), 0644))
	hash := strings.Repeat("a", 64)
	prev := Manifest{FormatVersion: FormatVersionV2, Type: ProfileFull, Version: "rel-1", Files: []FileEntry{
		{Path: "/oem/mixpad_configd", Mode: 0755, SHA256: hash, Component: "mixpad_configd"},
		{Path: "/oem/system_init.sh", Mode: 0755, SHA256: hash, Component: "system_init"},
	}}
	data, _ := json.Marshal(prev)
	must(os.WriteFile(filepath.Join(root, "userdata", "update-manifest.json"), data, 0644))

	must(ApplyPackage(archive, ApplyOptions{Root: root, Restart: func([]string) error { return nil }}))

	if _, err := os.Stat(filepath.Join(root, "oem", "mixpad_configd")); !os.IsNotExist(err) {
		t.Fatalf("stale mixpad_configd should be removed, stat err = %v", err)
	}
	if _, err := os.Stat(filepath.Join(root, "oem", "operator_note")); err != nil {
		t.Fatalf("untracked file must survive: %v", err)
	}
	for _, keep := range []string{"/oem/system_init.sh", "/oem/mixpad_conf2d"} {
		if _, err := os.Stat(filepath.Join(root, keep)); err != nil {
			t.Fatalf("%s must exist after update: %v", keep, err)
		}
	}
	state, err := InstalledManifest(root)
	must(err)
	for _, f := range state.Files {
		if f.Path == "/oem/mixpad_configd" {
			t.Fatal("stale entry still tracked in installed state")
		}
	}
}

// Packages must stay parseable by already-installed webd, whose Manifest struct predates any new
// field and rejects manifest.json unless re-encoding it reproduces the exact same bytes.
func TestCompletePackageManifestIsCanonicalForLegacyParsers(t *testing.T) {
	dir := t.TempDir()
	spec := writeCompleteSpec(t, dir, true)
	archive := filepath.Join(dir, "p.tar.gz")
	if err := CreateProfilePackageWithBuildMetadata(spec, archive, "", ProfileFull, nil, BuildMetadata{}); err != nil {
		t.Fatal(err)
	}
	f, err := os.Open(archive)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	gz, err := gzip.NewReader(f)
	if err != nil {
		t.Fatal(err)
	}
	tr := tar.NewReader(gz)
	if _, err := tr.Next(); err != nil {
		t.Fatal(err)
	}
	raw, err := io.ReadAll(tr)
	if err != nil {
		t.Fatal(err)
	}
	type legacyEntry struct {
		Path      string `json:"path"`
		Mode      uint32 `json:"mode"`
		Size      int64  `json:"size,omitempty"`
		SHA256    string `json:"sha256"`
		Component string `json:"component,omitempty"`
		Version   string `json:"version,omitempty"`
	}
	type legacyManifest struct {
		FormatVersion int           `json:"format_version,omitempty"`
		Type          string        `json:"type,omitempty"`
		Version       string        `json:"version"`
		PackageSHA256 string        `json:"package_sha256,omitempty"`
		Recovery      []legacyEntry `json:"recovery,omitempty"`
		Files         []legacyEntry `json:"files"`
	}
	var legacy legacyManifest
	if err := json.Unmarshal(raw, &legacy); err != nil {
		t.Fatal(err)
	}
	again, _ := json.Marshal(legacy)
	if string(again) != string(raw) {
		t.Fatal("manifest.json is not canonical for the pre-existing manifest schema; older webd would reject uploads")
	}
}

// rewriteManifest returns a copy of the package whose manifest.json bytes are transformed.
func rewriteManifest(t *testing.T, archive, out string, edit func([]byte) []byte) {
	t.Helper()
	in, err := os.Open(archive)
	if err != nil {
		t.Fatal(err)
	}
	defer in.Close()
	gz, err := gzip.NewReader(in)
	if err != nil {
		t.Fatal(err)
	}
	tr := tar.NewReader(gz)
	var buf bytes.Buffer
	gw := gzip.NewWriter(&buf)
	tw := tar.NewWriter(gw)
	for first := true; ; first = false {
		hdr, err := tr.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			t.Fatal(err)
		}
		data, err := io.ReadAll(tr)
		if err != nil {
			t.Fatal(err)
		}
		if first {
			data = edit(data)
		}
		hdr.Size = int64(len(data))
		if err := tw.WriteHeader(hdr); err != nil {
			t.Fatal(err)
		}
		if _, err := tw.Write(data); err != nil {
			t.Fatal(err)
		}
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	if err := gw.Close(); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(out, buf.Bytes(), 0600); err != nil {
		t.Fatal(err)
	}
}

func TestManifestToleratesUnknownKeysButRejectsDuplicates(t *testing.T) {
	dir := t.TempDir()
	spec := writeCompleteSpec(t, dir, true)
	archive := filepath.Join(dir, "p.tar.gz")
	if err := CreateProfilePackageWithBuildMetadata(spec, archive, "", ProfileFull, nil, BuildMetadata{}); err != nil {
		t.Fatal(err)
	}

	withExtra := filepath.Join(dir, "extra.tar.gz")
	rewriteManifest(t, archive, withExtra, func(raw []byte) []byte {
		s := string(raw)
		s = strings.Replace(s, `"version":"rel-2"`, `"version":"rel-2","future_flag":true,"future_obj":{"a":[1,2,{"b":null}]}`, 1)
		s = strings.Replace(s, `"path":`, `"x_new_attr":"v","path":`, 1)
		return []byte(s)
	})
	if _, err := InspectPackage(withExtra); err != nil {
		t.Fatalf("unknown keys must not fail validation: %v", err)
	}

	for name, edit := range map[string]func(string) string{
		"top-level duplicate": func(s string) string { return strings.Replace(s, `"type":"full"`, `"type":"full","type":"ui"`, 1) },
		"entry duplicate":     func(s string) string { return strings.Replace(s, `"path":`, `"path":"/oem/x","path":`, 1) },
	} {
		bad := filepath.Join(dir, "dup.tar.gz")
		rewriteManifest(t, archive, bad, func(raw []byte) []byte { return []byte(edit(string(raw))) })
		if _, err := InspectPackage(bad); err == nil || !strings.Contains(err.Error(), "duplicate key") {
			t.Fatalf("%s: err = %v, want duplicate key rejection", name, err)
		}
	}
}

// Installed state tracks the release stamp like any file but never lists recovery tools; reading
// it back (webd's status and component pages do) must not apply the package-only rules.
func TestInstalledStateWithReleaseStampIsValid(t *testing.T) {
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "userdata"), 0755); err != nil {
		t.Fatal(err)
	}
	hash := strings.Repeat("b", 64)
	state := Manifest{FormatVersion: FormatVersionV2, Type: ProfileFull, Version: "rel-2", Files: []FileEntry{
		{Path: releaseStampPath, Mode: 0644, SHA256: hash, Component: "release_stamp"},
		{Path: "/oem/mixpad_webd", Mode: 0755, SHA256: hash, Component: "mixpad_webd"},
	}}
	data, _ := json.Marshal(state)
	if err := os.WriteFile(filepath.Join(root, "userdata", "update-manifest.json"), data, 0644); err != nil {
		t.Fatal(err)
	}
	if _, err := InstalledManifest(root); err != nil {
		t.Fatalf("installed state with release stamp must be valid: %v", err)
	}
}
