// Package webd implements the MixPad D1 HTTP + Server-Sent Events (SSE)
// control, sensor telemetry, and configuration REST API + web console
// backed by the System D-Bus and Linux hardware sysfs interfaces.
package webd

import (
	"bufio"
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"embed"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"io/fs"
	"log"
	"math"
	"net"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/buttond"
	"mixpad/internal/configd"
	"mixpad/internal/coordinator"
	"mixpad/internal/dimmerd"
	"mixpad/internal/logx"
)

//go:embed static/*
var embeddedStatic embed.FS

const maxRequestBodyBytes = 64 * 1024 // 64 KiB

// Options configures the web daemon.
type Options struct {
	Bus        string
	WebRoot    string // Optional disk override directory (e.g. "/oem/www")
	BasicAuth  string // Optional "user:password" for HTTP Basic Auth
	LogPath    string
	ScreenSock string
	Log        *log.Logger
}

// Server bridges HTTP/REST/SSE clients (including Home Assistant) to the MixPad D-Bus services and hardware sensors.
type Server struct {
	o         Options
	conn      *dbus.Conn
	mux       *http.ServeMux
	handler   http.Handler
	staticFS  fs.FS
	indexETag string

	mu      sync.Mutex
	clients map[chan sseEvent]struct{}

	btnMu              sync.RWMutex
	lastButtonGesture  string
	lastButtonDuration uint32
	lastButtonTime     time.Time
	pressCount         uint32

	reqTotal  atomic.Uint64
	reqErrors atomic.Uint64
	sseActive atomic.Int64
	startedAt time.Time
}

type sseEvent struct {
	Event string
	Data  []byte
}

// New creates and initializes a new webd Server connected to D-Bus.
func New(ctx context.Context, o Options) (*Server, error) {
	if o.Log == nil {
		o.Log = log.Default()
	}
	if o.WebRoot == "" {
		o.WebRoot = "/oem/www"
	}
	if o.LogPath == "" {
		o.LogPath = "/var/log/messages"
	}
	if o.ScreenSock == "" {
		o.ScreenSock = "/tmp/mixpad_screen.sock"
	}

	var conn *dbus.Conn
	var err error
	if o.Bus == "session" {
		conn, err = dbus.ConnectSessionBus()
	} else {
		conn, err = dbus.ConnectSystemBus()
	}
	if err != nil {
		return nil, fmt.Errorf("connect dbus: %w", err)
	}

	subFS, err := fs.Sub(embeddedStatic, "static")
	if err != nil {
		_ = conn.Close()
		return nil, fmt.Errorf("embedded static fs: %w", err)
	}

	var indexETag string
	if b, err := fs.ReadFile(subFS, "index.html"); err == nil {
		sum := sha256.Sum256(b)
		indexETag = `"` + hex.EncodeToString(sum[:8]) + `"`
	}

	s := &Server{
		o:         o,
		conn:      conn,
		mux:       http.NewServeMux(),
		staticFS:  subFS,
		indexETag: indexETag,
		clients:   make(map[chan sseEvent]struct{}),
		startedAt: time.Now(),
	}
	s.registerRoutes()
	s.handler = s.buildMiddlewareChain(s.mux)

	if err := s.subscribeSignals(ctx); err != nil {
		_ = conn.Close()
		return nil, err
	}
	if syslogVals, ok := configd.FetchNamespaceConn(conn, "syslog"); ok {
		if sev := syslogVals["max_severity"]; sev != "" {
			logx.SetMaxSeverity(sev)
		}
	}
	return s, nil
}

// Handler returns the production middleware-wrapped HTTP handler for the server.
func (s *Server) Handler() http.Handler {
	return s.handler
}

// Close closes the underlying D-Bus connection.
func (s *Server) Close() error {
	if s.conn != nil {
		return s.conn.Close()
	}
	return nil
}

func (s *Server) registerRoutes() {
	s.mux.HandleFunc("/", s.handleStatic)
	s.mux.HandleFunc("/healthz", s.handleHealthz)
	s.mux.HandleFunc("/metrics", s.handleMetrics)

	// Device discovery & unified state/sensor endpoints (Home Assistant ready)
	s.mux.HandleFunc("/api/info", s.handleInfo)
	s.mux.HandleFunc("/api/device", s.handleInfo)
	s.mux.HandleFunc("/api/state", s.handleState)
	s.mux.HandleFunc("/api/sensors", s.handleSensors)
	s.mux.HandleFunc("/api/events", s.handleEvents)
	s.mux.HandleFunc("/api/ws", s.handleWebSocket)

	// Entity control & status endpoints
	s.mux.HandleFunc("/api/dimmer", s.handleDimmer)
	s.mux.HandleFunc("/api/dimmer/action", s.handleDimmerAction)
	s.mux.HandleFunc("/api/display", s.handleDisplay)
	s.mux.HandleFunc("/api/button", s.handleButton)
	s.mux.HandleFunc("/api/screen", s.handleScreen)

	// Configuration & Syslog REST endpoints
	s.mux.HandleFunc("/api/config", s.handleConfigRoot)
	s.mux.HandleFunc("/api/config/", s.handleConfig)
	s.mux.HandleFunc("/api/logs", s.handleLogs)
}

// buildMiddlewareChain wraps the ServeMux with panic recovery, security headers,
// optional Basic Auth, request body size limits, write deadlines, gzip compression,
// and structured syslog access logging.
func (s *Server) buildMiddlewareChain(next http.Handler) http.Handler {
	h := s.withCompression(next)
	if s.o.BasicAuth != "" {
		h = s.withBasicAuth(h)
	}
	h = s.withLimitsAndSecurity(h)
	h = s.withAccessLog(h)
	h = s.withRecovery(h)
	return h
}

type statusRecorder struct {
	http.ResponseWriter
	status int
	bytes  int
}

func (r *statusRecorder) WriteHeader(code int) {
	r.status = code
	r.ResponseWriter.WriteHeader(code)
}

func (r *statusRecorder) Write(b []byte) (int, error) {
	if r.status == 0 {
		r.status = http.StatusOK
	}
	n, err := r.ResponseWriter.Write(b)
	r.bytes += n
	return n, err
}

func (r *statusRecorder) Flush() {
	if f, ok := r.ResponseWriter.(http.Flusher); ok {
		f.Flush()
	}
}

func (r *statusRecorder) Unwrap() http.ResponseWriter {
	return r.ResponseWriter
}

