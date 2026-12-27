package webd

import (
	"context"
	"errors"
	"net/http"
	"os"
	"time"

	"mixpad/internal/updatepkg"
)

// The device's own look for a newer release: regularly with system.update_check on (off by default), and when someone
// asks for it in the web console.
const (
	updateCheckFirst = 30 * time.Second // leaves the network time to come up
	updateCheckEvery = 3 * time.Hour
	updateCheckRetry = 5 * time.Minute
)

// updateCheckSettings reads whether to look for releases, and on which channel.
func (s *Server) updateCheckSettings() (enabled, beta bool) {
	if s.dev == nil {
		return false, false
	}
	vals, ok := s.dev.GetConfigNamespace("system")
	if !ok {
		return false, false
	}
	return vals["update_check"] == "true", vals["update_beta"] == "true"
}

// refreshFoundRelease looks once, if the setting allows it. A failed look keeps what was found before.
func (s *Server) refreshFoundRelease() error {
	enabled, beta := s.updateCheckSettings()
	if !enabled {
		return nil
	}
	return s.lookForRelease(beta, false)
}

// lookForRelease looks once on a channel. byHand: someone asked, and the regular check is off.
func (s *Server) lookForRelease(beta, byHand bool) error {
	url := s.o.ReleasesURL
	if url == "" {
		url = updatepkg.ReleasesURL
	}
	release, err := updatepkg.LatestRelease(url, beta)
	if err != nil {
		return err
	}
	s.foundMu.Lock()
	defer s.foundMu.Unlock()
	s.found, s.foundBeta, s.foundByHand = &release, beta, byHand
	return nil
}

// foundUpdate is the release to announce: nil when it was found by a regular check that is now off, or
// on the other channel, or when it is not newer than what is installed.
func (s *Server) foundUpdate(installed string) *updatepkg.PublishedRelease {
	enabled, beta := s.updateCheckSettings()
	s.foundMu.Lock()
	defer s.foundMu.Unlock()
	if s.found == nil || (!enabled && !s.foundByHand) || s.foundBeta != beta || !updatepkg.NewerRelease(installed, *s.found) {
		return nil
	}
	release := *s.found
	return &release
}

// handleUpdateLatest (POST /api/update/latest) looks for a newer release now, whether or not the regular check is on.
func (s *Server) handleUpdateLatest(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	manifest, err := updatepkg.InstalledManifest(s.o.UpdateRoot)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	enabled, beta := s.updateCheckSettings()
	if err := s.lookForRelease(beta, !enabled); err != nil {
		s.o.Log.Printf("warning: check for a new release: %v", err)
		writeError(w, http.StatusBadGateway, err.Error())
		return
	}
	version := ""
	if found := s.foundUpdate(manifest.Version); found != nil {
		version = found.Version
	}
	if s.dev != nil {
		s.showUpdateNotice()
	}
	writeJSON(w, http.StatusOK, map[string]any{"found_version": version, "current_version": manifest.Version})
}

// showUpdateNotice keeps the drawer's notice in step with what was found, the settings and what is installed. There is
// none with the regular check off: a release found by hand shows only in the web console.
// It is repeated every minute, so a restarted mixpad_uid gets it again.
func (s *Server) showUpdateNotice() {
	version := ""
	enabled, _ := s.updateCheckSettings()
	if manifest, err := updatepkg.InstalledManifest(s.o.UpdateRoot); err == nil && enabled {
		if found := s.foundUpdate(manifest.Version); found != nil {
			version = found.Version
		}
	}
	s.dev.SetUpdateNotice(version)
}

// wakeUpdateCheck is called when the system settings change; it looks again only if one of the two it uses did.
func (s *Server) wakeUpdateCheck() {
	select {
	case s.updateCheckWake <- struct{}{}:
	default:
	}
}

func (s *Server) startUpdateCheck(ctx context.Context) {
	if s.dev == nil {
		return
	}
	go func() {
		enabled, beta := s.updateCheckSettings()
		timer := time.NewTimer(updateCheckFirst)
		defer timer.Stop()
		resend := time.NewTicker(time.Minute)
		defer resend.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-resend.C:
				s.showUpdateNotice()
				continue
			case <-s.updateCheckWake:
				nowEnabled, nowBeta := s.updateCheckSettings()
				if nowEnabled == enabled && nowBeta == beta {
					continue
				}
				enabled, beta = nowEnabled, nowBeta
				s.showUpdateNotice() // drop at once what the new settings no longer allow
			case <-timer.C:
				enabled, beta = s.updateCheckSettings()
			}
			next := updateCheckEvery
			if err := s.refreshFoundRelease(); err != nil {
				s.o.Log.Printf("warning: check for a new release: %v", err)
				next = updateCheckRetry
			}
			s.showUpdateNotice()
			timer.Reset(next)
		}
	}()
}
