package device

import "testing"

func u(v uint32) *uint32 { return &v }

func TestDimmerTargetPct(t *testing.T) {
	cases := []struct {
		name string
		ctrl DimmerControl
		want *uint32 // nil: no brightness requested
		err  bool
	}{
		{"nothing", DimmerControl{State: "ON"}, nil, false},
		{"pct passes through", DimmerControl{BrightnessPct: u(75)}, u(75), false},
		{"pct above 100 is clamped", DimmerControl{BrightnessPct: u(250)}, u(100), false},
		{"255 is 100%", DimmerControl{Brightness255: u(255)}, u(100), false},
		{"191 is 75%", DimmerControl{Brightness255: u(191)}, u(75), false},
		{"brightness is the same 0..255 scale", DimmerControl{Brightness: u(191)}, u(75), false},
		{"above 255 is clamped", DimmerControl{Brightness255: u(900)}, u(100), false},
		{"0 is off", DimmerControl{Brightness255: u(0)}, u(0), false},
		{"pct 0 is off", DimmerControl{BrightnessPct: u(0)}, u(0), false},
		{"the lowest on level is 1%, never off", DimmerControl{Brightness255: u(1)}, u(1), false},
		{"two spellings is an error", DimmerControl{Brightness: u(10), Brightness255: u(10)}, nil, true},
		{"pct and 255 is an error", DimmerControl{BrightnessPct: u(50), Brightness255: u(128)}, nil, true},
		{"all three is an error", DimmerControl{Brightness: u(1), BrightnessPct: u(1), Brightness255: u(1)}, nil, true},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got, err := dimmerTargetPct(c.ctrl)
			if (err != nil) != c.err {
				t.Fatalf("error = %v, want error: %v", err, c.err)
			}
			switch {
			case c.want == nil && got != nil:
				t.Fatalf("got %d, want no brightness", *got)
			case c.want != nil && (got == nil || *got != *c.want):
				t.Fatalf("got %v, want %d", got, *c.want)
			}
		})
	}
}

// A rejected request must change nothing: no D-Bus call is made (the manager here has no bus, so any
// attempt would say "dbus unavailable" instead).
func TestSetDimmerRejectsAmbiguousBrightnessFirst(t *testing.T) {
	m := &Manager{}
	_, err := m.SetDimmer(DimmerControl{Mode: "dimmer", Brightness: u(10), BrightnessPct: u(10)})
	if err == nil || err.Error() != "set only one of brightness, brightness_pct and brightness_255" {
		t.Fatalf("got %v", err)
	}
}

// brightness_255 was once dropped between the WebSocket parser and SetDimmer, and the first fix missed this hop:
// every brightness spelling in a "dimmer" command must arrive in the DimmerControl.
func TestDimmerControlFromWSCarriesEveryBrightness(t *testing.T) {
	got := dimmerControlFromWS(WSCommand{Cmd: "dimmer", Brightness: u(1), BrightnessPct: u(2), Brightness255: u(3)})
	if got.Brightness == nil || *got.Brightness != 1 ||
		got.BrightnessPct == nil || *got.BrightnessPct != 2 ||
		got.Brightness255 == nil || *got.Brightness255 != 3 {
		t.Fatalf("a brightness field was lost: %+v", got)
	}
	// And so the ambiguous command is refused, not half-applied.
	if _, err := dimmerTargetPct(got); err == nil {
		t.Fatal("three brightness fields should be refused")
	}
}