func (r *statusRecorder) Hijack() (net.Conn, *bufio.ReadWriter, error) {
	if hj, ok := r.ResponseWriter.(http.Hijacker); ok {
		return hj.Hijack()
	}
	return nil, nil, fmt.Errorf("hijacking unsupported")
}

func (s *Server) withRecovery(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if rec := recover(); rec != nil {
				s.reqErrors.Add(1)
				s.o.Log.Printf("error: panic in %s %s: %v", r.Method, r.URL.Path, rec)
				writeError(w, http.StatusInternalServerError, "internal server error")
			}
		}()
		next.ServeHTTP(w, r)
	})
}

func (s *Server) withAccessLog(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		s.reqTotal.Add(1)
		rec := &statusRecorder{ResponseWriter: w, status: http.StatusOK}
		next.ServeHTTP(rec, r)

		if (r.URL.Path == "/api/events" || r.URL.Path == "/api/ws") && rec.status < 400 {
			return
		}
		durMs := time.Since(start).Milliseconds()
		clientIP := r.RemoteAddr
		if host, _, err := net.SplitHostPort(clientIP); err == nil {
			clientIP = host
		}

		switch {
		case rec.status >= 500:
			s.reqErrors.Add(1)
			s.o.Log.Printf("error: http %s %s -> %d (%dB, %dms) from %s", r.Method, r.URL.Path, rec.status, rec.bytes, durMs, clientIP)
		case rec.status >= 400:
			s.reqErrors.Add(1)
			s.o.Log.Printf("warning: http %s %s -> %d (%dB, %dms) from %s", r.Method, r.URL.Path, rec.status, rec.bytes, durMs, clientIP)
		case r.Method != http.MethodGet && r.Method != http.MethodHead:
			s.o.Log.Printf("info: http %s %s -> %d (%dB, %dms) from %s", r.Method, r.URL.Path, rec.status, rec.bytes, durMs, clientIP)
		default:
			s.o.Log.Printf("debug: http %s %s -> %d (%dB, %dms) from %s", r.Method, r.URL.Path, rec.status, rec.bytes, durMs, clientIP)
		}
	})
}

func (s *Server) withLimitsAndSecurity(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("X-Frame-Options", "SAMEORIGIN")
		h.Set("Referrer-Policy", "same-origin")
		h.Set("Server", "mixpad_webd")

		if r.Body != nil && r.ContentLength != 0 {
			r.Body = http.MaxBytesReader(w, r.Body, maxRequestBodyBytes)
		}

		if r.URL.Path != "/api/events" && r.URL.Path != "/api/ws" {
			rc := http.NewResponseController(w)
			_ = rc.SetWriteDeadline(time.Now().Add(15 * time.Second))
		}

		next.ServeHTTP(w, r)
	})
}

func (s *Server) withBasicAuth(next http.Handler) http.Handler {
	user, pass, _ := strings.Cut(s.o.BasicAuth, ":")
	userBytes := []byte(user)
	passBytes := []byte(pass)

	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/healthz" {
			next.ServeHTTP(w, r)
			return
		}
		u, p, ok := r.BasicAuth()
		uMatch := subtle.ConstantTimeCompare([]byte(u), userBytes) == 1
		pMatch := subtle.ConstantTimeCompare([]byte(p), passBytes) == 1
		if !ok || !uMatch || !pMatch {
			w.Header().Set("WWW-Authenticate", `Basic realm="MixPad D1 Console", charset="UTF-8"`)
			writeError(w, http.StatusUnauthorized, "authentication required")
			return
		}
		next.ServeHTTP(w, r)
	})
}

type gzipResponseWriter struct {
	http.ResponseWriter
	gw          *gzip.Writer
	wroteHeader bool
}

func (g *gzipResponseWriter) WriteHeader(code int) {
	if !g.wroteHeader {
		g.wroteHeader = true
		g.Header().Del("Content-Length")
	}
	g.ResponseWriter.WriteHeader(code)
}

func (g *gzipResponseWriter) Write(b []byte) (int, error) {
	if !g.wroteHeader {
		if g.Header().Get("Content-Type") == "" {
			g.Header().Set("Content-Type", http.DetectContentType(b))
		}
		g.WriteHeader(http.StatusOK)
	}
	return g.gw.Write(b)
}

func (g *gzipResponseWriter) Flush() {
	_ = g.gw.Flush()
	if f, ok := g.ResponseWriter.(http.Flusher); ok {
		f.Flush()
	}
}

func (s *Server) withCompression(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/api/events" || r.URL.Path == "/api/ws" || !strings.Contains(r.Header.Get("Accept-Encoding"), "gzip") {
			next.ServeHTTP(w, r)
			return
		}
		w.Header().Set("Content-Encoding", "gzip")
		w.Header().Add("Vary", "Accept-Encoding")
		gw := gzip.NewWriter(w)
		defer gw.Close()

		gzw := &gzipResponseWriter{ResponseWriter: w, gw: gw}
		next.ServeHTTP(gzw, r)
	})
}

func (s *Server) subscribeSignals(ctx context.Context) error {
	rules := [][]dbus.MatchOption{
		{dbus.WithMatchObjectPath(coordinator.Path), dbus.WithMatchInterface(coordinator.Iface)},
		{dbus.WithMatchObjectPath(buttond.Path), dbus.WithMatchInterface(buttond.Iface)},
		{dbus.WithMatchObjectPath(configd.Path), dbus.WithMatchInterface(configd.Iface)},
		{dbus.WithMatchObjectPath(dimmerd.Path), dbus.WithMatchInterface(dimmerd.Iface)},
	}
	for _, r := range rules {
		if err := s.conn.AddMatchSignal(r...); err != nil {
			return fmt.Errorf("subscribe dbus signal: %w", err)
		}
	}

	sigCh := make(chan *dbus.Signal, 64)
	s.conn.Signal(sigCh)
	go func() {
		for {
			select {
			case <-ctx.Done():
				s.conn.RemoveSignal(sigCh)
				return
			case sig, ok := <-sigCh:
				if !ok {
					return
				}
				if sig != nil {
					s.handleDBusSignal(sig)
				}
			}
		}
	}()
	return nil
}

