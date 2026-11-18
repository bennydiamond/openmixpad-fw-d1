package pl7211

import "testing"

func TestMapCurveEndpointsAndMonotonic(t *testing.T) {
	for c := 0; c < len(CurveNames); c++ {
		if got := MapCurve(c, 0, 150, 1024); got != 0 {
			t.Errorf("curve %d: 0%% must be 0, got %d", c, got)
		}
		if got := MapCurve(c, 100, 150, 1024); got != 1024 {
			t.Errorf("curve %d: 100%% must reach max, got %d", c, got)
		}
		if got := MapCurve(c, 100, 150, 800); got != 800 {
			t.Errorf("curve %d: 100%% must honor max ceiling, got %d", c, got)
		}
		prev := uint16(0)
		for b := 1; b <= 100; b++ {
			s := MapCurve(c, b, 150, 1000)
			if s < 150 || s > 1000 {
				t.Fatalf("curve %d b=%d: step %d outside [150,1000]", c, b, s)
			}
			if s < prev {
				t.Fatalf("curve %d not monotonic at %d%% (%d < %d)", c, b, s, prev)
			}
			prev = s
		}
	}
}

func TestMapCurveMatchesStockAlgorithmAtMax1024(t *testing.T) {
	// Stock: P = min + (c-cmin)*(1024-min)/(cmax-cmin), index = brightness_255.
	curve, minStep := 1, uint16(150)
	for _, pct := range []int{1, 10, 33, 50, 75, 100} {
		idx := (pct*255 + 50) / 100
		c := allCurves[curve]
		want := uint32(minStep) + (uint32(c[idx])-uint32(c[1]))*uint32(1024-minStep)/(uint32(c[255])-uint32(c[1]))
		if got := MapCurve(curve, pct, minStep, 1024); uint32(got) != want {
			t.Errorf("pct %d: got %d want %d", pct, got, want)
		}
	}
}

func TestCurveID(t *testing.T) {
	for i, n := range CurveNames {
		if id, ok := CurveID(n); !ok || id != i {
			t.Errorf("%s -> %d,%v", n, id, ok)
		}
	}
	if id, ok := CurveID("3"); !ok || id != 3 {
		t.Error("numeric curve id")
	}
	if id, ok := CurveID("square"); !ok || id != 6 {
		t.Errorf("square -> %d,%v", id, ok)
	}
	if id, ok := CurveID("exponential"); !ok || id != 7 {
		t.Errorf("exponential -> %d,%v", id, ok)
	}
	if _, ok := CurveID("9"); ok {
		t.Error("9 must be invalid")
	}
}

func TestUnmapCurveRoundTrip(t *testing.T) {
	for c := 0; c < len(CurveNames); c++ {
		if got := UnmapCurve(c, 0, 100, 1024); got != 0 {
			t.Fatalf("curve %d step 0: got %v want 0", c, got)
		}
		for _, pct := range []int{10, 25, 50, 75, 100} {
			step := MapCurve(c, pct, 100, 1024)
			gotPct := int(UnmapCurve(c, step, 100, 1024)*100 + 0.5)
			if gotPct < pct-1 || gotPct > pct+1 {
				t.Fatalf("curve %d pct %d (step %d): round-trip got %d%%", c, pct, step, gotPct)
			}
		}
	}
}

func TestDecodeAlarm(t *testing.T) {
	cases := map[uint16]string{0: "ok", 0x0002: "power_fault", 0x4000: "overtemp", 0x4002: "power_fault,overtemp"}
	for raw, want := range cases {
		if got := DecodeAlarm(raw); got != want {
			t.Errorf("0x%04X -> %q want %q", raw, got, want)
		}
	}
}

func TestCRC8KnownProperties(t *testing.T) {
	if CRC8(nil) != 0 {
		t.Error("crc of empty must be 0")
	}
	if CRC8([]byte{0x12}) == CRC8([]byte{0x13}) {
		t.Error("crc must differ for different data")
	}
}

func TestBlobIsExactlyOneImageWithExpectedVersion(t *testing.T) {
	if len(dspCodeBlob) != 2048 {
		t.Fatalf("blob length %d", len(dspCodeBlob))
	}
	if got := [4]byte{dspCodeBlob[0x7FC], dspCodeBlob[0x7FD], dspCodeBlob[0x7FE], dspCodeBlob[0x7FF]}; got != expectedVersion {
		t.Fatalf("blob version bytes %x != %x", got, expectedVersion)
	}
}
