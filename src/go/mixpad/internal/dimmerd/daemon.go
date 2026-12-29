// Package dimmerd implements mixpad_dimmerd: the owner of the PL7211 dimmer
// chip, exposing org.mixpad.Dimmer on D-Bus.
//
// Concurrency model: a single actor goroutine (Run) owns the hardware and all
// mutation of daemon state. D-Bus handlers submit closures through do() and
// read snapshots under an RWMutex, so UART traffic is always serialized.
package dimmerd

import (
	"context"
	"errors"
	"fmt"
	"log"
	"os"
	"sync"
	"time"

	"mixpad/internal/configd"
	"mixpad/internal/persistconf"
	"mixpad/internal/pl7211"
)

// Settings are the persisted, user-configurable parameters.
type Settings struct {
	Mode             string // "switch" | "dimmer"
	Curve            int    // 0..7
	MinStep          uint16 // 1..1024
	MaxStep          uint16 // 1..1024
	FadeOnMs         uint32 // 0..5000: fade duration when turning ON or brightening
	FadeOutMs        uint32 // 0..5000: fade duration when turning OFF or dimming
	FadeMs           uint32 // 0..5000: legacy alias (syncs FadeOnMs and FadeOutMs)
	PowerOn          string // "restore" | "on" | "off"
	DefaultOn        uint32 // 0 (= restore last) or 1..100
	DefaultOnEnabled bool   // toggle whether DefaultOn is used on button/onscreen toggle
	MinOn            uint32 // 1..100: minimum brightness floor when turning ON from OFF
}

// DefaultSettings are used when no config exists.
func DefaultSettings() Settings {
	return Settings{
		Mode:      "switch",
		Curve:     pl7211.DefaultCurve,
		MinStep:   150,
		MaxStep:   1024,
		FadeOnMs:  200,
		FadeOutMs: 200,
		FadeMs:    200,
		PowerOn:   "restore",
		MinOn:     10,
	}
}

// state is everything published on D-Bus.
type state struct {
	Settings
	On          bool
	Brightness  uint32
	RawStep     uint32
	RelayClosed bool
	DspRunning  bool
	DspVersion  string
	Volts       float64 // to 10 mV
	Watts       float64 // to the milliwatt: a bulb dimmed to 4% draws under 1 W
	AlarmRaw    uint32
	AlarmStatus string
}

// Options configures a Daemon.
type Options struct {
	HW         pl7211.Hardware
	Bus        string // D-Bus ("system"|"session") for pulling config from org.mixpad.Config
	ConfPath   string // optional local config path (used only by isolated unit tests)
	MarkerPath string // exists once the daemon ran since boot (tmpfs)
	PollEvery  time.Duration
	FadeTick   time.Duration
	SaveDelay  time.Duration
	Log        *log.Logger
	OnChange   func()                     // state changed (non-blocking)
	OnFault    func(raw uint32, s string) // hardware fault / chip reset

	// ConfigWait is how long startup waits for org.mixpad.Config to answer before it settles for defaults (5 s when
	// Bus is set). ConfigPoll is how often it asks while waiting (200 ms). FetchConfig reads a namespace from it (the
	// real bus unless a test provides one).
	ConfigWait  time.Duration
	ConfigPoll  time.Duration
	FetchConfig func(namespace string) (map[string]string, bool)
}

// DefaultConfigWait is how long a starting dimmerd waits for configd. At boot configd is already up; the wait matters
// when both are restarted together (a dev deploy, a crash), and configd needs a moment to appear on the bus.
const DefaultConfigWait = 5 * time.Second

// Daemon is the dimmer actor.
type Daemon struct {
	o    Options
	cmds chan func()
	quit chan struct{}

	mu sync.RWMutex
	st state

	// actor-only
	curStep     uint16
	relay       bool
	fade        *fade
	fadeT       *time.Ticker
	pollSlot    int
	failures    int
	backoff     time.Duration
	nextRecover time.Time
	pubVolts    float64
	pubWatts    float64
	savedRT     bool // runtime state already on flash
	// configFallback: configd never answered at startup, so the daemon runs on defaults (a switch that is off).
	configFallback bool
	// ready is closed once startup has finished: until then the daemon's state is the placeholder New sets, not what
	// the saved settings say, and must not be shown on the bus (see Ready).
	ready chan struct{}
	saveT *time.Timer
}

