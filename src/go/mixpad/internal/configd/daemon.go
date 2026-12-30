// Package configd implements mixpad_configd: the central configuration owner
// for all MixPad daemons, exposing org.mixpad.Config on D-Bus and persisting
// validated, versioned JSON namespace files in /userdata/cfg/.
package configd

import (
	"encoding/json"
	"fmt"
	"log"
	"math"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"

	"mixpad/internal/colourcat"
	"mixpad/internal/devname"
	"mixpad/internal/i18n"
	"mixpad/internal/logx"
	"mixpad/internal/persistconf"
	"mixpad/internal/pl7211"
	"mixpad/internal/systime"
)

// OpError carries an org.mixpad.Error.<Kind> D-Bus error.
type OpError struct {
	Kind string
	Msg  string
}

func (e *OpError) Error() string { return e.Kind + ": " + e.Msg }

func invalid(f string, a ...any) error {
	return &OpError{Kind: "InvalidArgument", Msg: fmt.Sprintf(f, a...)}
}

// NamespaceSpec defines the schema, defaults, file name, and validation rules for one config domain.
type NamespaceSpec struct {
	File        string
	Keys        []string
	RuntimeKeys map[string]bool // keys whose writes are debounced (e.g. dimmer state/brightness)
	Defaults    func() map[string]string
	Validate    func(merged map[string]string) error
}

var namespaces = map[string]NamespaceSpec{
	"dimmer": {
		File:        "dimmer.json",
		Keys:        []string{"name", "mode", "curve", "min_step", "max_step", "fade_on_ms", "fade_out_ms", "fade_ms", "power_on", "default_on", "default_on_enabled", "double_press_brightness", "min_on", "state", "brightness", "icon", "icon_svg"},
		RuntimeKeys: map[string]bool{"state": true, "brightness": true},
		Defaults: func() map[string]string {
			return map[string]string{
				"name":                    "Living Room",
				"mode":                    "switch",
				"curve":                   pl7211.CurveNames[pl7211.DefaultCurve],
				"min_step":                "150",
				"max_step":                "1024",
				"fade_on_ms":              "200",
				"fade_out_ms":             "200",
				"fade_ms":                 "200",
				"power_on":                "restore",
				"default_on":              "25",
				"default_on_enabled":      "false",
				"double_press_brightness": "100",
				"min_on":                  "10",
				"state":                   "off",
				"brightness":              "100",
				"icon":                    "",
				"icon_svg":                "",
			}
		},
		Validate: validateDimmer,
	},
	"coordinator": {
		File: "dimmer_coordinator.json",
		Keys: []string{"listen_button", "hold_ramp_enabled"},
		Defaults: func() map[string]string {
			return map[string]string{
				"listen_button":     "true",
				"hold_ramp_enabled": "true",
			}
		},
		Validate: validateCoordinator,
	},
	"button": {
		File: "button.json",
		Keys: []string{"click_timeout_ms", "hold_threshold_ms", "hold_tick_ms"},
		Defaults: func() map[string]string {
			return map[string]string{
				"click_timeout_ms":  "300",
				"hold_threshold_ms": "400",
				"hold_tick_ms":      "120",
			}
		},
		Validate: validateButton,
	},
	"display": {
		File: "display.json",
		Keys: []string{"brightness", "auto_brightness", "night_mode_enabled", "night_start", "night_end", "night_brightness", "night_screen_off", "night_sleep_timeout_sec", "night_wake_on_button", "auto_home_enabled", "auto_home_timeout_sec", "media_pause_timeout_sec", "lcd_deghoster", "button_popup_enabled", "button_popup_timeout_sec"},
		Defaults: func() map[string]string {
			return map[string]string{
				"brightness":              "80",
				"auto_brightness":         "true",
				"night_mode_enabled":      "false",
				"night_start":             "22:00",
				"night_end":               "07:00",
				"night_brightness":        "20",
				"night_screen_off":        "false",
				"night_sleep_timeout_sec": "10",
				"night_wake_on_button":    "true",
				"auto_home_enabled":       "false",
				"auto_home_timeout_sec":   "30",
				"media_pause_timeout_sec": "300",
				"lcd_deghoster":           "false",
				// The LCD's brightness popup on a press of the physical button (mixpad_uid, button_popup.go).
				"button_popup_enabled":     "true",
				"button_popup_timeout_sec": "10",
			}
		},
		Validate: validateDisplay,
	},
	"system": {
		File: "system.json",
		Keys: []string{"timezone", "ntp_enabled", "ntp_servers", "device_name", "recovery_ssid", "improv_name", "web_password_hash", "update_beta", "update_check"},
		Defaults: func() map[string]string {
			return map[string]string{
				"timezone":          systime.DetectTimezone("", ""),
				"ntp_enabled":       "true",
				"ntp_servers":       systime.DefaultNTPServers,
				"device_name":       "", // empty: the device names itself from its Wi-Fi MAC (device.EffectiveDeviceName)
				"recovery_ssid":     "", // empty: <hostname>-Recovery (devname.RecoverySSID)
				"improv_name":       "", // empty: the hostname (devname.ImprovName)
				"web_password_hash": "",
				"update_beta":       "false",
				"update_check":      "false", // Home Assistant offers beta and rc firmware only when "true"
			}
		},
		Validate: validateSystem,
	},
	"network": {
		File: "network.json",
		// No hostname here: the device's hostname comes from its device name (system.device_name).
		Keys: []string{"wifi_ssid", "dhcp", "ip_address", "netmask", "gateway", "dns"},
		Defaults: func() map[string]string {
			return map[string]string{
				"wifi_ssid":  "",
				"dhcp":       "true",
				"ip_address": "",
				"netmask":    "",
				"gateway":    "",
				"dns":        "",
			}
		},
		Validate: validateNetwork,
	},
	"homeassistant": {
		File:     "homeassistant.json",
		Keys:     haKeys(),
		Defaults: haDefaults,
		Validate: validateHomeAssistant,
	},
	// Which Home Assistant instance this device is associated with. It is written by the integration when it enrols
	// the device (and cleared when the device is removed from Home Assistant or the user removes the association in the
	// web console), and kept apart from the update intervals above so that resetting those never drops the link.
	"ha_link": {
		File: "ha_link.json",
		Keys: []string{"instance_id", "instance_name", "ha_token", "instance_language"},
		Defaults: func() map[string]string {
			return map[string]string{"instance_id": "", "instance_name": "", "ha_token": "", "instance_language": ""}
		},
		Validate: validateHALink,
	},
	// Which language the LCD and the web console speak: "auto" follows the Home Assistant instance's language
	// (ha_link.instance_language), or a language the device has a table for (docs/architecture/localisation_design.md).
	"locale": {
		File: "locale.json",
		Keys: []string{"language_lcd", "language_web"},
		Defaults: func() map[string]string {
			return map[string]string{"language_lcd": i18n.Auto, "language_web": i18n.Auto}
		},
		Validate: validateLocale,
	},
	"mqtt": {
		File: "mqtt.json",
		Keys: []string{"enabled", "broker", "username", "topic_prefix"},
		Defaults: func() map[string]string {
			return map[string]string{
				"enabled":      "false",
				"broker":       "",
				"username":     "",
				"topic_prefix": "mixpad",
			}
		},
		Validate: validateMQTT,
	},
	"syslog": {
		File: "syslog.json",
		Keys: []string{"enabled", "server", "port", "max_severity", "local_size_kb", "local_rotate"},
		Defaults: func() map[string]string {
			return map[string]string{
				"enabled":       "false",
				"server":        "",
				"port":          "514",
				"max_severity":  "info",
				"local_size_kb": "5120",
				"local_rotate":  "2",
			}
		},
		Validate: validateSyslog,
	},
	"bluetooth": {
		File:     "bluetooth.json",
		Keys:     bluetoothKeys,
		Defaults: bluetoothDefaults,
		Validate: validateBluetooth,
	},
	"voice": {
		File:     "voice.json",
		Keys:     voiceKeys,
		Defaults: voiceDefaults,
		Validate: validateVoice,
	},
	"ui": {
		File: "ui.json",
		Keys: []string{"pages", "main_page", "color_presets", "camera_bundles"},
		Defaults: func() map[string]string {
			return map[string]string{
				"pages":          defaultUIPagesJSON,
				"main_page":      defaultMainPageJSON,
				"color_presets":  defaultUIColorPresetsJSON,
				"camera_bundles": defaultUICameraBundlesJSON,
			}
		},
		Validate: validateUI,
	},
}

