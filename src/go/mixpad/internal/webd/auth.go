package webd

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"math/big"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

const (
	pbkdf2Iterations = 100000
	sessionCookie    = "mixpad_session"
	sessionTTL       = 7 * 24 * time.Hour
	pwRecoveryTTL    = 3 * time.Minute
	maxAuthFailCap   = 256
	maxAuthBackoff   = 30 * time.Second
)

type authFailEntry struct {
	failures     int
	blockedUntil time.Time
}

func (s *Server) now() time.Time {
	if s.o.Now != nil {
		return s.o.Now()
	}
	return time.Now()
}

func clientIP(r *http.Request) string {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		host = r.RemoteAddr
	}
	return strings.Trim(host, "[]")
}

func (s *Server) checkAuthRateLimit(ip string) (int, bool) {
	now := s.now()
	s.authFailMu.Lock()
	defer s.authFailMu.Unlock()
	if s.authFails == nil {
		return 0, true
	}
	entry, ok := s.authFails[ip]
	if !ok || !now.Before(entry.blockedUntil) {
		return 0, true
	}
	rem := int(entry.blockedUntil.Sub(now).Seconds()) + 1
	if rem < 1 {
		rem = 1
	}
	return rem, false
}

func (s *Server) recordAuthFailure(ip string) {
	now := s.now()
	s.authFailMu.Lock()
	defer s.authFailMu.Unlock()
	if s.authFails == nil {
		s.authFails = make(map[string]authFailEntry)
	}
	if len(s.authFails) >= maxAuthFailCap {
		for k, v := range s.authFails {
			if !now.Before(v.blockedUntil) {
				delete(s.authFails, k)
			}
		}
		if len(s.authFails) >= maxAuthFailCap {
			clear(s.authFails)
		}
	}
	entry := s.authFails[ip]
	entry.failures++
	shift := entry.failures - 1
	if shift > 5 {
		shift = 5
	}
	delay := time.Second << shift
	if delay > maxAuthBackoff {
		delay = maxAuthBackoff
	}
	entry.blockedUntil = now.Add(delay)
	s.authFails[ip] = entry
}

func (s *Server) clearAuthFailures(ip string) {
	s.authFailMu.Lock()
	delete(s.authFails, ip)
	s.authFailMu.Unlock()
}

// checkPassword checks a password sent from ip and counts the outcome. With blocked > 0 the address must wait that many
// seconds and the password was not looked at. One check at a time, so that guesses sent together with a wrong one find
// the address blocked, and that a flood of them keeps no more than one core busy.
func (s *Server) checkPassword(ip, password, hash string) (ok bool, blocked int) {
	s.authCheckMu.Lock()
	defer s.authCheckMu.Unlock()
	if rem, allowed := s.checkAuthRateLimit(ip); !allowed {
		return false, rem
	}
	if !VerifyPassword(password, hash) {
		s.recordAuthFailure(ip)
		return false, 0
	}
	s.clearAuthFailures(ip)
	return true, 0
}

func writeAuthBlocked(w http.ResponseWriter, seconds int) {
	w.Header().Set("Retry-After", strconv.Itoa(seconds))
	writeError(w, http.StatusTooManyRequests, fmt.Sprintf("too many failed attempts, try again in %ds", seconds))
}

// HashPassword hashes a plaintext password with PBKDF2-HMAC-SHA256 and a random 16-byte salt.
func HashPassword(password string) (string, error) {
	if password == "" {
		return "", nil
	}
	salt := make([]byte, 16)
	if _, err := rand.Read(salt); err != nil {
		return "", err
	}
	dk := pbkdf2SHA256([]byte(password), salt, pbkdf2Iterations, 32)
	return fmt.Sprintf("pbkdf2_sha256$%d$%s$%s", pbkdf2Iterations, hex.EncodeToString(salt), hex.EncodeToString(dk)), nil
}

