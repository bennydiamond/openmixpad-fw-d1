package webd

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unicode"
	"unicode/utf8"

	"mixpad/internal/unixcrypt"
	"mixpad/internal/updatepkg"
)

// The SSH access of the device (GET and POST /api/system/ssh). The mode is one word in sshAccessPath and the root password
// is in sshShadowPath, mounted over /etc/shadow. services/S50dropbear checks both and applies them, at boot and in its
// keepalive loop every 5 seconds: this process never starts or stops the server. When they are damaged it applies the
// defaults instead, and says why in sshDamagedPath.
const (
	sshAccessPath  = "/userdata/cfg/ssh_access"
	sshShadowPath  = "/oem/shadow.custom"
	sshKeysPath    = "/oem/ssh_keys/authorized_keys"
	sshLiveKeys    = "/root/.ssh/authorized_keys" // the copy S50dropbear makes at boot, which the server reads
	updateMarker   = "/orb_data/.update_in_progress"
	sshDamagedPath = "/run/ssh_settings_damaged"

	sshOn   = "on"   // password or key
	sshKeys = "keys" // keys only
	sshOff  = "off"

	sshDefaultPassword = "mixpad" // set by provisioning, and public
	sshPasswordMin     = 8
	sshPasswordMax     = 128
	sshKeysMax         = 16 << 10
	sshApplyWait       = 12 * time.Second // two ticks of the loop, and a margin
)

type sshStatus struct {
	Mode               string `json:"mode"`
	Damaged            string `json:"damaged"` // the setting that is damaged (access, password, keys); empty: none
	Applied            bool   `json:"applied"` // the server does what the mode says
	Keys               int    `json:"keys"`    // keys installed that the server can use
	AuthorizedKeys     string `json:"authorized_keys"`
	DefaultPassword    bool   `json:"default_password"`
	ConsolePasswordSet bool   `json:"console_password_set"`
}

func (s *Server) devicePath(p string) string {
	return filepath.Join(s.o.UpdateRoot, p)
}

// sshDamaged returns why the defaults apply, "" when they do not.
func (s *Server) sshDamaged() string {
	raw, err := os.ReadFile(s.devicePath(sshDamagedPath))
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(raw))
}

// sshMode is the mode in force.
func (s *Server) sshMode() string {
	raw, err := os.ReadFile(s.devicePath(sshAccessPath))
	if err != nil || s.sshDamaged() != "" {
		return sshOn
	}
	switch mode := string(raw); mode {
	case sshKeys + "\n", sshOff + "\n":
		return strings.TrimSpace(mode)
	}
	return sshOn
}

func (s *Server) authorizedKeys() string {
	raw, err := os.ReadFile(s.devicePath(sshKeysPath))
	if err != nil {
		return ""
	}
	return string(raw)
}

// usableKey: the line holds an undamaged key of a type that Dropbear 2019.78 knows: it ignores the others, Ed25519 included.
func usableKey(line string) bool {
	if strings.HasPrefix(strings.TrimSpace(line), "#") {
		return false
	}
	fields := strings.Fields(line)
	for i := 0; i+1 < len(fields); i++ { // the type may follow options
		if (fields[i] == "ssh-rsa" || strings.HasPrefix(fields[i], "ecdsa-sha2-nistp")) && keyBlobOK(fields[i], fields[i+1]) {
			return true
		}
	}
	return false
}

func countUsableKeys(keys string) int {
	n := 0
	for line := range strings.Lines(keys) {
		if usableKey(line) {
			n++
		}
	}
	return n
}

