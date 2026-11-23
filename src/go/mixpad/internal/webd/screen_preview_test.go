package webd

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

var fakePNG = []byte("\x89PNG fake picture")

// previewFiles points the preview picture at a temporary file and shortens the wait for it.
func previewFiles(t *testing.T) string {
	t.Helper()
	oldPath, oldWait := previewPNGPath, previewWait
	previewPNGPath = filepath.Join(t.TempDir(), "preview.png")
	previewWait = 300 * time.Millisecond
	t.Cleanup(func() { previewPNGPath, previewWait = oldPath, oldWait })
	return previewPNGPath
}

func previewRequest(t *testing.T, s *Server, method, body string) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(method, "/api/screen/preview", strings.NewReader(body))
	rec := httptest.NewRecorder()
	s.handleScreenPreview(rec, req)
	return rec
}

func TestScreenPreviewSendsADraftWidgetAndEndsIt(t *testing.T) {
	path := previewFiles(t)
	dev := newMockDevice()
	dev.previewPNG = fakePNG
	s := newTestServer(t, Options{Device: dev})

	slot := `{"entity_id":"sensor.kitchen_pm25","widget_type":"sensor","size":"medium","title":"Kitchen","accent":"sky"}`
	if rec := previewRequest(t, s, http.MethodPost, `{"slot":`+slot+`}`); rec.Code != http.StatusOK {
		t.Fatalf("POST: %d %s", rec.Code, rec.Body.String())
	}
	// The local light has no entity.
	if rec := previewRequest(t, s, http.MethodPost, `{"slot":{"widget_type":"main_switch","size":"small","accent":"#FF9500"}}`); rec.Code != http.StatusOK {
		t.Fatalf("local light POST: %d %s", rec.Code, rec.Body.String())
	}
	// The picture the UI drew is served as a PNG.
	rec := previewRequest(t, s, http.MethodGet, "")
	if rec.Code != http.StatusOK || rec.Header().Get("Content-Type") != "image/png" || !bytes.Equal(rec.Body.Bytes(), fakePNG) {
		t.Fatalf("GET: %d %q %q", rec.Code, rec.Header().Get("Content-Type"), rec.Body.String())
	}
	if rec := previewRequest(t, s, http.MethodDelete, ""); rec.Code != http.StatusOK {
		t.Fatalf("DELETE: %d %s", rec.Code, rec.Body.String())
	}
	if _, err := os.Stat(path); err == nil {
		t.Error("DELETE must remove the picture")
	}
	if rec := previewRequest(t, s, http.MethodGet, ""); rec.Code != http.StatusNotFound {
		t.Errorf("GET after DELETE: got %d, want 404", rec.Code)
	}
	if len(dev.previews) != 3 {
		t.Fatalf("device got %d calls, want 3: %q", len(dev.previews), dev.previews)
	}
	if dev.previews[0] != slot {
		t.Errorf("the slot was not passed through as sent: %q", dev.previews[0])
	}
	if dev.previews[2] != "" {
		t.Errorf("DELETE must send an empty slot, got %q", dev.previews[2])
	}
}

func TestScreenPreviewIsHeldToTheRulesOfASavedWidget(t *testing.T) {
	previewFiles(t)
	dev := newMockDevice()
	s := newTestServer(t, Options{Device: dev})
	for name, body := range map[string]string{
		"no slot":        `{}`,
		"null slot":      `{"slot":null}`,
		"not JSON":       `nope`,
		"unknown type":   `{"slot":{"widget_type":"bogus","size":"small"}}`,
		"unknown size":   `{"slot":{"widget_type":"sensor","size":"huge"}}`,
		"bad accent":     `{"slot":{"widget_type":"sensor","size":"small","accent":"neon_green"}}`,
		"title too long": `{"slot":{"widget_type":"sensor","size":"small","title":"` + strings.Repeat("x", 41) + `"}}`,
	} {
		if rec := previewRequest(t, s, http.MethodPost, body); rec.Code != http.StatusBadRequest {
			t.Errorf("%s: got %d, want 400 (%s)", name, rec.Code, rec.Body.String())
		}
	}
	if len(dev.previews) != 0 {
		t.Errorf("a refused widget must not reach the screen: %q", dev.previews)
	}
	if rec := previewRequest(t, s, http.MethodPatch, ""); rec.Code != http.StatusMethodNotAllowed {
		t.Errorf("PATCH: got %d, want 405", rec.Code)
	}
	// Too big for a widget.
	big := `{"slot":{"widget_type":"sensor","size":"small","title":"` + strings.Repeat("x", 5000) + `"}}`
	if rec := previewRequest(t, s, http.MethodPost, big); rec.Code != http.StatusBadRequest {
		t.Errorf("oversize body: got %d, want 400", rec.Code)
	}
}

func TestScreenPreviewReportsAScreenThatIsNotThere(t *testing.T) {
	previewFiles(t)
	dev := newMockDevice()
	dev.previewErr = http.ErrServerClosed
	s := newTestServer(t, Options{Device: dev})
	if rec := previewRequest(t, s, http.MethodPost, `{"slot":{"widget_type":"main_switch","size":"small"}}`); rec.Code != http.StatusServiceUnavailable {
		t.Errorf("got %d, want 503", rec.Code)
	}
}

func TestScreenPreviewTimesOutWhenTheScreenDrawsNothing(t *testing.T) {
	previewFiles(t)
	dev := newMockDevice() // accepts the draft but never writes a picture
	s := newTestServer(t, Options{Device: dev})
	if rec := previewRequest(t, s, http.MethodPost, `{"slot":{"widget_type":"main_switch","size":"small"}}`); rec.Code != http.StatusGatewayTimeout {
		t.Errorf("got %d, want 504", rec.Code)
	}
}

func TestScreenPreviewDoesNotServeAStalePicture(t *testing.T) {
	path := previewFiles(t)
	if err := os.WriteFile(path, []byte("old"), 0o644); err != nil {
		t.Fatal(err)
	}
	dev := newMockDevice() // never draws the new one
	s := newTestServer(t, Options{Device: dev})
	if rec := previewRequest(t, s, http.MethodPost, `{"slot":{"widget_type":"main_switch","size":"small"}}`); rec.Code != http.StatusGatewayTimeout {
		t.Errorf("got %d, want 504: the old picture must not answer a new request", rec.Code)
	}
}
