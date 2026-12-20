package configd

import "testing"

func TestValidateVoiceReservedPorts(t *testing.T) {
	for _, port := range []string{"80", "443", "5353", "6053", "8080", "9090", "70000"} {
		m := voiceDefaults()
		m["port"] = port
		if err := validateVoice(m); err == nil {
			t.Fatalf("expected voice.port=%s to be rejected", port)
		}
	}
	m := voiceDefaults()
	m["port"] = "10700"
	if err := validateVoice(m); err != nil {
		t.Fatalf("expected voice.port=10700 to pass, got %v", err)
	}
}
