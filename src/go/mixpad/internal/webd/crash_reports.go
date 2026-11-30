package webd

// Crash reports and the factory reset, in the web console's System & Time tab. Both belong to the boot
// guard of the permanent recovery suite (mixpad_updater crash|factory-reset, src/recovery/boot_guard.c),
// which these handlers run, so that one program writes /orb_data. The rules are in
// docs/architecture/boot_loop_recovery_and_factory_reset.md (sections 3.3, 7 and 8.1).

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

// A report id as the guard names them: 0007-20261130-051214 or 0007-nodate.
var crashReportID = regexp.MustCompile(`^[0-9a-z-]{1,63}$`)

const crashReportsPath = "/api/crash-reports"

// runUpdater runs the recovery suite's mixpad_updater with --root, and returns its standard output and
// exit code.
func (s *Server) runUpdater(args ...string) ([]byte, int, error) {
	bin := s.resolveUpdaterBinary()
	if bin == "" {
		return nil, -1, errors.New("the recovery suite is not available")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, bin, append(args, "--root", s.o.UpdateRoot)...)
	out, err := cmd.Output()
	var exitErr *exec.ExitError
	if errors.As(err, &exitErr) {
		return out, exitErr.ExitCode(), nil
	}
	if err != nil {
		return out, -1, err
	}
	return out, 0, nil
}

// handleCrashReports: GET lists the reports and the streak of failed boots; DELETE deletes them all.
func (s *Server) handleCrashReports(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet, http.MethodHead:
		out, code, err := s.runUpdater("crash", "list", "--json")
		if err != nil || code != 0 || !json.Valid(out) {
			writeError(w, http.StatusServiceUnavailable, "the crash reports cannot be read")
			return
		}
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Cache-Control", "no-store")
		_, _ = w.Write(out)
	case http.MethodDelete:
		s.deleteCrashReports(w, "--all")
	default:
		w.Header().Set("Allow", "GET, DELETE")
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

// handleCrashReport: GET downloads one report (.txt.gz); DELETE deletes it.
func (s *Server) handleCrashReport(w http.ResponseWriter, r *http.Request) {
	id := strings.TrimPrefix(r.URL.Path, crashReportsPath+"/")
	if !crashReportID.MatchString(id) {
		writeError(w, http.StatusBadRequest, "invalid report id")
		return
	}
	switch r.Method {
	case http.MethodGet, http.MethodHead:
		path := filepath.Join(s.o.UpdateRoot, "orb_data", "crash", id+".txt.gz")
		f, err := os.Open(path)
		if err != nil {
			writeError(w, http.StatusNotFound, "no such crash report")
			return
		}
		defer f.Close()
		w.Header().Set("Content-Type", "application/gzip")
		w.Header().Set("Content-Disposition",
			mime.FormatMediaType("attachment", map[string]string{"filename": "mixpad-crash-" + id + ".txt.gz"}))
		w.Header().Set("Cache-Control", "no-store")
		_, _ = io.Copy(w, f)
	case http.MethodDelete:
		s.deleteCrashReports(w, id)
	default:
		w.Header().Set("Allow", "GET, DELETE")
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (s *Server) deleteCrashReports(w http.ResponseWriter, what string) {
	_, code, err := s.runUpdater("crash", "delete", what)
	switch {
	case err != nil:
		writeError(w, http.StatusServiceUnavailable, err.Error())
	case code == 1 && what != "--all":
		writeError(w, http.StatusNotFound, "no such crash report")
	case code != 0:
		writeError(w, http.StatusInternalServerError, "the crash report could not be deleted")
	default:
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	}
}

// requireJSONBody refuses a destructive request that is not application/json: a page on another site
// cannot send that cross-origin without a CORS preflight, which this server never answers.
func requireJSONBody(w http.ResponseWriter, r *http.Request) bool {
	mt, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if err != nil || mt != "application/json" {
		writeError(w, http.StatusUnsupportedMediaType, "send this request as application/json")
		return false
	}
	return true
}

// handleFactoryReset records the request (the guard erases at the next boot, before any daemon opens
// its settings) and restarts the device.
func (s *Server) handleFactoryReset(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST")
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	if !requireJSONBody(w, r) {
		return
	}
	var req struct {
		KeepWiFi bool `json:"keep_wifi"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid JSON body")
		return
	}
	s.updateMu.Lock()
	updating := s.updateRunning
	s.updateMu.Unlock()
	if updating {
		writeError(w, http.StatusConflict, "cannot reset while an update is in progress")
		return
	}
	if s.dev == nil {
		writeError(w, http.StatusServiceUnavailable, "device engine unavailable")
		return
	}
	args := []string{"factory-reset", "--request", "--source", "web"}
	if req.KeepWiFi {
		args = append(args, "--keep-wifi")
	}
	if _, code, err := s.runUpdater(args...); err != nil || code != 0 {
		writeError(w, http.StatusServiceUnavailable, "the factory reset could not be recorded")
		return
	}
	s.o.Log.Printf("notice: factory reset requested via API (keep Wi-Fi: %v)", req.KeepWiFi)
	if err := s.dev.Reboot(); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusAccepted, map[string]any{"ok": true, "keep_wifi": req.KeepWiFi, "rebooting": true})
}
