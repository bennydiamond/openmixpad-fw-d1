// Package colourcat is the one list of what a widget's colours can be set for: per domain, which states a person can give a
// colour to and whether bands on a number apply. The configuration daemon validates against it and the web console fetches
// it, so the page never holds a list of states of its own. The design is docs/architecture/widget_colour_configuration_design.md.
package colourcat

import (
	"encoding/json"
	"regexp"
	"strings"
)

// Reading is a number a card shows besides its status: the key of the attribute Home Assistant reports it in, and the
// words the dialog shows. Bands on a Reading colour the card by it (kind C of the design).
type Reading struct {
	Key   string `json:"key"`
	Label string `json:"label"`
}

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

var openClose = []State{{"open", "Open"}, {"closed", "Closed"}, {"opening", "Opening"}, {"closing", "Closing"}}

var onOff = []State{{"on", "On"}, {"off", "Off"}}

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
	"siren":         {States: []State{{"on", "Sounding"}, {"off", "Silent"}}},
	"remote":        {States: onOff},
	"update":        {States: []State{{"on", "Update available"}, {"off", "Up to date"}, {"installing", "Installing"}}},

	"calendar": cards(State{"on", "Event happening"}, State{"off", "No event"}),
	"lock": cards(State{"locked", "Locked"}, State{"unlocked", "Unlocked"}, State{"locking", "Locking"}, State{"unlocking", "Unlocking"},
		State{"jammed", "Jammed"}, State{"open", "Open"}, State{"opening", "Opening"}),
	"cover": withReadings(cards(openClose...), Reading{"current_position", "Position (%)"}),
	"valve": withReadings(cards(openClose...), Reading{"current_position", "Position (%)"}),
	"alarm_control_panel": cards(State{"disarmed", "Disarmed"}, State{"armed_home", "Armed home"}, State{"armed_away", "Armed away"},
		State{"armed_night", "Armed night"}, State{"armed_vacation", "Armed vacation"}, State{"armed_custom_bypass", "Armed custom bypass"},
		State{"pending", "Pending"}, State{"arming", "Arming"}, State{"disarming", "Disarming"}, State{"triggered", "Triggered"}),
	"vacuum": cards(State{"cleaning", "Cleaning"}, State{"docked", "Docked"}, State{"idle", "Idle"}, State{"paused", "Paused"},
		State{"returning", "Returning"}, State{"error", "Error"}),
	"lawn_mower": cards(State{"mowing", "Mowing"}, State{"docked", "Docked"}, State{"paused", "Paused"}, State{"returning", "Returning"},
		State{"error", "Error"}),
	"media_player": cards(State{"playing", "Playing"}, State{"paused", "Paused"}, State{"idle", "Idle"}, State{"buffering", "Buffering"},
		State{"on", "On"}, State{"standby", "Standby"}, State{"off", "Off"}),
	"person":         cards(State{"home", "Home"}, State{"not_home", "Away"}, State{"other", "Any other zone"}),
	"device_tracker": cards(State{"home", "Home"}, State{"not_home", "Away"}, State{"other", "Any other zone"}),
	"climate": withReadings(cards(State{"heating", "Heating"}, State{"cooling", "Cooling"}, State{"drying", "Drying"}, State{"fan", "Fan"},
		State{"idle", "Idle"}, State{"off", "Off"}, State{"preheating", "Preheating"}, State{"defrosting", "Defrosting"},
		State{"heat", "Mode: heat"}, State{"cool", "Mode: cool"}, State{"heat_cool", "Mode: heat/cool"}, State{"auto", "Mode: auto"},
		State{"dry", "Mode: dry"}, State{"fan_only", "Mode: fan only"}),
		Reading{"current_temperature", "Current temperature"}, Reading{"temperature", "Target temperature"}),
	"fan": withReadings(cards(State{"on", "On"}, State{"off", "Off"}), Reading{"percentage", "Speed (%)"}),
	"humidifier": withReadings(cards(State{"humidifying", "Humidifying"}, State{"drying", "Drying"}, State{"idle", "Idle"}, State{"off", "Off"},
		State{"on", "On"}), Reading{"current_humidity", "Current humidity"}, Reading{"humidity", "Target humidity"}),
	"water_heater": withReadings(cards(State{"eco", "Eco"}, State{"electric", "Electric"}, State{"performance", "Performance"},
		State{"high_demand", "High demand"}, State{"heat_pump", "Heat pump"}, State{"gas", "Gas"}, State{"off", "Off"}),
		Reading{"current_temperature", "Current temperature"}, Reading{"temperature", "Target temperature"}),
	"todo": cards(State{"open", "Items left"}, State{"overdue", "Overdue"}, State{"done", "All done"}),
	// A geo location's state is the distance (bands); the feed's alert level is a word that feeds differ in, so its keys are free.
	"geo_location": {Bands: true, Free: true},
	"camera":       cards(State{"idle", "Idle"}, State{"recording", "Recording"}, State{"streaming", "Streaming"}),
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