// NamespaceOrder returns the ordered list of supported namespaces.
var NamespaceOrder = []string{"dimmer", "coordinator", "button", "display", "system", "network", "homeassistant", "ha_link", "locale", "mqtt", "syslog", "bluetooth", "voice", "ui"}

// A new or reset device has page 0 (defaultMainPageJSON) only. The performance test page (layout "test_slider") is still
// accepted, and drawn by the UI, for a layout that asks for it; it is no longer part of the default.
const defaultUIPagesJSON = `[]`

const defaultMainPageJSON = `{"id":"page_0","title":"","layout":"widgets","justify":"center","slots":[{"entity_id":"openmixpad.light","widget_type":"local_control","size":"large","title":"","icon":""}]}`

const defaultUIColorPresetsJSON = `[{"id":"amber","name":"Amber","color":"#ff9500"},{"id":"sky","name":"Sky","color":"#38bdf8"},{"id":"emerald","name":"Emerald","color":"#34d399"},{"id":"rose","name":"Rose","color":"#fb7185"},{"id":"violet","name":"Violet","color":"#a78bfa"},{"id":"cyan","name":"Cyan","color":"#22d3ee"}]`
const defaultUICameraBundlesJSON = `{}`

type uiCameraBundleSlot struct {
	EntityID string `json:"entity_id"`
	Label    string `json:"label,omitempty"`
}

type uiCameraBundle struct {
	ShowOn3u bool                 `json:"show_on_3u,omitempty"`
	Slots    []uiCameraBundleSlot `json:"slots"`
}

type uiColorPreset struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Color string `json:"color"`
}

type uiSlotSpec struct {
	EntityID   string        `json:"entity_id"`
	WidgetType string        `json:"widget_type"`
	Size       string        `json:"size"`
	Title      string        `json:"title"`
	Icon       string        `json:"icon"`
	Accent     string        `json:"accent,omitempty"`
	Layout     string        `json:"layout,omitempty"`
	Colors     *uiColorRules `json:"colors,omitempty"`
}

// uiSlotLayouts lists the card layouts of each widget size; none is the default of the size. The screen draws them
// (CardLayout in the UI's layout_config.dart) and the web console names them (WD_LAYOUTS).
var uiSlotLayouts = map[string][]string{
	"small":  {"row", "centered", "left", "big_number", "behind"},
	"medium": {"centered", "left", "centered_tall", "giant", "behind"},
	"large":  {"centered", "left", "table", "centered_tall", "behind"},
}

// uiColorRules sets the colours of a widget (design: docs/architecture/widget_colour_configuration_design.md). Bands colour
// the entity's number: the first band has no "at" (it covers everything below the second); each later one starts at its "at"
// (the value is at or above it) and "at" strictly increases. States colour a state each (`{"on": "rose"}`); the keys must be
// ones the domain's catalogue lists, and unavailable and unknown never can be. With tint the card's outline and background
// take the colour too.
type uiColorRules struct {
	Bands  []uiColorBand     `json:"bands,omitempty"`
	Source string            `json:"source,omitempty"`
	States map[string]string `json:"states,omitempty"`
	Tint   bool              `json:"tint,omitempty"`
}

type uiColorBand struct {
	At    *float64 `json:"at,omitempty"`
	Color string   `json:"color"`
}

const maxUIColorBands = 6

func validUIColour(c string) bool {
	switch strings.ToLower(strings.TrimSpace(c)) {
	case "", "default":
		return false
	}
	return isValidAccent(c)
}

