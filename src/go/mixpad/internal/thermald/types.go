package thermald

import "time"

// ThrottleTier represents the discrete thermal throttling state.
type ThrottleTier int

const (
	Tier0Normal   ThrottleTier = 0 // Full performance: 4 cores, 1.512 GHz, interactive
	Tier1Mild     ThrottleTier = 1 // Mild throttle: 4 cores, 1.200 GHz, interactive
	Tier2Moderate ThrottleTier = 2 // Moderate throttle: 3 cores, 1.008 GHz, interactive/conservative
	Tier3Heavy    ThrottleTier = 3 // Heavy throttle: 2 cores, 816 MHz, conservative, GPU 200MHz, backlight clamp
	Tier4Critical ThrottleTier = 4 // Emergency throttle: 2 cores, 408 MHz, powersave, GPU 200MHz, backlight clamp 100
)

func (t ThrottleTier) String() string {
	switch t {
	case Tier0Normal:
		return "Tier 0 (Normal)"
	case Tier1Mild:
		return "Tier 1 (Mild)"
	case Tier2Moderate:
		return "Tier 2 (Moderate)"
	case Tier3Heavy:
		return "Tier 3 (Heavy)"
	case Tier4Critical:
		return "Tier 4 (Critical)"
	default:
		return "Unknown"
	}
}

// Status represents the full snapshot of thermal watchdog state.
type Status struct {
	Timestamp         time.Time    `json:"timestamp"`
	UptimeSeconds     int64        `json:"uptime_seconds"`
	SocTemperature    float64      `json:"soc_temperature"`
	GpuTemperature    float64      `json:"gpu_temperature"`
	MaxTemperature    float64      `json:"max_temperature"`
	TargetTemperature float64      `json:"target_temperature"`
	ThrottleLevel     ThrottleTier `json:"throttle_level"`
	ThrottleTierName  string       `json:"throttle_tier_name"`
	ManualOverride    int32        `json:"manual_override"` // -1 for auto/PID
	ActiveCores       int32        `json:"active_cores"`
	CpuMaxFreqKHz     uint32       `json:"cpu_max_freq_khz"`
	CpuCurFreqKHz     uint32       `json:"cpu_cur_freq_khz"`
	CpuGovernor       string       `json:"cpu_governor"`
	GpuMaxFreqHz      uint64       `json:"gpu_max_freq_hz"`
	GpuCurFreqHz      uint64       `json:"gpu_cur_freq_hz"`
	BacklightClamped  bool         `json:"backlight_clamped"`
	PidError          float64      `json:"pid_error"`
	PidP              float64      `json:"pid_p"`
	PidI              float64      `json:"pid_i"`
	PidD              float64      `json:"pid_d"`
	PidOutput         float64      `json:"pid_output"`
	LastAction        string       `json:"last_action"`
	LastActionTime    time.Time    `json:"last_action_time"`
	WatchdogAlive     bool         `json:"watchdog_alive"`
	SupervisorAlive   bool         `json:"supervisor_alive"`
	FailsafeActive    bool         `json:"failsafe_active"`
}

// Config represents runtime thermal watchdog configuration.
type Config struct {
	TargetTemp    float64       // Target temperature ceiling (default 65.0°C)
	PollInterval  time.Duration // Polling resolution (default 1s)
	HeartbeatSec  int           // Syslog heartbeat interval (default 60s)
	StableWindow  time.Duration // Time below tier threshold before down-throttling (default 10s)
	AliveFilePath string        // Path to heartbeat file for supervisor
	StatusPath    string        // Path to JSON status file for webd/supervisor
}

// DefaultConfig returns safe production defaults for RK3308 / MixPad D1.
func DefaultConfig() Config {
	return Config{
		TargetTemp:    65.0,
		PollInterval:  1 * time.Second,
		HeartbeatSec:  60,
		StableWindow:  10 * time.Second,
		AliveFilePath: "/var/run/thermal_watchdog.alive",
		StatusPath:    "/var/run/thermal_watchdog.status",
	}
}

