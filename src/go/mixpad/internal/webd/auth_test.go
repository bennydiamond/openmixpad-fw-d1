package webd

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestHashAndVerifyPassword(t *testing.T) {
	hash, err := HashPassword("s3cr3t-pass!")
	if err != nil {
		t.Fatalf("HashPassword: %v", err)
	}
	if !strings.HasPrefix(hash, "pbkdf2_sha256$") {
		t.Fatalf("unexpected hash format: %q", hash)
	}
	if !VerifyPassword("s3cr3t-pass!", hash) {
		t.Fatal("VerifyPassword returned false for valid password")
	}
	if VerifyPassword("wrong", hash) {
		t.Fatal("VerifyPassword returned true for wrong password")
	}
}

func TestEnsureTLSCert(t *testing.T) {
	dir := t.TempDir()
	certPath := filepath.Join(dir, "tls.crt")
	keyPath := filepath.Join(dir, "tls.key")

	_, fp1, err := EnsureTLSCert(certPath, keyPath)
	if err != nil {
		t.Fatalf("EnsureTLSCert create: %v", err)
	}
	if len(fp1) != 64 {
		t.Fatalf("fingerprint len = %d, want 64", len(fp1))
	}
	_, fp2, err := EnsureTLSCert(certPath, keyPath)
	if err != nil {
		t.Fatalf("EnsureTLSCert reload: %v", err)
	}
	if fp1 != fp2 {
		t.Fatalf("reloaded fingerprint %q != %q", fp2, fp1)
	}
}

func TestWebAuthLoginRecoveryAndRedaction(t *testing.T) {
	apMode := false
	stopped := false
	mock := newMockDevice()
	s, err := New(context.Background(), Options{
		Device:         mock,
		IsAPMode:       func() bool { return apMode },
		PWRecoveryStop: func() { stopped = true },
	})
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	defer s.Close()

	// Set password via API while no password is set yet.
	req := httptest.NewRequest(http.MethodPost, "/api/auth/password", strings.NewReader(`{"password":"my-password"}`))
	req.RemoteAddr = "192.168.1.50:12345"
	rec := httptest.NewRecorder()
	s.Handler().ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("set initial password = %d %s", rec.Code, rec.Body.String())
	}

	// Unauthenticated /api/config must fail with 401.
	req = httptest.NewRequest(http.MethodGet, "/api/config", nil)
	req.RemoteAddr = "192.168.1.50:12345"
	rec = httptest.NewRecorder()
	s.Handler().ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("unauthenticated /api/config = %d, want 401", rec.Code)
	}

	// Login with password -> gets session cookie, then /api/config succeeds and redacts hash.
	req = httptest.NewRequest(http.MethodPost, "/api/auth/login", strings.NewReader(`{"password":"my-password"}`))
	req.RemoteAddr = "192.168.1.50:12345"
	rec = httptest.NewRecorder()
	s.Handler().ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("login = %d %s", rec.Code, rec.Body.String())
	}
	cookies := rec.Result().Cookies()
	if len(cookies) == 0 {
		t.Fatal("expected session cookie on login")
	}

	req = httptest.NewRequest(http.MethodGet, "/api/config", nil)
	req.RemoteAddr = "192.168.1.50:12345"
	req.AddCookie(cookies[0])
	rec = httptest.NewRecorder()
	s.Handler().ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("authenticated /api/config = %d %s", rec.Code, rec.Body.String())
	}
	if strings.Contains(rec.Body.String(), "pbkdf2_sha256") {
		t.Fatalf("password hash leaked in /api/config: %s", rec.Body.String())
	}
	var cfg map[string]map[string]string
	_ = json.Unmarshal(rec.Body.Bytes(), &cfg)
	if cfg["system"]["web_password_set"] != "true" {
		t.Fatalf("web_password_set = %q, want true", cfg["system"]["web_password_set"])
	}

	// AP mode bypasses auth.
	apMode = true
	req = httptest.NewRequest(http.MethodGet, "/api/config", nil)
	req.RemoteAddr = "10.201.126.50:12345"
	rec = httptest.NewRecorder()
	s.Handler().ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("AP mode /api/config = %d, want 200", rec.Code)
	}
	apMode = false

	// Remote /api/auth/recovery must be rejected (401/403); loopback succeeds and unlocks Web UI.
	req = httptest.NewRequest(http.MethodPost, "/api/auth/recovery", nil)
	req.RemoteAddr = "192.168.1.50:12345"
	rec = httptest.NewRecorder()
	s.Handler().ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized && rec.Code != http.StatusForbidden {
		t.Fatalf("remote /api/auth/recovery = %d, want 401 or 403", rec.Code)
	}

	req = httptest.NewRequest(http.MethodPost, "/api/auth/recovery", nil)
	req.RemoteAddr = "127.0.0.1:44444"
	rec = httptest.NewRecorder()
	s.Handler().ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("loopback /api/auth/recovery = %d %s", rec.Code, rec.Body.String())
	}

	// During recovery, unauthenticated /api/config works and saving new password ends recovery.
	req = httptest.NewRequest(http.MethodPost, "/api/auth/password", strings.NewReader(`{"password":"new-password"}`))
	req.RemoteAddr = "192.168.1.50:12345"
	rec = httptest.NewRecorder()
	s.Handler().ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("reset password during recovery = %d %s", rec.Code, rec.Body.String())
	}
	if !stopped {
		t.Fatal("expected PWRecoveryStop to be called when password saved during recovery")
	}
}

func TestLoginBruteForceBackoff(t *testing.T) {
	now := time.Unix(1700000000, 0)
	mock := newMockDevice()
	s, err := New(context.Background(), Options{
		Device: mock,
		Now:    func() time.Time { return now },
	})
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	defer s.Close()

	req := httptest.NewRequest(http.MethodPost, "/api/auth/password", strings.NewReader(`{"password":"secret"}`))
	req.RemoteAddr = "192.168.1.50:12345"
	rec := httptest.NewRecorder()
	s.Handler().ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("set password = %d", rec.Code)
	}

	// 1st wrong password -> 401 and arms 1s cooldown.
	req = httptest.NewRequest(http.MethodPost, "/api/auth/login", strings.NewReader(`{"password":"wrong"}`))
	req.RemoteAddr = "192.168.1.99:1111"
	rec = httptest.NewRecorder()
	s.Handler().ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("1st bad login = %d, want 401", rec.Code)
	}

	// Immediate retry (even with right password) -> 429 Too Many Requests.
	req = httptest.NewRequest(http.MethodPost, "/api/auth/login", strings.NewReader(`{"password":"secret"}`))
	req.RemoteAddr = "192.168.1.99:1111"
	rec = httptest.NewRecorder()
	s.Handler().ServeHTTP(rec, req)
	if rec.Code != http.StatusTooManyRequests {
		t.Fatalf("immediate retry = %d, want 429", rec.Code)
	}

	// Advance clock past 1s cooldown -> valid login succeeds and resets failures.
	now = now.Add(2 * time.Second)
	req = httptest.NewRequest(http.MethodPost, "/api/auth/login", strings.NewReader(`{"password":"secret"}`))
	req.RemoteAddr = "192.168.1.99:1111"
	rec = httptest.NewRecorder()
	s.Handler().ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("login after cooldown = %d, want 200", rec.Code)
	}
}
