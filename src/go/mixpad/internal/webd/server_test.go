package webd

import (
	"bufio"
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"io/fs"
	"log"
	"mime/multipart"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"mixpad/internal/media"
	"mixpad/internal/updatepkg"
)

type nopMediaBackend struct{}

func (nopMediaBackend) SetVolumePct(int) error { return nil }
func (nopMediaBackend) StartStream(ctx context.Context, _ string) (func() error, func(bool) error, func(), error) {
	return func() error { <-ctx.Done(); return ctx.Err() }, func(bool) error { return nil }, func() {}, nil
}

func newTestServer(t *testing.T, o Options) *Server {
	t.Helper()
	if o.MediaBackend == nil {
		o.MediaBackend = nopMediaBackend{}
	}
	if o.MediaStatePath == "" {
		o.MediaStatePath = filepath.Join(t.TempDir(), "media.json")
	}
	if o.Log == nil {
		o.Log = log.New(io.Discard, "", 0)
	}
	if o.UpdateRoot == "" {
		o.UpdateRoot = "/"
	}
	subFS, err := fs.Sub(embeddedStatic, "static")
	if err != nil {
		t.Fatal(err)
	}
	var indexETag string
	if b, err := fs.ReadFile(subFS, "index.html"); err == nil {
		sum := sha256.Sum256(b)
		indexETag = `"` + hex.EncodeToString(sum[:8]) + `"`
	}
	if o.Device == nil {
		o.Device = newMockDevice()
	}
	s := &Server{
		o:         o,
		dev:       o.Device,
		mux:       http.NewServeMux(),
		staticFS:  subFS,
		indexETag: indexETag,
		clients:   make(map[chan sseEvent]struct{}),
		startedAt: time.Now(),
	}
	s.media = media.New(media.Options{
		StatePath: o.MediaStatePath,
		Backend:   o.MediaBackend,
		OnChange:  func(st media.Status) { s.broadcast("media", st) },
	})
	s.registerRoutes()
	s.handler = s.buildMiddlewareChain(s.mux)
	return s
}

func waitForUpdateComplete(t *testing.T, s *Server) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		req := httptest.NewRequest(http.MethodGet, "/api/update/status", nil)
		rr := httptest.NewRecorder()
		s.Handler().ServeHTTP(rr, req)
		if rr.Code != http.StatusOK {
			t.Fatalf("status endpoint failed: %d %s", rr.Code, rr.Body.String())
		}
		var st map[string]any
		if err := json.Unmarshal(rr.Body.Bytes(), &st); err != nil {
			t.Fatal(err)
		}
		switch st["phase"] {
		case "complete":
			return
		case "failed":
			t.Fatalf("async update failed: %v", st)
		}
		time.Sleep(15 * time.Millisecond)
	}
	t.Fatal("timed out waiting for update completion")
}