func validateUIColors(c *uiColorRules, entityID, prefix string) error {
	domain := colourcat.DomainOf(entityID)
	if domain == "" {
		domain = "sensor" // a widget with no entity id yet is checked as a Sensor widget
	}
	dom, known := colourcat.Lookup(domain)
	if !known {
		return invalid("%s.colors: the colours of %q widgets cannot be set", prefix, domain)
	}
	if len(c.Bands) == 0 && len(c.States) == 0 {
		return invalid("%s.colors must have bands or states", prefix)
	}
	if c.Tint && dom.NoTint {
		return invalid("%s.colors.tint: %q widgets have no separate tint (a state colour is their accent)", prefix, domain)
	}
	if len(c.Bands) > 0 {
		if !dom.Bands && len(dom.Readings) == 0 {
			return invalid("%s.colors.bands: %q widgets are not coloured by a number", prefix, domain)
		}
		if !colourcat.ValidSource(domain, c.Source) {
			if c.Source == "" || c.Source == "state" {
				return invalid("%s.colors.source is needed: the state of a %q widget is not a number, name the reading the bands follow", prefix, domain)
			}
			return invalid("%s.colors.source %q is not a reading of %q widgets", prefix, c.Source, domain)
		}
		if err := validateUIBands(c.Bands, prefix); err != nil {
			return err
		}
	} else if c.Source != "" {
		return invalid("%s.colors.source needs bands", prefix)
	}
	if len(c.States) > 0 {
		if len(dom.States) == 0 && !dom.Free {
			return invalid("%s.colors.states: %q widgets have no states to colour", prefix, domain)
		}
		if len(c.States) > colourcat.MaxStates {
			return invalid("%s.colors.states must have at most %d entries", prefix, colourcat.MaxStates)
		}
		for key, colour := range c.States {
			if !colourcat.ValidKey(domain, key) {
				return invalid("%s.colors.states[%q] is not a state of %q widgets that can be coloured", prefix, key, domain)
			}
			if !validUIColour(colour) {
				return invalid("%s.colors.states[%q] color %q is invalid", prefix, key, colour)
			}
		}
	}
	return nil
}

func validateUIBands(bands []uiColorBand, prefix string) error {
	if len(bands) > maxUIColorBands {
		return invalid("%s.colors.bands must have 1 to %d bands", prefix, maxUIColorBands)
	}
	for i, b := range bands {
		if !validUIColour(b.Color) {
			return invalid("%s.colors.bands[%d].color %q is invalid", prefix, i, b.Color)
		}
		if i == 0 {
			if b.At != nil {
				return invalid("%s.colors.bands[0] must have no \"at\": it covers every value below the next band", prefix)
			}
			continue
		}
		if b.At == nil || math.IsNaN(*b.At) || math.IsInf(*b.At, 0) || math.Abs(*b.At) > 1e12 {
			return invalid("%s.colors.bands[%d].at must be a number", prefix, i)
		}
		if i > 1 && *b.At <= *bands[i-1].At {
			return invalid("%s.colors.bands[%d].at must be greater than the one before it", prefix, i)
		}
	}
	return nil
}

func isValidHexColor(s string) bool {
	if len(s) != 7 || s[0] != '#' {
		return false
	}
	for i := 1; i < 7; i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) {
			return false
		}
	}
	return true
}

func isValidAccent(accent string) bool {
	switch strings.ToLower(strings.TrimSpace(accent)) {
	case "", "default", "amber", "sky", "emerald", "rose", "violet", "cyan":
		return true
	}
	return isValidHexColor(accent)
}

type uiPageSpec struct {
	ID      string       `json:"id"`
	Title   string       `json:"title"`
	Layout  string       `json:"layout"`
	Justify string       `json:"justify"`
	Slots   []uiSlotSpec `json:"slots"`
}

func uiSlotWeight(size string) (int, bool) {
	switch size {
	case "small":
		return 1, true
	case "medium":
		return 2, true
	case "large":
		return 3, true
	default:
		return 0, false
	}
}

func validateUIPage(p uiPageSpec, prefix string) error {
	if strings.TrimSpace(p.ID) == "" {
		return invalid("%s.id must be non-empty", prefix)
	}
	if utf8.RuneCountInString(p.Title) > 40 {
		return invalid("%s.title must be at most 40 characters", prefix)
	}
	switch p.Layout {
	case "widgets", "full_1", "split_2", "stacked_3", "test_slider":
	default:
		return invalid("%s.layout %q is invalid", prefix, p.Layout)
	}
	switch p.Justify {
	case "", "top", "center", "bottom", "split":
	default:
		return invalid("%s.justify %q is invalid", prefix, p.Justify)
	}
	if len(p.Slots) > 3 {
		return invalid("%s.slots must have at most 3 widgets", prefix)
	}
	totalWeight := 0
	for j, s := range p.Slots {
		switch s.WidgetType {
		// "local_control" drives the device's own hardware (openmixpad.light, openmixpad.media_player).
		// "local_sensor" exposes on-device read-only sensors (openmixpad.*).
		// "ha_control" and "ha_sensor" reference Home Assistant entities.
		case "local_control":
			if s.EntityID != "openmixpad.light" && s.EntityID != "openmixpad.media_player" {
				return invalid("%s.slots[%d].entity_id %q is invalid for local_control", prefix, j, s.EntityID)
			}
		case "local_sensor":
			if !strings.HasPrefix(s.EntityID, "openmixpad.") {
				return invalid("%s.slots[%d].entity_id %q is invalid for local_sensor", prefix, j, s.EntityID)
			}
		case "ha_control", "ha_sensor":
		default:
			return invalid("%s.slots[%d].widget_type %q is invalid", prefix, j, s.WidgetType)
		}
		sz := s.Size
		if sz == "" {
			sz = "small"
		}
		w, ok := uiSlotWeight(sz)
		if !ok {
			return invalid("%s.slots[%d].size %q is invalid", prefix, j, s.Size)
		}
		totalWeight += w
		if utf8.RuneCountInString(s.Title) > 40 {
			return invalid("%s.slots[%d].title must be at most 40 characters", prefix, j)
		}
		if !isValidAccent(s.Accent) {
			return invalid("%s.slots[%d].accent %q is invalid", prefix, j, s.Accent)
		}
		if s.Layout != "" && !slices.Contains(uiSlotLayouts[sz], s.Layout) {
			return invalid("%s.slots[%d].layout %q is invalid for size %s", prefix, j, s.Layout, sz)
		}
		if s.Colors != nil {
			if s.WidgetType != "ha_sensor" && s.WidgetType != "ha_control" && s.WidgetType != "local_sensor" {
				return invalid("%s.slots[%d].colors is only for a ha_sensor, ha_control, or local_sensor widget", prefix, j)
			}
			if err := validateUIColors(s.Colors, s.EntityID, fmt.Sprintf("%s.slots[%d]", prefix, j)); err != nil {
				return err
			}
		}
	}
	if totalWeight > 3 {
		return invalid("%s widget sizes total %d units (max 3)", prefix, totalWeight)
	}
	return nil
}

