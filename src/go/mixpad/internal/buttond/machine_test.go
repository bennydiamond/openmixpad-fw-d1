package buttond

import (
	"fmt"
	"testing"
	"time"
)

type rec struct{ log []string }

func (r *rec) emit(g string, ms uint32) { r.log = append(r.log, fmt.Sprintf("%s:%d", g, ms)) }
func (r *rec) take() []string           { l := r.log; r.log = nil; return l }

func newM() (*Machine, *rec, time.Time) {
	r := &rec{}
	return &Machine{P: DefaultParams(), Emit: r.emit}, r, time.Unix(1000, 0)
}

func at(t0 time.Time, ms int) time.Time { return t0.Add(time.Duration(ms) * time.Millisecond) }

func eq(t *testing.T, got []string, want ...string) {
	t.Helper()
	if fmt.Sprint(got) != fmt.Sprint(want) {
		t.Fatalf("got  %v\nwant %v", got, want)
	}
}

func TestSingleClick(t *testing.T) {
	m, r, t0 := newM()
	m.Event(true, t0)
	m.Event(false, at(t0, 80))
	eq(t, r.take(), "press:0", "release:80")
	m.Tick(at(t0, 300)) // 220ms after release: still inside window
	eq(t, r.take())
	m.Tick(at(t0, 381))
	eq(t, r.take(), "single_click:80")
}

func TestDoubleAndTripleClick(t *testing.T) {
	m, r, t0 := newM()
	m.Event(true, t0)
	m.Event(false, at(t0, 60))
	m.Event(true, at(t0, 200))
	m.Event(false, at(t0, 260))
	r.take()
	m.Tick(at(t0, 600))
	eq(t, r.take(), "double_click:260")

	m.Event(true, at(t0, 1000))
	m.Event(false, at(t0, 1050))
	m.Event(true, at(t0, 1150))
	m.Event(false, at(t0, 1200))
	m.Event(true, at(t0, 1300))
	m.Event(false, at(t0, 1350))
	r.take()
	m.Tick(at(t0, 1700))
	eq(t, r.take(), "triple_click:350")
}

func TestFourOrMoreClicksIgnoredForLayer1Failsafe(t *testing.T) {
	m, r, t0 := newM()
	for i := 0; i < 5; i++ {
		m.Event(true, at(t0, i*150))
		m.Event(false, at(t0, i*150+50))
	}
	r.take()
	m.Tick(at(t0, 2000))
	eq(t, r.take())
	if _, ok := m.NextDeadline(); ok {
		t.Fatal("machine must be idle afterwards")
	}
}

func TestHoldStartTicksRelease(t *testing.T) {
	m, r, t0 := newM()
	m.Event(true, t0)
	m.Tick(at(t0, 399))
	eq(t, r.take(), "press:0")
	m.Tick(at(t0, 400))
	eq(t, r.take(), "hold_start:400")
	m.Tick(at(t0, 650)) // ticks due at 520 and 640
	eq(t, r.take(), "hold_tick:520", "hold_tick:640")
	m.Event(false, at(t0, 700))
	eq(t, r.take(), "release:700", "hold_release:700")
	m.Tick(at(t0, 2000))
	eq(t, r.take()) // a hold never produces a click
}

func TestLateTickStillEmitsHoldBeforeRelease(t *testing.T) {
	m, r, t0 := newM()
	m.Event(true, t0)
	r.take()
	m.Event(false, at(t0, 900)) // loop was starved: no Tick between press and release
	got := r.take()
	eq(t, got, "hold_start:400", "hold_tick:520", "hold_tick:640", "hold_tick:760", "hold_tick:880", "release:900", "hold_release:900")
}

func TestHoldTickCappedBelowRebootFailsafe(t *testing.T) {
	m, r, t0 := newM()
	m.Event(true, t0)
	r.take()
	m.Tick(at(t0, 25000))
	n := 0
	for _, e := range r.take() {
		if len(e) > 9 && e[:9] == "hold_tick" {
			n++
		}
	}
	if n == 0 || n > 10000/120 {
		t.Fatalf("hold ticks must stop at HoldMax (got %d)", n)
	}
	if _, ok := m.NextDeadline(); ok {
		t.Fatal("no more deadlines once capped")
	}
}

func TestClickThenHoldFlushesClickFirst(t *testing.T) {
	m, r, t0 := newM()
	m.Event(true, t0)
	m.Event(false, at(t0, 50))
	m.Event(true, at(t0, 200)) // within window: continues sequence
	r.take()
	m.Tick(at(t0, 600)) // 400ms after second press => hold
	eq(t, r.take(), "single_click:200", "hold_start:400")
}

func TestDuplicateEdgesIgnored(t *testing.T) {
	m, r, t0 := newM()
	m.Event(true, t0)
	m.Event(true, at(t0, 10))
	eq(t, r.take(), "press:0")
	m.Event(false, at(t0, 20))
	m.Event(false, at(t0, 30))
	eq(t, r.take(), "release:20")
}

func TestNextDeadline(t *testing.T) {
	m, _, t0 := newM()
	if _, ok := m.NextDeadline(); ok {
		t.Fatal("idle")
	}
	m.Event(true, t0)
	if d, _ := m.NextDeadline(); !d.Equal(at(t0, 400)) {
		t.Fatalf("hold deadline %v", d)
	}
	m.Event(false, at(t0, 100))
	if d, _ := m.NextDeadline(); !d.Equal(at(t0, 400)) { // release@100 + 300
		t.Fatalf("click deadline %v", d)
	}
}
