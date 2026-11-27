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

	slot := `{"entity_id":"sensor.kitchen_pm25","widget_type":"ha_sensor","size":"medium","title":"Kitchen","accent":"sky"}`
	if rec := previewRequest(t, s, http.MethodPost, `{"slot":`+slot+`}`); rec.Code != http.StatusOK {
		t.Fatalf("POST: %d %s", rec.Code, rec.Body.String())
	}
	// The local light uses openmixpad.light + local_control.
	if rec := previewRequest(t, s, http.MethodPost, `{"slot":{"entity_id":"openmixpad.light","widget_type":"local_control","size":"small","accent":"#FF9500"}}`); rec.Code != http.StatusOK {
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
		"unknown size":   `{"slot":{"widget_type":"ha_sensor","size":"huge"}}`,
		"bad accent":     `{"slot":{"widget_type":"ha_sensor","size":"small","accent":"neon_green"}}`,
		"title too long": `{"slot":{"widget_type":"ha_sensor","size":"small","title":"` + strings.Repeat("x", 41) + `"}}`,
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
	big := `{"slot":{"widget_type":"ha_sensor","size":"small","title":"` + strings.Repeat("x", 5000) + `"}}`
	if rec := previewRequest(t, s, http.MethodPost, big); rec.Code != http.StatusBadRequest {
		t.Errorf("oversize body: got %d, want 400", rec.Code)
	}
}

func TestScreenPreviewReportsAScreenThatIsNotThere(t *testing.T) {
	previewFiles(t)
	dev := newMockDevice()
	dev.previewErr = http.ErrServerClosed
	s := newTestServer(t, Options{Device: dev})
	if rec := previewRequest(t, s, http.MethodPost, `{"slot":{"entity_id":"openmixpad.light","widget_type":"local_control","size":"small"}}`); rec.Code != http.StatusServiceUnavailable {
		t.Errorf("got %d, want 503", rec.Code)
	}
}

func TestScreenPreviewTimesOutWhenTheScreenDrawsNothing(t *testing.T) {
	previewFiles(t)
	dev := newMockDevice() // accepts the draft but never writes a picture
	s := newTestServer(t, Options{Device: dev})
	if rec := previewRequest(t, s, http.MethodPost, `{"slot":{"entity_id":"openmixpad.light","widget_type":"local_control","size":"small"}}`); rec.Code != http.StatusGatewayTimeout {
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
	if rec := previewRequest(t, s, http.MethodPost, `{"slot":{"entity_id":"openmixpad.light","widget_type":"local_control","size":"small"}}`); rec.Code != http.StatusGatewayTimeout {
		t.Errorf("got %d, want 504: the old picture must not answer a new request", rec.Code)
	}
}

func TestScreenPreviewChecksColourRules(t *testing.T) {
	previewFiles(t)
	dev := newMockDevice()
	dev.previewPNG = fakePNG
	s := newTestServer(t, Options{Device: dev})
	good := `{"slot":{"widget_type":"ha_sensor","size":"small","entity_id":"sensor.pm","colors":{"bands":[{"color":"emerald"},{"at":12,"color":"rose"}],"tint":true}}}`
	if rec := previewRequest(t, s, http.MethodPost, good); rec.Code != http.StatusOK {
		t.Fatalf("a valid colour rule: %d %s", rec.Code, rec.Body.String())
	}
	bad := `{"slot":{"widget_type":"ha_sensor","size":"small","entity_id":"sensor.pm","colors":{"bands":[{"color":"emerald"},{"at":12,"color":"rose"},{"at":3,"color":"sky"}]}}}`
	if rec := previewRequest(t, s, http.MethodPost, bad); rec.Code != http.StatusBadRequest {
		t.Errorf("bands out of order: %d, want 400", rec.Code)
	}
}

func TestScreenPreviewCarriesTheStateOfItsEntity(t *testing.T) {
	previewFiles(t)
	dev := newMockDevice()
	dev.previewPNG = fakePNG
	s := newTestServer(t, Options{Device: dev})
	s.haEntities = map[string]HAEntityInfo{
		"air_quality.home": {EntityID: "air_quality.home", Name: "Home", State: "14", Unit: "µg/m³"},
	}
	post := func(entity string) {
		t.Helper()
		body := `{"slot":{"widget_type":"ha_sensor","size":"small","entity_id":"` + entity + `"}}`
		if rec := previewRequest(t, s, http.MethodPost, body); rec.Code != http.StatusOK {
			t.Fatalf("POST %s: %d %s", entity, rec.Code, rec.Body.String())
		}
	}
	post("air_quality.home")
	// A draft is drawn with the entity's state even though no page shows it; without it the card says "Not in HA allowlist".
	if got := dev.previewEnts[0]; !strings.Contains(got, `"air_quality.home"`) || !strings.Contains(got, `"14"`) {
		t.Errorf("the entity state did not travel with the draft: %q", got)
	}
	post("sensor.unknown")
	if got := dev.previewEnts[1]; got != "" {
		t.Errorf("an entity Home Assistant has not reported must send nothing, got %q", got)
	}
	// The local light has no entity.
	if rec := previewRequest(t, s, http.MethodPost, `{"slot":{"entity_id":"openmixpad.light","widget_type":"local_control","size":"small"}}`); rec.Code != http.StatusOK {
		t.Fatalf("local light: %d", rec.Code)
	}
	if got := dev.previewEnts[2]; got != "" {
		t.Errorf("the local light must send no entity, got %q", got)
	}
}

func TestColourCatalogueIsServed(t *testing.T) {
	s := newTestServer(t, Options{Device: newMockDevice()})
	rec := httptest.NewRecorder()
	s.handleColourCatalogue(rec, httptest.NewRequest(http.MethodGet, "/api/ha/colour-catalogue", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"binary_sensor"`) || !strings.Contains(rec.Body.String(), `"binary_wording"`) {
		t.Fatalf("%d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	s.handleColourCatalogue(rec, httptest.NewRequest(http.MethodPost, "/api/ha/colour-catalogue", nil))
	if rec.Code != http.StatusMethodNotAllowed {
		t.Errorf("POST: %d, want 405", rec.Code)
	}
}

func TestScreenPreviewChecksColourStates(t *testing.T) {
	previewFiles(t)
	dev := newMockDevice()
	dev.previewPNG = fakePNG
	s := newTestServer(t, Options{Device: dev})
	good := `{"slot":{"widget_type":"ha_sensor","size":"small","entity_id":"binary_sensor.door","colors":{"states":{"on":"rose","off":"emerald"},"tint":true}}}`
	if rec := previewRequest(t, s, http.MethodPost, good); rec.Code != http.StatusOK {
		t.Fatalf("a valid state colour: %d %s", rec.Code, rec.Body.String())
	}
	for name, body := range map[string]string{
		"unavailable":        `{"slot":{"widget_type":"ha_sensor","size":"small","entity_id":"binary_sensor.door","colors":{"states":{"unavailable":"rose"}}}}`,
		"a made-up state":    `{"slot":{"widget_type":"ha_sensor","size":"small","entity_id":"binary_sensor.door","colors":{"states":{"ajar":"rose"}}}}`,
		"states on a number": `{"slot":{"widget_type":"ha_sensor","size":"small","entity_id":"number.n","colors":{"states":{"on":"rose"}}}}`,
	} {
		if rec := previewRequest(t, s, http.MethodPost, body); rec.Code != http.StatusBadRequest {
			t.Errorf("%s: %d, want 400", name, rec.Code)
		}
	}
}