type fade struct {
	from, to uint16
	start    time.Time
	dur      time.Duration
	lastEmit time.Time
}

var errStopped = errors.New("dimmer daemon stopped")

// New creates a daemon (call Run to start it).
func New(o Options) *Daemon {
	if o.PollEvery == 0 {
		o.PollEvery = 1 * time.Second
	}
	if o.FadeTick == 0 {
		o.FadeTick = 25 * time.Millisecond
	}
	if o.SaveDelay == 0 {
		o.SaveDelay = 5 * time.Second
	}
	if o.ConfigWait == 0 {
		o.ConfigWait = DefaultConfigWait
	}
	if o.ConfigPoll == 0 {
		o.ConfigPoll = 200 * time.Millisecond
	}
	if o.FetchConfig == nil {
		bus := o.Bus
		o.FetchConfig = func(ns string) (map[string]string, bool) { return configd.FetchNamespace(bus, ns) }
	}
	if o.Log == nil {
		o.Log = log.New(os.Stderr, "", log.LstdFlags)
	}
	if o.OnChange == nil {
		o.OnChange = func() {}
	}
	if o.OnFault == nil {
		o.OnFault = func(uint32, string) {}
	}
	d := &Daemon{o: o, cmds: make(chan func(), 16), quit: make(chan struct{}), backoff: 2 * time.Second, savedRT: true,
		ready: make(chan struct{})}
	d.st.Settings = DefaultSettings()
	d.st.Brightness = 100
	d.st.AlarmStatus = "ok"
	d.st.DspVersion = ""
	return d
}

// Ready is closed when startup has finished. The D-Bus service must not start before that: New leaves the daemon on
// placeholder defaults (switch mode, brightness 100) until startup has read the saved settings, and a service that
// registers earlier publishes them, and configd saves whatever dimmerd publishes, so the user's settings were
// overwritten by the defaults whenever the service won the race (a restart that took a little longer than usual).
func (d *Daemon) Ready() <-chan struct{} { return d.ready }

// do runs fn on the actor goroutine and waits for it.
func (d *Daemon) do(fn func()) error {
	done := make(chan struct{})
	select {
	case d.cmds <- func() { fn(); close(done) }:
	case <-d.quit:
		return errStopped
	}
	select {
	case <-done:
		return nil
	case <-d.quit:
		return errStopped
	}
}

func (d *Daemon) mutate(f func(s *state)) {
	d.mu.Lock()
	f(&d.st)
	d.mu.Unlock()
	d.o.OnChange()
}

func (d *Daemon) snapshot() state {
	d.mu.RLock()
	defer d.mu.RUnlock()
	return d.st
}

// Run executes the actor loop until ctx is cancelled.
func (d *Daemon) Run(ctx context.Context) {
	defer close(d.quit)
	d.startup()
	close(d.ready)
	poll := time.NewTicker(d.o.PollEvery)
	defer poll.Stop()
	for {
		var fadeC <-chan time.Time
		if d.fadeT != nil {
			fadeC = d.fadeT.C
		}
		var saveC <-chan time.Time
		if d.saveT != nil {
			saveC = d.saveT.C
		}
		select {
		case fn := <-d.cmds:
			fn()
		case <-poll.C:
			d.poll()
		case <-fadeC:
			d.fadeTick()
		case <-saveC:
			d.saveT = nil
			d.save()
		case <-ctx.Done():
			d.stopFade()
			d.save()
			return
		}
	}
}

func (d *Daemon) logf(f string, a ...any) { d.o.Log.Printf(f, a...) }

// ---------------------------------------------------------------- startup

