package btd

import (
	"fmt"
	"log"
	"slices"
	"sync"
	"time"
)

// Host is the device as the supervisor sees it; tests replace it.
type Host interface {
	WiFiMode() string // the mode in /tmp/wifi_setup_state; "" when unknown
	ImprovActive() bool
	BluetoothdRunning() bool
	Facts() Facts
	RadioUp() error // hci0 up, with any advertising Improv left behind switched off
	RadioDown() error
	SetOwner(owner string) // /tmp/bt_owner: "btproxy <pid>", or "" when nobody holds the radio
	EnsureKey() error      // the API encryption key file, made once
	ProxyStatus(now time.Time) (ProxyStatus, bool)
	SetScanProfile(intervalMS, windowMS int, paused bool) error
	SetAdvFilter(advDeny string, advDenyRandom bool) error
	SeenDevices() ([]NearbyDevice, error)
}

// Runner starts btproxy; tests replace it.
type Runner interface {
	Start(args []string) (Proc, error)
}

// Proc is a running btproxy.
type Proc interface {
	Pid() int
	Done() <-chan struct{} // closed when it has exited
	Err() error            // its exit, once Done is closed
	Terminate()            // SIGTERM: it drops its connections and sends mDNS goodbyes
	Kill()
}

// Supervisor runs btproxy by the rules of the design's §6. Step is called every second and whenever something
// changes; all the decisions are in it, with the time passed in, so that tests can drive it.
type Supervisor struct {
	host   Host
	runner Runner
	paths  Paths
	log    *log.Logger

	mu       sync.Mutex
	settings Settings
	known    bool // settings received from mixpad_configd

	mode      string
	modeSince time.Time

	proc      Proc
	args      []string
	startedAt time.Time
	stopping  bool
	stopAt    time.Time // when SIGTERM was sent

	backoff   time.Duration
	nextStart time.Time
	restarts  uint32
	lastError string

	state, detail string
	improv        bool // BLE Improv holds its lock
	status        ProxyStatus
	statusOK      bool

	pressures            map[string]pressureEntry
	effPressure          string
	effReason            string
	stepDownAt           time.Time
	stepDownTarget       string
	stepDownReason       string
	pausedSince          time.Time
	appliedProfile       scanProfile
	appliedKnown         bool
	appliedAdvDeny       string
	appliedAdvDenyRandom bool
	appliedAdvKnown      bool
}

type pressureEntry struct {
	level  string
	reason string
}

type scanProfile struct {
	intervalMS int
	windowMS   int
	paused     bool
}

// NewSupervisor makes a supervisor that starts nothing until it has settings.
func NewSupervisor(h Host, r Runner, p Paths, l *log.Logger) *Supervisor {
	return &Supervisor{host: h, runner: r, paths: p, log: l, backoff: backoffFirst, state: StateOff,
		detail: "no settings yet", pressures: map[string]pressureEntry{}, effPressure: PressureNormal}
}

// Apply takes new settings. A change that alters btproxy's flags restarts it at the next Step.
func (s *Supervisor) Apply(st Settings) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.settings, s.known = st, true
}

