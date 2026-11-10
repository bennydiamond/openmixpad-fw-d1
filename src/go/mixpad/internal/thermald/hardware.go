package thermald

import (
	"fmt"
	"os"
	"strconv"
	"strings"
	"sync"
)

const (
	PathCpuOnline      = "/sys/devices/system/cpu/online"
	PathCpu2Online     = "/sys/devices/system/cpu/cpu2/online"
	PathCpu3Online     = "/sys/devices/system/cpu/cpu3/online"
	PathCpuMaxFreq     = "/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq"
	PathCpuCurFreq     = "/sys/devices/system/cpu/cpufreq/policy0/scaling_cur_freq"
	PathCpuGovernor    = "/sys/devices/system/cpu/cpufreq/policy0/scaling_governor"
	PathGpuMaxFreq     = "/sys/class/devfreq/ff400000.gpu/max_freq"
	PathGpuCurFreq     = "/sys/class/devfreq/ff400000.gpu/cur_freq"
	PathBacklightDir   = "/sys/class/backlight"
)

// HardwareController manages the low-level sysfs interfaces for CPU, GPU, and display.
type HardwareController struct {
	mu sync.Mutex

	// Baseline values to restore on graceful shutdown
	initialCores    int
	initialCpuMax   uint32
	initialGovernor string
	initialGpuMax   uint64

	currentTier     ThrottleTier
	clampedBacklight bool
}

// NewHardwareController initializes the controller and snapshots baseline parameters.
func NewHardwareController() *HardwareController {
	h := &HardwareController{
		initialCores:    4,
		initialCpuMax:   1512000,
		initialGovernor: "interactive",
		initialGpuMax:   520000000,
		currentTier:     Tier0Normal,
	}

	// Capture initial baseline
	if curGov := h.GetCpuGovernor(); curGov != "" {
		h.initialGovernor = curGov
	}
	if maxFreq := h.GetCpuMaxFreq(); maxFreq > 0 {
		h.initialCpuMax = maxFreq
	}
	if gpuMax := h.GetGpuMaxFreq(); gpuMax > 0 {
		h.initialGpuMax = gpuMax
	}
	h.initialCores = h.GetActiveCores()

	return h
}

// ApplyTier configures system hardware according to the specified throttle tier.
func (h *HardwareController) ApplyTier(tier ThrottleTier) (string, error) {
	h.mu.Lock()
	defer h.mu.Unlock()

	var actionDesc string

	switch tier {
	case Tier0Normal:
		// 4 cores, 1.512 GHz, interactive governor, 520MHz GPU
		_ = h.setCores(4)
		_ = h.setCpuMaxFreq(1512000)
		_ = h.setGovernor(h.initialGovernor)
		_ = h.setGpuMaxFreq(520000000)
		h.clampedBacklight = false
		actionDesc = "Restored full performance: 4 cores online, 1.512GHz CPU, 520MHz GPU, governor=" + h.initialGovernor

	case Tier1Mild:
		// 4 cores, 1.200 GHz, interactive governor, 400MHz GPU
		_ = h.setCores(4)
		_ = h.setCpuMaxFreq(1200000)
		_ = h.setGovernor("interactive")
		_ = h.setGpuMaxFreq(400000000)
		h.clampedBacklight = false
		actionDesc = "Tier 1 Mild Throttle: 4 cores, capped CPU to 1.200GHz, GPU to 400MHz"

	case Tier2Moderate:
		// 3 cores (cpu3 off), 1.008 GHz, interactive/conservative, 300MHz GPU
		_ = h.setCores(3)
		_ = h.setCpuMaxFreq(1008000)
		_ = h.setGovernor("conservative")
		_ = h.setGpuMaxFreq(300000000)
		h.clampedBacklight = false
		actionDesc = "Tier 2 Moderate Throttle: 3 cores (offline core 3), capped CPU to 1.008GHz, GPU to 300MHz, conservative governor"

	case Tier3Heavy:
		// 2 cores (cpu2 & cpu3 off), 816 MHz, conservative, 200MHz GPU, backlight clamp
		_ = h.setCores(2)
		_ = h.setCpuMaxFreq(816000)
		_ = h.setGovernor("conservative")
		_ = h.setGpuMaxFreq(200000000)
		_ = h.clampBacklight(160)
		h.clampedBacklight = true
		actionDesc = "Tier 3 Heavy Throttle: 2 cores (offline cores 2 & 3), capped CPU to 816MHz, GPU to 200MHz, backlight clamped to 160"

	case Tier4Critical:
		// 2 cores, 408 MHz (minimum), powersave, 200MHz GPU, backlight clamp 100
		_ = h.setCores(2)
		_ = h.setCpuMaxFreq(408000)
		_ = h.setGovernor("powersave")
		_ = h.setGpuMaxFreq(200000000)
		_ = h.clampBacklight(100)
		h.clampedBacklight = true
		actionDesc = "Tier 4 Critical Emergency Throttle: 2 cores, minimum CPU 408MHz, powersave governor, GPU 200MHz, backlight clamped to 100"
	}

	h.currentTier = tier
	return actionDesc, nil
}