// ValidateWidgetSlot checks one widget slot exactly as ui.pages and ui.main_page check their widgets (type, size,
// title, accent). A draft widget shown on the LCD as a preview is held to the same rules as a saved one.
func ValidateWidgetSlot(raw []byte) error {
	var slot uiSlotSpec
	if err := json.Unmarshal(raw, &slot); err != nil {
		return invalid("widget must be a JSON object: %v", err)
	}
	return validateUIPage(uiPageSpec{ID: "preview", Layout: "widgets", Slots: []uiSlotSpec{slot}}, "preview")
}

func validateUI(m map[string]string) error {
	raw := strings.TrimSpace(m["pages"])
	if len(raw) > 32768 {
		return invalid("ui.pages must be at most 32768 bytes")
	}
	var pages []uiPageSpec
	if err := json.Unmarshal([]byte(raw), &pages); err != nil {
		return invalid("ui.pages must be a valid JSON array: %v", err)
	}
	if len(pages) > 9 {
		return invalid("ui.pages must have at most 9 extra pages (10 total including main page)")
	}
	for i, p := range pages {
		if err := validateUIPage(p, fmt.Sprintf("ui.pages[%d]", i)); err != nil {
			return err
		}
	}
	if mpRaw := strings.TrimSpace(m["main_page"]); mpRaw != "" {
		if len(mpRaw) > 8192 {
			return invalid("ui.main_page must be at most 8192 bytes")
		}
		var mp uiPageSpec
		if err := json.Unmarshal([]byte(mpRaw), &mp); err != nil {
			return invalid("ui.main_page must be a valid JSON object: %v", err)
		}
		if err := validateUIPage(mp, "ui.main_page"); err != nil {
			return err
		}
	}
	if cpRaw := strings.TrimSpace(m["color_presets"]); cpRaw != "" {
		if len(cpRaw) > 8192 {
			return invalid("ui.color_presets must be at most 8192 bytes")
		}
		var presets []uiColorPreset
		if err := json.Unmarshal([]byte(cpRaw), &presets); err != nil {
			return invalid("ui.color_presets must be a valid JSON array: %v", err)
		}
		if len(presets) > 64 {
			return invalid("ui.color_presets must have at most 64 presets")
		}
		seen := make(map[string]bool, len(presets))
		for i, p := range presets {
			id := strings.TrimSpace(p.ID)
			if id == "" || utf8.RuneCountInString(id) > 40 {
				return invalid("ui.color_presets[%d].id must be 1..40 characters", i)
			}
			key := strings.ToLower(id)
			if seen[key] {
				return invalid("ui.color_presets[%d].id %q is duplicated", i, id)
			}
			seen[key] = true
			name := strings.TrimSpace(p.Name)
			if name == "" || utf8.RuneCountInString(name) > 40 {
				return invalid("ui.color_presets[%d].name must be 1..40 characters", i)
			}
			if !isValidHexColor(strings.TrimSpace(p.Color)) {
				return invalid("ui.color_presets[%d].color %q must be #RRGGBB", i, p.Color)
			}
		}
	}
	if cbRaw := strings.TrimSpace(m["camera_bundles"]); cbRaw != "" {
		if len(cbRaw) > 16384 {
			return invalid("ui.camera_bundles must be at most 16384 bytes")
		}
		var bundles map[string]uiCameraBundle
		if err := json.Unmarshal([]byte(cbRaw), &bundles); err != nil {
			return invalid("ui.camera_bundles must be a valid JSON object: %v", err)
		}
		for feedID, b := range bundles {
			fid := strings.TrimSpace(feedID)
			if !strings.Contains(fid, ".") {
				return invalid("ui.camera_bundles key %q must be an entity_id", feedID)
			}
			if len(b.Slots) > 2 {
				return invalid("ui.camera_bundles[%s] must have at most 2 slots", fid)
			}
			for i, slot := range b.Slots {
				eid := strings.TrimSpace(slot.EntityID)
				if !strings.Contains(eid, ".") {
					return invalid("ui.camera_bundles[%s].slots[%d].entity_id must be an entity_id", fid, i)
				}
				if utf8.RuneCountInString(strings.TrimSpace(slot.Label)) > 40 {
					return invalid("ui.camera_bundles[%s].slots[%d].label must be at most 40 characters", fid, i)
				}
			}
		}
	}
	return nil
}

func validateDimmer(m map[string]string) error {
	if v, ok := m["name"]; ok && v != "" {
		trimmed := strings.TrimSpace(v)
		if len(trimmed) == 0 || len(trimmed) > 64 {
			return invalid("dimmer.name must be between 1 and 64 characters")
		}
	}
	if m["mode"] != "switch" && m["mode"] != "dimmer" {
		return invalid("dimmer.mode must be switch|dimmer")
	}
	if _, ok := pl7211.CurveID(m["curve"]); !ok {
		return invalid("dimmer.curve %q is invalid", m["curve"])
	}
	minStep, err := checkRange(m["min_step"], 1, 1024, "dimmer.min_step")
	if err != nil {
		return err
	}
	maxStep, err := checkRange(m["max_step"], 1, 1024, "dimmer.max_step")
	if err != nil {
		return err
	}
	if minStep > maxStep {
		return invalid("dimmer.min_step (%d) must be <= dimmer.max_step (%d)", minStep, maxStep)
	}
	if v, ok := m["fade_on_ms"]; ok && v != "" {
		if _, err := checkRange(v, 0, 5000, "dimmer.fade_on_ms"); err != nil {
			return err
		}
	}
	if v, ok := m["fade_out_ms"]; ok && v != "" {
		if _, err := checkRange(v, 0, 5000, "dimmer.fade_out_ms"); err != nil {
			return err
		}
	}
	if v, ok := m["fade_ms"]; ok && v != "" {
		if _, err := checkRange(v, 0, 5000, "dimmer.fade_ms"); err != nil {
			return err
		}
	}
	if m["power_on"] != "restore" && m["power_on"] != "on" && m["power_on"] != "off" {
		return invalid("dimmer.power_on must be restore|on|off")
	}
	if _, err := checkRange(m["default_on"], 0, 100, "dimmer.default_on"); err != nil {
		return err
	}
	if v, ok := m["default_on_enabled"]; ok && v != "" {
		if v != "true" && v != "false" {
			return invalid("dimmer.default_on_enabled must be true|false")
		}
	}
	if v, ok := m["double_press_brightness"]; ok && v != "" {
		if _, err := checkRange(v, 1, 100, "dimmer.double_press_brightness"); err != nil {
			return err
		}
	}
	if _, err := checkRange(m["min_on"], 1, 100, "dimmer.min_on"); err != nil {
		return err
	}
	if m["state"] != "on" && m["state"] != "off" {
		return invalid("dimmer.state must be on|off")
	}
	if _, err := checkRange(m["brightness"], 0, 100, "dimmer.brightness"); err != nil {
		return err
	}
	if err := checkPrintableMaxLen(m["icon"], 128, "dimmer.icon"); err != nil {
		return err
	}
	if err := checkPrintableMaxLen(m["icon_svg"], 8192, "dimmer.icon_svg"); err != nil {
		return err
	}
	return nil
}