// VerifyPassword verifies a plaintext password against a stored PBKDF2-HMAC-SHA256 hash.
func VerifyPassword(password, encoded string) bool {
	parts := strings.Split(encoded, "$")
	if len(parts) != 4 || parts[0] != "pbkdf2_sha256" {
		return false
	}
	iters, err := strconv.Atoi(parts[1])
	if err != nil || iters < 1000 || iters > 1000000 {
		return false
	}
	salt, err := hex.DecodeString(parts[2])
	if err != nil || len(salt) == 0 {
		return false
	}
	want, err := hex.DecodeString(parts[3])
	if err != nil || len(want) == 0 {
		return false
	}
	got := pbkdf2SHA256([]byte(password), salt, iters, len(want))
	return subtle.ConstantTimeCompare(got, want) == 1
}

func pbkdf2SHA256(password, salt []byte, iter, keyLen int) []byte {
	const hashLen = 32
	numBlocks := (keyLen + hashLen - 1) / hashLen
	var dk []byte
	u := make([]byte, hashLen)
	t := make([]byte, hashLen)
	for block := 1; block <= numBlocks; block++ {
		mac := hmac.New(sha256.New, password)
		mac.Write(salt)
		mac.Write([]byte{byte(block >> 24), byte(block >> 16), byte(block >> 8), byte(block)})
		copy(u, mac.Sum(nil))
		copy(t, u)
		for i := 2; i <= iter; i++ {
			mac.Reset()
			mac.Write(u)
			copy(u, mac.Sum(nil))
			for j := range t {
				t[j] ^= u[j]
			}
		}
		dk = append(dk, t...)
	}
	return dk[:keyLen]
}

// GenerateRandomHex returns n random bytes encoded as lowercase hex.
func GenerateRandomHex(n int) (string, error) {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return hex.EncodeToString(b), nil
}

func signSessionToken(secret []byte, expUnix int64) string {
	payload := strconv.FormatInt(expUnix, 10)
	mac := hmac.New(sha256.New, secret)
	mac.Write([]byte(payload))
	return payload + "." + hex.EncodeToString(mac.Sum(nil))
}

func verifySessionToken(secret []byte, token string, now time.Time) bool {
	payload, sigHex, ok := strings.Cut(token, ".")
	if !ok || payload == "" || sigHex == "" {
		return false
	}
	expUnix, err := strconv.ParseInt(payload, 10, 64)
	if err != nil || now.Unix() > expUnix {
		return false
	}
	sig, err := hex.DecodeString(sigHex)
	if err != nil {
		return false
	}
	mac := hmac.New(sha256.New, secret)
	mac.Write([]byte(payload))
	return subtle.ConstantTimeCompare(sig, mac.Sum(nil)) == 1
}

// EnsureTLSCert loads an existing self-signed TLS certificate and key or generates a new ECDSA P-256
// pair at certPath/keyPath. It returns the loaded tls.Certificate and its lowercase SHA-256 hex fingerprint.
func EnsureTLSCert(certPath, keyPath string) (tls.Certificate, string, error) {
	if cert, err := tls.LoadX509KeyPair(certPath, keyPath); err == nil && len(cert.Certificate) > 0 {
		sum := sha256.Sum256(cert.Certificate[0])
		return cert, hex.EncodeToString(sum[:]), nil
	}

	priv, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return tls.Certificate{}, "", err
	}
	serialLimit := new(big.Int).Lsh(big.NewInt(1), 128)
	serial, err := rand.Int(rand.Reader, serialLimit)
	if err != nil {
		return tls.Certificate{}, "", err
	}

	now := time.Now()
	tmpl := x509.Certificate{
		SerialNumber: serial,
		Subject: pkix.Name{
			CommonName:   "OpenMixPad",
			Organization: []string{"OpenMixPad"},
		},
		NotBefore:             now.Add(-24 * time.Hour),
		NotAfter:              now.Add(10 * 365 * 24 * time.Hour),
		KeyUsage:              x509.KeyUsageKeyEncipherment | x509.KeyUsageDigitalSignature,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
		DNSNames:              []string{"localhost", "openmixpad.local"},
		IPAddresses:           []net.IP{net.ParseIP("127.0.0.1"), net.ParseIP("10.201.126.1")},
	}
	derBytes, err := x509.CreateCertificate(rand.Reader, &tmpl, &tmpl, &priv.PublicKey, priv)
	if err != nil {
		return tls.Certificate{}, "", err
	}
	keyBytes, err := x509.MarshalECPrivateKey(priv)
	if err != nil {
		return tls.Certificate{}, "", err
	}

	if err := os.MkdirAll(filepath.Dir(certPath), 0755); err != nil {
		return tls.Certificate{}, "", err
	}
	if err := os.WriteFile(certPath, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: derBytes}), 0644); err != nil {
		return tls.Certificate{}, "", err
	}
	if err := os.WriteFile(keyPath, pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: keyBytes}), 0600); err != nil {
		return tls.Certificate{}, "", err
	}

	cert, err := tls.LoadX509KeyPair(certPath, keyPath)
	if err != nil {
		return tls.Certificate{}, "", err
	}
	if len(cert.Certificate) == 0 {
		return tls.Certificate{}, "", errors.New("generated TLS certificate is empty")
	}
	sum := sha256.Sum256(cert.Certificate[0])
	return cert, hex.EncodeToString(sum[:]), nil
}

