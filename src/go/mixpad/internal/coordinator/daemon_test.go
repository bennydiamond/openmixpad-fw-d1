package coordinator

import (
	"fmt"
	"path/filepath"
	"sync"
	"testing"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/kvconf"
)

type fakeDimmer struct {
	mu    sync.Mutex
	state map[string]dbus.Variant
	calls []string
}

func newFakeDimmer(on bool, brightness uint32) *fakeDimmer {
	return &fakeDimmer{state: map[string]dbus.Variant{
		"Mode":                dbus.MakeVariant("dimmer"),
		"State":               dbus.MakeVariant(on),
		"Brightness":          dbus.MakeVariant(brightness),
		"MinBrightnessStep":   dbus.MakeVariant(uint32(150)),
		"MaxBrightnessStep":   dbus.MakeVariant(uint32(1024)),
		"Curve":               dbus.MakeVariant("logarithmic"),
		"FadeMs":              dbus.MakeVariant(uint32(200)),
		"PowerOnBehavior":     dbus.MakeVariant("restore"),
		"DefaultOnBrightness": dbus.MakeVariant(uint32(0)),
		"ListenButton":        dbus.MakeVariant(true),
		"RampDirection":       dbus.MakeVariant("up"),
		"RawConductionStep":   dbus.MakeVariant(uint32(500)),
		"RelayClosed":         dbus.MakeVariant(on),
		"DspRunning":          dbus.MakeVariant(true),
		"DspVersion":          dbus.MakeVariant("2024-03-05:0x2A"),
		"VoltageRms":          dbus.MakeVariant(uint32(120)),
		"PowerWatts":          dbus.MakeVariant(uint32(20)),
		"AlarmRaw":            dbus.MakeVariant(uint32(0)),
		"AlarmStatus":         dbus.MakeVariant("ok"),
	}}
}

func (f *fakeDimmer) GetState() (map[string]dbus.Variant, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	out := make(map[string]dbus.Variant, len(f.state))
	for key, value := range f.state {
		out[key] = value
	}
	return out, nil
}

func (f *fakeDimmer) Invoke(method string, args ...any) ([]any, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.calls = append(f.calls, method)
	switch method {
	case "Toggle":
		on := !f.state["State"].Value().(bool)
		f.state["State"] = dbus.MakeVariant(on)
		f.state["RelayClosed"] = dbus.MakeVariant(on)
		return []any{on}, nil
	case "SetBrightness":
		value := args[0].(uint32)
		f.state["Brightness"] = dbus.MakeVariant(value)
		f.state["State"] = dbus.MakeVariant(true)
		f.state["RelayClosed"] = dbus.MakeVariant(true)
		return []any{true}, nil
	case "StepBrightness":
		delta := args[0].(int32)
		brightness := int32(f.state["Brightness"].Value().(uint32)) + delta
		if brightness < 1 {
			brightness = 1
		}
		if brightness > 100 {
			brightness = 100
		}
		f.state["Brightness"] = dbus.MakeVariant(uint32(brightness))
		f.state["State"] = dbus.MakeVariant(true)
		return []any{uint32(brightness)}, nil
	case "TurnOn":
		f.state["State"] = dbus.MakeVariant(true)
		f.state["RelayClosed"] = dbus.MakeVariant(true)
		return []any{true}, nil
	case "TurnOff":
		f.state["State"] = dbus.MakeVariant(false)
		f.state["RelayClosed"] = dbus.MakeVariant(false)
		return []any{true}, nil
	case "Configure":
		settings := args[0].(map[string]dbus.Variant)
		for key, value := range settings {
			f.state[key] = value
		}
		return []any{true}, nil
	default:
		return nil, fmt.Errorf("unexpected method %s", method)
	}
}

func newTestDaemon(t *testing.T, fake *fakeDimmer) *Daemon {
	t.Helper()
	d := New(Options{ConfPath: filepath.Join(t.TempDir(), "coordinator.conf"), Dimmer: fake})
	if err := d.refresh(); err != nil {
		t.Fatal(err)
	}
	return d
}

