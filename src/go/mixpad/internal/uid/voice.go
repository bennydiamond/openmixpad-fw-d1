package uid

import (
	"context"
	"strings"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/voiced"
)

// VoiceState holds the live session state and normalized RMS amplitude from org.mixpad.Voice.
type VoiceState struct {
	Enabled      bool
	State        string
	HAConnected  bool
	AmplitudeRMS float64
}

func (v VoiceState) message() map[string]any {
	return map[string]any{
		"cmd":           "voice_state",
		"enabled":       v.Enabled,
		"state":         v.State,
		"ha_connected":  v.HAConnected,
		"amplitude_rms": v.AmplitudeRMS,
	}
}

// VoiceConfig holds UI-relevant voice settings from configd's "voice" namespace.
type VoiceConfig struct {
	Enabled         bool
	ReactiveScreen  bool
	Visualizer      string
	FollowNightMode bool
}

func (c VoiceConfig) message() map[string]any {
	return map[string]any{
		"cmd":               "voice_config",
		"enabled":           c.Enabled,
		"reactive_screen":   c.ReactiveScreen,
		"visualizer":        c.Visualizer,
		"follow_night_mode": c.FollowNightMode,
	}
}

// MergeVoiceProperties applies a partial or full org.mixpad.Voice property map onto base.
func MergeVoiceProperties(base VoiceState, props map[string]dbus.Variant) VoiceState {
	if v, ok := props["Enabled"]; ok {
		if b, ok := v.Value().(bool); ok {
			base.Enabled = b
		}
	}
	if v, ok := props["State"]; ok {
		if s, ok := v.Value().(string); ok {
			base.State = s
		}
	}
	if v, ok := props["HAConnected"]; ok {
		if b, ok := v.Value().(bool); ok {
			base.HAConnected = b
		}
	}
	if v, ok := props["AmplitudeRMS"]; ok {
		if f, ok := v.Value().(float64); ok {
			base.AmplitudeRMS = f
		}
	}
	return base
}

// VoiceStateFromProperties reads org.mixpad.Voice's D-Bus properties.
func VoiceStateFromProperties(props map[string]dbus.Variant) VoiceState {
	return MergeVoiceProperties(VoiceState{}, props)
}

// VoiceConfigFromNamespace parses configd's "voice" namespace for UI settings.
func VoiceConfigFromNamespace(vals map[string]string) VoiceConfig {
	vis := strings.TrimSpace(vals["visualizer"])
	switch vis {
	case "soundwave", "pulse_orb", "horizon_ribbon", "minimal_pill":
	default:
		vis = "soundwave"
	}
	return VoiceConfig{
		Enabled:         strings.EqualFold(strings.TrimSpace(vals["enabled"]), "true"),
		ReactiveScreen:  !strings.EqualFold(strings.TrimSpace(vals["reactive_screen"]), "false"),
		Visualizer:      vis,
		FollowNightMode: !strings.EqualFold(strings.TrimSpace(vals["follow_night_mode"]), "false"),
	}
}

// SetVoiceState records the latest voice session state and broadcasts it when changed.
func (d *Daemon) SetVoiceState(st VoiceState) {
	d.mu.Lock()
	if d.voiceStateKnown && d.voiceState == st {
		d.mu.Unlock()
		return
	}
	d.voiceState, d.voiceStateKnown = st, true
	d.mu.Unlock()
	d.broadcast(st.message())
}

// ApplyVoiceProperties merges a PropertiesChanged delta onto the cached voice state and broadcasts if changed.
func (d *Daemon) ApplyVoiceProperties(props map[string]dbus.Variant) {
	d.mu.Lock()
	next := MergeVoiceProperties(d.voiceState, props)
	if d.voiceStateKnown && d.voiceState == next {
		d.mu.Unlock()
		return
	}
	d.voiceState, d.voiceStateKnown = next, true
	d.mu.Unlock()
	d.broadcast(next.message())
}

// SetVoiceConfig records the latest voice UI settings and broadcasts them when changed.
func (d *Daemon) SetVoiceConfig(cfg VoiceConfig) {
	d.mu.Lock()
	if d.voiceConfigKnown && d.voiceConfig == cfg {
		d.mu.Unlock()
		return
	}
	d.voiceConfig, d.voiceConfigKnown = cfg, true
	d.mu.Unlock()
	d.broadcast(cfg.message())
}

// RefreshVoiceSettings reads the "voice" namespace from configd and broadcasts UI settings.
func (d *Daemon) RefreshVoiceSettings() {
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	if conn == nil {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	defer cancel()
	var vals map[string]string
	if err := conn.Object("org.mixpad.Config", "/org/mixpad/Config").CallWithContext(ctx, "org.mixpad.Config.GetNamespace", 0, "voice").Store(&vals); err != nil {
		return
	}
	d.SetVoiceConfig(VoiceConfigFromNamespace(vals))
}

// PollVoiceState reads org.mixpad.Voice properties once on startup.
func (d *Daemon) PollVoiceState() {
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	if conn == nil {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	defer cancel()
	var props map[string]dbus.Variant
	if err := conn.Object(voiced.BusName, voiced.Path).CallWithContext(ctx, "org.freedesktop.DBus.Properties.GetAll", 0,
		voiced.Iface).Store(&props); err != nil {
		return
	}
	d.SetVoiceState(VoiceStateFromProperties(props))
}