func (s *Server) handleDBusSignal(sig *dbus.Signal) {
	switch sig.Name {
	case coordinator.Iface + ".StateChanged":
		if len(sig.Body) >= 1 {
			if raw, ok := sig.Body[0].(map[string]dbus.Variant); ok {
				m := variantsToMap(raw)
				s.broadcast("dimmer", formatDimmerEntity(m))
			}
		}
	case buttond.Iface + ".StateChanged":
		if len(sig.Body) >= 1 {
			if raw, ok := sig.Body[0].(map[string]dbus.Variant); ok {
				s.broadcast("button", variantsToMap(raw))
			}
		}
	case buttond.Iface + ".Action":
		if len(sig.Body) >= 2 {
			gesture, _ := sig.Body[0].(string)
			dur, _ := sig.Body[1].(uint32)
			now := time.Now()
			s.btnMu.Lock()
			s.lastButtonGesture = gesture
			s.lastButtonDuration = dur
			s.lastButtonTime = now
			if gesture == "single_click" || gesture == "double_click" || gesture == "press" {
				s.pressCount++
			}
			s.btnMu.Unlock()

			s.broadcast("button", map[string]any{
				"LastGesture":           gesture,
				"DurationMs":            dur,
				"last_gesture":          gesture,
				"last_duration_ms":      dur,
				"last_gesture_time":     now.Format(time.RFC3339),
				"last_gesture_epoch_ms": now.UnixMilli(),
			})
		}
	case configd.Iface + ".NamespaceChanged":
		if len(sig.Body) >= 2 {
			ns, _ := sig.Body[0].(string)
			vals, _ := sig.Body[1].(map[string]string)
			if ns == "syslog" {
				if sev := vals["max_severity"]; sev != "" {
					logx.SetMaxSeverity(sev)
				}
			}
			if ns == "display" {
				s.broadcast("display", s.collectDisplayEntity(vals))
			}
			s.broadcast("config", map[string]any{
				"namespace": ns,
				"settings":  vals,
			})
		}
	case dimmerd.Iface + ".HardwareFault":
		if len(sig.Body) >= 2 {
			raw, _ := sig.Body[0].(uint32)
			status, _ := sig.Body[1].(string)
			s.broadcast("fault", map[string]any{
				"alarm_raw":    raw,
				"alarm_status": status,
			})
		}
	}
}

func (s *Server) broadcast(event string, payload any) {
	b, err := json.Marshal(payload)
	if err != nil {
		return
	}
	ev := sseEvent{Event: event, Data: b}
	s.mu.Lock()
	defer s.mu.Unlock()
	for ch := range s.clients {
		select {
		case ch <- ev:
		default:
		}
	}
}

func (s *Server) handleStatic(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}

	cleanPath := path.Clean("/" + r.URL.Path)
	relPath := strings.TrimPrefix(cleanPath, "/")
	if relPath == "" {
		relPath = "index.html"
	}

	if s.o.WebRoot != "" {
		diskPath := filepath.Join(s.o.WebRoot, filepath.FromSlash(relPath))
		if rel, err := filepath.Rel(s.o.WebRoot, diskPath); err == nil && !strings.HasPrefix(rel, "..") {
			if info, err := os.Stat(diskPath); err == nil && !info.IsDir() {
				w.Header().Set("Cache-Control", "no-cache")
				http.ServeFile(w, r, diskPath)
				return
			}
		}
	}

	f, err := s.staticFS.Open(relPath)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	defer f.Close()

	info, err := f.Stat()
	if err != nil || info.IsDir() {
		http.NotFound(w, r)
		return
	}

	if relPath == "index.html" && s.indexETag != "" {
		w.Header().Set("ETag", s.indexETag)
		if match := r.Header.Get("If-None-Match"); match != "" && strings.Contains(match, s.indexETag) {
			w.WriteHeader(http.StatusNotModified)
			return
		}
	}
	w.Header().Set("Cache-Control", "no-cache")

	if rs, ok := f.(io.ReadSeeker); ok {
		http.ServeContent(w, r, info.Name(), info.ModTime(), rs)
		return
	}
	b, err := io.ReadAll(f)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "failed to read static asset")
		return
	}
	http.ServeContent(w, r, info.Name(), info.ModTime(), bytes.NewReader(b))
}

func (s *Server) handleHealthz(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":          true,
		"uptime_sec":  int64(time.Since(s.startedAt).Seconds()),
		"sse_clients": s.sseActive.Load(),
	})
}

// handleInfo returns device discovery metadata for Home Assistant integrations.
func (s *Server) handleInfo(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	sys := collectSystemMetrics()
	deviceID, _ := sys["device_id"].(string)
	if deviceID == "" {
		h, _ := sys["hostname"].(string)
		if h == "" {
			h = "mixpad-d1"
		}
		deviceID = h
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"device_id":    deviceID,
		"hostname":     sys["hostname"],
		"manufacturer": "Orvibo",
		"model":        "MixPad D1",
		"hw_platform":  "Rockchip PX30/RK3326 (aarch64)",
		"sw_version":   "1.1.0",
		"mac_addr":     sys["mac_addr"],
		"ip_addr":      sys["ip_addr"],
		"ssid":         sys["ssid"],
		"capabilities": []string{
			"dimmer",
			"power_meter",
			"ambient_light",
			"physical_button",
			"display_backlight",
			"screen_orchestrator",
			"thermal_sensors",
			"websocket_rpc",
			"sse_events",
		},
		"endpoints": map[string]string{
			"info":    "/api/info",
			"state":   "/api/state",
			"sensors": "/api/sensors",
			"dimmer":  "/api/dimmer",
			"display": "/api/display",
			"button":  "/api/button",
			"screen":  "/api/screen",
			"config":  "/api/config",
			"logs":    "/api/logs",
			"ws":      "/api/ws",
			"events":  "/api/events",
			"metrics": "/metrics",
			"healthz": "/healthz",
		},
	})
}

// handleSensors returns all hardware and system sensor readings in normalized SI units
// alongside raw hardware units for Home Assistant polling or automation scripts.
func (s *Server) handleSensors(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	writeJSON(w, http.StatusOK, s.collectSensors())
}

func (s *Server) collectSensors() map[string]any {
	dim := s.fetchDimmerMap()
	btn := s.fetchButtonMap()
	energy := s.fetchEnergyMap()
	return s.buildSensorsMap(dim, btn, energy)
}

