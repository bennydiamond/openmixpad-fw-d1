// Package webd implements the MixPad D1 HTTP + Server-Sent Events (SSE)
// control, sensor telemetry, and configuration REST API + web console.
// It is strictly decoupled from D-Bus and hardware sysfs, which are managed
// by the internal/device package.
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
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"io"
	"io/fs"
	"log"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"mixpad/internal/colourcat"
	"mixpad/internal/configd"
	"mixpad/internal/device"
	"mixpad/internal/logx"
	"mixpad/internal/media"
	"mixpad/internal/pl7211"
	"mixpad/internal/updatepkg"
)

//go:embed static/*
var embeddedStatic embed.FS

const maxRequestBodyBytes = 64 * 1024 // 64 KiB
const maxUpdateRequestBodyBytes = (512 << 20) + (1 << 20)

// LogEntry represents a structured syslog record parsed from /var/log/messages.
type LogEntry struct {
	Timestamp string `json:"timestamp"`
	Hostname  string `json:"hostname"`
	Facility  string `json:"facility"`
	Severity  string `json:"severity"`
	Tag       string `json:"tag"`
	PID       string `json:"pid,omitempty"`
	Message   string `json:"message"`
}

// Options configures the web daemon.
type Options struct {
	Device           device.Device // Optional custom device engine (e.g. for testing)
	Bus              string        // D-Bus address: "system" | "session" | address
	WebRoot          string        // Optional disk override directory (e.g. "/oem/www")
	BasicAuth        string        // Optional "user:password" for HTTP Basic Auth
	UpdateRoot       string        // Device root override for updater tests
	UpdaterBinary    string        // Optional override for /orb_data/recovery/mixpad_updater
	UpdateStatusPath string        // Optional override for /tmp/mixpad_update_status.json
	// ReleasesURL is where the device looks for releases; empty means GitHub.
	ReleasesURL    string
	LogPath        string           // Path to syslog file
	ScreenSock     string           // Path to mixpad_drm_view UNIX socket
	MediaStatePath string           // Optional override for /userdata/cfg/media.json
	MediaBackend   media.Backend    // Optional override for ALSA/ffmpeg backend (tests)
	IsAPMode       func() bool      // Optional AP-mode check override (tests)
	WiFiUp         func() bool      // Optional Wi-Fi link/station check override (tests)
	PWRecoveryStop func()           // Optional hook when 3-minute password recovery ends early (tests)
	Now            func() time.Time // Optional clock override (tests)
	SSHState       func() string    // Optional override of what the SSH server does now (tests)
	SSHApplyWait   time.Duration    // How long a change of the SSH access may take to apply (default 12 s)
	BTProxyKeyPath string           // Optional override for btproxy's key file (default /userdata/cfg/btproxy.key)
	LoopbackAddr   string           // Loopback HTTP address the video player reaches the HLS proxy on (default 127.0.0.1:8080)
	Log            *log.Logger      // Logger instance
}

// Server bridges HTTP/REST/SSE clients to the device engine.
type Server struct {
	o         Options
	dev       device.Device
	mux       *http.ServeMux
	handler   http.Handler
	staticFS  fs.FS
	indexETag string

	mu      sync.Mutex
	clients map[chan sseEvent]struct{}

	backupMu sync.Mutex
	backup   backupState

	updateMu       sync.Mutex
	pendingUpdate  string
	pendingVersion string
	pendingSHA256  string
	checkedRelease *updatepkg.ReleaseMetadata
	updateRunning  bool

	foundMu         sync.Mutex
	found           *updatepkg.PublishedRelease // the newest release of the channel, as last read
	foundBeta       bool                        // the channel it was read for
	foundByHand     bool                        // found with the regular check off
	updateCheckWake chan struct{}

	sensorMu sync.Mutex
	sensors  sensorHub // the periodic sensor frame shared by the WebSocket connections

	ha           haTracker // the Home Assistant integration's connections (ha.go)
	haEntitiesMu sync.RWMutex
	// uiRefs caches uiReferencedEntities until the ui namespace changes; nil means not loaded.
	uiRefsMu       sync.Mutex
	uiRefs         map[string]struct{}
	haEntities     map[string]HAEntityInfo
	haLocaleMu     sync.RWMutex
	haLocale       HALocale // the instance's locale, as the integration last reported it (ha.locale)
	haNotifyMu     sync.Mutex
	haNotifyActive int
	haNotifyCrit   int
	pictures       pictureStore  // scaled avatars of person entities (picture.go)
	picBase        haPictureBase // where Home Assistant serves them from
	media          *media.Manager
	camView        cameraView // what decides whether camera snapshots are refreshed (camera_refresh.go)

	reqTotal  atomic.Uint64
	reqErrors atomic.Uint64
	sseActive atomic.Int64
	startedAt time.Time

	sessionMu       sync.Mutex
	sessionSecret   []byte
	sessionsEnded   chan struct{} // closed when the sessions end (endSessions)
	pwRecoveryMu    sync.Mutex
	pwRecoveryUntil time.Time
	sshMu           sync.Mutex // held while the SSH access changes (ssh.go)
	authCheckMu     sync.Mutex // held while a password is checked (checkPassword)
	authFailMu      sync.Mutex
	authFails       map[string]authFailEntry
}

type sseEvent struct {
	Event string
	Data  []byte
}

