package updatepkg

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"
)

const (
	FormatVersionV2 = 2

	ProfileFull = "full"
	ProfileUI   = "ui"

	maxPackageSize = 512 << 20
	maxFiles       = 4096
	maxManifest    = 1 << 20
	installedState = "/userdata/update-manifest.json"
	recoveryPrefix = "/orb_data/recovery/"
)

// The device's CA bundle, left by the stock firmware. Its /etc/ssl/certs is empty, so without this no HTTPS update
// server can be verified. A variable for the tests.
var deviceCABundle = "/oem/config/cacert.pem"

// updateTransport trusts the system's certificate authorities and, where there is one, the device's bundle.
func updateTransport() *http.Transport {
	transport := http.DefaultTransport.(*http.Transport).Clone()
	pem, err := os.ReadFile(deviceCABundle)
	if err != nil {
		return transport
	}
	pool, err := x509.SystemCertPool()
	if err != nil {
		pool = x509.NewCertPool()
	}
	pool.AppendCertsFromPEM(pem)
	transport.TLSClientConfig = &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12}
	return transport
}

type Manifest struct {
	FormatVersion int         `json:"format_version,omitempty"`
	Type          string      `json:"type,omitempty"`
	Version       string      `json:"version"`
	PackageSHA256 string      `json:"package_sha256,omitempty"`
	Recovery      []FileEntry `json:"recovery,omitempty"`
	Files         []FileEntry `json:"files"`
}

type FileEntry struct {
	Path      string `json:"path"`
	Mode      uint32 `json:"mode"`
	Size      int64  `json:"size,omitempty"`
	SHA256    string `json:"sha256"`
	Component string `json:"component,omitempty"`
	Version   string `json:"version,omitempty"`
}

type PackageSpec struct {
	Version string     `json:"version"`
	Files   []SpecFile `json:"files"`
}

type SpecFile struct {
	Source    string   `json:"source"`
	Path      string   `json:"path"`
	Mode      uint32   `json:"mode"`
	Component string   `json:"component,omitempty"`
	Version   string   `json:"version,omitempty"`
	Profiles  []string `json:"profiles,omitempty"`
	Role      string   `json:"role,omitempty"`
}

type ReleaseMetadata struct {
	Version       string `json:"version"`
	Type          string `json:"type,omitempty"`
	PackageURL    string `json:"package_url"`
	PackageSHA256 string `json:"package_sha256,omitempty"`
}

type ApplyOptions struct {
	Root    string
	Log     *log.Logger
	Stop    func([]string) error
	Restart func([]string) error
}

func CreatePackage(specPath, outputPath, version string) error {
	return CreateProfilePackageWithBuildMetadata(specPath, outputPath, version, ProfileFull, nil, BuildMetadata{})
}

func CreateSelectedPackageWithBuildMetadata(specPath, outputPath, version string, selected []string, build BuildMetadata) error {
	return CreateProfilePackageWithBuildMetadata(specPath, outputPath, version, ProfileFull, selected, build)
}

func CreateProfilePackageWithBuildMetadata(specPath, outputPath, version, profile string, selected []string, build BuildMetadata) error {
	if profile == "" {
		profile = ProfileFull
	}
	if !isValidProfile(profile) {
		return fmt.Errorf("unsupported package profile %q (want %q or %q)", profile, ProfileFull, ProfileUI)
	}
	specData, err := os.ReadFile(specPath)
	if err != nil {
		return fmt.Errorf("read package spec: %w", err)
	}
	var spec PackageSpec
	if err := json.Unmarshal(specData, &spec); err != nil {
		return fmt.Errorf("parse package spec: %w", err)
	}
	if version != "" {
		spec.Version = version
	}
	spec.Files, err = filterSpecFiles(spec.Files, profile, selected)
	if err != nil {
		return err
	}

	manifest := Manifest{
		FormatVersion: FormatVersionV2,
		Type:          profile,
		Version:       spec.Version,
	}
	if err := validateManifestHeader(manifest, true); err != nil {
		return err
	}

	type packagedSource struct {
		tarName string
		source  string
		size    int64
		sha256  string
	}

	seen := make(map[string]bool, len(spec.Files))
	var total int64
	var recoveryItems []packagedSource
	var payloadItems []packagedSource

	for _, file := range spec.Files {
		isRecovery := file.Role == "recovery" || strings.HasPrefix(file.Path, recoveryPrefix)
		if isRecovery {
			if err := validateRecoveryPath(file.Path); err != nil {
				return err
			}
		} else {
			if err := validateTargetPath(file.Path); err != nil {
				return err
			}
			if isReservedStatePath(file.Path) {
				return fmt.Errorf("destination %q is reserved for updater state", file.Path)
			}
		}
		if seen[file.Path] {
			return fmt.Errorf("duplicate destination %q", file.Path)
		}
		seen[file.Path] = true
		if file.Source == "" || file.Mode > 0777 {
			return fmt.Errorf("invalid source or mode for %q", file.Path)
		}

		componentVersion := spec.Version
		if file.Version != "" || build.GitHash != "" {
			componentBaseVersion := file.Version
			if componentBaseVersion == "" {
				componentBaseVersion = spec.Version
			}
			componentVersion, err = FormatComponentVersion(componentBaseVersion, build)
			if err != nil {
				return fmt.Errorf("component %q: %w", file.Component, err)
			}
		}

		info, err := os.Stat(file.Source)
		if err != nil {
			return fmt.Errorf("stat source %q: %w", file.Source, err)
		}
		if !info.Mode().IsRegular() {
			return fmt.Errorf("source %q is not a regular file", file.Source)
		}
		total += info.Size()
		if total > maxPackageSize {
			return fmt.Errorf("package exceeds %d bytes", maxPackageSize)
		}
		hash, err := hashFile(file.Source)
		if err != nil {
			return fmt.Errorf("hash source %q: %w", file.Source, err)
		}

		entry := FileEntry{
			Path:      file.Path,
			Mode:      file.Mode,
			Size:      info.Size(),
			SHA256:    hash,
			Component: file.Component,
			Version:   componentVersion,
		}
		if isRecovery {
			tarName := fmt.Sprintf("recovery/%04d", len(recoveryItems))
			manifest.Recovery = append(manifest.Recovery, entry)
			recoveryItems = append(recoveryItems, packagedSource{tarName: tarName, source: file.Source, size: info.Size(), sha256: hash})
		} else {
			tarName := fmt.Sprintf("payload/%04d", len(payloadItems))
			manifest.Files = append(manifest.Files, entry)
			payloadItems = append(payloadItems, packagedSource{tarName: tarName, source: file.Source, size: info.Size(), sha256: hash})
		}
	}

	if len(manifest.Files) == 0 || len(manifest.Files)+len(manifest.Recovery) > maxFiles {
		return fmt.Errorf("package must contain between 1 and %d target files", maxFiles)
	}
	if err := validateCompleteManifest(manifest); err != nil {
		return err
	}

	manifestData, err := json.Marshal(manifest)
	if err != nil {
		return fmt.Errorf("encode manifest: %w", err)
	}
	if len(manifestData) > maxManifest {
		return fmt.Errorf("encoded manifest exceeds %d bytes", maxManifest)
	}

	if err := os.MkdirAll(filepath.Dir(outputPath), 0755); err != nil {
		return fmt.Errorf("create package output directory: %w", err)
	}
	out, err := os.CreateTemp(filepath.Dir(outputPath), ".mixpad-update-package-*.tmp")
	if err != nil {
		return fmt.Errorf("create temporary package: %w", err)
	}
	tempPath := out.Name()
	ok := false
	defer func() {
		_ = out.Close()
		if !ok {
			_ = os.Remove(tempPath)
		}
	}()

	gz := gzip.NewWriter(out)
	gz.Header.ModTime = time.Unix(0, 0)
	tw := tar.NewWriter(gz)

	manifestHeader := &tar.Header{
		Name:     "manifest.json",
		Mode:     0644,
		Size:     int64(len(manifestData)),
		Typeflag: tar.TypeReg,
		ModTime:  time.Unix(0, 0),
		Format:   tar.FormatUSTAR,
	}
	if err := tw.WriteHeader(manifestHeader); err != nil {
		return fmt.Errorf("write package manifest header: %w", err)
	}
	if _, err := tw.Write(manifestData); err != nil {
		return fmt.Errorf("write package manifest: %w", err)
	}

	for _, item := range append(recoveryItems, payloadItems...) {
		if err := writeTarSource(tw, item.tarName, item.source, item.size, item.sha256); err != nil {
			return err
		}
	}

	if err := tw.Close(); err != nil {
		return fmt.Errorf("finish package archive: %w", err)
	}
	if err := gz.Close(); err != nil {
		return fmt.Errorf("finish compressed package: %w", err)
	}
	if err := out.Sync(); err != nil {
		return fmt.Errorf("sync package: %w", err)
	}
	if err := out.Close(); err != nil {
		return fmt.Errorf("close package: %w", err)
	}
	if err := os.Chmod(tempPath, 0644); err != nil {
		return fmt.Errorf("set package permissions: %w", err)
	}
	if err := os.Rename(tempPath, outputPath); err != nil {
		return fmt.Errorf("publish package %q: %w", outputPath, err)
	}
	ok = true
	if err := writeReleaseMetadata(outputPath, manifest); err != nil {
		return fmt.Errorf("publish package release metadata: %w", err)
	}
	return nil
}