func TestUpdateUploadInstallAndComponentChecksums(t *testing.T) {
	dir := t.TempDir()
	source := filepath.Join(dir, "mixpad_webd")
	webDaemon := "#!/bin/sh\nif [ \"$1\" = \"--version\" ]; then echo 0.1.0+g123456789abc; exit 0; fi\nexit 0\n"
	if err := os.WriteFile(source, []byte(webDaemon), 0755); err != nil {
		t.Fatal(err)
	}
	scriptSource := filepath.Join(dir, "wifi_failover.sh")
	failoverScript := "#!/bin/sh\necho 'Usage: /oem/wifi_failover.sh {ap|sta}' >&2\nexit 1\n"
	if err := os.WriteFile(scriptSource, []byte(failoverScript), 0755); err != nil {
		t.Fatal(err)
	}
	specPath := filepath.Join(dir, "spec.json")
	specData, _ := json.Marshal(updatepkg.PackageSpec{
		Version: "web-test-v1",
		Files: []updatepkg.SpecFile{
			{Source: source, Path: "/oem/mixpad_webd", Mode: 0755},
			{Source: scriptSource, Path: "/oem/wifi_failover.sh", Mode: 0755},
		},
	})
	if err := os.WriteFile(specPath, specData, 0600); err != nil {
		t.Fatal(err)
	}
	archive := filepath.Join(dir, "update.tar.gz")
	if err := updatepkg.CreatePackage(specPath, archive, ""); err != nil {
		t.Fatal(err)
	}
	root := filepath.Join(dir, "device")
	if err := os.MkdirAll(filepath.Join(root, "oem"), 0755); err != nil {
		t.Fatal(err)
	}
	s := newTestServer(t, Options{UpdateRoot: root})
	defer s.Close()

	var body bytes.Buffer
	writer := multipart.NewWriter(&body)
	part, err := writer.CreateFormFile("package", filepath.Base(archive))
	if err != nil {
		t.Fatal(err)
	}
	packageData, err := os.ReadFile(archive)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := part.Write(packageData); err != nil {
		t.Fatal(err)
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest(http.MethodPost, "/api/update/upload", &body)
	req.Header.Set("Content-Type", writer.FormDataContentType())
	rr := httptest.NewRecorder()
	s.Handler().ServeHTTP(rr, req)
	if rr.Code != http.StatusOK {
		t.Fatalf("upload failed: %d %s", rr.Code, rr.Body.String())
	}
	var uploadResult map[string]any
	if err := json.Unmarshal(rr.Body.Bytes(), &uploadResult); err != nil {
		t.Fatal(err)
	}
	if uploadResult["version"] != "web-test-v1" || uploadResult["available"] != true {
		t.Fatalf("unexpected upload result: %v", uploadResult)
	}

	installReq := httptest.NewRequest(http.MethodPost, "/api/update/install", strings.NewReader(`{"source":"upload"}`))
	installReq.Header.Set("Content-Type", "application/json")
	installRR := httptest.NewRecorder()
	s.Handler().ServeHTTP(installRR, installReq)
	if installRR.Code != http.StatusAccepted {
		t.Fatalf("install failed: got %d want %d: %s", installRR.Code, http.StatusAccepted, installRR.Body.String())
	}
	waitForUpdateComplete(t, s)
	installed, err := os.ReadFile(filepath.Join(root, "oem", "mixpad_webd"))
	if err != nil || string(installed) != webDaemon {
		t.Fatalf("installed file = %q, err=%v", installed, err)
	}

	componentsReq := httptest.NewRequest(http.MethodGet, "/api/update/components", nil)
	componentsRR := httptest.NewRecorder()
	s.Handler().ServeHTTP(componentsRR, componentsReq)
	if componentsRR.Code != http.StatusOK {
		t.Fatalf("components endpoint failed: %d %s", componentsRR.Code, componentsRR.Body.String())
	}
	var componentsResponse struct {
		Version    string            `json:"version"`
		Components []updateComponent `json:"components"`
	}
	if err := json.Unmarshal(componentsRR.Body.Bytes(), &componentsResponse); err != nil {
		t.Fatal(err)
	}
	if componentsResponse.Version != "web-test-v1" {
		t.Fatalf("component package version = %q", componentsResponse.Version)
	}
	found := false
	foundScript := false
	for _, component := range componentsResponse.Components {
		if component.Path == "/oem/mixpad_webd" {
			found = true
			if component.Status != "verified" || component.SHA256 == "" || component.PackageSHA256 != component.SHA256 ||
				component.Version != "0.1.0+g123456789abc" || component.PackageVersion != "web-test-v1" ||
				component.VersionSource != "component" {
				t.Fatalf("unexpected component checksum entry: %+v", component)
			}
		}
		if component.Path == "/oem/wifi_failover.sh" {
			foundScript = true
			if component.Status != "verified" || component.Version != "web-test-v1" ||
				component.VersionSource != "package" || component.VersionError != "" {
				t.Fatalf("unexpected script component entry: %+v", component)
			}
		}
	}
	if !found {
		t.Fatal("web daemon missing from component inventory")
	}
	if !foundScript {
		t.Fatal("shell script component missing from component inventory")
	}
	expectedComponents := []string{
		"/oem/mixpad_dimmer", "/oem/mixpad_thermald", "/oem/mixpad_uid",
		"/oem/mixpad_ble_improv", "/oem/mixpad_btn_daemon", "/oem/mixpad_portal", "/oem/mixpad_drm_view",
		"/userdata/flutter_gui/bundle/lib/libapp.so",
	}
	inventory := make(map[string]bool, len(componentsResponse.Components))
	for _, component := range componentsResponse.Components {
		inventory[component.Path] = true
	}
	for _, componentPath := range expectedComponents {
		if !inventory[componentPath] {
			t.Errorf("component %q missing from inventory", componentPath)
		}
	}

	statusReq := httptest.NewRequest(http.MethodGet, "/api/update/status", nil)
	statusRR := httptest.NewRecorder()
	s.Handler().ServeHTTP(statusRR, statusReq)
	var status map[string]any
	if err := json.Unmarshal(statusRR.Body.Bytes(), &status); err != nil {
		t.Fatal(err)
	}
	if status["current_version"] != "web-test-v1" || status["current_version_known"] != true {
		t.Fatalf("unexpected update status: %v", status)
	}
}

func TestUpdateURLCheckThenExplicitInstall(t *testing.T) {
	dir := t.TempDir()
	root := filepath.Join(dir, "device")
	if err := os.MkdirAll(filepath.Join(root, "oem"), 0755); err != nil {
		t.Fatal(err)
	}
	oldSource := filepath.Join(dir, "old-mixpad_webd")
	if err := os.WriteFile(oldSource, []byte("previous web daemon"), 0755); err != nil {
		t.Fatal(err)
	}
	oldSpecPath := filepath.Join(dir, "old-spec.json")
	oldSpecData, _ := json.Marshal(updatepkg.PackageSpec{
		Version: "web-test-v2",
		Files:   []updatepkg.SpecFile{{Source: oldSource, Path: "/oem/mixpad_webd", Mode: 0755, Component: "mixpad_webd"}},
	})
	if err := os.WriteFile(oldSpecPath, oldSpecData, 0600); err != nil {
		t.Fatal(err)
	}
	oldArchive := filepath.Join(dir, "previous.tar.gz")
	if err := updatepkg.CreatePackage(oldSpecPath, oldArchive, ""); err != nil {
		t.Fatal(err)
	}
	if err := updatepkg.ApplyPackage(oldArchive, updatepkg.ApplyOptions{
		Root:    root,
		Restart: func([]string) error { return nil },
	}); err != nil {
		t.Fatal(err)
	}
	source := filepath.Join(dir, "mixpad_webd")
	if err := os.WriteFile(source, []byte("remote web daemon"), 0755); err != nil {
		t.Fatal(err)
	}
	specPath := filepath.Join(dir, "spec.json")
	specData, _ := json.Marshal(updatepkg.PackageSpec{
		Version: "web-test-v2",
		Files:   []updatepkg.SpecFile{{Source: source, Path: "/oem/mixpad_webd", Mode: 0755, Component: "mixpad_webd"}},
	})
	if err := os.WriteFile(specPath, specData, 0600); err != nil {
		t.Fatal(err)
	}
	archive := filepath.Join(dir, "mixpad-update.tar.gz")
	if err := updatepkg.CreatePackage(specPath, archive, ""); err != nil {
		t.Fatal(err)
	}
	releaseData, err := os.ReadFile(filepath.Join(dir, "mixpad-update.json"))
	if err != nil {
		t.Fatal(err)
	}
	packageRequests := 0
	releaseServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/mixpad-update.json":
			_, _ = w.Write(releaseData)
		case "/mixpad-update.tar.gz":
			packageRequests++
			http.ServeFile(w, r, archive)
		default:
			http.NotFound(w, r)
		}
	}))
	defer releaseServer.Close()

	s := newTestServer(t, Options{UpdateRoot: root})
	defer s.Close()

	checkReq := httptest.NewRequest(http.MethodPost, "/api/update/check",
		strings.NewReader(`{"url":"`+releaseServer.URL+`/mixpad-update.json"}`))
	checkReq.Header.Set("Content-Type", "application/json")
	checkRR := httptest.NewRecorder()
	s.Handler().ServeHTTP(checkRR, checkReq)
	if checkRR.Code != http.StatusOK {
		t.Fatalf("update check failed: %d %s", checkRR.Code, checkRR.Body.String())
	}
	if packageRequests != 0 {
		t.Fatalf("checking update downloaded package %d times", packageRequests)
	}
	var checkResult map[string]any
	if err := json.Unmarshal(checkRR.Body.Bytes(), &checkResult); err != nil {
		t.Fatal(err)
	}
	if checkResult["available"] != true || checkResult["version"] != "web-test-v2" {
		t.Fatalf("unexpected check result: %v", checkResult)
	}

	installReq := httptest.NewRequest(http.MethodPost, "/api/update/install", strings.NewReader(`{"source":"url"}`))
	installReq.Header.Set("Content-Type", "application/json")
	installRR := httptest.NewRecorder()
	s.Handler().ServeHTTP(installRR, installReq)
	if installRR.Code != http.StatusAccepted {
		t.Fatalf("URL install failed: got %d want %d: %s", installRR.Code, http.StatusAccepted, installRR.Body.String())
	}
	waitForUpdateComplete(t, s)
	if packageRequests != 1 {
		t.Fatalf("explicit install downloaded package %d times, want 1", packageRequests)
	}
	installed, err := os.ReadFile(filepath.Join(root, "oem", "mixpad_webd"))
	if err != nil || string(installed) != "remote web daemon" {
		t.Fatalf("installed URL package file = %q, err=%v", installed, err)
	}
}

