package webd

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"mixpad/internal/updatepkg"
)

var updateComponents = []string{
	"/oem/mixpad_configd",
	"/oem/mixpad_dimmerd",
	"/oem/mixpad_buttond",
	"/oem/mixpad_dimmer_coordinator",
	"/oem/mixpad_energyd",
	"/oem/mixpad_webd",
	"/oem/mixpad_dimmer",
	"/oem/mixpad_thermald",
	"/oem/mixpad_uid",
	"/oem/mixpad_btd",
	"/oem/mixpad_ble_improv",
	"/oem/mixpad_btn_daemon",
	"/oem/mixpad_portal",
	"/oem/system_init.sh",
	"/oem/user_services.sh",
	"/orb_data/recovery/mixpad_updater",
	"/orb_data/recovery/mixpad_recovery_web",
	"/orb_data/recovery/mixpad_recovery_lcd",
	"/userdata/flutter_gui/bundle/lib/libapp.so",
}

// A component made of several files is listed once, under the component name of deploy/package.json, with its files
// below it: the Wi-Fi failover is a script, the still-image viewer and the three images it shows.
type updateGroup struct {
	Name  string
	Paths []string
}

var updateGroups = []updateGroup{
	{Name: "wifi_failover", Paths: []string{
		"/oem/wifi_failover.sh",
		"/oem/mixpad_drm_view",
		"/oem/recovery_screen.raw",
		"/oem/connecting_screen.raw",
		"/oem/connected_screen.raw",
	}},
}

type updateComponent struct {
	Name           string `json:"name"`
	Path           string `json:"path"`
	Version        string `json:"version"`
	PackageVersion string `json:"package_version,omitempty"`
	VersionSource  string `json:"version_source,omitempty"`
	VersionError   string `json:"version_error,omitempty"`
	SHA256         string `json:"sha256,omitempty"`
	PackageSHA256  string `json:"package_sha256,omitempty"`
	Status         string `json:"status"`
	// Files of a component made of several files (the first one gives its version).
	Files []updateComponent `json:"files,omitempty"`
}

func (s *Server) handleUpdateStatus(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	manifest, err := updatepkg.InstalledManifest(s.o.UpdateRoot)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	currentVersion := ""
	currentSHA256 := ""
	if err == nil {
		currentVersion = manifest.Version
		currentSHA256 = manifest.PackageSHA256
	}
	type liveStatus struct {
		Phase    string `json:"phase"`
		Progress int    `json:"progress"`
		Step     string `json:"step"`
		Error    string `json:"error"`
		Version  string `json:"version"`
	}
	live := liveStatus{Phase: "idle"}
	if statusPath := s.updateStatusPath(); statusPath != "" {
		if raw, readErr := os.ReadFile(statusPath); readErr == nil {
			_ = json.Unmarshal(raw, &live)
		}
	}
	if live.Phase == "" {
		live.Phase = "idle"
	}
	lastErr := ""
	errLogPath := filepath.Join(s.o.UpdateRoot, "orb_data", "last_update_error.log")
	if raw, readErr := os.ReadFile(errLogPath); readErr == nil {
		lastErr = strings.TrimSpace(string(raw))
	}

	s.updateMu.Lock()
	pendingVersion := s.pendingVersion
	pendingSHA256 := s.pendingSHA256
	running := s.updateRunning
	var checked updatepkg.ReleaseMetadata
	if s.checkedRelease != nil {
		checked = *s.checkedRelease
	}
	s.updateMu.Unlock()
	pendingAvailable := pendingVersion != "" &&
		(pendingVersion != currentVersion || (pendingSHA256 != "" && pendingSHA256 != currentSHA256))
	checkAvailable := checked.Version != "" &&
		(checked.Version != currentVersion || (checked.PackageSHA256 != "" && checked.PackageSHA256 != currentSHA256))
	writeJSON(w, http.StatusOK, map[string]any{
		"mode":                     "normal",
		"phase":                    live.Phase,
		"progress":                 live.Progress,
		"step":                     live.Step,
		"error":                    live.Error,
		"last_error_log":           lastErr,
		"current_version":          currentVersion,
		"current_version_known":    currentVersion != "",
		"pending_upload_version":   pendingVersion,
		"pending_upload_available": pendingAvailable,
		"pending_check_version":    checked.Version,
		"pending_check_available":  checkAvailable,
		"update_running":           running || (live.Phase != "" && live.Phase != "idle" && live.Phase != "complete" && live.Phase != "failed"),
	})
}

