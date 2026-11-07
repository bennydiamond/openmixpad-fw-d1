// Package buttond implements mixpad_buttond: the userland gesture classifier
// for the MixPad D1 front button and the optional binding to org.mixpad.Dimmer.
//
// Layer 1 (btn_listener.sh + power-key.sh: 7-press recovery AP, 30 s reboot)
// stays independent; this daemon only reads the same evdev node non-exclusively.
package buttond

import "time"

// Params are the gesture timing parameters.
type Params struct {
	ClickTimeout  time.Duration // multi-click grouping window
	HoldThreshold time.Duration // press duration that starts a hold
	HoldTick      time.Duration // hold_tick period
	HoldMax       time.Duration // stop ticking after this (stay below the 30 s failsafe)
}

// DefaultParams matches the architecture document.
func DefaultParams() Params {
	return Params{ClickTimeout: 300 * time.Millisecond, HoldThreshold: 400 * time.Millisecond,
		HoldTick: 120 * time.Millisecond, HoldMax: 10 * time.Second}
}

// Gesture names emitted on the Action signal.
const (
	GPress       = "press"
	GRelease     = "release"
	GSingle      = "single_click"
	GDouble      = "double_click"
	GTriple      = "triple_click"
	GHoldStart   = "hold_start"
	GHoldTick    = "hold_tick"
	GHoldRelease = "hold_release"
)

// Machine is a pure, clock-injected gesture state machine.
type Machine struct {
	P    Params
	Emit func(gesture string, ms uint32)

	pressed   bool
	pressAt   time.Time
	holding   bool
	nextTick  time.Time
	clicks    int
	clickFrom time.Time // start of the click sequence (first press)
	clickDue  time.Time
}

func ms(d time.Duration) uint32 {
	if d < 0 {
		return 0
	}
	return uint32(d / time.Millisecond)
}

// Event feeds a physical press/release at time now.
func (m *Machine) Event(pressed bool, now time.Time) {
	m.Tick(now) // resolve anything already due before this edge
	if pressed == m.pressed {
		return
	}
	m.pressed = pressed
	if pressed {
		m.pressAt = now
		m.holding = false
		if m.clicks == 0 {
			m.clickFrom = now
		}
		m.clickDue = time.Time{}
		m.Emit(GPress, 0)
		return
	}
	dur := now.Sub(m.pressAt)
	m.Emit(GRelease, ms(dur))
	if m.holding {
		m.holding = false
		m.Emit(GHoldRelease, ms(dur))
		return
	}
	m.clicks++
	m.clickDue = now.Add(m.P.ClickTimeout)
}

// Tick resolves time-based transitions (hold start/ticks, click timeout).
func (m *Machine) Tick(now time.Time) {
	if m.pressed {
		if !m.holding && now.Sub(m.pressAt) >= m.P.HoldThreshold {
			m.flushClicks(now) // "click, then hold" = click action first, then the hold
			m.holding = true
			m.Emit(GHoldStart, ms(m.P.HoldThreshold))
			m.nextTick = m.pressAt.Add(m.P.HoldThreshold + m.P.HoldTick)
		}
		for m.holding && !now.Before(m.nextTick) && m.nextTick.Sub(m.pressAt) <= m.P.HoldMax {
			m.Emit(GHoldTick, ms(m.nextTick.Sub(m.pressAt)))
			m.nextTick = m.nextTick.Add(m.P.HoldTick)
		}
		return
	}
	if m.clicks > 0 && !now.Before(m.clickDue) {
		m.flushClicks(now)
	}
}

func (m *Machine) flushClicks(now time.Time) {
	n := m.clicks
	m.clicks = 0
	if n == 0 {
		return
	}
	total := ms(m.clickDue.Add(-m.P.ClickTimeout).Sub(m.clickFrom))
	if m.pressed { // flushed because a hold started
		total = ms(m.pressAt.Sub(m.clickFrom))
	}
	switch n {
	case 1:
		m.Emit(GSingle, total)
	case 2:
		m.Emit(GDouble, total)
	case 3:
		m.Emit(GTriple, total)
	default:
		// 4+ presses are reserved for the Layer 1 7-press recovery gesture: ignored here.
	}
}

// NextDeadline returns when Tick must be called next, if anything is pending.
func (m *Machine) NextDeadline() (time.Time, bool) {
	switch {
	case m.pressed && !m.holding:
		return m.pressAt.Add(m.P.HoldThreshold), true
	case m.pressed && m.holding:
		if m.nextTick.Sub(m.pressAt) > m.P.HoldMax {
			return time.Time{}, false
		}
		return m.nextTick, true
	case m.clicks > 0:
		return m.clickDue, true
	}
	return time.Time{}, false
}