func (s *Server) buildSensorsMap(dim, btn, energy map[string]any) map[string]any {
	pressed, _ := btn["Pressed"].(bool)
	lastGesture, _ := btn["LastGesture"].(string)
	lastDur, _ := toFloat64(btn["LastDurationMs"])
	pressCount, _ := toFloat64(btn["PressCount"])

	s.btnMu.RLock()
	if s.lastButtonGesture != "" {
		lastGesture = s.lastButtonGesture
		lastDur = float64(s.lastButtonDuration)
	}
	btnTime := s.lastButtonTime
	localPressCount := s.pressCount
	s.btnMu.RUnlock()

	var timeStr string
	var epochMs int64
	var secAgo int64 = -1
	if !btnTime.IsZero() {
		timeStr = btnTime.Format(time.RFC3339)
		epochMs = btnTime.UnixMilli()
		secAgo = int64(time.Since(btnTime).Seconds())
	}

	return map[string]any{
		"power_meter":   normalizePowerMeter(dim, energy),
		"ambient_light": collectAmbientLight(),
		"thermal":       collectThermal(),
		"display":       collectDisplayHardware(),
		"button": map[string]any{
			"pressed":               pressed,
			"last_gesture":          lastGesture,
			"last_duration_ms":      int64(lastDur),
			"press_count":           int64(pressCount) + int64(localPressCount),
			"last_gesture_time":     timeStr,
			"last_gesture_epoch_ms": epochMs,
			"last_gesture_sec_ago":  secAgo,
		},
		"system": collectSystemMetrics(),
	}
}

