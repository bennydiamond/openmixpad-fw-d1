package dimmerd

import (
	"fmt"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/pl7211"
)

// OpError carries an org.mixpad.Error.<Kind> name.
type OpError struct{ Kind, Msg string }

func (e *OpError) Error() string { return e.Kind + ": " + e.Msg }

func invalid(f string, a ...any) error { return &OpError{"InvalidArgument", fmt.Sprintf(f, a...)} }

func hwErr(err error) error {
	if err == nil {
		return nil
	}
	return &OpError{"HardwareUnavailable", err.Error()}
}

// exec runs an operation on the actor goroutine and returns its error.
func (d *Daemon) exec(fn func() error) error {
	var err error
	if e := d.do(func() { err = fn() }); e != nil {
		return &OpError{"HardwareUnavailable", e.Error()}
	}
	return err
}

func (d *Daemon) opSetOn(on bool) error {
	s := d.snapshot()
	b := s.Brightness
	if s.Mode == "switch" {
		if on {
			b = 100
		} else {
			b = 0
		}
	} else if on && !s.On {
		if s.DefaultOnEnabled && s.DefaultOn > 0 {
			b = s.DefaultOn
		} else if b < s.MinOn {
			b = s.MinOn
		}
	}
	var fadeDur uint32
	if on {
		fromB := uint32(0)
		if s.On {
			fromB = s.Brightness
		}
		fadeDur = scaleFade(s.FadeOnMs, fromB, b)
	} else {
		fromB := uint32(0)
		if s.On {
			fromB = s.Brightness
		}
		fadeDur = scaleFade(s.FadeOutMs, fromB, 0)
	}
	d.mutate(func(s *state) { s.On = on; s.Brightness = b })
	err := d.applyFaded(fadeDur)
	d.scheduleSave()
	return hwErr(err)
}

func (d *Daemon) opSetBrightness(b uint32) error {
	if b == 0 {
		return d.opSetOn(false)
	}
	if b > 100 {
		return invalid("brightness %d out of range 0..100", b)
	}
	s := d.snapshot()
	if s.Mode == "switch" {
		b = 100
	}
	fromB := uint32(0)
	if s.On {
		fromB = s.Brightness
	}
	baseFade := s.FadeOnMs
	if s.On && b < fromB {
		baseFade = s.FadeOutMs
	}
	fadeDur := scaleFade(baseFade, fromB, b)
	d.mutate(func(s *state) { s.Brightness = b; s.On = true })
	err := d.applyFaded(fadeDur)
	d.scheduleSave()
	return hwErr(err)
}

func (d *Daemon) opStep(delta int32) (uint32, error) {
	s := d.snapshot()
	if s.Mode == "switch" {
		if delta > 0 {
			if err := d.opSetBrightness(100); err != nil {
				return 0, err
			}
			return 100, nil
		}
		if delta < 0 {
			if err := d.opSetOn(false); err != nil {
				return 0, err
			}
			return 0, nil
		}
		if s.On {
			return 100, nil
		}
		return 0, nil
	}
	nb := int32(s.Brightness) + delta
	if nb < 1 {
		nb = 1
	}
	if nb > 100 {
		nb = 100
	}
	if !s.On {
		if delta <= 0 {
			return s.Brightness, nil
		}
	} else if uint32(nb) == s.Brightness {
		return s.Brightness, nil
	}
	fromB := uint32(0)
	if s.On {
		fromB = s.Brightness
	}
	baseFade := s.FadeOnMs
	if delta < 0 {
		baseFade = s.FadeOutMs
	}
	fadeDur := scaleFade(baseFade, fromB, uint32(nb))
	if fadeDur > 100 {
		fadeDur = 100 // keep hold-ramps continuous
	}
	d.mutate(func(s *state) { s.Brightness = uint32(nb); s.On = true })
	err := d.applyFaded(fadeDur)
	d.scheduleSave()
	return uint32(nb), hwErr(err)
}

func (d *Daemon) opToggle() (bool, error) {
	on := !d.snapshot().On
	return on, d.opSetOn(on)
}