func isLoopbackRequest(r *http.Request) bool {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		host = r.RemoteAddr
	}
	ip := net.ParseIP(strings.Trim(host, "[]"))
	return ip != nil && ip.IsLoopback()
}

// The markers wifi_failover.sh keeps while the Wi-Fi setup hotspot is up: the full mode's (also read by the UI watchdog)
// and the setup hotspot's, which covers the silent mode too. Each holds the supervisor's pid; a marker whose process is gone
// is stale and counts for nothing.
var apMarkers = []string{"/tmp/wifi_recovery_ap.pid", "/tmp/wifi_setup_ap.pid"}

// isAPModeActive: the device is a setup hotspot. The console then asks for no password (docs/architecture/
// wifi_recovery_and_provisioning.md, section 6.8: the owner's decision, so a person joined to the hotspot can reach it).
func (s *Server) isAPModeActive() bool {
	if s.o.IsAPMode != nil {
		return s.o.IsAPMode()
	}
	for _, marker := range apMarkers {
		raw, err := os.ReadFile(marker)
		if err != nil {
			continue
		}
		pid, err := strconv.Atoi(strings.TrimSpace(string(raw)))
		if err != nil || pid <= 0 {
			continue
		}
		if _, statErr := os.Stat(fmt.Sprintf("/proc/%d", pid)); statErr == nil {
			return true
		}
	}
	return false
}

func (s *Server) isPWRecoveryActive() bool {
	s.pwRecoveryMu.Lock()
	until := s.pwRecoveryUntil
	s.pwRecoveryMu.Unlock()
	return !until.IsZero() && time.Now().Before(until)
}

func (s *Server) webPasswordHash() string {
	if s.dev == nil {
		return ""
	}
	vals, ok := s.dev.GetConfigNamespace("system")
	if !ok {
		return ""
	}
	return strings.TrimSpace(vals["web_password_hash"])
}

func (s *Server) hasValidSession(r *http.Request) bool {
	c, err := r.Cookie(sessionCookie)
	if err != nil || c == nil {
		return false
	}
	s.sessionMu.Lock()
	secret := s.sessionSecret
	s.sessionMu.Unlock()
	return verifySessionToken(secret, c.Value, time.Now())
}

// setSessionCookie logs the browser in: only for a request whose password was checked.
func (s *Server) setSessionCookie(w http.ResponseWriter, r *http.Request) {
	s.sessionMu.Lock()
	secret := s.sessionSecret
	s.sessionMu.Unlock()
	http.SetCookie(w, &http.Cookie{
		Name:     sessionCookie,
		Value:    signSessionToken(secret, time.Now().Add(sessionTTL).Unix()),
		Path:     "/",
		MaxAge:   int(sessionTTL.Seconds()),
		HttpOnly: true,
		Secure:   r.TLS != nil,
		SameSite: http.SameSiteLaxMode,
	})
}

