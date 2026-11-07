// Package coordinator implements mixpad_dimmer_coordinator. It routes dimmer
// commands, applies button policy, and republishes dimmerd's state on D-Bus.
package coordinator

import (
	"fmt"
	"log"
	"os"
	"sync"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/kvconf"
	"mixpad/internal/pl7211"
)

const (
	BusName = "org.mixpad.DimmerCoordinator"
	Path    = dbus.ObjectPath("/org/mixpad/DimmerCoordinator")
	Iface   = "org.mixpad.DimmerCoordinator"
)

type Options struct {
	ConfPath string
	Log      *log.Logger
	Dimmer   Dimmer
	OnChange func()
}

type OpError struct {
	Kind string
	Msg  string
}

func (e *OpError) Error() string { return e.Msg }

type Daemon struct {
	o Options

	opMu sync.Mutex
	mu   sync.RWMutex

	state           map[string]dbus.Variant
	listenButton    bool
	rampDirection   string
	dimmerAvailable bool
	buttonAvailable bool
}

func New(o Options) *Daemon {
	if o.Log == nil {
		o.Log = log.New(os.Stderr, "mixpad_dimmer_coordinator: ", log.LstdFlags)
	}
	if o.OnChange == nil {
		o.OnChange = func() {}
	}
	d := &Daemon{
		o:               o,
		state:           defaultDimmerState(),
		listenButton:    true,
		rampDirection:   "up",
		dimmerAvailable: false,
		buttonAvailable: false,
	}
	d.loadConfig()
	return d
}

func defaultDimmerState() map[string]dbus.Variant {
	return map[string]dbus.Variant{
		"Mode":                dbus.MakeVariant("switch"),
		"State":               dbus.MakeVariant(false),
		"Brightness":          dbus.MakeVariant(uint32(100)),
		"MinBrightnessStep":   dbus.MakeVariant(uint32(150)),
		"MaxBrightnessStep":   dbus.MakeVariant(uint32(1024)),
		"Curve":               dbus.MakeVariant("logarithmic"),
		"FadeMs":              dbus.MakeVariant(uint32(200)),
		"PowerOnBehavior":     dbus.MakeVariant("restore"),
		"DefaultOnBrightness": dbus.MakeVariant(uint32(0)),
		"RawConductionStep":   dbus.MakeVariant(uint32(0)),
		"RelayClosed":         dbus.MakeVariant(false),
		"DspRunning":          dbus.MakeVariant(false),
		"DspVersion":          dbus.MakeVariant(""),
		"VoltageRms":          dbus.MakeVariant(uint32(0)),
		"PowerWatts":          dbus.MakeVariant(uint32(0)),
		"AlarmRaw":            dbus.MakeVariant(uint32(0)),
		"AlarmStatus":         dbus.MakeVariant("unknown"),
	}
}

func (d *Daemon) Snapshot() map[string]dbus.Variant {
	d.mu.RLock()
	defer d.mu.RUnlock()
	snapshot := make(map[string]dbus.Variant, len(d.state)+3)
	for key, value := range d.state {
		snapshot[key] = value
	}
	snapshot["ListenButton"] = dbus.MakeVariant(d.listenButton)
	snapshot["RampDirection"] = dbus.MakeVariant(d.rampDirection)
	snapshot["DimmerAvailable"] = dbus.MakeVariant(d.dimmerAvailable)
	snapshot["ButtonAvailable"] = dbus.MakeVariant(d.buttonAvailable)
	snapshot["OutputSynchronized"] = dbus.MakeVariant(outputSynchronized(d.state, d.dimmerAvailable))
	return snapshot
}