func (d *Daemon) opReset() error {
	d.nextRecover = time.Time{}
	if err := d.recover(); err != nil {
		return hwErr(err)
	}
	d.o.OnFault(0, "dsp_reset")
	return nil
}

func toU32(v dbus.Variant) (uint32, bool) {
	switch x := v.Value().(type) {
	case uint32:
		return x, true
	case uint16:
		return uint32(x), true
	case uint8:
		return uint32(x), true
	case uint64:
		return uint32(x), x <= 1<<32-1
	case int32:
		return uint32(x), x >= 0
	case int64:
		return uint32(x), x >= 0 && x <= 1<<32-1
	}
	return 0, false
}

// opApply validates a batch of property updates atomically, then commits them.
func (d *Daemon) opApply(in map[string]dbus.Variant) error {
	cur := d.snapshot()
	ns, on, br := cur.Settings, cur.On, cur.Brightness
	var cfgChanged, outChanged, rtChanged, explicitBr bool
	var fadeOnVal, fadeOffVal, fadeLegacyVal *uint32

	for k, v := range in {
		switch k {
		case "Mode":
			x, ok := v.Value().(string)
			if !ok || (x != "switch" && x != "dimmer") {
				return invalid("Mode must be \"switch\" or \"dimmer\"")
			}
			ns.Mode, cfgChanged, outChanged = x, true, true
		case "State":
			x, ok := v.Value().(bool)
			if !ok {
				return invalid("State must be boolean")
			}
			on, rtChanged, outChanged = x, true, true
		case "Brightness":
			x, ok := toU32(v)
			if !ok || x < 1 || x > 100 {
				return invalid("Brightness must be 1..100")
			}
			br, explicitBr, rtChanged, outChanged = x, true, true, true
		case "MinBrightnessStep", "MaxBrightnessStep":
			x, ok := toU32(v)
			if !ok || x < 1 || x > 1024 {
				return invalid("%s must be 1..1024", k)
			}
			if k == "MinBrightnessStep" {
				ns.MinStep = uint16(x)
			} else {
				ns.MaxStep = uint16(x)
			}
			cfgChanged, outChanged = true, true
		case "Curve":
			x, ok := v.Value().(string)
			id, valid := pl7211.CurveID(x)
			if !ok || !valid {
				return invalid("unknown curve %v (use %v or 0..7)", v.Value(), pl7211.CurveNames)
			}
			ns.Curve, cfgChanged, outChanged = id, true, true
		case "FadeOnMs":
			x, ok := toU32(v)
			if !ok || x > 5000 {
				return invalid("FadeOnMs must be 0..5000")
			}
			fadeOnVal = &x
		case "FadeOutMs":
			x, ok := toU32(v)
			if !ok || x > 5000 {
				return invalid("FadeOutMs must be 0..5000")
			}
			fadeOffVal = &x
		case "FadeMs":
			x, ok := toU32(v)
			if !ok || x > 5000 {
				return invalid("FadeMs must be 0..5000")
			}
			fadeLegacyVal = &x
		case "PowerOnBehavior":
			x, ok := v.Value().(string)
			if !ok || (x != "restore" && x != "on" && x != "off") {
				return invalid("PowerOnBehavior must be restore|on|off")
			}
			ns.PowerOn, cfgChanged = x, true
		case "DefaultOnBrightness":
			x, ok := toU32(v)
			if !ok || x > 100 {
				return invalid("DefaultOnBrightness must be 0..100")
			}
			ns.DefaultOn, cfgChanged = x, true
		case "DefaultOnEnabled":
			x, ok := v.Value().(bool)
			if !ok {
				return invalid("DefaultOnEnabled must be boolean")
			}
			ns.DefaultOnEnabled, cfgChanged = x, true
		case "MinOnBrightness":
			x, ok := toU32(v)
			if !ok || x < 1 || x > 100 {
				return invalid("MinOnBrightness must be 1..100")
			}
			ns.MinOn, cfgChanged = x, true
		default:
			return invalid("unknown or read-only property %q", k)
		}
	}
	if fadeLegacyVal != nil {
		ns.FadeMs = *fadeLegacyVal
		if fadeOnVal == nil {
			fadeOnVal = fadeLegacyVal
		}
		if fadeOffVal == nil {
			fadeOffVal = fadeLegacyVal
		}
		cfgChanged = true
	}
	if fadeOnVal != nil {
		ns.FadeOnMs = *fadeOnVal
		ns.FadeMs = *fadeOnVal
		cfgChanged = true
	}
	if fadeOffVal != nil {
		ns.FadeOutMs = *fadeOffVal
		cfgChanged = true
	}
	if ns.MinStep > ns.MaxStep {
		return invalid("MinBrightnessStep (%d) must be <= MaxBrightnessStep (%d)", ns.MinStep, ns.MaxStep)
	}
	if ns.Mode == "switch" {
		if on {
			br = 100
		} else {
			br = 0
		}
		rtChanged = true
	} else if on && !cur.On && !explicitBr {
		if ns.DefaultOn > 0 {
			br = ns.DefaultOn
			rtChanged = true
		} else if br < ns.MinOn {
			br = ns.MinOn
			rtChanged = true
		}
	}

	d.mutate(func(s *state) { s.Settings, s.On, s.Brightness = ns, on, br })
	var err error
	if outChanged {
		var fadeDur uint32
		if on != cur.On {
			if on {
				fadeDur = scaleFade(ns.FadeOnMs, 0, br)
			} else {
				fromB := uint32(0)
				if cur.On {
					fromB = cur.Brightness
				}
				fadeDur = scaleFade(ns.FadeOutMs, fromB, 0)
			}
		} else if on {
			if br >= cur.Brightness {
				fadeDur = scaleFade(ns.FadeOnMs, cur.Brightness, br)
			} else {
				fadeDur = scaleFade(ns.FadeOutMs, cur.Brightness, br)
			}
		}
		err = d.applyFaded(fadeDur)
	}
	if cfgChanged {
		d.save()
	} else if rtChanged {
		d.scheduleSave()
	}
	return hwErr(err)
}