// endSessions makes every session cookie invalid and closes the live connections (WebSocket, SSE) that were let in
// before it, except those of the device itself and of the associated Home Assistant, which has its own token.
func (s *Server) endSessions() error {
	secret := make([]byte, 32)
	if _, err := rand.Read(secret); err != nil {
		return err
	}
	s.sessionMu.Lock()
	defer s.sessionMu.Unlock()
	s.sessionSecret = secret
	if s.sessionsEnded != nil { // nil: a new server, which has no session yet
		close(s.sessionsEnded)
	}
	s.sessionsEnded = make(chan struct{})
	return nil
}

// sessionsEndedChan is closed by the next endSessions.
func (s *Server) sessionsEndedChan() <-chan struct{} {
	s.sessionMu.Lock()
	defer s.sessionMu.Unlock()
	return s.sessionsEnded
}

func (s *Server) stopPWRecovery() {
	s.pwRecoveryMu.Lock()
	wasActive := !s.pwRecoveryUntil.IsZero() && time.Now().Before(s.pwRecoveryUntil)
	s.pwRecoveryUntil = time.Time{}
	s.pwRecoveryMu.Unlock()
	if !wasActive {
		return
	}
	if s.o.PWRecoveryStop != nil {
		s.o.PWRecoveryStop()
		return
	}
	if _, err := os.Stat("/oem/pw_recovery.sh"); err == nil {
		_ = exec.Command("/oem/pw_recovery.sh", "stop").Start()
	}
}

func sanitizeNamespace(ns string, vals map[string]string) map[string]string {
	if vals == nil {
		return nil
	}
	out := make(map[string]string, len(vals))
	for k, v := range vals {
		if ns == "system" && k == "web_password_hash" {
			if strings.TrimSpace(v) != "" {
				out["web_password_set"] = "true"
			} else {
				out["web_password_set"] = "false"
			}
			continue
		}
		if ns == "ha_link" && k == "ha_token" {
			continue
		}
		out[k] = v
	}
	return out
}

// sanitizeState removes the secrets of the "config" part of a state snapshot, which it changes in place.
func sanitizeState(st map[string]any) map[string]any {
	if cfg, ok := st["config"].(map[string]map[string]string); ok {
		st["config"] = sanitizeConfigMap(cfg)
	}
	return st
}

// sanitizeConfigEvent returns the payload of a "config" event (namespace, settings) without its secrets. The payload is
// shared by every subscriber of the device, so it is copied.
func sanitizeConfigEvent(data any) any {
	m, ok := data.(map[string]any)
	if !ok {
		return data
	}
	ns, _ := m["namespace"].(string)
	vals, ok := m["settings"].(map[string]string)
	if !ok {
		return data
	}
	out := make(map[string]any, len(m))
	for k, v := range m {
		out[k] = v
	}
	out["settings"] = sanitizeNamespace(ns, vals)
	return out
}

// checkConfigWrite refuses the credentials on the generic configuration API: the password changes only through
// /api/auth/password, which asks for the current one, and ha_token only through the association.
func checkConfigWrite(ns string, values map[string]string) error {
	if _, ok := values["web_password_hash"]; ok && ns == "system" {
		return errors.New("the password is changed with /api/auth/password")
	}
	if _, ok := values["ha_token"]; ok && ns == "ha_link" {
		return errors.New("ha_token is set by the Home Assistant association")
	}
	return nil
}

func sanitizeConfigMap(cfg map[string]map[string]string) map[string]map[string]string {
	if cfg == nil {
		return nil
	}
	out := make(map[string]map[string]string, len(cfg))
	for ns, vals := range cfg {
		out[ns] = sanitizeNamespace(ns, vals)
	}
	return out
}

