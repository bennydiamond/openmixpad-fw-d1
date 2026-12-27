package updatepkg

import (
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestLatestReleaseFollowsTheChannel(t *testing.T) {
	list := `[
	 {"tag_name":"2026.12.4","draft":true,"published_at":"2026-12-30T00:00:00Z","assets":[{"name":"openmixpad-2026.12.4-full.json","browser_download_url":"u4"}]},
	 {"tag_name":"2026.12.3-beta.2","prerelease":true,"published_at":"2026-12-29T00:00:00Z","assets":[{"name":"openmixpad-2026.12.3-beta.2-full.json","browser_download_url":"b2"}]},
	 {"tag_name":"2026.12.3-beta.10","prerelease":true,"published_at":"2026-12-29T00:00:00Z","assets":[{"name":"openmixpad-2026.12.3-beta.10-full.json","browser_download_url":"b10"}]},
	 {"tag_name":"2026.12.3-rc.9","prerelease":true,"published_at":"2026-12-29T00:00:00Z","assets":[]},
	 {"tag_name":"2026.12.2","published_at":"2026-12-28T00:00:00Z","assets":[{"name":"openmixpad-2026.12.2-full.json","browser_download_url":"s2"}]}
	]`
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, list)
	}))
	defer server.Close()
	for beta, want := range map[bool]string{false: "s2", true: "b10"} {
		got, err := LatestRelease(server.URL, beta)
		if err != nil || got.DescriptorURL != want {
			t.Errorf("beta=%v: got %+v, %v; want %s", beta, got, err, want)
		}
	}
}

func TestNewerRelease(t *testing.T) {
	published := time.Date(2026, 12, 27, 12, 0, 0, 0, time.UTC)
	for _, c := range []struct {
		installed, latest string
		want              bool
	}{
		{"2026.12.2", "2026.12.3-beta.1", true},
		{"2026.12.3-beta.1", "2026.12.3-rc.1", true},
		{"2026.12.3-rc.1", "2026.12.3", true},
		{"2026.12.3-beta.1", "2026.12.2", false},
		{"2026.12.3", "2026.12.3", false},
		{"2026.12.27-110000", "2026.12.2", true},
		{"2026.12.27-130000", "2026.12.2", false},
		{"", "2026.12.2", false},
	} {
		if got := NewerRelease(c.installed, PublishedRelease{Version: c.latest, Published: published}); got != c.want {
			t.Errorf("NewerRelease(%q, %q) = %v", c.installed, c.latest, got)
		}
	}
}