func (d *Daemon) startup() {
	cfg, haveConfig := d.loadConfig()
	if !haveConfig {
		// configd did not answer in time. Do not guess the saved state: a switch that is off is the safe default,
		// and it must not be reached through an ON state (which, with the default brightness of 100, would send a lit
		// lamp to full before settling). The light goes straight to off in one latch below.
		d.configFallback = true
		cfg = confData{Settings: DefaultSettings()} // Mode "switch", off, brightness 0
		d.logf("org.mixpad.Config did not answer within %v: using the defaults (switch mode, off)", d.o.ConfigWait)
	}
	d.mutate(func(s *state) { s.Settings = cfg.Settings; s.On = cfg.On; s.Brightness = cfg.Brightness })

	tel, err := d.o.HW.Telemetry()
	adopt := err == nil && tel.DspRunning && tel.VersionOK && tel.AlarmStatus() == "ok"
	isRestart := false
	if d.o.MarkerPath != "" {
		_, statErr := os.Stat(d.o.MarkerPath)
		isRestart = statErr == nil
	}

	switch {
	case adopt:
		d.logf("adopted running PL7211 (dsp %s, relay=%v step=%d, daemon restart=%v)", tel.DspVersion, tel.RelayClosed, tel.Step, isRestart)
	case err != nil:
		d.logf("PL7211 not answering (%v): cold init", err)
	case tel.AlarmStatus() != "ok":
		d.logf("PL7211 has active hardware fault (%s, 0x%04X): cold init to clear fault", tel.AlarmStatus(), tel.AlarmRaw)
	default:
		d.logf("PL7211 microcode missing (running=%v ver=%s): cold init", tel.DspRunning, tel.DspVersion)
	}
	if !adopt {
		if e := d.o.HW.ColdInit(); e != nil {
			d.logf("cold init failed: %v", e)
			d.setCommLost()
			d.nextRecover = time.Now().Add(d.backoff)
		} else {
			d.mutate(func(s *state) {
				s.DspRunning = true
				s.DspVersion = pl7211.ExpectedDspVersionString()
				s.AlarmRaw = 0
				s.AlarmStatus = "ok"
			})
		}
		d.curStep, d.relay = 0, false
	} else {
		d.curStep, d.relay = tel.Step, tel.RelayClosed
		d.pubVolts, d.pubWatts = tel.VoltageRMS, tel.PowerWatts
		d.mutate(func(s *state) {
			s.DspRunning = true
			s.DspVersion = tel.DspVersion
			s.RelayClosed = tel.RelayClosed
			s.RawStep = uint32(tel.Step)
			s.Volts = d.pubVolts
			s.Watts = d.pubWatts
			s.AlarmRaw = uint32(tel.AlarmRaw)
			s.AlarmStatus = tel.AlarmStatus()
		})
	}

	if adopt && isRestart && !d.configFallback {
		// Daemon restart with the light possibly live: mirror the hardware, change nothing.
		on := tel.RelayClosed && tel.Step > 0
		d.mutate(func(s *state) { s.On = on })
	} else {
		d.mutate(func(s *state) {
			switch s.PowerOn {
			case "on":
				s.On = true
			case "off":
				s.On = false
			}
		})
		d.applyNow()
	}
	if d.o.MarkerPath != "" {
		_ = os.WriteFile(d.o.MarkerPath, []byte("1\n"), 0644)
	}
	d.save()
}

// ---------------------------------------------------------------- output

func (d *Daemon) target() uint16 {
	s := d.snapshot()
	if !s.On {
		return 0
	}
	if s.Mode == "switch" {
		return 1024
	}
	return pl7211.MapCurve(s.Curve, int(s.Brightness), s.MinStep, s.MaxStep)
}

// applyNow latches the target immediately (no fade).
func (d *Daemon) applyNow() error {
	d.stopFade()
	t := d.target()
	on := d.snapshot().On
	if err := d.o.HW.Apply(t, on); err != nil {
		d.noteFailure(err)
		return err
	}
	d.curStep, d.relay = t, on
	d.mutate(func(s *state) { s.RawStep = uint32(t); s.RelayClosed = on })
	return nil
}