func TestButtonActionsRouteThroughDimmerClient(t *testing.T) {
	fake := newFakeDimmer(true, 40)
	d := newTestDaemon(t, fake)

	if err := d.HandleButtonAction("single_click", 0); err != nil {
		t.Fatal(err)
	}
	if got := d.Snapshot()["State"].Value(); got != false {
		t.Fatalf("single click should toggle off, got %v", got)
	}
	if err := d.HandleButtonAction("double_click", 0); err != nil {
		t.Fatal(err)
	}
	if got := d.Snapshot()["Brightness"].Value(); got != uint32(100) {
		t.Fatalf("double click should set 100%%, got %v", got)
	}
}

func TestHoldRampHonorsBoundsAndAlternates(t *testing.T) {
	tests := []struct {
		name      string
		start     uint32
		ticks     int
		want      uint32
		direction string
	}{
		{name: "high brightness", start: 95, ticks: 2, want: 85, direction: "up"},
		{name: "low brightness", start: 8, ticks: 2, want: 18, direction: "down"},
		{name: "mid range", start: 50, ticks: 2, want: 60, direction: "down"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			fake := newFakeDimmer(true, tt.start)
			d := newTestDaemon(t, fake)
			if err := d.HandleButtonAction("hold_start", 400); err != nil {
				t.Fatal(err)
			}
			for i := 0; i < tt.ticks; i++ {
				if err := d.HandleButtonAction("hold_tick", 520); err != nil {
					t.Fatal(err)
				}
			}
			if err := d.HandleButtonAction("hold_release", 640); err != nil {
				t.Fatal(err)
			}
			if got := d.Snapshot()["Brightness"].Value(); got != tt.want {
				t.Fatalf("brightness = %v, want %d", got, tt.want)
			}
			if got := d.Snapshot()["RampDirection"].Value(); got != tt.direction {
				t.Fatalf("ramp direction = %v, want %s", got, tt.direction)
			}
		})
	}
}

func TestCoordinatorPublishesDimmerStateAndLocalAvailability(t *testing.T) {
	d := newTestDaemon(t, newFakeDimmer(true, 64))
	state := d.Snapshot()
	if state["DspRunning"].Value() != true ||
		state["VoltageRms"].Value() != uint32(120) ||
		state["Brightness"].Value() != uint32(64) {
		t.Fatalf("coordinator did not mirror dimmerd state: %#v", state)
	}
	if state["DimmerAvailable"].Value() != true || state["ButtonAvailable"].Value() != false {
		t.Fatalf("unexpected service availability properties: %#v", state)
	}
}

func TestOutputSynchronizedReflectsDimmerOutput(t *testing.T) {
	state := defaultDimmerState()
	state["DspRunning"] = dbus.MakeVariant(true)
	state["Mode"] = dbus.MakeVariant("switch")
	state["State"] = dbus.MakeVariant(true)
	state["RelayClosed"] = dbus.MakeVariant(true)
	state["RawConductionStep"] = dbus.MakeVariant(uint32(1024))
	if !outputSynchronized(state, true) {
		t.Fatal("expected matching switch output to be synchronized")
	}
	state["RawConductionStep"] = dbus.MakeVariant(uint32(1000))
	if outputSynchronized(state, true) {
		t.Fatal("expected mismatched output to be unsynchronized")
	}
}

func TestListenButtonIsPersistedAndDisablesButtonControl(t *testing.T) {
	fake := newFakeDimmer(true, 50)
	conf := filepath.Join(t.TempDir(), "coordinator.conf")
	d := New(Options{ConfPath: conf, Dimmer: fake})
	if err := d.refresh(); err != nil {
		t.Fatal(err)
	}
	if err := d.Configure(map[string]dbus.Variant{"ListenButton": dbus.MakeVariant(false)}); err != nil {
		t.Fatal(err)
	}
	if err := d.HandleButtonAction("single_click", 0); err != nil {
		t.Fatal(err)
	}
	if got := d.Snapshot()["State"].Value(); got != true {
		t.Fatalf("disabled button changed dimmer state: %v", got)
	}
	config, err := kvconf.Load(conf)
	if err != nil {
		t.Fatal(err)
	}
	if config["listen_button"] != "false" {
		t.Fatalf("ListenButton not persisted: %v", config)
	}
}

func TestConfigureRejectsInvalidCoordinatorProperty(t *testing.T) {
	d := New(Options{Dimmer: newFakeDimmer(false, 50)})
	err := d.Configure(map[string]dbus.Variant{"ListenButton": dbus.MakeVariant("no")})
	if err == nil {
		t.Fatal("expected invalid ListenButton type to fail")
	}
}
