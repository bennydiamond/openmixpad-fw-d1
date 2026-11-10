// Package buttond implements mixpad_buttond: pure button event classification
// and reporting on org.mixpad.Button.
package buttond

import (
	"context"
	"fmt"
	"log"
	"os"
	"sync"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/persistconf"
)

// Bus constants for org.mixpad.Button
const (
	BusName = "org.mixpad.Button"
	Path    = dbus.ObjectPath("/org/mixpad/Button")
	Iface   = "org.mixpad.Button"
)

// Settings are the persisted button timing parameters.
type Settings struct {
	ClickTimeoutMs  uint32 // 150..800
	HoldThresholdMs uint32 // 250..1500
}

// DefaultSettings returns documented defaults.
func DefaultSettings() Settings {
	return Settings{
		ClickTimeoutMs:  300,
		HoldThresholdMs: 400,
	}
}

// State represents the live D-Bus properties of org.mixpad.Button.
type State struct {
	Settings
	Pressed     bool
	LastGesture string
}

// Options configures the Button daemon.
type Options struct {
	ConfPath string
	KeyPath  string
	KeyCode  uint16
	Log      *log.Logger
	OnChange func()
	OnAction func(gesture string, durationMs uint32)
}

// Daemon is the button event classifier.
type Daemon struct {
	o       Options
	mu      sync.RWMutex
	st      State
	machine *Machine

	evCh chan KeyEvent
	quit chan struct{}
}

// New creates a new button daemon instance.
func New(o Options) *Daemon {
	if o.Log == nil {
		o.Log = log.New(os.Stderr, "mixpad_buttond: ", log.LstdFlags)
	}
	if o.OnChange == nil {
		o.OnChange = func() {}
	}
	if o.OnAction == nil {
		o.OnAction = func(string, uint32) {}
	}
	if o.KeyCode == 0 {
		o.KeyCode = KeyF2
	}
	d := &Daemon{
		o:    o,
		evCh: make(chan KeyEvent, 32),
		quit: make(chan struct{}),
	}
	d.st.Settings = DefaultSettings()
	d.st.LastGesture = "none"
	d.loadConfig()
	d.setupMachine()
	return d
}

func (d *Daemon) setupMachine() {
	p := DefaultParams()
	p.ClickTimeout = time.Duration(d.st.ClickTimeoutMs) * time.Millisecond
	p.HoldThreshold = time.Duration(d.st.HoldThresholdMs) * time.Millisecond
	d.machine = &Machine{
		P: p,
		Emit: func(gesture string, ms uint32) {
			d.handleGesture(gesture, ms)
		},
	}
}

func (d *Daemon) handleGesture(gesture string, ms uint32) {
	d.mu.Lock()
	d.st.LastGesture = gesture
	if gesture == GPress {
		d.st.Pressed = true
	} else if gesture == GRelease {
		d.st.Pressed = false
	}
	d.mu.Unlock()

	d.o.OnAction(gesture, ms)
	d.o.OnChange()
}

// Snapshot returns a copy of current D-Bus properties.
func (d *Daemon) Snapshot() map[string]dbus.Variant {
	d.mu.RLock()
	defer d.mu.RUnlock()
	return map[string]dbus.Variant{
		"ClickTimeoutMs":  dbus.MakeVariant(d.st.ClickTimeoutMs),
		"HoldThresholdMs": dbus.MakeVariant(d.st.HoldThresholdMs),
		"Pressed":         dbus.MakeVariant(d.st.Pressed),
		"LastGesture":     dbus.MakeVariant(d.st.LastGesture),
	}
}

// FeedEvent feeds a KeyEvent directly (used for testing or custom event sources).
func (d *Daemon) FeedEvent(ev KeyEvent) {
	select {
	case d.evCh <- ev:
	default:
	}
}

