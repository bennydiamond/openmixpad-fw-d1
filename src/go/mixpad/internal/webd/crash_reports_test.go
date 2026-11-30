package webd

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// A stub mixpad_updater: it records its arguments, answers `crash list --json` with a fixed list, fails
// `crash delete` for an unknown report, and exits with $FAIL when that file exists.
func crashTestServer(t *testing.T) (*Server, *mockDevice, string, func() string) {
	t.Helper()
	dir := t.TempDir()
	root := filepath.Join(dir, "root")
	if err := os.MkdirAll(filepath.Join(root, "orb_data", "crash"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "orb_data", "crash", "0001-20261130-051214.txt.gz"),
		[]byte("\x1f\x8bfake"), 0o644); err != nil {
		t.Fatal(err)
	}
	args := filepath.Join(dir, "args")
	fail := filepath.Join(dir, "fail")
	script := `#!/bin/sh
echo "$*" >> '` + args + `'
[ -f '` + fail + `' ] && exit 3
case "$1 $2" in
"crash list") echo '{"streak":{"failed":2,"since":1796061999,"date_known":true,"last_kind":"panic"},"reports":[{"id":"0001-20261130-051214","kind":"panic","found":1796061999,"date_known":true,"size":4}]}' ;;
"crash delete") [ "$3" = "--all" ] || [ "$3" = "0001-20261130-051214" ] || exit 1 ;;
esac
exit 0
`
	bin := filepath.Join(dir, "mixpad_updater")
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	dev := newMockDevice()
	s := newTestServer(t, Options{Device: dev, UpdateRoot: root, UpdaterBinary: bin})
	t.Cleanup(func() { s.Close() })
	calls := func() string {
		b, _ := os.ReadFile(args)
		return string(b)
	}
	return s, dev, dir, calls
}

func serve(s *Server, method, path, contentType, body string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, path, strings.NewReader(body))
	if contentType != "" {
		req.Header.Set("Content-Type", contentType)
	}
	rr := httptest.NewRecorder()
	s.Handler().ServeHTTP(rr, req)
	return rr
}

func TestCrashReportsListComesFromTheGuard(t *testing.T) {
	s, _, dir, calls := crashTestServer(t)
	rr := serve(s, http.MethodGet, "/api/crash-reports", "", "")
	if rr.Code != http.StatusOK || !strings.Contains(rr.Body.String(), `"streak":{"failed":2`) {
		t.Fatalf("list: %d %s", rr.Code, rr.Body.String())
	}
	root := filepath.Join(dir, "root")
	if !strings.Contains(calls(), "crash list --json --root "+root) {
		t.Fatalf("updater called with %q", calls())
	}
	if err := os.WriteFile(filepath.Join(dir, "fail"), nil, 0o644); err != nil {
		t.Fatal(err)
	}
	if rr := serve(s, http.MethodGet, "/api/crash-reports", "", ""); rr.Code != http.StatusServiceUnavailable {
		t.Fatalf("a failing guard: %d, want 503", rr.Code)
	}
}

func TestCrashReportDownload(t *testing.T) {
	s, _, _, _ := crashTestServer(t)
	rr := serve(s, http.MethodGet, "/api/crash-reports/0001-20261130-051214", "", "")
	if rr.Code != http.StatusOK || rr.Body.String() != "\x1f\x8bfake" {
		t.Fatalf("download: %d %q", rr.Code, rr.Body.String())
	}
	if cd := rr.Header().Get("Content-Disposition"); cd != `attachment; filename=mixpad-crash-0001-20261130-051214.txt.gz` {
		t.Fatalf("Content-Disposition %q", cd)
	}
	if rr := serve(s, http.MethodGet, "/api/crash-reports/0002-nodate", "", ""); rr.Code != http.StatusNotFound {
		t.Fatalf("unknown report: %d, want 404", rr.Code)
	}
	for _, bad := range []string{"0001-ABC", "x.txt", "%2e%2e"} {
		if rr := serve(s, http.MethodGet, "/api/crash-reports/"+bad, "", ""); rr.Code != http.StatusBadRequest {
			t.Fatalf("id %q: %d, want 400", bad, rr.Code)
		}
	}
}