// cleanKeys checks the text of the keys box, one public key per line. A line already installed is kept as it is.
func cleanKeys(text, installed string) (string, error) {
	if len(text) > sshKeysMax {
		return "", errors.New("too many SSH keys")
	}
	if strings.Contains(text, "PRIVATE KEY") {
		return "", errors.New("this is a private key: paste the public one, from the .pub file")
	}
	kept := map[string]bool{}
	for line := range strings.Lines(installed) {
		kept[strings.TrimSpace(line)] = true
	}
	var out strings.Builder
	n := 0
	for line := range strings.Lines(text) {
		n++
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		if !kept[line] && !strings.HasPrefix(line, "#") && !usableKey(line) {
			if strings.Contains(line, "ssh-ed25519") {
				return "", fmt.Errorf("line %d: this device does not support Ed25519 keys, use an ECDSA or RSA key", n)
			}
			return "", fmt.Errorf("line %d is not a complete ECDSA or RSA public key", n)
		}
		out.WriteString(line + "\n")
	}
	return out.String(), nil
}

// keyBlobOK checks the structure of a public key: three fields, each after its length, the first being the type.
func keyBlobOK(kind, encoded string) bool {
	blob, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		return false
	}
	for i := range 3 {
		if len(blob) < 4 {
			return false
		}
		n := uint64(binary.BigEndian.Uint32(blob))
		if blob = blob[4:]; n == 0 || n > uint64(len(blob)) || (i == 0 && string(blob[:n]) != kind) {
			return false
		}
		blob = blob[n:]
	}
	return len(blob) == 0
}

func rootHash(shadow []byte) string {
	for line := range strings.Lines(string(shadow)) {
		if fields := strings.Split(line, ":"); len(fields) > 2 && fields[0] == "root" {
			return fields[1]
		}
	}
	return ""
}

func (s *Server) sshStatus() sshStatus {
	st := sshStatus{Mode: s.sshMode(), AuthorizedKeys: s.authorizedKeys(), ConsolePasswordSet: s.webPasswordHash() != ""}
	st.Keys = countUsableKeys(st.AuthorizedKeys)
	st.Damaged = s.sshDamaged()
	st.Applied = s.sshState() == st.Mode
	if st.Damaged != "" {
		st.DefaultPassword = true
	} else if shadow, err := os.ReadFile(s.devicePath(sshShadowPath)); err == nil {
		st.DefaultPassword = unixcrypt.Verify(sshDefaultPassword, rootHash(shadow))
	}
	return st
}

// sshState says what the SSH server does now, as a mode; "" when that cannot be told.
func (s *Server) sshState() string {
	if s.o.SSHState != nil {
		return s.o.SSHState()
	}
	if !portListening("0016") {
		return sshOff
	}
	pid, err := os.ReadFile("/var/run/dropbear.pid")
	if err != nil {
		return ""
	}
	cmdline, err := os.ReadFile(filepath.Join("/proc", strings.TrimSpace(string(pid)), "cmdline"))
	if err != nil {
		return ""
	}
	return sshModeOfCommand(cmdline)
}

func sshModeOfCommand(cmdline []byte) string {
	for _, arg := range bytes.Split(cmdline, []byte{0}) {
		if string(arg) == "-s" {
			return sshKeys
		}
	}
	return sshOn
}

// portListening: a TCP socket listens on that port, written as four hex digits.
func portListening(hexPort string) bool {
	for _, path := range []string{"/proc/net/tcp", "/proc/net/tcp6"} {
		raw, err := os.ReadFile(path)
		if err != nil {
			continue
		}
		for line := range strings.Lines(string(raw)) {
			f := strings.Fields(line)
			if len(f) > 3 && f[3] == "0A" && strings.HasSuffix(f[1], ":"+hexPort) {
				return true
			}
		}
	}
	return false
}

func checkSSHPassword(p string) error {
	if utf8.RuneCountInString(p) < sshPasswordMin || len(p) > sshPasswordMax {
		return fmt.Errorf("the SSH password must have %d to %d characters", sshPasswordMin, sshPasswordMax)
	}
	if !utf8.ValidString(p) || strings.ContainsFunc(p, unicode.IsControl) {
		return errors.New("the SSH password has a character that cannot be typed")
	}
	return nil
}