// New creates and initializes a new webd Server.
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
	if o.UpdateRoot == "" {
		o.UpdateRoot = "/"
	}
	if o.UpdateStatusPath == "" {
		if o.UpdateRoot == "/" {
			o.UpdateStatusPath = "/tmp/mixpad_update_status.json"
		} else {
			o.UpdateStatusPath = filepath.Join(o.UpdateRoot, "tmp", "mixpad_update_status.json")
		}
	}

	dev := o.Device
	if dev == nil {
		var err error
		dev, err = device.NewManager(ctx, device.Options{
			Bus:        o.Bus,
			ScreenSock: o.ScreenSock,
			LogPath:    o.LogPath,
			Log:        o.Log,
		})
		if err != nil {
			return nil, fmt.Errorf("init device manager: %w", err)
		}
	}

	subFS, err := fs.Sub(embeddedStatic, "static")
	if err != nil {
		_ = dev.Close()
		return nil, fmt.Errorf("embedded static fs: %w", err)
	}

	var indexETag string
	if b, err := fs.ReadFile(subFS, "index.html"); err == nil {
		sum := sha256.Sum256(b)
		indexETag = `"` + hex.EncodeToString(sum[:8]) + `"`
	}

	s := &Server{
		o:         o,
		dev:       dev,
		mux:       http.NewServeMux(),
		staticFS:  subFS,
		indexETag: indexETag,
		clients:   make(map[chan sseEvent]struct{}),
		startedAt: time.Now(),
	}
	if err := s.endSessions(); err != nil {
		return nil, fmt.Errorf("init session secret: %w", err)
	}
	if dev == nil || o.MediaBackend != nil || o.MediaStatePath != "" {
		mediaStatePath := o.MediaStatePath
		if mediaStatePath == "" && o.UpdateRoot != "/" {
			mediaStatePath = filepath.Join(o.UpdateRoot, "userdata", "cfg", "media.json")
		}
		s.media = media.New(media.Options{
			StatePath: mediaStatePath,
			Backend:   o.MediaBackend,
			OnChange: func(st media.Status) {
				s.broadcast("media", st)
			},
		})
	} else if _, err := dev.GetMediaStatus(); err != nil {
		mediaStatePath := ""
		if o.UpdateRoot != "/" {
			mediaStatePath = filepath.Join(o.UpdateRoot, "userdata", "cfg", "media.json")
		}
		s.media = media.New(media.Options{
			StatePath: mediaStatePath,
			OnChange: func(st media.Status) {
				s.broadcast("media", st)
			},
		})
	}
	s.updateCheckWake = make(chan struct{}, 1)
	s.registerRoutes()
	s.handler = s.buildMiddlewareChain(s.mux)

	s.startEventForwarder(ctx)
	s.startCameraRefresh(ctx)
	s.startHAWiFiWatch(ctx)
	s.startUpdateCheck(ctx)

	if vals, ok := dev.GetConfigNamespace("syslog"); ok {
		if sev := vals["max_severity"]; sev != "" {
			logx.SetMaxSeverity(sev)
		}
	}
	if id, _ := s.haLink(); id != "" {
		dev.SetHAStatus(true, false)
	}
	return s, nil
}

// Handler returns the production middleware-wrapped HTTP handler.
func (s *Server) Handler() http.Handler {
	return s.handler
}

// Close closes the underlying device engine.
func (s *Server) Close() error {
	s.updateMu.Lock()
	if !s.updateRunning && s.pendingUpdate != "" {
		if err := os.Remove(s.pendingUpdate); err != nil && !errors.Is(err, os.ErrNotExist) {
			s.o.Log.Printf("warning: remove staged update %q: %v", s.pendingUpdate, err)
		}
		s.pendingUpdate = ""
		s.pendingVersion = ""
		s.pendingSHA256 = ""
	}
	s.updateMu.Unlock()
	if s.dev != nil {
		return s.dev.Close()
	}
	return nil
}

func (s *Server) startEventForwarder(ctx context.Context) {
	if s.dev == nil {
		return
	}
	ch, cancel := s.dev.Subscribe()
	go func() {
		defer cancel()
		for {
			select {
			case <-ctx.Done():
				return
			case ev, ok := <-ch:
				if !ok {
					return
				}
				s.camView.observe(ev)
				if ev.Type == "config" {
					if m, ok := ev.Data.(map[string]any); ok && m["namespace"] == "ui" {
						s.invalidateUIReferencedEntities()
					}
					if m, ok := ev.Data.(map[string]any); ok && m["namespace"] == "system" {
						// Here, not in the checker: it may be busy and see only the last of two quick toggles.
						if vals, ok := m["settings"].(map[string]string); ok && vals["update_check"] != "true" {
							s.dev.ResetUpdateNotice()
						}
						s.wakeUpdateCheck()
					}
				}
				if ev.Type == "ui_camera_stream" {
					if m, ok := ev.Data.(map[string]any); ok {
						id, _ := m["entity_id"].(string)
						s.requestCameraStream(id)
					}
					continue
				}
				if ev.Type == "ui_ha_action" {
					if m, ok := ev.Data.(map[string]any); ok {
						reqID, _ := m["req_id"].(string)
						id, _ := m["entity_id"].(string)
						svc, _ := m["service"].(string)
						dataJSON, _ := m["data_json"].(string)
						s.dispatchHAAction(reqID, id, svc, dataJSON)
					}
					continue
				}
				if ev.Type == "ui_ha_notify_event" {
					if m, ok := ev.Data.(map[string]any); ok {
						tag, _ := m["tag"].(string)
						action, _ := m["action"].(string)
						severity, _ := m["severity"].(string)
						s.dispatchHANotifyEvent(tag, action, severity)
					}
					continue
				}
				if ev.Type == "ui_ha_notify_state" {
					if m, ok := ev.Data.(map[string]any); ok {
						active, _ := m["active"].(int)
						critical, _ := m["critical"].(int)
						s.haNotifyMu.Lock()
						s.haNotifyActive = active
						s.haNotifyCrit = critical
						s.haNotifyMu.Unlock()
						s.broadcast("notifications", map[string]any{
							"active":   active,
							"critical": critical,
						})
					}
					continue
				}
				if ev.Type == "ui_media" {
					if m, ok := ev.Data.(map[string]any); ok && s.media != nil {
						action, _ := m["action"].(string)
						switch action {
						case "volume_set":
							if v, ok := m["volume_pct"].(uint32); ok {
								_, _ = s.media.SetVolume(float64(v) / 100.0)
							}
						case "volume_mute":
							if muted, ok := m["muted"].(bool); ok {
								_, _ = s.media.SetMuted(muted)
							}
						case "stop":
							_ = s.media.Stop()
						}
					}
					continue
				}
				if ev.Type == "config" {
					ev.Data = sanitizeConfigEvent(ev.Data)
				}
				s.broadcast(ev.Type, ev.Data)
			}
		}
	}()
}