// scaleFade scales a base transition duration (in ms) proportionally to the
// brightness delta (|toB - fromB| on 0..100 scale). When baseMs > 0 and
// fromB != toB, it ensures a minimum floor of min(baseMs, 50ms) so that small
// adjustments still ramp smoothly without taking an unnecessarily long time.
func scaleFade(baseMs uint32, fromB, toB uint32) uint32 {
	if baseMs == 0 || fromB == toB {
		return 0
	}
	var delta uint32
	if toB > fromB {
		delta = toB - fromB
	} else {
		delta = fromB - toB
	}
	dur := uint32((uint64(baseMs)*uint64(delta) + 50) / 100)
	floor := uint32(50)
	if baseMs < floor {
		floor = baseMs
	}
	if dur < floor {
		dur = floor
	}
	return dur
}

// applyFaded moves to the target, fading in dimmer mode when fadeMs > 0.
// Never enable or hold the output at conduction steps below MinStep (which trips PL7211 power_fault).
func (d *Daemon) applyFaded(fadeMs uint32) error {
	s := d.snapshot()
	t := d.target()
	if s.Mode != "dimmer" || fadeMs == 0 || (!s.On && !d.relay && d.curStep == 0) || t == d.curStep {
		return d.applyNow()
	}
	if s.On && !d.relay {
		// Enable the output at MinStep (never at 0) before ramping up to target.
		startStep := s.MinStep
		if t < startStep {
			startStep = t
		}
		if err := d.o.HW.Apply(startStep, true); err != nil {
			d.noteFailure(err)
			return err
		}
		d.curStep, d.relay = startStep, true
		if t == d.curStep {
			d.mutate(func(s *state) { s.RawStep = uint32(d.curStep); s.RelayClosed = true })
			return nil
		}
	}
	d.fade = &fade{from: d.curStep, to: t, start: time.Now(), dur: time.Duration(fadeMs) * time.Millisecond}
	if d.fadeT == nil {
		d.fadeT = time.NewTicker(d.o.FadeTick)
	}
	return nil
}

func (d *Daemon) stopFade() {
	d.fade = nil
	if d.fadeT != nil {
		d.fadeT.Stop()
		d.fadeT = nil
	}
}

func (d *Daemon) fadeTick() {
	f := d.fade
	if f == nil {
		d.stopFade()
		return
	}
	frac := float64(time.Since(f.start)) / float64(f.dur)
	done := frac >= 1
	step := f.to
	if !done {
		step = uint16(float64(f.from) + (float64(f.to)-float64(f.from))*frac)
	}
	if step != d.curStep {
		if err := d.o.HW.SetStep(step); err != nil {
			d.noteFailure(err)
			d.stopFade()
			return
		}
		d.curStep = step
	}
	if done {
		d.stopFade()
		on := d.snapshot().On
		if !on {
			if err := d.o.HW.Apply(0, false); err != nil {
				d.noteFailure(err)
			}
			d.relay = false
		}
		d.mutate(func(s *state) { s.RawStep = uint32(d.curStep); s.RelayClosed = d.relay })
	} else if time.Since(f.lastEmit) >= 60*time.Millisecond {
		f.lastEmit = time.Now()
		d.mutate(func(s *state) { s.RawStep = uint32(d.curStep); s.RelayClosed = d.relay })
	}
}

// ---------------------------------------------------------------- telemetry

func (d *Daemon) setCommLost() {
	d.mutate(func(s *state) { s.DspRunning = false; s.AlarmStatus = "comm_lost" })
	d.o.OnFault(0, "comm_lost")
}

func (d *Daemon) noteFailure(err error) {
	d.logf("hardware error: %v", err)
	d.failures++
}

