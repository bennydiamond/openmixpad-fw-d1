package webd

import (
	"bufio"
	"compress/gzip"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"io/fs"
	"log"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func newTestServer(t *testing.T, o Options) *Server {
	t.Helper()
	if o.Log == nil {
		o.Log = log.New(io.Discard, "", 0)
	}
	subFS, err := fs.Sub(embeddedStatic, "static")
	if err != nil {
		t.Fatal(err)
	}
	var indexETag string
	if b, err := fs.ReadFile(subFS, "index.html"); err == nil {
		sum := sha256.Sum256(b)
		indexETag = `"` + hex.EncodeToString(sum[:8]) + `"`
	}
	if o.Device == nil {
		o.Device = newMockDevice()
	}
	s := &Server{
		o:         o,
		dev:       o.Device,
		mux:       http.NewServeMux(),
		staticFS:  subFS,
		indexETag: indexETag,
		clients:   make(map[chan sseEvent]struct{}),
		startedAt: time.Now(),
	}
	s.registerRoutes()
	s.handler = s.buildMiddlewareChain(s.mux)
	return s
}

func TestParseSyslogLine(t *testing.T) {
	line := "Nov  8 14:14:25 mixpad-d1 daemon.notice mixpad_configd[6405]: on system bus as org.mixpad.Config"
	e := parseSyslogLine(line)
	if e.Timestamp != "Nov  8 14:14:25" {
		t.Fatalf("unexpected timestamp: %q", e.Timestamp)
	}
	if e.Hostname != "mixpad-d1" {
		t.Fatalf("unexpected hostname: %q", e.Hostname)
	}
	if e.Facility != "daemon" || e.Severity != "notice" {
		t.Fatalf("unexpected facility.severity: %s.%s", e.Facility, e.Severity)
	}
	if e.Tag != "mixpad_configd" || e.PID != "6405" {
		t.Fatalf("unexpected tag/pid: %q[%q]", e.Tag, e.PID)
	}
	if e.Message != "on system bus as org.mixpad.Config" {
		t.Fatalf("unexpected message: %q", e.Message)
	}
}

func TestReadLastLogEntries(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "messages")
	content := "Nov  8 14:14:25 mixpad-d1 daemon.info mixpad_dimmerd[6438]: loaded config from org.mixpad.Config\n" +
		"Nov  8 14:14:26 mixpad-d1 daemon.notice mixpad_buttond[6497]: on system bus as org.mixpad.Button\n"
	if err := os.WriteFile(p, []byte(content), 0644); err != nil {
		t.Fatal(err)
	}

	entries := readLastLogEntries(p, 10)
	if len(entries) != 2 {
		t.Fatalf("expected 2 entries, got %d", len(entries))
	}
	if entries[0].Tag != "mixpad_buttond" || entries[0].Severity != "notice" {
		t.Fatalf("unexpected first entry: %+v", entries[0])
	}
	if entries[1].Tag != "mixpad_dimmerd" || entries[1].Severity != "info" {
		t.Fatalf("unexpected second entry: %+v", entries[1])
	}
}