func (s *Server) handleUpdateComponents(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	manifest, err := updatepkg.InstalledManifest(s.o.UpdateRoot)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	managed := make(map[string]updatepkg.FileEntry)
	version := "Unknown"
	if err == nil {
		version = manifest.Version
		for _, file := range manifest.Files {
			managed[file.Path] = file
		}
	}
	inspect := func(filePath string) (updateComponent, error) {
		component := updateComponent{
			Name: filepath.Base(filePath),
			Path: filePath,
		}
		if expected, ok := managed[filePath]; ok {
			component.PackageSHA256 = expected.SHA256
			if expected.Version != "" {
				component.PackageVersion = expected.Version
			} else {
				component.PackageVersion = version
			}
		}
		component.Version = component.PackageVersion
		componentName := componentNameForPath(filePath)
		if expected, ok := managed[filePath]; ok && expected.Component != "" {
			componentName = expected.Component
		}
		checksum, err := updatepkg.FileSHA256(s.o.UpdateRoot, filePath)
		switch {
		case errors.Is(err, os.ErrNotExist):
			component.Status = "missing"
		case err != nil:
			return component, fmt.Errorf("inspect %s: %w", filePath, err)
		default:
			component.SHA256 = checksum
			switch {
			case component.PackageSHA256 == "":
				component.Status = "unmanaged"
			case component.PackageSHA256 == checksum:
				component.Status = "verified"
			default:
				component.Status = "modified"
			}
		}
		if component.Status != "missing" {
			if reported, reportErr := reportComponentVersion(s.o.UpdateRoot, filePath, componentName); reportErr == nil {
				component.Version = reported
				component.VersionSource = "component"
			} else if !errors.Is(reportErr, errVersionNotSupported) {
				component.VersionSource = "package"
				component.VersionError = reportErr.Error()
			} else if component.Version != "" {
				component.VersionSource = "package"
			}
		}
		return component, nil
	}
	components := make([]updateComponent, 0, len(updateComponents)+len(updateGroups))
	for _, filePath := range updateComponents {
		component, err := inspect(filePath)
		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		components = append(components, component)
	}
	for _, group := range updateGroups {
		files := make([]updateComponent, 0, len(group.Paths))
		for _, filePath := range group.Paths {
			component, err := inspect(filePath)
			if err != nil {
				writeError(w, http.StatusInternalServerError, err.Error())
				return
			}
			files = append(files, component)
		}
		components = append(components, groupComponent(group.Name, files))
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"version":    version,
		"components": components,
	})
}

// groupComponent is the one entry of a component made of several files: the first file gives the path and the version,
// and the status is the worst of the files (all missing: missing; some missing: incomplete).
func groupComponent(name string, files []updateComponent) updateComponent {
	group := files[0]
	group.Name = name
	group.SHA256 = ""
	group.PackageSHA256 = ""
	group.Files = files
	missing, modified, unmanaged := 0, 0, 0
	for _, f := range files {
		switch f.Status {
		case "missing":
			missing++
		case "modified":
			modified++
		case "unmanaged":
			unmanaged++
		}
	}
	switch {
	case missing == len(files):
		group.Status = "missing"
	case missing > 0:
		group.Status = "incomplete"
	case modified > 0:
		group.Status = "modified"
	case unmanaged > 0:
		group.Status = "unmanaged"
	default:
		group.Status = "verified"
	}
	return group
}

var errVersionNotSupported = errors.New("component does not expose a version command")

func componentNameForPath(filePath string) string {
	switch filePath {
	case "/oem/system_init.sh":
		return "system_init"
	case "/oem/user_services.sh":
		return "user_services"
	case "/oem/wifi_failover.sh":
		return "wifi_failover"
	case "/userdata/flutter_gui/bundle/lib/libapp.so":
		return "mixpad_flutter_gui"
	default:
		return strings.TrimSuffix(filepath.Base(filePath), filepath.Ext(filePath))
	}
}

