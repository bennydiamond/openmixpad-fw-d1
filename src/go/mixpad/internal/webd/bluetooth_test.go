package webd

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"mixpad/internal/btd"
)

func TestBluetoothDeviceEndpoints(t *testing.T) {
	srv := newTestServer(t, Options{})

	// Block a public MAC
	req := httptest.NewRequest(http.MethodPost, "/api/bluetooth/block", bytes.NewBufferString(`{"address":"AA:BB:CC:DD:EE:01","blocked":true}`))
	rec := httptest.NewRecorder()
	srv.mux.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("block status=%d body=%s", rec.Code, rec.Body.String())
	}

	// Set a custom note on the blocked MAC
	req = httptest.NewRequest(http.MethodPost, "/api/bluetooth/block/note", bytes.NewBufferString(`{"address":"AA:BB:CC:DD:EE:01","note":"Kitchen sensor"}`))
	rec = httptest.NewRecorder()
	srv.mux.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("block note status=%d body=%s", rec.Code, rec.Body.String())
	}

	// Get devices + blocked list (includes advertised name + custom note)
	req = httptest.NewRequest(http.MethodGet, "/api/bluetooth/devices", nil)
	rec = httptest.NewRecorder()
	srv.mux.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("devices status=%d body=%s", rec.Code, rec.Body.String())
	}
	var resp struct {
		Nearby  []btd.NearbyDevice `json:"nearby"`
		Blocked []blockedEntry     `json:"blocked"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	if len(resp.Nearby) != 1 || len(resp.Blocked) != 1 ||
		resp.Blocked[0].Address != "AA:BB:CC:DD:EE:01" ||
		resp.Blocked[0].Name != "Sensor Tag" ||
		resp.Blocked[0].Note != "Kitchen sensor" {
		t.Fatalf("unexpected devices response: %+v", resp)
	}

	// Unblock
	req = httptest.NewRequest(http.MethodPost, "/api/bluetooth/block", bytes.NewBufferString(`{"address":"AA:BB:CC:DD:EE:01","blocked":false}`))
	rec = httptest.NewRecorder()
	srv.mux.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("unblock status=%d body=%s", rec.Code, rec.Body.String())
	}
	var unblockResp struct {
		Blocked []blockedEntry `json:"blocked"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &unblockResp); err != nil || len(unblockResp.Blocked) != 0 {
		t.Fatalf("expected empty blocked list, got %s", rec.Body.String())
	}
}