func (s *Server) registerRoutes() {
	s.mux.HandleFunc("/", s.handleStatic)
	s.mux.HandleFunc("/healthz", s.handleHealthz)
	s.mux.HandleFunc("/api/health", s.handleHealthz)
	s.mux.HandleFunc("/metrics", s.handleMetrics)

	// Device discovery & unified state/sensor endpoints (Home Assistant ready)
	s.mux.HandleFunc("/api/info", s.handleInfo)
	s.mux.HandleFunc("/api/ha", s.handleHA)
	s.mux.HandleFunc("/api/ha/dissociate", s.handleHADissociate)
	s.mux.HandleFunc("/api/ha/request_icon", s.handleHARequestIcon)
	s.mux.HandleFunc(hlsPrefix, s.handleHLSProxy) // for the device's own video player (hls_proxy.go)
	s.mux.HandleFunc("/api/ha/entities", s.handleHAEntities)
	s.mux.HandleFunc("/api/ha/colour-catalogue", s.handleColourCatalogue)
	s.mux.HandleFunc("/api/ha/request_entities", s.handleHARequestEntities)
	s.mux.HandleFunc("/api/device", s.handleInfo)
	s.mux.HandleFunc("/api/state", s.handleState)
	s.mux.HandleFunc("/api/sensors", s.handleSensors)
	s.mux.HandleFunc("/api/events", s.handleEvents)
	s.mux.HandleFunc("/api/ws", s.handleWebSocket)

	// Entity control & status endpoints
	s.mux.HandleFunc("/api/dimmer", s.handleDimmer)
	s.mux.HandleFunc("/api/dimmer/action", s.handleDimmerAction)
	s.mux.HandleFunc("/api/dimmer/curves", s.handleDimmerCurves)
	s.mux.HandleFunc("/api/display", s.handleDisplay)
	s.mux.HandleFunc("/api/media", s.handleMedia)
	s.mux.HandleFunc("/api/button", s.handleButton)
	s.mux.HandleFunc("/api/screen", s.handleScreen)
	s.mux.HandleFunc("/api/screen/shot", s.handleScreenShot)
	s.mux.HandleFunc("/api/screen/preview", s.handleScreenPreview)
	s.mux.HandleFunc("/api/screen/capture", s.handleScreenShot)
	s.mux.HandleFunc("/api/thermal", s.handleThermal)
	s.mux.HandleFunc("/api/bluetooth", s.handleBluetooth)
	s.mux.HandleFunc("/api/bluetooth/key", s.handleBluetoothKey)
	s.mux.HandleFunc("/api/bluetooth/devices", s.handleBluetoothDevices)
	s.mux.HandleFunc("/api/bluetooth/block", s.handleBluetoothBlock)
	s.mux.HandleFunc("/api/bluetooth/block/note", s.handleBluetoothBlockNote)
	s.mux.HandleFunc("/api/voice/status", s.handleVoiceStatus)
	s.mux.HandleFunc("/api/voice/models", s.handleVoiceModels)

	// Configuration & Syslog REST endpoints
	s.mux.HandleFunc("/api/locale", s.handleLocale)
	s.mux.HandleFunc("/api/i18n/web/", s.handleI18NWeb)
	s.mux.HandleFunc("/api/config", s.handleConfigRoot)
	s.mux.HandleFunc("/api/config/", s.handleConfig)
	s.mux.HandleFunc("/api/logs", s.handleLogs)
	s.mux.HandleFunc("/api/update/status", s.handleUpdateStatus)
	s.mux.HandleFunc("/api/update/components", s.handleUpdateComponents)
	s.mux.HandleFunc("/api/update/check", s.handleUpdateCheck)
	s.mux.HandleFunc("/api/update/latest", s.handleUpdateLatest)
	s.mux.HandleFunc("/api/update/upload", s.handleUpdateUpload)
	s.mux.HandleFunc("/api/update/install", s.handleUpdateInstall)

	// Wi-Fi Configuration & System Control REST endpoints
	s.mux.HandleFunc("/api/wifi/status", s.handleWiFiStatus)
	s.mux.HandleFunc("/api/wifi/scan", s.handleWiFiScan)
	s.mux.HandleFunc("/api/wifi/connect", s.handleWiFiConnect)
	s.mux.HandleFunc("/api/system/time", s.handleSystemTime)
	s.mux.HandleFunc("/api/system/time/sync", s.handleSystemTimeSync)
	s.mux.HandleFunc("/api/system/reboot", s.handleSystemReboot)
	s.mux.HandleFunc("/api/system/ssh", s.handleSSH)
	s.mux.HandleFunc("/api/system/factory-reset", s.handleFactoryReset)
	s.mux.HandleFunc(backupPath+"/items", s.handleBackupItems)
	s.mux.HandleFunc(backupPath, s.handleBackup)
	s.mux.HandleFunc(backupPath+"/", s.handleBackup)
	s.mux.HandleFunc("/api/restore/inspect", s.handleRestoreInspect)
	s.mux.HandleFunc("/api/restore", s.handleRestore)
	s.mux.HandleFunc(crashReportsPath, s.handleCrashReports)
	s.mux.HandleFunc(crashReportsPath+"/", s.handleCrashReport)
	s.mux.HandleFunc("/api/auth/status", s.handleAuthStatus)
	s.mux.HandleFunc("/api/auth/login", s.handleAuthLogin)
	s.mux.HandleFunc("/api/auth/logout", s.handleAuthLogout)
	s.mux.HandleFunc("/api/auth/password", s.handleAuthPassword)
	s.mux.HandleFunc("/api/auth/recovery", s.handleAuthRecovery)
}

func (s *Server) buildMiddlewareChain(next http.Handler) http.Handler {
	h := s.withCompression(next)
	h = s.withWebAuth(h)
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
		rec := &statusRecorder{ResponseWriter: w}
		s.reqTotal.Add(1)

		next.ServeHTTP(rec, r)

		status := rec.status
		if status == 0 {
			status = http.StatusOK
		}
		if status >= 400 {
			s.reqErrors.Add(1)
		}

		if r.URL.Path != "/healthz" && r.URL.Path != "/api/health" && r.URL.Path != "/metrics" {
			dur := time.Since(start)
			s.o.Log.Printf("info: %s %s %d %dB in %v (remote=%s)",
				r.Method, r.URL.Path, status, rec.bytes, dur, r.RemoteAddr)
		}
	})
}

func (s *Server) withLimitsAndSecurity(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("X-Frame-Options", "SAMEORIGIN")
		w.Header().Set("Referrer-Policy", "no-referrer")
		w.Header().Set("Server", "mixpad_webd/1.1.0")

		if r.Body != nil {
			limit := int64(maxRequestBodyBytes)
			if r.URL.Path == "/api/update/upload" {
				limit = maxUpdateRequestBodyBytes
			}
			r.Body = http.MaxBytesReader(w, r.Body, limit)
		}
		next.ServeHTTP(w, r)
	})
}