func TestGzipAndETagAndDiskWebRoot(t *testing.T) {
	webRoot := t.TempDir()
	s := newTestServer(t, Options{WebRoot: webRoot})

	// 1. Embedded index.html with gzip + ETag
	req := httptest.NewRequest(http.MethodGet, "/", nil)
	req.Header.Set("Accept-Encoding", "gzip")
	rr := httptest.NewRecorder()
	s.Handler().ServeHTTP(rr, req)

	if rr.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d", rr.Code)
	}
	if rr.Header().Get("Content-Encoding") != "gzip" {
		t.Fatalf("expected gzip Content-Encoding, got %q", rr.Header().Get("Content-Encoding"))
	}
	if rr.Header().Get("X-Content-Type-Options") != "nosniff" {
		t.Fatalf("missing security header")
	}
	etag := rr.Header().Get("ETag")
	if etag == "" {
		t.Fatalf("expected ETag header")
	}
	zr, err := gzip.NewReader(rr.Body)
	if err != nil {
		t.Fatal(err)
	}
	body, err := io.ReadAll(zr)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(body), "MixPad D1") {
		t.Fatalf("unexpected index body")
	}

	// 2. Conditional 304 Not Modified via ETag
	req304 := httptest.NewRequest(http.MethodGet, "/", nil)
	req304.Header.Set("If-None-Match", etag)
	rr304 := httptest.NewRecorder()
	s.Handler().ServeHTTP(rr304, req304)
	if rr304.Code != http.StatusNotModified {
		t.Fatalf("expected 304 Not Modified, got %d", rr304.Code)
	}

	// 3. Disk override in WebRoot takes precedence over embedded asset
	customFile := filepath.Join(webRoot, "custom.txt")
	if err := os.WriteFile(customFile, []byte("hello from /oem/www"), 0644); err != nil {
		t.Fatal(err)
	}
	reqCustom := httptest.NewRequest(http.MethodGet, "/custom.txt", nil)
	rrCustom := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrCustom, reqCustom)
	if rrCustom.Code != http.StatusOK || !strings.Contains(rrCustom.Body.String(), "hello from /oem/www") {
		t.Fatalf("expected disk override content, got %d %q", rrCustom.Code, rrCustom.Body.String())
	}
}

func TestBasicAuthAndHealthz(t *testing.T) {
	s := newTestServer(t, Options{BasicAuth: "admin:secret123"})

	// /healthz bypasses auth for probe checks
	reqH := httptest.NewRequest(http.MethodGet, "/healthz", nil)
	rrH := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrH, reqH)
	if rrH.Code != http.StatusOK {
		t.Fatalf("expected /healthz 200 without auth, got %d", rrH.Code)
	}

	// / without auth -> 401
	reqUnauth := httptest.NewRequest(http.MethodGet, "/", nil)
	rrUnauth := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrUnauth, reqUnauth)
	if rrUnauth.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401, got %d", rrUnauth.Code)
	}

	// / with valid Basic Auth -> 200
	reqAuth := httptest.NewRequest(http.MethodGet, "/", nil)
	reqAuth.SetBasicAuth("admin", "secret123")
	rrAuth := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrAuth, reqAuth)
	if rrAuth.Code != http.StatusOK {
		t.Fatalf("expected 200 with auth, got %d", rrAuth.Code)
	}
}

func TestWebSocketAndRESTInfoSensors(t *testing.T) {
	s := newTestServer(t, Options{})
	ts := httptest.NewServer(s.Handler())
	defer ts.Close()

	// 1. GET /api/info
	resInfo, err := http.Get(ts.URL + "/api/info")
	if err != nil {
		t.Fatal(err)
	}
	defer resInfo.Body.Close()
	if resInfo.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 on /api/info, got %d", resInfo.StatusCode)
	}
	var info map[string]any
	if err := json.NewDecoder(resInfo.Body).Decode(&info); err != nil {
		t.Fatal(err)
	}
	if info["model"] != "MixPad D1" {
		t.Fatalf("unexpected model: %v", info["model"])
	}

	// 2. GET /api/sensors
	resSens, err := http.Get(ts.URL + "/api/sensors")
	if err != nil {
		t.Fatal(err)
	}
	defer resSens.Body.Close()
	if resSens.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 on /api/sensors, got %d", resSens.StatusCode)
	}

	// 3. Connect to /api/ws over raw TCP and test RFC 6455 upgrade + RPC command
	conn := ts.Listener.Addr().String()
	wsNet, err := net.Dial("tcp", conn)
	if err != nil {
		t.Fatal(err)
	}
	defer wsNet.Close()

	handshake := "GET /api/ws HTTP/1.1\r\n" +
		"Host: " + conn + "\r\n" +
		"Upgrade: websocket\r\n" +
		"Connection: Upgrade\r\n" +
		"Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n" +
		"Sec-WebSocket-Version: 13\r\n\r\n"
	if _, err := wsNet.Write([]byte(handshake)); err != nil {
		t.Fatal(err)
	}

	brw := bufio.NewReadWriter(bufio.NewReader(wsNet), bufio.NewWriter(wsNet))
	resp, err := http.ReadResponse(brw.Reader, nil)
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != http.StatusSwitchingProtocols {
		t.Fatalf("expected 101 Switching Protocols, got %d", resp.StatusCode)
	}

	clientWS := &wsConn{conn: wsNet, rw: brw}
	// First frame from server is the initial state snapshot
	_, initFrame, err := clientWS.readMessage()
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(initFrame), `"type":"state"`) {
		t.Fatalf("expected initial state frame, got %s", string(initFrame))
	}

	// Send an unmasked/masked ping RPC command
	if err := clientWS.writeJSON(map[string]any{"id": 42, "cmd": "ping"}); err != nil {
		t.Fatal(err)
	}
	_, replyFrame, err := clientWS.readMessage()
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(replyFrame), `"id":42`) || !strings.Contains(string(replyFrame), `"pong"`) {
		t.Fatalf("unexpected RPC reply frame: %s", string(replyFrame))
	}
}

