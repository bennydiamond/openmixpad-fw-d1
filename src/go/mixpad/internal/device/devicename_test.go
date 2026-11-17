package device

import "testing"

func TestEffectiveDeviceName(t *testing.T) {
	const mac = "00:11:22:12:34:56" // the Wi-Fi MAC of the development device
	cases := []struct{ name, userSet, mac, want string }{
		{"nothing set: the last three bytes of the MAC", "", mac, "OpenMixPad-123456"},
		{"blank counts as nothing", "   ", mac, "OpenMixPad-123456"},
		{"what the user typed wins", "Cuisine", mac, "Cuisine"},
		{"surrounding space is dropped", "  Cuisine ", mac, "Cuisine"},
		{"lower case MAC is shown upper case", "", "00:11:22:12:34:56", "OpenMixPad-123456"},
		{"dashes work as well as colons", "", "00-11-22-12-34-56", "OpenMixPad-123456"},
		{"no MAC yet", "", "", "OpenMixPad"},
		{"a MAC too short to use", "", "E5:96", "OpenMixPad"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if got := EffectiveDeviceName(c.userSet, c.mac); got != c.want {
				t.Fatalf("EffectiveDeviceName(%q, %q) = %q, want %q", c.userSet, c.mac, got, c.want)
			}
		})
	}
}