func (s *Server) withBasicAuth(next http.Handler) http.Handler {
	user, pass, _ := strings.Cut(s.o.BasicAuth, ":")
	userBytes := []byte(user)
	passBytes := []byte(pass)

	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/healthz" || r.URL.Path == "/api/health" {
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

// minGzipSize is the body length under which compressing saves less than it costs: such a response already fits in
// one TCP segment.
const minGzipSize = 1400

// gzipWriters is shared by every response because a compressor allocates several hundred kilobytes.
var gzipWriters = sync.Pool{New: func() any {
	gw, _ := gzip.NewWriterLevel(io.Discard, gzip.BestSpeed)
	return gw
}}

// gzipResponseWriter decides when the handler writes its header whether the body is worth compressing. A body of
// unknown length is held until it reaches minGzipSize, and goes out uncompressed if it ends sooner.
type gzipResponseWriter struct {
	http.ResponseWriter
	gw          *gzip.Writer
	wroteHeader bool
	pending     bool // the header is held while the body is shorter than minGzipSize
	code        int
	buf         []byte
}

func (g *gzipResponseWriter) WriteHeader(code int) {
	if g.wroteHeader {
		return
	}
	g.wroteHeader = true
	h := g.Header()
	h.Add("Vary", "Accept-Encoding")
	switch {
	case !worthCompressing(code, h):
		g.ResponseWriter.WriteHeader(code)
	case h.Get("Content-Length") != "":
		g.startGzip(code)
	default:
		g.pending, g.code = true, code
	}
}

func (g *gzipResponseWriter) startGzip(code int) {
	h := g.Header()
	h.Set("Content-Encoding", "gzip")
	h.Del("Content-Length")
	g.gw = gzipWriters.Get().(*gzip.Writer)
	g.gw.Reset(g.ResponseWriter)
	g.ResponseWriter.WriteHeader(code)
}

// release sends a held body compressed once it has grown past minGzipSize or the handler flushes.
func (g *gzipResponseWriter) release() error {
	g.pending = false
	g.startGzip(g.code)
	_, err := g.gw.Write(g.buf)
	g.buf = nil
	return err
}

func worthCompressing(code int, h http.Header) bool {
	if code < http.StatusOK || code == http.StatusNoContent || code == http.StatusPartialContent || code == http.StatusNotModified || h.Get("Content-Encoding") != "" {
		return false
	}
	if n, err := strconv.Atoi(h.Get("Content-Length")); err == nil && n < minGzipSize {
		return false
	}
	ct := h.Get("Content-Type")
	switch {
	case strings.HasPrefix(ct, "image/svg"):
		return true
	case strings.HasPrefix(ct, "image/"), strings.HasPrefix(ct, "video/"), strings.HasPrefix(ct, "audio/"),
		strings.HasPrefix(ct, "font/woff"), strings.HasPrefix(ct, "application/gzip"),
		strings.HasPrefix(ct, "application/zip"), strings.HasPrefix(ct, "application/octet-stream"):
		return false
	}
	return true
}

func (g *gzipResponseWriter) Write(b []byte) (int, error) {
	if !g.wroteHeader {
		if g.Header().Get("Content-Type") == "" {
			g.Header().Set("Content-Type", http.DetectContentType(b))
		}
		g.WriteHeader(http.StatusOK)
	}
	if g.pending {
		g.buf = append(g.buf, b...)
		if len(g.buf) < minGzipSize {
			return len(b), nil
		}
		return len(b), g.release()
	}
	if g.gw == nil {
		return g.ResponseWriter.Write(b)
	}
	return g.gw.Write(b)
}

func (g *gzipResponseWriter) Flush() {
	if g.pending {
		_ = g.release()
	}
	if g.gw != nil {
		_ = g.gw.Flush()
	}
	if f, ok := g.ResponseWriter.(http.Flusher); ok {
		f.Flush()
	}
}

func (g *gzipResponseWriter) close() {
	if g.pending {
		g.pending = false
		g.Header().Set("Content-Length", strconv.Itoa(len(g.buf)))
		g.ResponseWriter.WriteHeader(g.code)
		_, _ = g.ResponseWriter.Write(g.buf)
		g.buf = nil
		return
	}
	if g.gw == nil {
		return
	}
	_ = g.gw.Close()
	g.gw.Reset(io.Discard)
	gzipWriters.Put(g.gw)
	g.gw = nil
}

func (s *Server) withCompression(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/api/events" || r.URL.Path == "/api/ws" || !strings.Contains(r.Header.Get("Accept-Encoding"), "gzip") {
			next.ServeHTTP(w, r)
			return
		}
		gzw := &gzipResponseWriter{ResponseWriter: w}
		defer gzw.close()
		next.ServeHTTP(gzw, r)
	})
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

func (s *Server) handleSystemReboot(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST, OPTIONS")
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	s.updateMu.Lock()
	updating := s.updateRunning
	s.updateMu.Unlock()
	if updating {
		writeError(w, http.StatusConflict, "cannot reboot while an update is in progress")
		return
	}
	if s.dev == nil {
		writeError(w, http.StatusServiceUnavailable, "device engine unavailable")
		return
	}
	if err := s.dev.Reboot(); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":        true,
		"rebooting": true,
		"committed": true,
	})
}

func (s *Server) handleSystemTime(w http.ResponseWriter, r *http.Request) {
	if s.dev == nil {
		writeError(w, http.StatusServiceUnavailable, "device engine unavailable")
		return
	}
	switch r.Method {
	case http.MethodGet, http.MethodHead:
		writeJSON(w, http.StatusOK, s.dev.GetTime())
	case http.MethodPost, http.MethodPut, http.MethodPatch:
		var ctrl device.TimeControl
		if err := json.NewDecoder(r.Body).Decode(&ctrl); err != nil {
			writeError(w, http.StatusBadRequest, "invalid JSON payload")
			return
		}
		res, err := s.dev.SetTime(ctrl)
		if err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		s.broadcast("system", s.dev.GetInfo())
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "time": res})
	default:
		w.Header().Set("Allow", "GET, POST, OPTIONS")
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (s *Server) handleSystemTimeSync(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST, OPTIONS")
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	if s.dev == nil {
		writeError(w, http.StatusServiceUnavailable, "device engine unavailable")
		return
	}
	res, err := s.dev.SyncTime()
	if err != nil {
		writeError(w, http.StatusBadGateway, err.Error())
		return
	}
	s.broadcast("system", s.dev.GetInfo())
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "time": res})
}

func (s *Server) handleInfo(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	sys := s.dev.GetInfo()
	haID, haName := s.haLink()
	deviceID, _ := sys["device_id"].(string)
	if deviceID == "" {
		h, _ := sys["hostname"].(string)
		if h == "" {
			h = "mixpad-d1"
		}
		deviceID = h
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"device_id":        deviceID,
		"hostname":         sys["hostname"],
		"device_name":      sys["device_name"],
		"ha_instance_id":   haID,
		"ha_instance_name": haName,
		"manufacturer":     "Orvibo",
		"model":            "MixPad D1",
		"hw_platform":      "Rockchip PX30/RK3326 (aarch64)",
		"sw_version":       device.SoftwareVersion(s.o.UpdateRoot),
		"mac_addr":         sys["mac_addr"],
		"ip_addr":          sys["ip_addr"],
		"ssid":             sys["ssid"],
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
			"time":    "/api/system/time",
			"updates": "/api/update/status",
			"logs":    "/api/logs",
			"metrics": "/metrics",
			"ws":      "/api/ws",
			"events":  "/api/events",
		},
	})
}

