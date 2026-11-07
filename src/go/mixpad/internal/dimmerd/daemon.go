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

	"mixpad/internal/kvconf"
	"mixpad/internal/pl7211"
)

// Settings are the persisted, user-configurable parameters.
type Settings struct {
	Mode         string // "switch" | "dimmer"
	Curve        int    // 0..5
	MinStep      uint16 // 1..1024
	MaxStep      uint16 // 1..1024
	FadeMs       uint32 // 0..5000
	PowerOn      string // "restore" | "on" | "off"
	DefaultOn    uint32 // 0 (= restore last) or 1..100
	ListenButton bool   // automatically act on org.mixpad.Button.Action signals
}

// DefaultSettings are used when no config exists.
func DefaultSettings() Settings {
	return Settings{
		Mode:         "switch",
		Curve:        1,
		MinStep:      150,
		MaxStep:      1024,
		FadeMs:       200,
		PowerOn:      "restore",
		ListenButton: true,
	}
}

// state is everything published on D-Bus.
type state struct {
	Settings
	On            bool
	Brightness    uint32
	RampDirection string // "up" | "down"
	RawStep       uint32
	RelayClosed   bool
	DspRunning    bool
	DspVersion    string
	Volts         uint32
	Watts         uint32
	AlarmRaw      uint32
	AlarmStatus   string
}

// Options configures a Daemon.
type Options struct {
	HW         pl7211.Hardware
	ConfPath   string
	MarkerPath string // exists once the daemon ran since boot (tmpfs)
	PollEvery  time.Duration
	FadeTick   time.Duration
	SaveDelay  time.Duration
	Log        *log.Logger
	OnChange   func()                     // state changed (non-blocking)
	OnFault    func(raw uint32, s string) // hardware fault / chip reset
}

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
	failures    int
	backoff     time.Duration
	nextRecover time.Time
	pubVolts    uint32
	pubWatts    uint32
	savedRT     bool // runtime state already on flash
	saveT       *time.Timer
}

type fade struct {
	from, to uint16
	start    time.Time
	dur      time.Duration
}

var errStopped = errors.New("dimmer daemon stopped")

