package webd

import (
	"bytes"
	"compress/gzip"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
)

func TestRewriteHLSPlaylistTakesTheDotSlashOut(t *testing.T) {
	in := "#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXT-X-PART:DURATION=1.0,URI=\"./segment/0.0.m4s\",INDEPENDENT=YES\n" +
		"#EXTINF:5.99,\n./segment/0.m4s\n#EXT-X-PRELOAD-HINT:TYPE=PART,URI=\"./segment/1.1.m4s\"\nsegment/2.m4s\n"
	want := "#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXT-X-PART:DURATION=1.0,URI=\"segment/0.0.m4s\",INDEPENDENT=YES\n" +
		"#EXTINF:5.99,\nsegment/0.m4s\n#EXT-X-PRELOAD-HINT:TYPE=PART,URI=\"segment/1.1.m4s\"\nsegment/2.m4s\n"
	if got := string(rewriteHLSPlaylist([]byte(in))); got != want {
		t.Errorf("rewritten playlist:\n%s\nwant:\n%s", got, want)
	}
	// Absolute addresses and ../ are left alone.
	same := "#EXTM3U\nhttp://x/a.m4s\n../b.m4s\n#EXT-X-MAP:URI=\"http://x/init.mp4\"\n"
	if got := string(rewriteHLSPlaylist([]byte(same))); got != same {
		t.Errorf("a playlist with nothing to change was changed: %q", got)
	}
}

// fakeHomeAssistant serves what Home Assistant does for a stream: a gzipped playlist whose segments start with ./
func fakeHomeAssistant(t *testing.T) (*httptest.Server, *[]string) {
	t.Helper()
	var seen []string
	mux := http.NewServeMux()
	mux.HandleFunc("/api/hls/tok/playlist.m3u8", func(w http.ResponseWriter, r *http.Request) {
		seen = append(seen, r.URL.RequestURI())
		var buf bytes.Buffer
		zw := gzip.NewWriter(&buf)
		_, _ = zw.Write([]byte("#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:2.0,\n./segment/0.m4s\n"))
		_ = zw.Close()
		w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
		w.Header().Set("Content-Encoding", "gzip")
		w.Header().Set("Content-Length", strconv.Itoa(buf.Len()))
		_, _ = w.Write(buf.Bytes())
	})
	mux.HandleFunc("/api/hls/tok/segment/0.m4s", func(w http.ResponseWriter, r *http.Request) {
		seen = append(seen, r.URL.RequestURI())
		w.Header().Set("Content-Type", "video/iso.segment")
		_, _ = w.Write([]byte("SEGMENT-BYTES"))
	})
	mux.HandleFunc("/api/hls/tok/gone.m4s", func(w http.ResponseWriter, r *http.Request) { http.NotFound(w, r) })
	mux.HandleFunc("/api/other", func(w http.ResponseWriter, r *http.Request) { _, _ = w.Write([]byte("secret")) })
	srv := httptest.NewServer(mux)
	t.Cleanup(srv.Close)
	return srv, &seen
}

func proxyServer(t *testing.T, ha *httptest.Server) *Server {
	t.Helper()
	s := newTestServer(t, Options{})
	addr := ha.Listener.Addr().(*net.TCPAddr)
	// The Home Assistant connection comes from the address it is served on, with the port it stated.
	s.picBase.set(&net.TCPAddr{IP: addr.IP, Port: 40000}, addr.Port, false)
	return s
}

func get(s *Server, remote, target string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodGet, target, nil)
	req.RemoteAddr = remote
	rec := httptest.NewRecorder()
	s.handleHLSProxy(rec, req)
	return rec
}

func TestHLSProxyGivesThePlayerAPlainPlaylistWithoutDotSlash(t *testing.T) {
	ha, seen := fakeHomeAssistant(t)
	s := proxyServer(t, ha)
	rec := get(s, "127.0.0.1:5555", "/api/hls/tok/playlist.m3u8")
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200", rec.Code)
	}
	body := rec.Body.String()
	if !strings.Contains(body, "\nsegment/0.m4s\n") || strings.Contains(body, "./") {
		t.Errorf("playlist = %q, want the segment without ./", body)
	}
	if enc := rec.Header().Get("Content-Encoding"); enc != "" {
		t.Errorf("Content-Encoding = %q, want none: the playlist must come back plain", enc)
	}
	if cl := rec.Header().Get("Content-Length"); cl != strconv.Itoa(len(body)) {
		t.Errorf("Content-Length = %s, want %d", cl, len(body))
	}
	if len(*seen) != 1 || (*seen)[0] != "/api/hls/tok/playlist.m3u8" {
		t.Errorf("Home Assistant was asked %v", *seen)
	}
}

