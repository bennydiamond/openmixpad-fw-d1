package pl7211

import (
	"errors"
	"sync"
)

// Fake is an in-memory Hardware used by tests and by `mixpad_dimmerd -fake`
// (bench development without the real chip).
type Fake struct {
	mu          sync.Mutex
	Running     bool // DSP running + microcode present
	Step        uint16
	Relay       bool
	Volts       float64
	Watts       float64
	Alarm       uint16
	FailReads   int // next N Telemetry calls fail
	FailInit    bool
	ColdInits   int
	Applies     int
	StepWrites  int
	LastApplied uint16
}

// NewFake returns a fake chip in "freshly powered, DSP running" state.
func NewFake() *Fake { return &Fake{Running: true, Volts: 120} }

func (f *Fake) Telemetry() (Telemetry, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.FailReads > 0 {
		f.FailReads--
		return Telemetry{}, errors.New("fake: no response")
	}
	t := Telemetry{
		DspRunning: f.Running, VersionOK: f.Running, DspVersion: versionString(expectedVersion),
		RelayClosed: f.Relay, Step: f.Step, VoltageRMS: f.Volts, PowerWatts: f.Watts, AlarmRaw: f.Alarm,
	}
	if !f.Running {
		t.DspVersion = "2000-00-00:0x00"
	}
	return t, nil
}

func (f *Fake) ColdInit() error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.ColdInits++
	if f.FailInit {
		return errors.New("fake: init failed")
	}
	f.Running, f.Step, f.Relay, f.Alarm = true, 0, false, 0
	return nil
}

func (f *Fake) Apply(step uint16, relayOn bool) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.Applies++
	f.Step, f.Relay, f.LastApplied = step, relayOn, step
	return nil
}

func (f *Fake) SetStep(step uint16) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.StepWrites++
	f.Step, f.LastApplied = step, step
	return nil
}

func (f *Fake) ReadPower() (float64, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.FailReads > 0 {
		f.FailReads--
		return 0, errors.New("fake: no response")
	}
	return f.Watts, nil
}

func (f *Fake) ReadVoltage() (float64, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.FailReads > 0 {
		f.FailReads--
		return 0, errors.New("fake: no response")
	}
	return f.Volts, nil
}

func (f *Fake) ReadAlarm() (uint16, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.FailReads > 0 {
		f.FailReads--
		return 0, errors.New("fake: no response")
	}
	return f.Alarm, nil
}

func (f *Fake) Close() error { return nil }

// State returns the chip's current output state (for assertions).
func (f *Fake) State() (step uint16, relay bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.Step, f.Relay
}

// Brownout simulates the MCU losing its volatile microcode.
func (f *Fake) Brownout() {
	f.mu.Lock()
	f.Running, f.Step, f.Relay = false, 0, false
	f.mu.Unlock()
}

var _ Hardware = (*Fake)(nil)
