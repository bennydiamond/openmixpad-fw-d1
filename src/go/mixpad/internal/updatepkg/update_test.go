package updatepkg

import (
	"archive/tar"
	"compress/gzip"
	"encoding/json"
	"errors"
	"io"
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

func TestPackageApplyAndSignatureRejection(t *testing.T) {
	dir := t.TempDir()
	privatePath := filepath.Join(dir, "private.pem")
	publicPath := filepath.Join(dir, "public.pem")
	if err := GenerateKeys(privatePath, publicPath); err != nil {
		t.Fatal(err)
	}
	source := filepath.Join(dir, "service")
	if err := os.WriteFile(source, []byte("new service"), 0755); err != nil {
		t.Fatal(err)
	}
	specPath := filepath.Join(dir, "spec.json")
	spec := PackageSpec{Version: "test-1", Files: []SpecFile{{Source: source, Path: "/oem/service", Mode: 0755}}}
	specData, _ := json.Marshal(spec)
	if err := os.WriteFile(specPath, specData, 0600); err != nil {
		t.Fatal(err)
	}
	archive := filepath.Join(dir, "update.tar.gz")
	if err := CreatePackage(specPath, privatePath, archive, ""); err != nil {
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
	err := ApplyPackage(archive, ApplyOptions{
		PublicKeyPath: publicPath,
		Root:          targetRoot,
		Restart: func(services []string) error {
			restarted = true
			return nil
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	got, err := os.ReadFile(filepath.Join(targetRoot, "oem", "service"))
	if err != nil || string(got) != "new service" || !restarted {
		t.Fatalf("apply result = %q, err=%v, restarted=%v", got, err, restarted)
	}
	installed, err := InstalledManifest(targetRoot)
	if err != nil || installed.Version != "test-1" {
		t.Fatalf("installed manifest = %+v, err=%v", installed, err)
	}
	checksum, err := FileSHA256(targetRoot, "/oem/service")
	if err != nil || checksum != installed.Files[0].SHA256 {
		t.Fatalf("installed checksum = %q, err=%v", checksum, err)
	}

	tampered := filepath.Join(dir, "tampered.tar.gz")
	rewritePayload(t, archive, tampered, []byte("evil service"))
	err = ApplyPackage(tampered, ApplyOptions{PublicKeyPath: publicPath, Root: targetRoot})
	if err == nil || !strings.Contains(err.Error(), "SHA-256 mismatch") {
		t.Fatalf("tampered package error = %v, want payload hash rejection", err)
	}
	got, err = os.ReadFile(filepath.Join(targetRoot, "oem", "service"))
	if err != nil || string(got) != "new service" {
		t.Fatalf("tampered package changed installed file: %q, %v", got, err)
	}
}

func TestUnsignedPackageIsAcceptedButPayloadHashesAreEnforced(t *testing.T) {
	dir := t.TempDir()
	source := filepath.Join(dir, "service")
	if err := os.WriteFile(source, []byte("service"), 0755); err != nil {
		t.Fatal(err)
	}
	specPath := filepath.Join(dir, "spec.json")
	specData, err := json.Marshal(PackageSpec{
		Version: "unsigned-v1",
		Files:   []SpecFile{{Source: source, Path: "/oem/service", Mode: 0755}},
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(specPath, specData, 0600); err != nil {
		t.Fatal(err)
	}
	archive := filepath.Join(dir, "unsigned.tar.gz")
	if err := CreatePackage(specPath, "", archive, ""); err != nil {
		t.Fatal(err)
	}
	if _, err := InspectPackage(archive, ""); err != nil {
		t.Fatalf("inspect unsigned package: %v", err)
	}

	root := filepath.Join(dir, "device")
	if err := os.MkdirAll(filepath.Join(root, "oem"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := ApplyPackage(archive, ApplyOptions{
		Root:    root,
		Restart: func([]string) error { return nil },
	}); err != nil {
		t.Fatalf("apply unsigned package: %v", err)
	}

	tampered := filepath.Join(dir, "tampered.tar.gz")
	rewritePayload(t, archive, tampered, []byte("corrupted"))
	if err := ApplyPackage(tampered, ApplyOptions{Root: root}); err == nil ||
		!strings.Contains(err.Error(), "SHA-256 mismatch") {
		t.Fatalf("tampered unsigned package error = %v, want payload hash rejection", err)
	}
}

func TestCreateSelectedPackageIncludesOnlyRequestedComponents(t *testing.T) {
	dir := t.TempDir()
	privatePath, publicPath := filepath.Join(dir, "private.pem"), filepath.Join(dir, "public.pem")
	if err := GenerateKeys(privatePath, publicPath); err != nil {
		t.Fatal(err)
	}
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
		Version: "selected-v1",
		Files: []SpecFile{
			{Source: first, Path: "/oem/first", Mode: 0755, Component: "first"},
			{Source: second, Path: "/oem/second", Mode: 0755, Component: "second"},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(specPath, specData, 0600); err != nil {
		t.Fatal(err)
	}
	archive := filepath.Join(dir, "selected.tar.gz")
	if err := CreateSelectedPackage(specPath, privatePath, archive, "", []string{"second"}); err != nil {
		t.Fatal(err)
	}
	manifest, err := InspectPackage(archive, publicPath)
	if err != nil {
		t.Fatal(err)
	}
	if len(manifest.Files) != 1 || manifest.Files[0].Path != "/oem/second" {
		t.Fatalf("selected package files = %+v", manifest.Files)
	}
	if manifest.Files[0].Component != "second" || manifest.Files[0].Version != "selected-v1" {
		t.Fatalf("selected package component metadata = %+v", manifest.Files[0])
	}
	if err := CreateSelectedPackage(specPath, privatePath, filepath.Join(dir, "unknown.tar.gz"), "", []string{"unknown"}); err == nil {
		t.Fatal("unknown component was accepted")
	}
}

func TestPartialInstallPreservesOtherComponentVersions(t *testing.T) {
	dir := t.TempDir()
	privatePath, publicPath := filepath.Join(dir, "private.pem"), filepath.Join(dir, "public.pem")
	if err := GenerateKeys(privatePath, publicPath); err != nil {
		t.Fatal(err)
	}
	root := filepath.Join(dir, "device")
	if err := os.MkdirAll(filepath.Join(root, "oem"), 0755); err != nil {
		t.Fatal(err)
	}
	for _, test := range []struct {
		component string
		version   string
	}{
		{component: "first", version: "v1"},
		{component: "second", version: "v2"},
	} {
		source := filepath.Join(dir, test.component)
		if err := os.WriteFile(source, []byte(test.version), 0755); err != nil {
			t.Fatal(err)
		}
		specPath := filepath.Join(dir, test.component+".json")
		specData, err := json.Marshal(PackageSpec{
			Version: test.version,
			Files: []SpecFile{{
				Source: source, Path: "/oem/" + test.component, Mode: 0755, Component: test.component,
			}},
		})
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(specPath, specData, 0600); err != nil {
			t.Fatal(err)
		}
		archive := filepath.Join(dir, test.component+".tar.gz")
		if err := CreatePackage(specPath, privatePath, archive, ""); err != nil {
			t.Fatal(err)
		}
		if err := ApplyPackage(archive, ApplyOptions{
			PublicKeyPath: publicPath,
			Root:          root,
			Restart:       func([]string) error { return nil },
		}); err != nil {
			t.Fatal(err)
		}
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
	packageSHA256, err := PackageSHA256(filepath.Join(dir, "second.tar.gz"))
	if err != nil || installed.PackageSHA256 != packageSHA256 {
		t.Fatalf("installed package SHA-256 = %q, want %q (err=%v)", installed.PackageSHA256, packageSHA256, err)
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

func TestSignedReleaseMetadataAndCheckDoesNotDownloadPackage(t *testing.T) {
	dir := t.TempDir()
	privatePath, publicPath := filepath.Join(dir, "private.pem"), filepath.Join(dir, "public.pem")
	if err := GenerateKeys(privatePath, publicPath); err != nil {
		t.Fatal(err)
	}
	source := filepath.Join(dir, "service")
	if err := os.WriteFile(source, []byte("service"), 0755); err != nil {
		t.Fatal(err)
	}
	specPath := filepath.Join(dir, "spec.json")
	specData, _ := json.Marshal(PackageSpec{Version: "v2", Files: []SpecFile{{Source: source, Path: "/oem/service", Mode: 0755}}})
	if err := os.WriteFile(specPath, specData, 0600); err != nil {
		t.Fatal(err)
	}
	archive := filepath.Join(dir, "mixpad-update.tar.gz")
	if err := CreatePackage(specPath, privatePath, archive, ""); err != nil {
		t.Fatal(err)
	}
	releaseData, err := os.ReadFile(filepath.Join(dir, "mixpad-update.json"))
	if err != nil {
		t.Fatal(err)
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
	release, err := CheckReleaseURL(server.URL+"/mixpad-update.json", publicPath)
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
	if _, err := CheckReleaseURL(server.URL+"/mixpad-update.json", ""); err == nil ||
		!strings.Contains(err.Error(), "no trusted public key") {
		t.Fatalf("signed release without trusted key error = %v", err)
	}
}

func TestUnsignedReleaseMetadataIsAccepted(t *testing.T) {
	dir := t.TempDir()
	source := filepath.Join(dir, "service")
	if err := os.WriteFile(source, []byte("service"), 0755); err != nil {
		t.Fatal(err)
	}
	specPath := filepath.Join(dir, "spec.json")
	specData, err := json.Marshal(PackageSpec{
		Version: "unsigned-release-v1",
		Files:   []SpecFile{{Source: source, Path: "/oem/service", Mode: 0755}},
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(specPath, specData, 0600); err != nil {
		t.Fatal(err)
	}
	archive := filepath.Join(dir, "mixpad-update.tar.gz")
	if err := CreatePackage(specPath, "", archive, ""); err != nil {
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
		t.Fatal("unsigned release descriptor unexpectedly contains a signature")
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write(releaseData)
	}))
	defer server.Close()
	release, err := CheckReleaseURL(server.URL+"/mixpad-update.json", "")
	if err != nil {
		t.Fatalf("check unsigned release: %v", err)
	}
	if release.Version != "unsigned-release-v1" {
		t.Fatalf("unsigned release version = %q", release.Version)
	}
}

func TestApplyRollsBackWhenRestartFails(t *testing.T) {
	dir := t.TempDir()
	privatePath, publicPath := filepath.Join(dir, "private.pem"), filepath.Join(dir, "public.pem")
	if err := GenerateKeys(privatePath, publicPath); err != nil {
		t.Fatal(err)
	}
	source := filepath.Join(dir, "service")
	_ = os.WriteFile(source, []byte("new"), 0755)
	specPath := filepath.Join(dir, "spec.json")
	specData, _ := json.Marshal(PackageSpec{Version: "v1", Files: []SpecFile{{Source: source, Path: "/oem/service", Mode: 0755}}, Restart: []string{"user"}})
	_ = os.WriteFile(specPath, specData, 0600)
	archive := filepath.Join(dir, "update.tar.gz")
	if err := CreatePackage(specPath, privatePath, archive, ""); err != nil {
		t.Fatal(err)
	}
	root := filepath.Join(dir, "target")
	_ = os.MkdirAll(filepath.Join(root, "oem"), 0755)
	_ = os.WriteFile(filepath.Join(root, "oem", "service"), []byte("old"), 0755)
	err := ApplyPackage(archive, ApplyOptions{
		PublicKeyPath: publicPath,
		Root:          root,
		Restart:       func([]string) error { return os.ErrPermission },
	})
	if err == nil {
		t.Fatal("expected restart error")
	}
	got, readErr := os.ReadFile(filepath.Join(root, "oem", "service"))
	if readErr != nil || string(got) != "old" {
		t.Fatalf("rollback file = %q, err=%v", got, readErr)
	}
	if _, err := InstalledManifest(root); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("rollback left installed version state behind: %v", err)
	}
}

func TestManifestRejectsPathsOutsideManagedRoots(t *testing.T) {
	for _, destination := range []string{"/etc/passwd", "/oem/../etc/passwd", "/userdata//config", "/oem/link\\file"} {
		if err := validateTargetPath(destination); err == nil {
			t.Errorf("validateTargetPath(%q) unexpectedly succeeded", destination)
		}
		if err := validateManifest(Manifest{
			Version: "v1",
			Files:   []FileEntry{{Path: installedState, Mode: 0644, SHA256: strings.Repeat("a", 64)}},
		}); err == nil {
			t.Fatal("manifest unexpectedly accepts reserved updater state path")
		}
	}
}

func rewritePayload(t *testing.T, input, output string, replacement []byte) {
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
		if header.Name == "payload/0000" {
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

func TestGenerateKeysDoesNotOverwriteExistingKey(t *testing.T) {
	dir := t.TempDir()
	privatePath := filepath.Join(dir, "private.pem")
	publicPath := filepath.Join(dir, "public.pem")
	if err := GenerateKeys(privatePath, publicPath); err != nil {
		t.Fatal(err)
	}
	before, err := os.ReadFile(privatePath)
	if err != nil {
		t.Fatal(err)
	}
	if err := GenerateKeys(privatePath, publicPath); err == nil {
		t.Fatal("expected refusing to overwrite keys")
	}
	after, err := os.ReadFile(privatePath)
	if err != nil || string(before) != string(after) {
		t.Fatal("existing private key was changed")
	}
}

func TestSignedPackageStillRequiresMatchingKey(t *testing.T) {
	dir := t.TempDir()
	privatePath, publicPath := filepath.Join(dir, "private.pem"), filepath.Join(dir, "public.pem")
	if err := GenerateKeys(privatePath, publicPath); err != nil {
		t.Fatal(err)
	}
	source := filepath.Join(dir, "service")
	if err := os.WriteFile(source, []byte("service"), 0755); err != nil {
		t.Fatal(err)
	}
	specPath := filepath.Join(dir, "spec.json")
	specData, _ := json.Marshal(PackageSpec{Version: "v1", Files: []SpecFile{{Source: source, Path: "/oem/service", Mode: 0755}}})
	if err := os.WriteFile(specPath, specData, 0600); err != nil {
		t.Fatal(err)
	}
	archive := filepath.Join(dir, "update.tar.gz")
	if err := CreatePackage(specPath, privatePath, archive, ""); err != nil {
		t.Fatal(err)
	}
	wrongPublicPath := filepath.Join(dir, "wrong-public.pem")
	if err := GenerateKeys(filepath.Join(dir, "wrong-private.pem"), wrongPublicPath); err != nil {
		t.Fatal(err)
	}
	err := ApplyPackage(archive, ApplyOptions{PublicKeyPath: wrongPublicPath, Root: filepath.Join(dir, "target")})
	if err == nil || !strings.Contains(err.Error(), "signature is invalid") {
		t.Fatalf("signature error = %v, want invalid signature", err)
	}
}
