package dimmerd

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/persistconf"
	"mixpad/internal/pl7211"
)

type rig struct {
	d      *Daemon
	hw     *pl7211.Fake
	conf   string
	marker string
	faults chan string
	cancel context.CancelFunc
	done   chan struct{}
}

func newRig(t *testing.T, pre func(hw *pl7211.Fake, conf, marker string)) *rig {
	t.Helper()
	return newRigWith(t, pre, nil)
}

// newRigWith is newRig with a chance to change the daemon's options (to give it a bus to ask for its config, say).
func newRigWith(t *testing.T, pre func(hw *pl7211.Fake, conf, marker string), mod func(*Options)) *rig {
	t.Helper()
	dir := t.TempDir()
	r := &rig{hw: pl7211.NewFake(), conf: filepath.Join(dir, "dimmer.json"), marker: filepath.Join(dir, "started"),
		faults: make(chan string, 16), done: make(chan struct{})}
	if pre != nil {
		pre(r.hw, r.conf, r.marker)
	}
	opts := Options{HW: r.hw, ConfPath: r.conf, MarkerPath: r.marker,
		PollEvery: time.Hour, FadeTick: 5 * time.Millisecond, SaveDelay: 50 * time.Millisecond,
		OnFault: func(raw uint32, s string) { r.faults <- s }}
	if mod != nil {
		mod(&opts)
	}
	r.d = New(opts)
	ctx, cancel := context.WithCancel(context.Background())
	r.cancel = cancel
	go func() { r.d.Run(ctx); close(r.done) }()
	// wait for startup to finish
	if err := r.d.do(func() {}); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { cancel(); <-r.done })
	return r
}

func (r *rig) stop() { r.cancel(); <-r.done }

