package configd

import (
	"strconv"
	"strings"
)

// The "voice" namespace: Home Assistant Voice Satellite settings
// (docs/architecture/ha_voice_satellite_design.md).
var voiceKeys = []string{
	"enabled",
	"wake_word",
	"sensitivity",
	"vad_silence_ms",
	"volume",
	"reactive_screen",
	"visualizer",
	"follow_night_mode",
	"chime",
}

func voiceDefaults() map[string]string {
	return map[string]string{
		"enabled":           "false",
		"wake_word":         "okay_nabu",
		"sensitivity":       "0.5",
		"vad_silence_ms":    "1200",
		"volume":            "80",
		"reactive_screen":   "true",
		"visualizer":        "soundwave",
		"follow_night_mode": "true",
		"chime":             "true",
	}
}

func validateVoice(m map[string]string) error {
	for _, k := range []string{"enabled", "reactive_screen", "follow_night_mode", "chime"} {
		if m[k] != "true" && m[k] != "false" {
			return invalid("voice.%s must be true|false", k)
		}
	}
	if strings.TrimSpace(m["wake_word"]) == "" {
		return invalid("voice.wake_word must not be empty")
	}
	sens, err := strconv.ParseFloat(strings.TrimSpace(m["sensitivity"]), 64)
	if err != nil || sens < 0.0 || sens > 1.0 {
		return invalid("voice.sensitivity must be between 0.0 and 1.0")
	}
	if _, err := checkRange(m["vad_silence_ms"], 500, 3000, "voice.vad_silence_ms"); err != nil {
		return err
	}
	if _, err := checkRange(m["volume"], 0, 100, "voice.volume"); err != nil {
		return err
	}
	switch m["visualizer"] {
	case "soundwave", "pulse_orb", "horizon_ribbon", "minimal_pill":
	default:
		return invalid("voice.visualizer must be soundwave|pulse_orb|horizon_ribbon|minimal_pill")
	}
	return nil
}