// handleMetrics exposes Prometheus text-format metrics for Grafana Alloy / Prometheus scraping.
func (s *Server) handleMetrics(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	state := s.collectState()
	var buf strings.Builder

	writeMetric := func(name, mtype, help string, val any) {
		fmt.Fprintf(&buf, "# HELP %s %s\n# TYPE %s %s\n%s %v\n", name, help, name, mtype, name, val)
	}

	writeMetric("mixpad_http_requests_total", "counter", "Total HTTP requests served by mixpad_webd.", s.reqTotal.Load())
	writeMetric("mixpad_http_errors_total", "counter", "Total HTTP 4xx/5xx responses served by mixpad_webd.", s.reqErrors.Load())
	writeMetric("mixpad_sse_clients_active", "gauge", "Number of active Server-Sent Events subscribers.", s.sseActive.Load())

	if dim, ok := state["dimmer"].(map[string]any); ok {
		if v, ok := toFloat64(dim["Brightness"]); ok {
			writeMetric("mixpad_dimmer_brightness_pct", "gauge", "Current dimmer brightness percentage (0-100).", v)
		}
		if b, ok := dim["State"].(bool); ok {
			p := 0
			if b {
				p = 1
			}
			writeMetric("mixpad_dimmer_powered", "gauge", "Whether dimmer output is currently turned on (1=on, 0=off).", p)
		}
		if b, ok := dim["RelayClosed"].(bool); ok {
			rc := 0
			if b {
				rc = 1
			}
			writeMetric("mixpad_pl7211_relay_closed", "gauge", "PL7211 magnetic latching relay state (1=closed, 0=open).", rc)
		}
		if v, ok := toFloat64(dim["RawConductionStep"]); ok {
			writeMetric("mixpad_pl7211_conduction_step", "gauge", "PL7211 phase-cut conduction step (0-1024).", v)
		}
		if v, ok := toFloat64(dim["VoltageRms"]); ok {
			writeMetric("mixpad_pl7211_voltage_volts", "gauge", "PL7211 RMS AC line voltage in volts.", v)
		}
		if v, ok := toFloat64(dim["PowerWatts"]); ok {
			writeMetric("mixpad_pl7211_power_watts", "gauge", "PL7211 active load power in watts.", v)
		}
		if v, ok := toFloat64(dim["AlarmRaw"]); ok {
			writeMetric("mixpad_pl7211_alarm_raw", "gauge", "PL7211 hardware fault alarm bitmask.", v)
		}
	}

	if sensors, ok := state["sensors"].(map[string]any); ok {
		if pm, ok := sensors["power_meter"].(map[string]any); ok {
			if v, ok := toFloat64(pm["energy_today_kwh"]); ok {
				writeMetric("mixpad_energy_today_kwh", "gauge", "Daily energy consumption in kilowatt-hours (resets at midnight).", v)
			}
			if v, ok := toFloat64(pm["energy_total_kwh"]); ok {
				writeMetric("mixpad_energy_total_kwh", "counter", "Total lifetime energy consumption in kilowatt-hours.", v)
			}
			if v, ok := toFloat64(pm["apparent_power_va"]); ok {
				writeMetric("mixpad_power_apparent_volt_amperes", "gauge", "Apparent load power in volt-amperes.", v)
			}
			if v, ok := toFloat64(pm["power_factor"]); ok {
				writeMetric("mixpad_power_factor", "gauge", "Estimated power factor (0.0 to 1.0).", v)
			}
		}
		if als, ok := sensors["ambient_light"].(map[string]any); ok {
			if avail, _ := als["available"].(bool); avail {
				if v, ok := toFloat64(als["illuminance_lux"]); ok {
					writeMetric("mixpad_ambient_light_lux", "gauge", "Ambient light illuminance in lux (STK3311-X).", v)
				}
				if v, ok := toFloat64(als["raw_adc"]); ok {
					writeMetric("mixpad_ambient_light_raw", "gauge", "Ambient light raw 16-bit ADC count (STK3311-X).", v)
				}
			}
		}
		if therm, ok := sensors["thermal"].(map[string]any); ok {
			if v, ok := toFloat64(therm["soc_temp_c"]); ok {
				writeMetric("mixpad_soc_temperature_celsius", "gauge", "SoC thermal zone temperature in degrees Celsius.", v)
			}
			if v, ok := toFloat64(therm["gpu_temp_c"]); ok {
				writeMetric("mixpad_gpu_temperature_celsius", "gauge", "GPU thermal zone temperature in degrees Celsius.", v)
			}
		}
		if disp, ok := sensors["display"].(map[string]any); ok {
			if v, ok := toFloat64(disp["brightness_pct"]); ok {
				writeMetric("mixpad_display_brightness_pct", "gauge", "LCD backlight brightness percentage (0-100).", v)
			}
			if v, ok := toFloat64(disp["brightness"]); ok {
				writeMetric("mixpad_display_brightness", "gauge", "LCD backlight brightness (0-255).", v)
			}
			p := 0
			if s, ok := disp["state"].(string); ok && s == "ON" {
				p = 1
			}
			writeMetric("mixpad_display_powered", "gauge", "Whether LCD backlight is powered on (1=on, 0=off).", p)
		}
	}

	if sys, ok := state["system"].(map[string]any); ok {
		if v, ok := toFloat64(sys["uptime_sec"]); ok {
			writeMetric("mixpad_system_uptime_seconds", "counter", "System uptime in seconds.", v)
		}
		if v, ok := toFloat64(sys["mem_total_mb"]); ok {
			writeMetric("mixpad_system_memory_total_megabytes", "gauge", "Total system RAM in MiB.", v)
		}
		if v, ok := toFloat64(sys["mem_avail_mb"]); ok {
			writeMetric("mixpad_system_memory_available_megabytes", "gauge", "Available system RAM in MiB.", v)
		}
		if v, ok := toFloat64(sys["wifi_rssi_dbm"]); ok {
			writeMetric("mixpad_wifi_rssi_dbm", "gauge", "Wi-Fi signal strength (RSSI) in dBm.", v)
		}
		if v, ok := toFloat64(sys["wifi_signal_pct"]); ok {
			writeMetric("mixpad_wifi_signal_percent", "gauge", "Wi-Fi link quality / signal strength percent (0-100).", v)
		}
		if v, ok := toFloat64(sys["disk_total_mb"]); ok {
			writeMetric("mixpad_storage_userdata_total_megabytes", "gauge", "Total persistent storage on /userdata in MiB.", v)
		}
		if v, ok := toFloat64(sys["disk_avail_mb"]); ok {
			writeMetric("mixpad_storage_userdata_available_megabytes", "gauge", "Available persistent storage on /userdata in MiB.", v)
		}
		if v, ok := toFloat64(sys["disk_used_pct"]); ok {
			writeMetric("mixpad_storage_userdata_used_percent", "gauge", "Storage used percentage on /userdata (0-100).", v)
		}
	}

	w.Header().Set("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
	w.WriteHeader(http.StatusOK)
	_, _ = io.WriteString(w, buf.String())
}

func toFloat64(v any) (float64, bool) {
	switch x := v.(type) {
	case uint32:
		return float64(x), true
	case uint64:
		return float64(x), true
	case int:
		return float64(x), true
	case int32:
		return float64(x), true
	case int64:
		return float64(x), true
	case float64:
		return x, true
	default:
		return 0, false
	}
}

func (s *Server) fetchDimmerMap() map[string]any {
	if s.conn == nil {
		return map[string]any{}
	}
	var dimmerRaw map[string]dbus.Variant
	if err := s.conn.Object(coordinator.BusName, coordinator.Path).
		Call(coordinator.Iface+".GetState", 0).Store(&dimmerRaw); err == nil {
		return formatDimmerEntity(variantsToMap(dimmerRaw))
	} else if err := s.conn.Object(dimmerd.BusName, dimmerd.Path).
		Call(dimmerd.Iface+".GetState", 0).Store(&dimmerRaw); err == nil {
		return formatDimmerEntity(variantsToMap(dimmerRaw))
	}
	return map[string]any{}
}

func (s *Server) fetchButtonMap() map[string]any {
	if s.conn == nil {
		return map[string]any{}
	}
	var buttonRaw map[string]dbus.Variant
	if err := s.conn.Object(buttond.BusName, buttond.Path).
		Call(buttond.Iface+".GetState", 0).Store(&buttonRaw); err == nil {
		return variantsToMap(buttonRaw)
	}
	return map[string]any{}
}

func (s *Server) fetchEnergyMap() map[string]any {
	if s.conn != nil {
		var energyRaw map[string]dbus.Variant
		if err := s.conn.Object("org.mixpad.Energy", "/org/mixpad/Energy").
			Call("org.mixpad.Energy.GetState", 0).Store(&energyRaw); err == nil {
			return variantsToMap(energyRaw)
		}
	}
	// Fallback to reading /userdata/cfg/energy.json directly
	if b, err := os.ReadFile("/userdata/cfg/energy.json"); err == nil {
		var rec struct {
			Date              string  `json:"date"`
			EnergyTodayWh     float64 `json:"energy_today_wh"`
			EnergyYesterdayWh float64 `json:"energy_yesterday_wh"`
			EnergyTotalKWh    float64 `json:"energy_total_kwh"`
		}
		if err := json.Unmarshal(b, &rec); err == nil {
			return map[string]any{
				"EnergyTodayKwh":     roundFloat(rec.EnergyTodayWh/1000.0, 3),
				"EnergyTodayWh":      roundFloat(rec.EnergyTodayWh, 1),
				"EnergyYesterdayKwh": roundFloat(rec.EnergyYesterdayWh/1000.0, 3),
				"EnergyTotalKwh":     roundFloat(rec.EnergyTotalKWh, 3),
			}
		}
	}
	return map[string]any{}
}

func (s *Server) fetchAllConfig() map[string]map[string]string {
	if s.conn == nil {
		return map[string]map[string]string{}
	}
	var allCfg map[string]map[string]string
	if err := s.conn.Object(configd.BusName, configd.Path).
		Call(configd.Iface+".GetAllNamespaces", 0).Store(&allCfg); err == nil {
		return allCfg
	}
	return map[string]map[string]string{}
}

func (s *Server) collectDisplayEntity(dispCfg map[string]string) map[string]any {
	hw := collectDisplayHardware()
	if dispCfg == nil && s.conn != nil {
		dispCfg, _ = configd.FetchNamespaceConn(s.conn, "display")
	}
	if dispCfg != nil {
		hw["auto_brightness"] = dispCfg["auto_brightness"] == "true"
		hw["night_mode_enabled"] = dispCfg["night_mode_enabled"] == "true"
		hw["night_start"] = dispCfg["night_start"]
		hw["night_end"] = dispCfg["night_end"]
		if nb, err := strconv.Atoi(dispCfg["night_brightness"]); err == nil {
			hw["night_brightness"] = nb
		}
		if cb, err := strconv.Atoi(dispCfg["brightness"]); err == nil {
			hw["configured_brightness"] = cb
		}
	}
	return hw
}

func (s *Server) collectState() map[string]any {
	dim := s.fetchDimmerMap()
	btn := s.fetchButtonMap()
	energy := s.fetchEnergyMap()
	allCfg := s.fetchAllConfig()
	sensors := s.buildSensorsMap(dim, btn, energy)
	disp := s.collectDisplayEntity(allCfg["display"])

	return map[string]any{
		"dimmer":  dim,
		"button":  btn,
		"display": disp,
		"sensors": sensors,
		"config":  allCfg,
		"system":  sensors["system"],
	}
}

func (s *Server) handleState(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	writeJSON(w, http.StatusOK, s.collectState())
}

func (s *Server) handleEvents(w http.ResponseWriter, r *http.Request) {
	flusher, ok := w.(http.Flusher)
	if !ok {
		writeError(w, http.StatusInternalServerError, "streaming unsupported")
		return
	}

	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")
	w.Header().Set("X-Accel-Buffering", "no")

	ch := make(chan sseEvent, 32)
	s.mu.Lock()
	s.clients[ch] = struct{}{}
	s.mu.Unlock()
	s.sseActive.Add(1)
	defer func() {
		s.sseActive.Add(-1)
		s.mu.Lock()
		delete(s.clients, ch)
		s.mu.Unlock()
	}()

	if b, err := json.Marshal(s.collectState()); err == nil {
		_, _ = fmt.Fprintf(w, "event: state\ndata: %s\n\n", b)
		flusher.Flush()
	}

	ticker := time.NewTicker(5 * time.Second)
	defer ticker.Stop()

	for {
		select {
		case <-r.Context().Done():
			return
		case ev := <-ch:
			_, _ = fmt.Fprintf(w, "event: %s\ndata: %s\n\n", ev.Event, ev.Data)
			flusher.Flush()
		case <-ticker.C:
			sensors := s.collectSensors()
			if b, err := json.Marshal(sensors); err == nil {
				_, _ = fmt.Fprintf(w, "event: sensors\ndata: %s\n\n", b)
				flusher.Flush()
			}
			if b, err := json.Marshal(map[string]any{"system": sensors["system"], "sensors": sensors}); err == nil {
				_, _ = fmt.Fprintf(w, "event: state\ndata: %s\n\n", b)
				flusher.Flush()
			}
		}
	}
}

type dimmerControlRequest struct {
	Action        string  `json:"action"`
	State         string  `json:"state"`          // Home Assistant style: "ON" | "OFF" | "TOGGLE"
	Powered       *bool   `json:"powered"`        // Boolean style: true | false
	Value         *uint32 `json:"value"`          // Action style brightness (0..100)
	Brightness    *uint32 `json:"brightness"`     // Declarative brightness (0..100)
	Brightness255 *uint32 `json:"brightness_255"` // Home Assistant 0..255 brightness scale
	Delta         *int32  `json:"delta"`
	Mode          string  `json:"mode"`
	Curve         string  `json:"curve"`
}

// handleDimmer supports GET /api/dimmer (retrieve dimmer + power telemetry)
// and POST/PUT /api/dimmer (control dimmer using either Home Assistant light JSON or action JSON).
func (s *Server) handleDimmer(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet, http.MethodHead:
		dim := s.fetchDimmerMap()
		dim["power_meter"] = normalizePowerMeter(dim, s.fetchEnergyMap())
		writeJSON(w, http.StatusOK, dim)
	case http.MethodPost, http.MethodPut, http.MethodPatch:
		s.applyDimmerControl(w, r)
	default:
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (s *Server) handleDimmerAction(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost && r.Method != http.MethodPut {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	s.applyDimmerControl(w, r)
}

func (s *Server) applyDimmerControl(w http.ResponseWriter, r *http.Request) {
	if s.conn == nil {
		writeError(w, http.StatusServiceUnavailable, "dbus unavailable")
		return
	}
	var req dimmerControlRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid JSON payload")
		return
	}

	obj := s.conn.Object(coordinator.BusName, coordinator.Path)

	// 1. Explicit action style: {"action": "on"|"off"|"toggle"|"brightness"|"step"|"mode"|"curve"|"reset_chip", ...}
	if req.Action != "" {
		var call *dbus.Call
		switch strings.ToLower(req.Action) {
		case "on", "turn_on":
			call = obj.Call(coordinator.Iface+".TurnOn", 0)
		case "off", "turn_off":
			call = obj.Call(coordinator.Iface+".TurnOff", 0)
		case "toggle":
			call = obj.Call(coordinator.Iface+".Toggle", 0)
		case "brightness", "set_brightness":
			val := uint32(0)
			if req.Value != nil {
				val = *req.Value
			} else if req.Brightness != nil {
				val = *req.Brightness
			}
			call = obj.Call(coordinator.Iface+".SetBrightness", 0, val)
		case "step", "step_brightness":
			delta := int32(0)
			if req.Delta != nil {
				delta = *req.Delta
			}
			call = obj.Call(coordinator.Iface+".StepBrightness", 0, delta)
		case "mode", "set_mode":
			call = obj.Call(coordinator.Iface+".SetMode", 0, req.Mode)
		case "curve", "set_curve":
			call = obj.Call(coordinator.Iface+".SetCurve", 0, req.Curve)
		case "reset_chip":
			call = obj.Call(coordinator.Iface+".ResetChip", 0)
		default:
			writeError(w, http.StatusBadRequest, "unknown dimmer action: "+req.Action)
			return
		}
		if call.Err != nil {
			writeError(w, http.StatusBadRequest, call.Err.Error())
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "dimmer": s.fetchDimmerMap()})
		return
	}

	// 2. Declarative / Home Assistant light entity style:
	// {"state": "ON"|"OFF"|"TOGGLE", "brightness": 75, "brightness_255": 191, "mode": "dimmer", "curve": "logarithmic"}
	if req.Mode != "" {
		if call := obj.Call(coordinator.Iface+".SetMode", 0, req.Mode); call.Err != nil {
			writeError(w, http.StatusBadRequest, call.Err.Error())
			return
		}
	}
	if req.Curve != "" {
		if call := obj.Call(coordinator.Iface+".SetCurve", 0, req.Curve); call.Err != nil {
			writeError(w, http.StatusBadRequest, call.Err.Error())
			return
		}
	}

	var targetPct *uint32
	if req.Brightness != nil {
		v := *req.Brightness
		if v > 100 {
			v = 100
		}
		targetPct = &v
	} else if req.Brightness255 != nil {
		v255 := *req.Brightness255
		if v255 > 255 {
			v255 = 255
		}
		pct := uint32(math.Round(float64(v255) * 100.0 / 255.0))
		targetPct = &pct
	} else if req.Value != nil {
		v := *req.Value
		if v > 100 {
			v = 100
		}
		targetPct = &v
	}

	stateUpper := strings.ToUpper(strings.TrimSpace(req.State))
	if req.Powered != nil {
		if *req.Powered {
			stateUpper = "ON"
		} else {
			stateUpper = "OFF"
		}
	}

	switch stateUpper {
	case "OFF":
		if call := obj.Call(coordinator.Iface+".TurnOff", 0); call.Err != nil {
			writeError(w, http.StatusBadRequest, call.Err.Error())
			return
		}
	case "TOGGLE":
		if call := obj.Call(coordinator.Iface+".Toggle", 0); call.Err != nil {
			writeError(w, http.StatusBadRequest, call.Err.Error())
			return
		}
	case "ON":
		if targetPct != nil {
			if call := obj.Call(coordinator.Iface+".SetBrightness", 0, *targetPct); call.Err != nil {
				writeError(w, http.StatusBadRequest, call.Err.Error())
				return
			}
		} else {
			if call := obj.Call(coordinator.Iface+".TurnOn", 0); call.Err != nil {
				writeError(w, http.StatusBadRequest, call.Err.Error())
				return
			}
		}
	default:
		if targetPct != nil {
			if call := obj.Call(coordinator.Iface+".SetBrightness", 0, *targetPct); call.Err != nil {
				writeError(w, http.StatusBadRequest, call.Err.Error())
				return
			}
		} else if req.Delta != nil {
			if call := obj.Call(coordinator.Iface+".StepBrightness", 0, *req.Delta); call.Err != nil {
				writeError(w, http.StatusBadRequest, call.Err.Error())
				return
			}
		} else if req.Mode == "" && req.Curve == "" {
			writeError(w, http.StatusBadRequest, "no dimmer action or state specified")
			return
		}
	}

	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "dimmer": s.fetchDimmerMap()})
}