func filterSpecFiles(all []SpecFile, profile string, selected []string) ([]SpecFile, error) {
	selectedSet := make(map[string]bool, len(selected))
	for _, component := range selected {
		component = strings.TrimSpace(component)
		if component == "" {
			return nil, errors.New("component selection contains an empty name")
		}
		selectedSet[component] = true
	}

	available := make(map[string]bool, len(all))
	filtered := make([]SpecFile, 0, len(all))
	for _, file := range all {
		if file.Component != "" {
			available[file.Component] = true
		}
		if !specFileMatchesProfile(file, profile) {
			continue
		}
		if len(selectedSet) != 0 && file.Component != "" && !selectedSet[file.Component] {
			continue
		}
		filtered = append(filtered, file)
	}
	for component := range selectedSet {
		if !available[component] {
			return nil, fmt.Errorf("unknown update component %q", component)
		}
	}
	if len(filtered) == 0 {
		return nil, fmt.Errorf("no files selected for profile %q", profile)
	}
	return filtered, nil
}

func specFileMatchesProfile(file SpecFile, profile string) bool {
	if len(file.Profiles) == 0 {
		return profile == ProfileFull
	}
	return slices.Contains(file.Profiles, profile)
}

func writeTarSource(tw *tar.Writer, name, source string, expectedSize int64, expectedSHA256 string) error {
	file, err := os.Open(source)
	if err != nil {
		return fmt.Errorf("open source %q: %w", source, err)
	}
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() != expectedSize {
		_ = file.Close()
		if err == nil {
			err = errors.New("source changed after hashing")
		}
		return fmt.Errorf("stat source %q: %w", source, err)
	}
	header := &tar.Header{
		Name:     name,
		Mode:     0600,
		Size:     info.Size(),
		Typeflag: tar.TypeReg,
		ModTime:  time.Unix(0, 0),
		Format:   tar.FormatUSTAR,
	}
	if err := tw.WriteHeader(header); err != nil {
		_ = file.Close()
		return fmt.Errorf("write archive header %q: %w", name, err)
	}
	hash := sha256.New()
	written, copyErr := io.Copy(io.MultiWriter(tw, hash), file)
	closeErr := file.Close()
	if copyErr != nil {
		return errors.Join(fmt.Errorf("write payload %q: %w", source, copyErr), closeErr)
	}
	if closeErr != nil {
		return fmt.Errorf("close source %q: %w", source, closeErr)
	}
	if written != expectedSize || hex.EncodeToString(hash.Sum(nil)) != expectedSHA256 {
		return fmt.Errorf("source %q changed while packaging", source)
	}
	return nil
}

