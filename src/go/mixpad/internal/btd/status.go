package btd

import (
	"encoding/json"
	"os"
	"time"
)

// ProxyStatus is what btproxy writes to its -status-file every 5 s.
type ProxyStatus struct {
	Updated     int64   `json:"updated"` // Unix seconds
	Version     string  `json:"version"`
	Clients     int     `json:"clients"` // API clients: Home Assistant, and our own later
	Connections int     `json:"connections"`
	AdvertRate  float64 `json:"advert_rate"`
	ScanFailed  bool    `json:"scan_failed"`
}

// ReadProxyStatus reads the status file. It returns false when there is none, it does not parse, or it is older
// than statusStale: a btproxy that hung or was killed leaves an old file.
func ReadProxyStatus(path string, now time.Time) (ProxyStatus, bool) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return ProxyStatus{}, false
	}
	var st ProxyStatus
	if err := json.Unmarshal(raw, &st); err != nil || st.Updated == 0 {
		return ProxyStatus{}, false
	}
	if now.Sub(time.Unix(st.Updated, 0)) > statusStale {
		return ProxyStatus{}, false
	}
	return st, true
}