func TestHealthEndpointAndDetachedUpdaterHandoff(t *testing.T) {
	dir := t.TempDir()
	root := filepath.Join(dir, "device")
	_ = os.MkdirAll(filepath.Join(root, "tmp"), 0755)
	_ = os.MkdirAll(filepath.Join(root, "oem"), 0755)

	source := filepath.Join(dir, "app")
	if err := os.WriteFile(source, []byte("hello"), 0755); err != nil {
		t.Fatal(err)
	}
	specPath := filepath.Join(dir, "spec.json")
	specData, _ := json.Marshal(updatepkg.PackageSpec{
		Version: "handoff-v1",
		Files:   []updatepkg.SpecFile{{Source: source, Path: "/oem/app", Mode: 0755}},
	})
	if err := os.WriteFile(specPath, specData, 0600); err != nil {
		t.Fatal(err)
	}
	archive := filepath.Join(dir, "pkg.tar.gz")
	if err := updatepkg.CreatePackage(specPath, archive, ""); err != nil {
		t.Fatal(err)
	}

	argsRecord := filepath.Join(dir, "updater-args.txt")
	mockUpdater := filepath.Join(dir, "mock_updater")
	script := "#!/bin/sh\nprintf '%s\n' \"$*\" > '" + argsRecord + "'\n" +
		"echo '{\"phase\":\"complete\",\"progress\":100,\"step\":\"done\",\"version\":\"handoff-v1\"}' > '" +
		filepath.Join(root, "tmp", "mixpad_update_status.json") + "'\n"
	if err := os.WriteFile(mockUpdater, []byte(script), 0755); err != nil {
		t.Fatal(err)
	}

	s := newTestServer(t, Options{
		UpdateRoot:    root,
		UpdaterBinary: mockUpdater,
		BasicAuth:     "admin:secret",
	})
	defer s.Close()

	// Both /healthz and /api/health bypass BasicAuth and return 200.
	for _, p := range []string{"/healthz", "/api/health"} {
		hr := httptest.NewRecorder()
		s.Handler().ServeHTTP(hr, httptest.NewRequest(http.MethodGet, p, nil))
		if hr.Code != http.StatusOK {
			t.Fatalf("%s returned %d, want 200", p, hr.Code)
		}
	}

	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	part, err := mw.CreateFormFile("package", "pkg.tar.gz")
	if err != nil {
		t.Fatal(err)
	}
	pkgBytes, err := os.ReadFile(archive)
	if err != nil {
		t.Fatal(err)
	}
	_, _ = part.Write(pkgBytes)
	_ = mw.Close()

	upReq := httptest.NewRequest(http.MethodPost, "/api/update/upload", &body)
	upReq.Header.Set("Content-Type", mw.FormDataContentType())
	upReq.SetBasicAuth("admin", "secret")
	upRR := httptest.NewRecorder()
	s.Handler().ServeHTTP(upRR, upReq)
	if upRR.Code != http.StatusOK {
		t.Fatalf("upload failed: %d %s", upRR.Code, upRR.Body.String())
	}

	instReq := httptest.NewRequest(http.MethodPost, "/api/update/install", strings.NewReader(`{"source":"upload"}`))
	instReq.Header.Set("Content-Type", "application/json")
	instReq.SetBasicAuth("admin", "secret")
	instRR := httptest.NewRecorder()
	s.Handler().ServeHTTP(instRR, instReq)
	if instRR.Code != http.StatusAccepted {
		t.Fatalf("install returned %d, want 202: %s", instRR.Code, instRR.Body.String())
	}

	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if raw, readErr := os.ReadFile(argsRecord); readErr == nil {
			got := string(raw)
			if !strings.Contains(got, "apply --package ") || !strings.Contains(got, "update.tar.gz") {
				t.Fatalf("unexpected updater args: %q", got)
			}
			break
		}
		time.Sleep(15 * time.Millisecond)
	}
	if _, err := os.Stat(argsRecord); err != nil {
		t.Fatalf("mock updater was not invoked: %v", err)
	}
}

func TestParseSyslogLine(t *testing.T) {
	line := "Nov  8 14:14:25 mixpad-d1 daemon.notice mixpad_configd[6405]: on system bus as org.mixpad.Config"
	e := parseSyslogLine(line)
	if e.Timestamp != "Nov  8 14:14:25" {
		t.Fatalf("unexpected timestamp: %q", e.Timestamp)
	}
	if e.Hostname != "mixpad-d1" {
		t.Fatalf("unexpected hostname: %q", e.Hostname)
	}
	if e.Facility != "daemon" || e.Severity != "notice" {
		t.Fatalf("unexpected facility.severity: %s.%s", e.Facility, e.Severity)
	}
	if e.Tag != "mixpad_configd" || e.PID != "6405" {
		t.Fatalf("unexpected tag/pid: %q[%q]", e.Tag, e.PID)
	}
	if e.Message != "on system bus as org.mixpad.Config" {
		t.Fatalf("unexpected message: %q", e.Message)
	}
}

func TestReadLastLogEntries(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "messages")
	content := "Nov  8 14:14:25 mixpad-d1 daemon.info mixpad_dimmerd[6438]: loaded config from org.mixpad.Config\n" +
		"Nov  8 14:14:26 mixpad-d1 daemon.notice mixpad_buttond[6497]: on system bus as org.mixpad.Button\n"
	if err := os.WriteFile(p, []byte(content), 0644); err != nil {
		t.Fatal(err)
	}

	entries := readLastLogEntries(p, 10)
	if len(entries) != 2 {
		t.Fatalf("expected 2 entries, got %d", len(entries))
	}
	if entries[0].Tag != "mixpad_buttond" || entries[0].Severity != "notice" {
		t.Fatalf("unexpected first entry: %+v", entries[0])
	}
	if entries[1].Tag != "mixpad_dimmerd" || entries[1].Severity != "info" {
		t.Fatalf("unexpected second entry: %+v", entries[1])
	}
}

func TestGzipAndETagAndDiskWebRoot(t *testing.T) {
	webRoot := t.TempDir()
	s := newTestServer(t, Options{WebRoot: webRoot})

	// 1. Embedded index.html with gzip + ETag
	req := httptest.NewRequest(http.MethodGet, "/", nil)
	req.Header.Set("Accept-Encoding", "gzip")
	rr := httptest.NewRecorder()
	s.Handler().ServeHTTP(rr, req)

	if rr.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d", rr.Code)
	}
	if rr.Header().Get("Content-Encoding") != "gzip" {
		t.Fatalf("expected gzip Content-Encoding, got %q", rr.Header().Get("Content-Encoding"))
	}
	if rr.Header().Get("X-Content-Type-Options") != "nosniff" {
		t.Fatalf("missing security header")
	}
	etag := rr.Header().Get("ETag")
	if etag == "" {
		t.Fatalf("expected ETag header")
	}
	zr, err := gzip.NewReader(rr.Body)
	if err != nil {
		t.Fatal(err)
	}
	body, err := io.ReadAll(zr)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(body), "MixPad D1") {
		t.Fatalf("unexpected index body")
	}
	if !strings.Contains(string(body), `id="tab-update"`) || !strings.Contains(string(body), `onclick="switchTab('update')">Software Update</button>`) {
		t.Fatal("software update page or its tab button is missing")
	}
	// The header's update pill starts hidden: the page shows it only for a newer release. There is no time pill.
	if !strings.Contains(string(body), `id="pillUpdate" style="display:none;`) {
		t.Fatal("the header's update pill is missing or shown by default")
	}
	if strings.Contains(string(body), `id="pillTime"`) {
		t.Fatal(`the header still has id="pillTime"`)
	}

	// 2. Conditional 304 Not Modified via ETag
	req304 := httptest.NewRequest(http.MethodGet, "/", nil)
	req304.Header.Set("If-None-Match", etag)
	rr304 := httptest.NewRecorder()
	s.Handler().ServeHTTP(rr304, req304)
	if rr304.Code != http.StatusNotModified {
		t.Fatalf("expected 304 Not Modified, got %d", rr304.Code)
	}

	// 3. Disk override in WebRoot takes precedence over embedded asset
	customFile := filepath.Join(webRoot, "custom.txt")
	if err := os.WriteFile(customFile, []byte("hello from /oem/www"), 0644); err != nil {
		t.Fatal(err)
	}
	reqCustom := httptest.NewRequest(http.MethodGet, "/custom.txt", nil)
	rrCustom := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrCustom, reqCustom)
	if rrCustom.Code != http.StatusOK || !strings.Contains(rrCustom.Body.String(), "hello from /oem/www") {
		t.Fatalf("expected disk override content, got %d %q", rrCustom.Code, rrCustom.Body.String())
	}
}