func reportComponentVersion(root, filePath, component string) (string, error) {
	switch filepath.Ext(filePath) {
	case ".so", ".sh", ".raw":
		return "", errVersionNotSupported
	}
	componentPath := filepath.Join(root, strings.TrimPrefix(filepath.Clean(filePath), string(filepath.Separator)))
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	output, err := exec.CommandContext(ctx, componentPath, "--version").CombinedOutput()
	if err != nil {
		detail := strings.TrimSpace(string(output))
		if detail != "" {
			return "", fmt.Errorf("%s --version: %w: %s", component, err, detail)
		}
		return "", fmt.Errorf("%s --version: %w", component, err)
	}
	version := strings.TrimSpace(string(output))
	if version == "" || strings.ContainsAny(version, "\r\n") {
		return "", fmt.Errorf("%s --version returned an invalid version", component)
	}
	return version, nil
}

// discardCheckedRelease forgets a release that was checked but not installed.
func (s *Server) discardCheckedRelease(w http.ResponseWriter) {
	s.updateMu.Lock()
	if s.updateRunning {
		s.updateMu.Unlock()
		writeError(w, http.StatusConflict, "an update is already running")
		return
	}
	had := s.checkedRelease != nil
	s.checkedRelease = nil
	s.updateMu.Unlock()
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "discarded": had})
}

