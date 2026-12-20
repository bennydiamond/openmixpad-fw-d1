package uid

import (
	"testing"

	"github.com/godbus/dbus/v5"
)

func TestVoiceStateFromProperties(t *testing.T) {
	got := VoiceStateFromProperties(map[string]dbus.Variant{
		"Enabled":      dbus.MakeVariant(true),
		"State":        dbus.MakeVariant("listening"),
		"HAConnected":  dbus.MakeVariant(true),
		"AmplitudeRMS": dbus.MakeVariant(0.42),
	})
	if !got.Enabled || got.State != "listening" || !got.HAConnected || got.AmplitudeRMS != 0.42 {
		t.Fatalf("unexpected VoiceState: %+v", got)
	}
	msg := got.message()
	if msg["cmd"] != "voice_state" || msg["state"] != "listening" || msg["amplitude_rms"] != 0.42 {
		t.Fatalf("unexpected message: %+v", msg)
	}

	// Partial PropertiesChanged update (e.g. only AmplitudeRMS changed) must preserve State/Enabled/HAConnected.
	merged := MergeVoiceProperties(got, map[string]dbus.Variant{
		"AmplitudeRMS": dbus.MakeVariant(0.18),
	})
	if !merged.Enabled || merged.State != "listening" || !merged.HAConnected || merged.AmplitudeRMS != 0.18 {
		t.Fatalf("partial merge clobbered fields: %+v", merged)
	}
}

func TestVoiceConfigFromNamespace(t *testing.T) {
	def := VoiceConfigFromNamespace(map[string]string{})
	if def.Enabled || !def.ReactiveScreen || def.Visualizer != "soundwave" || !def.FollowNightMode {
		t.Fatalf("unexpected defaults: %+v", def)
	}
	custom := VoiceConfigFromNamespace(map[string]string{
		"enabled":           "true",
		"reactive_screen":   "false",
		"visualizer":        "pulse_orb",
		"follow_night_mode": "false",
	})
	if !custom.Enabled || custom.ReactiveScreen || custom.Visualizer != "pulse_orb" || custom.FollowNightMode {
		t.Fatalf("unexpected custom config: %+v", custom)
	}
	badVis := VoiceConfigFromNamespace(map[string]string{"visualizer": "bogus"})
	if badVis.Visualizer != "soundwave" {
		t.Fatalf("expected bogus visualizer to fall back to soundwave, got %q", badVis.Visualizer)
	}
}