// Snapshot returns all D-Bus properties (goroutine-safe).
func (d *Daemon) Snapshot() map[string]dbus.Variant {
	s := d.snapshot()
	return map[string]dbus.Variant{
		"Mode":                dbus.MakeVariant(s.Mode),
		"State":               dbus.MakeVariant(s.On),
		"Brightness":          dbus.MakeVariant(s.Brightness),
		"MinBrightnessStep":   dbus.MakeVariant(uint32(s.MinStep)),
		"MaxBrightnessStep":   dbus.MakeVariant(uint32(s.MaxStep)),
		"Curve":               dbus.MakeVariant(pl7211.CurveNames[s.Curve]),
		"FadeOnMs":            dbus.MakeVariant(s.FadeOnMs),
		"FadeOutMs":           dbus.MakeVariant(s.FadeOutMs),
		"FadeMs":              dbus.MakeVariant(s.FadeMs),
		"PowerOnBehavior":     dbus.MakeVariant(s.PowerOn),
		"DefaultOnBrightness": dbus.MakeVariant(s.DefaultOn),
		"DefaultOnEnabled":    dbus.MakeVariant(s.DefaultOnEnabled),
		"MinOnBrightness":     dbus.MakeVariant(s.MinOn),
		"RawConductionStep":   dbus.MakeVariant(s.RawStep),
		"RelayClosed":         dbus.MakeVariant(s.RelayClosed),
		"DspRunning":          dbus.MakeVariant(s.DspRunning),
		"DspVersion":          dbus.MakeVariant(s.DspVersion),
		"VoltageRms":          dbus.MakeVariant(s.Volts),
		"PowerWatts":          dbus.MakeVariant(s.Watts),
		"AlarmRaw":            dbus.MakeVariant(s.AlarmRaw),
		"AlarmStatus":         dbus.MakeVariant(s.AlarmStatus),
	}
}

// PollNow forces a full telemetry cycle (used by tests).
func (d *Daemon) PollNow() { _ = d.do(d.pollOnce) }

// PollTick advances one 1-second slot of the staggered runtime polling schedule (used by tests).
func (d *Daemon) PollTick() { _ = d.do(d.poll) }