// writeChecked replaces a file, so that a power cut leaves the old one or the new one, and reads it back.
func writeChecked(path string, data []byte, mode os.FileMode) error {
	tmp := path + ".tmp"
	f, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, mode)
	if err != nil {
		return err
	}
	_, err = f.Write(data)
	if err == nil {
		err = f.Sync()
	}
	err = errors.Join(err, f.Close())
	if err == nil {
		err = checkContent(tmp, data)
	}
	if err == nil {
		err = os.Rename(tmp, path)
	}
	if err != nil {
		_ = os.Remove(tmp)
		return err
	}
	if dir, err := os.Open(filepath.Dir(path)); err == nil { // the rename itself
		_ = dir.Sync()
		_ = dir.Close()
	}
	return checkContent(path, data)
}

func checkContent(path string, want []byte) error {
	got, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	if !bytes.Equal(got, want) {
		return fmt.Errorf("%s does not read back as written", path)
	}
	return nil
}

// shadowWith returns the shadow file with a new root hash and the checksum that S50dropbear verifies. The other accounts
// stay; a file with no root line, or several, is started again.
func shadowWith(old []byte, hash string) []byte {
	const rest = "10933:0:99999:7:::\n"
	root := "root:" + hash + ":" + rest
	var others strings.Builder
	for line := range strings.Lines(string(old)) {
		if strings.HasPrefix(line, "root:") || strings.HasPrefix(line, "#") || strings.Count(line, ":") != 8 {
			continue
		}
		others.WriteString(strings.TrimRight(line, "\n") + "\n")
	}
	content := root + others.String()
	return fmt.Appendf(nil, "%s# sha256 %x\n", content, sha256.Sum256([]byte(content)))
}

// openOEM makes /oem writable; the function returned puts it back.
func (s *Server) openOEM() (func(), error) {
	if _, err := os.Stat(s.devicePath(updateMarker)); err == nil {
		return nil, errors.New("an update is being installed: try again after it")
	}
	if s.o.UpdateRoot != "/" {
		return func() {}, nil
	}
	restore, err := updatepkg.MakeOEMWritable()
	if err != nil {
		return nil, err
	}
	return func() {
		if restore == nil {
			return
		}
		if err := restore(); err != nil {
			s.o.Log.Printf("warning: /oem stays read-write after a change of the SSH access: %v", err)
		}
	}, nil
}

// setSSHKeys writes the authorized keys, and the copy the server reads at each login.
func (s *Server) setSSHKeys(keys string) error {
	restore, err := s.openOEM()
	if err != nil {
		return err
	}
	defer restore()
	for _, path := range []string{s.devicePath(sshKeysPath), s.devicePath(sshLiveKeys)} {
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			return err
		}
		if err := writeChecked(path, []byte(keys), 0o600); err != nil {
			return err
		}
	}
	return nil
}

// setSSHPassword writes the root password and mounts the new file over /etc/shadow, for the SSH server to use it at once.
func (s *Server) setSSHPassword(password string) error {
	path := s.devicePath(sshShadowPath)
	old, err := os.ReadFile(path)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		s.o.Log.Printf("warning: read the old SSH password file: %v", err)
	}
	hash, err := unixcrypt.HashSHA512(password)
	if err != nil {
		return err
	}
	shadow := shadowWith(old, hash)
	if !unixcrypt.Verify(password, rootHash(shadow)) {
		return errors.New("the new password does not match its own hash: nothing was changed")
	}
	restore, err := s.openOEM()
	if err != nil {
		return err
	}
	defer restore()
	if err := writeChecked(path, shadow, 0o600); err != nil {
		return err
	}
	if s.o.UpdateRoot != "/" {
		return nil
	}
	// The mount holds the replaced file, which also keeps /oem from going back to read-only.
	if err := syscall.Unmount("/etc/shadow", 0); err != nil && !errors.Is(err, syscall.EINVAL) {
		s.o.Log.Printf("warning: unmount /etc/shadow: %v", err)
	}
	if out, err := exec.Command("mount", "--bind", sshShadowPath, "/etc/shadow").CombinedOutput(); err != nil {
		return fmt.Errorf("the new SSH password is saved but applies only after a restart: %w: %s", err, bytes.TrimSpace(out))
	}
	return nil
}