func (s *Server) handleUpdateCheck(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodDelete {
		s.discardCheckedRelease(w)
		return
	}
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	var request struct {
		URL string `json:"url"`
	}
	if err := json.NewDecoder(r.Body).Decode(&request); err != nil || request.URL == "" {
		writeError(w, http.StatusBadRequest, "provide a release metadata URL")
		return
	}
	s.updateMu.Lock()
	if s.updateRunning {
		s.updateMu.Unlock()
		writeError(w, http.StatusConflict, "an update is already running")
		return
	}
	s.updateMu.Unlock()

	release, err := updatepkg.CheckReleaseURL(request.URL)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	manifest, err := updatepkg.InstalledManifest(s.o.UpdateRoot)
	currentVersion := ""
	if err == nil {
		currentVersion = manifest.Version
	} else if !errors.Is(err, os.ErrNotExist) {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	s.updateMu.Lock()
	if s.updateRunning {
		s.updateMu.Unlock()
		writeError(w, http.StatusConflict, "an update is already running")
		return
	}
	s.checkedRelease = &release
	s.updateMu.Unlock()
	writeJSON(w, http.StatusOK, map[string]any{
		"version":         release.Version,
		"package_url":     release.PackageURL,
		"current_version": currentVersion,
		"available": release.Version != currentVersion ||
			(release.PackageSHA256 != "" && (err != nil || release.PackageSHA256 != manifest.PackageSHA256)),
		"current_known": currentVersion != "",
	})
}

func (s *Server) stageDir() string {
	if s.o.UpdateRoot == "/" {
		return "/tmp"
	}
	return filepath.Join(s.o.UpdateRoot, "tmp")
}

func (s *Server) updateStatusPath() string {
	if s.o.UpdateStatusPath != "" {
		return s.o.UpdateStatusPath
	}
	if s.o.UpdateRoot == "/" {
		return "/tmp/mixpad_update_status.json"
	}
	return filepath.Join(s.o.UpdateRoot, "tmp", "mixpad_update_status.json")
}

func (s *Server) writeUpdateStatusFile(phase string, progress int, step, errMsg, version string) {
	statusPath := s.updateStatusPath()
	_ = os.MkdirAll(filepath.Dir(statusPath), 0755)
	payload, err := json.Marshal(map[string]any{
		"phase":    phase,
		"progress": progress,
		"step":     step,
		"error":    errMsg,
		"version":  version,
	})
	if err != nil {
		return
	}
	tmpPath := statusPath + ".tmp"
	if err := os.WriteFile(tmpPath, append(payload, '\n'), 0644); err == nil {
		_ = os.Rename(tmpPath, statusPath)
	}
}

func checkStageFreeSpace(dir string, requiredBytes int64) error {
	var st syscall.Statfs_t
	if err := syscall.Statfs(dir, &st); err != nil {
		return nil
	}
	avail := uint64(st.Bavail) * uint64(st.Bsize)
	need := uint64(8 << 20)
	if requiredBytes > 0 {
		need = uint64(requiredBytes) + (4 << 20)
	}
	if avail < need {
		return fmt.Errorf("insufficient space in %s: %d MiB available, need %d MiB", dir, avail>>20, need>>20)
	}
	return nil
}

// discardStagedUpload removes the uploaded-but-not-installed package, if any.
func (s *Server) discardStagedUpload(w http.ResponseWriter) {
	s.updateMu.Lock()
	if s.updateRunning {
		s.updateMu.Unlock()
		writeError(w, http.StatusConflict, "an update is already running")
		return
	}
	pending := s.pendingUpdate
	s.pendingUpdate = ""
	s.pendingVersion = ""
	s.pendingSHA256 = ""
	s.updateMu.Unlock()
	if pending != "" {
		if err := os.Remove(pending); err != nil && !errors.Is(err, os.ErrNotExist) {
			s.o.Log.Printf("warning: remove discarded staged update %q: %v", pending, err)
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "discarded": pending != ""})
}

func (s *Server) handleUpdateUpload(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodDelete {
		s.discardStagedUpload(w)
		return
	}
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	s.updateMu.Lock()
	if s.updateRunning {
		s.updateMu.Unlock()
		writeError(w, http.StatusConflict, "an update is already running")
		return
	}
	s.updateMu.Unlock()

	stageDir := s.stageDir()
	if err := os.MkdirAll(stageDir, 0755); err != nil {
		writeError(w, http.StatusInternalServerError, fmt.Sprintf("prepare staging dir: %v", err))
		return
	}
	if err := checkStageFreeSpace(stageDir, r.ContentLength); err != nil {
		writeError(w, http.StatusInsufficientStorage, err.Error())
		return
	}

	mr, err := r.MultipartReader()
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid multipart upload request")
		return
	}

	var uploaded io.ReadCloser
	for {
		part, nextErr := mr.NextPart()
		if nextErr == io.EOF {
			break
		}
		if nextErr != nil {
			var maxErr *http.MaxBytesError
			if errors.As(nextErr, &maxErr) {
				writeError(w, http.StatusRequestEntityTooLarge, "uploaded package exceeds the size limit")
			} else {
				writeError(w, http.StatusBadRequest, "invalid package upload")
			}
			return
		}
		if part.FormName() == "package" || (uploaded == nil && part.FileName() != "") {
			uploaded = part
			break
		}
		_ = part.Close()
	}
	if uploaded == nil {
		writeError(w, http.StatusBadRequest, "select an update package file")
		return
	}
	defer uploaded.Close()

	partPath := filepath.Join(stageDir, "update.tar.gz.part")
	finalPath := filepath.Join(stageDir, "update.tar.gz")
	temp, err := os.OpenFile(partPath, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0644)
	if err != nil {
		writeError(w, http.StatusInternalServerError, fmt.Sprintf("create upload staging file: %v", err))
		return
	}
	keepPart := false
	defer func() {
		_ = temp.Close()
		if !keepPart {
			_ = os.Remove(partPath)
		}
	}()

	buf := make([]byte, 64*1024)
	n, err := io.CopyBuffer(temp, io.LimitReader(uploaded, (512<<20)+1), buf)
	if err != nil {
		var maxErr *http.MaxBytesError
		if errors.As(err, &maxErr) {
			writeError(w, http.StatusRequestEntityTooLarge, "uploaded package exceeds the size limit")
		} else {
			writeError(w, http.StatusBadRequest, fmt.Sprintf("save update package: %v", err))
		}
		return
	}
	if n > 512<<20 {
		writeError(w, http.StatusRequestEntityTooLarge, "uploaded package exceeds the size limit")
		return
	}
	if err := temp.Sync(); err != nil {
		writeError(w, http.StatusInternalServerError, fmt.Sprintf("sync uploaded package: %v", err))
		return
	}
	if err := temp.Close(); err != nil {
		writeError(w, http.StatusInternalServerError, fmt.Sprintf("close uploaded package: %v", err))
		return
	}

	manifest, err := updatepkg.InspectPackage(partPath)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	packageSHA256, err := updatepkg.PackageSHA256(partPath)
	if err != nil {
		writeError(w, http.StatusInternalServerError, fmt.Sprintf("hash uploaded package: %v", err))
		return
	}
	currentManifest, currentErr := updatepkg.InstalledManifest(s.o.UpdateRoot)
	currentVersion := ""
	if currentErr == nil {
		currentVersion = currentManifest.Version
	} else if !errors.Is(currentErr, os.ErrNotExist) {
		writeError(w, http.StatusInternalServerError, currentErr.Error())
		return
	}

	if err := os.Rename(partPath, finalPath); err != nil {
		writeError(w, http.StatusInternalServerError, fmt.Sprintf("finalize uploaded package: %v", err))
		return
	}
	keepPart = true

	s.updateMu.Lock()
	if s.updateRunning {
		s.updateMu.Unlock()
		_ = os.Remove(finalPath)
		writeError(w, http.StatusConflict, "an update is already running")
		return
	}
	oldPending := s.pendingUpdate
	s.pendingUpdate = finalPath
	s.pendingVersion = manifest.Version
	s.pendingSHA256 = packageSHA256
	s.checkedRelease = nil
	s.updateMu.Unlock()
	if oldPending != "" && oldPending != finalPath {
		if err := os.Remove(oldPending); err != nil && !errors.Is(err, os.ErrNotExist) {
			s.o.Log.Printf("warning: remove replaced staged update %q: %v", oldPending, err)
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"version":         manifest.Version,
		"current_version": currentVersion,
		"available": manifest.Version != currentVersion ||
			(packageSHA256 != "" && (currentErr != nil || packageSHA256 != currentManifest.PackageSHA256)),
		"current_known": currentVersion != "",
	})
}

