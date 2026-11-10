package thermald

import (
	"math"
	"time"
)

// PidGovernor calculates thermal control effort and maps it to throttling tiers.
type PidGovernor struct {
	targetTemp   float64
	kp           float64
	ki           float64
	kd           float64

	integral     float64
	prevTemp     float64
	prevTime     time.Time
	hasPrev      bool

	currentTier  ThrottleTier
	tierEnterTime time.Time
	stableWindow time.Duration

	// Metrics from last computation
	lastError    float64
	lastP        float64
	lastI        float64
	lastD        float64
	lastOutput   float64
}

// NewPidGovernor creates an initialized PID thermal governor.
func NewPidGovernor(targetTemp float64, stableWindow time.Duration) *PidGovernor {
	if targetTemp <= 0 {
		targetTemp = 65.0
	}
	if stableWindow <= 0 {
		stableWindow = 10 * time.Second
	}

	return &PidGovernor{
		targetTemp:   targetTemp,
		kp:           4.0,  // Proportional gain
		ki:           0.2,  // Integral gain
		kd:           8.0,  // Derivative gain (rapid rate of rise detection)
		stableWindow: stableWindow,
		currentTier:  Tier0Normal,
	}
}

// SetTarget updates the target ceiling temperature.
func (p *PidGovernor) SetTarget(t float64) {
	if t >= 50.0 && t <= 80.0 {
		p.targetTemp = t
	}
}

// Target returns the current ceiling temperature.
func (p *PidGovernor) Target() float64 {
	return p.targetTemp
}

// Update computes the PID control output and determines if a tier transition should occur.
func (p *PidGovernor) Update(currentTemp float64, now time.Time) (ThrottleTier, bool, float64, float64, float64, float64, float64) {
	if !p.hasPrev {
		p.prevTemp = currentTemp
		p.prevTime = now
		p.tierEnterTime = now
		p.hasPrev = true
		err := currentTemp - p.targetTemp
		p.lastError = err
		return p.currentTier, false, err, 0, 0, 0, 0
	}

	dt := now.Sub(p.prevTime).Seconds()
	if dt <= 0.05 {
		dt = 0.05
	}

	// Error relative to target ceiling: positive means above target, negative means below
	err := currentTemp - p.targetTemp
	p.lastError = err

	// Proportional
	p.lastP = p.kp * err

	// Integral with anti-windup (only active within 10°C of target)
	if currentTemp >= (p.targetTemp - 10.0) {
		p.integral += err * dt
		if p.integral > 30.0 {
			p.integral = 30.0
		} else if p.integral < -15.0 {
			p.integral = -15.0
		}
	} else {
		// Cool regime: decay integral
		p.integral *= 0.95
	}
	p.lastI = p.ki * p.integral

	// Derivative: rate of temperature change (°C/sec), clamped to filter out spurious sensor spikes
	dTemp := (currentTemp - p.prevTemp) / dt
	if dTemp > 2.0 {
		dTemp = 2.0
	} else if dTemp < -2.0 {
		dTemp = -2.0
	}
	p.lastD = p.kd * dTemp

	p.prevTemp = currentTemp
	p.prevTime = now

	// Control output: scaled to 0..100% throttling demand
	// Zero point is set so at T < targetTemp - 8°C output is <= 0
	rawOutput := p.lastP + p.lastI + p.lastD + 25.0
	output := math.Max(0.0, math.Min(100.0, rawOutput))
	p.lastOutput = output

	// Determine candidate tier based on temperature and control output
	candidateTier := p.determineCandidateTier(currentTemp, output)

	tierChanged := false
	if candidateTier > p.currentTier {
		// Temperature or rate of rise is escalating: THROTTLE IMMEDIATELY (no delay)
		p.currentTier = candidateTier
		p.tierEnterTime = now
		tierChanged = true
	} else if candidateTier < p.currentTier {
		// Temperature is cooling down: enforce hysteresis window before de-throttling
		if now.Sub(p.tierEnterTime) >= p.stableWindow {
			p.currentTier = candidateTier
			p.tierEnterTime = now
			tierChanged = true
		}
	} else {
		// Maintained same tier
	}

	return p.currentTier, tierChanged, p.lastError, p.lastP, p.lastI, p.lastD, p.lastOutput
}

func (p *PidGovernor) determineCandidateTier(temp float64, output float64) ThrottleTier {
	// Hard safety overrides regardless of PID history:
	if temp >= 66.0 || output >= 85.0 {
		return Tier4Critical
	}
	if temp >= (p.targetTemp - 0.5) || output >= 65.0 { // >= 64.5°C
		return Tier3Heavy
	}
	if temp >= (p.targetTemp - 3.0) || output >= 40.0 { // >= 62.0°C
		return Tier2Moderate
	}
	if temp >= (p.targetTemp - 7.0) || output >= 15.0 { // >= 58.0°C
		return Tier1Mild
	}
	return Tier0Normal
}

// CurrentMetrics returns the last computed PID values.
func (p *PidGovernor) CurrentMetrics() (err, P, I, D, out float64) {
	return p.lastError, p.lastP, p.lastI, p.lastD, p.lastOutput
}

// SetCurrentTier updates the active regulation tier (used on manual override synchronization).
func (p *PidGovernor) SetCurrentTier(t ThrottleTier) {
	p.currentTier = t
	p.tierEnterTime = time.Now()
}
