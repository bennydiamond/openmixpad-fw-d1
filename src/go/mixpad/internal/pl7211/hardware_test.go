package pl7211

import "testing"

// Raw readings taken from the development device with a 10 W LED bulb on the output, at the brightness shown, and
// the watts they were read as before (whole, raw >> 24) and now.
func TestWattsFromMeasuredRegisters(t *testing.T) {
	for _, c := range []struct {
		name      string
		raw       uint64
		want      float64
		wantWhole uint32
	}{
		{"100%", 0x00000a95b920, 10.585, 10},
		{"50%", 0x000003740d20, 3.453, 3},
		{"25%", 0x0000021941a0, 2.099, 2},
		{"10%", 0x0000014801e0, 1.281, 1},
		{"4%", 0x000000f545e0, 0.958, 0},
		{"1%", 0x000000d3a980, 0.827, 0},
		{"off", 0, 0, 0},
	} {
		t.Run(c.name, func(t *testing.T) {
			if got := Watts(c.raw); got != c.want {
				t.Errorf("Watts(%#x) = %v, want %v", c.raw, got, c.want)
			}
			if got := uint32(c.raw >> 24); got != c.wantWhole {
				t.Errorf("whole watts = %d, want %d", got, c.wantWhole)
			}
		})
	}
}

// Raw voltage readings from the development device, taken ten seconds apart at 4% brightness.
func TestVoltsFromMeasuredRegisters(t *testing.T) {
	for _, c := range []struct {
		raw  uint64
		want float64
	}{
		{0x00007748023e, 119.281},
		{0x000077221551, 119.133},
		{0x0000779707ad, 119.59},
		{0x000078121515, 120.071},
		{0x00007874f26b, 120.457},
	} {
		got := Volts(c.raw)
		if d := got - c.want; d > 0.006 || d < -0.006 { // to 10 mV
			t.Errorf("Volts(%#x) = %v, want about %v", c.raw, got, c.want)
		}
		if got != float64(int64(got*100+0.5))/100 {
			t.Errorf("Volts(%#x) = %v is not rounded to 10 mV", c.raw, got)
		}
	}
}