func TestBasicAuthAndHealthz(t *testing.T) {
	s := newTestServer(t, Options{BasicAuth: "admin:secret123"})

	// /healthz bypasses auth for probe checks
	reqH := httptest.NewRequest(http.MethodGet, "/healthz", nil)
	rrH := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrH, reqH)
	if rrH.Code != http.StatusOK {
		t.Fatalf("expected /healthz 200 without auth, got %d", rrH.Code)
	}

	// / without auth -> 401
	reqUnauth := httptest.NewRequest(http.MethodGet, "/", nil)
	rrUnauth := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrUnauth, reqUnauth)
	if rrUnauth.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401, got %d", rrUnauth.Code)
	}

	// / with valid Basic Auth -> 200
	reqAuth := httptest.NewRequest(http.MethodGet, "/", nil)
	reqAuth.SetBasicAuth("admin", "secret123")
	rrAuth := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrAuth, reqAuth)
	if rrAuth.Code != http.StatusOK {
		t.Fatalf("expected 200 with auth, got %d", rrAuth.Code)
	}
}

func TestWebSocketAndRESTInfoSensors(t *testing.T) {
	s := newTestServer(t, Options{})
	ts := httptest.NewServer(s.Handler())
	defer ts.Close()

	// 1. GET /api/info
	resInfo, err := http.Get(ts.URL + "/api/info")
	if err != nil {
		t.Fatal(err)
	}
	defer resInfo.Body.Close()
	if resInfo.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 on /api/info, got %d", resInfo.StatusCode)
	}
	var info map[string]any
	if err := json.NewDecoder(resInfo.Body).Decode(&info); err != nil {
		t.Fatal(err)
	}
	if info["model"] != "MixPad D1" {
		t.Fatalf("unexpected model: %v", info["model"])
	}

	// 2. GET /api/sensors
	resSens, err := http.Get(ts.URL + "/api/sensors")
	if err != nil {
		t.Fatal(err)
	}
	defer resSens.Body.Close()
	if resSens.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 on /api/sensors, got %d", resSens.StatusCode)
	}
	var sensMap map[string]any
	if err := json.NewDecoder(resSens.Body).Decode(&sensMap); err != nil {
		t.Fatalf("failed to decode sensors JSON: %v", err)
	}
	if _, ok := sensMap["mic_hardware_muted"]; !ok {
		t.Fatalf("expected mic_hardware_muted in /api/sensors response")
	}
	if _, ok := sensMap["dimmer"]; !ok {
		t.Fatalf("expected dimmer in /api/sensors response")
	}
	dispMap, ok := sensMap["display"].(map[string]any)
	if !ok {
		t.Fatalf("expected display object in /api/sensors response")
	}
	if _, ok := dispMap["asleep"]; !ok {
		t.Fatalf("expected asleep in /api/sensors.display response")
	}

	// 2b. GET /api/button
	resBtn, err := http.Get(ts.URL + "/api/button")
	if err != nil {
		t.Fatal(err)
	}
	defer resBtn.Body.Close()
	if resBtn.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 on /api/button, got %d", resBtn.StatusCode)
	}
	var btnMap map[string]any
	if err := json.NewDecoder(resBtn.Body).Decode(&btnMap); err != nil {
		t.Fatalf("failed to decode button JSON: %v", err)
	}
	if _, ok := btnMap["mic_hardware_muted"]; !ok {
		t.Fatalf("expected mic_hardware_muted in /api/button response")
	}

	// 3. Connect to /api/ws over raw TCP and test RFC 6455 upgrade + RPC command
	conn := ts.Listener.Addr().String()
	wsNet, err := net.Dial("tcp", conn)
	if err != nil {
		t.Fatal(err)
	}
	defer wsNet.Close()

	handshake := "GET /api/ws HTTP/1.1\r\n" +
		"Host: " + conn + "\r\n" +
		"Upgrade: websocket\r\n" +
		"Connection: Upgrade\r\n" +
		"Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n" +
		"Sec-WebSocket-Version: 13\r\n\r\n"
	if _, err := wsNet.Write([]byte(handshake)); err != nil {
		t.Fatal(err)
	}

	brw := bufio.NewReadWriter(bufio.NewReader(wsNet), bufio.NewWriter(wsNet))
	resp, err := http.ReadResponse(brw.Reader, nil)
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != http.StatusSwitchingProtocols {
		t.Fatalf("expected 101 Switching Protocols, got %d", resp.StatusCode)
	}

	clientWS := &wsConn{conn: wsNet, rw: brw}
	// First frame from server is the initial state snapshot
	_, initFrame, err := clientWS.readMessage()
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(initFrame), `"type":"state"`) {
		t.Fatalf("expected initial state frame, got %s", string(initFrame))
	}

	// Send an unmasked/masked ping RPC command
	if err := clientWS.writeJSON(map[string]any{"id": 42, "cmd": "ping"}); err != nil {
		t.Fatal(err)
	}
	_, replyFrame, err := clientWS.readMessage()
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(replyFrame), `"id":42`) || !strings.Contains(string(replyFrame), `"pong"`) {
		t.Fatalf("unexpected RPC reply frame: %s", string(replyFrame))
	}
}

func TestEnergyAndDisplayAndStorageMetrics(t *testing.T) {
	// 1. Test normalizePowerMeter with energy
	energy := map[string]any{
		"EnergyTodayKwh":     0.125,
		"EnergyYesterdayKwh": 0.350,
		"EnergyTotalKwh":     12.450,
		"EnergyTodayWh":      125.0,
	}
	dim := map[string]any{
		"VoltageRms":  uint32(120),
		"PowerWatts":  float64(60),
		"RelayClosed": true,
	}
	pm := normalizePowerMeter(dim, energy)
	if pm["energy_today_kwh"] != 0.125 {
		t.Fatalf("expected 0.125 today kWh, got %v", pm["energy_today_kwh"])
	}
	if pm["energy_total_kwh"] != 12.450 {
		t.Fatalf("expected 12.450 total kWh, got %v", pm["energy_total_kwh"])
	}
	if pm["power_factor"] != 1.0 {
		t.Fatalf("expected 1.0 PF, got %v", pm["power_factor"])
	}

	// 2. Test collectDisplayHardware fields
	dh := collectDisplayHardware()
	if _, ok := dh["brightness_pct"]; !ok {
		t.Fatalf("expected brightness_pct in display hardware")
	}
	if _, ok := dh["brightness"]; !ok {
		t.Fatalf("expected brightness in display hardware")
	}
	if _, ok := dh["state"]; !ok {
		t.Fatalf("expected state in display hardware")
	}
	if _, ok := dh["brightness_255"]; ok {
		t.Fatalf("display.brightness_255 should be removed")
	}
	if _, ok := dh["bl_power"]; ok {
		t.Fatalf("display.bl_power should be removed")
	}
	if _, ok := dh["backlight_blanked"]; ok {
		t.Fatalf("display.backlight_blanked should be removed")
	}
	if _, ok := dh["powered"]; ok {
		t.Fatalf("display.powered should be removed")
	}

	// 3. Test collectStorageMetrics
	summary, mounts := collectStorageMetrics()
	if summary == nil || mounts == nil {
		t.Fatalf("unexpected nil storage return")
	}
}

