package webd

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

func TestBluetoothStatus(t *testing.T) {
	s := newTestServer(t, Options{})
	rec := httptest.NewRecorder()
	s.handler.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/bluetooth", nil))
	var got map[string]any
	if rec.Code != http.StatusOK || json.Unmarshal(rec.Body.Bytes(), &got) != nil || got["State"] != "running" {
		t.Fatalf("%d %s", rec.Code, rec.Body)
	}
}

// The key is served on the home network, refused on the password-less setup hotspot, and 404 before the first start.
func TestBluetoothKey(t *testing.T) {
	path := filepath.Join(t.TempDir(), "btproxy.key")
	ap := false
	s := newTestServer(t, Options{BTProxyKeyPath: path, IsAPMode: func() bool { return ap }})
	get := func() *httptest.ResponseRecorder {
		rec := httptest.NewRecorder()
		s.handler.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/bluetooth/key", nil))
		return rec
	}

	if rec := get(); rec.Code != http.StatusNotFound {
		t.Errorf("no key: %d", rec.Code)
	}
	os.WriteFile(path, []byte("c2VjcmV0c2VjcmV0c2VjcmV0c2VjcmV0c2VjcmV0MTI=\n"), 0o600)
	rec := get()
	var got map[string]string
	if rec.Code != http.StatusOK || json.Unmarshal(rec.Body.Bytes(), &got) != nil ||
		got["key"] != "c2VjcmV0c2VjcmV0c2VjcmV0c2VjcmV0c2VjcmV0MTI=" || rec.Header().Get("Cache-Control") != "no-store" {
		t.Errorf("%d %s", rec.Code, rec.Body)
	}
	ap = true
	if rec := get(); rec.Code != http.StatusForbidden {
		t.Errorf("hotspot: %d", rec.Code)
	}
}