// Run executes the button processing event loop.
func (d *Daemon) Run(ctx context.Context) {
	var inputCh <-chan KeyEvent
	if d.o.KeyPath != "" {
		inputCh = ReadKey(ctx, d.o.KeyPath, d.o.KeyCode, d.o.Log)
	}

	timer := time.NewTimer(time.Hour)
	timer.Stop()

	resetTimer := func() {
		if dline, ok := d.machine.NextDeadline(); ok {
			dur := time.Until(dline)
			if dur <= 0 {
				dur = time.Microsecond
			}
			timer.Reset(dur)
		} else {
			timer.Stop()
		}
	}

	for {
		select {
		case <-ctx.Done():
			timer.Stop()
			return
		case ev := <-inputCh:
			d.machine.Event(ev.Pressed, ev.At)
			resetTimer()
		case ev := <-d.evCh:
			d.machine.Event(ev.Pressed, ev.At)
			resetTimer()
		case now := <-timer.C:
			d.machine.Tick(now)
			resetTimer()
		}
	}
}

// ---------------------------------------------------------------- Persistence

var confKeys = []string{
	"click_timeout_ms",
	"hold_threshold_ms",
}

func (d *Daemon) loadConfig() {
	if d.o.ConfPath == "" {
		return
	}
	m, err := persistconf.Load(d.o.ConfPath, "mixpad_configd", "button")
	if err != nil {
		d.o.Log.Printf("error loading config %s: %v", d.o.ConfPath, err)
		return
	}
	d.applyConfigMapLocked(m)
}

func (d *Daemon) applyConfigMapLocked(m map[string]string) bool {
	changed := false
	if v, ok := m["click_timeout_ms"]; ok {
		var n uint32
		if _, err := fmt.Sscanf(v, "%d", &n); err == nil && n >= 150 && n <= 800 && d.st.ClickTimeoutMs != n {
			d.st.ClickTimeoutMs = n
			changed = true
		}
	}
	if v, ok := m["hold_threshold_ms"]; ok {
		var n uint32
		if _, err := fmt.Sscanf(v, "%d", &n); err == nil && n >= 250 && n <= 1500 && d.st.HoldThresholdMs != n {
			d.st.HoldThresholdMs = n
			changed = true
		}
	}
	return changed
}

// ApplyNamespace applies configuration pushed or pulled from org.mixpad.Config.
func (d *Daemon) ApplyNamespace(m map[string]string, fromSync bool) {
	d.mu.Lock()
	changed := d.applyConfigMapLocked(m)
	if changed {
		d.setupMachine()
	}
	d.mu.Unlock()
	if changed {
		d.o.OnChange()
	}
}

func (d *Daemon) saveConfig() {
	if d.o.ConfPath == "" {
		return
	}
	d.mu.RLock()
	m := map[string]string{
		"click_timeout_ms":  fmt.Sprintf("%d", d.st.ClickTimeoutMs),
		"hold_threshold_ms": fmt.Sprintf("%d", d.st.HoldThresholdMs),
	}
	d.mu.RUnlock()
	if _, err := persistconf.Save(d.o.ConfPath, "mixpad_configd", "button", confKeys, m); err != nil {
		d.o.Log.Printf("failed to save %s: %v", d.o.ConfPath, err)
	}
}

// ---------------------------------------------------------------- Operations

func toU32(v dbus.Variant) (uint32, bool) {
	switch x := v.Value().(type) {
	case uint32:
		return x, true
	case uint16:
		return uint32(x), true
	case uint8:
		return uint32(x), true
	case int32:
		return uint32(x), x >= 0
	case int:
		return uint32(x), x >= 0
	}
	return 0, false
}

// OpConfigure applies a batch of property updates.
func (d *Daemon) OpConfigure(settings map[string]dbus.Variant) error {
	d.mu.Lock()
	ns := d.st.Settings
	changed := false

	for k, v := range settings {
		switch k {
		case "ClickTimeoutMs":
			n, ok := toU32(v)
			if !ok || n < 150 || n > 800 {
				d.mu.Unlock()
				return fmt.Errorf("ClickTimeoutMs must be 150..800")
			}
			ns.ClickTimeoutMs = n
			changed = true
		case "HoldThresholdMs":
			n, ok := toU32(v)
			if !ok || n < 250 || n > 1500 {
				d.mu.Unlock()
				return fmt.Errorf("HoldThresholdMs must be 250..1500")
			}
			ns.HoldThresholdMs = n
			changed = true
		default:
			d.mu.Unlock()
			return fmt.Errorf("unknown or read-only property %q", k)
		}
	}

	d.st.Settings = ns
	d.setupMachine()
	d.mu.Unlock()

	if changed {
		d.saveConfig()
		d.o.OnChange()
	}
	return nil
}
