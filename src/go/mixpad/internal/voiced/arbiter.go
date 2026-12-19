package voiced

import "sync"

// Priority levels from docs/architecture/ha_voice_satellite_design.md §2.
// Lower numeric value = higher priority.
type Priority int

const (
	PriorityCriticalNotify Priority = 1 // Critical HA notifications / safety alerts (speaker)
	PriorityIntercom       Priority = 2 // Future Two-Way Camera / Whole-House Intercom (mic + speaker)
	PriorityVoiceSession   Priority = 3 // Active Voice Satellite session (mic + speaker)
	PriorityBackground     Priority = 4 // Normal chimes / TTS / local media (speaker)
	PriorityWakeListener   Priority = 5 // Passive always-on wake-word listener (mic)
)

// Arbiter coordinates microphone and speaker ownership across priorities 1..5.
type Arbiter struct {
	mu           sync.Mutex
	activeMic    Priority
	activeSpk    Priority
	mediaPaused  bool
	onPauseMedia func(paused bool)
}

// NewArbiter creates a new priority arbiter.
func NewArbiter(onPauseMedia func(paused bool)) *Arbiter {
	return &Arbiter{
		onPauseMedia: onPauseMedia,
	}
}

// AcquireMic attempts to claim the microphone at priority p.
// Returns true if granted (no higher-priority owner holds the mic).
func (a *Arbiter) AcquireMic(p Priority) bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.activeMic != 0 && a.activeMic < p {
		return false
	}
	a.activeMic = p
	return true
}

// ReleaseMic releases the microphone if currently held by priority p.
func (a *Arbiter) ReleaseMic(p Priority) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.activeMic == p {
		a.activeMic = 0
	}
}

// AcquireSpeaker attempts to claim the speaker at priority p.
// If VoiceSession or Intercom preempts Background, onPauseMedia(true) is invoked once.
func (a *Arbiter) AcquireSpeaker(p Priority) bool {
	a.mu.Lock()
	var pauseCB func(bool)
	if a.activeSpk != 0 && a.activeSpk < p {
		a.mu.Unlock()
		return false
	}
	if p <= PriorityVoiceSession && !a.mediaPaused && a.onPauseMedia != nil {
		a.mediaPaused = true
		pauseCB = a.onPauseMedia
	}
	a.activeSpk = p
	a.mu.Unlock()
	if pauseCB != nil {
		pauseCB(true)
	}
	return true
}

// ReleaseSpeaker releases the speaker if held by p, and restores background media if paused.
func (a *Arbiter) ReleaseSpeaker(p Priority) {
	a.mu.Lock()
	var resumeCB func(bool)
	if a.activeSpk == p {
		a.activeSpk = 0
	}
	if a.activeSpk == 0 && a.mediaPaused && a.onPauseMedia != nil {
		a.mediaPaused = false
		resumeCB = a.onPauseMedia
	}
	a.mu.Unlock()
	if resumeCB != nil {
		resumeCB(false)
	}
}

// Owners returns the current (micPriority, speakerPriority) owners (0 = idle).
func (a *Arbiter) Owners() (Priority, Priority) {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.activeMic, a.activeSpk
}
