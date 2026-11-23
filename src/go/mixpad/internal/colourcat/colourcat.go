// Package colourcat is the one list of what a widget's colours can be set for: per domain, which states a person can give a
// colour to and whether bands on a number apply. The configuration daemon validates against it and the web console fetches
// it, so the page never holds a list of states of its own. The design is docs/architecture/widget_colour_configuration_design.md.
package colourcat

import (
	"encoding/json"
	"regexp"
	"strings"
)

// State is one state a colour can be given to: the key Home Assistant uses and the words the dialog shows.
type State struct {
	Key   string `json:"key"`
	Label string `json:"label"`
}

// Domain says what can be coloured on the widgets of one Home Assistant domain.
type Domain struct {
	// Bands: colour bands by a number are accepted (on the state, or on a Reading).
	Bands bool `json:"bands"`
	// States are the states that can have a colour. Empty with Free false: none.
	States []State `json:"states,omitempty"`
	// Free: the keys are not a fixed list (an enum sensor's options), only limited in length and characters.
	Free bool `json:"free,omitempty"`
}

var onOff = []State{{"on", "On"}, {"off", "Off"}}

// domains holds every domain whose widgets can be coloured so far. A domain is added when its card follows the colours.
var domains = map[string]Domain{
	"sensor":        {Bands: true, Free: true},
	"number":        {Bands: true},
	"input_number":  {Bands: true},
	"air_quality":   {Bands: true},
	"binary_sensor": {States: onOff},
	"input_boolean": {States: onOff},
	"siren":         {States: []State{{"on", "Sounding"}, {"off", "Silent"}}},
	"remote":        {States: onOff},
	"update":        {States: []State{{"on", "Update available"}, {"off", "Up to date"}, {"installing", "Installing"}}},
}

// BinaryWording is Home Assistant's own wording of on and off for each binary sensor device class.
var BinaryWording = map[string][2]string{
	"battery":          {"Low", "Normal"},
	"battery_charging": {"Charging", "Not charging"},
	"carbon_monoxide":  {"Detected", "Clear"},
	"cold":             {"Cold", "Normal"},
	"connectivity":     {"Connected", "Disconnected"},
	"door":             {"Open", "Closed"},
	"garage_door":      {"Open", "Closed"},
	"gas":              {"Detected", "Clear"},
	"heat":             {"Hot", "Normal"},
	"light":            {"Light detected", "No light"},
	"lock":             {"Unlocked", "Locked"},
	"moisture":         {"Wet", "Dry"},
	"motion":           {"Detected", "Clear"},
	"moving":           {"Moving", "Not moving"},
	"occupancy":        {"Detected", "Clear"},
	"opening":          {"Open", "Closed"},
	"plug":             {"Plugged in", "Unplugged"},
	"power":            {"Power detected", "No power"},
	"presence":         {"Home", "Away"},
	"problem":          {"Problem", "OK"},
	"running":          {"Running", "Not running"},
	"safety":           {"Unsafe", "Safe"},
	"smoke":            {"Detected", "Clear"},
	"sound":            {"Detected", "Clear"},
	"tamper":           {"Tampering detected", "Clear"},
	"update":           {"Update available", "Up to date"},
	"vibration":        {"Detected", "Clear"},
	"window":           {"Open", "Closed"},
}

// MaxStates is the most colours one widget can set per state.
const MaxStates = 16

var freeKey = regexp.MustCompile(`^[^\x00-\x1f]{1,64}$`)

// DomainOf is the domain of an entity id ("binary_sensor.door" is "binary_sensor"), or "" for an id without one.
func DomainOf(entityID string) string {
	d, _, ok := strings.Cut(strings.TrimSpace(entityID), ".")
	if !ok {
		return ""
	}
	return d
}

// Lookup returns what can be coloured for a domain, and false when nothing can.
func Lookup(domain string) (Domain, bool) {
	d, ok := domains[domain]
	return d, ok
}

// ValidKey reports whether key may be given a colour on a widget of the domain. unavailable and unknown never can: an
// outage must not be dressed up.
func ValidKey(domain, key string) bool {
	switch strings.ToLower(strings.TrimSpace(key)) {
	case "", "unavailable", "unknown":
		return false
	}
	d, ok := domains[domain]
	if !ok {
		return false
	}
	if d.Free {
		return freeKey.MatchString(key)
	}
	for _, s := range d.States {
		if s.Key == key {
			return true
		}
	}
	return false
}

// JSON is the catalogue the web console fetches.
func JSON() []byte {
	out, _ := json.Marshal(map[string]any{"domains": domains, "binary_wording": BinaryWording, "max_states": MaxStates})
	return out
}
