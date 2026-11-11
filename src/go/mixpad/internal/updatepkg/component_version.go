package updatepkg

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
)

var (
	semverPattern  = regexp.MustCompile(`^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-((0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)(\.(0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*))*))?$`)
	gitHashPattern = regexp.MustCompile(`^[0-9a-fA-F]{7,40}$`)
)

type BuildMetadata struct {
	GitHash string
	Dirty   bool
}

func ComponentVersion(specPath, component string, metadata BuildMetadata) (string, error) {
	specData, err := os.ReadFile(specPath)
	if err != nil {
		return "", fmt.Errorf("read package spec: %w", err)
	}
	var spec PackageSpec
	if err := json.Unmarshal(specData, &spec); err != nil {
		return "", fmt.Errorf("parse package spec: %w", err)
	}
	var baseVersion string
	for _, file := range spec.Files {
		if file.Component != component {
			continue
		}
		if baseVersion != "" && file.Version != baseVersion {
			return "", fmt.Errorf("component %q has conflicting base versions", component)
		}
		baseVersion = file.Version
	}
	if baseVersion == "" {
		return "", fmt.Errorf("component %q has no version in %s", component, specPath)
	}
	if metadata.GitHash == "" {
		metadata, err = CurrentBuildMetadata(filepath.Dir(specPath))
		if err != nil {
			return "", err
		}
	}
	return FormatComponentVersion(baseVersion, metadata)
}

func InstalledComponentVersion(root, component string) (string, error) {
	manifest, err := InstalledManifest(root)
	if err != nil {
		return "", err
	}
	var version string
	for _, file := range manifest.Files {
		if file.Component != component {
			continue
		}
		if version != "" && file.Version != version {
			return "", fmt.Errorf("installed component %q has conflicting versions", component)
		}
		version = file.Version
	}
	if version == "" {
		return "", fmt.Errorf("installed component %q has no recorded version", component)
	}
	return version, nil
}

func CurrentBuildMetadata(directory string) (BuildMetadata, error) {
	root, err := gitOutput(directory, "rev-parse", "--show-toplevel")
	if err != nil {
		return BuildMetadata{}, fmt.Errorf("find Git repository: %w", err)
	}
	hash, err := gitOutput(root, "rev-parse", "--short=12", "HEAD")
	if err != nil {
		return BuildMetadata{}, fmt.Errorf("read Git commit: %w", err)
	}
	status, err := exec.Command("git", "-C", root, "status", "--porcelain", "--untracked-files=normal").Output()
	if err != nil {
		return BuildMetadata{}, fmt.Errorf("read Git worktree status: %w", err)
	}
	return BuildMetadata{GitHash: hash, Dirty: len(status) != 0}, nil
}

func FormatComponentVersion(baseVersion string, metadata BuildMetadata) (string, error) {
	if !semverPattern.MatchString(baseVersion) {
		return "", fmt.Errorf("invalid component SemVer %q", baseVersion)
	}
	if metadata.GitHash == "" {
		return baseVersion, nil
	}
	if !gitHashPattern.MatchString(metadata.GitHash) {
		return "", fmt.Errorf("invalid Git hash %q", metadata.GitHash)
	}
	version := baseVersion + "+g" + strings.ToLower(metadata.GitHash)
	if metadata.Dirty {
		version += ".dirty"
	}
	return version, nil
}

func gitOutput(directory string, args ...string) (string, error) {
	commandArgs := append([]string{"-C", directory}, args...)
	output, err := exec.Command("git", commandArgs...).Output()
	if err != nil {
		return "", err
	}
	value := strings.TrimSpace(string(output))
	if value == "" {
		return "", errors.New("Git returned empty output")
	}
	return value, nil
}
