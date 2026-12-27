package webd

import (
	"bufio"
	"context"
	"io"
	"log"
	"mixpad/internal/device"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

const lanAddr = "192.168.1.50:12345"

// do sends a request as a host of the LAN would and returns the answer.
func do(s *Server, method, path, body string, cookie *http.Cookie) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, path, strings.NewReader(body))
	req.RemoteAddr = lanAddr
	if cookie != nil {
		req.AddCookie(cookie)
	}
	rec := httptest.NewRecorder()
	s.Handler().ServeHTTP(rec, req)
	return rec
}

func sessionOf(t *testing.T, rec *httptest.ResponseRecorder) *http.Cookie {
	t.Helper()
	for _, c := range rec.Result().Cookies() {
		if c.Name == sessionCookie && c.Value != "" {
			return c
		}
	}
	t.Fatalf("no session cookie: %d %s", rec.Code, rec.Body.String())
	return nil
}

// newRealServer is a server made by New: newTestServer has no sessions and does not forward the device's events.
func newRealServer(t *testing.T, o Options) *Server {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	o.Log = log.New(io.Discard, "", 0)
	o.MediaBackend = nopMediaBackend{}
	o.MediaStatePath = filepath.Join(t.TempDir(), "media.json")
	s, err := New(ctx, o)
	if err != nil {
		t.Fatal(err)
	}
	return s
}

func deviceWithSecrets(t *testing.T) (*mockDevice, *Server) {
	t.Helper()
	mock := newMockDevice()
	_ = mock.SetConfigNamespace("system", map[string]string{"web_password_hash": "SECRET-HASH", "timezone": "UTC"})
	_ = mock.SetConfigNamespace("ha_link", map[string]string{"instance_id": "abc", "ha_token": "SECRET-TOKEN"})
	return mock, newRealServer(t, Options{Device: mock, IsAPMode: func() bool { return true }})
}

func TestSecretsNeverLeaveInTheStateOrConfig(t *testing.T) {
	mock, s := deviceWithSecrets(t)
	for _, path := range []string{"/api/state", "/api/config", "/api/config/system", "/api/config/ha_link"} {
		rec := do(s, http.MethodGet, path, "", nil)
		if rec.Code != http.StatusOK || strings.Contains(rec.Body.String(), "SECRET") {
			t.Errorf("GET %s = %d, or a secret in it: %s", path, rec.Code, rec.Body.String())
		}
	}

	// The first frame and the push of a changed namespace, over SSE.
	ts := httptest.NewServer(s.Handler())
	defer ts.Close()
	resp, err := (&http.Client{Timeout: 5 * time.Second}).Get(ts.URL + "/api/events")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	lines := bufio.NewScanner(resp.Body)
	lines.Buffer(nil, 1<<20)
	sent := false
	for lines.Scan() {
		if strings.Contains(lines.Text(), "SECRET") {
			t.Fatalf("a secret in an event: %s", lines.Text())
		}
		if strings.HasPrefix(lines.Text(), "data:") && !sent {
			sent = true
			vals, _ := mock.GetConfigNamespace("system")
			mock.mu.Lock()
			for ch := range mock.subscribers {
				ch <- device.Event{Type: "config", Data: map[string]any{"namespace": "system", "settings": vals}}
			}
			mock.mu.Unlock()
		}
		if strings.Contains(lines.Text(), `"namespace":"system"`) {
			return
		}
	}
	t.Fatal("the config event never came")
}

func TestCredentialsAreNotWritableAsConfiguration(t *testing.T) {
	mock, s := deviceWithSecrets(t)
	for path, body := range map[string]string{
		"/api/config/system":  `{"web_password_hash":""}`,
		"/api/config/ha_link": `{"ha_token":"mine"}`,
	} {
		if rec := do(s, http.MethodPut, path, body, nil); rec.Code != http.StatusForbidden {
			t.Errorf("PUT %s = %d, want 403", path, rec.Code)
		}
	}
	if _, err := s.executeWSCommand(wsCommand{Cmd: "config.set", Namespace: "system",
		Settings: map[string]string{"web_password_hash": ""}}); err == nil {
		t.Error("config.set removed the password")
	}
	if vals, _ := mock.GetConfigNamespace("system"); vals["web_password_hash"] != "SECRET-HASH" {
		t.Errorf("the password changed: %q", vals["web_password_hash"])
	}
	if rec := do(s, http.MethodPut, "/api/config/system", `{"timezone":"Europe/Paris"}`, nil); rec.Code != http.StatusOK {
		t.Errorf("an ordinary setting = %d %s", rec.Code, rec.Body.String())
	}
}