func TestWiFiEndpoints(t *testing.T) {
	s := newTestServer(t, Options{})
	defer s.Close()

	// 1. GET /api/wifi/status
	req := httptest.NewRequest(http.MethodGet, "/api/wifi/status", nil)
	rr := httptest.NewRecorder()
	s.Handler().ServeHTTP(rr, req)
	if rr.Code != http.StatusOK {
		t.Fatalf("GET /api/wifi/status failed: status %d", rr.Code)
	}
	var status map[string]any
	if err := json.Unmarshal(rr.Body.Bytes(), &status); err != nil {
		t.Fatalf("failed to decode wifi status: %v", err)
	}
	if status["connected"] != true || status["ssid"] != "MockWiFi" {
		t.Fatalf("unexpected status values: %v", status)
	}

	// 2. GET /api/wifi/scan
	reqScan := httptest.NewRequest(http.MethodGet, "/api/wifi/scan?refresh=1", nil)
	rrScan := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrScan, reqScan)
	if rrScan.Code != http.StatusOK {
		t.Fatalf("GET /api/wifi/scan failed: status %d", rrScan.Code)
	}
	var nets []map[string]any
	if err := json.Unmarshal(rrScan.Body.Bytes(), &nets); err != nil {
		t.Fatalf("failed to decode scan results: %v", err)
	}
	if len(nets) != 2 || nets[0]["ssid"] != "MockWiFi" {
		t.Fatalf("unexpected scan results: %v", nets)
	}

	// 3. POST /api/wifi/connect empty SSID -> 400
	reqConnErr := httptest.NewRequest(http.MethodPost, "/api/wifi/connect", strings.NewReader(`{"ssid":"","password":"123"}`))
	reqConnErr.Header.Set("Content-Type", "application/json")
	rrConnErr := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrConnErr, reqConnErr)
	if rrConnErr.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 on empty ssid, got %d", rrConnErr.Code)
	}

	// 4. POST /api/wifi/connect valid SSID -> 200
	reqConnOk := httptest.NewRequest(http.MethodPost, "/api/wifi/connect", strings.NewReader(`{"ssid":"MyNewNetwork","password":"secretpassword"}`))
	reqConnOk.Header.Set("Content-Type", "application/json")
	rrConnOk := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrConnOk, reqConnOk)
	if rrConnOk.Code != http.StatusOK {
		t.Fatalf("expected 200 on valid ssid, got %d", rrConnOk.Code)
	}
}

func TestScreenShotEndpoint(t *testing.T) {
	s := newTestServer(t, Options{})

	// 1. GET /api/screen returns 200 and image/png
	req := httptest.NewRequest(http.MethodGet, "/api/screen", nil)
	rr := httptest.NewRecorder()
	s.Handler().ServeHTTP(rr, req)
	if rr.Code != http.StatusOK {
		t.Fatalf("GET /api/screen failed: status %d", rr.Code)
	}
	if ct := rr.Header().Get("Content-Type"); ct != "image/png" {
		t.Fatalf("expected Content-Type image/png, got %q", ct)
	}
	if rr.Body.Len() == 0 {
		t.Fatalf("expected non-empty image body")
	}

	// 2. GET /api/screen/shot returns 200 and image/png
	reqShot := httptest.NewRequest(http.MethodGet, "/api/screen/shot", nil)
	rrShot := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrShot, reqShot)
	if rrShot.Code != http.StatusOK {
		t.Fatalf("GET /api/screen/shot failed: status %d", rrShot.Code)
	}
	if ct := rrShot.Header().Get("Content-Type"); ct != "image/png" {
		t.Fatalf("expected Content-Type image/png, got %q", ct)
	}
}

func TestScreenCommandAndClickEndpoints(t *testing.T) {
	s := newTestServer(t, Options{})

	// 1. POST /api/screen navigation command
	reqNav := httptest.NewRequest(http.MethodPost, "/api/screen", strings.NewReader(`{"command":"settings"}`))
	reqNav.Header.Set("Content-Type", "application/json")
	rrNav := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrNav, reqNav)
	if rrNav.Code != http.StatusOK {
		t.Fatalf("POST /api/screen settings failed: %d: %s", rrNav.Code, rrNav.Body.String())
	}

	// 2. POST /api/screen click coordinate
	reqClick := httptest.NewRequest(http.MethodPost, "/api/screen", strings.NewReader(`{"command":"click","x":85,"y":160}`))
	reqClick.Header.Set("Content-Type", "application/json")
	rrClick := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrClick, reqClick)
	if rrClick.Code != http.StatusOK {
		t.Fatalf("POST /api/screen click failed: %d: %s", rrClick.Code, rrClick.Body.String())
	}
}

func TestSystemRebootEndpoint(t *testing.T) {
	mock := newMockDevice()
	s := newTestServer(t, Options{Device: mock})

	reqGet := httptest.NewRequest(http.MethodGet, "/api/system/reboot", nil)
	rrGet := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrGet, reqGet)
	if rrGet.Code != http.StatusMethodNotAllowed {
		t.Fatalf("GET /api/system/reboot = %d want %d", rrGet.Code, http.StatusMethodNotAllowed)
	}

	reqPost := httptest.NewRequest(http.MethodPost, "/api/system/reboot", strings.NewReader(`{}`))
	reqPost.Header.Set("Content-Type", "application/json")
	rrPost := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrPost, reqPost)
	if rrPost.Code != http.StatusOK {
		t.Fatalf("POST /api/system/reboot = %d want %d: %s", rrPost.Code, http.StatusOK, rrPost.Body.String())
	}
	mock.mu.Lock()
	called := mock.rebootCalled
	mock.mu.Unlock()
	if !called {
		t.Fatal("expected Device.Reboot() to be invoked")
	}

	// Ensure Web UI exposes the Reboot button inside the System & Time tab and has the time pill.
	reqUI := httptest.NewRequest(http.MethodGet, "/", nil)
	rrUI := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrUI, reqUI)
	body := rrUI.Body.String()
	if rrUI.Code != http.StatusOK || !strings.Contains(body, "rebootDevice()") {
		t.Fatalf("expected index.html to contain rebootDevice() control")
	}
	if !strings.Contains(body, `id="tab-system"`) || !strings.Contains(body, `onclick="switchTab('system')">System &amp; Time</button>`) {
		t.Fatalf("expected index.html to contain the System & Time tab and its button")
	}
	for _, id := range []string{
		`id="cfg_disp_night_brightness"`,
		`id="cfg_disp_night_screen_off"`,
		`id="cfg_disp_night_sleep_timeout_sec"`,
		`id="cfg_disp_night_wake_on_button"`,
	} {
		if !strings.Contains(body, id) {
			t.Fatalf("expected index.html to contain %s", id)
		}
	}
	tabIdx := strings.Index(body, `id="tab-system"`)
	rebootIdx := strings.Index(body, `id="btnRebootDevice"`)
	if tabIdx < 0 || rebootIdx < tabIdx {
		t.Fatalf("expected btnRebootDevice inside tab-system (tabIdx=%d rebootIdx=%d)", tabIdx, rebootIdx)
	}

	// Exercise /api/system/time endpoints.
	reqTimeGet := httptest.NewRequest(http.MethodGet, "/api/system/time", nil)
	rrTimeGet := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrTimeGet, reqTimeGet)
	if rrTimeGet.Code != http.StatusOK || !strings.Contains(rrTimeGet.Body.String(), `"timezone"`) {
		t.Fatalf("GET /api/system/time = %d body=%s", rrTimeGet.Code, rrTimeGet.Body.String())
	}

	reqTimePost := httptest.NewRequest(http.MethodPost, "/api/system/time", strings.NewReader(`{"timezone":"UTC","ntp_enabled":false}`))
	reqTimePost.Header.Set("Content-Type", "application/json")
	rrTimePost := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrTimePost, reqTimePost)
	if rrTimePost.Code != http.StatusOK || !strings.Contains(rrTimePost.Body.String(), `"UTC"`) {
		t.Fatalf("POST /api/system/time = %d body=%s", rrTimePost.Code, rrTimePost.Body.String())
	}

	reqSync := httptest.NewRequest(http.MethodPost, "/api/system/time/sync", strings.NewReader(`{}`))
	rrSync := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrSync, reqSync)
	if rrSync.Code != http.StatusOK {
		t.Fatalf("POST /api/system/time/sync = %d body=%s", rrSync.Code, rrSync.Body.String())
	}
}