func ApplyPackage(packagePath string, opts ApplyOptions) (returnErr error) {
	root := opts.Root
	if root == "" {
		root = "/"
	}
	manifest, err := InspectPackage(packagePath)
	if err != nil {
		return err
	}
	if opts.Log != nil {
		opts.Log.Printf("notice: update package validated type=%q version=%q files=%d", manifest.Type, manifest.Version, len(manifest.Files))
	}

	stateManifest := manifest
	var previousTracked []FileEntry
	if prev, prevErr := InstalledManifest(root); prevErr == nil {
		previousTracked = prev.Files
	}
	stateManifest.PackageSHA256, err = PackageSHA256(packagePath)
	if err != nil {
		return fmt.Errorf("hash update package for installed state: %w", err)
	}
	if manifest.Type == ProfileUI {
		previous, previousErr := InstalledManifest(root)
		if previousErr == nil {
			previousFiles := append([]FileEntry(nil), previous.Files...)
			for i := range previousFiles {
				if previousFiles[i].Version == "" {
					previousFiles[i].Version = previous.Version
				}
			}
			stateManifest.Files = mergeInstalledFiles(previousFiles, manifest.Files)
		} else if !errors.Is(previousErr, os.ErrNotExist) {
			return fmt.Errorf("read previous installed update state: %w", previousErr)
		}
	}
	stateData, err := json.Marshal(stateManifest)
	if err != nil {
		return fmt.Errorf("encode installed package state: %w", err)
	}

	restoreOEM, err := prepareOEMMount(root, manifest)
	if err != nil {
		return err
	}
	if restoreOEM != nil {
		defer func() {
			if err := restoreOEM(); err != nil {
				returnErr = errors.Join(returnErr, fmt.Errorf("restore /oem read-only mount: %w", err))
			}
		}()
	}

	restartScope := restartTargetsForType(manifest.Type)
	stop := opts.Stop
	if stop == nil {
		stop = StopServices
	}
	if root == "/" {
		if opts.Log != nil {
			opts.Log.Printf("info: stopping managed services before update")
		}
		if err := stop(restartScope); err != nil {
			if opts.Log != nil {
				opts.Log.Printf("error: stop managed services before update: %v", err)
			}
			return errors.Join(fmt.Errorf("stop services before update: %w", err), restartServicesIfTargeted(root, opts, restartScope))
		}
	}

	if opts.Log != nil {
		opts.Log.Printf("info: streaming %d update files", len(manifest.Files))
	}
	if err := streamExtractPackage(packagePath, root, manifest); err != nil {
		if opts.Log != nil {
			opts.Log.Printf("error: install update package failed: %v", err)
		}
		return errors.Join(fmt.Errorf("install update package: %w", err), restartServicesIfTargeted(root, opts, restartScope))
	}
	if err := writeTargetBytes(root, installedState, 0644, stateData); err != nil {
		return errors.Join(fmt.Errorf("write installed update state: %w", err), restartServicesIfTargeted(root, opts, restartScope))
	}

	if root == "/" || opts.Restart != nil {
		if opts.Log != nil {
			opts.Log.Printf("info: update files installed; restarting services")
		}
		if err := restartServicesIfTargeted(root, opts, restartScope); err != nil {
			if opts.Log != nil {
				opts.Log.Printf("error: restart after update failed: %v", err)
			}
			return fmt.Errorf("restart services after update: %w", err)
		}
	}
	if manifest.IsCompleteRelease() {
		removeStaleFiles(root, manifest, previousTracked, opts.Log)
	}
	return nil
}

// removeStaleFiles deletes files tracked by the previous release that this complete package no
// longer ships. It runs only after the update installed and services restarted, is best-effort,
// and only removes plain files that updater state tracks.
func removeStaleFiles(root string, manifest Manifest, previous []FileEntry, logger *log.Logger) {
	keep := make(map[string]bool, len(manifest.Files))
	for _, f := range manifest.Files {
		keep[f.Path] = true
	}
	for _, old := range previous {
		if keep[old.Path] || slices.Contains(protectedPaths, old.Path) {
			continue
		}
		target, err := safeTarget(root, old.Path)
		if err != nil {
			continue
		}
		info, err := os.Lstat(target)
		if err != nil || !info.Mode().IsRegular() {
			continue
		}
		if err := os.Remove(target); err != nil {
			if logger != nil {
				logger.Printf("warning: remove stale file %q: %v", old.Path, err)
			}
		} else if logger != nil {
			logger.Printf("info: removed stale file %q no longer part of the release", old.Path)
		}
	}
}

func restartTargetsForType(pkgType string) []string {
	if pkgType == ProfileUI {
		return []string{"user"}
	}
	return []string{"system"}
}

func restartServicesIfTargeted(root string, opts ApplyOptions, services []string) error {
	if root != "/" && opts.Restart == nil {
		return nil
	}
	return restartServices(opts, services)
}

func restartServices(opts ApplyOptions, services []string) error {
	restart := opts.Restart
	if restart == nil {
		restart = RestartServices
	}
	return restart(services)
}

func InspectPackage(packagePath string) (Manifest, error) {
	return scanPackage(packagePath, func(entry FileEntry, tarName string, r io.Reader) error {
		return verifyStreamHashAndSize(r, entry.Size, entry.SHA256, entry.Path)
	})
}

func streamExtractPackage(packagePath, root string, expected Manifest) error {
	got, err := scanPackage(packagePath, func(entry FileEntry, tarName string, r io.Reader) error {
		return installStreamedEntry(root, entry, r)
	})
	if err != nil {
		return err
	}
	if got.Version != expected.Version || len(got.Files) != len(expected.Files) {
		return errors.New("package changed between verification and installation")
	}
	return nil
}

func scanPackage(packagePath string, onEntry func(entry FileEntry, tarName string, r io.Reader) error) (Manifest, error) {
	info, err := os.Stat(packagePath)
	if err != nil {
		return Manifest{}, fmt.Errorf("stat package: %w", err)
	}
	if !info.Mode().IsRegular() || info.Size() > maxPackageSize {
		return Manifest{}, fmt.Errorf("package must be a regular file no larger than %d bytes", maxPackageSize)
	}
	file, err := os.Open(packagePath)
	if err != nil {
		return Manifest{}, fmt.Errorf("open package: %w", err)
	}
	defer file.Close()

	gz, err := gzip.NewReader(file)
	if err != nil {
		return Manifest{}, fmt.Errorf("open compressed package: %w", err)
	}
	defer gz.Close()

	uncompressed := &limitedReader{r: gz, remaining: maxPackageSize + 1}
	tr := tar.NewReader(uncompressed)

	header, err := tr.Next()
	if err != nil || header.Name != "manifest.json" || header.Typeflag != tar.TypeReg || header.Size > maxManifest {
		return Manifest{}, errors.New("package must begin with a regular manifest.json")
	}
	manifestData, err := io.ReadAll(tr)
	if err != nil {
		return Manifest{}, fmt.Errorf("read manifest: %w", err)
	}
	// Unknown keys are ignored so a newer package stays readable by an older parser. Duplicate keys
	// are rejected instead: parsers resolve them differently, which would let one parser see a
	// different manifest than another.
	if err := rejectDuplicateJSONKeys(manifestData); err != nil {
		return Manifest{}, fmt.Errorf("parse manifest: %w", err)
	}
	var manifest Manifest
	if err := json.Unmarshal(manifestData, &manifest); err != nil {
		return Manifest{}, fmt.Errorf("parse manifest: %w", err)
	}
	if err := validateManifest(manifest, true); err != nil {
		return Manifest{}, err
	}

	for i, entry := range manifest.Recovery {
		header, err = tr.Next()
		expected := fmt.Sprintf("recovery/%04d", i)
		if err != nil || header.Name != expected || header.Typeflag != tar.TypeReg || header.Size < 0 {
			return Manifest{}, fmt.Errorf("package recovery entry %d is invalid", i)
		}
		if entry.Size != 0 && header.Size != entry.Size {
			return Manifest{}, fmt.Errorf("size mismatch for %q", entry.Path)
		}
		entry.Size = header.Size
		if err := onEntry(entry, expected, io.LimitReader(tr, header.Size+1)); err != nil {
			return Manifest{}, err
		}
	}

	for i, entry := range manifest.Files {
		header, err = tr.Next()
		expected := fmt.Sprintf("payload/%04d", i)
		if err != nil || header.Name != expected || header.Typeflag != tar.TypeReg || header.Size < 0 {
			return Manifest{}, fmt.Errorf("package payload entry %d is invalid", i)
		}
		if entry.Size != 0 && header.Size != entry.Size {
			return Manifest{}, fmt.Errorf("size mismatch for %q", entry.Path)
		}
		entry.Size = header.Size
		if err := onEntry(entry, expected, io.LimitReader(tr, header.Size+1)); err != nil {
			return Manifest{}, err
		}
	}

	if _, err := tr.Next(); err != io.EOF {
		return Manifest{}, errors.New("package contains unexpected or trailing archive entries")
	}
	if uncompressed.remaining == 0 {
		return Manifest{}, fmt.Errorf("uncompressed package exceeds %d bytes", maxPackageSize)
	}
	return manifest, nil
}

