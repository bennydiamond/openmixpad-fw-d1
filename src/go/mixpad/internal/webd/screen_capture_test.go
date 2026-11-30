package webd

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

// Until the touch UI has its first frame on the LCD (the boot logo is there before it, and capturing that panics the
// kernel), every way of asking for a capture is dropped with 503, and says why so the web page can show it.
func TestScreenShotDroppedUntilTheUIIsOnScreen(t *testing.T) {
	dev := newMockDevice()
	dev.uiNotReady = true
	s := newTestServer(t, Options{Device: dev})

	// A picture cached before must not be served either.
	screenShotMu.Lock()
	screenShotCache, screenShotTime = []byte("png"), time.Now()
	screenShotMu.Unlock()
	t.Cleanup(func() {
		screenShotMu.Lock()
		screenShotCache, screenShotTime = nil, time.Time{}
		screenShotMu.Unlock()
	})

	for _, path := range []string{"/api/screen", "/api/screen/shot", "/api/screen/capture"} {
		rr := httptest.NewRecorder()
		s.Handler().ServeHTTP(rr, httptest.NewRequest(http.MethodGet, path, nil))
		if rr.Code != http.StatusServiceUnavailable {
			t.Fatalf("GET %s: status %d, want 503 while the UI is not on screen", path, rr.Code)
		}
		if rr.Header().Get("Retry-After") == "" {
			t.Fatalf("GET %s: no Retry-After header", path)
		}
		var body struct {
			UIStarting bool `json:"ui_starting"`
		}
		if err := json.Unmarshal(rr.Body.Bytes(), &body); err != nil || !body.UIStarting {
			t.Fatalf("GET %s: body %q, want ui_starting true", path, rr.Body.String())
		}
	}
}
