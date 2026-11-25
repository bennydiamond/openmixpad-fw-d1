package hawords

import "testing"

func TestWordIsFoundLikeTheUIFindsIt(t *testing.T) {
	cases := []struct{ domain, class, attr, value, want string }{
		{"lock", "", "state", "locked", "Locked"},
		{"binary_sensor", "door", "state", "on", "Open"},
		{"binary_sensor", "no_such_class", "state", "on", "On"},
		{"climate", "", "hvac_action", "heating", "Heating"},
		{"siren", "", "state", "on", "Sounding"},
		{"binary_sensor", "presence", "state", "off", "Clear"},
	}
	for _, c := range cases {
		if got, ok := Word(c.domain, c.class, c.attr, c.value); !ok || got != c.want {
			t.Errorf("Word(%s %s %s %s) = %q, %v; want %q", c.domain, c.class, c.attr, c.value, got, ok, c.want)
		}
	}
	for _, v := range []string{"", "unavailable", "unknown", "no_such_state"} {
		if got, ok := Word("lock", "", "state", v); ok {
			t.Errorf("a word for %q: %q", v, got)
		}
	}
}

func TestBinaryClassesIncludeOurPresenceWording(t *testing.T) {
	classes := BinaryClasses()
	if classes["door"] != [2]string{"Open", "Closed"} || classes["presence"] != [2]string{"Detected", "Clear"} {
		t.Errorf("door %v presence %v", classes["door"], classes["presence"])
	}
	if len(classes) < 20 {
		t.Errorf("only %d device classes", len(classes))
	}
}