// New creates a daemon (call Run to start it).
func New(o Options) *Daemon {
	if o.PollEvery == 0 {
		o.PollEvery = 2 * time.Second
	}
	if o.FadeTick == 0 {
		o.FadeTick = 25 * time.Millisecond
	}
	if o.SaveDelay == 0 {
		o.SaveDelay = 5 * time.Second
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
	d := &Daemon{o: o, cmds: make(chan func(), 16), quit: make(chan struct{}), backoff: 2 * time.Second, savedRT: true}
	d.st.Settings = DefaultSettings()
	d.st.Brightness = 100
	d.st.RampDirection = "up"
	d.st.AlarmStatus = "ok"
	d.st.DspVersion = ""
	return d
}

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
	cfg := d.loadConfig()
	d.mutate(func(s *state) { s.Settings = cfg.Settings; s.On = cfg.On; s.Brightness = cfg.Brightness })

	tel, err := d.o.HW.Telemetry()
	adopt := err == nil && tel.DspRunning && tel.VersionOK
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
	default:
		d.logf("PL7211 microcode missing (running=%v ver=%s): cold init", tel.DspRunning, tel.DspVersion)
	}
	if !adopt {
		if e := d.o.HW.ColdInit(); e != nil {
			d.logf("cold init failed: %v", e)
			d.setCommLost()
			d.nextRecover = time.Now().Add(d.backoff)
		}
		d.curStep, d.relay = 0, false
	} else {
		d.curStep, d.relay = tel.Step, tel.RelayClosed
	}

	if adopt && isRestart {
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
	d.pollOnce()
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

// applyFaded moves to the target, fading in dimmer mode when fadeMs > 0.
func (d *Daemon) applyFaded(fadeMs uint32) error {
	s := d.snapshot()
	t := d.target()
	if s.Mode != "dimmer" || fadeMs == 0 || t == d.curStep {
		return d.applyNow()
	}
	if s.On && !d.relay {
		// Close the relay at the current (usually 0) conduction before ramping up.
		if err := d.o.HW.Apply(d.curStep, true); err != nil {
			d.noteFailure(err)
			return err
		}
		d.relay = true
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
	d.pollOnce()
}

func (d *Daemon) pollOnce() {
	tel, err := d.o.HW.Telemetry()
	if err != nil {
		d.failures++
		if d.failures >= 3 {
			if d.snapshot().AlarmStatus != "comm_lost" {
				d.logf("PL7211 comm lost: %v", err)
				d.setCommLost()
			}
			d.tryRecover("comm lost")
		}
		return
	}
	d.failures = 0
	if !tel.DspRunning || !tel.VersionOK {
		d.logf("PL7211 lost its microcode (running=%v version=%s): recovering", tel.DspRunning, tel.DspVersion)
		d.tryRecover("dsp not running")
		return
	}
	prevAlarm := d.snapshot().AlarmRaw
	d.mutate(func(s *state) {
		s.DspRunning, s.DspVersion = true, tel.DspVersion
		s.RelayClosed, s.RawStep = tel.RelayClosed, uint32(tel.Step)
		if absDiff(tel.VoltageRMS, d.pubVolts) >= 2 || d.pubVolts == 0 {
			d.pubVolts = tel.VoltageRMS
		}
		if absDiff(tel.PowerWatts, d.pubWatts) >= 1 {
			d.pubWatts = tel.PowerWatts
		}
		s.Volts, s.Watts = d.pubVolts, d.pubWatts
		s.AlarmRaw, s.AlarmStatus = uint32(tel.AlarmRaw), tel.AlarmStatus()
	})
	d.curStep, d.relay = tel.Step, tel.RelayClosed
	if tel.AlarmRaw != 0 && uint32(tel.AlarmRaw) != prevAlarm {
		d.logf("hardware alarm: %s (0x%04X)", tel.AlarmStatus(), tel.AlarmRaw)
		d.o.OnFault(uint32(tel.AlarmRaw), tel.AlarmStatus())
	}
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
	d.mutate(func(s *state) { s.DspRunning = true; s.AlarmStatus = "ok" })
	if err := d.applyNow(); err != nil {
		return err
	}
	d.pollOnce()
	return nil
}

// ---------------------------------------------------------------- persistence

var confKeys = []string{"mode", "curve", "min_step", "max_step", "fade_ms", "power_on", "default_on", "listen_button", "state", "brightness"}

type confData struct {
	Settings
	On         bool
	Brightness uint32
}

func (d *Daemon) loadConfig() confData {
	c := confData{Settings: DefaultSettings(), Brightness: 100}
	m, err := kvconf.Load(d.o.ConfPath)
	if err != nil {
		d.logf("config %s: %v (using defaults)", d.o.ConfPath, err)
		return c
	}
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
	c.FadeMs = atou32(m["fade_ms"], 0, 5000, c.FadeMs)
	if v, ok := m["power_on"]; ok && (v == "restore" || v == "on" || v == "off") {
		c.PowerOn = v
	}
	c.DefaultOn = atou32(m["default_on"], 0, 100, 0)
	if v, ok := m["listen_button"]; ok {
		c.ListenButton = v != "false" && v != "0"
	}
	c.On = m["state"] == "on"
	c.Brightness = atou32(m["brightness"], 1, 100, 100)
	return c
}

// save writes config+runtime state; unchanged content never touches flash.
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
		"fade_ms": fmt.Sprint(s.FadeMs), "power_on": s.PowerOn, "default_on": fmt.Sprint(s.DefaultOn),
		"listen_button": fmt.Sprint(s.ListenButton),
		"state":         state, "brightness": fmt.Sprint(s.Brightness),
	}
	if w, err := kvconf.Save(d.o.ConfPath, confKeys, m); err != nil {
		d.logf("save config: %v", err)
	} else if w {
		d.logf("config saved")
	}
	d.savedRT = true
}

// HandleButtonAction processes a button action gesture from org.mixpad.Button.Action.
// Boundary rule: if brightness >= 90%, direction is forced DOWN.
// If brightness <= 10%, direction is forced UP.
func (d *Daemon) HandleButtonAction(gesture string, durationMs uint32) {
	_ = d.do(func() {
		s := d.snapshot()
		if !s.ListenButton {
			return
		}
		switch gesture {
		case "single_click":
			_ = d.opSetOn(!s.On)
		case "double_click":
			_ = d.opSetBrightness(100)
		case "hold_start":
			d.mu.Lock()
			if s.Brightness >= 90 {
				d.st.RampDirection = "down"
			} else if s.Brightness <= 10 {
				d.st.RampDirection = "up"
			}
			d.mu.Unlock()
			d.o.OnChange()
		case "hold_tick":
			d.mu.RLock()
			dir := d.st.RampDirection
			d.mu.RUnlock()

			delta := int32(5)
			if dir == "down" {
				delta = -5
			}
			newB, err := d.opStep(delta)
			if err == nil {
				d.mu.Lock()
				if newB >= 90 {
					d.st.RampDirection = "down"
				} else if newB <= 10 {
					d.st.RampDirection = "up"
				}
				d.mu.Unlock()
			}
		case "hold_release":
			d.mu.Lock()
			curB := d.st.Brightness
			if curB >= 90 {
				d.st.RampDirection = "down"
			} else if curB <= 10 {
				d.st.RampDirection = "up"
			} else {
				if d.st.RampDirection == "up" {
					d.st.RampDirection = "down"
				} else {
					d.st.RampDirection = "up"
				}
			}
			d.mu.Unlock()
			d.o.OnChange()
		}
	})
}

// scheduleSave debounces runtime-state (on/brightness) writes.
func (d *Daemon) scheduleSave() {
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