// handleDisplay supports GET /api/display and POST/PUT /api/display to read or control
// the LCD BCT3220 backlight and display settings.
func (s *Server) handleDisplay(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet, http.MethodHead:
		writeJSON(w, http.StatusOK, s.collectDisplayEntity(nil))
	case http.MethodPost, http.MethodPut, http.MethodPatch:
		var req struct {
			State            string  `json:"state"` // "ON" | "OFF"
			Brightness       *uint32 `json:"brightness"`     // 0..255 (HA light brightness standard) or 0..100
			BrightnessPct    *uint32 `json:"brightness_pct"` // 0..100 percentage
			AutoBrightness   *bool   `json:"auto_brightness"`
			NightModeEnabled *bool   `json:"night_mode_enabled"`
			NightStart       string  `json:"night_start"`
			NightEnd         string  `json:"night_end"`
			NightBrightness  *uint32 `json:"night_brightness"`
			ScreenCommand    string  `json:"screen_command"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeError(w, http.StatusBadRequest, "invalid JSON payload")
			return
		}

		updates := map[string]string{}
		stateUpper := strings.ToUpper(strings.TrimSpace(req.State))

		if req.BrightnessPct != nil {
			v := *req.BrightnessPct
			if v > 100 {
				v = 100
			}
			updates["brightness"] = strconv.FormatUint(uint64(v), 10)
		} else if req.Brightness != nil {
			v := *req.Brightness
			var pct uint32
			if v > 100 {
				if v > 255 {
					v = 255
				}
				pct = uint32(math.Round(float64(v) * 100.0 / 255.0))
			} else {
				pct = v
			}
			updates["brightness"] = strconv.FormatUint(uint64(pct), 10)
		} else if stateUpper == "OFF" {
			updates["brightness"] = "0"
		} else if stateUpper == "ON" {
			hw := collectDisplayHardware()
			if curPct, _ := toFloat64(hw["brightness_pct"]); curPct == 0 {
				updates["brightness"] = "80"
			}
		}

		if req.AutoBrightness != nil {
			updates["auto_brightness"] = strconv.FormatBool(*req.AutoBrightness)
		}
		if req.NightModeEnabled != nil {
			updates["night_mode_enabled"] = strconv.FormatBool(*req.NightModeEnabled)
		}
		if req.NightStart != "" {
			updates["night_start"] = req.NightStart
		}
		if req.NightEnd != "" {
			updates["night_end"] = req.NightEnd
		}
		if req.NightBrightness != nil {
			updates["night_brightness"] = strconv.FormatUint(uint64(*req.NightBrightness), 10)
		}

		if len(updates) > 0 && s.conn != nil {
			var ok bool
			obj := s.conn.Object(configd.BusName, configd.Path)
			if err := obj.Call(configd.Iface+".Set", 0, "display", updates).Store(&ok); err != nil {
				writeError(w, http.StatusBadRequest, err.Error())
				return
			}
		}

		var screenResp string
		if strings.TrimSpace(req.ScreenCommand) != "" {
			resp, err := s.sendScreenCommand(req.ScreenCommand)
			if err != nil {
				writeError(w, http.StatusServiceUnavailable, err.Error())
				return
			}
			screenResp = resp
		}

		res := map[string]any{
			"ok":      true,
			"display": s.collectDisplayEntity(nil),
		}
		if screenResp != "" {
			res["screen_response"] = screenResp
		}
		writeJSON(w, http.StatusOK, res)
	default:
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

// handleButton returns physical button state and gesture timing settings.
func (s *Server) handleButton(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	btn := s.fetchButtonMap()
	if s.conn != nil {
		if cfg, ok := configd.FetchNamespaceConn(s.conn, "button"); ok {
			btn["config"] = cfg
		}
	}
	writeJSON(w, http.StatusOK, btn)
}

// handleConfigRoot returns all configuration namespaces on GET /api/config.
func (s *Server) handleConfigRoot(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	writeJSON(w, http.StatusOK, s.fetchAllConfig())
}

// handleConfig supports GET /api/config/<ns>, POST/PUT /api/config/<ns>, and POST /api/config/<ns>/reset.
func (s *Server) handleConfig(w http.ResponseWriter, r *http.Request) {
	trimmed := strings.TrimPrefix(r.URL.Path, "/api/config/")
	parts := strings.Split(strings.Trim(trimmed, "/"), "/")
	if len(parts) == 0 || parts[0] == "" {
		if r.Method == http.MethodGet || r.Method == http.MethodHead {
			writeJSON(w, http.StatusOK, s.fetchAllConfig())
			return
		}
		writeError(w, http.StatusBadRequest, "missing configuration namespace")
		return
	}
	if s.conn == nil {
		writeError(w, http.StatusServiceUnavailable, "dbus unavailable")
		return
	}
	ns := parts[0]
	obj := s.conn.Object(configd.BusName, configd.Path)

	switch r.Method {
	case http.MethodGet, http.MethodHead:
		var vals map[string]string
		if err := obj.Call(configd.Iface+".GetNamespace", 0, ns).Store(&vals); err != nil {
			writeError(w, http.StatusNotFound, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"namespace": ns,
			"settings":  vals,
		})
	case http.MethodPost, http.MethodPut, http.MethodPatch:
		if len(parts) == 2 && parts[1] == "reset" {
			var ok bool
			if err := obj.Call(configd.Iface+".ResetNamespace", 0, ns).Store(&ok); err != nil {
				writeError(w, http.StatusBadRequest, err.Error())
				return
			}
			vals, _ := configd.FetchNamespaceConn(s.conn, ns)
			writeJSON(w, http.StatusOK, map[string]any{"ok": ok, "namespace": ns, "settings": vals})
			return
		}

		var values map[string]string
		if err := json.NewDecoder(r.Body).Decode(&values); err != nil {
			writeError(w, http.StatusBadRequest, "invalid JSON key-value map")
			return
		}

		var ok bool
		if err := obj.Call(configd.Iface+".Set", 0, ns, values).Store(&ok); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		vals, _ := configd.FetchNamespaceConn(s.conn, ns)
		writeJSON(w, http.StatusOK, map[string]any{"ok": ok, "namespace": ns, "settings": vals})
	default:
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (s *Server) sendScreenCommand(cmd string) (string, error) {
	conn, err := net.DialTimeout("unix", s.o.ScreenSock, 2*time.Second)
	if err != nil {
		return "", fmt.Errorf("screen orchestrator unavailable: %w", err)
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(2 * time.Second))
	if _, err := fmt.Fprintf(conn, "%s\n", strings.TrimSpace(cmd)); err != nil {
		return "", err
	}
	buf := make([]byte, 256)
	n, _ := conn.Read(buf)
	return strings.TrimSpace(string(buf[:n])), nil
}

func (s *Server) handleScreen(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost && r.Method != http.MethodPut {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	var req struct {
		Command string `json:"command"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil || strings.TrimSpace(req.Command) == "" {
		writeError(w, http.StatusBadRequest, "missing screen command")
		return
	}

	resp, err := s.sendScreenCommand(req.Command)
	if err != nil {
		writeError(w, http.StatusServiceUnavailable, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":       true,
		"response": resp,
	})
}

// LogEntry represents a parsed syslog line from /var/log/messages.
type LogEntry struct {
	Timestamp string `json:"timestamp"`
	Hostname  string `json:"hostname"`
	Facility  string `json:"facility"`
	Severity  string `json:"severity"`
	Tag       string `json:"tag"`
	PID       string `json:"pid,omitempty"`
	Message   string `json:"message"`
}

func (s *Server) handleLogs(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	limit := 150
	if q := r.URL.Query().Get("limit"); q != "" {
		if n, err := strconv.Atoi(q); err == nil && n > 0 && n <= 1000 {
			limit = n
		}
	}
	tagFilter := strings.TrimSpace(r.URL.Query().Get("tag"))
	sevFilter := strings.TrimSpace(r.URL.Query().Get("severity"))

	entries := readLastLogEntries(s.o.LogPath, limit*2)
	if tagFilter != "" || sevFilter != "" {
		filtered := make([]LogEntry, 0, len(entries))
		for _, e := range entries {
			if tagFilter != "" && !strings.EqualFold(e.Tag, tagFilter) {
				continue
			}
			if sevFilter != "" && !strings.EqualFold(e.Severity, sevFilter) {
				continue
			}
			filtered = append(filtered, e)
		}
		entries = filtered
	}
	if len(entries) > limit {
		entries = entries[:limit]
	}
	writeJSON(w, http.StatusOK, map[string]any{"entries": entries})
}

func readLastLogEntries(path string, limit int) []LogEntry {
	f, err := os.Open(path)
	if err != nil {
		return []LogEntry{}
	}
	defer f.Close()

	var lines []string
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line != "" {
			lines = append(lines, line)
		}
	}
	if len(lines) > limit {
		lines = lines[len(lines)-limit:]
	}

	out := make([]LogEntry, 0, len(lines))
	for i := len(lines) - 1; i >= 0; i-- {
		out = append(out, parseSyslogLine(lines[i]))
	}
	return out
}