// SetRadioPressure records a consumer's radio pressure level ("normal", "elevated", "critical").
func (s *Supervisor) SetRadioPressure(source, level, reason string) {
	if source == "" {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.pressures == nil {
		s.pressures = map[string]pressureEntry{}
	}
	switch level {
	case PressureElevated, PressureCritical:
		s.pressures[source] = pressureEntry{level: level, reason: reason}
	default:
		delete(s.pressures, source)
	}
}

// Step brings btproxy in line with the settings and the radio's owner, and reports whether the published state
// changed.
func (s *Supervisor) Step(now time.Time) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	before := s.snapshotKey()

	s.updatePressure(now)
	if m := s.host.WiFiMode(); m != s.mode || s.modeSince.IsZero() {
		s.mode, s.modeSince = m, now
	}
	s.reap(now)
	s.improv = s.host.ImprovActive()
	want, state, detail := s.wanted(now)

	switch {
	case s.proc != nil && s.stopping:
		if now.Sub(s.stopAt) >= stopGrace {
			s.log.Printf("btproxy (pid %d) did not stop within %v: killing it", s.proc.Pid(), stopGrace)
			s.proc.Kill()
		}
	case s.proc != nil && !want:
		s.stop(now, detail)
	case s.proc != nil:
		if args := s.buildArgs(); !slices.Equal(argsWithoutAdvFilter(args), argsWithoutAdvFilter(s.args)) {
			s.stop(now, "settings changed")
			s.nextStart = now // an intended stop: restart without back-off
		}
	case want && now.Before(s.nextStart):
		state, detail = StateRestarting, fmt.Sprintf("after %s, again in %ds", s.lastError,
			int(s.nextStart.Sub(now).Seconds()+0.999))
	case want:
		s.start(now)
	}

	if s.proc != nil {
		s.status, s.statusOK = s.host.ProxyStatus(now)
		switch {
		case s.stopping:
			state = StateStopping
		case s.statusOK && s.status.ScanFailed:
			state, detail = StateRunning, "scanning failed"
		case s.statusOK && s.status.Clients > 0:
			state, detail = StateRunning, "Home Assistant connected"
		case s.statusOK:
			state, detail = StateRunning, "waiting for Home Assistant"
		default:
			state, detail = StateStarting, "starting"
		}
		if !s.stopping && s.statusOK {
			s.syncScanProfile(now)
			s.syncAdvFilter()
		}
	} else {
		s.status, s.statusOK = ProxyStatus{}, false
		s.appliedKnown = false
		s.appliedAdvKnown = false
		s.pausedSince = time.Time{}
	}
	s.state, s.detail = state, detail
	return s.snapshotKey() != before
}

// wanted says whether btproxy should run, and if not, why.
func (s *Supervisor) wanted(now time.Time) (bool, string, string) {
	switch {
	case !s.known:
		return false, StateOff, "no settings yet"
	case !s.settings.Enabled:
		return false, StateOff, "off"
	case s.mode != "sta":
		return false, StateWaitWiFi, "Wi-Fi mode " + orUnknown(s.mode)
	case now.Sub(s.modeSince) < staSettle:
		return false, StateWaitWiFi, "Wi-Fi just connected"
	case s.improv:
		return false, StateImprov, "Wi-Fi setup in progress (Improv)"
	case s.host.BluetoothdRunning():
		return false, StateBluetoothd, "bluetoothd is running"
	}
	return true, StateStarting, "starting"
}

func orUnknown(m string) string {
	if m == "" {
		return "unknown"
	}
	return m
}

func (s *Supervisor) buildArgs() []string {
	return Args(s.settings, s.host.Facts(), s.paths)
}

func (s *Supervisor) start(now time.Time) {
	if err := s.host.EnsureKey(); err != nil {
		s.failed(now, fmt.Sprintf("encryption key: %v", err))
		return
	}
	if err := s.host.RadioUp(); err != nil {
		s.failed(now, fmt.Sprintf("hci0 up: %v", err))
		_ = s.host.RadioDown()
		return
	}
	args := s.buildArgs()
	p, err := s.runner.Start(args)
	if err != nil {
		s.failed(now, fmt.Sprintf("start: %v", err))
		_ = s.host.RadioDown()
		return
	}
	s.proc, s.args, s.startedAt, s.stopping = p, args, now, false
	s.appliedAdvDeny, s.appliedAdvDenyRandom, s.appliedAdvKnown = s.settings.AdvDeny, s.settings.AdvDenyRandom, true
	s.host.SetOwner(fmt.Sprintf("btproxy %d", p.Pid()))
	s.log.Printf("btproxy started (pid %d): %v", p.Pid(), args)
}

func (s *Supervisor) stop(now time.Time, why string) {
	s.log.Printf("stopping btproxy (pid %d): %s", s.proc.Pid(), why)
	s.proc.Terminate()
	s.stopping, s.stopAt = true, now
}

