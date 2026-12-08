package btd

import "slices"

// Devices returns the passive nearby-device table held in btproxy's RAM.
func (s *Supervisor) Devices() DevicesSnapshot {
	s.mu.Lock()
	running := s.proc != nil && !s.stopping && s.state == StateRunning
	s.mu.Unlock()

	var nearby []NearbyDevice
	if running {
		if seen, err := s.host.SeenDevices(); err == nil {
			nearby = seen
		}
	}
	if nearby == nil {
		nearby = []NearbyDevice{}
	}
	return DevicesSnapshot{Nearby: nearby}
}

func (s *Supervisor) syncAdvFilter() {
	if s.appliedAdvKnown && s.appliedAdvDeny == s.settings.AdvDeny && s.appliedAdvDenyRandom == s.settings.AdvDenyRandom {
		return
	}
	if err := s.host.SetAdvFilter(s.settings.AdvDeny, s.settings.AdvDenyRandom); err != nil {
		s.log.Printf("btproxy adv filter: %v", err)
		return
	}
	s.appliedAdvDeny = s.settings.AdvDeny
	s.appliedAdvDenyRandom = s.settings.AdvDenyRandom
	s.appliedAdvKnown = true
}

func argsWithoutAdvFilter(args []string) []string {
	out := make([]string, 0, len(args))
	for i := 0; i < len(args); i++ {
		if args[i] == "-adv-deny" {
			i++ // skip flag value too
			continue
		}
		if args[i] == "-adv-deny-random" {
			continue
		}
		out = append(out, args[i])
	}
	return slices.Clip(out)
}
