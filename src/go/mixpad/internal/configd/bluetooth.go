package configd

import (
	"regexp"
	"strings"
)

// The "bluetooth" namespace: the Home Assistant Bluetooth proxy, which mixpad_btd runs
// (docs/architecture/ha_bluetooth_proxy_design.md §5). scan_window_pct and coex_policy are stored now and applied once
// the fork of btproxy can change its scan (Phase 2).

var bluetoothKeys = []string{"proxy_enabled", "connection_slots", "scan_window_pct", "scan_mode", "coex_policy",
	"adv_deny", "adv_deny_notes", "adv_deny_random", "avoid_wifi", "friendly_name"}

func bluetoothDefaults() map[string]string {
	return map[string]string{
		"proxy_enabled":    "false",
		"connection_slots": "2",
		"scan_window_pct":  "9",
		"scan_mode":        "auto",
		"coex_policy":      "reduce",
		"adv_deny":         "",
		"adv_deny_notes":   "",
		"adv_deny_random":  "false",
		"avoid_wifi":       "true",
		"friendly_name":    "",
	}
}

// An advertisement filter entry, as btproxy takes it: an address or an address prefix (hex bytes and colons), a
// 16-bit, 32-bit or 128-bit service UUID after "uuid:", a manufacturer id after "mfr:", or a static beacon id
// ("ibeacon:<uuid>[:major:minor]", "eddystone:<hex>", "altbeacon:<hex>").
var advFilterEntry = regexp.MustCompile(`^(?:[0-9A-Fa-f]{2}(?::[0-9A-Fa-f]{2}){0,5}|uuid:[0-9A-Fa-f-]{4,36}|mfr:(?:0x)?[0-9A-Fa-f]{1,4}|ibeacon:[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}(?::[0-9]{1,5}:[0-9]{1,5})?|eddystone:(?:[0-9A-Fa-f]{20}|[0-9A-Fa-f]{32})|altbeacon:[0-9A-Fa-f]{40})$`)

func validateBluetooth(m map[string]string) error {
	for _, k := range []string{"proxy_enabled", "adv_deny_random", "avoid_wifi"} {
		if m[k] != "true" && m[k] != "false" {
			return invalid("bluetooth.%s must be true|false", k)
		}
	}
	if _, err := checkRange(m["connection_slots"], 1, 3, "bluetooth.connection_slots"); err != nil {
		return err
	}
	if _, err := checkRange(m["scan_window_pct"], 1, 100, "bluetooth.scan_window_pct"); err != nil {
		return err
	}
	switch m["scan_mode"] {
	case "auto", "passive", "active":
	default:
		return invalid("bluetooth.scan_mode must be auto|passive|active")
	}
	switch m["coex_policy"] {
	case "ignore", "reduce", "pause":
	default:
		return invalid("bluetooth.coex_policy must be ignore|reduce|pause")
	}
	if deny := m["adv_deny"]; deny != "" {
		if len(deny) > 1024 {
			return invalid("bluetooth.adv_deny is longer than 1024 characters")
		}
		for _, e := range strings.Split(deny, ",") {
			if !advFilterEntry.MatchString(strings.TrimSpace(e)) {
				return invalid("bluetooth.adv_deny entry %q is not an address, an address prefix, uuid:<uuid> or mfr:<id>", e)
			}
		}
	}
	if notes := m["adv_deny_notes"]; len(notes) > 4096 {
		return invalid("bluetooth.adv_deny_notes is longer than 4096 characters")
	}
	if err := checkPrintableMaxLen(m["friendly_name"], 64, "bluetooth.friendly_name"); err != nil {
		return err
	}
	return nil
}
