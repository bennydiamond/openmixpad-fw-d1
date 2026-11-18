package pl7211

// CurveNames lists the dimming curves by ID (index == curve ID).
var CurveNames = [8]string{"led_cutin", "logarithmic", "linear", "incandescent", "high_thresh", "scurve", "square", "exponential"}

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
// step inside the window [minStep..maxStep] using the stock Orvibo lookup tables
// (same algorithm as liborbdimmer Dimmer_MapCurve, extended with a ceiling).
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
		curve = 1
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