func TestEnergyAndDisplayAndStorageMetrics(t *testing.T) {
	// 1. Test normalizePowerMeter with energy
	energy := map[string]any{
		"EnergyTodayKwh":     0.125,
		"EnergyYesterdayKwh": 0.350,
		"EnergyTotalKwh":     12.450,
		"EnergyTodayWh":      125.0,
	}
	dim := map[string]any{
		"VoltageRms":  uint32(120),
		"PowerWatts":  uint32(60),
		"RelayClosed": true,
	}
	pm := normalizePowerMeter(dim, energy)
	if pm["energy_today_kwh"] != 0.125 {
		t.Fatalf("expected 0.125 today kWh, got %v", pm["energy_today_kwh"])
	}
	if pm["energy_total_kwh"] != 12.450 {
		t.Fatalf("expected 12.450 total kWh, got %v", pm["energy_total_kwh"])
	}
	if pm["power_factor"] != 1.0 {
		t.Fatalf("expected 1.0 PF, got %v", pm["power_factor"])
	}

	// 2. Test collectDisplayHardware fields
	dh := collectDisplayHardware()
	if _, ok := dh["brightness_pct"]; !ok {
		t.Fatalf("expected brightness_pct in display hardware")
	}
	if _, ok := dh["brightness"]; !ok {
		t.Fatalf("expected brightness in display hardware")
	}
	if _, ok := dh["state"]; !ok {
		t.Fatalf("expected state in display hardware")
	}
	if _, ok := dh["brightness_255"]; ok {
		t.Fatalf("display.brightness_255 should be removed")
	}
	if _, ok := dh["bl_power"]; ok {
		t.Fatalf("display.bl_power should be removed")
	}
	if _, ok := dh["backlight_blanked"]; ok {
		t.Fatalf("display.backlight_blanked should be removed")
	}
	if _, ok := dh["powered"]; ok {
		t.Fatalf("display.powered should be removed")
	}

	// 3. Test collectStorageMetrics
	summary, mounts := collectStorageMetrics()
	if summary == nil || mounts == nil {
		t.Fatalf("unexpected nil storage return")
	}
}