func verifyStreamHashAndSize(r io.Reader, expectedSize int64, expectedSHA256, label string) error {
	hash := sha256.New()
	n, err := io.Copy(hash, r)
	if err != nil {
		return fmt.Errorf("read %q: %w", label, err)
	}
	if n != expectedSize {
		return fmt.Errorf("unexpected EOF while reading %q", label)
	}
	if hex.EncodeToString(hash.Sum(nil)) != expectedSHA256 {
		return fmt.Errorf("SHA-256 mismatch for %q", label)
	}
	return nil
}

func installStreamedEntry(root string, entry FileEntry, r io.Reader) error {
	var target string
	var err error
	if strings.HasPrefix(entry.Path, recoveryPrefix) {
		target, err = safeRecoveryTarget(root, entry.Path)
	} else {
		target, err = safeTarget(root, entry.Path)
	}
	if err != nil {
		return fmt.Errorf("resolve destination %q: %w", entry.Path, err)
	}
	if err := mkdirSafe(root, filepath.Dir(entry.Path)); err != nil {
		return fmt.Errorf("create destination directory for %q: %w", entry.Path, err)
	}
	if info, err := os.Lstat(target); err == nil {
		if !info.Mode().IsRegular() {
			return fmt.Errorf("destination %q is not a regular file", entry.Path)
		}
		if err := os.Remove(target); err != nil {
			return fmt.Errorf("remove existing destination %q: %w", entry.Path, err)
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("inspect destination %q: %w", entry.Path, err)
	}

	dir := filepath.Dir(target)
	temp, err := os.CreateTemp(dir, ".mixpad-update-stage-")
	if err != nil {
		return fmt.Errorf("create staged destination %q: %w", entry.Path, err)
	}
	tempPath := temp.Name()
	hash := sha256.New()
	n, copyErr := io.Copy(io.MultiWriter(temp, hash), r)
	if copyErr == nil && n != entry.Size {
		copyErr = io.ErrUnexpectedEOF
	}
	if copyErr == nil && hex.EncodeToString(hash.Sum(nil)) != entry.SHA256 {
		copyErr = fmt.Errorf("SHA-256 mismatch for %q", entry.Path)
	}
	if copyErr == nil {
		copyErr = temp.Chmod(os.FileMode(entry.Mode))
	}
	if copyErr == nil {
		copyErr = temp.Sync()
	}
	closeErr := temp.Close()
	if copyErr != nil || closeErr != nil {
		_ = os.Remove(tempPath)
		return errors.Join(fmt.Errorf("install %q: %w", entry.Path, copyErr), closeErr)
	}
	if err := os.Rename(tempPath, target); err != nil {
		_ = os.Remove(tempPath)
		return fmt.Errorf("install %q: %w", entry.Path, err)
	}
	return nil
}

func writeTargetBytes(root, targetPath string, mode os.FileMode, data []byte) error {
	target, err := safeTarget(root, targetPath)
	if err != nil {
		return err
	}
	if err := mkdirSafe(root, filepath.Dir(targetPath)); err != nil {
		return err
	}
	temp, err := os.CreateTemp(filepath.Dir(target), ".mixpad-update-state-")
	if err != nil {
		return err
	}
	tempPath := temp.Name()
	_, writeErr := temp.Write(data)
	if writeErr == nil {
		writeErr = temp.Chmod(mode)
	}
	if writeErr == nil {
		writeErr = temp.Sync()
	}
	closeErr := temp.Close()
	if writeErr != nil || closeErr != nil {
		_ = os.Remove(tempPath)
		return errors.Join(writeErr, closeErr)
	}
	if err := os.Rename(tempPath, target); err != nil {
		_ = os.Remove(tempPath)
		return err
	}
	return nil
}

func prepareOEMMount(root string, manifest Manifest) (func() error, error) {
	if root != "/" {
		return nil, nil
	}
	needsOEM := false
	for _, file := range manifest.Files {
		if strings.HasPrefix(file.Path, "/oem/") {
			needsOEM = true
			break
		}
	}
	if !needsOEM {
		return nil, nil
	}
	return MakeOEMWritable()
}

// MakeOEMWritable remounts /oem read-write when it is a read-only mount. The function returned, nil when there was
// nothing to do, puts it back.
func MakeOEMWritable() (func() error, error) {
	options, mounted, err := oemMountOptions()
	if err != nil {
		return nil, fmt.Errorf("inspect /oem mount: %w", err)
	}
	if !mounted || hasMountOption(options, "rw") {
		return nil, nil
	}
	if !hasMountOption(options, "ro") {
		return nil, errors.New("/oem mount is neither read-only nor read-write")
	}
	if err := remountOEM("rw"); err != nil {
		restoreErr := remountOEM("ro")
		return nil, errors.Join(fmt.Errorf("remount /oem read-write: %w", err), restoreErr)
	}
	options, mounted, err = oemMountOptions()
	if err != nil || !mounted || !hasMountOption(options, "rw") {
		restoreErr := remountOEM("ro")
		return nil, errors.Join(errors.New("/oem did not become read-write after remount"), err, restoreErr)
	}
	return func() error {
		return remountOEM("ro")
	}, nil
}

func oemMountOptions() ([]string, bool, error) {
	data, err := os.ReadFile("/proc/mounts")
	if err != nil {
		return nil, false, err
	}
	for _, line := range strings.Split(string(data), "\n") {
		fields := strings.Fields(line)
		if len(fields) >= 4 && fields[1] == "/oem" {
			return strings.Split(fields[3], ","), true, nil
		}
	}
	return nil, false, nil
}

func hasMountOption(options []string, wanted string) bool {
	return slices.Contains(options, wanted)
}

func remountOEM(mode string) error {
	attempts := 1
	if mode == "ro" {
		attempts = 5
	}
	var lastErr error
	for attempt := 0; attempt < attempts; attempt++ {
		output, err := exec.Command("mount", "-o", "remount,"+mode, "/oem").CombinedOutput()
		if err != nil {
			lastErr = fmt.Errorf("%w: %s", err, strings.TrimSpace(string(output)))
		} else {
			options, mounted, err := oemMountOptions()
			if err != nil {
				lastErr = fmt.Errorf("verify /oem remount: %w", err)
			} else if mounted && hasMountOption(options, mode) {
				return nil
			} else {
				lastErr = fmt.Errorf("/oem did not remount %s", mode)
			}
		}
		if attempt+1 < attempts {
			time.Sleep(time.Second)
		}
	}
	return lastErr
}

func DownloadAndApply(url string, opts ApplyOptions) error {
	return DownloadAndApplyVersionAndHash(url, "", "", opts)
}

func DownloadAndApplyVersionAndHash(url, expectedVersion, expectedSHA256 string, opts ApplyOptions) error {
	if !strings.HasPrefix(url, "https://") && !strings.HasPrefix(url, "http://") {
		return errors.New("update URL must use HTTP or HTTPS")
	}
	if opts.Log != nil {
		opts.Log.Printf("info: downloading update package")
	}
	file, err := downloadPackage(url)
	if err != nil {
		return err
	}
	defer os.Remove(file)
	if opts.Log != nil {
		opts.Log.Printf("info: update package downloaded")
	}
	if expectedSHA256 != "" {
		actualSHA256, err := PackageSHA256(file)
		if err != nil {
			return fmt.Errorf("hash downloaded package: %w", err)
		}
		if actualSHA256 != expectedSHA256 {
			return fmt.Errorf("downloaded package SHA-256 %q does not match checked release %q", actualSHA256, expectedSHA256)
		}
		if opts.Log != nil {
			opts.Log.Printf("notice: downloaded update package SHA-256 verified")
		}
	}
	manifest, err := InspectPackage(file)
	if err != nil {
		return err
	}
	if expectedVersion != "" && manifest.Version != expectedVersion {
		return fmt.Errorf("downloaded package version %q does not match checked version %q", manifest.Version, expectedVersion)
	}
	if opts.Log != nil && expectedVersion != "" {
		opts.Log.Printf("notice: update release version verified version=%q", manifest.Version)
	}
	return ApplyPackage(file, opts)
}

func downloadPackage(rawURL string) (string, error) {
	parsed, err := validateHTTPURL(rawURL)
	if err != nil {
		return "", err
	}
	client := &http.Client{
		Timeout:   10 * time.Minute,
		Transport: updateTransport(),
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if len(via) >= 5 {
				return errors.New("too many update server redirects")
			}
			if _, err := validateHTTPURL(req.URL.String()); err != nil {
				return err
			}
			return nil
		},
	}
	response, err := client.Get(parsed.String())
	if err != nil {
		return "", fmt.Errorf("download update package: %w", err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return "", fmt.Errorf("download update package: server returned %s", response.Status)
	}
	if response.ContentLength > maxPackageSize {
		return "", fmt.Errorf("update package exceeds %d bytes", maxPackageSize)
	}
	file, err := os.CreateTemp("", "mixpad-update-download-*.tar.gz")
	if err != nil {
		return "", fmt.Errorf("create download file: %w", err)
	}
	name := file.Name()
	n, copyErr := io.Copy(file, io.LimitReader(response.Body, maxPackageSize+1))
	if copyErr != nil {
		_ = file.Close()
		_ = os.Remove(name)
		return "", fmt.Errorf("download update package: %w", copyErr)
	}
	if n > maxPackageSize {
		_ = file.Close()
		_ = os.Remove(name)
		return "", fmt.Errorf("update package exceeds %d bytes", maxPackageSize)
	}
	if err := file.Close(); err != nil {
		_ = os.Remove(name)
		return "", fmt.Errorf("close downloaded package: %w", err)
	}
	return name, nil
}

func CheckReleaseURL(releaseURL string) (ReleaseMetadata, error) {
	releaseURLParsed, err := validateHTTPURL(releaseURL)
	if err != nil {
		return ReleaseMetadata{}, err
	}
	client := &http.Client{
		Timeout:   15 * time.Second,
		Transport: updateTransport(),
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if len(via) >= 5 {
				return errors.New("too many release metadata redirects")
			}
			_, err := validateHTTPURL(req.URL.String())
			return err
		},
	}
	request, err := http.NewRequest(http.MethodGet, releaseURLParsed.String(), nil)
	if err != nil {
		return ReleaseMetadata{}, fmt.Errorf("create release metadata request: %w", err)
	}
	response, err := client.Do(request)
	if err != nil {
		return ReleaseMetadata{}, fmt.Errorf("fetch release metadata: %w", err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return ReleaseMetadata{}, fmt.Errorf("fetch release metadata: server returned %s", response.Status)
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, 64*1024+1))
	if err != nil {
		return ReleaseMetadata{}, fmt.Errorf("read release metadata: %w", err)
	}
	if len(data) > 64*1024 {
		return ReleaseMetadata{}, errors.New("release metadata exceeds 64 KiB")
	}
	var release ReleaseMetadata
	if err := json.Unmarshal(data, &release); err != nil {
		return ReleaseMetadata{}, fmt.Errorf("parse release metadata: %w", err)
	}
	if strings.TrimSpace(release.Version) == "" || len(release.Version) > 128 {
		return ReleaseMetadata{}, errors.New("release metadata has an invalid version")
	}
	if release.Type != "" && !isValidProfile(release.Type) {
		return ReleaseMetadata{}, fmt.Errorf("release metadata has an invalid type %q", release.Type)
	}
	if release.PackageSHA256 != "" {
		decodedHash, err := hex.DecodeString(release.PackageSHA256)
		if err != nil || len(decodedHash) != sha256.Size {
			return ReleaseMetadata{}, errors.New("release metadata has an invalid package SHA-256")
		}
		release.PackageSHA256 = strings.ToLower(release.PackageSHA256)
	}
	packageURL, err := releaseURLParsed.Parse(release.PackageURL)
	if err != nil {
		return ReleaseMetadata{}, fmt.Errorf("resolve package URL: %w", err)
	}
	if _, err := validateHTTPURL(packageURL.String()); err != nil {
		return ReleaseMetadata{}, fmt.Errorf("invalid package URL: %w", err)
	}
	release.PackageURL = packageURL.String()
	return release, nil
}

