package devname

import (
	"strings"
	"testing"
)

func TestEffective(t *testing.T) {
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
			if got := Effective(c.userSet, c.mac); got != c.want {
				t.Fatalf("Effective(%q, %q) = %q, want %q", c.userSet, c.mac, got, c.want)
			}
		})
	}
}

// The hostname follows the device name, as a valid RFC 1123 label.
func TestHostname(t *testing.T) {
	cases := []struct{ name, in, want string }{
		{"the default name is already a hostname", "OpenMixPad-123456", "OpenMixPad-123456"},
		{"accents lose their accent", "Salle à manger", "Salle-a-manger"},
		{"capitals and digits are kept", "Chambre 2 Étage", "Chambre-2-Etage"},
		{"a run of separators is one hyphen", "Kitchen   --  lamp", "Kitchen-lamp"},
		{"symbols at the ends go", "  *Cuisine!  ", "Cuisine"},
		{"ligatures", "Œuvre ß", "OEuvre-ss"},
		{"underscores and dots are not allowed", "my_device.local", "my-device-local"},
		{"nothing usable left", "***", ""},
		{"empty", "", ""},
		{"a non-latin name has nothing usable", "リビング", ""},
		{"a leading hyphen never survives", "-x", "x"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if got := Hostname(c.in); got != c.want {
				t.Fatalf("Hostname(%q) = %q, want %q", c.in, got, c.want)
			}
		})
	}
	long := Hostname(strings.Repeat("abcdefghi-", 12)) // 120 characters, with hyphens where a cut could land
	if len(long) > 63 || long == "" || strings.HasSuffix(long, "-") {
		t.Fatalf("a long name must be cut to a valid label of at most 63 characters, got %q (%d)", long, len(long))
	}
}

func TestHostnameOf(t *testing.T) {
	const mac = "00:11:22:12:34:56"
	for _, c := range []struct{ name, userSet, mac, want string }{
		{"no name: the default", "", mac, "OpenMixPad-123456"},
		{"a name", "Salle à manger", mac, "Salle-a-manger"},
		{"a name with no usable character falls back to the default", "リビング", mac, "OpenMixPad-123456"},
		{"nothing at all", "", "", "OpenMixPad"},
	} {
		t.Run(c.name, func(t *testing.T) {
			if got := HostnameOf(c.userSet, c.mac); got != c.want {
				t.Fatalf("HostnameOf(%q, %q) = %q, want %q", c.userSet, c.mac, got, c.want)
			}
		})
	}
	// With no name and no MAC there is still a hostname that is valid.
	if got := HostnameOf("リビング", ""); got != "OpenMixPad" {
		t.Fatalf("got %q", got)
	}
}

func TestRecoverySSID(t *testing.T) {
	for _, c := range []struct{ name, userSet, hostname, want string }{
		{"the hostname by default", "", "OpenMixPad-123456", "OpenMixPad-123456-Recovery"},
		{"a blank name is not a name", "  ", "Cuisine", "Cuisine-Recovery"},
		{"what the user typed, as it is", " My hotspot ", "Cuisine", "My hotspot"},
		{"a long hostname is cut to fit", "", "abcdefghijklmnopqrstuvwxyz", "abcdefghijklmnopqrstuvw-Recovery"},
		{"no double hyphen at the cut", "", "abcdefghijklmnopqrstuv-xyz", "abcdefghijklmnopqrstuv-Recovery"},
	} {
		t.Run(c.name, func(t *testing.T) {
			got := RecoverySSID(c.userSet, c.hostname)
			if got != c.want || len(got) > MaxSSID {
				t.Fatalf("RecoverySSID = %q, want %q", got, c.want)
			}
		})
	}
}

func TestImprovName(t *testing.T) {
	for _, c := range []struct{ userSet, hostname, want string }{
		{"", "OpenMixPad-123456", "OpenMixPad-123456"},
		{" My mixpad ", "Cuisine", "My mixpad"},
		{"", "abcdefghijklmnopqrstuvwxyzab-defg", "abcdefghijklmnopqrstuvwxyzab"},
	} {
		if got := ImprovName(c.userSet, c.hostname); got != c.want || len(got) > MaxImprovName {
			t.Errorf("ImprovName(%q, %q) = %q, want %q", c.userSet, c.hostname, got, c.want)
		}
	}
}