func checkPrintableMaxLen(v string, maxBytes int, key string) error {
	if len(v) > maxBytes {
		return invalid("%s must be at most %d characters", key, maxBytes)
	}
	for _, r := range v {
		if unicode.IsControl(r) {
			return invalid("%s must not contain control characters", key)
		}
	}
	return nil
}

func validateCoordinator(m map[string]string) error {
	if m["listen_button"] != "true" && m["listen_button"] != "false" {
		return invalid("coordinator.listen_button must be true|false")
	}
	if v, ok := m["hold_ramp_enabled"]; ok && v != "" {
		if v != "true" && v != "false" {
			return invalid("coordinator.hold_ramp_enabled must be true|false")
		}
	}
	return nil
}

func validateButton(m map[string]string) error {
	if _, err := checkRange(m["click_timeout_ms"], 150, 800, "button.click_timeout_ms"); err != nil {
		return err
	}
	if _, err := checkRange(m["hold_threshold_ms"], 250, 1500, "button.hold_threshold_ms"); err != nil {
		return err
	}
	if _, err := checkRange(m["hold_tick_ms"], 40, 1000, "button.hold_tick_ms"); err != nil {
		return err
	}
	return nil
}

func validateDisplay(m map[string]string) error {
	if _, err := checkRange(m["brightness"], 0, 100, "display.brightness"); err != nil {
		return err
	}
	if m["auto_brightness"] != "true" && m["auto_brightness"] != "false" {
		return invalid("display.auto_brightness must be true|false")
	}
	if m["night_mode_enabled"] != "true" && m["night_mode_enabled"] != "false" {
		return invalid("display.night_mode_enabled must be true|false")
	}
	if err := checkHHMM(m["night_start"], "display.night_start"); err != nil {
		return err
	}
	if err := checkHHMM(m["night_end"], "display.night_end"); err != nil {
		return err
	}
	if _, err := checkRange(m["night_brightness"], 1, 100, "display.night_brightness"); err != nil {
		return err
	}
	if m["night_screen_off"] != "true" && m["night_screen_off"] != "false" {
		return invalid("display.night_screen_off must be true|false")
	}
	if _, err := checkRange(m["night_sleep_timeout_sec"], 1, 3600, "display.night_sleep_timeout_sec"); err != nil {
		return err
	}
	if m["night_wake_on_button"] != "true" && m["night_wake_on_button"] != "false" {
		return invalid("display.night_wake_on_button must be true|false")
	}
	if m["auto_home_enabled"] != "true" && m["auto_home_enabled"] != "false" {
		return invalid("display.auto_home_enabled must be true|false")
	}
	if _, err := checkRange(m["auto_home_timeout_sec"], 1, 3600, "display.auto_home_timeout_sec"); err != nil {
		return err
	}
	if _, err := checkRange(m["media_pause_timeout_sec"], 0, 86400, "display.media_pause_timeout_sec"); err != nil {
		return err
	}
	if m["lcd_deghoster"] != "true" && m["lcd_deghoster"] != "false" {
		return invalid("display.lcd_deghoster must be true|false")
	}
	if m["button_popup_enabled"] != "true" && m["button_popup_enabled"] != "false" {
		return invalid("display.button_popup_enabled must be true|false")
	}
	if _, err := checkRange(m["button_popup_timeout_sec"], 1, 300, "display.button_popup_timeout_sec"); err != nil {
		return err
	}
	return nil
}

func validateSystem(m map[string]string) error {
	tz := strings.TrimSpace(m["timezone"])
	if err := systime.ValidateTimezoneName(tz); err != nil {
		return invalid("system.timezone: %v", err)
	}
	if st, err := os.Stat(systime.DefaultZoneinfoDir); err == nil && st.IsDir() {
		if !systime.TimezoneExists(systime.DefaultZoneinfoDir, tz) {
			return invalid("system.timezone %q not found in %s", tz, systime.DefaultZoneinfoDir)
		}
	}
	if m["ntp_enabled"] != "true" && m["ntp_enabled"] != "false" {
		return invalid("system.ntp_enabled must be true|false")
	}
	if m["update_beta"] != "true" && m["update_beta"] != "false" {
		return invalid("system.update_beta must be true|false")
	}
	if m["update_check"] != "true" && m["update_check"] != "false" {
		return invalid("system.update_check must be true|false")
	}
	if err := validateDeviceName(m["device_name"]); err != nil {
		return err
	}
	if err := validateSetupName("system.recovery_ssid", m["recovery_ssid"], devname.MaxSSID); err != nil {
		return err
	}
	if err := validateSetupName("system.improv_name", m["improv_name"], devname.MaxImprovName); err != nil {
		return err
	}
	if err := systime.ValidateNTPServers(m["ntp_servers"]); err != nil {
		return invalid("system.ntp_servers: %v", err)
	}
	if m["ntp_enabled"] == "true" && len(systime.ParseNTPServers(m["ntp_servers"])) == 0 {
		return invalid("system.ntp_servers must contain at least one server when ntp_enabled is true")
	}
	if err := checkPrintableMaxLen(m["web_password_hash"], 256, "system.web_password_hash"); err != nil {
		return err
	}
	return nil
}