type limitedReader struct {
	r         io.Reader
	remaining int64
}

func (r *limitedReader) Read(p []byte) (int, error) {
	if r.remaining == 0 {
		return 0, errors.New("uncompressed package exceeds size limit")
	}
	if int64(len(p)) > r.remaining {
		p = p[:r.remaining]
	}
	n, err := r.r.Read(p)
	r.remaining -= int64(n)
	return n, err
}

func StopServices(services []string) error {
	for _, service := range services {
		var script string
		switch service {
		case "system":
			script = "/oem/system_init.sh"
		case "user":
			script = "/oem/user_services.sh"
		default:
			return fmt.Errorf("unsupported stop target %q", service)
		}
		if err := exec.Command(script, "stop").Run(); err != nil {
			return fmt.Errorf("stop %s services: %w", service, err)
		}
	}
	if err := stopManagedProcesses(); err != nil {
		return fmt.Errorf("stop managed component processes: %w", err)
	}
	return nil
}

func stopManagedProcesses() error {
	names := make(map[string]bool)
	for _, name := range []string{
		"mixpad_configd", "mixpad_dimmerd", "mixpad_buttond",
		"mixpad_dimmer_coordinator", "mixpad_energyd", "mixpad_webd",
		"mixpad_dimmer", "mixpad_thermald", "mixpad_uid", "mixpad_btd", "btproxy",
		"mixpad_ble_improv", "mixpad_btn_daemon", "mixpad_portal",
		"mixpad_gui", "thermal_supervisor.sh",
	} {
		if len(name) > 15 {
			name = name[:15]
		}
		names[name] = true
	}
	pids, err := managedProcessIDs(names)
	if err != nil {
		return err
	}
	for _, pid := range pids {
		if err := syscall.Kill(pid, syscall.SIGTERM); err != nil && !errors.Is(err, syscall.ESRCH) {
			return fmt.Errorf("terminate PID %d: %w", pid, err)
		}
	}
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		pids, err = managedProcessIDs(names)
		if err != nil {
			return err
		}
		if len(pids) == 0 {
			return nil
		}
		time.Sleep(100 * time.Millisecond)
	}
	for _, pid := range pids {
		if err := syscall.Kill(pid, syscall.SIGKILL); err != nil && !errors.Is(err, syscall.ESRCH) {
			return fmt.Errorf("force terminate PID %d: %w", pid, err)
		}
	}
	time.Sleep(100 * time.Millisecond)
	pids, err = managedProcessIDs(names)
	if err != nil {
		return err
	}
	if len(pids) != 0 {
		return fmt.Errorf("managed processes remain after termination: %v", pids)
	}
	return nil
}

