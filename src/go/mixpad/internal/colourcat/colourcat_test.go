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
