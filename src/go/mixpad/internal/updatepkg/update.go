package updatepkg

import (
	"archive/tar"
	"compress/gzip"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"strings"
	"time"
)

const (
	maxPackageSize = 512 << 20
	maxFiles       = 4096
	maxManifest    = 1 << 20
	installedState = "/userdata/update-manifest.json"
)

type Manifest struct {
	Version       string      `json:"version"`
	PackageSHA256 string      `json:"package_sha256,omitempty"`
	Files         []FileEntry `json:"files"`
	Restart       []string    `json:"restart,omitempty"`
}

type FileEntry struct {
	Path      string `json:"path"`
	Mode      uint32 `json:"mode"`
	SHA256    string `json:"sha256"`
	Component string `json:"component,omitempty"`
	Version   string `json:"version,omitempty"`
}

type PackageSpec struct {
	Version string     `json:"version"`
	Files   []SpecFile `json:"files"`
	Restart []string   `json:"restart,omitempty"`
}

type SpecFile struct {
	Source    string `json:"source"`
	Path      string `json:"path"`
	Mode      uint32 `json:"mode"`
	Component string `json:"component,omitempty"`
}

type ReleaseMetadata struct {
	Version       string `json:"version"`
	PackageURL    string `json:"package_url"`
	PackageSHA256 string `json:"package_sha256,omitempty"`
	Signature     string `json:"signature,omitempty"`
}

type releasePayload struct {
	Version       string `json:"version"`
	PackageURL    string `json:"package_url"`
	PackageSHA256 string `json:"package_sha256,omitempty"`
}

type ApplyOptions struct {
	PublicKeyPath string
	Root          string
	Restart       func([]string) error
}

func GenerateKeys(privatePath, publicPath string) error {
	if privatePath == "" || publicPath == "" || privatePath == publicPath {
		return errors.New("private and public key paths must be different and non-empty")
	}
	publicKey, privateKey, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return fmt.Errorf("generate signing key: %w", err)
	}
	privateDER, err := x509.MarshalPKCS8PrivateKey(privateKey)
	if err != nil {
		return fmt.Errorf("encode private key: %w", err)
	}
	publicDER, err := x509.MarshalPKIXPublicKey(publicKey)
	if err != nil {
		return fmt.Errorf("encode public key: %w", err)
	}
	if err := writeExclusive(privatePath, pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: privateDER}), 0600); err != nil {
		return fmt.Errorf("write private key: %w", err)
	}
	if err := writeExclusive(publicPath, pem.EncodeToMemory(&pem.Block{Type: "PUBLIC KEY", Bytes: publicDER}), 0644); err != nil {
		_ = os.Remove(privatePath)
		return fmt.Errorf("write public key: %w", err)
	}
	return nil
}

func CreatePackage(specPath, privateKeyPath, outputPath, version string) error {
	return CreateSelectedPackage(specPath, privateKeyPath, outputPath, version, nil)
}

