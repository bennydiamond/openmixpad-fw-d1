package webd

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"net"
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

type blockedEntry struct {
	Address string `json:"address"`
	Name    string `json:"name,omitempty"`
	Note    string `json:"note,omitempty"`
}

type blockedMeta struct {
	Name string `json:"name,omitempty"`
	Note string `json:"note,omitempty"`
}

func parseAdvDenyList(raw string) []string {
	if strings.TrimSpace(raw) == "" {
		return []string{}
	}
	var out []string
	for _, part := range strings.Split(raw, ",") {
		p := strings.TrimSpace(part)
		if p != "" {
			out = append(out, p)
		}
	}
	if out == nil {
		return []string{}
	}
	return out
}

func parseAdvDenyMeta(raw string) map[string]blockedMeta {
	out := map[string]blockedMeta{}
	if strings.TrimSpace(raw) == "" {
		return out
	}
	var obj map[string]json.RawMessage
	if err := json.Unmarshal([]byte(raw), &obj); err != nil {
		return out
	}
	for k, v := range obj {
		k = strings.ToUpper(strings.TrimSpace(k))
		if k == "" {
			continue
		}
		var m blockedMeta
		if err := json.Unmarshal(v, &m); err == nil {
			m.Name = strings.TrimSpace(m.Name)
			m.Note = strings.TrimSpace(m.Note)
			if m.Name != "" || m.Note != "" {
				out[k] = m
			}
			continue
		}
		var s string
		if err := json.Unmarshal(v, &s); err == nil {
			s = strings.TrimSpace(s)
			if s != "" {
				out[k] = blockedMeta{Note: s}
			}
		}
	}
	return out
}

func normalizeBlockTarget(raw string) (string, bool) {
	s := strings.TrimSpace(raw)
	if _, err := net.ParseMAC(s); err == nil {
		return strings.ToUpper(s), true
	}
	low := strings.ToLower(s)
	if strings.HasPrefix(low, "ibeacon:") || strings.HasPrefix(low, "eddystone:") || strings.HasPrefix(low, "altbeacon:") {
		if !strings.ContainsAny(low, ", \t\r\n") {
			return low, true
		}
	}
	return "", false
}

func blockTargetKeys(d btd.NearbyDevice) []string {
	keys := []string{strings.ToUpper(d.Address)}
	if d.IBeacon != nil {
		keys = append(keys, strings.ToUpper(fmt.Sprintf("ibeacon:%s:%d:%d", d.IBeacon.UUID, d.IBeacon.Major, d.IBeacon.Minor)))
		keys = append(keys, strings.ToUpper(fmt.Sprintf("ibeacon:%s", d.IBeacon.UUID)))
	}
	if d.EddystoneUID != "" {
		keys = append(keys, strings.ToUpper("eddystone:"+d.EddystoneUID))
	}
	if d.AltBeacon != "" {
		keys = append(keys, strings.ToUpper("altbeacon:"+d.AltBeacon))
	}
	return keys
}

func buildBlockedEntries(cfg map[string]string, nearby []btd.NearbyDevice) []blockedEntry {
	deny := parseAdvDenyList(cfg["adv_deny"])
	meta := parseAdvDenyMeta(cfg["adv_deny_notes"])
	names := make(map[string]string, len(nearby))
	for _, d := range nearby {
		if d.Name != "" {
			for _, k := range blockTargetKeys(d) {
				names[k] = d.Name
			}
		}
	}
	out := make([]blockedEntry, 0, len(deny))
	for _, entry := range deny {
		key := strings.ToUpper(entry)
		m := meta[key]
		name := m.Name
		if live := names[key]; live != "" {
			name = live
		}
		out = append(out, blockedEntry{
			Address: entry,
			Name:    name,
			Note:    m.Note,
		})
	}
	return out
}

func (s *Server) handleBluetoothDevices(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	snap, err := s.dev.GetBluetoothDevices()
	if err != nil {
		writeError(w, http.StatusServiceUnavailable, err.Error())
		return
	}
	cfg, ok := s.dev.GetConfigNamespace("bluetooth")
	if ok && len(snap.Nearby) > 0 && cfg["adv_deny"] != "" {
		meta := parseAdvDenyMeta(cfg["adv_deny_notes"])
		names := make(map[string]string, len(snap.Nearby))
		for _, d := range snap.Nearby {
			if d.Name != "" {
				for _, k := range blockTargetKeys(d) {
					names[k] = d.Name
				}
			}
		}
		changed := false
		for _, entry := range parseAdvDenyList(cfg["adv_deny"]) {
			key := strings.ToUpper(entry)
			if live := names[key]; live != "" && meta[key].Name != live {
				m := meta[key]
				m.Name = live
				meta[key] = m
				changed = true
			}
		}
		if changed {
			updated := make(map[string]string, len(cfg)+1)
			for k, v := range cfg {
				updated[k] = v
			}
			b, _ := json.Marshal(meta)
			updated["adv_deny_notes"] = string(b)
			if err := s.dev.SetConfigNamespace("bluetooth", updated); err == nil {
				cfg = updated
			}
		}
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, map[string]any{
		"nearby":  snap.Nearby,
		"blocked": buildBlockedEntries(cfg, snap.Nearby),
	})
}