func (d *Daemon) poll() {
	if d.fade != nil {
		return // do not interleave telemetry with a fade
	}
	// Stock ember-host Serialbus_dimmer_running staggered 10-second schedule:
	//   slot 2: ReadPower   (0x3090)
	//   slot 3: ReadVoltage (0x3078)
	//   slot 4: ReadAlarm   (0x3916)
	// Never read 0x2FFC (DSP SRAM) or 0x3825 (phase counter) during runtime.
	d.pollSlot = (d.pollSlot + 1) % 10
	switch d.pollSlot {
	case 2:
		watts, err := d.o.HW.ReadPower()
		if err != nil {
			d.handlePollReadErr(err)
			return
		}
		d.failures = 0
		d.publishPower(watts)
	case 3:
		volts, err := d.o.HW.ReadVoltage()
		if err != nil {
			d.handlePollReadErr(err)
			return
		}
		d.failures = 0
		if volts != d.pubVolts {
			d.pubVolts = volts
			d.mutate(func(s *state) { s.Volts = d.pubVolts })
		}
		if volts > 239 {
			d.logf("hardware alarm: overvoltage (%.2f V > 239 V): emergency shutdown and chip reset", volts)
			d.o.OnFault(uint32(volts), "overvoltage")
			d.emergencyOffAndReset()
		}
	case 4:
		raw, err := d.o.HW.ReadAlarm()
		if err != nil {
			d.handlePollReadErr(err)
			return
		}
		d.failures = 0
		d.handleAlarm(raw)
	}
}

func (d *Daemon) handlePollReadErr(err error) {
	d.failures++
	if d.failures >= 3 {
		if d.snapshot().AlarmStatus != "comm_lost" {
			d.logf("PL7211 comm lost: %v", err)
			d.setCommLost()
		}
		d.tryRecover("comm lost")
	}
}

const alarmFaultMask = 0x4002 // byte0 bit1 (power_fault) | byte1 bit6 (overtemp)

func (d *Daemon) handleAlarm(raw uint16) {
	prevFault := d.snapshot().AlarmRaw & alarmFaultMask
	curFault := uint32(raw) & alarmFaultMask
	status := pl7211.DecodeAlarm(raw)
	if snap := d.snapshot(); snap.AlarmRaw != uint32(raw) || snap.AlarmStatus != status {
		d.mutate(func(s *state) {
			s.AlarmRaw, s.AlarmStatus = uint32(raw), status
		})
	}
	if curFault != 0 {
		if curFault != prevFault {
			d.logf("hardware alarm: %s (0x%04X): emergency shutdown and chip reset", status, raw)
			d.o.OnFault(uint32(raw), status)
		}
		d.emergencyOffAndReset()
	}
}

func (d *Daemon) emergencyOffAndReset() {
	d.stopFade()
	_ = d.o.HW.Apply(0, false)
	d.curStep, d.relay = 0, false
	d.mutate(func(s *state) {
		s.On = false
		s.RelayClosed = false
		s.RawStep = 0
	})
	d.scheduleSave()
	if time.Now().After(d.nextRecover) {
		if err := d.o.HW.ColdInit(); err != nil {
			d.logf("fault reset failed: %v", err)
			if d.backoff < 60*time.Second {
				d.backoff *= 2
			}
			d.nextRecover = time.Now().Add(d.backoff)
		} else {
			d.backoff = 2 * time.Second
			d.nextRecover = time.Time{}
		}
	}
}

func (d *Daemon) pollOnce() {
	tel, err := d.o.HW.Telemetry()
	if err != nil {
		d.handlePollReadErr(err)
		return
	}
	d.failures = 0
	if !tel.DspRunning || !tel.VersionOK {
		d.logf("PL7211 lost its microcode (running=%v version=%s): recovering", tel.DspRunning, tel.DspVersion)
		d.tryRecover("dsp not running")
		return
	}
	d.mutate(func(s *state) {
		s.DspRunning, s.DspVersion = true, tel.DspVersion
		s.RelayClosed, s.RawStep = tel.RelayClosed, uint32(tel.Step)
		if tel.VoltageRMS != d.pubVolts {
			d.pubVolts = tel.VoltageRMS
		}
		d.pubWatts = tel.PowerWatts
		s.Volts, s.Watts = d.pubVolts, d.pubWatts
	})
	d.curStep, d.relay = tel.Step, tel.RelayClosed
	d.handleAlarm(tel.AlarmRaw)
}