func TestSessionsEndWithThePasswordAndLogout(t *testing.T) {
	s := newRealServer(t, Options{Device: newMockDevice(), IsAPMode: func() bool { return false }})
	allowed := func(c *http.Cookie) bool { return do(s, http.MethodGet, "/api/config", "", c).Code == http.StatusOK }

	if rec := do(s, http.MethodPost, "/api/auth/login", `{"password":""}`, nil); len(rec.Result().Cookies()) != 0 {
		t.Error("a session was given before any password existed")
	}
	first := sessionOf(t, do(s, http.MethodPost, "/api/auth/password", `{"password":"one"}`, nil))
	if !allowed(first) {
		t.Fatal("whoever sets the password is not logged in")
	}
	second := sessionOf(t, do(s, http.MethodPost, "/api/auth/password", `{"password":"two","current_password":"one"}`, first))
	if allowed(first) || !allowed(second) {
		t.Fatal("a password change must end the old session and keep the new one")
	}
	do(s, http.MethodPost, "/api/auth/logout", "", nil)
	if !allowed(second) {
		t.Fatal("a stranger's logout ended the sessions")
	}
	do(s, http.MethodPost, "/api/auth/logout", "", second)
	if allowed(second) {
		t.Fatal("the session survives its logout")
	}
	if rec := do(s, http.MethodGet, "/api/info", "", nil); rec.Code != http.StatusUnauthorized {
		t.Errorf("/api/info without the password = %d, want 401", rec.Code)
	}
}

func TestNoSessionFromPasswordRecovery(t *testing.T) {
	s := newRealServer(t, Options{Device: newMockDevice(), IsAPMode: func() bool { return false }, PWRecoveryStop: func() {}})
	do(s, http.MethodPost, "/api/auth/password", `{"password":"one"}`, nil)
	s.pwRecoveryUntil = time.Now().Add(time.Minute)
	rec := do(s, http.MethodPost, "/api/auth/login", `{"password":"wrong"}`, nil)
	if rec.Code != http.StatusOK || len(rec.Result().Cookies()) != 0 {
		t.Fatalf("login during the recovery = %d with cookies %v", rec.Code, rec.Result().Cookies())
	}
}

// waitClients waits until n live connections are left.
func waitClients(t *testing.T, s *Server, n int64) {
	t.Helper()
	for i := 0; i < 100; i++ {
		if s.sseActive.Load() == n {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("%d live connections, want %d", s.sseActive.Load(), n)
}

func TestLiveConnectionsEndWithTheSessions(t *testing.T) {
	mock := newMockDevice()
	s := newRealServer(t, Options{Device: mock, IsAPMode: func() bool { return false }})
	// Seen from the LAN: the connections of the device itself are kept.
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		r.RemoteAddr = lanAddr
		s.Handler().ServeHTTP(w, r)
	}))
	defer ts.Close()
	r := &haRig{t: t, ts: ts, s: s, mock: mock}
	ha := r.dial()
	r.call(ha, map[string]any{"cmd": "ha.associate", "instance_id": "abc", "instance_name": "Home"})
	r.haToken = "" // which the rig would send
	r.dial()       // a browser, or malware, that connected before there was a password
	resp, err := http.Get(ts.URL + "/api/events")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	waitClients(t, s, 3)

	do(s, http.MethodPost, "/api/auth/password", `{"password":"one"}`, nil)
	waitClients(t, s, 1)
	if res := r.call(ha, map[string]any{"cmd": "ha.status"}); res["ok"] != true {
		t.Fatalf("Home Assistant's connection does not answer any more: %v", res)
	}
}