func (s *Server) collectState() map[string]any {
	if s.dev == nil {
		return map[string]any{}
	}
	st := sanitizeState(s.dev.GetState())
	if st != nil {
		st["ha"] = s.haStatus()
		s.haNotifyMu.Lock()
		st["notifications"] = map[string]any{
			"active":   s.haNotifyActive,
			"critical": s.haNotifyCrit,
		}
		s.haNotifyMu.Unlock()
		if s.dev != nil {
			if stMap, err := s.dev.GetMediaStatus(); err == nil {
				st["media"] = stMap
			} else if s.media != nil {
				st["media"] = s.media.State()
			}
		} else if s.media != nil {
			st["media"] = s.media.State()
		}
	}
	return st
}

func (s *Server) collectSensors() map[string]any {
	if s.dev == nil {
		return map[string]any{}
	}
	return s.dev.GetSensors()
}

func (s *Server) handleState(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	writeJSON(w, http.StatusOK, s.collectState())
}

func (s *Server) handleSensors(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	writeJSON(w, http.StatusOK, s.collectSensors())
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

	var ended <-chan struct{}
	if !isLoopbackRequest(r) && !s.hasValidHAToken(r) {
		ended = s.sessionsEndedChan()
	}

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

	_ = s.writeSSE(w, flusher, "state", s.collectState())

	ticker := time.NewTicker(15 * time.Second)
	defer ticker.Stop()

	for {
		select {
		case <-r.Context().Done():
			return
		case <-ended:
			return
		case ev := <-ch:
			if err := s.writeSSEBytes(w, flusher, ev.Event, ev.Data); err != nil {
				return
			}
		case <-ticker.C:
			if _, err := fmt.Fprintf(w, ": keepalive\n\n"); err != nil {
				return
			}
			flusher.Flush()
		}
	}
}

func (s *Server) writeSSE(w http.ResponseWriter, flusher http.Flusher, event string, v any) error {
	b, err := json.Marshal(v)
	if err != nil {
		return err
	}
	return s.writeSSEBytes(w, flusher, event, b)
}

func (s *Server) writeSSEBytes(w http.ResponseWriter, flusher http.Flusher, event string, b []byte) error {
	if _, err := fmt.Fprintf(w, "event: %s\ndata: %s\n\n", event, string(b)); err != nil {
		return err
	}
	flusher.Flush()
	return nil
}

func (s *Server) handleDimmer(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet, http.MethodHead:
		writeJSON(w, http.StatusOK, s.dev.GetDimmer())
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
	if s.dev == nil {
		writeError(w, http.StatusServiceUnavailable, "device engine unavailable")
		return
	}
	var req struct {
		Action        string  `json:"action"`
		Value         *uint32 `json:"value"`
		State         string  `json:"state"`
		Powered       *bool   `json:"powered"`
		Brightness    *uint32 `json:"brightness"`
		BrightnessPct *uint32 `json:"brightness_pct"`
		Brightness255 *uint32 `json:"brightness_255"`
		Delta         *int32  `json:"delta"`
		Mode          string  `json:"mode"`
		Curve         string  `json:"curve"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid JSON payload")
		return
	}

	if req.Action != "" {
		res, err := s.dev.ExecuteDimmerAction(req.Action, req.Value, req.Delta, req.Mode, req.Curve)
		if err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "dimmer": res})
		return
	}

	ctrl := device.DimmerControl{
		State:         req.State,
		Powered:       req.Powered,
		Brightness:    req.Brightness,
		BrightnessPct: req.BrightnessPct,
		Brightness255: req.Brightness255,
		Delta:         req.Delta,
		Mode:          req.Mode,
		Curve:         req.Curve,
	}
	res, err := s.dev.SetDimmer(ctrl)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "dimmer": res})
}

// GET /api/dimmer/curves returns the normalized 1..100% transfer points from pl7211.MapCurve.
func (s *Server) handleDimmerCurves(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	type curvePayload struct {
		ID     int       `json:"id"`
		Name   string    `json:"name"`
		Points []float64 `json:"points"`
	}
	curves := make([]curvePayload, 0, len(pl7211.CurveNames))
	for id, name := range pl7211.CurveNames {
		pts := make([]float64, 100)
		for pct := 1; pct <= 100; pct++ {
			// MapCurve clamps maxStep to 1024, so use 1..1024 and normalize.
			step := pl7211.MapCurve(id, pct, 1, 1024)
			pts[pct-1] = float64(step-1) / 1023.0
		}
		curves = append(curves, curvePayload{
			ID:     id,
			Name:   name,
			Points: pts,
		})
	}
	writeJSON(w, http.StatusOK, map[string]any{"curves": curves})
}

func (s *Server) handleMedia(w http.ResponseWriter, r *http.Request) {
	if s.media == nil && s.dev == nil {
		writeError(w, http.StatusServiceUnavailable, "media player unavailable")
		return
	}
	switch r.Method {
	case http.MethodGet, http.MethodHead:
		if s.dev != nil {
			if stMap, err := s.dev.GetMediaStatus(); err == nil {
				writeJSON(w, http.StatusOK, stMap)
				return
			}
		}
		writeJSON(w, http.StatusOK, s.media.State())
	case http.MethodPost, http.MethodPut, http.MethodPatch:
		var cmd wsCommand
		if err := json.NewDecoder(r.Body).Decode(&cmd); err != nil {
			writeError(w, http.StatusBadRequest, "invalid JSON payload")
			return
		}
		res, err := s.executeMediaCommand(cmd)
		if err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "media": res})
	default:
		w.Header().Set("Allow", "GET, HEAD, POST, PUT, PATCH, OPTIONS")
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (s *Server) executeMediaCommand(cmd wsCommand) (any, error) {
	if strings.EqualFold(strings.TrimSpace(cmd.Action), "play_media") {
		if strings.TrimSpace(cmd.MediaEntityID) == "" {
			cmd.MediaEntityID = s.matchMediaEntityID(cmd.MediaContentID, cmd.MediaTitle)
		}
		if resolved := s.picBase.resolve(cmd.MediaContentID); resolved != "" {
			if local, err := s.localHLSURL(resolved); err == nil {
				cmd.MediaContentID = local
			}
		}
	}
	if s.dev != nil {
		b, _ := json.Marshal(map[string]any{
			"action":             cmd.Action,
			"volume_level":       cmd.VolumeLevel,
			"is_volume_muted":    cmd.IsVolumeMuted,
			"media_content_id":   cmd.MediaContentID,
			"media_content_type": cmd.MediaContentType,
			"media_entity_id":    cmd.MediaEntityID,
			"media_title":        cmd.MediaTitle,
			"media_artist":       cmd.MediaArtist,
			"media_album_name":   cmd.MediaAlbumName,
			"shuffle":            cmd.Shuffle,
			"repeat":             cmd.Repeat,
		})
		if res, err := s.dev.MediaControl(string(b)); err == nil {
			return res, nil
		}
	}
	if s.media == nil {
		return nil, errors.New("media player unavailable")
	}
	switch strings.ToLower(strings.TrimSpace(cmd.Action)) {
	case "play_media":
		return s.media.PlayMediaWithEntity(cmd.MediaContentID, cmd.MediaContentType, cmd.MediaTitle, cmd.MediaArtist, cmd.MediaAlbumName, cmd.MediaEntityID)
	case "stop":
		return s.media.Stop(), nil
	case "pause":
		return s.media.Pause()
	case "resume", "play":
		return s.media.Resume()
	case "volume_set":
		if cmd.VolumeLevel == nil {
			return nil, errors.New("volume_level is required")
		}
		return s.media.SetVolume(*cmd.VolumeLevel)
	case "volume_mute":
		if cmd.IsVolumeMuted == nil {
			return nil, errors.New("is_volume_muted is required")
		}
		return s.media.SetMuted(*cmd.IsVolumeMuted)
	case "volume_up":
		return s.media.StepVolume(0.05)
	case "volume_down":
		return s.media.StepVolume(-0.05)
	case "shuffle_set":
		if cmd.Shuffle == nil {
			return nil, errors.New("shuffle is required")
		}
		return s.media.SetShuffle(*cmd.Shuffle)
	case "repeat_set":
		if strings.TrimSpace(cmd.Repeat) == "" {
			return nil, errors.New("repeat is required")
		}
		return s.media.SetRepeat(cmd.Repeat)
	case "next_track", "next":
		return s.media.Next()
	case "previous_track", "previous":
		return s.media.Previous()
	case "":
		if cmd.VolumeLevel != nil {
			return s.media.SetVolume(*cmd.VolumeLevel)
		}
		if cmd.IsVolumeMuted != nil {
			return s.media.SetMuted(*cmd.IsVolumeMuted)
		}
		return s.media.State(), nil
	default:
		return nil, fmt.Errorf("unknown media action %q", cmd.Action)
	}
}

func (s *Server) handleDisplay(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet, http.MethodHead:
		writeJSON(w, http.StatusOK, s.dev.GetDisplay())
	case http.MethodPost, http.MethodPut, http.MethodPatch:
		if s.dev == nil {
			writeError(w, http.StatusServiceUnavailable, "device engine unavailable")
			return
		}
		var req struct {
			State                string  `json:"state"`
			Brightness           *uint32 `json:"brightness"`
			BrightnessPct        *uint32 `json:"brightness_pct"`
			AutoBrightness       *bool   `json:"auto_brightness"`
			NightModeEnabled     *bool   `json:"night_mode_enabled"`
			NightStart           string  `json:"night_start"`
			NightEnd             string  `json:"night_end"`
			NightBrightness      *int    `json:"night_brightness"`
			NightScreenOff       *bool   `json:"night_screen_off"`
			NightSleepTimeoutSec *int    `json:"night_sleep_timeout_sec"`
			NightWakeOnButton    *bool   `json:"night_wake_on_button"`
			AutoHomeEnabled      *bool   `json:"auto_home_enabled"`
			AutoHomeTimeoutSec   *int    `json:"auto_home_timeout_sec"`
			ScreenCommand        string  `json:"screen_command"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeError(w, http.StatusBadRequest, "invalid JSON payload")
			return
		}

		ctrl := device.DisplayControl{
			State:                req.State,
			Brightness:           req.Brightness,
			BrightnessPct:        req.BrightnessPct,
			AutoBrightness:       req.AutoBrightness,
			NightModeEnabled:     req.NightModeEnabled,
			NightStart:           req.NightStart,
			NightEnd:             req.NightEnd,
			NightBrightness:      req.NightBrightness,
			NightScreenOff:       req.NightScreenOff,
			NightSleepTimeoutSec: req.NightSleepTimeoutSec,
			NightWakeOnButton:    req.NightWakeOnButton,
			AutoHomeEnabled:      req.AutoHomeEnabled,
			AutoHomeTimeoutSec:   req.AutoHomeTimeoutSec,
			ScreenCommand:        req.ScreenCommand,
		}
		res, err := s.dev.SetDisplay(ctrl)
		if err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "display": res})
	default:
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (s *Server) handleButton(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	btn := s.dev.GetButton()
	if cfg, ok := s.dev.GetConfigNamespace("button"); ok {
		btn["config"] = cfg
	}
	writeJSON(w, http.StatusOK, btn)
}