func CreateSelectedPackage(specPath, privateKeyPath, outputPath, version string, selected []string) error {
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
	if len(selected) != 0 {
		selectedSet := make(map[string]bool, len(selected))
		for _, component := range selected {
			component = strings.TrimSpace(component)
			if component == "" {
				return errors.New("component selection contains an empty name")
			}
			selectedSet[component] = true
		}
		available := make(map[string]bool)
		files := make([]SpecFile, 0, len(spec.Files))
		for _, file := range spec.Files {
			if file.Component == "" {
				files = append(files, file)
				continue
			}
			available[file.Component] = true
			if selectedSet[file.Component] {
				files = append(files, file)
			}
		}
		for component := range selectedSet {
			if !available[component] {
				return fmt.Errorf("unknown update component %q", component)
			}
		}
		spec.Files = files
	}
	manifest := Manifest{Version: spec.Version, Restart: spec.Restart}
	if err := validateManifestHeader(manifest); err != nil {
		return err
	}
	if len(spec.Files) == 0 || len(spec.Files) > maxFiles {
		return fmt.Errorf("package must contain between 1 and %d files", maxFiles)
	}
	sources := make([]string, 0, len(spec.Files))
	sourceHashes := make([]string, 0, len(spec.Files))
	sourceSizes := make([]int64, 0, len(spec.Files))
	seen := make(map[string]bool, len(spec.Files))
	var total int64
	for _, file := range spec.Files {
		if err := validateTargetPath(file.Path); err != nil {
			return err
		}
		if isReservedStatePath(file.Path) {
			return fmt.Errorf("destination %q is reserved for updater state", file.Path)
		}
		if seen[file.Path] {
			return fmt.Errorf("duplicate destination %q", file.Path)
		}
		seen[file.Path] = true
		if file.Source == "" || file.Mode > 0777 {
			return fmt.Errorf("invalid source or mode for %q", file.Path)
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
		manifest.Files = append(manifest.Files, FileEntry{
			Path:      file.Path,
			Mode:      file.Mode,
			SHA256:    hash,
			Component: file.Component,
			Version:   spec.Version,
		})
		sources = append(sources, file.Source)
		sourceHashes = append(sourceHashes, hash)
		sourceSizes = append(sourceSizes, info.Size())
	}
	manifestData, err := json.Marshal(manifest)
	if err != nil {
		return fmt.Errorf("encode manifest: %w", err)
	}
	var privateKey ed25519.PrivateKey
	if privateKeyPath != "" {
		privateKey, err = readPrivateKey(privateKeyPath)
		if err != nil {
			return err
		}
	}
	var signature []byte
	if privateKey != nil {
		signature = ed25519.Sign(privateKey, manifestData)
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
	writeEntry := func(name string, data []byte, mode int64) error {
		header := &tar.Header{Name: name, Mode: mode, Size: int64(len(data)), Typeflag: tar.TypeReg, ModTime: time.Unix(0, 0), Format: tar.FormatUSTAR}
		if err := tw.WriteHeader(header); err != nil {
			return err
		}
		_, err := tw.Write(data)
		return err
	}
	if err := writeEntry("manifest.json", manifestData, 0644); err != nil {
		return fmt.Errorf("write package manifest: %w", err)
	}
	if privateKey != nil {
		if err := writeEntry("manifest.sig", []byte(base64.StdEncoding.EncodeToString(signature)), 0644); err != nil {
			return fmt.Errorf("write package signature: %w", err)
		}
	}
	for i, source := range sources {
		file, err := os.Open(source)
		if err != nil {
			return fmt.Errorf("open source %q: %w", source, err)
		}
		info, err := file.Stat()
		if err != nil || !info.Mode().IsRegular() || info.Size() != sourceSizes[i] {
			_ = file.Close()
			if err == nil {
				err = errors.New("source changed after hashing")
			}
			return fmt.Errorf("stat source %q: %w", source, err)
		}
		name := fmt.Sprintf("payload/%04d", i)
		if err := tw.WriteHeader(&tar.Header{Name: name, Mode: 0600, Size: info.Size(), Typeflag: tar.TypeReg, ModTime: time.Unix(0, 0), Format: tar.FormatUSTAR}); err != nil {
			file.Close()
			return fmt.Errorf("write payload header: %w", err)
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
		if written != sourceSizes[i] || hex.EncodeToString(hash.Sum(nil)) != sourceHashes[i] {
			return fmt.Errorf("source %q changed while packaging", source)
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
	if err := writeReleaseMetadata(outputPath, manifest, privateKey); err != nil {
		return fmt.Errorf("publish package release metadata: %w", err)
	}
	return nil
}

func ApplyPackage(packagePath string, opts ApplyOptions) (returnErr error) {
	root := opts.Root
	if root == "" {
		root = "/"
	}
	stage, err := os.MkdirTemp("", "mixpad-update-")
	if err != nil {
		return fmt.Errorf("create staging directory: %w", err)
	}
	defer os.RemoveAll(stage)
	manifest, staged, err := verifyAndStage(packagePath, opts.PublicKeyPath, stage)
	if err != nil {
		return err
	}
	stateManifest := manifest
	stateManifest.PackageSHA256, err = PackageSHA256(packagePath)
	if err != nil {
		return fmt.Errorf("hash update package for installed state: %w", err)
	}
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
	stateData, err := json.Marshal(stateManifest)
	if err != nil {
		return fmt.Errorf("encode installed package state: %w", err)
	}
	stateFile, err := os.CreateTemp(stage, "installed-state-")
	if err != nil {
		return fmt.Errorf("stage installed package state: %w", err)
	}
	if _, err := stateFile.Write(stateData); err != nil {
		stateFile.Close()
		return fmt.Errorf("write installed package state: %w", err)
	}
	if err := stateFile.Close(); err != nil {
		return fmt.Errorf("close installed package state: %w", err)
	}
	installManifest := stateManifest
	installManifest.Files = append(append([]FileEntry(nil), manifest.Files...), FileEntry{Path: installedState, Mode: 0644})
	installStaged := append(append([]string(nil), staged...), stateFile.Name())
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
	installed, err := installFiles(root, installManifest, installStaged)
	if err != nil {
		return err
	}
	restart := opts.Restart
	if restart == nil {
		restart = RestartServices
	}
	if err := restart(manifest.Restart); err != nil {
		rollbackErr := rollback(installed)
		restartErr := restart(manifest.Restart)
		return errors.Join(fmt.Errorf("restart services after update: %w", err), rollbackErr, restartErr)
	}
	for _, item := range installed {
		if item.backup != "" {
			if err := os.Remove(item.backup); err != nil {
				return fmt.Errorf("update installed, but could not remove backup %q: %w", item.backup, err)
			}
		}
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
	for _, option := range options {
		if option == wanted {
			return true
		}
	}
	return false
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
	return DownloadAndApplyVersion(url, "", opts)
}

func DownloadAndApplyVersion(url, expectedVersion string, opts ApplyOptions) error {
	return DownloadAndApplyVersionAndHash(url, expectedVersion, "", opts)
}

func DownloadAndApplyVersionAndHash(url, expectedVersion, expectedSHA256 string, opts ApplyOptions) error {
	if !strings.HasPrefix(url, "https://") && !strings.HasPrefix(url, "http://") {
		return errors.New("update URL must use HTTP or HTTPS")
	}
	file, err := downloadPackage(url)
	if err != nil {
		return err
	}
	defer os.Remove(file)
	if expectedSHA256 != "" {
		actualSHA256, err := PackageSHA256(file)
		if err != nil {
			return fmt.Errorf("hash downloaded package: %w", err)
		}
		if actualSHA256 != expectedSHA256 {
			return fmt.Errorf("downloaded package SHA-256 %q does not match checked release %q", actualSHA256, expectedSHA256)
		}
	}
	manifest, err := InspectPackage(file, opts.PublicKeyPath)
	if err != nil {
		return err
	}
	if expectedVersion != "" && manifest.Version != expectedVersion {
		return fmt.Errorf("downloaded package version %q does not match checked version %q", manifest.Version, expectedVersion)
	}
	return ApplyPackage(file, opts)
}

func downloadPackage(url string) (string, error) {
	parsed, err := validateHTTPURL(url)
	if err != nil {
		return "", err
	}
	client := &http.Client{
		Timeout: 10 * time.Minute,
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

func InspectPackage(packagePath, publicKeyPath string) (Manifest, error) {
	stage, err := os.MkdirTemp("", "mixpad-update-inspect-")
	if err != nil {
		return Manifest{}, fmt.Errorf("create inspection directory: %w", err)
	}
	defer os.RemoveAll(stage)
	manifest, _, err := verifyAndStage(packagePath, publicKeyPath, stage)
	return manifest, err
}

func CheckReleaseURL(releaseURL, publicKeyPath string) (ReleaseMetadata, error) {
	releaseURLParsed, err := validateHTTPURL(releaseURL)
	if err != nil {
		return ReleaseMetadata{}, err
	}
	client := &http.Client{
		Timeout: 15 * time.Second,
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
	payload := releasePayload{Version: release.Version, PackageURL: release.PackageURL}
	payload.PackageSHA256 = release.PackageSHA256
	payloadData, err := json.Marshal(payload)
	if err != nil {
		return ReleaseMetadata{}, fmt.Errorf("encode release metadata: %w", err)
	}
	if release.Signature != "" {
		if publicKeyPath == "" {
			return ReleaseMetadata{}, errors.New("release metadata is signed but no trusted public key was provided")
		}
		publicKey, err := readPublicKey(publicKeyPath)
		if err != nil {
			return ReleaseMetadata{}, err
		}
		signature, err := base64.StdEncoding.DecodeString(release.Signature)
		if err != nil || !ed25519.Verify(publicKey, payloadData, signature) {
			return ReleaseMetadata{}, errors.New("release metadata signature is invalid")
		}
	}
	if strings.TrimSpace(release.Version) == "" || len(release.Version) > 128 {
		return ReleaseMetadata{}, errors.New("release metadata has an invalid version")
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

func verifyAndStage(packagePath, publicKeyPath, stage string) (Manifest, []string, error) {
	info, err := os.Stat(packagePath)
	if err != nil {
		return Manifest{}, nil, fmt.Errorf("stat package: %w", err)
	}
	if !info.Mode().IsRegular() || info.Size() > maxPackageSize {
		return Manifest{}, nil, fmt.Errorf("package must be a regular file no larger than %d bytes", maxPackageSize)
	}
	file, err := os.Open(packagePath)
	if err != nil {
		return Manifest{}, nil, fmt.Errorf("open package: %w", err)
	}
	defer file.Close()
	gz, err := gzip.NewReader(file)
	if err != nil {
		return Manifest{}, nil, fmt.Errorf("open compressed package: %w", err)
	}
	defer gz.Close()
	uncompressed := &limitedReader{r: gz, remaining: maxPackageSize + 1}
	tr := tar.NewReader(uncompressed)
	header, err := tr.Next()
	if err != nil || header.Name != "manifest.json" || header.Typeflag != tar.TypeReg || header.Size > maxManifest {
		return Manifest{}, nil, errors.New("package must begin with a regular manifest.json")
	}
	manifestData, err := io.ReadAll(tr)
	if err != nil {
		return Manifest{}, nil, fmt.Errorf("read manifest: %w", err)
	}
	var manifest Manifest
	if err := json.Unmarshal(manifestData, &manifest); err != nil {
		return Manifest{}, nil, fmt.Errorf("parse manifest: %w", err)
	}
	canonical, err := json.Marshal(manifest)
	if err != nil || string(canonical) != string(manifestData) {
		return Manifest{}, nil, errors.New("manifest is not in canonical form")
	}
	if err := validateManifest(manifest); err != nil {
		return Manifest{}, nil, err
	}
	header, err = tr.Next()
	if err != nil {
		return Manifest{}, nil, errors.New("package is missing payload files")
	}
	if header.Name == "manifest.sig" {
		if header.Typeflag != tar.TypeReg || header.Size > 256 {
			return Manifest{}, nil, errors.New("package signature entry is invalid")
		}
		sigText, err := io.ReadAll(tr)
		if err != nil {
			return Manifest{}, nil, fmt.Errorf("read manifest signature: %w", err)
		}
		if publicKeyPath == "" {
			return Manifest{}, nil, errors.New("package is signed but no trusted public key was provided")
		}
		publicKey, err := readPublicKey(publicKeyPath)
		if err != nil {
			return Manifest{}, nil, err
		}
		signature, err := base64.StdEncoding.DecodeString(string(sigText))
		if err != nil || !ed25519.Verify(publicKey, manifestData, signature) {
			return Manifest{}, nil, errors.New("manifest signature is invalid")
		}
		header, err = tr.Next()
		if err != nil {
			return Manifest{}, nil, errors.New("package is missing payload files")
		}
	}
	staged := make([]string, 0, len(manifest.Files))
	for i, entry := range manifest.Files {
		if i > 0 {
			header, err = tr.Next()
		}
		expected := fmt.Sprintf("payload/%04d", i)
		if err != nil || header.Name != expected || header.Typeflag != tar.TypeReg || header.Size < 0 {
			return Manifest{}, nil, fmt.Errorf("package payload entry %d is invalid", i)
		}
		temp, err := os.CreateTemp(stage, "payload-")
		if err != nil {
			return Manifest{}, nil, fmt.Errorf("create staged payload: %w", err)
		}
		hash := sha256.New()
		n, copyErr := io.Copy(io.MultiWriter(temp, hash), io.LimitReader(tr, header.Size+1))
		if copyErr == nil && n != header.Size {
			copyErr = io.ErrUnexpectedEOF
		}
		if copyErr == nil && hex.EncodeToString(hash.Sum(nil)) != entry.SHA256 {
			copyErr = fmt.Errorf("SHA-256 mismatch for %q", entry.Path)
		}
		closeErr := temp.Close()
		if copyErr != nil || closeErr != nil {
			_ = os.Remove(temp.Name())
			return Manifest{}, nil, errors.Join(fmt.Errorf("stage %q: %w", entry.Path, copyErr), closeErr)
		}
		staged = append(staged, temp.Name())
	}
	if _, err := tr.Next(); err != io.EOF {
		return Manifest{}, nil, errors.New("package contains unexpected or trailing archive entries")
	}
	if uncompressed.remaining == 0 {
		return Manifest{}, nil, fmt.Errorf("uncompressed package exceeds %d bytes", maxPackageSize)
	}
	return manifest, staged, nil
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

type installedFile struct {
	target      string
	backup      string
	hadOriginal bool
}

func installFiles(root string, manifest Manifest, staged []string) ([]installedFile, error) {
	installed := make([]installedFile, 0, len(staged))
	for i, entry := range manifest.Files {
		target, err := safeTarget(root, entry.Path)
		if err != nil {
			return installed, errors.Join(fmt.Errorf("resolve destination %q: %w", entry.Path, err), rollback(installed))
		}
		dir := filepath.Dir(target)
		if err := mkdirSafe(root, filepath.Dir(entry.Path)); err != nil {
			return installed, errors.Join(fmt.Errorf("create destination directory for %q: %w", entry.Path, err), rollback(installed))
		}
		temp, err := os.CreateTemp(dir, ".mixpad-update-stage-")
		if err != nil {
			return installed, errors.Join(fmt.Errorf("stage destination %q: %w", entry.Path, err), rollback(installed))
		}
		copyFile, copyErr := os.Open(staged[i])
		if copyErr == nil {
			_, copyErr = io.Copy(temp, copyFile)
			copyErr = errors.Join(copyErr, copyFile.Close())
		}
		if copyErr == nil {
			copyErr = temp.Chmod(os.FileMode(entry.Mode))
		}
		if copyErr == nil {
			copyErr = temp.Sync()
		}
		tempPath := temp.Name()
		copyErr = errors.Join(copyErr, temp.Close())
		if copyErr != nil {
			_ = os.Remove(tempPath)
			return installed, errors.Join(fmt.Errorf("prepare destination %q: %w", entry.Path, copyErr), rollback(installed))
		}
		item := installedFile{target: target}
		info, err := os.Lstat(target)
		if err == nil {
			if !info.Mode().IsRegular() {
				_ = os.Remove(tempPath)
				return installed, errors.Join(fmt.Errorf("destination %q is not a regular file", entry.Path), rollback(installed))
			}
			backupFile, err := os.CreateTemp(dir, ".mixpad-update-backup-")
			if err != nil {
				_ = os.Remove(tempPath)
				return installed, errors.Join(fmt.Errorf("prepare backup for %q: %w", entry.Path, err), rollback(installed))
			}
			item.backup = backupFile.Name()
			if err := errors.Join(backupFile.Close(), os.Remove(item.backup)); err != nil {
				_ = os.Remove(tempPath)
				return installed, errors.Join(fmt.Errorf("prepare backup for %q: %w", entry.Path, err), rollback(installed))
			}
			if err := os.Rename(target, item.backup); err != nil {
				_ = os.Remove(tempPath)
				return installed, errors.Join(fmt.Errorf("back up %q: %w", entry.Path, err), rollback(installed))
			}
			item.hadOriginal = true
		} else if !errors.Is(err, os.ErrNotExist) {
			_ = os.Remove(tempPath)
			return installed, errors.Join(fmt.Errorf("inspect destination %q: %w", entry.Path, err), rollback(installed))
		}
		if err := os.Rename(tempPath, target); err != nil {
			if item.hadOriginal {
				_ = os.Rename(item.backup, target)
			}
			_ = os.Remove(tempPath)
			return installed, errors.Join(fmt.Errorf("install %q: %w", entry.Path, err), rollback(installed))
		}
		installed = append(installed, item)
	}
	return installed, nil
}

func rollback(installed []installedFile) error {
	var errs []error
	for i := len(installed) - 1; i >= 0; i-- {
		item := installed[i]
		if err := os.Remove(item.target); err != nil && !errors.Is(err, os.ErrNotExist) {
			errs = append(errs, fmt.Errorf("remove updated file %q: %w", item.target, err))
			continue
		}
		if item.hadOriginal {
			if err := os.Rename(item.backup, item.target); err != nil {
				errs = append(errs, fmt.Errorf("restore backup %q: %w", item.target, err))
			}
		}
	}
	return errors.Join(errs...)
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
		err := command.Run()
		if err != nil {
			return fmt.Errorf("restart %s services: %w", service, err)
		}
	}
	return nil
}

func validateManifestHeader(manifest Manifest) error {
	if strings.TrimSpace(manifest.Version) == "" || len(manifest.Version) > 128 {
		return errors.New("package version must be between 1 and 128 characters")
	}
	for _, service := range manifest.Restart {
		if service != "system" && service != "user" {
			return fmt.Errorf("unsupported restart target %q", service)
		}
	}
	return nil
}

func validateManifest(manifest Manifest) error {
	if err := validateManifestHeader(manifest); err != nil {
		return err
	}
	if len(manifest.Files) == 0 || len(manifest.Files) > maxFiles {
		return fmt.Errorf("manifest must contain between 1 and %d files", maxFiles)
	}
	seen := make(map[string]bool, len(manifest.Files))
	for _, file := range manifest.Files {
		if err := validateTargetPath(file.Path); err != nil {
			return err
		}
		if isReservedStatePath(file.Path) {
			return fmt.Errorf("destination %q is reserved for updater state", file.Path)
		}
		if seen[file.Path] {
			return fmt.Errorf("duplicate destination %q", file.Path)
		}
		seen[file.Path] = true
		if file.Mode > 0777 {
			return fmt.Errorf("invalid file mode for %q", file.Path)
		}
		if decoded, err := hex.DecodeString(file.SHA256); err != nil || len(decoded) != sha256.Size {
			return fmt.Errorf("invalid SHA-256 for %q", file.Path)
		}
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
	if err := validateManifest(manifest); err != nil {
		return Manifest{}, fmt.Errorf("validate installed update state: %w", err)
	}
	if manifest.PackageSHA256 != "" {
		decodedHash, err := hex.DecodeString(manifest.PackageSHA256)
		if err != nil || len(decodedHash) != sha256.Size {
			return Manifest{}, errors.New("installed update state has an invalid package SHA-256")
		}
	}
	canonical, err := json.Marshal(manifest)
	if err != nil || string(canonical) != string(data) {
		return Manifest{}, errors.New("installed update state is not canonical")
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
	filePath, err := safeTarget(root, target)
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

func writeReleaseMetadata(packagePath string, manifest Manifest, privateKey ed25519.PrivateKey) error {
	packageSHA256, err := PackageSHA256(packagePath)
	if err != nil {
		return fmt.Errorf("hash update package: %w", err)
	}
	payload := releasePayload{
		Version:       manifest.Version,
		PackageURL:    filepath.Base(packagePath),
		PackageSHA256: packageSHA256,
	}
	payloadData, err := json.Marshal(payload)
	if err != nil {
		return fmt.Errorf("encode release payload: %w", err)
	}
	release := ReleaseMetadata{
		Version:       payload.Version,
		PackageURL:    payload.PackageURL,
		PackageSHA256: payload.PackageSHA256,
	}
	if privateKey != nil {
		release.Signature = base64.StdEncoding.EncodeToString(ed25519.Sign(privateKey, payloadData))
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

func validateTargetPath(target string) error {
	if !path.IsAbs(target) || path.Clean(target) != target || strings.ContainsRune(target, '\\') {
		return fmt.Errorf("destination must be a clean absolute path: %q", target)
	}
	if !strings.HasPrefix(target, "/oem/") && !strings.HasPrefix(target, "/userdata/") {
		return fmt.Errorf("destination %q is outside the allowed /oem and /userdata trees", target)
	}
	for _, part := range strings.Split(strings.TrimPrefix(target, "/"), "/") {
		if part == "" || part == "." || part == ".." {
			return fmt.Errorf("invalid destination path %q", target)
		}
	}
	return nil
}

func safeTarget(root, target string) (string, error) {
	if err := validateTargetPath(target); err != nil {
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

func readPrivateKey(filePath string) (ed25519.PrivateKey, error) {
	data, err := os.ReadFile(filePath)
	if err != nil {
		return nil, fmt.Errorf("read signing key: %w", err)
	}
	block, _ := pem.Decode(data)
	if block == nil {
		return nil, errors.New("signing key is not PEM encoded")
	}
	key, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return nil, fmt.Errorf("parse signing key: %w", err)
	}
	privateKey, ok := key.(ed25519.PrivateKey)
	if !ok {
		return nil, errors.New("signing key is not Ed25519")
	}
	return privateKey, nil
}

func readPublicKey(filePath string) (ed25519.PublicKey, error) {
	data, err := os.ReadFile(filePath)
	if err != nil {
		return nil, fmt.Errorf("read trusted public key: %w", err)
	}
	block, _ := pem.Decode(data)
	if block == nil {
		return nil, errors.New("trusted public key is not PEM encoded")
	}
	key, err := x509.ParsePKIXPublicKey(block.Bytes)
	if err != nil {
		return nil, fmt.Errorf("parse trusted public key: %w", err)
	}
	publicKey, ok := key.(ed25519.PublicKey)
	if !ok {
		return nil, errors.New("trusted public key is not Ed25519")
	}
	return publicKey, nil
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

func writeExclusive(filePath string, data []byte, mode os.FileMode) error {
	if err := os.MkdirAll(filepath.Dir(filePath), 0700); err != nil {
		return err
	}
	file, err := os.OpenFile(filePath, os.O_CREATE|os.O_EXCL|os.O_WRONLY, mode)
	if err != nil {
		return err
	}
	if _, err := file.Write(data); err != nil {
		file.Close()
		_ = os.Remove(filePath)
		return err
	}
	if err := file.Sync(); err != nil {
		file.Close()
		_ = os.Remove(filePath)
		return err
	}
	return file.Close()
}