func TestDiscardStagedUpload(t *testing.T) {
	dir := t.TempDir()
	source := filepath.Join(dir, "webd")
	if err := os.WriteFile(source, []byte("new webd"), 0755); err != nil {
		t.Fatal(err)
	}
	specPath := filepath.Join(dir, "spec.json")
	specData, _ := json.Marshal(updatepkg.PackageSpec{
		Version: "discard-v1",
		Files:   []updatepkg.SpecFile{{Source: source, Path: "/oem/mixpad_webd", Mode: 0755}},
	})
	if err := os.WriteFile(specPath, specData, 0600); err != nil {
		t.Fatal(err)
	}
	archive := filepath.Join(dir, "update.tar.gz")
	if err := updatepkg.CreatePackage(specPath, archive, ""); err != nil {
		t.Fatal(err)
	}
	root := filepath.Join(dir, "device")
	if err := os.MkdirAll(filepath.Join(root, "oem"), 0755); err != nil {
		t.Fatal(err)
	}
	s := newTestServer(t, Options{UpdateRoot: root})
	defer s.Close()

	var body bytes.Buffer
	writer := multipart.NewWriter(&body)
	part, _ := writer.CreateFormFile("package", "update.tar.gz")
	data, _ := os.ReadFile(archive)
	_, _ = part.Write(data)
	_ = writer.Close()
	req := httptest.NewRequest(http.MethodPost, "/api/update/upload", &body)
	req.Header.Set("Content-Type", writer.FormDataContentType())
	rr := httptest.NewRecorder()
	s.Handler().ServeHTTP(rr, req)
	if rr.Code != http.StatusOK {
		t.Fatalf("upload failed: %d %s", rr.Code, rr.Body.String())
	}
	staged := filepath.Join(root, "tmp", "update.tar.gz")
	if _, err := os.Stat(staged); err != nil {
		t.Fatalf("staged package missing after upload: %v", err)
	}

	rr = httptest.NewRecorder()
	s.Handler().ServeHTTP(rr, httptest.NewRequest(http.MethodDelete, "/api/update/upload", nil))
	if rr.Code != http.StatusOK {
		t.Fatalf("discard failed: %d %s", rr.Code, rr.Body.String())
	}
	if _, err := os.Stat(staged); !os.IsNotExist(err) {
		t.Fatalf("staged package should be removed, stat err = %v", err)
	}

	rr = httptest.NewRecorder()
	s.Handler().ServeHTTP(rr, httptest.NewRequest(http.MethodGet, "/api/update/status", nil))
	var status map[string]any
	if err := json.Unmarshal(rr.Body.Bytes(), &status); err != nil {
		t.Fatal(err)
	}
	if status["pending_upload_available"] == true || status["pending_upload_version"] != "" {
		t.Fatalf("status still reports a staged upload: %v", status)
	}

	// Installing after discard must be refused.
	rr = httptest.NewRecorder()
	s.Handler().ServeHTTP(rr, httptest.NewRequest(http.MethodPost, "/api/update/install", strings.NewReader(`{"source":"upload"}`)))
	if rr.Code != http.StatusConflict {
		t.Fatalf("install after discard = %d, want 409", rr.Code)
	}

	// Discarding with nothing staged is a harmless no-op.
	rr = httptest.NewRecorder()
	s.Handler().ServeHTTP(rr, httptest.NewRequest(http.MethodDelete, "/api/update/upload", nil))
	if rr.Code != http.StatusOK {
		t.Fatalf("second discard = %d, want 200", rr.Code)
	}
}

func TestDiscardCheckedRelease(t *testing.T) {
	releaseServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/rel.json" {
			_, _ = w.Write([]byte(`{"version":"release-9","package_url":"http://` + r.Host + `/p.tar.gz"}`))
			return
		}
		http.NotFound(w, r)
	}))
	defer releaseServer.Close()
	root := filepath.Join(t.TempDir(), "device")
	if err := os.MkdirAll(filepath.Join(root, "oem"), 0755); err != nil {
		t.Fatal(err)
	}
	s := newTestServer(t, Options{UpdateRoot: root})
	defer s.Close()

	do := func(method, path, body string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(method, path, strings.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		rr := httptest.NewRecorder()
		s.Handler().ServeHTTP(rr, req)
		return rr
	}
	status := func() map[string]any {
		var m map[string]any
		if err := json.Unmarshal(do(http.MethodGet, "/api/update/status", "").Body.Bytes(), &m); err != nil {
			t.Fatal(err)
		}
		return m
	}

	if rr := do(http.MethodPost, "/api/update/check", `{"url":"`+releaseServer.URL+`/rel.json"}`); rr.Code != http.StatusOK {
		t.Fatalf("check failed: %d %s", rr.Code, rr.Body.String())
	}
	if st := status(); st["pending_check_available"] != true || st["pending_check_version"] != "release-9" {
		t.Fatalf("status should report the checked release: %v", st)
	}

	if rr := do(http.MethodDelete, "/api/update/check", ""); rr.Code != http.StatusOK {
		t.Fatalf("discard failed: %d %s", rr.Code, rr.Body.String())
	}
	if st := status(); st["pending_check_available"] == true || st["pending_check_version"] != "" {
		t.Fatalf("status still reports a checked release: %v", st)
	}
	if rr := do(http.MethodPost, "/api/update/install", `{"source":"url"}`); rr.Code != http.StatusConflict {
		t.Fatalf("install after discard = %d, want 409", rr.Code)
	}
	if rr := do(http.MethodDelete, "/api/update/check", ""); rr.Code != http.StatusOK {
		t.Fatalf("second discard = %d, want 200", rr.Code)
	}
}

// brightness_255 is documented for the dimmer in both the REST and the WebSocket API; it used to be
// parsed and then dropped, so a client that sent only that field got "ok" and no change.
func TestDimmerBrightness255ReachesTheDevice(t *testing.T) {
	mock := newMockDevice()
	s := newTestServer(t, Options{Device: mock})

	req := httptest.NewRequest(http.MethodPost, "/api/dimmer", strings.NewReader(`{"state":"ON","brightness_255":191}`))
	rr := httptest.NewRecorder()
	s.Handler().ServeHTTP(rr, req)
	if rr.Code != http.StatusOK {
		t.Fatalf("POST /api/dimmer: %d %s", rr.Code, rr.Body.String())
	}
	if got := mock.lastDimmer.Brightness255; got == nil || *got != 191 {
		t.Fatalf("REST: device received brightness_255 = %v, want 191", got)
	}

	v := uint32(64)
	if _, err := s.executeWSCommand(wsCommand{Cmd: "dimmer", State: "ON", Brightness255: &v}); err != nil {
		t.Fatal(err)
	}
	if got := mock.lastWS.Brightness255; got == nil || *got != 64 {
		t.Fatalf("WebSocket: device received brightness_255 = %v, want 64", got)
	}
}