func mustOK(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func v(x any) dbus.Variant { return dbus.MakeVariant(x) }

func TestFreshBootIsOffInSwitchMode(t *testing.T) {
	r := newRig(t, nil)
	s := r.d.snapshot()
	if s.On || s.Mode != "switch" || s.MinStep != 150 || s.MaxStep != 1024 || pl7211.CurveNames[s.Curve] != "logarithmic" {
		t.Fatalf("unexpected defaults: %+v", s)
	}
	if step, relay := r.hw.State(); step != 0 || relay {
		t.Fatalf("hardware should be off, got step=%d relay=%v", step, relay)
	}
	if r.hw.ColdInits != 0 {
		t.Fatalf("a healthy running chip must be adopted, not reset (cold inits=%d)", r.hw.ColdInits)
	}
}

func TestSwitchModeIsFullConduction(t *testing.T) {
	r := newRig(t, nil)
	mustOK(t, r.d.exec(func() error { return r.d.opSetOn(true) }))
	if step, relay := r.hw.State(); step != 1024 || !relay {
		t.Fatalf("switch ON should be 1024/relay, got %d/%v", step, relay)
	}
	if b := r.d.snapshot().Brightness; b != 100 {
		t.Fatalf("switch ON brightness must be 100, got %d", b)
	}
	mustOK(t, r.d.exec(func() error { return r.d.opSetOn(false) }))
	if step, relay := r.hw.State(); step != 0 || relay {
		t.Fatalf("switch OFF should be 0/open, got %d/%v", step, relay)
	}
	if b := r.d.snapshot().Brightness; b != 0 {
		t.Fatalf("switch OFF brightness must be 0, got %d", b)
	}

	// Any brightness > 0 in switch mode must set brightness to 100% and step to 1024
	mustOK(t, r.d.exec(func() error { return r.d.opSetBrightness(40) }))
	if b := r.d.snapshot().Brightness; b != 100 {
		t.Fatalf("switch SetBrightness(40) must force 100, got %d", b)
	}
	if step, relay := r.hw.State(); step != 1024 || !relay {
		t.Fatalf("switch SetBrightness(40) must be 1024/relay, got %d/%v", step, relay)
	}

	// SetBrightness(0) turns OFF with brightness 0
	mustOK(t, r.d.exec(func() error { return r.d.opSetBrightness(0) }))
	if b := r.d.snapshot().Brightness; b != 0 || r.d.snapshot().On {
		t.Fatalf("switch SetBrightness(0) must turn OFF with brightness 0, got %d on=%v", b, r.d.snapshot().On)
	}

	// Step delta in switch mode: delta > 0 turns ON at 100%, delta < 0 turns OFF at 0
	nb, err := r.d.opStep(5)
	if err != nil || nb != 100 || !r.d.snapshot().On {
		t.Fatalf("switch step up must turn ON at 100, got %d (err %v)", nb, err)
	}
	nb, err = r.d.opStep(-5)
	if err != nil || nb != 0 || r.d.snapshot().On {
		t.Fatalf("switch step down must turn OFF at 0, got %d (err %v)", nb, err)
	}
}

func TestDimmerBrightnessUsesCurveAndRange(t *testing.T) {
	r := newRig(t, nil)
	mustOK(t, r.d.exec(func() error {
		return r.d.opApply(map[string]dbus.Variant{"Mode": v("dimmer"), "FadeMs": v(uint32(0)),
			"MinBrightnessStep": v(uint32(200)), "MaxBrightnessStep": v(uint32(900)), "Curve": v("linear")})
	}))
	mustOK(t, r.d.exec(func() error { return r.d.opSetBrightness(100) }))
	if step, _ := r.hw.State(); step != 900 {
		t.Fatalf("100%% must hit MaxBrightnessStep, got %d", step)
	}
	mustOK(t, r.d.exec(func() error { return r.d.opSetBrightness(1) }))
	step, relay := r.hw.State()
	if step < 200 || step > 215 || !relay {
		t.Fatalf("1%% must be near MinBrightnessStep, got %d relay=%v", step, relay)
	}
}

func TestInvalidInputsAreRejectedAtomically(t *testing.T) {
	r := newRig(t, nil)
	bad := []map[string]dbus.Variant{
		{"Mode": v("turbo")},
		{"Brightness": v(uint32(101))},
		{"Brightness": v(uint32(0))},
		{"Curve": v("nope")},
		{"MinBrightnessStep": v(uint32(900)), "MaxBrightnessStep": v(uint32(100))},
		{"FadeMs": v(uint32(9999))},
		{"PowerOnBehavior": v("maybe")},
		{"RawConductionStep": v(uint32(5))},
		{"Mode": v("dimmer"), "Curve": v("bogus")}, // valid + invalid: nothing may apply
	}
	for _, m := range bad {
		if err := r.d.exec(func() error { return r.d.opApply(m) }); err == nil {
			t.Errorf("expected error for %v", m)
		} else if oe, ok := err.(*OpError); !ok || oe.Kind != "InvalidArgument" {
			t.Errorf("wrong error type for %v: %v", m, err)
		}
	}
	if r.d.snapshot().Mode != "switch" {
		t.Fatal("rejected batch leaked a partial update")
	}
	if err := r.d.exec(func() error { return r.d.opSetBrightness(500) }); err == nil {
		t.Fatal("SetBrightness(500) must fail")
	}
}

func TestToggleAndStep(t *testing.T) {
	r := newRig(t, nil)
	mustOK(t, r.d.exec(func() error {
		return r.d.opApply(map[string]dbus.Variant{"Mode": v("dimmer"), "FadeMs": v(uint32(0)), "Brightness": v(uint32(50))})
	}))
	if !r.d.snapshot().On {
		// Brightness via Configure leaves State untouched; turn on explicitly
		mustOK(t, r.d.exec(func() error { return r.d.opSetOn(true) }))
	}
	nb, err := r.d.opStepSync(5)
	mustOK(t, err)
	if nb != 55 {
		t.Fatalf("want 55 got %d", nb)
	}
	nb, _ = r.d.opStepSync(100)
	if nb != 100 {
		t.Fatalf("clamp high: %d", nb)
	}
	nb, _ = r.d.opStepSync(-500)
	if nb != 1 {
		t.Fatalf("clamp low: %d", nb)
	}
	on, err := r.d.opToggleSync()
	mustOK(t, err)
	if on {
		t.Fatal("toggle from ON must turn OFF")
	}
	// Step down while off is a no-op; step up while off turns on.
	if nb, _ := r.d.opStepSync(-5); nb != 1 || r.d.snapshot().On {
		t.Fatal("negative step must not turn light on")
	}
	if _, _ = r.d.opStepSync(+5); !r.d.snapshot().On {
		t.Fatal("positive step while off must turn light on")
	}
}

func TestDefaultOnBrightness(t *testing.T) {
	r := newRig(t, nil)
	mustOK(t, r.d.exec(func() error {
		return r.d.opApply(map[string]dbus.Variant{"Mode": v("dimmer"), "FadeMs": v(uint32(0)), "DefaultOnBrightness": v(uint32(30)), "DefaultOnEnabled": v(true)})
	}))
	mustOK(t, r.d.exec(func() error { return r.d.opSetOn(true) }))
	if b := r.d.snapshot().Brightness; b != 30 {
		t.Fatalf("TurnOn must apply DefaultOnBrightness, got %d", b)
	}
}

func TestMinOnBrightnessFloorWhenTurningOnFromOff(t *testing.T) {
	r := newRig(t, nil)
	mustOK(t, r.d.exec(func() error {
		return r.d.opApply(map[string]dbus.Variant{
			"Mode":            v("dimmer"),
			"FadeMs":          v(uint32(0)),
			"MinOnBrightness": v(uint32(10)),
			"Brightness":      v(uint32(2)),
			"State":           v(true),
		})
	}))
	if b := r.d.snapshot().Brightness; b != 2 {
		t.Fatalf("explicit SetBrightness/Configure to 2%% must remain 2%% while ON, got %d%%", b)
	}
	// Turn OFF while at 2%.
	mustOK(t, r.d.exec(func() error { return r.d.opSetOn(false) }))
	// Turning back ON from OFF must bump brightness straight to MinOnBrightness (10%).
	mustOK(t, r.d.exec(func() error { return r.d.opSetOn(true) }))
	if b := r.d.snapshot().Brightness; b != 10 {
		t.Fatalf("turning ON from OFF when at 2%% must jump to MinOnBrightness (10%%), got %d%%", b)
	}
	// If brightness was above MinOnBrightness (e.g. 45%) when turned OFF, turning back ON keeps 45%.
	mustOK(t, r.d.exec(func() error { return r.d.opSetBrightness(45) }))
	mustOK(t, r.d.exec(func() error { return r.d.opSetOn(false) }))
	mustOK(t, r.d.exec(func() error { return r.d.opSetOn(true) }))
	if b := r.d.snapshot().Brightness; b != 45 {
		t.Fatalf("turning ON from OFF when at 45%% (>= MinOnBrightness) must preserve 45%%, got %d%%", b)
	}
}

func TestFadeRampsMonotonicallyAndTurnsOffRelayAtEnd(t *testing.T) {
	r := newRig(t, nil)
	mustOK(t, r.d.exec(func() error {
		return r.d.opApply(map[string]dbus.Variant{"Mode": v("dimmer"), "FadeOnMs": v(uint32(120)), "FadeOutMs": v(uint32(120)), "Curve": v("linear")})
	}))
	mustOK(t, r.d.exec(func() error { return r.d.opSetBrightness(100) }))
	// fade in progress: relay must already be closed
	if _, relay := r.hw.State(); !relay {
		t.Fatal("relay must close before ramping up")
	}
	time.Sleep(300 * time.Millisecond)
	top, _ := r.hw.State()
	if top < 1000 {
		t.Fatalf("fade did not complete, step=%d", top)
	}
	writesUp := r.hw.StepWrites
	if writesUp < 3 {
		t.Fatalf("expected several intermediate steps, got %d", writesUp)
	}
	mustOK(t, r.d.exec(func() error { return r.d.opSetOn(false) }))
	time.Sleep(300 * time.Millisecond)
	if step, relay := r.hw.State(); step != 0 || relay {
		t.Fatalf("fade-out must end at 0 and open relay, got %d/%v", step, relay)
	}
	writesDown := r.hw.StepWrites - writesUp
	if writesDown < 3 {
		t.Fatalf("expected several intermediate fade-out steps, got %d", writesDown)
	}
}

func TestFadeScalingAndDistinctOnOff(t *testing.T) {
	// 1. Verify scaleFade math
	if dur := scaleFade(1000, 0, 100); dur != 1000 {
		t.Fatalf("full 100%% span should take base 1000ms, got %d", dur)
	}
	if dur := scaleFade(1000, 0, 10); dur != 100 {
		t.Fatalf("10%% span should scale to 100ms, got %d", dur)
	}
	if dur := scaleFade(1000, 0, 1); dur != 50 {
		t.Fatalf("1%% span should clamp to floor 50ms, got %d", dur)
	}
	if dur := scaleFade(0, 0, 100); dur != 0 {
		t.Fatalf("baseMs=0 should be 0ms, got %d", dur)
	}
	if dur := scaleFade(1000, 50, 50); dur != 0 {
		t.Fatalf("same brightness should take 0ms, got %d", dur)
	}

	// 2. Test distinct FadeOnMs vs FadeOutMs
	r := newRig(t, nil)
	mustOK(t, r.d.exec(func() error {
		return r.d.opApply(map[string]dbus.Variant{
			"Mode":      v("dimmer"),
			"FadeOnMs":  v(uint32(800)),
			"FadeOutMs": v(uint32(1200)),
		})
	}))
	s := r.d.snapshot()
	if s.FadeOnMs != 800 || s.FadeOutMs != 1200 {
		t.Fatalf("expected FadeOnMs=800 FadeOutMs=1200, got on=%d off=%d", s.FadeOnMs, s.FadeOutMs)
	}
	// Setting legacy FadeMs syncs both
	mustOK(t, r.d.exec(func() error {
		return r.d.opApply(map[string]dbus.Variant{"FadeMs": v(uint32(300))})
	}))
	s = r.d.snapshot()
	if s.FadeOnMs != 300 || s.FadeOutMs != 300 || s.FadeMs != 300 {
		t.Fatalf("setting FadeMs should sync both: on=%d off=%d legacy=%d", s.FadeOnMs, s.FadeOutMs, s.FadeMs)
	}
}

func TestPersistenceAndDebounce(t *testing.T) {
	r := newRig(t, nil)
	mustOK(t, r.d.exec(func() error {
		return r.d.opApply(map[string]dbus.Variant{"Mode": v("dimmer"), "Curve": v("scurve"), "FadeMs": v(uint32(0))})
	}))
	m, _ := persistconf.Load(r.conf, "mixpad_configd", "dimmer")
	if m["mode"] != "dimmer" || m["curve"] != "scurve" {
		t.Fatalf("config must be written immediately: %v", m)
	}
	// Runtime state is debounced.
	mustOK(t, r.d.exec(func() error { return r.d.opSetBrightness(42) }))
	m, _ = persistconf.Load(r.conf, "mixpad_configd", "dimmer")
	if m["brightness"] == "42" {
		t.Fatal("runtime state must not hit flash immediately")
	}
	time.Sleep(200 * time.Millisecond)
	m, _ = persistconf.Load(r.conf, "mixpad_configd", "dimmer")
	if m["brightness"] != "42" || m["state"] != "on" {
		t.Fatalf("runtime state must be flushed after the debounce: %v", m)
	}
}

func TestRestoreOnBootAppliesSavedState(t *testing.T) {
	r := newRig(t, func(hw *pl7211.Fake, conf, marker string) {
		_, err := persistconf.Save(conf, "mixpad_configd", "dimmer",
			[]string{"mode", "curve", "min_step", "max_step", "fade_ms", "power_on", "default_on", "state", "brightness"},
			map[string]string{"mode": "dimmer", "curve": "linear", "min_step": "100", "max_step": "1024", "fade_ms": "0", "power_on": "restore", "default_on": "0", "state": "on", "brightness": "100"})
		if err != nil {
			t.Fatal(err)
		}
	})
	if step, relay := r.hw.State(); step != 1024 || !relay {
		t.Fatalf("restore must re-apply saved ON state, got %d/%v", step, relay)
	}
	if !r.d.snapshot().On {
		t.Fatal("state must be ON")
	}
}

func TestRestoreUnifiedZeroPercentIsOffAcrossModes(t *testing.T) {
	for _, mode := range []string{"switch", "dimmer"} {
		t.Run(mode+"_zero_is_off", func(t *testing.T) {
			r := newRig(t, func(hw *pl7211.Fake, conf, marker string) {
				_, err := persistconf.Save(conf, "mixpad_configd", "dimmer",
					[]string{"mode", "power_on", "state", "brightness", "fade_ms"},
					map[string]string{"mode": mode, "power_on": "restore", "state": "on", "brightness": "0", "fade_ms": "0"})
				if err != nil {
					t.Fatal(err)
				}
			})
			if r.d.snapshot().On {
				t.Fatalf("%s mode with brightness=0 must boot OFF", mode)
			}
			if step, relay := r.hw.State(); step != 0 || relay {
				t.Fatalf("%s mode with brightness=0 must leave hardware off, got %d/%v", mode, step, relay)
			}
		})
	}
}

func TestPowerOnBehaviorOverridesSavedState(t *testing.T) {
	r := newRig(t, func(hw *pl7211.Fake, conf, marker string) {
		_, err := persistconf.Save(conf, "mixpad_configd", "dimmer",
			[]string{"mode", "power_on", "state", "brightness"},
			map[string]string{"mode": "switch", "power_on": "off", "state": "on", "brightness": "80"})
		if err != nil {
			t.Fatal(err)
		}
	})
	if r.d.snapshot().On {
		t.Fatal("power_on=off must boot OFF even if saved state was ON")
	}
}

func TestDaemonRestartAdoptsLiveHardwareWithoutTouchingLight(t *testing.T) {
	r := newRig(t, func(hw *pl7211.Fake, conf, marker string) {
		// Chip is live at 60% in dimmer mode; config on flash is stale (says off).
		hw.Step, hw.Relay = 600, true
		_, err := persistconf.Save(conf, "mixpad_configd", "dimmer",
			[]string{"mode", "power_on", "state", "brightness", "fade_ms"},
			map[string]string{"mode": "dimmer", "power_on": "off", "state": "off", "brightness": "60", "fade_ms": "0"})
		if err != nil {
			t.Fatal(err)
		}
		_ = os.WriteFile(marker, []byte("1\n"), 0644) // daemon already ran since boot
	})
	if r.hw.Applies != 0 || r.hw.ColdInits != 0 {
		t.Fatalf("restart must not touch the chip (applies=%d cold=%d)", r.hw.Applies, r.hw.ColdInits)
	}
	if !r.d.snapshot().On {
		t.Fatal("daemon must mirror live hardware state (ON)")
	}
	if step, relay := r.hw.State(); step != 600 || !relay {
		t.Fatal("light must be unchanged")
	}
}

func TestBrownoutTriggersRecoveryAndRestoresOutput(t *testing.T) {
	r := newRig(t, nil)
	mustOK(t, r.d.exec(func() error { return r.d.opSetOn(true) })) // switch mode ON => 1024
	r.hw.Brownout()
	r.d.PollNow()
	if r.hw.ColdInits != 1 {
		t.Fatalf("expected one recovery, got %d", r.hw.ColdInits)
	}
	if step, relay := r.hw.State(); step != 1024 || !relay {
		t.Fatalf("output must be restored after recovery, got %d/%v", step, relay)
	}
	select {
	case s := <-r.faults:
		if s != "dsp_reset" {
			t.Fatalf("fault = %q", s)
		}
	case <-time.After(time.Second):
		t.Fatal("no dsp_reset fault signalled")
	}
}

func TestCommLostAfterThreeFailuresThenRecovers(t *testing.T) {
	r := newRig(t, nil)
	r.hw.FailReads = 3
	for i := 0; i < 3; i++ {
		r.d.PollNow()
	}
	var got []string
	for len(got) < 2 {
		select {
		case s := <-r.faults:
			got = append(got, s)
		case <-time.After(time.Second):
			t.Fatalf("expected comm_lost then dsp_reset, got %v", got)
		}
	}
	if got[0] != "comm_lost" || got[1] != "dsp_reset" {
		t.Fatalf("fault sequence = %v", got)
	}
	if r.hw.ColdInits != 1 {
		t.Fatalf("comm loss must trigger exactly one chip reset, got %d", r.hw.ColdInits)
	}
	if s := r.d.snapshot(); s.AlarmStatus != "ok" || !s.DspRunning {
		t.Fatalf("daemon must report healthy after successful recovery: %+v", s)
	}
}

func TestRecoveryBacksOffWhenChipStaysDead(t *testing.T) {
	r := newRig(t, nil)
	r.hw.Brownout()
	r.hw.FailInit = true
	r.d.PollNow()
	r.d.PollNow()
	r.d.PollNow()
	if r.hw.ColdInits != 1 {
		t.Fatalf("recovery attempts must be rate-limited by back-off, got %d", r.hw.ColdInits)
	}
}

func TestHardwareFaultSignalOnAlarm(t *testing.T) {
	r := newRig(t, nil)
	mustOK(t, r.d.exec(func() error { return r.d.opSetOn(true) }))
	if !r.d.snapshot().On {
		t.Fatal("expected light ON before fault")
	}
	r.hw.Alarm = 0x4000 // byte1 bit6 = over-temperature
	r.d.PollNow()
	snap := r.d.snapshot()
	if snap.AlarmStatus != "overtemp" {
		t.Fatalf("AlarmStatus = %q", snap.AlarmStatus)
	}
	if snap.On || snap.RelayClosed || snap.RawStep != 0 {
		t.Fatalf("hardware fault must force output OFF immediately, got On=%v Relay=%v Step=%d", snap.On, snap.RelayClosed, snap.RawStep)
	}
	if step, relay := r.hw.State(); step != 0 || relay {
		t.Fatalf("hardware registers must be reset to 0/open on fault, got step=%d relay=%v", step, relay)
	}
	select {
	case s := <-r.faults:
		if s != "overtemp" {
			t.Fatalf("fault = %q", s)
		}
	case <-time.After(time.Second):
		t.Fatal("HardwareFault not emitted")
	}
}

func TestVoltageIsPublishedWhenItChanges(t *testing.T) {
	r := newRig(t, nil)
	r.hw.Volts = 120
	r.d.PollNow()
	r.hw.Volts = 120.13 // no deadband here: which changes reach Home Assistant is the integration's call
	r.d.PollNow()
	if v := r.d.snapshot().Volts; v != 120.13 {
		t.Fatalf("a 0.13 V change must be published, got %v", v)
	}
	r.hw.Volts = 120.46
	r.d.PollNow()
	if got := r.d.Snapshot()["VoltageRms"].Value(); got != float64(120.46) {
		t.Fatalf("D-Bus VoltageRms = %v (%T), want the float 120.46", got, got)
	}
}

func TestStaggeredRuntimePolling(t *testing.T) {
	r := newRig(t, nil)
	r.hw.Watts = 45
	r.hw.Volts = 122
	r.hw.Alarm = 0x8000 // normal status bit, not a fault

	// Slot 1: idle
	r.d.PollTick()
	if s := r.d.snapshot(); s.Watts != 0 {
		t.Fatalf("slot 1 must not read power, got %v", s.Watts)
	}
	// Slot 2: ReadPower (0x3090)
	r.d.PollTick()
	if s := r.d.snapshot(); s.Watts != 45 {
		t.Fatalf("slot 2 must read power, got %v", s.Watts)
	}
	// Slot 3: ReadVoltage (0x3078)
	r.d.PollTick()
	if s := r.d.snapshot(); s.Volts != 122 {
		t.Fatalf("slot 3 must read voltage, got %v", s.Volts)
	}
	// Slot 4: ReadAlarm (0x3916)
	r.d.PollTick()
	if s := r.d.snapshot(); s.AlarmRaw != 0x8000 || s.AlarmStatus != "ok" {
		t.Fatalf("slot 4 must read alarm and ignore bit 15, got 0x%04X (%s)", s.AlarmRaw, s.AlarmStatus)
	}
}

func TestResetChip(t *testing.T) {
	r := newRig(t, nil)
	mustOK(t, r.d.exec(func() error { return r.d.opSetOn(true) }))
	mustOK(t, r.d.exec(r.d.opReset))
	if r.hw.ColdInits != 1 {
		t.Fatal("ResetChip must cold-init")
	}
	if step, relay := r.hw.State(); step != 1024 || !relay {
		t.Fatal("ResetChip must restore output")
	}
}

func TestSnapshotHasEveryDocumentedProperty(t *testing.T) {
	r := newRig(t, nil)
	want := []string{"Mode", "State", "Brightness", "MinBrightnessStep", "MaxBrightnessStep", "Curve", "FadeOnMs", "FadeOutMs", "FadeMs",
		"PowerOnBehavior", "DefaultOnBrightness", "DefaultOnEnabled", "MinOnBrightness", "RawConductionStep", "RelayClosed", "DspRunning", "DspVersion",
		"VoltageRms", "PowerWatts", "AlarmRaw", "AlarmStatus"}
	snap := r.d.Snapshot()
	for _, k := range want {
		if _, ok := snap[k]; !ok {
			t.Errorf("missing property %s", k)
		}
	}
	if len(snap) != len(want) {
		t.Errorf("snapshot has %d props, documented %d", len(snap), len(want))
	}
}

func (d *Daemon) opStepSync(delta int32) (nb uint32, err error) {
	err = d.exec(func() (e error) { nb, e = d.opStep(delta); return })
	return
}

func (d *Daemon) opToggleSync() (on bool, err error) {
	err = d.exec(func() (e error) { on, e = d.opToggle(); return })
	return
}

func dimmerOn(t *testing.T, r *rig, brightness uint32) {
	t.Helper()
	mustOK(t, r.d.exec(func() error {
		return r.d.opApply(map[string]dbus.Variant{"Mode": v("dimmer"), "FadeMs": v(uint32(0)), "Brightness": v(brightness), "State": v(true)})
	}))
}

// A load under 1 W used to read as 0 W (the register was shifted right by 24 and the fraction thrown away). The
// values are from a 10 W bulb on the development device at 4% and 10% brightness.
func TestPowerIsPublishedWithItsFraction(t *testing.T) {
	r := newRig(t, nil)
	r.hw.Watts = 0.958
	r.d.PollNow()
	if got := r.d.snapshot().Watts; got != 0.958 {
		t.Fatalf("got %v W, want 0.958", got)
	}
	if got := r.d.Snapshot()["PowerWatts"].Value(); got != float64(0.958) {
		t.Fatalf("D-Bus PowerWatts = %v (%T), want the float 0.958", got, got)
	}

	// A small change is published too: there is no deadband in this daemon.
	r.hw.Watts = 0.966
	r.d.PollNow()
	if got := r.d.snapshot().Watts; got != 0.966 {
		t.Fatalf("an 8 mW change was not published: %v", got)
	}
	r.hw.Watts = 1.281
	r.d.PollNow()
	if got := r.d.snapshot().Watts; got != 1.281 {
		t.Fatalf("1.281 W not published: %v", got)
	}
	// The light going off is exactly 0, however small the last move was.
	r.hw.Watts = 0
	r.d.PollNow()
	if got := r.d.snapshot().Watts; got != 0 {
		t.Fatalf("off should be 0, got %v", got)
	}
}

// A switch drives a load that must not be ramped (a neon tube, a ballast): in switch mode the light goes from 0 to
// 100% and back in one step, whatever the fade times say. This device has its fade-out at 2.5 s, so a fade would be easy
// to see; the control below proves the test would notice one.
func TestSwitchModeNeverFades(t *testing.T) {
	r := newRig(t, nil) // a fresh device is a switch
	mustOK(t, r.d.exec(func() error {
		r.d.mutate(func(s *state) { s.FadeOnMs, s.FadeOutMs, s.FadeMs = 2500, 2500, 2500 })
		return nil
	}))
	fading := func() bool {
		var f bool
		mustOK(t, r.d.exec(func() error { f = r.d.fade != nil; return nil }))
		return f
	}

	mustOK(t, r.d.exec(func() error { return r.d.opSetOn(true) }))
	if step, relay := r.hw.State(); step != 1024 || !relay || fading() {
		t.Fatalf("switch ON must be 1024 at once with no fade, got step=%d relay=%v fading=%v", step, relay, fading())
	}
	mustOK(t, r.d.exec(func() error { return r.d.opSetOn(false) }))
	if step, relay := r.hw.State(); step != 0 || relay || fading() {
		t.Fatalf("switch OFF must be 0 and open at once with no fade, got step=%d relay=%v fading=%v", step, relay, fading())
	}
	time.Sleep(120 * time.Millisecond) // a fade would be writing intermediate steps by now
	if r.hw.StepWrites != 0 {
		t.Fatalf("a switch wrote %d intermediate steps; it must go from 0 to 1024 and back in one latch", r.hw.StepWrites)
	}

	// Every other way to change the output is crisp too.
	mustOK(t, r.d.exec(func() error { return r.d.opSetBrightness(40) })) // any level means full
	if step, _ := r.hw.State(); step != 1024 || fading() {
		t.Fatalf("switch SetBrightness must be 1024 at once, got %d fading=%v", step, fading())
	}
	_, err := r.d.opStepSync(-10)
	mustOK(t, err)
	if step, relay := r.hw.State(); step != 0 || relay || fading() {
		t.Fatalf("switch step down must be off at once, got step=%d relay=%v fading=%v", step, relay, fading())
	}
	time.Sleep(60 * time.Millisecond)
	if r.hw.StepWrites != 0 {
		t.Fatalf("intermediate steps were written: %d", r.hw.StepWrites)
	}

	// Control: the same fade times do ramp a dimmer, so the checks above can fail.
	mustOK(t, r.d.exec(func() error { return r.d.opApply(map[string]dbus.Variant{"Mode": v("dimmer")}) }))
	mustOK(t, r.d.exec(func() error { return r.d.opSetBrightness(100) }))
	time.Sleep(60 * time.Millisecond)
	if !fading() && r.hw.StepWrites == 0 {
		t.Fatal("control: a dimmer with a 2.5 s fade must ramp, but nothing faded; this test cannot see a fade")
	}
}

// A fade that is under way when the device is switched to switch mode ends there and then, at full.
func TestSwitchingToSwitchModeCutsAFadeShort(t *testing.T) {
	r := newRig(t, nil)
	mustOK(t, r.d.exec(func() error {
		return r.d.opApply(map[string]dbus.Variant{"Mode": v("dimmer"), "FadeOutMs": v(uint32(2500)), "FadeOnMs": v(uint32(2500))})
	}))
	mustOK(t, r.d.exec(func() error { return r.d.opSetBrightness(100) }))
	time.Sleep(200 * time.Millisecond)
	mustOK(t, r.d.exec(func() error { return r.d.opSetBrightness(10) })) // a long fade down is now under way
	var fading bool
	mustOK(t, r.d.exec(func() error { fading = r.d.fade != nil; return nil }))
	if !fading {
		t.Skip("no fade was under way to cut short")
	}
	mustOK(t, r.d.exec(func() error { return r.d.opApply(map[string]dbus.Variant{"Mode": v("switch")}) }))
	if step, relay := r.hw.State(); step != 1024 || !relay {
		t.Fatalf("switching to switch mode must latch full at once, got step=%d relay=%v", step, relay)
	}
	mustOK(t, r.d.exec(func() error { fading = r.d.fade != nil; return nil }))
	if fading {
		t.Fatal("a fade was still running after the switch to switch mode")
	}
}

// A dev deploy (or a crash) restarts dimmerd and configd together, and configd may not be on the bus yet when dimmerd
// asks for its saved settings. It used to settle for defaults at once (brightness 100) and a lit lamp went to full.
// Now it waits a few seconds for configd first.
func TestDaemonWaitsForConfigdBeforeSettlingForDefaults(t *testing.T) {
	calls := 0
	r := newRigWith(t, func(hw *pl7211.Fake, conf, marker string) {
		hw.Step, hw.Relay = 600, true // the lamp is lit at 60% in dimmer mode
		_ = os.WriteFile(marker, []byte("1\n"), 0644)
	}, func(o *Options) {
		o.ConfPath, o.Bus = "", "test"
		o.ConfigWait, o.ConfigPoll = 3*time.Second, 5*time.Millisecond
		o.FetchConfig = func(string) (map[string]string, bool) {
			calls++
			if calls <= 5 { // configd is not on the bus yet ...
				return nil, false
			}
			return map[string]string{"mode": "dimmer", "state": "on", "brightness": "60", "power_on": "restore", "fade_ms": "0"}, true
		}
	})
	if r.d.configFallback {
		t.Fatal("it gave up on configd, which answered on the sixth try")
	}
	if calls != 6 {
		t.Fatalf("it asked %d times, want 6 (it waited, then used the answer)", calls)
	}
	// ... and with its answer in hand it restarts as it always did: it mirrors the live lamp and touches nothing.
	s := r.d.snapshot()
	if s.Mode != "dimmer" || !s.On || s.Brightness != 60 {
		t.Fatalf("the saved settings were not used: %+v", s)
	}
	if r.hw.Applies != 0 || r.hw.ColdInits != 0 {
		t.Fatalf("the lamp was touched (applies=%d)", r.hw.Applies)
	}
	if step, relay := r.hw.State(); step != 600 || !relay {
		t.Fatalf("the lamp changed: %d/%v", step, relay)
	}
}

// If configd never answers the daemon is a switch that is off, and a lit lamp goes straight to off: it is never driven
// through an ON state (a mirrored ON at the default brightness would have sent it to full first).
func TestWithoutConfigdTheDaemonComesUpOffInSwitchModeWithoutAnOnStep(t *testing.T) {
	start := time.Now()
	r := newRigWith(t, func(hw *pl7211.Fake, conf, marker string) {
		hw.Step, hw.Relay = 124, true // lit at about 4%
		_ = os.WriteFile(marker, []byte("1\n"), 0644)
	}, func(o *Options) {
		o.ConfPath, o.Bus = "", "test"
		o.ConfigWait, o.ConfigPoll = 150*time.Millisecond, 10*time.Millisecond
		o.FetchConfig = func(string) (map[string]string, bool) { return nil, false }
	})
	if waited := time.Since(start); waited < 150*time.Millisecond {
		t.Fatalf("it did not wait for configd: %v", waited)
	}
	if !r.d.configFallback {
		t.Fatal("it should be running on defaults")
	}
	s := r.d.snapshot()
	if s.Mode != "switch" || s.On || s.Brightness != 0 {
		t.Fatalf("want a switch that is off, got mode=%s on=%v brightness=%d", s.Mode, s.On, s.Brightness)
	}
	if step, relay := r.hw.State(); step != 0 || relay {
		t.Fatalf("the lamp must be off, got step=%d relay=%v", step, relay)
	}
	// One write to the chip, and it was the one that turned the lamp off: no write to an ON level, no ramp.
	if r.hw.Applies != 1 || r.hw.StepWrites != 0 || r.hw.ColdInits != 0 {
		t.Fatalf("the lamp went through something on the way to off: applies=%d stepWrites=%d cold=%d",
			r.hw.Applies, r.hw.StepWrites, r.hw.ColdInits)
	}
}

// The same when it is the first start since boot and the chip is already lit.
func TestWithoutConfigdAFirstStartWithALitChipAlsoGoesStraightToOff(t *testing.T) {
	r := newRigWith(t, func(hw *pl7211.Fake, conf, marker string) {
		hw.Step, hw.Relay = 600, true // no marker: not a daemon restart
	}, func(o *Options) {
		o.ConfPath, o.Bus = "", "test"
		o.ConfigWait, o.ConfigPoll = 50*time.Millisecond, 10*time.Millisecond
		o.FetchConfig = func(string) (map[string]string, bool) { return nil, false }
	})
	if step, relay := r.hw.State(); step != 0 || relay || r.hw.Applies != 1 || r.hw.StepWrites != 0 {
		t.Fatalf("want one write that turns it off, got step=%d relay=%v applies=%d", step, relay, r.hw.Applies)
	}
}

// A daemon with no bus to ask (the tests above this one, the -fake mode) has nothing to wait for.
func TestNoBusMeansNoWait(t *testing.T) {
	start := time.Now()
	newRig(t, nil)
	if time.Since(start) > time.Second {
		t.Fatal("a daemon with no bus waited for configd")
	}
}

// The bus service must not start before startup has read the saved settings: until then the daemon is on placeholder
// defaults, and a service that registers early publishes them (and configd saves them over the user's settings).
func TestReadyIsClosedOnlyAfterStartupHasReadTheSettings(t *testing.T) {
	release := make(chan struct{})
	asked := make(chan struct{}, 1)
	hw := pl7211.NewFake()
	hw.Step, hw.Relay = 600, true
	dir := t.TempDir()
	marker := filepath.Join(dir, "started")
	_ = os.WriteFile(marker, []byte("1\n"), 0644)
	d := New(Options{HW: hw, Bus: "test", MarkerPath: marker, PollEvery: time.Hour, SaveDelay: time.Hour,
		ConfigWait: 5 * time.Second, ConfigPoll: time.Millisecond,
		FetchConfig: func(string) (map[string]string, bool) {
			select {
			case asked <- struct{}{}:
			default:
			}
			<-release // configd is slow to answer
			return map[string]string{"mode": "dimmer", "state": "on", "brightness": "60", "fade_ms": "0", "curve": "scurve"}, true
		}})
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { d.Run(ctx); close(done) }()
	defer func() { cancel(); <-done }()

	<-asked
	select {
	case <-d.Ready():
		t.Fatal("Ready was closed before the settings had been read")
	case <-time.After(100 * time.Millisecond):
	}
	// What is published now is only a placeholder: Snapshot is what the bus would show.
	if got := d.Snapshot()["Mode"].Value(); got != "switch" {
		t.Fatalf("placeholder expected before startup finishes, got mode %v", got)
	}

	close(release)
	select {
	case <-d.Ready():
	case <-time.After(2 * time.Second):
		t.Fatal("Ready was never closed")
	}
	snap := d.Snapshot()
	if snap["Mode"].Value() != "dimmer" || snap["Curve"].Value() != "scurve" || snap["Brightness"].Value() != uint32(60) {
		t.Fatalf("once ready, the daemon shows the saved settings, got %v %v %v", snap["Mode"].Value(), snap["Curve"].Value(), snap["Brightness"].Value())
	}
}