// waitSSHApplied waits for the keepalive loop to apply the mode, and to find the settings good again.
func (s *Server) waitSSHApplied(r *http.Request, mode string) {
	wait := s.o.SSHApplyWait
	if wait == 0 {
		wait = sshApplyWait
	}
	for deadline := time.Now().Add(wait); (s.sshState() != mode || s.sshDamaged() != "") && time.Now().Before(deadline); {
		select {
		case <-r.Context().Done():
			return
		case <-time.After(250 * time.Millisecond):
		}
	}
}

func (s *Server) handleSSH(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet, http.MethodHead:
		writeJSON(w, http.StatusOK, s.sshStatus())
		return
	case http.MethodPost:
	default:
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	var req struct {
		Mode            string  `json:"mode"`            // empty: unchanged
		Password        string  `json:"password"`        // the new SSH password; empty: unchanged
		Keys            *string `json:"authorized_keys"` // the whole list; absent: unchanged
		ConsolePassword string  `json:"console_password"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid JSON")
		return
	}
	// SSH is a root shell. The console password is asked for every time, also where the rest of the console is open
	// (setup hotspot, password recovery): being let in there does not show that the owner is asking.
	hash := s.webPasswordHash()
	if hash == "" {
		writeError(w, http.StatusForbidden, "set a Web UI password first")
		return
	}
	ok, blocked := s.checkPassword(clientIP(r), req.ConsolePassword, hash)
	if blocked > 0 {
		writeAuthBlocked(w, blocked)
		return
	}
	if !ok {
		writeError(w, http.StatusForbidden, "the Web UI password is incorrect")
		return
	}

	s.sshMu.Lock()
	defer s.sshMu.Unlock()
	mode := req.Mode
	if mode == "" {
		mode = s.sshMode()
	}
	installed := s.authorizedKeys()
	keys := installed
	if req.Keys != nil {
		var err error
		if keys, err = cleanKeys(*req.Keys, installed); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
	}
	switch mode {
	case sshOn, sshOff:
	case sshKeys:
		if countUsableKeys(keys) == 0 {
			writeError(w, http.StatusConflict, "keys only needs at least one ECDSA or RSA key")
			return
		}
	default:
		writeError(w, http.StatusBadRequest, "unknown SSH access mode")
		return
	}
	damaged := s.sshDamaged()
	if damaged == "password" && req.Password == "" {
		writeError(w, http.StatusConflict, "the saved SSH password is damaged: set a new one")
		return
	}
	if req.Password != "" {
		if err := checkSSHPassword(req.Password); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
	}
	if keys != installed {
		if err := s.setSSHKeys(keys); err != nil {
			s.o.Log.Printf("error: change the SSH keys: %v", err)
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		s.o.Log.Printf("notice: SSH keys changed from the web console (%s)", clientIP(r))
	}
	if req.Password != "" {
		if err := s.setSSHPassword(req.Password); err != nil {
			s.o.Log.Printf("error: change the SSH password: %v", err)
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		s.o.Log.Printf("notice: SSH password changed from the web console (%s)", clientIP(r))
	}
	if damaged != "" || mode != s.sshMode() { // damaged settings are always written again
		if err := writeChecked(s.devicePath(sshAccessPath), []byte(mode+"\n"), 0o644); err != nil {
			s.o.Log.Printf("error: change the SSH access: %v", err)
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		s.o.Log.Printf("notice: SSH access set to %q from the web console (%s)", mode, clientIP(r))
		s.waitSSHApplied(r, mode)
	}
	writeJSON(w, http.StatusOK, s.sshStatus())
}
