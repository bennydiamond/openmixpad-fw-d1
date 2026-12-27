package webd

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
)

func TestUpdateCheckOnlyWhenEnabled(t *testing.T) {
	var requests atomic.Int32
	github := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		requests.Add(1)
		_, _ = io.WriteString(w, `[
		 {"tag_name":"2026.12.3-beta.1","prerelease":true,"published_at":"2026-12-29T00:00:00Z","assets":[{"name":"openmixpad-2026.12.3-beta.1-full.json","browser_download_url":"beta"}]},
		 {"tag_name":"2026.12.2","published_at":"2026-12-28T00:00:00Z","assets":[{"name":"openmixpad-2026.12.2-full.json","browser_download_url":"stable"}]}]`)
	}))
	defer github.Close()

	dev := newMockDevice()
	s := newTestServer(t, Options{Device: dev, ReleasesURL: github.URL})
	set := func(check, beta string) {
		if err := dev.SetConfigNamespace("system", map[string]string{"update_check": check, "update_beta": beta}); err != nil {
			t.Fatal(err)
		}
		if err := s.refreshFoundRelease(); err != nil {
			t.Fatal(err)
		}
	}

	set("false", "false")
	if requests.Load() != 0 || s.foundUpdate("2026.12.1") != nil {
		t.Fatalf("looked with the check off: %d requests", requests.Load())
	}
	set("true", "false")
	if got := s.foundUpdate("2026.12.1"); got == nil || got.DescriptorURL != "stable" {
		t.Fatalf("stable channel found %+v", got)
	}
	set("true", "true")
	if got := s.foundUpdate("2026.12.1"); got == nil || got.DescriptorURL != "beta" {
		t.Fatalf("beta channel found %+v", got)
	}
	set("false", "true")
	if s.foundUpdate("2026.12.1") != nil {
		t.Fatal("still announced after the check was turned off")
	}
}

func TestCheckNowWithThePeriodicCheckOff(t *testing.T) {
	status := http.StatusOK
	github := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(status)
		_, _ = io.WriteString(w, `[{"tag_name":"2026.12.2","published_at":"2026-12-28T00:00:00Z","assets":[{"name":"openmixpad-2026.12.2-full.json","browser_download_url":"stable"}]}]`)
	}))
	defer github.Close()

	root := t.TempDir()
	install := func(version string) {
		t.Helper()
		path := filepath.Join(root, "userdata", "update-manifest.json")
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(`{"version":"`+version+`","files":[{"path":"/oem/mixpad_webd","mode":493,"size":1,"sha256":"`+strings.Repeat("0", 64)+`"}]}`), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	dev := newMockDevice()
	s := newTestServer(t, Options{Device: dev, ReleasesURL: github.URL, UpdateRoot: root})
	check := func() (int, string) {
		t.Helper()
		rec := do(s, http.MethodPost, "/api/update/latest", "", nil)
		var got struct {
			Found string `json:"found_version"`
		}
		_ = json.Unmarshal(rec.Body.Bytes(), &got)
		return rec.Code, got.Found
	}

	install("2026.12.1")
	if code, found := check(); code != http.StatusOK || found != "2026.12.2" {
		t.Fatalf("status %d, found %q", code, found)
	}
	if s.foundUpdate("2026.12.1") == nil {
		t.Error("not offered in the console")
	}
	if dev.updateNotice != "" {
		t.Errorf("announced on the screen with the check off: %q", dev.updateNotice)
	}
	install("2026.12.2")
	if code, found := check(); code != http.StatusOK || found != "" {
		t.Errorf("up to date: status %d, found %q", code, found)
	}
	status = http.StatusForbidden
	if code, _ := check(); code != http.StatusBadGateway {
		t.Errorf("GitHub refuses: status %d", code)
	}
}
