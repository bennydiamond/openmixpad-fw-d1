package colourcat

import (
	"encoding/json"
	"testing"
)

func TestDomainOf(t *testing.T) {
	for in, want := range map[string]string{"binary_sensor.door": "binary_sensor", "sensor.x.y": "sensor", "nodot": "", "": ""} {
		if got := DomainOf(in); got != want {
			t.Errorf("DomainOf(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestValidKey(t *testing.T) {
	cases := []struct {
		domain, key string
		want        bool
	}{
		{"binary_sensor", "on", true},
		{"binary_sensor", "off", true},
		{"binary_sensor", "open", false},
		{"binary_sensor", "unavailable", false},
		{"binary_sensor", "unknown", false},
		{"update", "installing", true},
		{"siren", "on", true},
		{"sensor", "charging", true}, // an enum sensor's option: any short text
		{"sensor", "unavailable", false},
		{"sensor", "UNKNOWN", false},
		{"sensor", "", false},
		{"number", "on", false}, // no states on a number
		{"weather", "sunny", false},
		{"lock", "jammed", true},
		{"lock", "unavailable", false},
		{"person", "other", true},
		{"person", "work", false},
		{"camera", "recording", true},
		{"media_player", "standby", true},
		{"alarm_control_panel", "armed_custom_bypass", true},
		{"calendar", "on", true},
		{"todo", "overdue", true},
		{"todo", "unavailable", false},
		{"timer", "active", true},
		{"timer", "paused", true},
		{"timer", "idle", true},
		{"timer", "bogus", false},
		{"counter", "on", false},
		{"geo_location", "Emergency Warning", true},
		{"geo_location", "unknown", false},
		{"nonsense", "on", false},
	}
	for _, c := range cases {
		if got := ValidKey(c.domain, c.key); got != c.want {
			t.Errorf("ValidKey(%q, %q) = %v, want %v", c.domain, c.key, got, c.want)
		}
	}
	long := make([]byte, 65)
	for i := range long {
		long[i] = 'a'
	}
	if ValidKey("sensor", string(long)) {
		t.Error("a 65-character key was accepted")
	}
}

func TestEveryBinaryWordingIsComplete(t *testing.T) {
	for dc, w := range BinaryWording {
		if w[0] == "" || w[1] == "" || w[0] == w[1] {
			t.Errorf("binary sensor class %q has bad wording %v", dc, w)
		}
	}
}

func TestJSONHasWhatTheDialogNeeds(t *testing.T) {
	var got struct {
		Domains       map[string]Domain    `json:"domains"`
		BinaryWording map[string][2]string `json:"binary_wording"`
		MaxStates     int                  `json:"max_states"`
	}
	if err := json.Unmarshal(JSON(), &got); err != nil {
		t.Fatal(err)
	}
	if len(got.Domains["binary_sensor"].States) != 2 || !got.Domains["sensor"].Bands || got.MaxStates != MaxStates || got.BinaryWording["door"][0] != "Open" {
		t.Errorf("catalogue = %+v", got)
	}
}

func TestCardsOfTheirOwnHaveNoTint(t *testing.T) {
	for _, d := range []string{"calendar", "lock", "cover", "valve", "alarm_control_panel", "vacuum", "lawn_mower", "media_player", "person", "device_tracker", "camera", "climate", "fan", "humidifier", "water_heater", "todo", "timer"} {
		dom, ok := Lookup(d)
		if !ok || !dom.NoTint || len(dom.States) == 0 {
			t.Errorf("%s: want a state list and no tint, got %+v (known %v)", d, dom, ok)
		}
	}
	for _, d := range []string{"sensor", "binary_sensor", "update"} {
		if dom, _ := Lookup(d); dom.NoTint {
			t.Errorf("%s has a tint option on the generic Sensor card", d)
		}
	}
}

func TestValidSource(t *testing.T) {
	cases := []struct {
		domain, source string
		want           bool
	}{
		{"sensor", "", true},
		{"sensor", "state", true},
		{"sensor", "current_temperature", false},
		{"air_quality", "state", true},
		{"air_quality", "carbon_dioxide", true},
		{"air_quality", "humidity", false},
		{"climate", "", false}, // the state of a climate is a word
		{"climate", "state", false},
		{"climate", "current_temperature", true},
		{"climate", "temperature", true},
		{"fan", "percentage", true},
		{"humidifier", "current_humidity", true},
		{"water_heater", "temperature", true},
		{"cover", "current_position", true},
		{"cover", "current_tilt_position", false},
		{"valve", "current_position", true},
		{"weather", "temperature", false},
		{"lock", "current_position", false},
	}
	for _, c := range cases {
		if got := ValidSource(c.domain, c.source); got != c.want {
			t.Errorf("ValidSource(%q, %q) = %v, want %v", c.domain, c.source, got, c.want)
		}
	}
}

func TestStateNamesAreHomeAssistantsWordsWithOurWordingOverThem(t *testing.T) {
	label := func(domain, key string) string {
		for _, s := range domains[domain].States {
			if s.Key == key {
				return s.Label
			}
		}
		return ""
	}
	for _, c := range []struct{ domain, key, want string }{
		{"lock", "locked", "Locked"},
		{"cover", "opening", "Opening"},
		{"vacuum", "returning", "Returning to dock"},
		{"update", "off", "Up-to-date"},
		{"siren", "on", "Sounding"}, // our wording (src/i18n/ha_words.en.overrides.json), the same as on the LCD
		{"climate", "heating", "Heating"},
		{"climate", "heat", "Mode: Heat"},
		{"humidifier", "humidifying", "Humidifying"},
		{"person", "other", "Any other zone"}, // Home Assistant has no word for it: ours
	} {
		if got := label(c.domain, c.key); got != c.want {
			t.Errorf("%s %s: %q, want %q", c.domain, c.key, got, c.want)
		}
	}
	for name, d := range domains {
		for _, s := range d.States {
			if s.Label == "" {
				t.Errorf("%s %s has no words", name, s.Key)
			}
		}
	}
	if BinaryWording["presence"] != [2]string{"Detected", "Clear"} {
		t.Errorf("presence: %v", BinaryWording["presence"])
	}
}
