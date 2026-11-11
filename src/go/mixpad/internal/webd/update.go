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
	"time"

	"mixpad/internal/updatepkg"
)

var updateComponents = []string{
	"/oem/mixpad_update",
	"/oem/mixpad_configd",
	"/oem/mixpad_dimmerd",
	"/oem/mixpad_buttond",
	"/oem/mixpad_dimmer_coordinator",
	"/oem/mixpad_energyd",
	"/oem/mixpad_webd",
	"/oem/mixpad_dimmer",
	"/oem/mixpad_thermald",
	"/oem/mixpad_uid",
	"/oem/mixpad_ble_improv",
	"/oem/mixpad_btn_daemon",
	"/oem/mixpad_portal",
	"/oem/user_services.sh",
	"/userdata/flutter_gui/bundle/lib/libapp.so",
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
	_, keyErr := os.Stat(s.o.UpdateKeyPath)
	s.updateMu.Lock()
	pendingVersion := s.pendingVersion
	pendingSHA256 := s.pendingSHA256
	running := s.updateRunning
	s.updateMu.Unlock()
	pendingAvailable := pendingVersion != "" &&
		(pendingVersion != currentVersion || (pendingSHA256 != "" && pendingSHA256 != currentSHA256))
	writeJSON(w, http.StatusOK, map[string]any{
		"current_version":          currentVersion,
		"current_version_known":    currentVersion != "",
		"pending_upload_version":   pendingVersion,
		"pending_upload_available": pendingAvailable,
		"update_running":           running,
		"signing_key_available":    keyErr == nil,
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
	components := make([]updateComponent, 0, len(updateComponents))
	for _, filePath := range updateComponents {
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
			writeError(w, http.StatusInternalServerError, fmt.Sprintf("inspect %s: %v", filePath, err))
			return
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
		components = append(components, component)
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"version":    version,
		"components": components,
	})
}

var errVersionNotSupported = errors.New("component does not expose a version command")

func componentNameForPath(filePath string) string {
	switch filePath {
	case "/oem/user_services.sh":
		return "user_services"
	case "/userdata/flutter_gui/bundle/lib/libapp.so":
		return "mixpad_flutter_gui"
	default:
		return strings.TrimSuffix(filepath.Base(filePath), filepath.Ext(filePath))
	}
}

func reportComponentVersion(root, filePath, component string) (string, error) {
	if filepath.Ext(filePath) == ".so" {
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

func (s *Server) handleUpdateCheck(w http.ResponseWriter, r *http.Request) {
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

	release, err := updatepkg.CheckReleaseURL(request.URL, s.o.UpdateKeyPath)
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

func (s *Server) handleUpdateUpload(w http.ResponseWriter, r *http.Request) {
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

	if err := r.ParseMultipartForm(8 << 20); err != nil {
		var maxErr *http.MaxBytesError
		if errors.As(err, &maxErr) {
			writeError(w, http.StatusRequestEntityTooLarge, "uploaded package exceeds the size limit")
		} else {
			writeError(w, http.StatusBadRequest, "invalid package upload")
		}
		return
	}
	if r.MultipartForm != nil {
		defer r.MultipartForm.RemoveAll()
	}
	uploaded, _, err := r.FormFile("package")
	if err != nil {
		writeError(w, http.StatusBadRequest, "select an update package file")
		return
	}
	defer uploaded.Close()
	temp, err := os.CreateTemp("", "mixpad-web-upload-*.tar.gz")
	if err != nil {
		writeError(w, http.StatusInternalServerError, fmt.Sprintf("create upload staging file: %v", err))
		return
	}
	tempPath := temp.Name()
	keep := false
	defer func() {
		_ = temp.Close()
		if !keep {
			_ = os.Remove(tempPath)
		}
	}()
	n, err := io.Copy(temp, io.LimitReader(uploaded, (512<<20)+1))
	if err != nil {
		writeError(w, http.StatusBadRequest, fmt.Sprintf("save update package: %v", err))
		return
	}
	if n > 512<<20 {
		writeError(w, http.StatusRequestEntityTooLarge, "uploaded package exceeds the size limit")
		return
	}
	if err := temp.Close(); err != nil {
		writeError(w, http.StatusInternalServerError, fmt.Sprintf("close uploaded package: %v", err))
		return
	}
	manifest, err := updatepkg.InspectPackage(tempPath, s.o.UpdateKeyPath)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	packageSHA256, err := updatepkg.PackageSHA256(tempPath)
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
	s.updateMu.Lock()
	if s.updateRunning {
		s.updateMu.Unlock()
		writeError(w, http.StatusConflict, "an update is already running")
		return
	}
	oldPending := s.pendingUpdate
	s.pendingUpdate = tempPath
	s.pendingVersion = manifest.Version
	s.pendingSHA256 = packageSHA256
	s.checkedRelease = nil
	keep = true
	s.updateMu.Unlock()
	if oldPending != "" {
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
	s.updateRunning = true
	pending := s.pendingUpdate
	pendingVersion := s.pendingVersion
	installVersion := pendingVersion
	installedSuccessfully := false
	var release *updatepkg.ReleaseMetadata
	if s.checkedRelease != nil {
		copy := *s.checkedRelease
		release = &copy
	}
	if request.Source == "url" && release != nil {
		installVersion = release.Version
	}
	s.updateMu.Unlock()
	defer func() {
		s.updateMu.Lock()
		s.updateRunning = false
		if request.Source == "upload" && installedSuccessfully {
			s.pendingUpdate = ""
			s.pendingVersion = ""
			s.pendingSHA256 = ""
		}
		s.updateMu.Unlock()
		if request.Source == "upload" && installedSuccessfully && pending != "" {
			if err := os.Remove(pending); err != nil && !errors.Is(err, os.ErrNotExist) {
				s.o.Log.Printf("warning: remove installed update package %q: %v", pending, err)
			}
		}
	}()

	var err error
	switch request.Source {
	case "upload":
		if pending == "" {
			writeError(w, http.StatusConflict, "upload a valid update package before installing")
			return
		}
		err = s.runUpdateInstaller(request.Source, pending, nil)
	case "url":
		if release == nil {
			writeError(w, http.StatusConflict, "check the update URL before installing")
			return
		}
		currentManifest, currentErr := updatepkg.InstalledManifest(s.o.UpdateRoot)
		if currentErr == nil && release.Version == currentManifest.Version &&
			(release.PackageSHA256 == "" || release.PackageSHA256 == currentManifest.PackageSHA256) {
			writeError(w, http.StatusConflict, "the checked release is already installed")
			return
		} else if currentErr != nil && !errors.Is(currentErr, os.ErrNotExist) {
			writeError(w, http.StatusInternalServerError, currentErr.Error())
			return
		}
		err = s.runUpdateInstaller(request.Source, "", release)
	case "":
		writeError(w, http.StatusBadRequest, "choose an update source")
		return
	default:
		writeError(w, http.StatusBadRequest, "unsupported update source")
		return
	}
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	installedSuccessfully = true
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":      true,
		"version": installVersion,
	})
}

func (s *Server) runUpdateInstaller(source, packagePath string, release *updatepkg.ReleaseMetadata) error {
	if s.o.UpdateRoot != "/" {
		switch source {
		case "upload":
			return updatepkg.ApplyPackage(packagePath, updatepkg.ApplyOptions{
				PublicKeyPath: s.o.UpdateKeyPath,
				Root:          s.o.UpdateRoot,
			})
		case "url":
			return updatepkg.DownloadAndApplyVersionAndHash(release.PackageURL, release.Version, release.PackageSHA256, updatepkg.ApplyOptions{
				PublicKeyPath: s.o.UpdateKeyPath,
				Root:          s.o.UpdateRoot,
			})
		}
	}

	var command *exec.Cmd
	switch source {
	case "upload":
		command = exec.Command("/oem/mixpad_update", "apply",
			"--package", packagePath,
			"--public-key", s.o.UpdateKeyPath)
	case "url":
		command = exec.Command("/oem/mixpad_update", "install",
			"--url", release.PackageURL,
			"--version", release.Version,
			"--sha256", release.PackageSHA256,
			"--public-key", s.o.UpdateKeyPath)
	default:
		return fmt.Errorf("unsupported update source %q", source)
	}
	output, err := command.CombinedOutput()
	if err != nil {
		return fmt.Errorf("update installer failed: %w: %s", err, strings.TrimSpace(string(output)))
	}
	return nil
}
