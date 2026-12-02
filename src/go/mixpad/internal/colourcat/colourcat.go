// Package colourcat is the one list of what a widget's colours can be set for: per domain, which states a person can give a
// colour to and whether bands on a number apply. The configuration daemon validates against it and the web console fetches
// it, so the page never holds a list of states of its own. The design is docs/architecture/widget_colour_configuration_design.md.
package colourcat

import (
	"encoding/json"
	"regexp"
	"strings"

	"mixpad/internal/hawords"
	"mixpad/internal/i18n"
)

// Reading is a number a card shows besides its status: the key of the attribute Home Assistant reports it in, and the
// words the dialog shows. Bands on a Reading colour the card by it (kind C of the design).
type Reading struct {
	Key   string `json:"key"`
	Label string `json:"label"`
}

// State is one state a colour can be given to: the key Home Assistant uses and the words the dialog shows. A state's words are
// Home Assistant's own, from the device's copy (package hawords), with our wording over them: only a state Home Assistant has no
// word for carries a Label of its own (an `other` zone, the items left on a list). Mode: the state is a climate's mode, worded
// "Mode: " + Home Assistant's word, to tell it from the action of the same name.
type State struct {
	Key   string `json:"key"`
	Label string `json:"label"`
	// Phrase: the key of one of our own phrases (src/i18n/en.json) that is the words, instead of a Label typed here.
	Phrase string `json:"-"`
	Mode   bool   `json:"-"`
}

// Domain says what can be coloured on the widgets of one Home Assistant domain.
type Domain struct {
	// Bands: colour bands by a number are accepted (on the state, or on a Reading).
	Bands bool `json:"bands"`
	// States are the states that can have a colour. Empty with Free false: none.
	States []State `json:"states,omitempty"`
	// Free: the keys are not a fixed list (an enum sensor's options), only limited in length and characters.
	Free bool `json:"free,omitempty"`
	// Readings: numbers (attributes) that bands can follow, other than the state. A domain with Bands false and Readings
	// takes bands only on one of these, and its `source` is required.
	Readings []Reading `json:"readings,omitempty"`
	// NoTint: the card has no separate tint option. A state colour is the card's accent: it colours the icon, the status
	// and the outline the way a chosen accent does, so a widget of this domain may not ask for `tint`.
	NoTint bool `json:"no_tint,omitempty"`
}

// cards lists, per domain whose card is its own (not the generic Sensor card), the states the person can colour.
func cards(states ...State) Domain { return Domain{States: states, NoTint: true} }

func withReadings(d Domain, r ...Reading) Domain { d.Readings = r; return d }

// openClose and onOff are keys only: init gives each domain its own copy with the words Home Assistant has for that domain.
var openClose = []State{{Key: "open"}, {Key: "closed"}, {Key: "opening"}, {Key: "closing"}}

var onOff = []State{{Key: "on"}, {Key: "off"}}