func (s *Server) handleThermal(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet, http.MethodHead:
		writeJSON(w, http.StatusOK, s.dev.GetThermal())
	case http.MethodPost, http.MethodPut, http.MethodPatch:
		if s.dev == nil {
			writeError(w, http.StatusServiceUnavailable, "device engine unavailable")
			return
		}
		var req struct {
			TargetTemp     *float64 `json:"target_temperature"`
			ManualOverride *int32   `json:"manual_override"`
			Governor       string   `json:"governor"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeError(w, http.StatusBadRequest, "invalid JSON payload")
			return
		}
		res, err := s.dev.SetThermal(req.TargetTemp, req.ManualOverride, req.Governor)
		if err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		s.broadcast("thermal", res)
		writeJSON(w, http.StatusOK, res)
	default:
		w.Header().Set("Allow", "GET, POST, OPTIONS")
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (s *Server) handleConfigRoot(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	writeJSON(w, http.StatusOK, sanitizeConfigMap(s.dev.GetConfig()))
}

func (s *Server) handleConfig(w http.ResponseWriter, r *http.Request) {
	trimmed := strings.TrimPrefix(r.URL.Path, "/api/config/")
	parts := strings.Split(strings.Trim(trimmed, "/"), "/")
	if len(parts) == 0 || parts[0] == "" {
		if r.Method == http.MethodGet || r.Method == http.MethodHead {
			writeJSON(w, http.StatusOK, sanitizeConfigMap(s.dev.GetConfig()))
			return
		}
		writeError(w, http.StatusBadRequest, "missing configuration namespace")
		return
	}
	if s.dev == nil {
		writeError(w, http.StatusServiceUnavailable, "device engine unavailable")
		return
	}
	ns := parts[0]

	switch r.Method {
	case http.MethodGet, http.MethodHead:
		vals, ok := s.dev.GetConfigNamespace(ns)
		if !ok {
			writeError(w, http.StatusNotFound, "namespace not found: "+ns)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"namespace": ns,
			"settings":  sanitizeNamespace(ns, vals),
		})
	case http.MethodPost, http.MethodPut, http.MethodPatch:
		if len(parts) == 2 && parts[1] == "reset" {
			if err := s.dev.ResetConfigNamespace(ns); err != nil {
				writeError(w, http.StatusBadRequest, err.Error())
				return
			}
			vals, _ := s.dev.GetConfigNamespace(ns)
			writeJSON(w, http.StatusOK, map[string]any{"ok": true, "namespace": ns, "settings": sanitizeNamespace(ns, vals)})
			return
		}

		var values map[string]string
		if err := json.NewDecoder(r.Body).Decode(&values); err != nil {
			writeError(w, http.StatusBadRequest, "invalid JSON key-value map")
			return
		}

		if err := checkConfigWrite(ns, values); err != nil {
			writeError(w, http.StatusForbidden, err.Error())
			return
		}
		if err := s.dev.SetConfigNamespace(ns, values); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		if ns == "ui" {
			s.invalidateUIReferencedEntities()
			s.forwardSubscribedEntitiesToUI()
		}
		vals, _ := s.dev.GetConfigNamespace(ns)
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "namespace": ns, "settings": sanitizeNamespace(ns, vals)})
	default:
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (s *Server) handleScreen(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodGet || r.Method == http.MethodHead {
		s.handleScreenShot(w, r)
		return
	}
	if r.Method != http.MethodPost && r.Method != http.MethodPut {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	var req struct {
		Command string `json:"command"`
		Cmd     string `json:"cmd"`
		X       *int32 `json:"x"`
		Y       *int32 `json:"y"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid JSON payload")
		return
	}
	cmd := strings.TrimSpace(req.Command)
	if cmd == "" {
		cmd = strings.TrimSpace(req.Cmd)
	}
	if strings.EqualFold(cmd, "click") || strings.EqualFold(cmd, "long_press") {
		x, y := int32(0), int32(0)
		if req.X != nil {
			x = *req.X
		}
		if req.Y != nil {
			y = *req.Y
		}
		var err error
		normCmd := "click"
		if strings.EqualFold(cmd, "long_press") {
			normCmd = "long_press"
			err = s.dev.SendScreenLongPress(x, y)
		} else {
			err = s.dev.SendScreenClick(x, y)
		}
		if err != nil {
			writeError(w, http.StatusServiceUnavailable, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "command": normCmd, "x": x, "y": y})
		return
	}
	if cmd == "" {
		writeError(w, http.StatusBadRequest, "command required")
		return
	}
	if err := s.dev.SendScreenCommand(cmd); err != nil {
		writeError(w, http.StatusServiceUnavailable, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "command": cmd})
}

