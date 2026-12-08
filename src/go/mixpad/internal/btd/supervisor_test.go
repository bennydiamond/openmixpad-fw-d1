package btd

import (
	"errors"
	"io"
	"log"
	"slices"
	"strings"
	"testing"
	"time"
)

type fakeHost struct {
	mode       string
	improv     bool
	bluetoothd bool
	radioErr   error
	radio      []string // "up", "down"
	owner      string
	status     ProxyStatus
	statusOK   bool
	profiles   []scanProfile
	advFilters []string
	seen       []NearbyDevice
}

func (h *fakeHost) WiFiMode() string        { return h.mode }
func (h *fakeHost) ImprovActive() bool      { return h.improv }
func (h *fakeHost) BluetoothdRunning() bool { return h.bluetoothd }
func (h *fakeHost) Facts() Facts            { return Facts{Hostname: "MixPad-Kitchen", MAC: "aa:bb:cc:dd:ee:ff"} }
func (h *fakeHost) RadioUp() error {
	h.radio = append(h.radio, "up")
	return h.radioErr
}
func (h *fakeHost) RadioDown() error                          { h.radio = append(h.radio, "down"); return nil }
func (h *fakeHost) SetOwner(o string)                         { h.owner = o }
func (h *fakeHost) EnsureKey() error                          { return nil }
func (h *fakeHost) ProxyStatus(time.Time) (ProxyStatus, bool) { return h.status, h.statusOK }
func (h *fakeHost) SetScanProfile(intervalMS, windowMS int, paused bool) error {
	h.profiles = append(h.profiles, scanProfile{intervalMS: intervalMS, windowMS: windowMS, paused: paused})
	return nil
}
func (h *fakeHost) SetAdvFilter(advDeny string, _ bool) error {
	h.advFilters = append(h.advFilters, advDeny)
	return nil
}
func (h *fakeHost) SeenDevices() ([]NearbyDevice, error) {
	return slices.Clone(h.seen), nil
}

type fakeProc struct {
	pid        int
	done       chan struct{}
	err        error
	terminated bool
	killed     bool
}

func (p *fakeProc) Pid() int              { return p.pid }
func (p *fakeProc) Done() <-chan struct{} { return p.done }
func (p *fakeProc) Err() error            { return p.err }
func (p *fakeProc) Terminate()            { p.terminated = true }
func (p *fakeProc) Kill()                 { p.killed = true; p.exit(errors.New("killed")) }
func (p *fakeProc) exit(err error) {
	p.err = err
	close(p.done)
}

type fakeRunner struct {
	started []*fakeProc
	args    [][]string
}

func (r *fakeRunner) Start(args []string) (Proc, error) {
	p := &fakeProc{pid: 100 + len(r.started), done: make(chan struct{})}
	r.started = append(r.started, p)
	r.args = append(r.args, args)
	return p, nil
}

func (r *fakeRunner) last() *fakeProc { return r.started[len(r.started)-1] }

// rig is a supervisor on a fake device and a clock the test moves.
type rig struct {
	t   *testing.T
	h   *fakeHost
	r   *fakeRunner
	s   *Supervisor
	now time.Time
}

func newRig(t *testing.T) *rig {
	h, r := &fakeHost{mode: "sta"}, &fakeRunner{}
	s := NewSupervisor(h, r, Paths{KeyFile: "/k", BondDir: "/b", StatusFile: "/s"}, log.New(io.Discard, "", 0))
	return &rig{t: t, h: h, r: r, s: s, now: time.Unix(1_000_000, 0)}
}

// at moves the clock by d and steps.
func (g *rig) at(d time.Duration) Status {
	g.now = g.now.Add(d)
	g.s.Step(g.now)
	return g.s.Status()
}

func (g *rig) expect(st Status, state string, starts int) {
	g.t.Helper()
	if st.State != state || len(g.r.started) != starts {
		g.t.Fatalf("state %q (%s), %d starts; want %q, %d", st.State, st.Detail, len(g.r.started), state, starts)
	}
}

func TestNothingRunsWithoutSettingsOrWhenOff(t *testing.T) {
	g := newRig(t)
	g.expect(g.at(time.Minute), StateOff, 0)
	g.s.Apply(ParseSettings(map[string]string{"proxy_enabled": "false"}))
	g.expect(g.at(time.Minute), StateOff, 0)
}

// sta must hold 10 s; then btproxy starts, hci0 comes up and the radio is marked as btproxy's.
func TestStartsAfterStaSettles(t *testing.T) {
	g := newRig(t)
	g.at(0)
	g.s.Apply(ParseSettings(map[string]string{"proxy_enabled": "true"}))
	g.expect(g.at(5*time.Second), StateWaitWiFi, 0)
	g.expect(g.at(5*time.Second), StateStarting, 1)
	if g.h.owner != "btproxy 100" || !slices.Equal(g.h.radio, []string{"up"}) {
		t.Errorf("owner %q, radio %v", g.h.owner, g.h.radio)
	}
	if !slices.Contains(g.r.args[0], "-ha-controls=false") {
		t.Errorf("args %v", g.r.args[0])
	}
	g.h.status, g.h.statusOK = ProxyStatus{Clients: 1, Connections: 1}, true
	st := g.at(time.Second)
	g.expect(st, StateRunning, 1)
	if st.Detail != "Home Assistant connected" || st.Connections != 1 {
		t.Errorf("%+v", st)
	}
}

