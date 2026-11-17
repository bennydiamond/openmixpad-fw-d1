// Package pl7211 drives the Prolific PL7211 AC dimmer MCU found on the Orvibo
// MixPad D1: UART framing, hardware reset, DSP microcode upload, output control
// and telemetry. It is derived from the validated proof-of-concept CLI in
// src/go/mixpad_dimmer.
package pl7211

import (
	"fmt"
	"math"
	"strings"
)

// PL7211 registers (see docs/reverse_engineering/dimmer_subsystem.md).
const (
	regDspCtrl    = 0x3802 // DSP core enable (0x00 off, 0x80 run)
	regLatchCtrl  = 0x3803 // brightness latch (0x58 unlatch, 0xD8 commit)
	regPowerRelay = 0x3804 // relay (0x16 open, 0x56 closed, bit 4 pulse)
	regChunkLen   = 0x3805 // DMA burst length (0x10 = 16 bytes, 0x00 = normal)
	regModeConfig = 0x380D // DSP mode (0xD3)
	regTimeout    = 0x380E // bus timeout (0x03)
	regMagicInit  = 0x3814 // magic init (0x55)
	regAlarm      = 0x3916 // alarm flags (2 bytes)
	regBrightness = 0x3825 // conduction step: 3 bytes [lo, 0, hi], 0..1024
	regRamStage   = 0x2800 // microcode RAM base (2048 bytes)
	regRamVer     = 0x2FFC // microcode version (Y, M, D, checkflag)
	regVoltage    = 0x3078 // RMS voltage, 6 bytes LE, >>24 = V
	regPower      = 0x3090 // active power, 6 bytes LE, >>24 = W

	relayClosedVal = 0x56
	relayOpenVal   = 0x16
	dspRunningBit  = 0x80
)

// Expected microcode version stored in the bundled blob.
var expectedVersion = [4]byte{0x24, 0x03, 0x05, 0x2A}

// Telemetry is one coherent snapshot of the chip.
type Telemetry struct {
	DspRunning  bool
	VersionOK   bool
	DspVersion  string // e.g. "2024-03-05:0x2A"
	RelayClosed bool
	Step        uint16  // conduction step currently latched (0..1024)
	VoltageRMS  float64 // Volts RMS, with the register's fraction (to 10 mV)
	PowerWatts  float64 // Watts, with the register's fraction (to the milliwatt)
	AlarmRaw    uint16  // b0 | b1<<8
}

// AlarmStatus decodes AlarmRaw into "ok", "power_fault", "overtemp" or both.
func (t Telemetry) AlarmStatus() string { return DecodeAlarm(t.AlarmRaw) }

// DecodeAlarm decodes the raw alarm register (byte0 bit1 = power, byte1 bit6 = temperature).
func DecodeAlarm(raw uint16) string {
	var f []string
	if (raw>>1)&1 != 0 {
		f = append(f, "power_fault")
	}
	if (raw>>(8+6))&1 != 0 {
		f = append(f, "overtemp")
	}
	if len(f) == 0 {
		return "ok"
	}
	return strings.Join(f, ",")
}

// Hardware is the contract the dimmer daemon needs. All calls must be
// serialized by the caller.
type Hardware interface {
	// Telemetry reads the full chip state at startup / CLI status check.
	Telemetry() (Telemetry, error)
	// ReadPower reads only register 0x3090 (Active Watts) for staggered runtime polling.
	ReadPower() (float64, error)
	// ReadVoltage reads only register 0x3078 (RMS Volts) for staggered runtime polling.
	ReadVoltage() (float64, error)
	// ReadAlarm reads only register 0x3916 (2-byte alarm flags) for staggered runtime polling.
	ReadAlarm() (uint16, error)
	// ColdInit hard-resets the chip (GPIO), uploads the DSP microcode and runs
	// the init sequence. The relay ends up open and conduction 0.
	ColdInit() error
	// Apply latches a conduction step and sets the relay (full sequence).
	Apply(step uint16, relayOn bool) error
	// SetStep latches only the conduction step (fast path used for fades).
	SetStep(step uint16) error
	Close() error
}

// ExpectedDspVersionString returns the version string for the embedded DSP image.
func ExpectedDspVersionString() string {
	return versionString(expectedVersion)
}

func versionString(v [4]byte) string {
	return fmt.Sprintf("20%02X-%02X-%02X:0x%02X", v[0], v[1], v[2], v[3])
}

// Watts converts the raw power register to watts, to the milliwatt. The register is fixed point with 24 fractional
// bits (watts = raw / 2^24), which a bulb on the development device confirmed: 10.59 W at full brightness for a
// 10 W bulb, with samples repeating within about 1%. The stock firmware, and this code before, kept only raw >> 24,
// so anything under 1 W read as 0.
func Watts(raw uint64) float64 {
	return math.Round(float64(raw)/(1<<24)*1000) / 1000
}

// Volts converts the raw voltage register to volts RMS, to 10 mV. It has the same 24 fractional bits as the power
// register: on the development device the readings drift smoothly (119.28, 119.59, 120.07, 120.46 ...) rather than
// jumping about, and sag by about half a volt when the load goes from 4% to 100%. The accuracy against a reference
// meter has not been checked.
func Volts(raw uint64) float64 {
	return math.Round(float64(raw)/(1<<24)*100) / 100
}

func le48(b []byte) uint64 {
	var v uint64
	for i := len(b) - 1; i >= 0; i-- {
		v = v<<8 | uint64(b[i])
	}
	return v
}