func outputSynchronized(state map[string]dbus.Variant, available bool) bool {
	if !available || !boolValue(state["DspRunning"]) {
		return false
	}
	on := boolValue(state["State"])
	if boolValue(state["RelayClosed"]) != on {
		return false
	}
	want := uint32(0)
	if on {
		mode, _ := state["Mode"].Value().(string)
		if mode == "switch" {
			want = 1024
		} else {
			curve, ok := state["Curve"].Value().(string)
			curveID, curveOK := pl7211.CurveID(curve)
			brightness, brightnessOK := asUint32(state["Brightness"].Value())
			minStep, minOK := asUint32(state["MinBrightnessStep"].Value())
			maxStep, maxOK := asUint32(state["MaxBrightnessStep"].Value())
			if !ok || !curveOK || !brightnessOK || !minOK || !maxOK {
				return false
			}
			want = uint32(pl7211.MapCurve(curveID, int(brightness), uint16(minStep), uint16(maxStep)))
		}
	}
	step, ok := asUint32(state["RawConductionStep"].Value())
	return ok && step == want
}

func boolValue(value dbus.Variant) bool {
	result, _ := value.Value().(bool)
	return result
}

func (d *Daemon) refresh() error {
	if d.o.Dimmer == nil {
		err := fmt.Errorf("mixpad_dimmerd client is not configured")
		d.setDimmerAvailable(false)
		return err
	}
	state, err := d.o.Dimmer.GetState()
	if err != nil {
		d.setDimmerAvailable(false)
		return err
	}
	d.mu.Lock()
	for key, value := range state {
		if key != "ListenButton" && key != "RampDirection" {
			d.state[key] = value
		}
	}
	d.dimmerAvailable = true
	d.mu.Unlock()
	d.o.OnChange()
	return nil
}

func (d *Daemon) setDimmerAvailable(available bool) {
	d.mu.Lock()
	changed := d.dimmerAvailable != available
	d.dimmerAvailable = available
	d.mu.Unlock()
	if changed {
		d.o.OnChange()
	}
}

func (d *Daemon) setButtonAvailable(available bool) {
	d.mu.Lock()
	changed := d.buttonAvailable != available
	d.buttonAvailable = available
	d.mu.Unlock()
	if changed {
		d.o.OnChange()
	}
}

func (d *Daemon) updateState(state map[string]dbus.Variant) {
	d.mu.Lock()
	for key, value := range state {
		if key != "ListenButton" && key != "RampDirection" {
			d.state[key] = value
		}
	}
	d.dimmerAvailable = true
	d.mu.Unlock()
	d.o.OnChange()
}

func (d *Daemon) setRampDirection(direction string) {
	d.mu.Lock()
	changed := d.rampDirection != direction
	d.rampDirection = direction
	d.mu.Unlock()
	if changed {
		d.o.OnChange()
	}
}

func (d *Daemon) invoke(method string, args ...any) ([]any, error) {
	if d.o.Dimmer == nil {
		d.setDimmerAvailable(false)
		return nil, fmt.Errorf("mixpad_dimmerd is unavailable")
	}
	result, err := d.o.Dimmer.Invoke(method, args...)
	if err != nil {
		d.setDimmerAvailable(false)
		return nil, err
	}
	if err := d.refresh(); err != nil {
		d.o.Log.Printf("dimmerd command %s succeeded, but state refresh failed: %v", method, err)
		return result, err
	}
	return result, nil
}