func (s *Server) withWebAuth(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		p := r.URL.Path
		if p == "/healthz" ||
			p == "/api/health" ||
			p == "/api/locale" ||
			strings.HasPrefix(p, "/api/i18n/web/") ||
			p == "/i18n.js" ||
			p == "/api/auth/status" ||
			p == "/api/auth/login" ||
			p == "/api/auth/logout" ||
			p == "/" ||
			p == "/index.html" ||
			p == "/favicon.ico" ||
			isLoopbackRequest(r) {
			next.ServeHTTP(w, r)
			return
		}

		hash := s.webPasswordHash()
		if hash == "" || s.isAPModeActive() || s.isPWRecoveryActive() {
			next.ServeHTTP(w, r)
			return
		}
		if s.hasValidSession(r) || s.hasValidHAToken(r) {
			next.ServeHTTP(w, r)
			return
		}
		if _, p, ok := r.BasicAuth(); ok {
			ok, blocked := s.checkPassword(clientIP(r), p, hash)
			if blocked > 0 {
				writeAuthBlocked(w, blocked)
				return
			}
			if ok {
				next.ServeHTTP(w, r)
				return
			}
		}
		if s.o.BasicAuth != "" {
			if _, _, ok := r.BasicAuth(); ok {
				next.ServeHTTP(w, r)
				return
			}
		}
		writeError(w, http.StatusUnauthorized, "authentication required")
	})
}

func (s *Server) handleAuthStatus(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	hash := s.webPasswordHash()
	apMode := s.isAPModeActive()
	recActive := s.isPWRecoveryActive()
	authed := hash == "" || apMode || recActive || s.hasValidSession(r) || s.hasValidHAToken(r)
	writeJSON(w, http.StatusOK, map[string]any{
		"password_set":    hash != "",
		"authenticated":   authed,
		"ap_mode":         apMode,
		"recovery_active": recActive,
	})
}

func (s *Server) handleAuthLogin(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	var req struct {
		Password string `json:"password"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid JSON")
		return
	}
	hash := s.webPasswordHash()
	if hash != "" && !s.isAPModeActive() && !s.isPWRecoveryActive() {
		ok, blocked := s.checkPassword(clientIP(r), req.Password, hash)
		if blocked > 0 {
			writeAuthBlocked(w, blocked)
			return
		}
		if !ok {
			writeError(w, http.StatusUnauthorized, "invalid password")
			return
		}
		// Not on the setup hotspot or during a password recovery: access given without a password ends with them.
		s.setSessionCookie(w, r)
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "authenticated": true})
}

func (s *Server) handleAuthLogout(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	// Only someone logged in may end the sessions: this path is open to everybody.
	if s.hasValidSession(r) {
		if err := s.endSessions(); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
	}
	http.SetCookie(w, &http.Cookie{
		Name:     sessionCookie,
		Value:    "",
		Path:     "/",
		MaxAge:   -1,
		HttpOnly: true,
		Secure:   r.TLS != nil,
		SameSite: http.SameSiteLaxMode,
	})
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleAuthPassword(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	if s.dev == nil {
		writeError(w, http.StatusServiceUnavailable, "device engine unavailable")
		return
	}
	var req struct {
		Password        string `json:"password"`
		CurrentPassword string `json:"current_password"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid JSON")
		return
	}
	hash := s.webPasswordHash()
	if hash != "" && !s.isAPModeActive() && !s.isPWRecoveryActive() {
		ok, blocked := s.checkPassword(clientIP(r), req.CurrentPassword, hash)
		if blocked > 0 {
			writeAuthBlocked(w, blocked)
			return
		}
		if !ok {
			writeError(w, http.StatusUnauthorized, "current password is incorrect")
			return
		}
	}
	newHash, err := HashPassword(req.Password)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if err := s.dev.SetConfigNamespace("system", map[string]string{"web_password_hash": newHash}); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	s.stopPWRecovery()
	if err := s.endSessions(); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if newHash != "" {
		s.setSessionCookie(w, r)
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "password_set": newHash != ""})
}

func (s *Server) handleAuthRecovery(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	if !isLoopbackRequest(r) {
		writeError(w, http.StatusForbidden, "password recovery must be triggered from device")
		return
	}
	until := time.Now().Add(pwRecoveryTTL)
	s.pwRecoveryMu.Lock()
	s.pwRecoveryUntil = until
	s.pwRecoveryMu.Unlock()
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "expires_at": until.UTC().Format(time.RFC3339)})
}
