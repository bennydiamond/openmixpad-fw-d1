package logx

import "testing"

func TestClassifyAndSeverityThreshold(t *testing.T) {
	cases := []struct {
		in   string
		want int
	}{
		{"hardware alarm: power_fault (0x0002): emergency shutdown", SevErr},
		{"PL7211 comm lost: read timeout", SevErr},
		{"warning: dimmer configured but status refresh failed", SevWarning},
		{"PL7211 not answering: cold init", SevWarning},
		{"on system bus as org.mixpad.Dimmer", SevNotice},
		{"adopted running PL7211 (dsp 2024-03-05:0x2A)", SevNotice},
		{"loaded config from org.mixpad.Config", SevInfo},
		{"debug: poll slot 2 watts=15", SevDebug},
		{"[VERBOSE] raw uart frame 81 00", SevDebug},
	}
	for _, tc := range cases {
		got, _ := Classify(tc.in)
		if got != tc.want {
			t.Errorf("Classify(%q) = %d (%s), want %d (%s)", tc.in, got, SeverityName(got), tc.want, SeverityName(tc.want))
		}
	}

	if !SetMaxSeverity("warning") || MaxSeverity() != SevWarning {
		t.Fatal("SetMaxSeverity(warning) failed")
	}
	if BusyBoxLogLevel(SevWarning) != 5 {
		t.Fatalf("BusyBoxLogLevel(warning) = %d, want 5", BusyBoxLogLevel(SevWarning))
	}
	SetMaxSeverity("info")
}

