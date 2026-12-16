package device

import "testing"

func TestParseLoadAvg(t *testing.T) {
	load1, load5, load15 := parseLoadAvg("0.42 0.35 0.28 2/143 1234\n")
	if load1 != 0.42 || load5 != 0.35 || load15 != 0.28 {
		t.Fatalf("got (%v, %v, %v), want (0.42, 0.35, 0.28)", load1, load5, load15)
	}
}

func TestParseCPUStatAndTracker(t *testing.T) {
	sample1 := "cpu  100 0 50 850 0 0 0 0 0 0\ncpu0 50 0 25 425 0 0 0 0 0 0\n"
	tot1, idle1, ok := parseCPUStat(sample1)
	if !ok || tot1 != 1000 || idle1 != 850 {
		t.Fatalf("sample1 got (%d, %d, %v), want (1000, 850, true)", tot1, idle1, ok)
	}

	var tr cpuUsageTracker
	if got := tr.update(tot1, idle1); got != 15.0 {
		t.Fatalf("first sample got %v, want 15.0", got)
	}

	// Next interval: +40 busy, +60 idle = 40% CPU
	if got := tr.update(1100, 910); got != 40.0 {
		t.Fatalf("second sample got %v, want 40.0", got)
	}

	// Same total returns last value without resetting to 0
	if got := tr.update(1100, 910); got != 40.0 {
		t.Fatalf("unchanged sample got %v, want 40.0", got)
	}
}
