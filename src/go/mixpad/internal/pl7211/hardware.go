// Package pl7211 drives the Prolific PL7211 AC dimmer MCU found on the Orvibo
// MixPad D1: UART framing, hardware reset, DSP microcode upload, output control
// and telemetry. It is derived from the validated proof-of-concept CLI in
// src/go/mixpad_dimmer.
package pl7211

import (
	"fmt"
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
	Step        uint16 // conduction step currently latched (0..1024)
	VoltageRMS  uint32 // Volts
	PowerWatts  uint32 // Watts
	AlarmRaw    uint16 // b0 | b1<<8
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
	ReadPower() (uint32, error)
	// ReadVoltage reads only register 0x3078 (RMS Volts) for staggered runtime polling.
	ReadVoltage() (uint32, error)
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

func le48(b []byte) uint64 {
	var v uint64
	for i := len(b) - 1; i >= 0; i-- {
		v = v<<8 | uint64(b[i])
	}
	return v
}