// domains holds every domain whose widgets can be coloured so far. A domain is added when its card follows the colours.
var domains = map[string]Domain{
	"sensor":       {Bands: true, Free: true},
	"number":       {Bands: true},
	"input_number": {Bands: true},
	"air_quality": withReadings(Domain{Bands: true},
		Reading{"air_quality_index", "AQI"}, Reading{"particulate_matter_2_5", "PM2.5"}, Reading{"particulate_matter_10", "PM10"},
		Reading{"particulate_matter_0_1", "PM0.1"}, Reading{"carbon_dioxide", "CO2"}, Reading{"carbon_monoxide", "CO"},
		Reading{"ozone", "O3"}, Reading{"nitrogen_dioxide", "NO2"}, Reading{"nitrogen_monoxide", "NO"},
		Reading{"nitrogen_oxide", "N2O"}, Reading{"sulphur_dioxide", "SO2"}),
	"binary_sensor": {States: onOff},
	"input_boolean": {States: onOff},
	"switch":        {States: onOff},
	"automation":    {States: []State{{Key: "on", Label: "Enabled"}, {Key: "off", Label: "Disabled"}}},
	"siren":         {States: []State{{Key: "on"}, {Key: "off"}}},
	"remote":        {States: onOff},
	"update":        {States: []State{{Key: "on"}, {Key: "off"}, {Key: "installing", Phrase: "sensor.installing"}}},

	"calendar": cards(State{Key: "on", Label: "Event happening"}, State{Key: "off", Label: "No event"}),
	"lock": cards(State{Key: "locked"}, State{Key: "unlocked"}, State{Key: "locking"}, State{Key: "unlocking"},
		State{Key: "jammed"}, State{Key: "open"}, State{Key: "opening"}),
	"cover": withReadings(cards(openClose...), Reading{"current_position", "Position (%)"}),
	"valve": withReadings(cards(openClose...), Reading{"current_position", "Position (%)"}),
	"alarm_control_panel": cards(State{Key: "disarmed"}, State{Key: "armed_home"}, State{Key: "armed_away"},
		State{Key: "armed_night"}, State{Key: "armed_vacation"}, State{Key: "armed_custom_bypass"},
		State{Key: "pending"}, State{Key: "arming"}, State{Key: "disarming"}, State{Key: "triggered"}),
	"vacuum": cards(State{Key: "cleaning"}, State{Key: "docked"}, State{Key: "idle"}, State{Key: "paused"},
		State{Key: "returning"}, State{Key: "error"}),
	"lawn_mower": cards(State{Key: "mowing"}, State{Key: "docked"}, State{Key: "paused"}, State{Key: "returning"},
		State{Key: "error"}),
	"media_player": cards(State{Key: "playing"}, State{Key: "paused"}, State{Key: "idle"}, State{Key: "buffering"},
		State{Key: "on"}, State{Key: "standby"}, State{Key: "off"}),
	"person":         cards(State{Key: "home"}, State{Key: "not_home"}, State{Key: "other", Label: "Any other zone"}),
	"device_tracker": cards(State{Key: "home"}, State{Key: "not_home"}, State{Key: "other", Label: "Any other zone"}),
	"climate": withReadings(cards(State{Key: "heating"}, State{Key: "cooling"}, State{Key: "drying"}, State{Key: "fan"},
		State{Key: "idle"}, State{Key: "off"}, State{Key: "preheating"}, State{Key: "defrosting"},
		State{Key: "heat", Mode: true}, State{Key: "cool", Mode: true}, State{Key: "heat_cool", Mode: true}, State{Key: "auto", Mode: true},
		State{Key: "dry", Mode: true}, State{Key: "fan_only", Mode: true}),
		Reading{"current_temperature", "Current temperature"}, Reading{"temperature", "Target temperature"}),
	"fan": withReadings(cards(State{Key: "on"}, State{Key: "off"}), Reading{"percentage", "Speed (%)"}),
	"humidifier": withReadings(cards(State{Key: "humidifying"}, State{Key: "drying"}, State{Key: "idle"}, State{Key: "off"},
		State{Key: "on"}), Reading{"current_humidity", "Current humidity"}, Reading{"humidity", "Target humidity"}),
	"water_heater": withReadings(cards(State{Key: "eco"}, State{Key: "electric"}, State{Key: "performance"},
		State{Key: "high_demand"}, State{Key: "heat_pump"}, State{Key: "gas"}, State{Key: "off"}),
		Reading{"current_temperature", "Current temperature"}, Reading{"temperature", "Target temperature"}),
	"todo":    cards(State{Key: "open", Label: "Items left"}, State{Key: "overdue", Phrase: "todo.overdue"}, State{Key: "done", Phrase: "todo.all_done"}),
	"timer":   cards(State{Key: "active", Label: "Active"}, State{Key: "paused", Label: "Paused"}, State{Key: "idle", Label: "Idle"}),
	"counter": {Bands: true},
	// A geo location's state is the distance (bands); the feed's alert level is a word that feeds differ in, so its keys are free.
	"geo_location": {Bands: true, Free: true},
	"camera":       cards(State{Key: "idle"}, State{Key: "recording"}, State{Key: "streaming"}),
	"light":        withReadings(cards(State{Key: "on", Label: "On"}, State{Key: "off", Label: "Off"}), Reading{"brightness", "Brightness"}),
}

// BinaryWording is Home Assistant's own wording of on and off for each binary sensor device class it has words for, with our
// wording over it (package hawords): nothing is typed here.
var BinaryWording = hawords.BinaryClasses()

// init gives every state its words. Each domain gets a copy of its states, because openClose and onOff are shared by several.
func init() {
	for name, d := range domains {
		states := make([]State, len(d.States))
		for i, s := range d.States {
			if s.Phrase != "" {
				s.Label = i18n.LCDTable(i18n.Default)[s.Phrase]
			}
			if s.Label == "" {
				word, ok := hawords.StateWord(name, s.Key)
				if !ok {
					panic("colourcat: Home Assistant has no word for " + name + " " + s.Key + ": give the state a Label")
				}
				s.Label = word
				if s.Mode {
					s.Label = "Mode: " + word
				}
			}
			states[i] = s
		}
		d.States = states
		domains[name] = d
	}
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

// ValidSource reports whether bands may follow source on a widget of the domain: "state" (or empty) where the domain's
// state is a number, else one of its Readings.
func ValidSource(domain, source string) bool {
	d, ok := domains[domain]
	if !ok {
		return false
	}
	if source == "" || source == "state" {
		return d.Bands
	}
	for _, r := range d.Readings {
		if r.Key == source {
			return true
		}
	}
	return false
}