// Leaving sta stops btproxy; once it has exited, hci0 goes down and the radio is free for Improv.
func TestLeavingStaStopsAndReleasesTheRadio(t *testing.T) {
	g := newRig(t)
	g.s.Apply(ParseSettings(map[string]string{"proxy_enabled": "true"}))
	g.at(0)
	g.expect(g.at(staSettle), StateStarting, 1)
	p := g.r.last()

	g.h.mode = "lost"
	g.expect(g.at(time.Second), StateStopping, 1)
	if !p.terminated || g.h.owner == "" {
		t.Fatalf("terminated %v, owner %q", p.terminated, g.h.owner)
	}
	p.exit(nil)
	st := g.at(time.Second)
	g.expect(st, StateWaitWiFi, 1)
	if g.h.owner != "" || g.h.radio[len(g.h.radio)-1] != "down" || st.Restarts != 0 {
		t.Errorf("owner %q, radio %v, restarts %d", g.h.owner, g.h.radio, st.Restarts)
	}

	// Back in sta: another 10 s first.
	g.h.mode = "sta"
	g.expect(g.at(time.Second), StateWaitWiFi, 1)
	g.expect(g.at(staSettle), StateStarting, 2)
}

// RadioOwner says who holds the Bluetooth side: btproxy while it runs (stopping included), Improv while it holds its
// lock, else nobody.
func TestRadioOwner(t *testing.T) {
	g := newRig(t)
	if o := g.at(0).RadioOwner; o != OwnerNone {
		t.Errorf("at start: %q", o)
	}
	g.s.Apply(ParseSettings(map[string]string{"proxy_enabled": "true"}))
	if o := g.at(staSettle).RadioOwner; o != OwnerBTProxy {
		t.Errorf("running: %q", o)
	}
	g.h.mode, g.h.improv = "full_ap", true
	if o := g.at(time.Second).RadioOwner; o != OwnerBTProxy {
		t.Errorf("stopping: %q", o)
	}
	g.r.last().exit(nil)
	if o := g.at(time.Second).RadioOwner; o != OwnerImprov {
		t.Errorf("Improv: %q", o)
	}
}

func TestImprovAndBluetoothdKeepItStopped(t *testing.T) {
	g := newRig(t)
	g.s.Apply(ParseSettings(map[string]string{"proxy_enabled": "true"}))
	g.h.improv = true
	g.at(0)
	g.expect(g.at(staSettle), StateImprov, 0)
	g.h.improv, g.h.bluetoothd = false, true
	g.expect(g.at(time.Second), StateBluetoothd, 0)
	g.h.bluetoothd = false
	g.expect(g.at(time.Second), StateStarting, 1)
	g.h.improv = true
	g.expect(g.at(time.Second), StateStopping, 1)
}

// A crash restarts after 2 s, then 4 s; a run of a minute or more resets the back-off.
func TestCrashBackOff(t *testing.T) {
	g := newRig(t)
	g.s.Apply(ParseSettings(map[string]string{"proxy_enabled": "true"}))
	g.at(0)
	g.at(staSettle)
	g.r.last().exit(errors.New("exit status 1"))
	st := g.at(time.Second)
	g.expect(st, StateRestarting, 1)
	if st.Restarts != 1 || !strings.Contains(st.LastError, "exit status 1") || g.h.owner != "" {
		t.Fatalf("%+v, owner %q", st, g.h.owner)
	}
	g.expect(g.at(time.Second), StateRestarting, 1)
	g.expect(g.at(time.Second), StateStarting, 2) // 2 s after the crash

	g.r.last().exit(errors.New("exit status 1"))
	g.at(0)
	g.expect(g.at(3*time.Second), StateRestarting, 2)
	g.expect(g.at(time.Second), StateStarting, 3) // 4 s

	g.at(stableUptime)
	g.r.last().exit(errors.New("exit status 1"))
	g.at(0)
	g.expect(g.at(2*time.Second), StateStarting, 4) // reset to 2 s
}