func (s *Server) resolveUpdaterBinary() string {
	if s.o.UpdaterBinary != "" {
		return s.o.UpdaterBinary
	}
	if s.o.UpdateRoot == "/" {
		return "/orb_data/recovery/mixpad_updater"
	}
	return ""
}

func (s *Server) handleUpdateInstall(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	var request struct {
		Source string `json:"source"`
	}
	if err := json.NewDecoder(r.Body).Decode(&request); err != nil {
		writeError(w, http.StatusBadRequest, "invalid install request")
		return
	}

	s.updateMu.Lock()
	if s.updateRunning {
		s.updateMu.Unlock()
		writeError(w, http.StatusConflict, "an update is already running")
		return
	}
	pending := s.pendingUpdate
	installVersion := s.pendingVersion
	var release *updatepkg.ReleaseMetadata
	if s.checkedRelease != nil {
		cp := *s.checkedRelease
		release = &cp
	}
	switch request.Source {
	case "upload":
		if pending == "" {
			s.updateMu.Unlock()
			writeError(w, http.StatusConflict, "upload a valid update package before installing")
			return
		}
		if _, err := updatepkg.InspectPackage(pending); err != nil {
			s.updateMu.Unlock()
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
	case "url":
		if release == nil {
			s.updateMu.Unlock()
			writeError(w, http.StatusConflict, "check the update URL before installing")
			return
		}
		currentManifest, currentErr := updatepkg.InstalledManifest(s.o.UpdateRoot)
		if currentErr == nil && release.Version == currentManifest.Version &&
			(release.PackageSHA256 == "" || release.PackageSHA256 == currentManifest.PackageSHA256) {
			s.updateMu.Unlock()
			writeError(w, http.StatusConflict, "the checked release is already installed")
			return
		} else if currentErr != nil && !errors.Is(currentErr, os.ErrNotExist) {
			s.updateMu.Unlock()
			writeError(w, http.StatusInternalServerError, currentErr.Error())
			return
		}
		installVersion = release.Version
	case "":
		s.updateMu.Unlock()
		writeError(w, http.StatusBadRequest, "choose an update source")
		return
	default:
		s.updateMu.Unlock()
		writeError(w, http.StatusBadRequest, "unsupported update source")
		return
	}
	s.updateRunning = true
	s.updateMu.Unlock()

	if err := s.startAsyncUpdate(request.Source, pending, release, installVersion); err != nil {
		s.updateMu.Lock()
		s.updateRunning = false
		s.updateMu.Unlock()
		s.writeUpdateStatusFile("failed", 0, "Failed to launch updater", err.Error(), installVersion)
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}

	writeJSON(w, http.StatusAccepted, map[string]any{
		"ok":       true,
		"accepted": true,
		"phase":    "verifying",
		"version":  installVersion,
	})
}

func (s *Server) startAsyncUpdate(source, packagePath string, release *updatepkg.ReleaseMetadata, installVersion string) error {
	s.writeUpdateStatusFile("verifying", 5, "Launching recovery updater...", "", installVersion)

	updaterBin := s.resolveUpdaterBinary()
	if updaterBin == "" {
		go func() {
			var err error
			switch source {
			case "upload":
				err = updatepkg.ApplyPackage(packagePath, updatepkg.ApplyOptions{Root: s.o.UpdateRoot})
			case "url":
				s.dev.SetRadioPressure("webd:update", "critical", "update download")
				err = updatepkg.DownloadAndApplyVersionAndHash(release.PackageURL, release.Version, release.PackageSHA256, updatepkg.ApplyOptions{
					Root: s.o.UpdateRoot,
				})
				s.dev.SetRadioPressure("webd:update", "normal", "")
			}
			s.updateMu.Lock()
			s.updateRunning = false
			if err == nil && source == "upload" {
				s.pendingUpdate = ""
				s.pendingVersion = ""
				s.pendingSHA256 = ""
			}
			s.updateMu.Unlock()
			if err != nil {
				s.writeUpdateStatusFile("failed", 0, "Update failed", err.Error(), installVersion)
				return
			}
			if source == "upload" && packagePath != "" {
				_ = os.Remove(packagePath)
			}
			s.writeUpdateStatusFile("complete", 100, "Update complete", "", installVersion)
		}()
		return nil
	}

	info, err := os.Stat(updaterBin)
	if err != nil || info.IsDir() || info.Mode()&0111 == 0 {
		return fmt.Errorf("recovery updater %q is missing or not executable", updaterBin)
	}

	args := make([]string, 0, 10)
	switch source {
	case "upload":
		args = append(args, "apply", "--package", packagePath)
	case "url":
		args = append(args, "install", "--url", release.PackageURL)
		if release.PackageSHA256 != "" {
			args = append(args, "--sha256", release.PackageSHA256)
		}
	}
	if s.o.UpdateRoot != "/" {
		args = append(args, "--root", s.o.UpdateRoot, "--no-services")
	}
	if statusPath := s.updateStatusPath(); statusPath != "" {
		args = append(args, "--status-file", statusPath)
	}

	stageDir := s.stageDir()
	_ = os.MkdirAll(stageDir, 0755)
	devNull, _ := os.OpenFile(os.DevNull, os.O_RDONLY, 0)
	logFile, _ := os.OpenFile(filepath.Join(stageDir, "mixpad_updater.log"), os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0644)

	cmd := exec.Command(updaterBin, args...)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if devNull != nil {
		cmd.Stdin = devNull
	}
	if logFile != nil {
		cmd.Stdout = logFile
		cmd.Stderr = logFile
	}

	startErr := cmd.Start()
	if devNull != nil {
		_ = devNull.Close()
	}
	if logFile != nil {
		_ = logFile.Close()
	}
	if startErr != nil {
		return fmt.Errorf("start recovery updater: %w", startErr)
	}

	go func() {
		waitErr := cmd.Wait()
		s.updateMu.Lock()
		s.updateRunning = false
		if waitErr == nil && source == "upload" {
			s.pendingUpdate = ""
			s.pendingVersion = ""
			s.pendingSHA256 = ""
		}
		s.updateMu.Unlock()
		if waitErr != nil {
			s.o.Log.Printf("warning: detached updater exited: %v", waitErr)
		}
	}()
	return nil
}