// publishPower publishes a new power reading when it changed at all. Publishing is deliberately neither filtered nor
// rate limited here, so that anything inside the device that wants the values fast gets them as soon as they are read
// (how often they are read is the poll schedule's business). Deciding which small changes are worth sending on to
// Home Assistant is the integration's job: a proportional deadband with a refresh interval the user sets. A deadband
// here as well would swallow the small changes that should still arrive eventually.
func (d *Daemon) publishPower(watts float64) {
	if watts == d.pubWatts {
		return
	}
	d.pubWatts = watts
	d.mutate(func(s *state) { s.Watts = d.pubWatts })
}

func absDiff(a, b uint32) uint32 {
	if a > b {
		return a - b
	}
	return b - a
}

// tryRecover performs a rate-limited chip recovery (exponential back-off 2s..60s).
func (d *Daemon) tryRecover(reason string) {
	if time.Now().Before(d.nextRecover) {
		return
	}
	if err := d.recover(); err != nil {
		d.logf("recovery (%s) failed: %v", reason, err)
		if d.backoff < 60*time.Second {
			d.backoff *= 2
		}
		d.nextRecover = time.Now().Add(d.backoff)
		return
	}
	d.backoff = 2 * time.Second
	d.nextRecover = time.Time{}
	d.o.OnFault(0, "dsp_reset")
}

// recover cold-initializes the chip and restores the current output.
func (d *Daemon) recover() error {
	d.stopFade()
	if err := d.o.HW.ColdInit(); err != nil {
		return err
	}
	d.failures = 0
	d.curStep, d.relay = 0, false
	d.mutate(func(s *state) {
		s.DspRunning = true
		s.DspVersion = pl7211.ExpectedDspVersionString()
		s.AlarmRaw = 0
		s.AlarmStatus = "ok"
	})
	if err := d.applyNow(); err != nil {
		return err
	}
	return nil
}

// ---------------------------------------------------------------- persistence

var confKeys = []string{"mode", "curve", "min_step", "max_step", "fade_on_ms", "fade_out_ms", "fade_ms", "power_on", "default_on", "default_on_enabled", "min_on", "state", "brightness"}

type confData struct {
	Settings
	On         bool
	Brightness uint32
}

// loadConfig reads the saved settings and the saved state. The boolean says whether they were found: false means
// configd was expected (a bus is configured) but did not answer, even after waiting for it.
func (d *Daemon) loadConfig() (confData, bool) {
	c := confData{Settings: DefaultSettings(), Brightness: 100}
	if d.o.ConfPath != "" {
		m, err := persistconf.Load(d.o.ConfPath, "mixpad_configd", "dimmer")
		if err != nil {
			d.logf("config %s: %v (using defaults)", d.o.ConfPath, err)
			return c, true
		}
		return parseConfigMap(m), true
	}
	if d.o.Bus == "" {
		return c, true // nothing to ask: the defaults are what was configured
	}
	// configd may be starting at the same moment (both restarted together): give it a few seconds to appear on the bus
	// before settling for defaults, which would lose the saved state.
	deadline := time.Now().Add(d.o.ConfigWait)
	waiting := false
	for {
		if m, ok := d.o.FetchConfig("dimmer"); ok && len(m) > 0 {
			if waiting {
				d.logf("org.mixpad.Config answered")
			}
			d.logf("loaded config from org.mixpad.Config")
			return parseConfigMap(m), true
		}
		if !time.Now().Before(deadline) {
			return c, false
		}
		if !waiting {
			waiting = true
			d.logf("org.mixpad.Config is not answering: waiting up to %v for it", d.o.ConfigWait)
		}
		time.Sleep(d.o.ConfigPoll)
	}
}

