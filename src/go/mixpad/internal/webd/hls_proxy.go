package webd

import (
	"bytes"
	"errors"
	"io"
	"net/http"
	"net/url"
	"path"
	"strconv"
	"strings"
	"time"
)

// The device's video player is built on FFmpeg 4.1, which cannot play Home Assistant's HLS directly: the playlists name
// their segments `./segment/0.m4s`, and FFmpeg asks for that path exactly as written (`/api/hls/<token>/./segment/0.m4s`),
// which Home Assistant answers with 404, so the player gives up at the first segment. Home Assistant also gzips its
// playlists whatever the client asks for. So the player is pointed at this small proxy on the loopback address, which
// fetches from Home Assistant (never anywhere else), hands back plain, uncompressed playlists with the `./` taken out,
// and passes everything else (the init section, the segments) through untouched.
const (
	hlsPrefix       = "/api/hls/"
	hlsMaxPlaylist  = 1 << 20
	hlsFetchTimeout = 30 * time.Second
)

// hlsClient never follows a redirect to another host.
func hlsClient() *http.Client {
	c := pictureClient()
	c.Timeout = hlsFetchTimeout
	return c
}

// rewriteHLSPlaylist takes the leading `./` off the addresses in a playlist: the lines that are addresses, and the
// `URI="..."` attributes of tags such as EXT-X-MAP and EXT-X-PART.
func rewriteHLSPlaylist(body []byte) []byte {
	lines := strings.Split(string(body), "\n")
	for i, l := range lines {
		switch {
		case strings.HasPrefix(l, "./"):
			lines[i] = strings.TrimPrefix(l, "./")
		case strings.HasPrefix(l, "#") && strings.Contains(l, `URI="./`):
			lines[i] = strings.ReplaceAll(l, `URI="./`, `URI="`)
		}
	}
	return []byte(strings.Join(lines, "\n"))
}

func isHLSPlaylist(p string, contentType string) bool {
	return strings.HasSuffix(p, ".m3u8") || strings.Contains(strings.ToLower(contentType), "mpegurl")
}

// handleHLSProxy serves GET /api/hls/... for the device's own video player only (loopback).
func (s *Server) handleHLSProxy(w http.ResponseWriter, r *http.Request) {
	if !isLoopbackRequest(r) {
		writeError(w, http.StatusForbidden, "only the device itself may use this")
		return
	}
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		w.Header().Set("Allow", "GET, HEAD")
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	clean := path.Clean(r.URL.Path)
	if !strings.HasPrefix(clean, hlsPrefix) {
		writeError(w, http.StatusNotFound, "not found")
		return
	}
	target := clean
	if r.URL.RawQuery != "" {
		target += "?" + r.URL.RawQuery
	}
	upstream := s.picBase.resolve(target)
	if upstream == "" {
		writeError(w, http.StatusServiceUnavailable, "Home Assistant is not known yet")
		return
	}
	req, err := http.NewRequestWithContext(r.Context(), r.Method, upstream, nil)
	if err != nil {
		writeError(w, http.StatusBadGateway, "bad request")
		return
	}
	resp, err := hlsClient().Do(req)
	if err != nil {
		writeError(w, http.StatusBadGateway, "Home Assistant did not answer")
		return
	}
	defer resp.Body.Close()

	ct := resp.Header.Get("Content-Type")
	if ct != "" {
		w.Header().Set("Content-Type", ct)
	}
	w.Header().Set("Cache-Control", "no-store")
	if resp.StatusCode == http.StatusOK && isHLSPlaylist(clean, ct) {
		var buf bytes.Buffer
		if _, err := buf.ReadFrom(io.LimitReader(resp.Body, hlsMaxPlaylist+1)); err != nil || buf.Len() > hlsMaxPlaylist {
			writeError(w, http.StatusBadGateway, "playlist unreadable")
			return
		}
		out := rewriteHLSPlaylist(buf.Bytes())
		w.Header().Set("Content-Length", strconv.Itoa(len(out)))
		w.WriteHeader(http.StatusOK)
		if r.Method != http.MethodHead {
			_, _ = w.Write(out)
		}
		return
	}
	// Anything else (the init section, a segment, an error) goes through as it is. The body is already decoded when
	// Go undid a gzip encoding, so the upstream length is only passed on when it is still true.
	if resp.ContentLength >= 0 && !resp.Uncompressed {
		w.Header().Set("Content-Length", strconv.FormatInt(resp.ContentLength, 10))
	}
	w.WriteHeader(resp.StatusCode)
	if r.Method != http.MethodHead {
		_, _ = io.Copy(w, resp.Body)
	}
}

// localHLSURL turns the stream address Home Assistant gave (already checked to be on its host) into the address of the
// same stream through the proxy above, which is what the video player is given.
func (s *Server) localHLSURL(upstream string) (string, error) {
	u, err := url.Parse(upstream)
	if err != nil || !strings.HasPrefix(u.Path, hlsPrefix) {
		return "", errors.New("stream address is not a Home Assistant HLS stream")
	}
	addr := strings.TrimSpace(s.o.LoopbackAddr)
	if addr == "" {
		addr = "127.0.0.1:8080"
	}
	return "http://" + addr + u.RequestURI(), nil
}