// HandleButtonAction applies the button policy formerly embedded in dimmerd.
func (d *Daemon) HandleButtonAction(gesture string, _ uint32) error {
	d.opMu.Lock()
	defer d.opMu.Unlock()

	d.mu.RLock()
	listen := d.listenButton
	d.mu.RUnlock()
	if !listen {
		return nil
	}

	switch gesture {
	case "single_click":
		_, err := d.invoke("Toggle")
		return err
	case "double_click":
		_, err := d.invoke("SetBrightness", uint32(100))
		return err
	case "hold_start":
		s := d.Snapshot()
		brightness := uint32Value(s["Brightness"])
		d.mu.RLock()
		direction := d.rampDirection
		d.mu.RUnlock()
		if brightness >= 90 {
			direction = "down"
		} else if brightness <= 10 {
			direction = "up"
		}
		d.setRampDirection(direction)
		return nil
	case "hold_tick":
		d.mu.RLock()
		direction := d.rampDirection
		d.mu.RUnlock()
		delta := int32(5)
		if direction == "down" {
			delta = -5
		}
		result, err := d.invoke("StepBrightness", delta)
		if err != nil {
			return err
		}
		if len(result) == 0 {
			return fmt.Errorf("dimmerd StepBrightness returned no brightness")
		}
		brightness, ok := asUint32(result[0])
		if !ok {
			return fmt.Errorf("dimmerd StepBrightness returned invalid brightness %T", result[0])
		}
		if brightness >= 90 {
			d.setRampDirection("down")
		} else if brightness <= 10 {
			d.setRampDirection("up")
		}
		return nil
	case "hold_release":
		brightness := uint32Value(d.Snapshot()["Brightness"])
		d.mu.RLock()
		direction := d.rampDirection
		d.mu.RUnlock()
		switch {
		case brightness >= 90:
			direction = "down"
		case brightness <= 10:
			direction = "up"
		case direction == "up":
			direction = "down"
		default:
			direction = "up"
		}
		d.setRampDirection(direction)
	}
	return nil
}

func uint32Value(v dbus.Variant) uint32 {
	n, _ := asUint32(v.Value())
	return n
}

func asUint32(v any) (uint32, bool) {
	switch n := v.(type) {
	case uint32:
		return n, true
	case uint16:
		return uint32(n), true
	case uint8:
		return uint32(n), true
	case int32:
		return uint32(n), n >= 0
	case int:
		return uint32(n), n >= 0
	case uint64:
		return uint32(n), n <= 1<<32-1
	}
	return 0, false
}

func (d *Daemon) Configure(settings map[string]dbus.Variant) error {
	d.opMu.Lock()
	defer d.opMu.Unlock()

	forward := make(map[string]dbus.Variant, len(settings))
	d.mu.RLock()
	oldListen := d.listenButton
	d.mu.RUnlock()
	listen := oldListen
	listenChanged := false
	for key, value := range settings {
		if key == "ListenButton" {
			v, ok := value.Value().(bool)
			if !ok {
				return &OpError{Kind: "InvalidArgument", Msg: "ListenButton must be boolean"}
			}
			listen = v
			listenChanged = listen != oldListen
			continue
		}
		forward[key] = value
	}

	if listenChanged {
		if err := d.saveListenButton(listen); err != nil {
			return fmt.Errorf("persist ListenButton: %w", err)
		}
	}
	if len(forward) != 0 {
		if _, err := d.invoke("Configure", forward); err != nil {
			if listenChanged {
				if rollbackErr := d.saveListenButton(oldListen); rollbackErr != nil {
					return fmt.Errorf("configure dimmerd: %v; restore ListenButton config: %w", err, rollbackErr)
				}
			}
			return err
		}
	}
	if listenChanged {
		d.mu.Lock()
		d.listenButton = listen
		d.mu.Unlock()
		d.o.OnChange()
	}
	return nil
}

func (d *Daemon) loadConfig() {
	if d.o.ConfPath == "" {
		return
	}
	config, err := kvconf.Load(d.o.ConfPath)
	if err != nil {
		d.o.Log.Printf("error loading config %s: %v", d.o.ConfPath, err)
		return
	}
	if value, ok := config["listen_button"]; ok {
		d.listenButton = value != "false" && value != "0"
	}
}

func (d *Daemon) saveListenButton(enabled bool) error {
	if d.o.ConfPath == "" {
		return nil
	}
	value := "false"
	if enabled {
		value = "true"
	}
	_, err := kvconf.Save(d.o.ConfPath, []string{"listen_button"}, map[string]string{"listen_button": value})
	return err
}