func managedProcessIDs(names map[string]bool) ([]int, error) {
	entries, err := os.ReadDir("/proc")
	if err != nil {
		return nil, fmt.Errorf("read process table: %w", err)
	}
	var pids []int
	for _, entry := range entries {
		pid, err := strconv.Atoi(entry.Name())
		if err != nil {
			continue
		}
		command, err := os.ReadFile(filepath.Join("/proc", entry.Name(), "comm"))
		if err != nil {
			if errors.Is(err, os.ErrNotExist) || errors.Is(err, os.ErrPermission) {
				continue
			}
			return nil, fmt.Errorf("read process %d name: %w", pid, err)
		}
		if names[strings.TrimSpace(string(command))] {
			pids = append(pids, pid)
		}
	}
	return pids, nil
}

func RestartServices(services []string) error {
	for _, service := range services {
		var command *exec.Cmd
		switch service {
		case "system":
			command = exec.Command("/oem/system_init.sh", "restart")
		case "user":
			command = exec.Command("/oem/user_services.sh", "restart")
		default:
			return fmt.Errorf("unsupported restart target %q", service)
		}
		if err := command.Run(); err != nil {
			return fmt.Errorf("restart %s services: %w", service, err)
		}
	}
	return nil
}

func isValidProfile(profile string) bool {
	return profile == ProfileFull || profile == ProfileUI
}

func validateManifestHeader(manifest Manifest, strictV2 bool) error {
	if strictV2 {
		if manifest.FormatVersion != FormatVersionV2 {
			return fmt.Errorf("unsupported manifest format_version %d", manifest.FormatVersion)
		}
		if !isValidProfile(manifest.Type) {
			return fmt.Errorf("unsupported manifest type %q", manifest.Type)
		}
	} else {
		if manifest.FormatVersion != 0 && manifest.FormatVersion != FormatVersionV2 {
			return fmt.Errorf("unsupported manifest format_version %d", manifest.FormatVersion)
		}
		if manifest.Type != "" && !isValidProfile(manifest.Type) {
			return fmt.Errorf("unsupported manifest type %q", manifest.Type)
		}
	}
	if strings.TrimSpace(manifest.Version) == "" || len(manifest.Version) > 128 {
		return errors.New("package version must be between 1 and 128 characters")
	}
	return nil
}

func validateManifest(manifest Manifest, strictV2 bool) error {
	if err := validateManifestHeader(manifest, strictV2); err != nil {
		return err
	}
	if len(manifest.Files) == 0 || len(manifest.Files)+len(manifest.Recovery) > maxFiles {
		return fmt.Errorf("manifest must contain between 1 and %d files", maxFiles)
	}
	seen := make(map[string]bool, len(manifest.Files)+len(manifest.Recovery))
	for _, file := range manifest.Recovery {
		if err := validateRecoveryPath(file.Path); err != nil {
			return err
		}
		if err := validateFileEntry(file, seen); err != nil {
			return err
		}
	}
	for _, file := range manifest.Files {
		if err := validateTargetPath(file.Path); err != nil {
			return err
		}
		if isReservedStatePath(file.Path) {
			return fmt.Errorf("destination %q is reserved for updater state", file.Path)
		}
		if err := validateFileEntry(file, seen); err != nil {
			return err
		}
	}
	// The release-stamp rules describe a package. Installed state tracks the stamp as a normal
	// file but never lists recovery tools, so it must not be held to them.
	if strictV2 {
		return validateCompleteManifest(manifest)
	}
	return nil
}