func TestInfoCarriesTheDeviceName(t *testing.T) {
	s := newTestServer(t, Options{Device: newMockDevice()})
	rr := httptest.NewRecorder()
	s.Handler().ServeHTTP(rr, httptest.NewRequest(http.MethodGet, "/api/info", nil))
	var info map[string]any
	if err := json.Unmarshal(rr.Body.Bytes(), &info); err != nil {
		t.Fatal(err)
	}
	if info["device_name"] != "OpenMixPad-123456" {
		t.Fatalf("device_name = %v", info["device_name"])
	}
}

// The header's pills, in order: the SoC temperature and the RAM pills sit side by side (there is no pill for the last
// button gesture, nor for the update or the time), and the Home Assistant pill and
// tab, with its association box and the button that removes the association, are there.
func TestConsoleHeaderAndHomeAssistantTab(t *testing.T) {
	s := newTestServer(t, Options{Device: newMockDevice()})
	rr := httptest.NewRecorder()
	s.Handler().ServeHTTP(rr, httptest.NewRequest(http.MethodGet, "/", nil))
	body := rr.Body.String()

	var order []string
	for _, id := range []string{"pillSSE", "pillDSP", "pillScreen", "pillWiFi", "pillHA", "pillThermal", "pillMem"} {
		i := strings.Index(body, `id="`+id+`"`)
		if i < 0 {
			t.Fatalf("the header has no %s", id)
		}
		order = append(order, id)
		if len(order) > 1 && i < strings.Index(body, `id="`+order[len(order)-2]+`"`) {
			t.Fatalf("%s comes before %s", id, order[len(order)-2])
		}
	}
	for _, id := range []string{`id="tab-homeassistant"`, `id="haLinkState"`, `id="btnHaDissociate"`, `onclick="switchTab('homeassistant')">Home Assistant</button>`} {
		if !strings.Contains(body, id) {
			t.Fatalf("the Home Assistant tab lacks %s", id)
		}
	}
	if strings.Contains(body, `id="pillButton"`) {
		t.Fatal("the header still has the last-gesture pill")
	}
	// The dimmer card's last-gesture tile reads the gesture and press as the device sends them.
	if !strings.Contains(body, "appState.button.last_gesture") || !strings.Contains(body, "appState.button.pressed") {
		t.Fatal("the last-gesture tile does not read last_gesture and pressed")
	}
}

func TestDimmerCurvesEndpoint(t *testing.T) {
	srv := newTestServer(t, Options{Device: newMockDevice()})
	req := httptest.NewRequest(http.MethodGet, "/api/dimmer/curves", nil)
	rr := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rr, req)
	if rr.Code != http.StatusOK {
		t.Fatalf("GET /api/dimmer/curves status = %d", rr.Code)
	}
	var payload struct {
		Curves []struct {
			ID     int       `json:"id"`
			Name   string    `json:"name"`
			Points []float64 `json:"points"`
		} `json:"curves"`
	}
	if err := json.Unmarshal(rr.Body.Bytes(), &payload); err != nil {
		t.Fatal(err)
	}
	if len(payload.Curves) != 8 {
		t.Fatalf("curves len = %d, want 8", len(payload.Curves))
	}
	for _, c := range payload.Curves {
		if len(c.Points) != 100 {
			t.Fatalf("curve %s points len = %d, want 100", c.Name, len(c.Points))
		}
		if c.Points[99] != 1.0 {
			t.Fatalf("curve %s 100%% point = %v, want 1.0", c.Name, c.Points[99])
		}
	}
}

// The curve points need a session, so a request made before the login fails and the preview stays a straight line.
func TestConsoleLoadsDimmerCurvesAfterLogin(t *testing.T) {
	srv := newTestServer(t, Options{Device: newMockDevice()})
	rr := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rr, httptest.NewRequest(http.MethodGet, "/", nil))
	_, start, found := strings.Cut(rr.Body.String(), "function startAuthenticatedApp() {")
	if !found {
		t.Fatal("the console has no startAuthenticatedApp")
	}
	start, _, _ = strings.Cut(start, "\n  }")
	if !strings.Contains(start, "loadDimmerCurves();") {
		t.Fatal("startAuthenticatedApp does not load the dimming curves")
	}
}

func TestMediaEndpoints(t *testing.T) {
	srv := newTestServer(t, Options{Device: newMockDevice()})

	req := httptest.NewRequest(http.MethodPost, "/api/media", strings.NewReader(`{"action":"volume_set","volume_level":0.35}`))
	rr := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rr, req)
	if rr.Code != http.StatusOK {
		t.Fatalf("POST /api/media volume_set = %d %s", rr.Code, rr.Body.String())
	}

	req = httptest.NewRequest(http.MethodPost, "/api/media", strings.NewReader(`{"action":"volume_mute","is_volume_muted":true}`))
	rr = httptest.NewRecorder()
	srv.Handler().ServeHTTP(rr, req)
	if rr.Code != http.StatusOK {
		t.Fatalf("POST /api/media volume_mute = %d %s", rr.Code, rr.Body.String())
	}

	req = httptest.NewRequest(http.MethodPost, "/api/media", strings.NewReader(`{"action":"play_media","media_content_id":"http://127.0.0.1/tts.mp3","media_content_type":"music"}`))
	rr = httptest.NewRecorder()
	srv.Handler().ServeHTTP(rr, req)
	if rr.Code != http.StatusOK {
		t.Fatalf("POST /api/media play_media = %d %s", rr.Code, rr.Body.String())
	}

	req = httptest.NewRequest(http.MethodGet, "/api/media", nil)
	rr = httptest.NewRecorder()
	srv.Handler().ServeHTTP(rr, req)
	if rr.Code != http.StatusOK || !strings.Contains(rr.Body.String(), `"state":"playing"`) || !strings.Contains(rr.Body.String(), `"is_volume_muted":true`) {
		t.Fatalf("GET /api/media = %d %s", rr.Code, rr.Body.String())
	}

	req = httptest.NewRequest(http.MethodPost, "/api/media", strings.NewReader(`{"action":"stop"}`))
	rr = httptest.NewRecorder()
	srv.Handler().ServeHTTP(rr, req)
	if rr.Code != http.StatusOK || !strings.Contains(rr.Body.String(), `"state":"idle"`) {
		t.Fatalf("POST /api/media stop = %d %s", rr.Code, rr.Body.String())
	}

	req = httptest.NewRequest(http.MethodPost, "/api/media", strings.NewReader(`{"action":"shuffle_set","shuffle":true}`))
	rr = httptest.NewRecorder()
	srv.Handler().ServeHTTP(rr, req)
	if rr.Code != http.StatusOK || !strings.Contains(rr.Body.String(), `"shuffle":true`) {
		t.Fatalf("POST /api/media shuffle_set = %d %s", rr.Code, rr.Body.String())
	}

	req = httptest.NewRequest(http.MethodPost, "/api/media", strings.NewReader(`{"action":"repeat_set","repeat":"one"}`))
	rr = httptest.NewRecorder()
	srv.Handler().ServeHTTP(rr, req)
	if rr.Code != http.StatusOK || !strings.Contains(rr.Body.String(), `"repeat":"one"`) {
		t.Fatalf("POST /api/media repeat_set = %d %s", rr.Code, rr.Body.String())
	}

	req = httptest.NewRequest(http.MethodPost, "/api/media", strings.NewReader(`{"action":"next_track"}`))
	rr = httptest.NewRecorder()
	srv.Handler().ServeHTTP(rr, req)
	if rr.Code != http.StatusOK {
		t.Fatalf("POST /api/media next_track = %d %s", rr.Code, rr.Body.String())
	}

	req = httptest.NewRequest(http.MethodPost, "/api/media", strings.NewReader(`{"action":"previous_track"}`))
	rr = httptest.NewRecorder()
	srv.Handler().ServeHTTP(rr, req)
	if rr.Code != http.StatusOK {
		t.Fatalf("POST /api/media previous_track = %d %s", rr.Code, rr.Body.String())
	}
}