// reap handles a btproxy that has exited: asked to, or not.
func (s *Supervisor) reap(now time.Time) {
	if s.proc == nil {
		return
	}
	select {
	case <-s.proc.Done():
	default:
		return
	}
	pid, err, intended := s.proc.Pid(), s.proc.Err(), s.stopping
	s.proc, s.args, s.stopping = nil, nil, false
	s.appliedKnown = false
	s.appliedAdvKnown = false
	s.pausedSince = time.Time{}
	if err := s.host.RadioDown(); err != nil {
		s.log.Printf("hci0 down: %v", err)
	}
	s.host.SetOwner("")
	if intended {
		s.log.Printf("btproxy (pid %d) stopped", pid)
		return
	}
	if now.Sub(s.startedAt) >= stableUptime {
		s.backoff = backoffFirst
	}
	s.failed(now, fmt.Sprintf("btproxy exited (%v)", err))
}

// failed schedules the next start after the back-off, which doubles up to backoffMax.
func (s *Supervisor) failed(now time.Time, why string) {
	s.lastError = why
	s.restarts++
	s.nextStart = now.Add(s.backoff)
	s.log.Printf("%s; next start in %v", why, s.backoff)
	s.backoff = min(s.backoff*2, backoffMax)
}

// Shutdown stops btproxy and releases the radio, waiting up to stopGrace before killing it.
func (s *Supervisor) Shutdown() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.proc == nil {
		return
	}
	if !s.stopping {
		s.proc.Terminate()
	}
	select {
	case <-s.proc.Done():
	case <-time.After(stopGrace):
		s.proc.Kill()
		<-s.proc.Done()
	}
	s.proc = nil
	_ = s.host.RadioDown()
	s.host.SetOwner("")
}

// Status is the published state.
type Status struct {
	State, Detail       string
	RadioOwner          string
	Enabled             bool
	Pid                 int
	HAClients           int
	Connections         int
	Slots               int
	AdvertRate          float64
	ScanFailed          bool
	Restarts            uint32
	LastError           string
	Version             string
	RadioPressure       string
	RadioPressureReason string
	ScanReduced         bool
	ScanPaused          bool
}

// Status returns the published state.
func (s *Supervisor) Status() Status {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.statusLocked()
}

func (s *Supervisor) statusLocked() Status {
	pressure := s.effPressure
	if pressure == "" {
		pressure = PressureNormal
	}
	_, reduced, paused := s.desiredProfile(time.Now())
	if s.appliedKnown {
		paused = s.appliedProfile.paused
		baseWin := scanWindowMS(s.settings.ScanWindowPct)
		reduced = !paused && (s.appliedProfile.intervalMS != 320 || s.appliedProfile.windowMS < baseWin)
	}
	st := Status{State: s.state, Detail: s.detail, Enabled: s.known && s.settings.Enabled, Slots: s.settings.Slots,
		Restarts: s.restarts, LastError: s.lastError, RadioPressure: pressure,
		RadioPressureReason: s.effReason, ScanReduced: reduced, ScanPaused: paused}
	switch {
	case s.proc != nil:
		st.RadioOwner, st.Pid = OwnerBTProxy, s.proc.Pid()
	case s.improv:
		st.RadioOwner = OwnerImprov
	default:
		st.RadioOwner = OwnerNone
	}
	if s.statusOK {
		st.HAClients, st.Connections = s.status.Clients, s.status.Connections
		st.AdvertRate, st.ScanFailed = s.status.AdvertRate, s.status.ScanFailed
		st.Version = s.status.Version
	}
	return st
}

// snapshotKey is what a change of the published state is measured by; the advertisement rate moves all the time
// and is left out, so that it is sent with the next real change or read on demand.
func (s *Supervisor) snapshotKey() Status {
	st := s.statusLocked()
	st.AdvertRate = 0
	return st
}