func TestHLSProxyPassesSegmentsAndErrorsThrough(t *testing.T) {
	ha, _ := fakeHomeAssistant(t)
	s := proxyServer(t, ha)
	rec := get(s, "127.0.0.1:5555", "/api/hls/tok/segment/0.m4s")
	if rec.Code != http.StatusOK || rec.Body.String() != "SEGMENT-BYTES" {
		t.Errorf("segment = %d %q, want the bytes as they are", rec.Code, rec.Body.String())
	}
	if ct := rec.Header().Get("Content-Type"); ct != "video/iso.segment" {
		t.Errorf("segment type = %q", ct)
	}
	// A dotted path is cleaned before it goes to Home Assistant.
	rec = get(s, "127.0.0.1:5555", "/api/hls/tok/./segment/0.m4s")
	if rec.Code != http.StatusOK || rec.Body.String() != "SEGMENT-BYTES" {
		t.Errorf("dotted segment = %d %q, want the same segment", rec.Code, rec.Body.String())
	}
	if rec := get(s, "127.0.0.1:5555", "/api/hls/tok/gone.m4s"); rec.Code != http.StatusNotFound {
		t.Errorf("a missing segment = %d, want Home Assistant's 404", rec.Code)
	}
}

func TestHLSProxyIsForTheDeviceItselfAndHLSOnly(t *testing.T) {
	ha, seen := fakeHomeAssistant(t)
	s := proxyServer(t, ha)
	if rec := get(s, "192.168.0.50:4444", "/api/hls/tok/playlist.m3u8"); rec.Code != http.StatusForbidden {
		t.Errorf("a client on the network = %d, want 403", rec.Code)
	}
	for _, target := range []string{"/api/other", "/api/hls/../other", "/api/hls/tok/../../other", "/api/hls"} {
		if rec := get(s, "127.0.0.1:5555", target); rec.Code == http.StatusOK && strings.Contains(rec.Body.String(), "secret") {
			t.Errorf("%s reached something outside /api/hls/: %q", target, rec.Body.String())
		}
	}
	for _, h := range *seen {
		if !strings.HasPrefix(h, "/api/hls/") {
			t.Errorf("Home Assistant was asked for %q, outside /api/hls/", h)
		}
	}
	req := httptest.NewRequest(http.MethodPost, "/api/hls/tok/playlist.m3u8", io.NopCloser(strings.NewReader("x")))
	req.RemoteAddr = "127.0.0.1:5555"
	rec := httptest.NewRecorder()
	s.handleHLSProxy(rec, req)
	if rec.Code != http.StatusMethodNotAllowed {
		t.Errorf("POST = %d, want 405", rec.Code)
	}
	// Before Home Assistant has said hello the device does not know where to go.
	bare := newTestServer(t, Options{})
	if rec := get(bare, "127.0.0.1:5555", "/api/hls/tok/playlist.m3u8"); rec.Code != http.StatusServiceUnavailable {
		t.Errorf("no Home Assistant known = %d, want 503", rec.Code)
	}
}

func TestLocalHLSURLUsesTheLoopbackAddress(t *testing.T) {
	s := newTestServer(t, Options{LoopbackAddr: "127.0.0.1:9090"})
	got, err := s.localHLSURL("http://192.168.0.22:8123/api/hls/tok/master_playlist.m3u8?x=1")
	if err != nil || got != "http://127.0.0.1:9090/api/hls/tok/master_playlist.m3u8?x=1" {
		t.Errorf("= %q, %v", got, err)
	}
	if _, err := s.localHLSURL("http://192.168.0.22:8123/local/a.mp4"); err == nil {
		t.Error("a non-HLS address must be refused")
	}
}