// haSensors are the sensors the Home Assistant integration reports on a schedule, with the defaults for each:
//   - min and max: the least and the most seconds between two reports of one;
//   - delta: a change smaller than this (in the sensor's own unit) is not reported at once. For power, voltage,
//     current and illuminance the integration also uses a built-in share of the value (1%, 0.5%, 2%, 10%) when that
//     is larger, so the threshold grows with the load; that share is not a setting.
//
// "energy" covers both energy sensors. The integration reads these from the device (see
// custom_components/openmixpad/reporting.py); nothing on the device itself does.
var haSensors = []struct{ name, min, max, delta string }{
	{"power", "10", "30", "0.02"},        // W; the dimmer measures power and voltage only every 10 s
	{"voltage", "10", "30", "0.2"},       // V
	{"current", "10", "30", "0.005"},     // A; derived from power and voltage
	{"energy", "10", "60", "0.001"},      // kWh
	{"illuminance", "5", "30", "1"},      // lx
	{"wifi_signal", "30", "300", "3"},    // dB
	{"soc_temperature", "10", "60", "1"}, // degrees C
}

func haKeys() []string {
	keys := make([]string, 0, 3*len(haSensors))
	for _, sn := range haSensors {
		keys = append(keys, sn.name+"_min_sec", sn.name+"_max_sec", sn.name+"_delta")
	}
	return keys
}

func haDefaults() map[string]string {
	m := make(map[string]string, 3*len(haSensors))
	for _, sn := range haSensors {
		m[sn.name+"_min_sec"], m[sn.name+"_max_sec"], m[sn.name+"_delta"] = sn.min, sn.max, sn.delta
	}
	return m
}

// checkDecimal accepts a plain non-negative number up to hi (not NaN, not infinite, no exponent games).
func checkDecimal(val string, hi float64, field string) error {
	f, err := strconv.ParseFloat(strings.TrimSpace(val), 64)
	if err != nil || math.IsNaN(f) || math.IsInf(f, 0) || f < 0 || f > hi {
		return invalid("%s must be a number from 0 to %g (got %q)", field, hi, val)
	}
	return nil
}

// validateHomeAssistant: each sensor's minimum interval is 0..3600 s (0 is no limit), its maximum is 5..3600 s (the
// device sends its sensors every 5 s), the minimum may not exceed the maximum, and the minimum delta is a number
// from 0 up.
func validateHomeAssistant(m map[string]string) error {
	for _, sn := range haSensors {
		lo, err := checkRange(m[sn.name+"_min_sec"], 0, 3600, "homeassistant."+sn.name+"_min_sec")
		if err != nil {
			return err
		}
		hi, err := checkRange(m[sn.name+"_max_sec"], 5, 3600, "homeassistant."+sn.name+"_max_sec")
		if err != nil {
			return err
		}
		if lo > hi {
			return invalid("homeassistant.%s: the minimum interval (%d s) must not exceed the maximum (%d s)", sn.name, lo, hi)
		}
		if err := checkDecimal(m[sn.name+"_delta"], 100000, "homeassistant."+sn.name+"_delta"); err != nil {
			return err
		}
	}
	return nil
}

// validateHALink: the instance id is empty (not associated) or 1..64 letters, digits, dots, hyphens and underscores
// (Home Assistant's installation id is a 32 digit hex string), and the instance name is at most 64 printable characters.
func validateHALink(m map[string]string) error {
	id := m["instance_id"]
	if id != "" {
		if len(id) > 64 {
			return invalid("ha_link.instance_id must be at most 64 characters")
		}
		for _, r := range id {
			ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '-' || r == '_' || r == '.'
			if !ok {
				return invalid("ha_link.instance_id %q may only contain letters, digits, dots, hyphens and underscores", id)
			}
		}
	}
	name := m["instance_name"]
	if utf8.RuneCountInString(name) > 64 {
		return invalid("ha_link.instance_name must be at most 64 characters")
	}
	for _, r := range name {
		if unicode.IsControl(r) {
			return invalid("ha_link.instance_name must not contain control characters")
		}
	}
	if id == "" && name != "" {
		return invalid("ha_link.instance_name needs an instance_id")
	}
	lang := m["instance_language"]
	if lang != "" && !instanceLanguageRe.MatchString(lang) {
		return invalid("ha_link.instance_language %q is not a language code (fr, pt-BR)", lang)
	}
	if id == "" && lang != "" {
		return invalid("ha_link.instance_language needs an instance_id")
	}
	if err := checkPrintableMaxLen(m["ha_token"], 128, "ha_link.ha_token"); err != nil {
		return err
	}
	return nil
}

var instanceLanguageRe = regexp.MustCompile(`^[A-Za-z]{2,3}([-_][A-Za-z0-9]{2,8})?$`)

// validateLocale: each language setting is "auto" or a language the device has a table for.
func validateLocale(m map[string]string) error {
	for _, key := range []string{"language_lcd", "language_web"} {
		v := m[key]
		if !i18n.ValidSetting(v) {
			return invalid("locale.%s %q is not auto or a language the device has a table for (%s)", key, v, strings.Join(i18n.Languages(), ", "))
		}
	}
	return nil
}

// validateDeviceName accepts the empty string (the device then names itself) or 1..64 printable characters.
func validateDeviceName(name string) error {
	name = strings.TrimSpace(name)
	if name == "" {
		return nil
	}
	if utf8.RuneCountInString(name) > 64 {
		return invalid("system.device_name must be at most 64 characters")
	}
	for _, r := range name {
		if unicode.IsControl(r) {
			return invalid("system.device_name must not contain control characters")
		}
	}
	return nil
}

// validateSetupName accepts the empty string (the default is then made from the hostname) or a name of printable ASCII
// characters: the recovery screen, which shows the names of the hotspot and of the Bluetooth setup, has no other glyphs.
func validateSetupName(key, name string, maxLen int) error {
	name = strings.TrimSpace(name)
	if len(name) > maxLen {
		return invalid("%s must be at most %d characters", key, maxLen)
	}
	for _, r := range name {
		if r < ' ' || r > '~' {
			return invalid("%s must contain only unaccented letters, digits, spaces and common symbols", key)
		}
	}
	return nil
}