func (s *Server) handleBluetoothBlock(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	var req struct {
		Address string `json:"address"`
		Blocked bool   `json:"blocked"`
		Name    string `json:"name"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	addr, ok := normalizeBlockTarget(req.Address)
	if !ok {
		writeError(w, http.StatusBadRequest, "invalid block target")
		return
	}
	metaKey := strings.ToUpper(addr)

	var nearby []btd.NearbyDevice
	if snap, err := s.dev.GetBluetoothDevices(); err == nil {
		nearby = snap.Nearby
	}

	rawCfg, _ := s.dev.GetConfigNamespace("bluetooth")
	cfg := make(map[string]string, len(rawCfg)+2)
	for k, v := range rawCfg {
		cfg[k] = v
	}

	cur := parseAdvDenyList(cfg["adv_deny"])
	var next []string
	found := false
	for _, entry := range cur {
		if strings.EqualFold(entry, addr) {
			if req.Blocked && !found {
				next = append(next, addr)
				found = true
			}
			continue
		}
		next = append(next, entry)
	}
	if req.Blocked && !found {
		next = append(next, addr)
	}
	if next == nil {
		next = []string{}
	}
	cfg["adv_deny"] = strings.Join(next, ", ")

	meta := parseAdvDenyMeta(cfg["adv_deny_notes"])
	if !req.Blocked {
		delete(meta, metaKey)
	} else {
		name := strings.TrimSpace(req.Name)
		if name == "" {
			for _, d := range nearby {
				if d.Name != "" {
					for _, k := range blockTargetKeys(d) {
						if k == metaKey {
							name = d.Name
							break
						}
					}
				}
				if name != "" {
					break
				}
			}
		}
		if name != "" {
			m := meta[metaKey]
			m.Name = name
			meta[metaKey] = m
		}
	}
	for _, entry := range next {
		key := strings.ToUpper(entry)
		for _, d := range nearby {
			if d.Name != "" && meta[key].Name != d.Name {
				matched := false
				for _, k := range blockTargetKeys(d) {
					if k == key {
						matched = true
						break
					}
				}
				if matched {
					m := meta[key]
					m.Name = d.Name
					meta[key] = m
					break
				}
			}
		}
	}
	if len(meta) == 0 {
		cfg["adv_deny_notes"] = ""
	} else {
		b, _ := json.Marshal(meta)
		cfg["adv_deny_notes"] = string(b)
	}

	if err := s.dev.SetConfigNamespace("bluetooth", cfg); err != nil {
		writeError(w, http.StatusBadGateway, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":             true,
		"adv_deny":       cfg["adv_deny"],
		"adv_deny_notes": cfg["adv_deny_notes"],
		"blocked":        buildBlockedEntries(cfg, nearby),
	})
}

func (s *Server) handleBluetoothBlockNote(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	var req struct {
		Address string `json:"address"`
		Note    string `json:"note"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	addr := strings.ToUpper(strings.TrimSpace(req.Address))
	if addr == "" {
		writeError(w, http.StatusBadRequest, "missing address")
		return
	}
	note := strings.TrimSpace(req.Note)
	if len(note) > 120 {
		note = note[:120]
	}

	var nearby []btd.NearbyDevice
	if snap, err := s.dev.GetBluetoothDevices(); err == nil {
		nearby = snap.Nearby
	}

	rawCfg, _ := s.dev.GetConfigNamespace("bluetooth")
	cfg := make(map[string]string, len(rawCfg)+1)
	for k, v := range rawCfg {
		cfg[k] = v
	}
	meta := parseAdvDenyMeta(cfg["adv_deny_notes"])
	m := meta[addr]
	m.Note = note
	if m.Name == "" {
		for _, d := range nearby {
			if strings.EqualFold(d.Address, addr) && d.Name != "" {
				m.Name = d.Name
				break
			}
		}
	}
	if m.Name == "" && m.Note == "" {
		delete(meta, addr)
	} else {
		meta[addr] = m
	}
	if len(meta) == 0 {
		cfg["adv_deny_notes"] = ""
	} else {
		b, _ := json.Marshal(meta)
		cfg["adv_deny_notes"] = string(b)
	}
	if err := s.dev.SetConfigNamespace("bluetooth", cfg); err != nil {
		writeError(w, http.StatusBadGateway, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":             true,
		"adv_deny_notes": cfg["adv_deny_notes"],
		"blocked":        buildBlockedEntries(cfg, nearby),
	})
}