func TestCrashReportDelete(t *testing.T) {
	s, _, _, calls := crashTestServer(t)
	if rr := serve(s, http.MethodDelete, "/api/crash-reports/0001-20261130-051214", "", ""); rr.Code != http.StatusOK {
		t.Fatalf("delete one: %d %s", rr.Code, rr.Body.String())
	}
	if !strings.Contains(calls(), "crash delete 0001-20261130-051214 --root") {
		t.Fatalf("updater called with %q", calls())
	}
	if rr := serve(s, http.MethodDelete, "/api/crash-reports/0009-nodate", "", ""); rr.Code != http.StatusNotFound {
		t.Fatalf("delete unknown: %d, want 404", rr.Code)
	}
	if rr := serve(s, http.MethodDelete, "/api/crash-reports", "", ""); rr.Code != http.StatusOK {
		t.Fatalf("delete all: %d", rr.Code)
	}
	if !strings.Contains(calls(), "crash delete --all --root") {
		t.Fatalf("updater called with %q", calls())
	}
	if rr := serve(s, http.MethodPost, "/api/crash-reports", "", ""); rr.Code != http.StatusMethodNotAllowed {
		t.Fatalf("POST: %d, want 405", rr.Code)
	}
}

func TestFactoryResetRecordsTheRequestThenRestarts(t *testing.T) {
	s, dev, _, calls := crashTestServer(t)
	rr := serve(s, http.MethodPost, "/api/system/factory-reset", "application/json", `{"keep_wifi":true}`)
	if rr.Code != http.StatusAccepted {
		t.Fatalf("reset: %d %s", rr.Code, rr.Body.String())
	}
	if !strings.Contains(calls(), "factory-reset --request --source web --keep-wifi --root") {
		t.Fatalf("updater called with %q", calls())
	}
	if !dev.rebootCalled {
		t.Fatal("the device did not restart")
	}

	s, dev, _, calls = crashTestServer(t)
	if rr := serve(s, http.MethodPost, "/api/system/factory-reset", "application/json", `{"keep_wifi":false}`); rr.Code != http.StatusAccepted {
		t.Fatalf("reset without Wi-Fi: %d", rr.Code)
	}
	if strings.Contains(calls(), "--keep-wifi") || !strings.Contains(calls(), "factory-reset --request --source web --root") {
		t.Fatalf("updater called with %q", calls())
	}
	if !dev.rebootCalled {
		t.Fatal("the device did not restart")
	}
}

func TestFactoryResetRefusals(t *testing.T) {
	s, dev, dir, calls := crashTestServer(t)
	// Not JSON: a page on another site could send that through a browser on the LAN.
	if rr := serve(s, http.MethodPost, "/api/system/factory-reset", "text/plain", `{"keep_wifi":true}`); rr.Code != http.StatusUnsupportedMediaType {
		t.Fatalf("text/plain: %d, want 415", rr.Code)
	}
	if rr := serve(s, http.MethodPost, "/api/system/factory-reset", "application/json", `not json`); rr.Code != http.StatusBadRequest {
		t.Fatalf("bad JSON: %d, want 400", rr.Code)
	}
	if rr := serve(s, http.MethodGet, "/api/system/factory-reset", "", ""); rr.Code != http.StatusMethodNotAllowed {
		t.Fatalf("GET: %d, want 405", rr.Code)
	}
	s.updateMu.Lock()
	s.updateRunning = true
	s.updateMu.Unlock()
	if rr := serve(s, http.MethodPost, "/api/system/factory-reset", "application/json", `{}`); rr.Code != http.StatusConflict {
		t.Fatalf("during an update: %d, want 409", rr.Code)
	}
	s.updateMu.Lock()
	s.updateRunning = false
	s.updateMu.Unlock()
	if calls() != "" || dev.rebootCalled {
		t.Fatalf("a refused request reached the updater (%q) or restarted the device", calls())
	}
	// The guard could not record it: no restart, or the device would come back unchanged.
	if err := os.WriteFile(filepath.Join(dir, "fail"), nil, 0o644); err != nil {
		t.Fatal(err)
	}
	if rr := serve(s, http.MethodPost, "/api/system/factory-reset", "application/json", `{}`); rr.Code != http.StatusServiceUnavailable {
		t.Fatalf("guard failure: %d, want 503", rr.Code)
	}
	if dev.rebootCalled {
		t.Fatal("restarted although the request was not recorded")
	}
}
