package thermald

import (
	"encoding/json"
	"testing"
	"time"
)

func TestPidGovernorTransitions(t *testing.T) {
	gov := NewPidGovernor(65.0, 5*time.Second)

	now := time.Now()

	// Initial temperature 50°C -> Tier 0
	tier, changed, err, _, _, _, _ := gov.Update(50.0, now)
	if tier != Tier0Normal {
		t.Fatalf("expected Tier0Normal at 50°C, got %v", tier)
	}
	if changed {
		t.Fatalf("expected no change on initial tick")
	}
	if err >= 0 {
		t.Fatalf("expected negative error at 50°C vs 65°C, got %v", err)
	}

	// Temperature rises smoothly to 58.5°C -> Tier 1 (Mild)
	now = now.Add(1 * time.Second)
	tier, changed, _, _, _, _, _ = gov.Update(58.5, now)
	if tier != Tier1Mild {
		t.Fatalf("expected Tier1Mild at 58.5°C, got %v", tier)
	}
	if !changed {
		t.Fatalf("expected tier changed to true on escalation to Tier1")
	}

	// Temperature climbs to 62.5°C -> Tier 2 (Moderate)
	now = now.Add(1 * time.Second)
	tier, changed, _, _, _, _, _ = gov.Update(62.5, now)
	if tier != Tier2Moderate {
		t.Fatalf("expected Tier2Moderate at 62.5°C, got %v", tier)
	}
	if !changed {
		t.Fatalf("expected tier changed to true on escalation to Tier2")
	}

	// Temperature climbs to 64.8°C -> Tier 3 (Heavy)
	now = now.Add(1 * time.Second)
	tier, changed, _, _, _, _, _ = gov.Update(64.8, now)
	if tier != Tier3Heavy {
		t.Fatalf("expected Tier3Heavy at 64.8°C, got %v", tier)
	}

	// Critical spike to 66.5°C -> Tier 4 (Critical)
	now = now.Add(1 * time.Second)
	tier, changed, _, _, _, _, _ = gov.Update(66.5, now)
	if tier != Tier4Critical {
		t.Fatalf("expected Tier4Critical at 66.5°C, got %v", tier)
	}

	// Cooling down to 55°C immediately: should NOT drop tier immediately due to 5s hysteresis
	now = now.Add(1 * time.Second)
	tier, changed, _, _, _, _, _ = gov.Update(55.0, now)
	if tier != Tier4Critical {
		t.Fatalf("expected hysteresis to hold Tier4Critical at 1s, got %v", tier)
	}
	if changed {
		t.Fatalf("expected no tier change during hysteresis window")
	}

	// After 6 seconds below threshold: hysteresis allows de-throttling
	now = now.Add(6 * time.Second)
	tier, changed, _, _, _, _, out := gov.Update(50.0, now)
	if tier >= Tier4Critical {
		t.Fatalf("expected de-throttling after hysteresis window, got %v (out=%.1f)", tier, out)
	}
	if !changed {
		t.Fatalf("expected tier changed to true on de-throttling")
	}
}

func TestStatusSerialization(t *testing.T) {
	st := Status{
		Timestamp:         time.Now(),
		UptimeSeconds:     120,
		SocTemperature:    48.5,
		GpuTemperature:    47.2,
		MaxTemperature:    48.5,
		TargetTemperature: 65.0,
		ThrottleLevel:     Tier0Normal,
		ThrottleTierName:  Tier0Normal.String(),
		ManualOverride:    -1,
		ActiveCores:       4,
		CpuMaxFreqKHz:     1512000,
		CpuGovernor:       "interactive",
		WatchdogAlive:     true,
		SupervisorAlive:   true,
		LastAction:        "Normal operation",
	}

	data, err := json.Marshal(st)
	if err != nil {
		t.Fatalf("json marshal failed: %v", err)
	}

	var parsed Status
	if err := json.Unmarshal(data, &parsed); err != nil {
		t.Fatalf("json unmarshal failed: %v", err)
	}

	if parsed.MaxTemperature != 48.5 || parsed.ActiveCores != 4 || parsed.TargetTemperature != 65.0 {
		t.Fatalf("parsed status mismatch: %+v", parsed)
	}
}
