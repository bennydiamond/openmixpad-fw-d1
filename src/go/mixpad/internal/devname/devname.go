// Package devname is how the device names itself: the device name the user types in System & Time (or the default
// built from the Wi-Fi MAC), and the hostname derived from it. configd applies the hostname; the device package
// reports the name.
package devname

import (
	"net"
	"strings"
)

// FallbackHostname is used when nothing usable can be derived (no name, no MAC).
const FallbackHostname = "mixpad-d1"

// MaxSSID is the longest Wi-Fi network name, in bytes.
const MaxSSID = 32

// MaxImprovName is the longest name a Bluetooth LE scan response holds (31 bytes, 2 of them for its length and type).
const MaxImprovName = 29

const recoverySuffix = "-Recovery"

// Effective is the name the device goes by: what the user typed (system.device_name), or, when that is empty,
// "OpenMixPad-" and the last three bytes of the Wi-Fi MAC ("00:11:22:12:34:56" gives "OpenMixPad-123456"). Home
// Assistant builds its device name, and so the entity ids, from it, and the hostname comes from it too. The light's
// own name (dimmer.name) is a different thing: it is what the touch screen shows.
func Effective(userSet, mac string) string {
	if name := strings.TrimSpace(userSet); name != "" {
		return name
	}
	return Default(mac)
}

// Default is the name used while the user has not set one.
func Default(mac string) string {
	hex := strings.ToUpper(strings.NewReplacer(":", "", "-", "").Replace(strings.TrimSpace(mac)))
	if len(hex) < 6 {
		return "OpenMixPad"
	}
	return "OpenMixPad-" + hex[len(hex)-6:]
}

// WifiMAC is the MAC address of wlan0, or "" when it cannot be read.
func WifiMAC() string {
	if iface, err := net.InterfaceByName("wlan0"); err == nil {
		return iface.HardwareAddr.String()
	}
	return ""
}

// Hostname turns a device name into a valid hostname (an RFC 1123 label: letters, digits and interior hyphens,
// at most 63 characters): accented letters lose their accent, every other run of characters becomes one hyphen, and
// the hyphens at the ends go. "Salle à manger" gives "Salle-a-manger". It returns "" when nothing is left (a name
// made only of symbols).
func Hostname(name string) string {
	var b strings.Builder
	dash := false
	for _, r := range name {
		if repl, ok := transliterate[r]; ok {
			b.WriteString(repl)
			dash = false
			continue
		}
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9':
			b.WriteRune(r)
			dash = false
		default:
			if b.Len() > 0 && !dash {
				b.WriteByte('-')
				dash = true
			}
		}
	}
	out := strings.TrimRight(b.String(), "-")
	if len(out) > 63 {
		out = strings.TrimRight(out[:63], "-")
	}
	return out
}

// HostnameOf is the hostname of a device whose user-set name is userSet: the hostname of its effective name, or of
// the default name when that leaves nothing, or FallbackHostname.
func HostnameOf(userSet, mac string) string {
	if h := Hostname(Effective(userSet, mac)); h != "" {
		return h
	}
	if h := Hostname(Default(mac)); h != "" {
		return h
	}
	return FallbackHostname
}

// ImprovName is the name of the Bluetooth setup (Improv): what the user typed (system.improv_name), or the hostname.
func ImprovName(userSet, hostname string) string {
	if name := strings.TrimSpace(userSet); name != "" {
		return name
	}
	return DefaultImprovName(hostname)
}

// DefaultImprovName is the hostname, cut to what a Bluetooth advertisement has room for.
func DefaultImprovName(hostname string) string {
	return cutHostname(hostname, MaxImprovName)
}

// RecoverySSID is the name of the recovery hotspot: what the user typed (system.recovery_ssid), or the default name.
func RecoverySSID(userSet, hostname string) string {
	if name := strings.TrimSpace(userSet); name != "" {
		return name
	}
	return DefaultRecoverySSID(hostname)
}

// DefaultRecoverySSID is the hostname, cut to what an SSID leaves room for, and "-Recovery".
func DefaultRecoverySSID(hostname string) string {
	return cutHostname(hostname, MaxSSID-len(recoverySuffix)) + recoverySuffix
}

func cutHostname(hostname string, room int) string {
	if len(hostname) > room {
		return strings.TrimRight(hostname[:room], "-")
	}
	return hostname
}

// transliterate covers the Latin-1 and the common Latin Extended-A letters, which is what people write names in.
var transliterate = map[rune]string{
	'à': "a", 'á': "a", 'â': "a", 'ã': "a", 'ä': "a", 'å': "a", 'ā': "a", 'ă': "a", 'ą': "a",
	'À': "A", 'Á': "A", 'Â': "A", 'Ã': "A", 'Ä': "A", 'Å': "A", 'Ā': "A", 'Ă': "A", 'Ą': "A",
	'ç': "c", 'ć': "c", 'č': "c", 'Ç': "C", 'Ć': "C", 'Č': "C",
	'ď': "d", 'Ď': "D", 'đ': "d", 'Đ': "D",
	'è': "e", 'é': "e", 'ê': "e", 'ë': "e", 'ē': "e", 'ę': "e", 'ě': "e",
	'È': "E", 'É': "E", 'Ê': "E", 'Ë': "E", 'Ē': "E", 'Ę': "E", 'Ě': "E",
	'ì': "i", 'í': "i", 'î': "i", 'ï': "i", 'ī': "i", 'Ì': "I", 'Í': "I", 'Î': "I", 'Ï': "I", 'Ī': "I",
	'ł': "l", 'Ł': "L", 'ĺ': "l", 'ľ': "l",
	'ñ': "n", 'ń': "n", 'ň': "n", 'Ñ': "N", 'Ń': "N", 'Ň': "N",
	'ò': "o", 'ó': "o", 'ô': "o", 'õ': "o", 'ö': "o", 'ø': "o", 'ō': "o", 'ő': "o",
	'Ò': "O", 'Ó': "O", 'Ô': "O", 'Õ': "O", 'Ö': "O", 'Ø': "O", 'Ō': "O", 'Ő': "O",
	'ŕ': "r", 'ř': "r", 'Ŕ': "R", 'Ř': "R",
	'ś': "s", 'š': "s", 'ş': "s", 'Ś': "S", 'Š': "S", 'Ş': "S",
	'ť': "t", 'ţ': "t", 'Ť': "T", 'Ţ': "T",
	'ù': "u", 'ú': "u", 'û': "u", 'ü': "u", 'ū': "u", 'ů': "u", 'ű': "u", 'ų': "u",
	'Ù': "U", 'Ú': "U", 'Û': "U", 'Ü': "U", 'Ū': "U", 'Ů': "U", 'Ű': "U", 'Ų': "U",
	'ý': "y", 'ÿ': "y", 'Ý': "Y", 'Ÿ': "Y",
	'ź': "z", 'ż': "z", 'ž': "z", 'Ź': "Z", 'Ż': "Z", 'Ž': "Z",
	'æ': "ae", 'Æ': "AE", 'œ': "oe", 'Œ': "OE", 'ß': "ss",
}