func TestMatchMediaEntityID(t *testing.T) {
	srv := newTestServer(t, Options{})
	srv.haEntitiesMu.Lock()
	srv.haEntities = map[string]HAEntityInfo{
		"camera.front_door":        {EntityID: "camera.front_door", Name: "Front Door"},
		"camera.garage":            {EntityID: "camera.garage", Name: "Garage"},
		"camera.dup_a":             {EntityID: "camera.dup_a", Name: "Duplicate"},
		"camera.dup_b":             {EntityID: "camera.dup_b", Name: "Duplicate"},
		"media_player.living_room": {EntityID: "media_player.living_room", Name: "Living Room TV"},
	}
	srv.haEntitiesMu.Unlock()

	cases := []struct {
		name    string
		content string
		title   string
		want    string
	}{
		{"url camera_proxy_stream", "http://ha:8123/api/camera_proxy_stream/camera.front_door?token=abc", "", "camera.front_door"},
		{"media-source with prefix", "media-source://camera/camera.garage", "", "camera.garage"},
		{"media-source without prefix", "media-source://camera/front_door", "", "camera.front_door"},
		{"unallowlisted camera in url", "http://ha:8123/api/camera_proxy_stream/camera.unknown", "", ""},
		{"unambiguous camera title", "http://ha:8123/api/hls/tok/master_playlist.m3u8", "front door", "camera.front_door"},
		{"unambiguous media_player title", "http://ha:8123/stream.mp4", "Living Room TV", "media_player.living_room"},
		{"ambiguous title", "http://ha:8123/stream.mp4", "Duplicate", ""},
		{"no match", "http://ha:8123/tts.mp3", "Unknown", ""},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := srv.matchMediaEntityID(tc.content, tc.title); got != tc.want {
				t.Fatalf("matchMediaEntityID(%q, %q) = %q, want %q", tc.content, tc.title, got, tc.want)
			}
		})
	}
}

func TestExecuteMediaCommandRewritesHAHLSURL(t *testing.T) {
	srv := newTestServer(t, Options{LoopbackAddr: "127.0.0.1:8080"})
	srv.picBase.set(&net.TCPAddr{IP: net.ParseIP("192.168.0.22"), Port: 51234}, 8123, false)

	res, err := srv.executeMediaCommand(wsCommand{
		Action:           "play_media",
		MediaContentID:   "http://192.168.0.22:8123/api/hls/tok123/master_playlist.m3u8?authSig=abc",
		MediaContentType: "application/vnd.apple.mpegurl",
		MediaEntityID:    "camera.front_door",
	})
	if err != nil {
		t.Fatalf("executeMediaCommand error: %v", err)
	}
	st, ok := res.(media.Status)
	if !ok {
		t.Fatalf("unexpected result type %T", res)
	}
	want := "http://127.0.0.1:8080/api/hls/tok123/master_playlist.m3u8?authSig=abc"
	if st.MediaContentID != want {
		t.Fatalf("MediaContentID = %q, want %q", st.MediaContentID, want)
	}
	if st.MediaEntityID != "camera.front_door" {
		t.Fatalf("MediaEntityID = %q, want camera.front_door", st.MediaEntityID)
	}
}

func TestCompressionSkipsImagesAndSmallBodies(t *testing.T) {
	s := &Server{}
	large := strings.Repeat(`{"entity":"sensor.x","state":"on"}`, 100)
	cases := []struct {
		name, contentType, body string
		length                  bool
		gzipped                 bool
	}{
		{"json", "application/json; charset=utf-8", large, false, true},
		{"png", "image/png", large, true, false},
		{"small with length", "application/json", `{"ok":true}`, true, false},
		{"small without length", "application/json", `{"ok":true}`, false, false},
		{"svg", "image/svg+xml", large, true, true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			h := s.withCompression(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
				w.Header().Set("Content-Type", tc.contentType)
				if tc.length {
					w.Header().Set("Content-Length", strconv.Itoa(len(tc.body)))
				}
				_, _ = io.WriteString(w, tc.body)
			}))
			// Twice, so the second response comes from a writer the pool reused.
			for i := 0; i < 2; i++ {
				req := httptest.NewRequest(http.MethodGet, "/x", nil)
				req.Header.Set("Accept-Encoding", "gzip")
				rr := httptest.NewRecorder()
				h.ServeHTTP(rr, req)
				body := rr.Body.Bytes()
				if got := rr.Header().Get("Content-Encoding") == "gzip"; got != tc.gzipped {
					t.Fatalf("gzipped = %v, want %v", got, tc.gzipped)
				}
				if tc.gzipped {
					zr, err := gzip.NewReader(bytes.NewReader(body))
					if err != nil {
						t.Fatal(err)
					}
					if body, err = io.ReadAll(zr); err != nil {
						t.Fatal(err)
					}
				}
				if string(body) != tc.body {
					t.Fatalf("body = %.40q, want %.40q", body, tc.body)
				}
			}
		})
	}
}

func TestCompressionFlushSendsAHeldBodyCompressed(t *testing.T) {
	s := &Server{}
	h := s.withCompression(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/plain")
		_, _ = io.WriteString(w, "first")
		w.(http.Flusher).Flush()
		_, _ = io.WriteString(w, " second")
	}))
	req := httptest.NewRequest(http.MethodGet, "/x", nil)
	req.Header.Set("Accept-Encoding", "gzip")
	rr := httptest.NewRecorder()
	h.ServeHTTP(rr, req)
	if rr.Header().Get("Content-Encoding") != "gzip" {
		t.Fatal("a flushed body was not compressed")
	}
	zr, err := gzip.NewReader(rr.Body)
	if err != nil {
		t.Fatal(err)
	}
	if body, _ := io.ReadAll(zr); string(body) != "first second" {
		t.Fatalf("body = %q", body)
	}
}

func TestSensorFramesAreSharedAndStopWithTheLastConnection(t *testing.T) {
	old := sensorFrameInterval
	sensorFrameInterval = 10 * time.Millisecond
	defer func() { sensorFrameInterval = old }()

	s := &Server{}
	a, unsubA := s.subscribeSensors()
	b, unsubB := s.subscribeSensors()
	fa, fb := <-a, <-b
	if fa == nil || fb == nil {
		t.Fatal("no frame")
	}
	unsubA()
	unsubB()
	s.sensorMu.Lock()
	stopped := s.sensors.stop == nil && len(s.sensors.subs) == 0
	s.sensorMu.Unlock()
	if !stopped {
		t.Fatal("the collector still runs with no connection")
	}
	c, unsubC := s.subscribeSensors()
	defer unsubC()
	select {
	case <-c:
	case <-time.After(time.Second):
		t.Fatal("no frame after a new connection")
	}
}
