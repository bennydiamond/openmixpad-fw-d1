package webd

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
)

// Guesses sent together must not all be checked before the first failure blocks the address.
func TestParallelGuessesAreLimited(t *testing.T) {
	hash, err := HashPassword("secret")
	if err != nil {
		t.Fatal(err)
	}
	const guesses = 20
	for name, request := range map[string]func() *http.Request{
		"login": func() *http.Request {
			return httptest.NewRequest(http.MethodPost, "/api/auth/login", strings.NewReader(`{"password":"wrong"}`))
		},
		"password change": func() *http.Request {
			req := httptest.NewRequest(http.MethodPost, "/api/auth/password",
				strings.NewReader(`{"password":"mine","current_password":"wrong"}`))
			return req // sent with a session, below
		},
		"basic auth": func() *http.Request {
			req := httptest.NewRequest(http.MethodGet, "/api/config", nil)
			req.SetBasicAuth("", "wrong")
			return req
		},
	} {
		t.Run(name, func(t *testing.T) {
			now := time.Now() // stands still: no block ends during the test
			dev := newMockDevice()
			if err := dev.SetConfigNamespace("system", map[string]string{"web_password_hash": hash}); err != nil {
				t.Fatal(err)
			}
			s := newRealServer(t, Options{Device: dev, IsAPMode: func() bool { return false }, Now: func() time.Time { return now }})
			send := func(req *http.Request, addr string) int {
				req.RemoteAddr = addr
				rec := httptest.NewRecorder()
				s.Handler().ServeHTTP(rec, req)
				return rec.Code
			}
			login := httptest.NewRecorder()
			s.Handler().ServeHTTP(login, httptest.NewRequest(http.MethodPost, "/api/auth/login", strings.NewReader(`{"password":"secret"}`)))
			codes := make([]int, guesses)
			var wg sync.WaitGroup
			for i := range codes {
				wg.Add(1)
				go func() {
					defer wg.Done()
					req := request()
					if name == "password change" {
						req.AddCookie(login.Result().Cookies()[0])
					}
					codes[i] = send(req, "192.168.1.99:1111")
				}()
			}
			wg.Wait()
			n := map[int]int{}
			for _, c := range codes {
				n[c]++
			}
			if n[http.StatusUnauthorized] != 1 || n[http.StatusTooManyRequests] != guesses-1 {
				t.Errorf("answers %v, want one checked and %d refused", n, guesses-1)
			}
			// The next wait is that of a first failure, not of twenty; other addresses are not blocked.
			if rem, _ := s.checkAuthRateLimit("192.168.1.99"); rem > 2 {
				t.Errorf("blocked for %d s after one checked guess", rem)
			}
			right := httptest.NewRequest(http.MethodPost, "/api/auth/login", strings.NewReader(`{"password":"secret"}`))
			if code := send(right, "192.168.1.50:1111"); code != http.StatusOK {
				t.Errorf("the owner's login from another address = %d, want 200", code)
			}
		})
	}
}
