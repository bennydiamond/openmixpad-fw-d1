package updatepkg

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

// ReleasesURL lists the firmware's releases. Without a token GitHub allows 60 requests an hour from one address.
const ReleasesURL = "https://api.github.com/repos/bennydiamond/openmixpad-fw-d1/releases?per_page=30"

const maxReleaseListBytes = 2 << 20

// PublishedRelease is a release that can be installed: it has the descriptor of the full package.
type PublishedRelease struct {
	Version       string
	DescriptorURL string
	Published     time.Time
}

var (
	releaseVersion = regexp.MustCompile(`^(\d+)\.(\d+)\.(\d+)(?:-(beta|rc)\.(\d+))?$`)
	// A package built outside the release workflow is labelled with its build time, in UTC.
	buildStamp = regexp.MustCompile(`^\d{4}\.\d{2}\.\d{2}-\d{6}$`)
)

// releaseKey orders 2026.12.3-beta.1, -rc.1 and 2026.12.3; ok is false for anything else.
func releaseKey(version string) (key []int, ok bool) {
	m := releaseVersion.FindStringSubmatch(version)
	if m == nil {
		return nil, false
	}
	stage := map[string]int{"beta": 0, "rc": 1, "": 2}[m[4]]
	for _, part := range []string{m[1], m[2], m[3]} {
		n, err := strconv.Atoi(part)
		if err != nil {
			return nil, false
		}
		key = append(key, n)
	}
	n, _ := strconv.Atoi(m[5])
	return append(key, stage, n), true
}

// NewerRelease tells whether release is an update for a device that runs installed.
func NewerRelease(installed string, release PublishedRelease) bool {
	if buildStamp.MatchString(installed) {
		built, err := time.Parse("2006.01.02-150405", installed)
		return err == nil && release.Published.After(built)
	}
	current, ok := releaseKey(installed)
	latest, latestOK := releaseKey(release.Version)
	return ok && latestOK && slices.Compare(latest, current) > 0
}

// LatestRelease reads the list at url and returns the highest version of the channel: stable releases only,
// or with beta the pre-releases too.
func LatestRelease(url string, beta bool) (PublishedRelease, error) {
	client := &http.Client{Timeout: 20 * time.Second, Transport: updateTransport()}
	request, err := http.NewRequest(http.MethodGet, url, nil)
	if err != nil {
		return PublishedRelease{}, fmt.Errorf("create release list request: %w", err)
	}
	request.Header.Set("Accept", "application/vnd.github+json")
	response, err := client.Do(request)
	if err != nil {
		return PublishedRelease{}, fmt.Errorf("fetch release list: %w", err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return PublishedRelease{}, fmt.Errorf("fetch release list: server returned %s", response.Status)
	}
	var list []struct {
		Tag        string    `json:"tag_name"`
		Draft      bool      `json:"draft"`
		Prerelease bool      `json:"prerelease"`
		Published  time.Time `json:"published_at"`
		Assets     []struct {
			Name string `json:"name"`
			URL  string `json:"browser_download_url"`
		} `json:"assets"`
	}
	if err := json.NewDecoder(io.LimitReader(response.Body, maxReleaseListBytes)).Decode(&list); err != nil {
		return PublishedRelease{}, fmt.Errorf("decode release list: %w", err)
	}
	var best PublishedRelease
	var bestKey []int
	for _, r := range list {
		key, ok := releaseKey(strings.TrimPrefix(r.Tag, "v"))
		if !ok || r.Draft || (r.Prerelease && !beta) || (bestKey != nil && slices.Compare(key, bestKey) <= 0) {
			continue
		}
		for _, asset := range r.Assets {
			if asset.Name == "openmixpad-"+r.Tag+"-full.json" {
				best = PublishedRelease{Version: strings.TrimPrefix(r.Tag, "v"), DescriptorURL: asset.URL, Published: r.Published}
				bestKey = key
			}
		}
	}
	if bestKey == nil {
		return PublishedRelease{}, errors.New("no installable release in the list")
	}
	return best, nil
}