// Files a complete package must carry. A complete package authorises deleting every other
// tracked file, so it must contain the whole boot and emergency-recovery chain; this keeps a bad
// build from ever stranding a device without recovery UI or its boot scripts.
var (
	completeRequiredFiles    = []string{"/oem/system_init.sh", "/oem/user_services.sh", "/oem/wifi_failover.sh"}
	completeRequiredRecovery = []string{
		recoveryPrefix + "mixpad_updater",
		recoveryPrefix + "mixpad_recovery_web",
		recoveryPrefix + "mixpad_recovery_lcd",
	}
	protectedPaths = []string{"/oem/system_init.sh", "/oem/user_services.sh", "/oem/wifi_failover.sh", installedState}
)

// releaseStampPath marks a package as the complete snapshot of a release. It is an ordinary
// payload entry (component "release_stamp", only in unfiltered full builds), so manifest.json
// keeps its schema and older parsers, including already-installed webd, still accept packages.
const releaseStampPath = "/oem/release_stamp"

// IsCompleteRelease reports whether the manifest is a complete release snapshot: devices may
// delete previously installed files it no longer ships.
func (m Manifest) IsCompleteRelease() bool {
	if m.Type != ProfileFull {
		return false
	}
	for _, f := range m.Files {
		if f.Path == releaseStampPath {
			return true
		}
	}
	return false
}

func validateCompleteManifest(manifest Manifest) error {
	hasStamp := false
	for _, f := range manifest.Files {
		hasStamp = hasStamp || f.Path == releaseStampPath
	}
	if !hasStamp {
		return nil
	}
	if manifest.Type != ProfileFull {
		return fmt.Errorf("%s is only valid in full packages", releaseStampPath)
	}
	if manifest.Type != ProfileFull {
		return errors.New("'complete' is only valid for full packages")
	}
	has := func(entries []FileEntry, p string) bool {
		for _, e := range entries {
			if e.Path == p {
				return true
			}
		}
		return false
	}
	for _, p := range completeRequiredFiles {
		if !has(manifest.Files, p) {
			return fmt.Errorf("complete package is missing required %s", p)
		}
	}
	for _, p := range completeRequiredRecovery {
		if !has(manifest.Recovery, p) {
			return fmt.Errorf("complete package is missing required recovery tool %s", p)
		}
	}
	return nil
}

func validateFileEntry(file FileEntry, seen map[string]bool) error {
	if seen[file.Path] {
		return fmt.Errorf("duplicate destination %q", file.Path)
	}
	seen[file.Path] = true
	if file.Mode > 0777 {
		return fmt.Errorf("invalid file mode for %q", file.Path)
	}
	if file.Size < 0 {
		return fmt.Errorf("invalid file size for %q", file.Path)
	}
	if decoded, err := hex.DecodeString(file.SHA256); err != nil || len(decoded) != sha256.Size {
		return fmt.Errorf("invalid SHA-256 for %q", file.Path)
	}
	return nil
}

func InstalledManifest(root string) (Manifest, error) {
	if root == "" {
		root = "/"
	}
	statePath, err := safeTarget(root, installedState)
	if err != nil {
		return Manifest{}, err
	}
	info, err := os.Lstat(statePath)
	if err != nil {
		return Manifest{}, err
	}
	if !info.Mode().IsRegular() {
		return Manifest{}, fmt.Errorf("installed update state %q is not a regular file", statePath)
	}
	data, err := os.ReadFile(statePath)
	if err != nil {
		return Manifest{}, fmt.Errorf("read installed update state: %w", err)
	}
	var manifest Manifest
	if err := json.Unmarshal(data, &manifest); err != nil {
		return Manifest{}, fmt.Errorf("parse installed update state: %w", err)
	}
	if err := validateManifest(manifest, false); err != nil {
		return Manifest{}, fmt.Errorf("validate installed update state: %w", err)
	}
	if manifest.PackageSHA256 != "" {
		decodedHash, err := hex.DecodeString(manifest.PackageSHA256)
		if err != nil || len(decodedHash) != sha256.Size {
			return Manifest{}, errors.New("installed update state has an invalid package SHA-256")
		}
	}
	return manifest, nil
}

func mergeInstalledFiles(previous, updated []FileEntry) []FileEntry {
	merged := append([]FileEntry(nil), previous...)
	positions := make(map[string]int, len(merged))
	for i, file := range merged {
		positions[file.Path] = i
	}
	for _, file := range updated {
		if i, ok := positions[file.Path]; ok {
			merged[i] = file
			continue
		}
		positions[file.Path] = len(merged)
		merged = append(merged, file)
	}
	return merged
}

func VerifyInstalled(root string, selected []string) (int, error) {
	manifest, err := InstalledManifest(root)
	if err != nil {
		return 0, err
	}
	wanted := make(map[string]bool, len(selected))
	for _, component := range selected {
		component = strings.TrimSpace(component)
		if component == "" {
			return 0, errors.New("component selection contains an empty name")
		}
		wanted[component] = true
	}
	verified := make(map[string]bool, len(wanted))
	count := 0
	for _, file := range manifest.Files {
		if len(wanted) != 0 && !wanted[file.Component] {
			continue
		}
		actual, err := FileSHA256(root, file.Path)
		if err != nil {
			return count, fmt.Errorf("verify %q: %w", file.Path, err)
		}
		if actual != file.SHA256 {
			return count, fmt.Errorf("verify %q: SHA-256 mismatch (got %s, expected %s)", file.Path, actual, file.SHA256)
		}
		if file.Component != "" {
			verified[file.Component] = true
		}
		count++
	}
	for component := range wanted {
		if !verified[component] {
			return count, fmt.Errorf("component %q is not tracked in installed update state", component)
		}
	}
	if count == 0 {
		return 0, errors.New("no installed component files to verify")
	}
	return count, nil
}

func FileSHA256(root, target string) (string, error) {
	if root == "" {
		root = "/"
	}
	var filePath string
	var err error
	if strings.HasPrefix(target, recoveryPrefix) {
		filePath, err = safeRecoveryTarget(root, target)
	} else {
		filePath, err = safeTarget(root, target)
	}
	if err != nil {
		return "", err
	}
	info, err := os.Lstat(filePath)
	if err != nil {
		return "", err
	}
	if !info.Mode().IsRegular() {
		return "", fmt.Errorf("component %q is not a regular file", target)
	}
	return hashFile(filePath)
}

