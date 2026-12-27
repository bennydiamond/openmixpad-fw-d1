package webd

import (
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"mixpad/internal/unixcrypt"
)

const testShadow = "root:$1$82736451$D4SKnuSj45URRHZiL9UYp.:10933:0:99999:7:::\ndaemon:*:10933:0:99999:7:::\ndbus:*:::::::\n"

// testKey is a key with the structure of a real one.
func testKey(kind string) string {
	var blob []byte
	for _, part := range []string{kind, "nistp256", strings.Repeat("k", 65)} {
		blob = binary.BigEndian.AppendUint32(blob, uint32(len(part)))
		blob = append(blob, part...)
	}
	return kind + " " + base64.StdEncoding.EncodeToString(blob)
}

var testKeys = "# a comment\n#" + testKey("ssh-rsa") + "\n" + testKey("ssh-ed25519") + " one\nno-pty " +
	testKey("ecdsa-sha2-nistp256") + " two\n" + testKey("ssh-rsa") + " three\n"

// sshServer has a console password ("secret"), the default SSH password and two usable keys. The loop applies nothing.
func sshServer(t *testing.T, change func(*Options)) (*Server, string) {
	t.Helper()
	root := t.TempDir()
	for path, data := range map[string]string{sshShadowPath: testShadow, sshKeysPath: testKeys, "/userdata/cfg/x": "", "/orb_data/x": "", "/run/x": ""} {
		full := filepath.Join(root, path)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte(data), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	hash, err := HashPassword("secret")
	if err != nil {
		t.Fatal(err)
	}
	dev := newMockDevice()
	if err := dev.SetConfigNamespace("system", map[string]string{"web_password_hash": hash}); err != nil {
		t.Fatal(err)
	}
	o := Options{Device: dev, UpdateRoot: root, IsAPMode: func() bool { return true }, SSHApplyWait: time.Millisecond,
		SSHState: func() string { return sshOn }}
	if change != nil {
		change(&o)
	}
	return newRealServer(t, o), root
}

func postSSH(s *Server, body string) *httptest.ResponseRecorder {
	return do(s, http.MethodPost, "/api/system/ssh", body, nil)
}

func readFile(t *testing.T, path string) string {
	t.Helper()
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return string(raw)
}

func TestSSHStatus(t *testing.T) {
	s, _ := sshServer(t, nil)
	rec := do(s, http.MethodGet, "/api/system/ssh", "", nil)
	var got sshStatus
	if err := json.Unmarshal(rec.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if want := (sshStatus{Mode: "on", Applied: true, Keys: 2, AuthorizedKeys: testKeys, DefaultPassword: true, ConsolePasswordSet: true}); got != want {
		t.Errorf("got %+v, want %+v", got, want)
	}
	if strings.Contains(rec.Body.String(), "$1$") {
		t.Error("the password hash is in the answer")
	}
}

// The server of these tests is in hotspot mode, where the rest of the console asks for no password.
func TestSSHChangesNeedTheConsolePassword(t *testing.T) {
	s, root := sshServer(t, nil)
	for _, body := range []string{
		`{"mode":"off"}`,
		`{"password":"long enough","console_password":"wrong"}`,
	} {
		if rec := postSSH(s, body); rec.Code != http.StatusForbidden && rec.Code != http.StatusTooManyRequests {
			t.Errorf("%s: status %d", body, rec.Code)
		}
	}
	if _, err := os.Stat(filepath.Join(root, sshAccessPath)); err == nil {
		t.Error("the mode changed")
	}
	if readFile(t, filepath.Join(root, sshShadowPath)) != testShadow {
		t.Error("the password changed")
	}

	s, _ = sshServer(t, func(o *Options) { o.Device = newMockDevice() })
	if rec := postSSH(s, `{"mode":"off","console_password":""}`); rec.Code != http.StatusForbidden {
		t.Errorf("no console password: status %d", rec.Code)
	}
}

func TestSSHPasswordChange(t *testing.T) {
	s, root := sshServer(t, nil)
	if rec := postSSH(s, `{"password":"a new passphrase","console_password":"secret"}`); rec.Code != http.StatusOK {
		t.Fatalf("status %d: %s", rec.Code, rec.Body)
	}
	shadow := readFile(t, filepath.Join(root, sshShadowPath))
	if !unixcrypt.Verify("a new passphrase", rootHash([]byte(shadow))) {
		t.Errorf("the new password does not match: %s", shadow)
	}
	if !strings.Contains(shadow, ":10933:0:99999:7:::\ndaemon:*:10933:0:99999:7:::\ndbus:*:::::::\n# sha256 ") {
		t.Errorf("the other accounts changed: %s", shadow)
	}
	if st, _ := os.Stat(filepath.Join(root, sshShadowPath)); st.Mode().Perm() != 0o600 {
		t.Errorf("mode %v", st.Mode())
	}
	if s.sshStatus().DefaultPassword {
		t.Error("still reported as the default password")
	}
}

func TestSSHRefusedValues(t *testing.T) {
	s, root := sshServer(t, nil)
	for _, body := range []string{
		`{"password":"short","console_password":"secret"}`,
		`{"password":"line\nbreak in it","console_password":"secret"}`,
		`{"password":"` + strings.Repeat("x", 129) + `","console_password":"secret"}`,
		`{"password":"long enough","mode":"maybe","console_password":"secret"}`,
	} {
		if rec := postSSH(s, body); rec.Code != http.StatusBadRequest {
			t.Errorf("%s: status %d", body, rec.Code)
		}
	}
	if err := os.WriteFile(filepath.Join(root, updateMarker), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if rec := postSSH(s, `{"password":"long enough","console_password":"secret"}`); rec.Code == http.StatusOK {
		t.Error("the password changed during an update")
	}
	if readFile(t, filepath.Join(root, sshShadowPath)) != testShadow {
		t.Error("the password changed")
	}
}

func TestSSHModes(t *testing.T) {
	state := sshOn
	s, root := sshServer(t, func(o *Options) { o.SSHState = func() string { return state } })
	set := func(mode string) sshStatus {
		t.Helper()
		rec := postSSH(s, `{"mode":"`+mode+`","console_password":"secret"}`)
		if rec.Code != http.StatusOK {
			t.Fatalf("%s: status %d: %s", mode, rec.Code, rec.Body)
		}
		var st sshStatus
		if err := json.Unmarshal(rec.Body.Bytes(), &st); err != nil {
			t.Fatal(err)
		}
		return st
	}
	if st := set(sshOff); st.Mode != sshOff || st.Applied {
		t.Errorf("the server still runs, and the answer is %+v", st)
	}
	if got := readFile(t, filepath.Join(root, sshAccessPath)); got != "off\n" {
		t.Errorf("file %q", got)
	}
	state = sshKeys
	if st := set(sshKeys); st.Mode != sshKeys || !st.Applied {
		t.Errorf("got %+v", st)
	}
	state = sshOn
	if st := set(sshOn); st.Mode != sshOn || !st.Applied {
		t.Errorf("got %+v", st)
	}

	// Without a key the server can use, keys only would lock everybody out.
	if err := os.WriteFile(filepath.Join(root, sshKeysPath), []byte(testKey("ssh-ed25519")+"\n"+testKey("ssh-rsa")[:60]+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if rec := postSSH(s, `{"mode":"keys","console_password":"secret"}`); rec.Code != http.StatusConflict {
		t.Errorf("keys only without a key: status %d", rec.Code)
	}
	if s.sshMode() != sshOn {
		t.Error("the mode changed")
	}
}

func TestSSHModeOfCommand(t *testing.T) {
	for cmdline, want := range map[string]string{
		"/usr/sbin/dropbear\x00-R\x00-B\x00-p\x0022\x00":       sshOn,
		"/usr/sbin/dropbear\x00-R\x00-B\x00-s\x00-p\x0022\x00": sshKeys,
	} {
		if got := sshModeOfCommand([]byte(cmdline)); got != want {
			t.Errorf("%q: %s, want %s", cmdline, got, want)
		}
	}
}

// Settings that S50dropbear found damaged are reported as the defaults, and saving writes both files again.
func TestSSHDamagedSettings(t *testing.T) {
	s, root := sshServer(t, nil)
	marker := filepath.Join(root, sshDamagedPath)
	write := func(path, data string) {
		t.Helper()
		if err := os.WriteFile(path, []byte(data), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	write(marker, "password\n")
	write(filepath.Join(root, sshAccessPath), "off\n")
	write(filepath.Join(root, sshShadowPath), "\x00\x00ro")
	if st := s.sshStatus(); st.Damaged != "password" || st.Mode != sshOn || !st.DefaultPassword {
		t.Errorf("got %+v", st)
	}
	if rec := postSSH(s, `{"mode":"on","console_password":"secret"}`); rec.Code != http.StatusConflict {
		t.Errorf("a damaged password kept: status %d", rec.Code)
	}
	if rec := postSSH(s, `{"password":"a new passphrase","console_password":"secret"}`); rec.Code != http.StatusOK {
		t.Fatalf("status %d: %s", rec.Code, rec.Body)
	}
	if got := readFile(t, filepath.Join(root, sshAccessPath)); got != "on\n" {
		t.Errorf("mode file %q", got)
	}
	if shadow := readFile(t, filepath.Join(root, sshShadowPath)); !unixcrypt.Verify("a new passphrase", rootHash([]byte(shadow))) {
		t.Errorf("shadow %q", shadow)
	}
}

// The boot script must accept what the console writes, and nothing that was altered.
func TestSSHPasswordFileAgainstBootScript(t *testing.T) {
	script, err := filepath.Abs("../../../../../services/S50dropbear")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(script); err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(t.TempDir(), "shadow")
	accepted := func(data []byte) bool {
		if err := os.WriteFile(file, data, 0o600); err != nil {
			t.Fatal(err)
		}
		cmd := exec.Command("sh", "-c", `. "$1"; shadow_ok "$2"`, "sh", script, file)
		cmd.Env = append(os.Environ(), "MIXPAD_SOURCE_ONLY=1")
		return cmd.Run() == nil
	}
	hash, err := unixcrypt.HashSHA512("a new passphrase")
	if err != nil {
		t.Fatal(err)
	}
	for name, old := range map[string]string{"provisioned": testShadow, "missing": "", "garbage": "\x00\xffroot:x\nroot:y\n"} {
		if data := shadowWith([]byte(old), hash); !accepted(data) {
			t.Errorf("%s: refused: %q", name, data)
		}
	}
	good := shadowWith([]byte(testShadow), hash)
	if again := shadowWith(good, hash); string(again) != string(good) {
		t.Errorf("a second change alters the rest: %q", again)
	}
	end := strings.Index(string(good), "# sha256")
	for i := 0; i < end; i += 7 {
		bad := []byte(string(good))
		bad[i] ^= 1
		if accepted(bad) {
			t.Errorf("accepted with byte %d changed", i)
		}
	}
	for _, n := range []int{0, 4, 40, 100} {
		if accepted(good[:n]) {
			t.Errorf("accepted when cut at %d bytes", n)
		}
	}
}

func TestSSHKeysChange(t *testing.T) {
	s, root := sshServer(t, nil)
	post := func(keys, mode string) *httptest.ResponseRecorder {
		body, _ := json.Marshal(map[string]string{"authorized_keys": keys, "mode": mode, "console_password": "secret"})
		return postSSH(s, string(body))
	}
	for name, keys := range map[string]string{
		"private key": "-----BEGIN OPENSSH PRIVATE KEY-----\nabc",
		"new Ed25519": strings.Replace(testKey("ssh-ed25519"), "a", "b", 1) + " other",
		"cut key":     testKey("ssh-rsa")[:60],
		"not a key":   "hello",
		"too long":    strings.Repeat("#", sshKeysMax+1),
	} {
		if rec := post(keys, ""); rec.Code != http.StatusBadRequest {
			t.Errorf("%s: status %d", name, rec.Code)
		}
	}
	if s.authorizedKeys() != testKeys {
		t.Error("the keys changed")
	}

	// The Ed25519 line already installed does not get in the way; Windows line ends and blank lines go.
	added := testKey("ecdsa-sha2-nistp384") + " new"
	if rec := post(strings.ReplaceAll(testKeys, "\n", "\r\n")+"\r\n"+added, ""); rec.Code != http.StatusOK {
		t.Fatalf("status %d: %s", rec.Code, rec.Body)
	}
	for _, path := range []string{sshKeysPath, sshLiveKeys} {
		if got := readFile(t, filepath.Join(root, path)); got != testKeys+added+"\n" {
			t.Errorf("%s: %q", path, got)
		}
	}

	if rec := post("", sshKeys); rec.Code != http.StatusConflict {
		t.Errorf("keys only and no key: status %d", rec.Code)
	}
	if rec := post(added, sshKeys); rec.Code != http.StatusOK {
		t.Errorf("a first key and keys only together: status %d", rec.Code)
	}
	if rec := post("", ""); rec.Code != http.StatusConflict {
		t.Errorf("the last key removed with keys only: status %d", rec.Code)
	}
	if rec := post("", sshOn); rec.Code != http.StatusOK || s.authorizedKeys() != "" {
		t.Errorf("all keys removed: status %d", rec.Code)
	}
}