func TestWiFiEndpoints(t *testing.T) {
	s := newTestServer(t, Options{})
	defer s.Close()

	// 1. GET /api/wifi/status
	req := httptest.NewRequest(http.MethodGet, "/api/wifi/status", nil)
	rr := httptest.NewRecorder()
	s.Handler().ServeHTTP(rr, req)
	if rr.Code != http.StatusOK {
		t.Fatalf("GET /api/wifi/status failed: status %d", rr.Code)
	}
	var status map[string]any
	if err := json.Unmarshal(rr.Body.Bytes(), &status); err != nil {
		t.Fatalf("failed to decode wifi status: %v", err)
	}
	if status["connected"] != true || status["ssid"] != "MockWiFi" {
		t.Fatalf("unexpected status values: %v", status)
	}

	// 2. GET /api/wifi/scan
	reqScan := httptest.NewRequest(http.MethodGet, "/api/wifi/scan?refresh=1", nil)
	rrScan := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrScan, reqScan)
	if rrScan.Code != http.StatusOK {
		t.Fatalf("GET /api/wifi/scan failed: status %d", rrScan.Code)
	}
	var nets []map[string]any
	if err := json.Unmarshal(rrScan.Body.Bytes(), &nets); err != nil {
		t.Fatalf("failed to decode scan results: %v", err)
	}
	if len(nets) != 2 || nets[0]["ssid"] != "MockWiFi" {
		t.Fatalf("unexpected scan results: %v", nets)
	}

	// 3. POST /api/wifi/connect empty SSID -> 400
	reqConnErr := httptest.NewRequest(http.MethodPost, "/api/wifi/connect", strings.NewReader(`{"ssid":"","password":"123"}`))
	reqConnErr.Header.Set("Content-Type", "application/json")
	rrConnErr := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrConnErr, reqConnErr)
	if rrConnErr.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 on empty ssid, got %d", rrConnErr.Code)
	}

	// 4. POST /api/wifi/connect valid SSID -> 200
	reqConnOk := httptest.NewRequest(http.MethodPost, "/api/wifi/connect", strings.NewReader(`{"ssid":"MyNewNetwork","password":"secretpassword"}`))
	reqConnOk.Header.Set("Content-Type", "application/json")
	rrConnOk := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrConnOk, reqConnOk)
	if rrConnOk.Code != http.StatusOK {
		t.Fatalf("expected 200 on valid ssid, got %d", rrConnOk.Code)
	}
}

func TestScreenShotEndpoint(t *testing.T) {
	s := newTestServer(t, Options{})

	// 1. GET /api/screen returns 200 and image/png
	req := httptest.NewRequest(http.MethodGet, "/api/screen", nil)
	rr := httptest.NewRecorder()
	s.Handler().ServeHTTP(rr, req)
	if rr.Code != http.StatusOK {
		t.Fatalf("GET /api/screen failed: status %d", rr.Code)
	}
	if ct := rr.Header().Get("Content-Type"); ct != "image/png" {
		t.Fatalf("expected Content-Type image/png, got %q", ct)
	}
	if rr.Body.Len() == 0 {
		t.Fatalf("expected non-empty image body")
	}

	// 2. GET /api/screen/shot returns 200 and image/png
	reqShot := httptest.NewRequest(http.MethodGet, "/api/screen/shot", nil)
	rrShot := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrShot, reqShot)
	if rrShot.Code != http.StatusOK {
		t.Fatalf("GET /api/screen/shot failed: status %d", rrShot.Code)
	}
	if ct := rrShot.Header().Get("Content-Type"); ct != "image/png" {
		t.Fatalf("expected Content-Type image/png, got %q", ct)
	}
}

func TestScreenCommandAndClickEndpoints(t *testing.T) {
	s := newTestServer(t, Options{})

	// 1. POST /api/screen navigation command
	reqNav := httptest.NewRequest(http.MethodPost, "/api/screen", strings.NewReader(`{"command":"settings"}`))
	reqNav.Header.Set("Content-Type", "application/json")
	rrNav := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrNav, reqNav)
	if rrNav.Code != http.StatusOK {
		t.Fatalf("POST /api/screen settings failed: %d: %s", rrNav.Code, rrNav.Body.String())
	}

	// 2. POST /api/screen click coordinate
	reqClick := httptest.NewRequest(http.MethodPost, "/api/screen", strings.NewReader(`{"command":"click","x":85,"y":160}`))
	reqClick.Header.Set("Content-Type", "application/json")
	rrClick := httptest.NewRecorder()
	s.Handler().ServeHTTP(rrClick, reqClick)
	if rrClick.Code != http.StatusOK {
		t.Fatalf("POST /api/screen click failed: %d: %s", rrClick.Code, rrClick.Body.String())
	}
}