var (
	screenShotMu    sync.Mutex
	screenShotCache []byte
	screenShotTime  time.Time
)

func generateMockScreenPNG() []byte {
	img := image.NewRGBA(image.Rect(0, 0, 170, 320))
	for y := 0; y < 320; y++ {
		for x := 0; x < 170; x++ {
			img.Set(x, y, color.RGBA{R: 18, G: 19, B: 22, A: 255})
		}
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err == nil {
		return buf.Bytes()
	}
	return nil
}

// previewEntityJSON is the state of the entity a draft widget shows, as a map by entity id (the shape the UI keeps its
// entities in), or "" when the draft has no entity or Home Assistant has not reported it. The UI only holds the states of
// entities that are on a page, so a new widget would otherwise be drawn as "Not in HA allowlist".
func (s *Server) previewEntityJSON(slot json.RawMessage) string {
	var ref struct {
		EntityID string `json:"entity_id"`
	}
	if json.Unmarshal(slot, &ref) != nil || strings.TrimSpace(ref.EntityID) == "" {
		return ""
	}
	id := strings.TrimSpace(ref.EntityID)
	s.haEntitiesMu.RLock()
	e, ok := s.haEntities[id]
	s.haEntitiesMu.RUnlock()
	if !ok {
		return ""
	}
	b, err := json.Marshal(s.withPictures(map[string]HAEntityInfo{id: e}))
	if err != nil {
		return ""
	}
	return string(b)
}

// handleColourCatalogue serves what a widget's colours can be set for, per domain (the one list the configuration daemon
// validates against), so the widget dialog holds no list of states of its own.
func (s *Server) handleColourCatalogue(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write(colourcat.JSON())
}

// Where the UI writes the picture of a widget preview, and how long a POST waits for it.
var (
	previewPNGPath = "/tmp/mixpad_preview.png"
	previewWait    = 4 * time.Second
)

// handleScreenPreview draws a draft widget offscreen (POST {"slot": {...}}): the UI draws it with the same code as a
// saved widget, in a render tree that is never shown, so the LCD is not taken over. The request returns once the picture
// exists; GET returns it as a PNG, and DELETE discards it. The web console's widget dialog uses it to show what a widget
// will look like before it is placed on a page.
func (s *Server) handleScreenPreview(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet, http.MethodHead:
		data, err := os.ReadFile(previewPNGPath)
		if err != nil {
			writeError(w, http.StatusNotFound, "no preview")
			return
		}
		w.Header().Set("Content-Type", "image/png")
		w.Header().Set("Cache-Control", "no-store")
		_, _ = w.Write(data)
	case http.MethodDelete:
		_ = os.Remove(previewPNGPath)
		if err := s.dev.PreviewWidget("", ""); err != nil {
			writeError(w, http.StatusServiceUnavailable, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	case http.MethodPost, http.MethodPut:
		var req struct {
			Slot json.RawMessage `json:"slot"`
		}
		if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&req); err != nil {
			writeError(w, http.StatusBadRequest, "invalid JSON payload")
			return
		}
		if len(req.Slot) == 0 || string(req.Slot) == "null" {
			writeError(w, http.StatusBadRequest, "slot required")
			return
		}
		if err := configd.ValidateWidgetSlot(req.Slot); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		// The old picture goes first, so the one that appears is the answer to this request.
		_ = os.Remove(previewPNGPath)
		if err := s.dev.PreviewWidget(string(req.Slot), s.previewEntityJSON(req.Slot)); err != nil {
			writeError(w, http.StatusServiceUnavailable, err.Error())
			return
		}
		deadline := time.Now().Add(previewWait)
		for {
			if _, err := os.Stat(previewPNGPath); err == nil {
				writeJSON(w, http.StatusOK, map[string]any{"ok": true})
				return
			}
			if time.Now().After(deadline) {
				writeError(w, http.StatusGatewayTimeout, "the screen did not draw the preview")
				return
			}
			time.Sleep(50 * time.Millisecond)
		}
	default:
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (s *Server) handleScreenShot(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}

	// Only once the touch UI has its first frame on the LCD, and the request is dropped otherwise. Before that frame the
	// LCD shows the kernel's boot logo, which the Rockchip 4.4 kernel scans out of reserved memory with no GEM object
	// behind it: ffmpeg's GETFB on it dereferences NULL and the kernel panics. A browser tab left on the Screen page put
	// the device in a reboot loop that way (pstore, 2026-11-29: Oops in ffmpeg, drm_mode_getfb ->
	// rockchip_drm_fb_create_handle, about 20 s into each boot). mixpad_uid knows from the UI itself (UIReady), so nothing
	// here has to be remembered across a restart of webd.
	if ready, _ := s.dev.UIReady(); !ready {
		w.Header().Set("Retry-After", "2")
		writeJSON(w, http.StatusServiceUnavailable, map[string]any{
			"error":       "the LCD UI is not on screen yet",
			"ui_starting": true,
		})
		return
	}

	screenShotMu.Lock()
	defer screenShotMu.Unlock()

	now := time.Now()
	// Cache for 350ms to prevent CPU saturation from rapid queries
	if len(screenShotCache) > 0 && now.Sub(screenShotTime) < 350*time.Millisecond {
		w.Header().Set("Content-Type", "image/png")
		w.Header().Set("Cache-Control", "no-cache, no-store, must-revalidate")
		w.Header().Set("Content-Length", strconv.Itoa(len(screenShotCache)))
		w.WriteHeader(http.StatusOK)
		if r.Method != http.MethodHead {
			_, _ = w.Write(screenShotCache)
		}
		return
	}

	ctx, cancel := context.WithTimeout(r.Context(), 4*time.Second)
	defer cancel()

	var out []byte
	var err error
	if _, statErr := os.Stat("/oem/mixpad_drm_view"); statErr == nil {
		out, err = exec.CommandContext(ctx, "/oem/mixpad_drm_view", "grab").Output()
	} else {
		err = os.ErrNotExist
	}
	if err != nil || len(out) == 0 {
		cmd := exec.CommandContext(ctx, "ffmpeg",
			"-nostats",
			"-loglevel", "error",
			"-y",
			"-device", "/dev/dri/card0",
			"-f", "kmsgrab",
			"-i", "-",
			"-vf", "hwdownload,format=bgr0",
			"-vframes", "1",
			"-f", "image2",
			"-c:v", "png",
			"pipe:1",
		)
		out, err = cmd.Output()
	}
	if err != nil || len(out) == 0 {
		if len(screenShotCache) > 0 {
			w.Header().Set("Content-Type", "image/png")
			w.Header().Set("Cache-Control", "no-cache, no-store, must-revalidate")
			w.Header().Set("Content-Length", strconv.Itoa(len(screenShotCache)))
			w.WriteHeader(http.StatusOK)
			if r.Method != http.MethodHead {
				_, _ = w.Write(screenShotCache)
			}
			return
		}
		// Fallback for dev / tests without DRM card0
		mock := generateMockScreenPNG()
		if len(mock) > 0 {
			w.Header().Set("Content-Type", "image/png")
			w.Header().Set("Cache-Control", "no-cache, no-store, must-revalidate")
			w.Header().Set("Content-Length", strconv.Itoa(len(mock)))
			w.WriteHeader(http.StatusOK)
			if r.Method != http.MethodHead {
				_, _ = w.Write(mock)
			}
			return
		}
		writeError(w, http.StatusServiceUnavailable, "screen capture unavailable")
		return
	}

	screenShotCache = out
	screenShotTime = now

	w.Header().Set("Content-Type", "image/png")
	w.Header().Set("Cache-Control", "no-cache, no-store, must-revalidate")
	w.Header().Set("Content-Length", strconv.Itoa(len(out)))
	w.WriteHeader(http.StatusOK)
	if r.Method != http.MethodHead {
		_, _ = w.Write(out)
	}
}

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
			if v, ok := toFloat64(therm["soc_temperature"]); ok {
				writeMetric("mixpad_soc_temperature_celsius", "gauge", "SoC thermal zone temperature in degrees Celsius.", v)
			} else if v, ok := toFloat64(therm["soc_temp_c"]); ok {
				writeMetric("mixpad_soc_temperature_celsius", "gauge", "SoC thermal zone temperature in degrees Celsius.", v)
			}
			if v, ok := toFloat64(therm["gpu_temperature"]); ok {
				writeMetric("mixpad_gpu_temperature_celsius", "gauge", "GPU thermal zone temperature in degrees Celsius.", v)
			} else if v, ok := toFloat64(therm["gpu_temp_c"]); ok {
				writeMetric("mixpad_gpu_temperature_celsius", "gauge", "GPU thermal zone temperature in degrees Celsius.", v)
			}
			if v, ok := toFloat64(therm["target_temperature"]); ok {
				writeMetric("mixpad_thermal_target_celsius", "gauge", "Target thermal ceiling in degrees Celsius.", v)
			}
			if v, ok := toFloat64(therm["throttle_level"]); ok {
				writeMetric("mixpad_thermal_throttle_tier", "gauge", "Current thermal throttling tier (0=Normal, 1=Mild, 2=Moderate, 3=Heavy, 4=Critical).", v)
			}
			if v, ok := toFloat64(therm["active_cores"]); ok {
				writeMetric("mixpad_thermal_active_cores", "gauge", "Number of currently active CPU cores (hotplug).", v)
			}
			if v, ok := toFloat64(therm["cpu_max_freq_khz"]); ok {
				writeMetric("mixpad_thermal_cpu_max_freq_khz", "gauge", "Maximum CPU frequency cap in kHz.", v)
			}
			if v, ok := toFloat64(therm["pid_error"]); ok {
				writeMetric("mixpad_thermal_pid_error", "gauge", "PID error relative to thermal ceiling in degrees Celsius.", v)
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
	_, _ = w.Write([]byte(buf.String()))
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

func (s *Server) handleWiFiStatus(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	writeJSON(w, http.StatusOK, s.dev.GetWiFiStatus())
}

func (s *Server) handleWiFiScan(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	refresh := r.URL.Query().Get("refresh") == "1" || r.URL.Query().Get("refresh") == "true"
	results, err := s.dev.ScanWiFi(refresh)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, results)
}

func (s *Server) handleWiFiConnect(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST")
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}

	var req struct {
		SSID     string `json:"ssid"`
		Password string `json:"password"`
	}

	ct := r.Header.Get("Content-Type")
	if strings.Contains(ct, "application/json") {
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeError(w, http.StatusBadRequest, "invalid json body")
			return
		}
	} else {
		if err := r.ParseForm(); err != nil {
			writeError(w, http.StatusBadRequest, "failed to parse form")
			return
		}
		req.SSID = r.FormValue("ssid")
		req.Password = r.FormValue("password")
	}

	req.SSID = strings.TrimSpace(req.SSID)
	if req.SSID == "" {
		writeError(w, http.StatusBadRequest, "SSID cannot be empty")
		return
	}

	if err := s.dev.ConnectWiFi(req.SSID, req.Password); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}

	writeJSON(w, http.StatusOK, map[string]any{
		"status":  "ok",
		"message": fmt.Sprintf("Wi-Fi credentials saved. Connecting to '%s'...", req.SSID),
		"ssid":    req.SSID,
	})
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

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]any{"error": msg})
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
	case float32:
		return float64(x), true
	default:
		return 0, false
	}
}