func PackageSHA256(packagePath string) (string, error) {
	info, err := os.Stat(packagePath)
	if err != nil {
		return "", err
	}
	if !info.Mode().IsRegular() || info.Size() > maxPackageSize {
		return "", fmt.Errorf("package must be a regular file no larger than %d bytes", maxPackageSize)
	}
	return hashFile(packagePath)
}

func writeReleaseMetadata(packagePath string, manifest Manifest) error {
	packageSHA256, err := PackageSHA256(packagePath)
	if err != nil {
		return fmt.Errorf("hash update package: %w", err)
	}
	release := ReleaseMetadata{
		Version:       manifest.Version,
		Type:          manifest.Type,
		PackageURL:    filepath.Base(packagePath),
		PackageSHA256: packageSHA256,
	}
	data, err := json.MarshalIndent(release, "", "  ")
	if err != nil {
		return fmt.Errorf("encode release descriptor: %w", err)
	}
	name := strings.TrimSuffix(packagePath, ".tar.gz")
	if name == packagePath {
		name += ".release"
	}
	name += ".json"
	dir := filepath.Dir(name)
	file, err := os.CreateTemp(dir, ".mixpad-release-*.tmp")
	if err != nil {
		return fmt.Errorf("create release descriptor: %w", err)
	}
	tempPath := file.Name()
	defer os.Remove(tempPath)
	if _, err := file.Write(data); err != nil {
		file.Close()
		return fmt.Errorf("write release descriptor: %w", err)
	}
	if err := file.Sync(); err != nil {
		file.Close()
		return fmt.Errorf("sync release descriptor: %w", err)
	}
	if err := file.Close(); err != nil {
		return fmt.Errorf("close release descriptor: %w", err)
	}
	if err := os.Chmod(tempPath, 0644); err != nil {
		return fmt.Errorf("set release descriptor permissions: %w", err)
	}
	if err := os.Rename(tempPath, name); err != nil {
		return fmt.Errorf("publish release descriptor %q: %w", name, err)
	}
	return nil
}

func validateHTTPURL(raw string) (*url.URL, error) {
	parsed, err := url.Parse(raw)
	if err != nil {
		return nil, fmt.Errorf("parse URL: %w", err)
	}
	if (parsed.Scheme != "http" && parsed.Scheme != "https") || parsed.Host == "" || parsed.User != nil || parsed.Fragment != "" {
		return nil, errors.New("URL must be an absolute HTTP(S) URL without credentials or fragment")
	}
	return parsed, nil
}

func isReservedStatePath(target string) bool {
	return target == installedState
}

func validateCleanAbsPath(target string) error {
	if !path.IsAbs(target) || path.Clean(target) != target || strings.ContainsRune(target, '\\') {
		return fmt.Errorf("destination must be a clean absolute path: %q", target)
	}
	for _, part := range strings.Split(strings.TrimPrefix(target, "/"), "/") {
		if part == "" || part == "." || part == ".." {
			return fmt.Errorf("invalid destination path %q", target)
		}
	}
	return nil
}

func validateTargetPath(target string) error {
	if err := validateCleanAbsPath(target); err != nil {
		return err
	}
	if !strings.HasPrefix(target, "/oem/") && !strings.HasPrefix(target, "/userdata/") {
		return fmt.Errorf("destination %q is outside the allowed /oem and /userdata trees", target)
	}
	return nil
}

func validateRecoveryPath(target string) error {
	if err := validateCleanAbsPath(target); err != nil {
		return err
	}
	if !strings.HasPrefix(target, recoveryPrefix) {
		return fmt.Errorf("recovery destination %q must be under %s", target, recoveryPrefix)
	}
	return nil
}

func safeTarget(root, target string) (string, error) {
	if err := validateTargetPath(target); err != nil {
		return "", err
	}
	return filepath.Join(root, filepath.FromSlash(strings.TrimPrefix(target, "/"))), nil
}

func safeRecoveryTarget(root, target string) (string, error) {
	if err := validateRecoveryPath(target); err != nil {
		return "", err
	}
	return filepath.Join(root, filepath.FromSlash(strings.TrimPrefix(target, "/"))), nil
}

func mkdirSafe(root, targetDir string) error {
	current := root
	info, err := os.Lstat(current)
	if err != nil {
		return err
	}
	if !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return fmt.Errorf("root %q is not a real directory", current)
	}
	if targetDir == "/" || targetDir == "." {
		return nil
	}
	for _, part := range strings.Split(strings.TrimPrefix(targetDir, "/"), "/") {
		if part == "" {
			continue
		}
		current = filepath.Join(current, part)
		info, err := os.Lstat(current)
		if errors.Is(err, os.ErrNotExist) {
			if err := os.Mkdir(current, 0755); err != nil && !errors.Is(err, os.ErrExist) {
				return err
			}
			info, err = os.Lstat(current)
		}
		if err != nil {
			return err
		}
		if !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
			return fmt.Errorf("path component %q is not a real directory", current)
		}
	}
	return nil
}

func hashFile(filePath string) (string, error) {
	file, err := os.Open(filePath)
	if err != nil {
		return "", err
	}
	defer file.Close()
	hash := sha256.New()
	if _, err := io.Copy(hash, file); err != nil {
		return "", err
	}
	return hex.EncodeToString(hash.Sum(nil)), nil
}

// rejectDuplicateJSONKeys fails if any object in the document repeats a key.
func rejectDuplicateJSONKeys(data []byte) error {
	dec := json.NewDecoder(bytes.NewReader(data))
	var walk func() error
	walk = func() error {
		tok, err := dec.Token()
		if err != nil {
			return err
		}
		delim, ok := tok.(json.Delim)
		if !ok {
			return nil
		}
		switch delim {
		case '{':
			seen := map[string]bool{}
			for dec.More() {
				keyTok, err := dec.Token()
				if err != nil {
					return err
				}
				key, _ := keyTok.(string)
				if seen[key] {
					return fmt.Errorf("duplicate key %q", key)
				}
				seen[key] = true
				if err := walk(); err != nil {
					return err
				}
			}
		case '[':
			for dec.More() {
				if err := walk(); err != nil {
					return err
				}
			}
		}
		_, err = dec.Token() // closing delimiter
		return err
	}
	return walk()
}
