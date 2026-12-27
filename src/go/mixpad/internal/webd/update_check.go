package webd

import (
	"context"
	"time"

	"mixpad/internal/updatepkg"
)

// The device's own look for a newer release, made only with system.update_check on (off by default).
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
	s.found, s.foundBeta = &release, beta
	return nil
}

// foundUpdate is the release to announce: nil with the check off, when it was found on the other channel, or
// when it is not newer than what is installed.
func (s *Server) foundUpdate(installed string) *updatepkg.PublishedRelease {
	enabled, beta := s.updateCheckSettings()
	s.foundMu.Lock()
	defer s.foundMu.Unlock()
	if !enabled || s.found == nil || s.foundBeta != beta || !updatepkg.NewerRelease(installed, *s.found) {
		return nil
	}
	release := *s.found
	return &release
}

// showUpdateNotice keeps the drawer's notice in step with what was found, the settings and what is installed.
// It is repeated every minute, so a restarted mixpad_uid gets it again.
func (s *Server) showUpdateNotice() {
	version := ""
	if manifest, err := updatepkg.InstalledManifest(s.o.UpdateRoot); err == nil {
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