func validateNetwork(m map[string]string) error {
	if m["dhcp"] != "true" && m["dhcp"] != "false" {
		return invalid("network.dhcp must be true|false")
	}
	if m["dhcp"] == "false" {
		ip := strings.TrimSpace(m["ip_address"])
		if ip == "" || net.ParseIP(ip) == nil || net.ParseIP(ip).To4() == nil {
			return invalid("network.ip_address must be a valid IPv4 address when dhcp is false")
		}
		mask := strings.TrimSpace(m["netmask"])
		if mask != "" && (net.ParseIP(mask) == nil || net.ParseIP(mask).To4() == nil) {
			return invalid("network.netmask must be a valid IPv4 subnet mask")
		}
		gw := strings.TrimSpace(m["gateway"])
		if gw != "" && (net.ParseIP(gw) == nil || net.ParseIP(gw).To4() == nil) {
			return invalid("network.gateway must be a valid IPv4 address")
		}
		dns := strings.TrimSpace(m["dns"])
		if dns != "" && (net.ParseIP(dns) == nil || net.ParseIP(dns).To4() == nil) {
			return invalid("network.dns must be a valid IPv4 address")
		}
	}
	return nil
}

func validateMQTT(m map[string]string) error {
	if m["enabled"] != "true" && m["enabled"] != "false" {
		return invalid("mqtt.enabled must be true|false")
	}
	if strings.TrimSpace(m["topic_prefix"]) == "" {
		return invalid("mqtt.topic_prefix must not be empty")
	}
	return nil
}

func validateSyslog(m map[string]string) error {
	if m["enabled"] != "true" && m["enabled"] != "false" {
		return invalid("syslog.enabled must be true|false")
	}
	if _, err := checkRange(m["port"], 1, 65535, "syslog.port"); err != nil {
		return err
	}
	if _, ok := logx.ParseSeverity(m["max_severity"]); !ok {
		return invalid("syslog.max_severity %q must be emerg|alert|crit|err|warning|notice|info|debug|verbose", m["max_severity"])
	}
	if _, err := checkRange(m["local_size_kb"], 64, 16384, "syslog.local_size_kb"); err != nil {
		return err
	}
	if _, err := checkRange(m["local_rotate"], 0, 10, "syslog.local_rotate"); err != nil {
		return err
	}
	srv := strings.TrimSpace(m["server"])
	if strings.ContainsAny(srv, " \t\r\n\"'`;$&|<>") {
		return invalid("syslog.server %q contains invalid characters", srv)
	}
	return nil
}

func checkRange(val string, lo, hi uint32, field string) (uint32, error) {
	u, err := strconv.ParseUint(val, 10, 32)
	if err != nil || uint32(u) < lo || uint32(u) > hi {
		return 0, invalid("%s must be %d..%d (got %q)", field, lo, hi, val)
	}
	return uint32(u), nil
}

func checkHHMM(val string, field string) error {
	parts := strings.Split(val, ":")
	if len(parts) != 2 || len(parts[0]) != 2 || len(parts[1]) != 2 {
		return invalid("%s must be HH:MM (got %q)", field, val)
	}
	h, err1 := strconv.Atoi(parts[0])
	m, err2 := strconv.Atoi(parts[1])
	if err1 != nil || err2 != nil || h < 0 || h > 23 || m < 0 || m > 59 {
		return invalid("%s must be HH:MM 00:00..23:59 (got %q)", field, val)
	}
	return nil
}

// Options configures the Config daemon.
type Options struct {
	ConfDir               string
	SaveDelay             time.Duration
	ApplySystem           bool // when true, applies hostname, syslogd, display & system time config to the OS
	Log                   *log.Logger
	OnChange              func()
	OnNamespaceChanged    func(ns string, values map[string]string)
	OnDisplayPowerChanged func(asleep bool, brightnessPct uint32, nightActive bool)
	NowFunc               func() time.Time
	WakeDuration          time.Duration
	WriteBacklightFunc    func(pct int)
}

// Daemon owns all persistent configuration namespaces in memory and on disk.
type Daemon struct {
	o          Options
	mu         sync.RWMutex
	data       map[string]map[string]string
	saveTimers map[string]*time.Timer

	dispMu            sync.Mutex
	wakeUntil         time.Time
	manualDisplayOff  bool
	lastAppliedPct    int
	lastDisplayAsleep bool
	lastNightActive   bool
	displayStateInit  bool
}

// New creates a new Config daemon and loads all namespaces from ConfDir.
func New(o Options) *Daemon {
	if o.SaveDelay == 0 {
		o.SaveDelay = 5 * time.Second
	}
	if o.Log == nil {
		o.Log = log.New(os.Stderr, "mixpad_configd: ", log.LstdFlags)
	}
	if o.OnChange == nil {
		o.OnChange = func() {}
	}
	if o.OnNamespaceChanged == nil {
		o.OnNamespaceChanged = func(string, map[string]string) {}
	}
	if o.NowFunc == nil {
		o.NowFunc = time.Now
	}
	if o.WakeDuration <= 0 {
		o.WakeDuration = 10 * time.Second
	}
	d := &Daemon{
		o:              o,
		data:           make(map[string]map[string]string, len(namespaces)),
		saveTimers:     make(map[string]*time.Timer),
		lastAppliedPct: -1,
	}
	if d.o.WriteBacklightFunc == nil && d.o.ApplySystem {
		d.o.WriteBacklightFunc = writeHardwareBacklightPct
	}
	d.loadAll()
	if sev, ok := logx.ParseSeverity(d.data["syslog"]["max_severity"]); ok {
		logx.SetMaxSeverity(logx.SeverityName(sev))
	}
	if d.o.ApplySystem {
		d.applySystemSettings()
	}
	return d
}

func (d *Daemon) loadAll() {
	for _, ns := range NamespaceOrder {
		spec := namespaces[ns]
		cur := spec.Defaults()
		if d.o.ConfDir != "" {
			path := filepath.Join(d.o.ConfDir, spec.File)
			loaded, err := persistconf.Load(path, "mixpad_configd", ns)
			if err != nil {
				d.o.Log.Printf("config %s: %v (using defaults)", path, err)
			} else if len(loaded) > 0 {
				candidate := copyMap(cur)
				for _, k := range spec.Keys {
					if v, ok := loaded[k]; ok {
						candidate[k] = v
					}
				}
				if id, ok := pl7211.CurveID(candidate["curve"]); ns == "dimmer" && ok {
					candidate["curve"] = pl7211.CurveNames[id]
				}
				if err := spec.Validate(candidate); err == nil {
					cur = candidate
				} else {
					// Apply valid individual keys on top of defaults.
					for _, k := range spec.Keys {
						if v, ok := loaded[k]; ok {
							try := copyMap(cur)
							try[k] = v
							if spec.Validate(try) == nil {
								cur = try
							}
						}
					}
				}
			}
		}
		d.data[ns] = cur
	}
}

