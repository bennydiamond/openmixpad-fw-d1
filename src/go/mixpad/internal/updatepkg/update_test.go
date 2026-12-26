package updatepkg

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"encoding/json"
	"encoding/pem"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestValidateHTTPURLAcceptsHTTPS(t *testing.T) {
	parsed, err := validateHTTPURL("https://updates.example.com/mixpad-update.tar.gz")
	if err != nil {
		t.Fatal(err)
	}
	if parsed.Scheme != "https" || parsed.Host != "updates.example.com" {
		t.Fatalf("parsed HTTPS URL = %v", parsed)
	}
}

func TestPackageApplyAndHashRejection(t *testing.T) {
	dir := t.TempDir()
	source := filepath.Join(dir, "service")
	if err := os.WriteFile(source, []byte("new service"), 0755); err != nil {
		t.Fatal(err)
	}
	specPath := filepath.Join(dir, "spec.json")
	spec := PackageSpec{
		Version: "test-1",
		Files:   []SpecFile{{Source: source, Path: "/oem/service", Mode: 0755}},
	}
	specData, _ := json.Marshal(spec)
	if err := os.WriteFile(specPath, specData, 0600); err != nil {
		t.Fatal(err)
	}
	archive := filepath.Join(dir, "update.tar.gz")
	if err := CreatePackage(specPath, archive, ""); err != nil {
		t.Fatal(err)
	}

	targetRoot := filepath.Join(dir, "target")
	if err := os.MkdirAll(filepath.Join(targetRoot, "oem"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(targetRoot, "oem", "service"), []byte("old service"), 0755); err != nil {
		t.Fatal(err)
	}

	restarted := false
	var logs bytes.Buffer
	err := ApplyPackage(archive, ApplyOptions{
		Root: targetRoot,
		Log:  log.New(&logs, "", 0),
		Restart: func(services []string) error {
			restarted = true
			return nil
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(logs.String(), `update package validated type="full" version="test-1"`) {
		t.Fatalf("update lifecycle logs = %q", logs.String())
	}
	got, err := os.ReadFile(filepath.Join(targetRoot, "oem", "service"))
	if err != nil || string(got) != "new service" || !restarted {
		t.Fatalf("apply result = %q, err=%v, restarted=%v", got, err, restarted)
	}
	installed, err := InstalledManifest(targetRoot)
	if err != nil || installed.Version != "test-1" || installed.FormatVersion != FormatVersionV2 {
		t.Fatalf("installed manifest = %+v, err=%v", installed, err)
	}
	checksum, err := FileSHA256(targetRoot, "/oem/service")
	if err != nil || checksum != installed.Files[0].SHA256 {
		t.Fatalf("installed checksum = %q, err=%v", checksum, err)
	}

	tampered := filepath.Join(dir, "tampered.tar.gz")
	rewritePayload(t, archive, tampered, "payload/0000", []byte("bad service"))
	err = ApplyPackage(tampered, ApplyOptions{Root: targetRoot})
	if err == nil || !strings.Contains(err.Error(), "SHA-256 mismatch") {
		t.Fatalf("tampered package error = %v, want payload hash rejection", err)
	}
	got, err = os.ReadFile(filepath.Join(targetRoot, "oem", "service"))
	if err != nil || string(got) != "new service" {
		t.Fatalf("tampered package changed installed file: %q, %v", got, err)
	}

	wrongSize := filepath.Join(dir, "wrong-size.tar.gz")
	rewritePayload(t, archive, wrongSize, "payload/0000", []byte("evil"))
	err = ApplyPackage(wrongSize, ApplyOptions{Root: targetRoot})
	if err == nil || !strings.Contains(err.Error(), "size mismatch") {
		t.Fatalf("wrong-size package error = %v, want size rejection", err)
	}
}

func TestProfileFilteringFullVsUIAndRecoveryEntries(t *testing.T) {
	dir := t.TempDir()
	daemonBin := filepath.Join(dir, "dimmerd")
	webBin := filepath.Join(dir, "webd")
	recoveryBin := filepath.Join(dir, "updater")
	_ = os.WriteFile(daemonBin, []byte("daemon"), 0755)
	_ = os.WriteFile(webBin, []byte("web"), 0755)
	_ = os.WriteFile(recoveryBin, []byte("recovery"), 0755)

	specPath := filepath.Join(dir, "spec.json")
	specData, err := json.Marshal(PackageSpec{
		Version: "v2-test",
		Files: []SpecFile{
			{Source: recoveryBin, Path: "/orb_data/recovery/mixpad_updater", Mode: 0755, Component: "mixpad_updater", Profiles: []string{"full", "ui"}, Role: "recovery"},
			{Source: daemonBin, Path: "/oem/mixpad_dimmerd", Mode: 0755, Component: "mixpad_dimmerd", Profiles: []string{"full"}},
			{Source: webBin, Path: "/oem/mixpad_webd", Mode: 0755, Component: "mixpad_webd", Profiles: []string{"full", "ui"}},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(specPath, specData, 0600); err != nil {
		t.Fatal(err)
	}

	uiArchive := filepath.Join(dir, "ui.tar.gz")
	if err := CreateProfilePackageWithBuildMetadata(specPath, uiArchive, "", ProfileUI, nil, BuildMetadata{}); err != nil {
		t.Fatal(err)
	}
	uiManifest, err := InspectPackage(uiArchive)
	if err != nil {
		t.Fatal(err)
	}
	if uiManifest.FormatVersion != FormatVersionV2 || uiManifest.Type != ProfileUI {
		t.Fatalf("unexpected UI manifest header: %+v", uiManifest)
	}
	if len(uiManifest.Recovery) != 1 || uiManifest.Recovery[0].Path != "/orb_data/recovery/mixpad_updater" {
		t.Fatalf("unexpected UI recovery entries: %+v", uiManifest.Recovery)
	}
	if len(uiManifest.Files) != 1 || uiManifest.Files[0].Path != "/oem/mixpad_webd" || uiManifest.Files[0].Size != 3 {
		t.Fatalf("unexpected UI files: %+v", uiManifest.Files)
	}

	fullArchive := filepath.Join(dir, "full.tar.gz")
	if err := CreateProfilePackageWithBuildMetadata(specPath, fullArchive, "", ProfileFull, nil, BuildMetadata{}); err != nil {
		t.Fatal(err)
	}
	fullManifest, err := InspectPackage(fullArchive)
	if err != nil {
		t.Fatal(err)
	}
	if fullManifest.Type != ProfileFull || len(fullManifest.Files) != 2 || len(fullManifest.Recovery) != 1 {
		t.Fatalf("unexpected full manifest: %+v", fullManifest)
	}

	tamperedRecovery := filepath.Join(dir, "tampered-recovery.tar.gz")
	rewritePayload(t, fullArchive, tamperedRecovery, "recovery/0000", []byte("badrecov"))
	if _, err := InspectPackage(tamperedRecovery); err == nil || !strings.Contains(err.Error(), "SHA-256 mismatch") {
		t.Fatalf("tampered recovery entry error = %v", err)
	}
}

func TestPackageRecordsPerComponentSemVerAndBuildMetadata(t *testing.T) {
	dir := t.TempDir()
	first := filepath.Join(dir, "first")
	second := filepath.Join(dir, "second")
	if err := os.WriteFile(first, []byte("first"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(second, []byte("second"), 0755); err != nil {
		t.Fatal(err)
	}
	specPath := filepath.Join(dir, "spec.json")
	specData, err := json.Marshal(PackageSpec{
		Version: "release-label",
		Files: []SpecFile{
			{Source: first, Path: "/oem/first", Mode: 0755, Component: "first", Version: "1.2.3"},
			{Source: second, Path: "/oem/second", Mode: 0755, Component: "second", Version: "2.0.0-rc.1"},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(specPath, specData, 0600); err != nil {
		t.Fatal(err)
	}
	archive := filepath.Join(dir, "versioned.tar.gz")
	if err := CreateProfilePackageWithBuildMetadata(
		specPath, archive, "release-2026", ProfileFull, nil,
		BuildMetadata{GitHash: "abcdef123456", Dirty: true},
	); err != nil {
		t.Fatal(err)
	}
	manifest, err := InspectPackage(archive)
	if err != nil {
		t.Fatal(err)
	}
	if manifest.Version != "release-2026" {
		t.Fatalf("package release version = %q", manifest.Version)
	}
	wantVersions := map[string]string{
		"first":  "1.2.3+gabcdef123456.dirty",
		"second": "2.0.0-rc.1+gabcdef123456.dirty",
	}
	for _, file := range manifest.Files {
		if got, want := file.Version, wantVersions[file.Component]; got != want {
			t.Errorf("component %q version = %q, want %q", file.Component, got, want)
		}
		delete(wantVersions, file.Component)
	}
	if len(wantVersions) != 0 {
		t.Fatalf("package omitted components: %v", wantVersions)
	}
}

func TestUIUpdatePreservesOtherComponentVersionsInInstalledManifest(t *testing.T) {
	dir := t.TempDir()
	root := filepath.Join(dir, "device")
	if err := os.MkdirAll(filepath.Join(root, "oem"), 0755); err != nil {
		t.Fatal(err)
	}

	first := filepath.Join(dir, "first")
	second := filepath.Join(dir, "second")
	secondNew := filepath.Join(dir, "second-new")
	_ = os.WriteFile(first, []byte("first-v1"), 0755)
	_ = os.WriteFile(second, []byte("second-v1"), 0755)
	_ = os.WriteFile(secondNew, []byte("second-v2"), 0755)

	fullSpec := filepath.Join(dir, "full.json")
	fullData, _ := json.Marshal(PackageSpec{
		Version: "v1",
		Files: []SpecFile{
			{Source: first, Path: "/oem/first", Mode: 0755, Component: "first", Profiles: []string{"full"}},
			{Source: second, Path: "/oem/second", Mode: 0755, Component: "second", Profiles: []string{"full", "ui"}},
		},
	})
	_ = os.WriteFile(fullSpec, fullData, 0600)
	fullArchive := filepath.Join(dir, "full.tar.gz")
	if err := CreateProfilePackageWithBuildMetadata(fullSpec, fullArchive, "", ProfileFull, nil, BuildMetadata{}); err != nil {
		t.Fatal(err)
	}
	if err := ApplyPackage(fullArchive, ApplyOptions{Root: root, Restart: func([]string) error { return nil }}); err != nil {
		t.Fatal(err)
	}

	uiSpec := filepath.Join(dir, "ui.json")
	uiData, _ := json.Marshal(PackageSpec{
		Version: "v2",
		Files: []SpecFile{
			{Source: first, Path: "/oem/first", Mode: 0755, Component: "first", Profiles: []string{"full"}},
			{Source: secondNew, Path: "/oem/second", Mode: 0755, Component: "second", Profiles: []string{"full", "ui"}},
		},
	})
	_ = os.WriteFile(uiSpec, uiData, 0600)
	uiArchive := filepath.Join(dir, "ui.tar.gz")
	if err := CreateProfilePackageWithBuildMetadata(uiSpec, uiArchive, "", ProfileUI, nil, BuildMetadata{}); err != nil {
		t.Fatal(err)
	}
	if err := ApplyPackage(uiArchive, ApplyOptions{Root: root, Restart: func([]string) error { return nil }}); err != nil {
		t.Fatal(err)
	}

	installed, err := InstalledManifest(root)
	if err != nil {
		t.Fatal(err)
	}
	if installed.Version != "v2" || len(installed.Files) != 2 {
		t.Fatalf("merged installed manifest = %+v", installed)
	}
	versions := make(map[string]string, len(installed.Files))
	for _, file := range installed.Files {
		versions[file.Component] = file.Version
	}
	if versions["first"] != "v1" || versions["second"] != "v2" {
		t.Fatalf("per-component installed versions = %v", versions)
	}
	if count, err := VerifyInstalled(root, []string{"first", "second"}); err != nil || count != 2 {
		t.Fatalf("verify installed components = %d, err=%v", count, err)
	}
	if err := os.WriteFile(filepath.Join(root, "oem", "first"), []byte("modified"), 0755); err != nil {
		t.Fatal(err)
	}
	if _, err := VerifyInstalled(root, []string{"first"}); err == nil || !strings.Contains(err.Error(), "SHA-256 mismatch") {
		t.Fatalf("modified component verification error = %v", err)
	}
}

func TestReleaseMetadataAndCheckDoesNotDownloadPackage(t *testing.T) {
	dir := t.TempDir()
	source := filepath.Join(dir, "service")
	if err := os.WriteFile(source, []byte("service"), 0755); err != nil {
		t.Fatal(err)
	}
	specPath := filepath.Join(dir, "spec.json")
	specData, _ := json.Marshal(PackageSpec{
		Version: "v2",
		Files:   []SpecFile{{Source: source, Path: "/oem/service", Mode: 0755}},
	})
	if err := os.WriteFile(specPath, specData, 0600); err != nil {
		t.Fatal(err)
	}
	archive := filepath.Join(dir, "mixpad-update.tar.gz")
	if err := CreatePackage(specPath, archive, ""); err != nil {
		t.Fatal(err)
	}
	releaseData, err := os.ReadFile(filepath.Join(dir, "mixpad-update.json"))
	if err != nil {
		t.Fatal(err)
	}
	var releaseJSON map[string]any
	if err := json.Unmarshal(releaseData, &releaseJSON); err != nil {
		t.Fatal(err)
	}
	if _, exists := releaseJSON["signature"]; exists {
		t.Fatal("release descriptor unexpectedly contains a signature")
	}
	if releaseJSON["type"] != ProfileFull {
		t.Fatalf("release descriptor type = %v, want %q", releaseJSON["type"], ProfileFull)
	}

	packageRequests := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/mixpad-update.json":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write(releaseData)
		case "/mixpad-update.tar.gz":
			packageRequests++
			http.ServeFile(w, r, archive)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	release, err := CheckReleaseURL(server.URL + "/mixpad-update.json")
	if err != nil {
		t.Fatal(err)
	}
	if release.Version != "v2" || release.PackageURL != server.URL+"/mixpad-update.tar.gz" {
		t.Fatalf("unexpected release metadata: %+v", release)
	}
	packageSHA256, err := PackageSHA256(archive)
	if err != nil || release.PackageSHA256 != packageSHA256 {
		t.Fatalf("release package SHA-256 = %q, want %q (err=%v)", release.PackageSHA256, packageSHA256, err)
	}
	if packageRequests != 0 {
		t.Fatalf("release check downloaded package %d times", packageRequests)
	}
}

func TestManifestRejectsPathsOutsideManagedRoots(t *testing.T) {
	for _, destination := range []string{"/etc/passwd", "/oem/../etc/passwd", "/userdata//config", "/oem/link\\file"} {
		if err := validateTargetPath(destination); err == nil {
			t.Errorf("validateTargetPath(%q) unexpectedly succeeded", destination)
		}
		if err := validateManifest(Manifest{
			FormatVersion: FormatVersionV2,
			Type:          ProfileFull,
			Version:       "v1",
			Files:         []FileEntry{{Path: installedState, Mode: 0644, SHA256: strings.Repeat("a", 64)}},
		}, true); err == nil {
			t.Fatal("manifest unexpectedly accepts reserved updater state path")
		}
	}
	if err := validateRecoveryPath("/oem/mixpad_updater"); err == nil {
		t.Fatal("validateRecoveryPath unexpectedly accepted path outside /orb_data/recovery/")
	}
}

func rewritePayload(t *testing.T, input, output, targetEntry string, replacement []byte) {
	t.Helper()
	in, err := os.Open(input)
	if err != nil {
		t.Fatal(err)
	}
	gzIn, err := gzip.NewReader(in)
	if err != nil {
		t.Fatal(err)
	}
	tr := tar.NewReader(gzIn)
	out, err := os.Create(output)
	if err != nil {
		t.Fatal(err)
	}
	gzOut := gzip.NewWriter(out)
	tw := tar.NewWriter(gzOut)
	for {
		header, err := tr.Next()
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
		if header.Name == targetEntry {
			data = replacement
		}
		header.Size = int64(len(data))
		if err := tw.WriteHeader(header); err != nil {
			t.Fatal(err)
		}
		if _, err := tw.Write(data); err != nil {
			t.Fatal(err)
		}
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	if err := gzOut.Close(); err != nil {
		t.Fatal(err)
	}
	if err := out.Close(); err != nil {
		t.Fatal(err)
	}
	if err := gzIn.Close(); err != nil {
		t.Fatal(err)
	}
	if err := in.Close(); err != nil {
		t.Fatal(err)
	}
}

func TestCheckReleaseTrustsTheDeviceCABundle(t *testing.T) {
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte(`{"version":"2026.12.1","package_url":"package.tar.gz"}`))
	}))
	defer server.Close()
	bundle := filepath.Join(t.TempDir(), "cacert.pem")
	original := deviceCABundle
	defer func() { deviceCABundle = original }()
	deviceCABundle = bundle

	if _, err := CheckReleaseURL(server.URL + "/release.json"); err == nil {
		t.Fatal("an unknown certificate authority was accepted")
	}

	certificate := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: server.Certificate().Raw})
	if err := os.WriteFile(bundle, certificate, 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := CheckReleaseURL(server.URL + "/release.json"); err != nil {
		t.Fatalf("CheckReleaseURL with the bundle: %v", err)
	}
	file, err := downloadPackage(server.URL + "/package.tar.gz")
	if err != nil {
		t.Fatalf("downloadPackage with the bundle: %v", err)
	}
	_ = os.Remove(file)
}