// RestoreBaseline reverts hardware to initial unthrottled settings.
func (h *HardwareController) RestoreBaseline() {
	h.mu.Lock()
	defer h.mu.Unlock()

	_ = h.setCores(h.initialCores)
	_ = h.setCpuMaxFreq(h.initialCpuMax)
	_ = h.setGovernor(h.initialGovernor)
	_ = h.setGpuMaxFreq(h.initialGpuMax)
	h.clampedBacklight = false
}

func (h *HardwareController) setCores(count int) error {
	switch count {
	case 2:
		_ = os.WriteFile(PathCpu3Online, []byte("0\n"), 0644)
		_ = os.WriteFile(PathCpu2Online, []byte("0\n"), 0644)
	case 3:
		_ = os.WriteFile(PathCpu2Online, []byte("1\n"), 0644)
		_ = os.WriteFile(PathCpu3Online, []byte("0\n"), 0644)
	default: // 4 cores
		_ = os.WriteFile(PathCpu2Online, []byte("1\n"), 0644)
		_ = os.WriteFile(PathCpu3Online, []byte("1\n"), 0644)
	}
	return nil
}

func (h *HardwareController) setCpuMaxFreq(freqKHz uint32) error {
	return os.WriteFile(PathCpuMaxFreq, []byte(fmt.Sprintf("%d\n", freqKHz)), 0644)
}

func (h *HardwareController) setGovernor(gov string) error {
	if gov == "" {
		gov = "interactive"
	}
	return os.WriteFile(PathCpuGovernor, []byte(gov+"\n"), 0644)
}

func (h *HardwareController) setGpuMaxFreq(freqHz uint64) error {
	return os.WriteFile(PathGpuMaxFreq, []byte(fmt.Sprintf("%d\n", freqHz)), 0644)
}

func (h *HardwareController) clampBacklight(maxVal int) error {
	entries, err := os.ReadDir(PathBacklightDir)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		brightPath := PathBacklightDir + "/" + entry.Name() + "/brightness"
		data, err := os.ReadFile(brightPath)
		if err != nil {
			continue
		}
		cur, err := strconv.Atoi(strings.TrimSpace(string(data)))
		if err == nil && cur > maxVal {
			_ = os.WriteFile(brightPath, []byte(fmt.Sprintf("%d\n", maxVal)), 0644)
		}
	}
	return nil
}

// GetActiveCores returns the count of currently online CPU cores.
func (h *HardwareController) GetActiveCores() int {
	data, err := os.ReadFile(PathCpuOnline)
	if err != nil {
		return 4
	}
	s := strings.TrimSpace(string(data))
	// Formats: "0-3" (4), "0-2" (3), "0-1" (2), "0" (1)
	if s == "0-3" {
		return 4
	} else if s == "0-2" {
		return 3
	} else if s == "0-1" {
		return 2
	} else if s == "0" {
		return 1
	}
	return 4
}

// GetCpuMaxFreq returns the current scaling_max_freq in kHz.
func (h *HardwareController) GetCpuMaxFreq() uint32 {
	data, err := os.ReadFile(PathCpuMaxFreq)
	if err != nil {
		return 1512000
	}
	val, err := strconv.ParseUint(strings.TrimSpace(string(data)), 10, 32)
	if err != nil {
		return 1512000
	}
	return uint32(val)
}

// GetCpuCurFreq returns the current scaling_cur_freq in kHz.
func (h *HardwareController) GetCpuCurFreq() uint32 {
	data, err := os.ReadFile(PathCpuCurFreq)
	if err != nil {
		return 0
	}
	val, err := strconv.ParseUint(strings.TrimSpace(string(data)), 10, 32)
	if err != nil {
		return 0
	}
	return uint32(val)
}

// GetCpuGovernor returns the active cpufreq governor name.
func (h *HardwareController) GetCpuGovernor() string {
	data, err := os.ReadFile(PathCpuGovernor)
	if err != nil {
		return "interactive"
	}
	return strings.TrimSpace(string(data))
}

// GetGpuMaxFreq returns the maximum allowed GPU frequency in Hz.
func (h *HardwareController) GetGpuMaxFreq() uint64 {
	data, err := os.ReadFile(PathGpuMaxFreq)
	if err != nil {
		return 520000000
	}
	val, err := strconv.ParseUint(strings.TrimSpace(string(data)), 10, 64)
	if err != nil {
		return 520000000
	}
	return val
}

// GetGpuCurFreq returns the current active GPU frequency in Hz.
func (h *HardwareController) GetGpuCurFreq() uint64 {
	data, err := os.ReadFile(PathGpuCurFreq)
	if err != nil {
		return 0
	}
	val, err := strconv.ParseUint(strings.TrimSpace(string(data)), 10, 64)
	if err != nil {
		return 0
	}
	return val
}

// IsBacklightClamped returns true if backlight is currently constrained by thermal throttling.
func (h *HardwareController) IsBacklightClamped() bool {
	return h.clampedBacklight
}