// GetNamespace returns a copy of all key-value pairs in the requested namespace.
func (d *Daemon) GetNamespace(ns string) (map[string]string, error) {
	d.mu.RLock()
	defer d.mu.RUnlock()
	m, ok := d.data[ns]
	if !ok {
		return nil, invalid("unknown namespace %q", ns)
	}
	return copyMap(m), nil
}

// GetAllNamespaces returns a deep copy of all namespaces.
func (d *Daemon) GetAllNamespaces() map[string]map[string]string {
	d.mu.RLock()
	defer d.mu.RUnlock()
	out := make(map[string]map[string]string, len(d.data))
	for ns, m := range d.data {
		out[ns] = copyMap(m)
	}
	return out
}

// Set validates and updates key-value pairs in a namespace.
// If emitSignal is true and any configuration key (non-runtime key) changed,
// NamespaceChanged is broadcast.
func (d *Daemon) Set(ns string, values map[string]string) error {
	return d.setInternal(ns, values, true)
}

func (d *Daemon) setInternal(ns string, values map[string]string, emitSignal bool) error {
	spec, ok := namespaces[ns]
	if !ok {
		return invalid("unknown namespace %q", ns)
	}
	allowed := make(map[string]bool, len(spec.Keys))
	for _, k := range spec.Keys {
		allowed[k] = true
	}

	d.mu.Lock()
	cur := d.data[ns]
	merged := copyMap(cur)
	var cfgChanged, rtChanged bool

	for k, v := range values {
		if !allowed[k] {
			d.mu.Unlock()
			return invalid("unknown key %q in namespace %q", k, ns)
		}
		if ns == "dimmer" && k == "curve" {
			if id, valid := pl7211.CurveID(v); valid {
				v = pl7211.CurveNames[id]
			}
		}
		if merged[k] != v {
			merged[k] = v
			if spec.RuntimeKeys[k] {
				rtChanged = true
			} else {
				cfgChanged = true
			}
		}
	}

	if err := spec.Validate(merged); err != nil {
		d.mu.Unlock()
		return err
	}

	if !cfgChanged && !rtChanged {
		d.mu.Unlock()
		return nil
	}

	d.data[ns] = merged
	snap := copyMap(merged)

	if cfgChanged {
		if t, ok := d.saveTimers[ns]; ok && t != nil {
			t.Stop()
			delete(d.saveTimers, ns)
		}
		if err := d.saveNamespaceLocked(ns, snap); err != nil {
			d.data[ns] = cur
			d.mu.Unlock()
			return &OpError{Kind: "Persistence", Msg: err.Error()}
		}
	} else if rtChanged {
		d.scheduleSaveLocked(ns)
	}
	d.mu.Unlock()

	d.o.OnChange()
	if ns == "syslog" {
		if sev, ok := logx.ParseSeverity(snap["max_severity"]); ok {
			logx.SetMaxSeverity(logx.SeverityName(sev))
		}
	}
	if d.o.ApplySystem {
		switch ns {
		case "display":
			d.ClearDisplayWake()
			d.SyncDisplayBacklight()
		case "system":
			d.applySystemTimeSettings()
			d.SyncDisplayBacklight()
			d.applyIdentityAndLogging() // the hostname comes from the device name
		case "syslog", "network":
			d.applySystemSettings()
		}
	} else if ns == "display" || ns == "system" {
		if ns == "display" {
			d.ClearDisplayWake()
		}
		d.SyncDisplayBacklight()
	}
	if emitSignal {
		d.o.OnNamespaceChanged(ns, snap)
	}
	return nil
}

// ResetNamespace restores a namespace to its schema defaults and saves immediately.
func (d *Daemon) ResetNamespace(ns string) error {
	spec, ok := namespaces[ns]
	if !ok {
		return invalid("unknown namespace %q", ns)
	}
	defaults := spec.Defaults()
	if ns == "system" {
		delete(defaults, "web_password_hash") // a reset of the settings must not open the web console
	}
	return d.setInternal(ns, defaults, true)
}

// Flush immediately writes any pending debounced namespaces to disk.
func (d *Daemon) Flush() {
	d.mu.Lock()
	defer d.mu.Unlock()
	for ns, t := range d.saveTimers {
		if t != nil {
			t.Stop()
		}
		delete(d.saveTimers, ns)
		if err := d.saveNamespaceLocked(ns, copyMap(d.data[ns])); err != nil {
			d.o.Log.Printf("flush config %s: %v", ns, err)
		}
	}
}

func (d *Daemon) scheduleSaveLocked(ns string) {
	if d.o.ConfDir == "" {
		return
	}
	if _, exists := d.saveTimers[ns]; exists {
		return
	}
	d.saveTimers[ns] = time.AfterFunc(d.o.SaveDelay, func() {
		d.mu.Lock()
		delete(d.saveTimers, ns)
		snap := copyMap(d.data[ns])
		if err := d.saveNamespaceLocked(ns, snap); err != nil {
			d.o.Log.Printf("save config %s: %v", ns, err)
		}
		d.mu.Unlock()
	})
}

func (d *Daemon) saveNamespaceLocked(ns string, snap map[string]string) error {
	if d.o.ConfDir == "" {
		return nil
	}
	spec := namespaces[ns]
	path := filepath.Join(d.o.ConfDir, spec.File)
	if w, err := persistconf.Save(path, "mixpad_configd", ns, spec.Keys, snap); err != nil {
		return fmt.Errorf("save %s: %w", path, err)
	} else if w {
		d.o.Log.Printf("saved %s", spec.File)
	}
	return nil
}

func copyMap(in map[string]string) map[string]string {
	out := make(map[string]string, len(in))
	for k, v := range in {
		out[k] = v
	}
	return out
}
