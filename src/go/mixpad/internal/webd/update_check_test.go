package webd

import (
	"io"
	"net/http"
	"net/http/httptest"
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
