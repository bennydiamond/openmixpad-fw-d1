package webd

import (
	"errors"
	"io/fs"
	"net/http"
	"os"
	"strings"

	"mixpad/internal/btd"
)

// handleBluetooth serves mixpad_btd's state for the Bluetooth tab. Its settings go through /api/config/bluetooth.
func (s *Server) handleBluetooth(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	writeJSON(w, http.StatusOK, s.dev.GetBluetooth())
}

// handleBluetoothKey serves btproxy's API encryption key, which Home Assistant asks for when it adds the proxy.
// The setup hotspot's console asks for no password, so the key is not given out there.
func (s *Server) handleBluetoothKey(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	if s.isAPModeActive() {
		writeError(w, http.StatusForbidden, "the encryption key is not shown on the setup hotspot")
		return
	}
	path := s.o.BTProxyKeyPath
	if path == "" {
		path = btd.DefaultKeyFile
	}
	raw, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		writeError(w, http.StatusNotFound, "no key yet: it is made when the proxy first starts")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, "cannot read the key")
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, map[string]string{"key": strings.TrimSpace(string(raw))})
}
