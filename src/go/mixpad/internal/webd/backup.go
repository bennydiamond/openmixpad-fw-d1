package webd

// Settings backup and restore, in the web console's System & Time tab. The items, the archive and the
// restore all belong to the recovery suite (mixpad_updater backup|restore, src/recovery/backup.c), which
// these handlers run; the recovery page runs the same commands. The design is
// docs/architecture/settings_backup_and_restore.md.

import (
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

const (
	backupPath        = "/api/backup"
	backupKeep        = 10 * time.Minute // a backup nobody downloads goes: /tmp is RAM
	restoreUploadMax  = 32 << 20         // the archive is compressed, and unpacks to 16 MB at most
	restoreUploadKeep = 30 * time.Minute
)

var (
	backupItemID   = regexp.MustCompile(`^[a-z_]{1,31}$`)
	backupFileName = regexp.MustCompile(`^mixpad-backup-[A-Za-z0-9-]{1,80}\.tar\.gz$`)
)

// One backup and one uploaded restore at a time, both in /tmp.
type backupState struct {
	file, name string    // the archive waiting to be downloaded, and the name it downloads as
	made       time.Time // when it was made
	upload     string    // the uploaded archive waiting for a restore
	uploaded   time.Time
}

func (s *Server) backupDir() string  { return filepath.Join(s.o.UpdateRoot, "tmp", "mixpad-backup") }
func (s *Server) restoreDir() string { return filepath.Join(s.o.UpdateRoot, "tmp", "mixpad-restore") }

// dropStaleBackups deletes a backup or an upload left too long. Called with backupMu held.
func (s *Server) dropStaleBackups(now time.Time) {
	if s.backup.file != "" && now.Sub(s.backup.made) > backupKeep {
		_ = os.Remove(s.backup.file)
		s.backup.file, s.backup.name = "", ""
	}
	if s.backup.upload != "" && now.Sub(s.backup.uploaded) > restoreUploadKeep {
		_ = os.Remove(s.backup.upload)
		s.backup.upload = ""
	}
}

// updaterError is the reason a failed mixpad_updater command printed, or a fallback.
func updaterError(out []byte, fallback string) string {
	for _, line := range strings.Split(string(out), "\n") {
		if msg, ok := strings.CutPrefix(line, "error="); ok && msg != "" {
			return msg
		}
	}
	return fallback
}

func itemList(items []string) (string, bool) {
	if len(items) == 0 {
		return "", false
	}
	for _, id := range items {
		if !backupItemID.MatchString(id) {
			return "", false
		}
	}
	return strings.Join(items, ","), true
}

// handleBackupItems: GET, what this device holds of each item.
func (s *Server) handleBackupItems(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		w.Header().Set("Allow", "GET")
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	out, code, err := s.runUpdater("backup", "--list", "--json")
	if err != nil || code != 0 || !json.Valid(out) {
		writeError(w, http.StatusServiceUnavailable, "the backup items cannot be listed")
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write(out)
}

// handleBackup: POST {"items": [...]} makes the archive in /tmp; GET /api/backup/<name> downloads it, then
// deletes it.
func (s *Server) handleBackup(w http.ResponseWriter, r *http.Request) {
	if name := strings.TrimPrefix(r.URL.Path, backupPath+"/"); name != r.URL.Path {
		s.downloadBackup(w, r, name)
		return
	}
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST")
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	if !requireJSONBody(w, r) {
		return
	}
	var req struct {
		Items []string `json:"items"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid JSON body")
		return
	}
	items, ok := itemList(req.Items)
	if !ok {
		writeError(w, http.StatusBadRequest, "choose at least one item")
		return
	}
	if s.dev == nil {
		writeError(w, http.StatusServiceUnavailable, "device engine unavailable")
		return
	}
	// The daemons keep some settings in memory for a moment: write them out, so the files are current.
	if err := s.dev.CommitSettings(); err != nil {
		s.o.Log.Printf("warning: settings not flushed before the backup: %v", err)
	}

	s.backupMu.Lock()
	defer s.backupMu.Unlock()
	s.dropStaleBackups(s.now())
	if s.backup.file != "" {
		_ = os.Remove(s.backup.file)
		s.backup.file, s.backup.name = "", ""
	}
	if err := os.MkdirAll(s.backupDir(), 0o700); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	file := filepath.Join(s.backupDir(), "backup.tar.gz")
	out, code, err := s.runUpdater("backup", "--create", "--items", items, "--out", file)
	if err != nil {
		writeError(w, http.StatusServiceUnavailable, err.Error())
		return
	}
	if code != 0 {
		writeError(w, http.StatusBadRequest, updaterError(out, "the backup could not be made"))
		return
	}
	var made struct {
		Name  string `json:"name"`
		Size  int64  `json:"size"`
		Files int    `json:"files"`
	}
	if json.Unmarshal(out, &made) != nil || !backupFileName.MatchString(made.Name) {
		_ = os.Remove(file)
		writeError(w, http.StatusInternalServerError, "the backup could not be made")
		return
	}
	s.backup.file, s.backup.name, s.backup.made = file, made.Name, s.now()
	writeJSON(w, http.StatusOK, map[string]any{
		"name": made.Name, "size": made.Size, "files": made.Files, "download": backupPath + "/" + made.Name,
	})
}

func (s *Server) downloadBackup(w http.ResponseWriter, r *http.Request, name string) {
	if r.Method != http.MethodGet {
		w.Header().Set("Allow", "GET")
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	s.backupMu.Lock()
	defer s.backupMu.Unlock()
	s.dropStaleBackups(s.now())
	if s.backup.file == "" || name != s.backup.name {
		writeError(w, http.StatusNotFound, "no such backup: make it again")
		return
	}
	data, err := os.ReadFile(s.backup.file)
	_ = os.Remove(s.backup.file) // once: the archive holds secrets, and /tmp is RAM
	s.backup.file, s.backup.name = "", ""
	if err != nil {
		writeError(w, http.StatusNotFound, "no such backup: make it again")
		return
	}
	w.Header().Set("Content-Type", "application/gzip")
	w.Header().Set("Content-Disposition", mime.FormatMediaType("attachment", map[string]string{"filename": name}))
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write(data)
}

// handleRestoreInspect: POST the archive as the body; it is kept in /tmp and checked whole, and the
// answer lists what it holds.
func (s *Server) handleRestoreInspect(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST")
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	s.backupMu.Lock()
	defer s.backupMu.Unlock()
	s.dropStaleBackups(s.now())
	if s.backup.upload != "" {
		_ = os.Remove(s.backup.upload)
		s.backup.upload = ""
	}
	if err := os.MkdirAll(s.restoreDir(), 0o700); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	file := filepath.Join(s.restoreDir(), "upload.tar.gz")
	f, err := os.OpenFile(file, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o600)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	n, err := io.Copy(f, http.MaxBytesReader(w, r.Body, restoreUploadMax))
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	var tooLarge *http.MaxBytesError
	switch {
	case errors.As(err, &tooLarge):
		_ = os.Remove(file)
		writeError(w, http.StatusRequestEntityTooLarge, "this file is too large to be a backup")
		return
	case err != nil || n == 0:
		_ = os.Remove(file)
		writeError(w, http.StatusBadRequest, "no backup file received")
		return
	}
	out, code, err := s.runUpdater("restore", "--inspect", file, "--json")
	if err != nil {
		_ = os.Remove(file)
		writeError(w, http.StatusServiceUnavailable, err.Error())
		return
	}
	if code != 0 || !json.Valid(out) {
		_ = os.Remove(file)
		writeError(w, http.StatusBadRequest, updaterError(out, "this is not a MixPad backup"))
		return
	}
	s.backup.upload, s.backup.uploaded = file, s.now()
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write(out)
}

// handleRestore: POST {"items": [...], "reset_first": bool} stages the uploaded archive for the next boot,
// then restarts the device; the restore runs at boot, before any daemon (section 6 of the design).
func (s *Server) handleRestore(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST")
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	if !requireJSONBody(w, r) {
		return
	}
	var req struct {
		Items      []string `json:"items"`
		ResetFirst bool     `json:"reset_first"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid JSON body")
		return
	}
	items, ok := itemList(req.Items)
	if !ok {
		writeError(w, http.StatusBadRequest, "choose at least one item")
		return
	}
	s.updateMu.Lock()
	updating := s.updateRunning
	s.updateMu.Unlock()
	if updating {
		writeError(w, http.StatusConflict, "cannot restore while an update is in progress")
		return
	}
	if s.dev == nil {
		writeError(w, http.StatusServiceUnavailable, "device engine unavailable")
		return
	}
	s.backupMu.Lock()
	defer s.backupMu.Unlock()
	s.dropStaleBackups(s.now())
	if s.backup.upload == "" {
		writeError(w, http.StatusConflict, "upload the backup file first")
		return
	}
	args := []string{"restore", "--request", "--archive", s.backup.upload, "--items", items, "--source", "web"}
	if req.ResetFirst {
		args = append(args, "--reset-first")
	}
	out, code, err := s.runUpdater(args...)
	if err != nil {
		writeError(w, http.StatusServiceUnavailable, err.Error())
		return
	}
	if code != 0 {
		writeError(w, http.StatusBadRequest, updaterError(out, "the restore could not be prepared"))
		return
	}
	_ = os.Remove(s.backup.upload) // staged in /userdata now
	s.backup.upload = ""
	s.o.Log.Printf("notice: settings restore requested via API (items %s, reset first: %v)", items, req.ResetFirst)
	if err := s.dev.Reboot(); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusAccepted, map[string]any{"ok": true, "rebooting": true})
}
