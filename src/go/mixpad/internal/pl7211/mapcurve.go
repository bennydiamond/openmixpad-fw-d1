package pl7211

// CurveNames lists the dimming curves by ID (index == curve ID).
var CurveNames = [8]string{"led_cutin", "logarithmic", "linear", "incandescent", "high_thresh", "scurve", "square", "exponential"}

// DefaultCurve is "scurve": the table the stock D1 firmware uses for its own dimmer.
const DefaultCurve = 5

// CurveID resolves a curve name ("logarithmic") or numeric string ("1") to its ID.
func CurveID(s string) (int, bool) {
	for i, n := range CurveNames {
		if n == s {
			return i, true
		}
	}
	if len(s) == 1 && s[0] >= '0' && s[0] <= '7' {
		return int(s[0] - '0'), true
	}
	return 0, false
}

// MapCurve converts a brightness percentage (1..100) into a PL7211 conduction
// step inside the window [minStep..maxStep]. Only the shape of a table is used: it is stretched to
// span the whole window, so 100% is exactly maxStep. The stock firmware sends the table value as it is.
// brightnessPct <= 0 returns 0 (fully off).
func MapCurve(curve int, brightnessPct int, minStep, maxStep uint16) uint16 {
	if brightnessPct <= 0 {
		return 0
	}
	if brightnessPct > 100 {
		brightnessPct = 100
	}
	idx := (brightnessPct*255 + 50) / 100
	if idx < 1 {
		idx = 1
	}
	if idx > 255 {
		idx = 255
	}
	if minStep < 1 {
		minStep = 1
	}
	if maxStep > 1024 {
		maxStep = 1024
	}
	if minStep > maxStep {
		minStep = maxStep
	}
	if curve < 0 || curve >= len(allCurves) {
		curve = DefaultCurve
	}
	c := allCurves[curve]
	cVal, cMin, cMax := uint32(c[idx]), uint32(c[1]), uint32(c[255])
	var delta uint32
	if cVal > cMin {
		delta = cVal - cMin
	}
	span := uint32(1)
	if cMax > cMin {
		span = cMax - cMin
	}
	step := uint32(minStep) + (delta*uint32(maxStep-minStep))/span
	if step > uint32(maxStep) {
		step = uint32(maxStep)
	}
	return uint16(step)
}

// UnmapCurve inverts MapCurve, returning the normalized brightness level (0.0..1.0)
// corresponding to a PL7211 conduction step under the given curve and [minStep..maxStep] window.
func UnmapCurve(curve int, step, minStep, maxStep uint16) float64 {
	if step == 0 {
		return 0
	}
	if minStep < 1 {
		minStep = 1
	}
	if maxStep > 1024 {
		maxStep = 1024
	}
	if minStep > maxStep {
		minStep = maxStep
	}
	if step <= minStep {
		return 0.01
	}
	if step >= maxStep {
		return 1.0
	}
	var prev uint16
	for pct := 1; pct <= 100; pct++ {
		s := MapCurve(curve, pct, minStep, maxStep)
		if s == step {
			last := pct
			for last < 100 && MapCurve(curve, last+1, minStep, maxStep) == step {
				last++
			}
			return (float64(pct+last) / 2.0) / 100.0
		}
		if s > step {
			if pct == 1 {
				return 0.01
			}
			span := float64(s - prev)
			frac := 0.0
			if span > 0 {
				frac = float64(step-prev) / span
			}
			return (float64(pct-1) + frac) / 100.0
		}
		prev = s
	}
	return 1.0
}