// A setting that changes btproxy's flags restarts it at once, with the new flags; one that does not, does not.
func TestSettingsChangeRestarts(t *testing.T) {
	g := newRig(t)
	g.s.Apply(ParseSettings(map[string]string{"proxy_enabled": "true", "connection_slots": "2"}))
	g.at(0)
	g.at(staSettle)
	g.s.Apply(ParseSettings(map[string]string{"proxy_enabled": "true", "connection_slots": "2"}))
	g.expect(g.at(time.Second), StateStarting, 1)

	g.s.Apply(ParseSettings(map[string]string{"proxy_enabled": "true", "connection_slots": "3"}))
	g.expect(g.at(time.Second), StateStopping, 1)
	g.r.last().exit(nil)
	g.expect(g.at(time.Second), StateStarting, 2)
	if i := slices.Index(g.r.args[1], "-connections"); i < 0 || g.r.args[1][i+1] != "3" {
		t.Errorf("args %v", g.r.args[1])
	}
	if g.s.Status().Restarts != 0 {
		t.Error("an intended restart is not a failure")
	}
}

func TestKilledWhenItDoesNotStop(t *testing.T) {
	g := newRig(t)
	g.s.Apply(ParseSettings(map[string]string{"proxy_enabled": "true"}))
	g.at(0)
	g.at(staSettle)
	p := g.r.last()
	g.s.Apply(ParseSettings(map[string]string{"proxy_enabled": "false"}))
	g.at(time.Second)
	g.at(stopGrace - time.Second)
	if p.killed {
		t.Fatal("killed too early")
	}
	g.at(time.Second)
	if !p.killed {
		t.Fatal("not killed")
	}
	g.expect(g.at(time.Second), StateOff, 1)
}

func TestRadioFailureBacksOff(t *testing.T) {
	g := newRig(t)
	g.h.radioErr = errors.New("no hci0")
	g.s.Apply(ParseSettings(map[string]string{"proxy_enabled": "true"}))
	g.at(0)
	st := g.at(staSettle)
	if len(g.r.started) != 0 || st.Restarts != 1 || !strings.Contains(st.LastError, "no hci0") {
		t.Fatalf("%+v", st)
	}
	g.expect(g.at(time.Second), StateRestarting, 0)
}

func TestCoexistencePolicyAndHysteresis(t *testing.T) {
	h := &fakeHost{mode: "sta", statusOK: true, status: ProxyStatus{Version: "0.10.0-mixpad+abc", Clients: 1}}
	r := &fakeRunner{}
	s := NewSupervisor(h, r, Paths{}, log.New(io.Discard, "", 0))
	s.Apply(Settings{Enabled: true, Slots: 2, ScanWindowPct: 31, ScanMode: "auto", CoexPolicy: "reduce"})

	now := time.Unix(1_700_000_000, 0)
	s.Step(now)
	now = now.Add(staSettle)
	s.Step(now) // btproxy starts

	if st := s.Status(); st.Version != "0.10.0-mixpad+abc" || st.RadioPressure != PressureNormal {
		t.Fatalf("unexpected initial status: %+v", st)
	}

	// Elevated pressure caps window at 9% (29ms).
	s.SetRadioPressure("uid", PressureElevated, "audio streaming")
	now = now.Add(time.Second)
	s.Step(now)
	if len(h.profiles) != 1 || h.profiles[0] != (scanProfile{intervalMS: 320, windowMS: 29}) {
		t.Fatalf("elevated profiles = %+v", h.profiles)
	}

	// Critical pressure under reduce drops to 2% (1280ms / 30ms).
	s.SetRadioPressure("uid", PressureCritical, "camera video")
	now = now.Add(time.Second)
	s.Step(now)
	if n := len(h.profiles); n != 2 || h.profiles[1] != (scanProfile{intervalMS: 1280, windowMS: 30}) {
		t.Fatalf("critical profiles = %+v", h.profiles)
	}

	// Clearing pressure waits 5 s (leaveDelay) before restoring.
	s.SetRadioPressure("uid", PressureNormal, "")
	now = now.Add(time.Second)
	s.Step(now) // arms 5 s hysteresis
	now = now.Add(3 * time.Second)
	s.Step(now)
	if st := s.Status(); st.RadioPressure != PressureCritical {
		t.Fatalf("expected critical during 5s hysteresis, got %s", st.RadioPressure)
	}
	now = now.Add(2 * time.Second)
	s.Step(now)
	if st := s.Status(); st.RadioPressure != PressureNormal || len(h.profiles) != 3 || h.profiles[2].windowMS != 99 {
		t.Fatalf("expected restore to 99ms after hysteresis, status=%+v profiles=%+v", st, h.profiles)
	}

	// Pause policy pauses scanning on critical, then falls back to 2% after 10 minutes.
	s.Apply(Settings{Enabled: true, Slots: 2, ScanWindowPct: 31, ScanMode: "auto", CoexPolicy: "pause"})
	s.SetRadioPressure("uid", PressureCritical, "camera video")
	now = now.Add(time.Second)
	s.Step(now)
	if last := h.profiles[len(h.profiles)-1]; !last.paused {
		t.Fatalf("expected paused under pause policy, got %+v", last)
	}
	now = now.Add(pauseFallback)
	s.Step(now)
	if last := h.profiles[len(h.profiles)-1]; last.paused || last.intervalMS != 1280 || last.windowMS != 30 {
		t.Fatalf("expected 10m fallback to 2%%, got %+v", last)
	}
}
