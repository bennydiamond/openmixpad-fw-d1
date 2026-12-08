package btd

import (
	"sort"
	"time"
)

func pressureRank(level string) int {
	switch level {
	case PressureElevated:
		return 1
	case PressureCritical:
		return 2
	default:
		return 0
	}
}

// highestPressure returns the highest active pressure level and a deterministic reason.
func (s *Supervisor) highestPressure() (string, string) {
	bestLevel := PressureNormal
	bestRank := 0
	var bestReason string
	var sources []string
	for k := range s.pressures {
		sources = append(sources, k)
	}
	sort.Strings(sources)
	for _, k := range sources {
		e := s.pressures[k]
		if r := pressureRank(e.level); r > bestRank {
			bestRank = r
			bestLevel = e.level
			bestReason = e.reason
		}
	}
	return bestLevel, bestReason
}

// updatePressure applies the highest active radio pressure immediately on increase, and delays stepping down
// by leaveDelay (5 s) so brief gaps between media tracks do not restart scanning.
func (s *Supervisor) updatePressure(now time.Time) {
	if s.effPressure == "" {
		s.effPressure = PressureNormal
	}
	target, reason := s.highestPressure()
	targetRank := pressureRank(target)
	curRank := pressureRank(s.effPressure)

	switch {
	case targetRank >= curRank:
		s.effPressure = target
		s.effReason = reason
		s.stepDownAt = time.Time{}
		s.stepDownTarget = ""
		s.stepDownReason = ""
	case s.stepDownAt.IsZero() || s.stepDownTarget != target:
		s.stepDownAt = now.Add(leaveDelay)
		s.stepDownTarget = target
		s.stepDownReason = reason
	case !now.Before(s.stepDownAt):
		s.effPressure = target
		s.effReason = reason
		s.stepDownAt = time.Time{}
		s.stepDownTarget = ""
		s.stepDownReason = ""
	}
}

// desiredProfile computes the scan profile for the current settings and effective radio pressure.
func (s *Supervisor) desiredProfile(now time.Time) (prof scanProfile, reduced, paused bool) {
	baseWin := scanWindowMS(s.settings.ScanWindowPct)
	base := scanProfile{intervalMS: 320, windowMS: baseWin}
	policy := s.settings.CoexPolicy
	if policy == "" {
		policy = "reduce"
	}
	if policy == "ignore" {
		return base, false, false
	}

	switch s.effPressure {
	case PressureElevated:
		cap9 := scanWindowMS(9)
		if baseWin > cap9 {
			return scanProfile{intervalMS: 320, windowMS: cap9}, true, false
		}
		return base, false, false
	case PressureCritical:
		if policy == "pause" {
			if s.pausedSince.IsZero() {
				s.pausedSince = now
			}
			if now.Sub(s.pausedSince) < pauseFallback {
				return scanProfile{intervalMS: 320, windowMS: baseWin, paused: true}, false, true
			}
		}
		// Critical reduce (or pause > 10 min fallback): 2% (1280ms / 30ms).
		return scanProfile{intervalMS: 1280, windowMS: 30}, true, false
	default:
		return base, false, false
	}
}

func (s *Supervisor) syncScanProfile(now time.Time) {
	if s.effPressure != PressureCritical || s.settings.CoexPolicy != "pause" {
		s.pausedSince = time.Time{}
	}
	desired, _, _ := s.desiredProfile(now)
	base := scanProfile{intervalMS: 320, windowMS: scanWindowMS(s.settings.ScanWindowPct)}
	if !s.appliedKnown && desired == base {
		s.appliedProfile = desired
		s.appliedKnown = true
		return
	}
	if s.appliedKnown && s.appliedProfile == desired {
		return
	}
	if err := s.host.SetScanProfile(desired.intervalMS, desired.windowMS, desired.paused); err != nil {
		s.log.Printf("btproxy set_scan: %v", err)
		return
	}
	s.appliedProfile = desired
	s.appliedKnown = true
}