func parseConfigMap(m map[string]string) confData {
	c := confData{Settings: DefaultSettings(), Brightness: 100}
	if v, ok := m["mode"]; ok && (v == "switch" || v == "dimmer") {
		c.Mode = v
	}
	if v, ok := m["curve"]; ok {
		if id, ok := pl7211.CurveID(v); ok {
			c.Curve = id
		}
	}
	c.MinStep = atou16(m["min_step"], 1, 1024, c.MinStep)
	c.MaxStep = atou16(m["max_step"], 1, 1024, c.MaxStep)
	if c.MinStep > c.MaxStep {
		c.MinStep, c.MaxStep = DefaultSettings().MinStep, DefaultSettings().MaxStep
	}
	c.FadeOnMs = atou32(m["fade_on_ms"], 0, 5000, atou32(m["fade_ms"], 0, 5000, c.FadeOnMs))
	c.FadeOutMs = atou32(m["fade_out_ms"], 0, 5000, atou32(m["fade_ms"], 0, 5000, c.FadeOutMs))
	c.FadeMs = c.FadeOnMs
	if v, ok := m["power_on"]; ok && (v == "restore" || v == "on" || v == "off") {
		c.PowerOn = v
	}
	c.DefaultOn = atou32(m["default_on"], 0, 100, 0)
	c.DefaultOnEnabled = m["default_on_enabled"] == "true"
	c.MinOn = atou32(m["min_on"], 1, 100, c.MinOn)
	c.Brightness = atou32(m["brightness"], 0, 100, 100)
	if c.Brightness == 0 {
		c.On = false
	} else if v, hasState := m["state"]; hasState {
		c.On = v == "on"
	} else if _, hasBr := m["brightness"]; hasBr {
		c.On = true
	}
	if c.Mode == "switch" {
		if c.On {
			c.Brightness = 100
		} else {
			c.Brightness = 0
		}
	}
	return c
}

// ApplyNamespace applies configuration pushed or pulled from org.mixpad.Config.
func (d *Daemon) ApplyNamespace(m map[string]string, fromSync bool) {
	_ = d.do(func() {
		c := parseConfigMap(m)
		cur := d.snapshot()
		outChanged := cur.Mode != c.Mode || cur.Curve != c.Curve || cur.MinStep != c.MinStep || cur.MaxStep != c.MaxStep
		d.mutate(func(s *state) {
			s.Settings = c.Settings
			if s.Settings.Mode == "switch" {
				if s.On {
					s.Brightness = 100
				} else {
					s.Brightness = 0
				}
			}
		})
		if outChanged && cur.On {
			_ = d.applyFaded(c.FadeOnMs)
		}
	})
}

// save writes config+runtime state only when a local ConfPath is explicitly configured (unit tests).
func (d *Daemon) save() {
	if d.o.ConfPath == "" {
		return
	}
	s := d.snapshot()
	state := "off"
	if s.On {
		state = "on"
	}
	m := map[string]string{
		"mode": s.Mode, "curve": pl7211.CurveNames[s.Curve],
		"min_step": fmt.Sprint(s.MinStep), "max_step": fmt.Sprint(s.MaxStep),
		"fade_on_ms": fmt.Sprint(s.FadeOnMs), "fade_out_ms": fmt.Sprint(s.FadeOutMs), "fade_ms": fmt.Sprint(s.FadeMs),
		"power_on": s.PowerOn, "default_on": fmt.Sprint(s.DefaultOn), "default_on_enabled": fmt.Sprint(s.DefaultOnEnabled), "min_on": fmt.Sprint(s.MinOn),
		"state": state, "brightness": fmt.Sprint(s.Brightness),
	}
	if w, err := persistconf.Save(d.o.ConfPath, "mixpad_configd", "dimmer", confKeys, m); err != nil {
		d.logf("save config: %v", err)
	} else if w {
		d.logf("config saved")
	}
	d.savedRT = true
}

// scheduleSave debounces runtime-state (on/brightness) writes when ConfPath is set.
func (d *Daemon) scheduleSave() {
	if d.o.ConfPath == "" {
		return
	}
	if d.saveT == nil {
		d.saveT = time.NewTimer(d.o.SaveDelay)
	}
}

func atou32(s string, lo, hi, def uint32) uint32 {
	var v uint32
	if _, err := fmt.Sscanf(s, "%d", &v); err != nil || v < lo || v > hi {
		return def
	}
	return v
}

func atou16(s string, lo, hi, def uint16) uint16 {
	return uint16(atou32(s, uint32(lo), uint32(hi), uint32(def)))
}