// parseSyslogLine parses BusyBox syslogd lines of the form:
// "Nov  8 14:14:25 mixpad-d1 daemon.notice mixpad_configd[6405]: on system bus as org.mixpad.Config"
func parseSyslogLine(line string) LogEntry {
	fields := strings.Fields(line)
	if len(fields) < 5 || len(line) < 16 {
		return LogEntry{Severity: "info", Tag: "system", Message: line}
	}
	ts := strings.TrimSpace(line[:15])
	rest := strings.TrimSpace(line[15:])
	parts := strings.SplitN(rest, " ", 4)
	if len(parts) < 3 {
		return LogEntry{Timestamp: ts, Severity: "info", Tag: "system", Message: rest}
	}
	host := parts[0]
	facSev := parts[1]
	facility := "daemon"
	severity := "info"
	if dot := strings.IndexByte(facSev, '.'); dot > 0 {
		facility = facSev[:dot]
		severity = facSev[dot+1:]
	}

	rem := strings.Join(parts[2:], " ")
	tag := "system"
	pid := ""
	msg := rem
	if colon := strings.Index(rem, ": "); colon > 0 {
		rawTag := rem[:colon]
		msg = rem[colon+2:]
		if br := strings.IndexByte(rawTag, '['); br > 0 && strings.HasSuffix(rawTag, "]") {
			tag = rawTag[:br]
			pid = rawTag[br+1 : len(rawTag)-1]
		} else {
			tag = rawTag
		}
	}

	return LogEntry{
		Timestamp: ts,
		Hostname:  host,
		Facility:  facility,
		Severity:  severity,
		Tag:       tag,
		PID:       pid,
		Message:   msg,
	}
}

func variantsToMap(in map[string]dbus.Variant) map[string]any {
	out := make(map[string]any, len(in))
	for k, v := range in {
		out[k] = v.Value()
	}
	return out
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]any{"error": msg})
}
