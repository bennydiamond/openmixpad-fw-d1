package thermald

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"sync"
	"sync/atomic"
	"time"

	"mixpad/internal/logx"
)

// Daemon coordinates sensing, PID regulation, hardware control, heartbeat, and status persistence.
type Daemon struct {
	cfg    Config
	hw     *HardwareController
	pid    *PidGovernor
	logger *log.Logger

	mu             sync.RWMutex
	startTime      time.Time
	status         Status
	manualOverride int32 // -1 = auto/PID, 0..4 = manual tier
	lastHeartbeat  time.Time
	running        bool
	cancel         context.CancelFunc
	beats          atomic.Uint64 // heartbeats written: the counter in the alive file
}

// NewDaemon creates an initialized Thermal Watchdog daemon.
func NewDaemon(cfg Config, logger *log.Logger) *Daemon {
	if logger == nil {
		logger = logx.New("mixpad_thermald", false)
	}

	hw := NewHardwareController()
	pid := NewPidGovernor(cfg.TargetTemp, cfg.StableWindow)

	d := &Daemon{
		cfg:            cfg,
		hw:             hw,
		pid:            pid,
		logger:         logger,
		manualOverride: -1,
		startTime:      time.Now(),
	}

	d.status = Status{
		TargetTemperature: cfg.TargetTemp,
		ManualOverride:    -1,
		ThrottleLevel:     Tier0Normal,
		ThrottleTierName:  Tier0Normal.String(),
		WatchdogAlive:     true,
		SupervisorAlive:   true,
		LastAction:        "System started with baseline performance profile",
		LastActionTime:    time.Now(),
	}

	return d
}

// Start runs the thermal watchdog supervisor loop until ctx is canceled.
func (d *Daemon) Start(ctx context.Context) error {
	ctx, cancel := context.WithCancel(ctx)
	d.mu.Lock()
	d.cancel = cancel
	d.running = true
	d.mu.Unlock()

	defer func() {
		if r := recover(); r != nil {
			d.logger.Printf("[ERROR] Thermal watchdog encountered unexpected panic: %v. Restoring hardware baseline.", r)
			d.hw.RestoreBaseline()
			panic(r)
		}
	}()

	d.logger.Printf("[NOTICE] Thermal watchdog initialized (Target: %.1f°C, Poll: %v, Heartbeat: %ds, Cores: %d, MaxFreq: %dMHz)",
		d.cfg.TargetTemp, d.cfg.PollInterval, d.cfg.HeartbeatSec, d.hw.GetActiveCores(), d.hw.GetCpuMaxFreq()/1000)

	ticker := time.NewTicker(d.cfg.PollInterval)
	defer ticker.Stop()

	d.lastHeartbeat = time.Now()

	// Initial iteration
	d.tick(time.Now())

	for {
		select {
		case <-ctx.Done():
			d.Shutdown("Context canceled")
			return nil
		case now := <-ticker.C:
			d.tick(now)
		}
	}
}

func (d *Daemon) tick(now time.Time) {
	socT, gpuT, maxT, err := ReadTemperatures()
	if err != nil {
		d.logger.Printf("[WARN] Failed to read thermal zones: %v", err)
	}

	d.mu.Lock()
	defer d.mu.Unlock()

	activeTier := d.status.ThrottleLevel
	var tierChanged bool
	var pidErr, p, i, deriv, out float64

	if d.manualOverride >= 0 && d.manualOverride <= 4 {
		// Manual throttle override active
		candidateTier := ThrottleTier(d.manualOverride)
		if candidateTier != activeTier {
			activeTier = candidateTier
			tierChanged = true
		}
		pidErr, p, i, deriv, out = d.pid.CurrentMetrics()
	} else {
		// Automatic PID-governed regulation
		activeTier, tierChanged, pidErr, p, i, deriv, out = d.pid.Update(maxT, now)
		if activeTier != d.status.ThrottleLevel {
			tierChanged = true
		}
	}

	if tierChanged {
		actionDesc, err := d.hw.ApplyTier(activeTier)
		if err != nil {
			d.logger.Printf("[ERROR] Failed to apply throttle tier %v: %v", activeTier, err)
		} else {
			d.status.LastAction = actionDesc
			d.status.LastActionTime = now

			if activeTier > d.status.ThrottleLevel {
				// Escalation (reducing performance)
				d.logger.Printf("[WARN] [THROTTLE ACTION] Increasing throttle level %s -> %s (Temp: %.1f°C >= Target: %.1f°C, err: %.1f, PID: %.1f). %s",
					d.status.ThrottleLevel, activeTier, maxT, d.pid.Target(), pidErr, out, actionDesc)
			} else {
				// Recovery (restoring performance)
				d.logger.Printf("[NOTICE] [RECOVERY ACTION] Decreasing throttle level %s -> %s (Temp: %.1f°C cooled down). %s",
					d.status.ThrottleLevel, activeTier, maxT, actionDesc)
			}
		}
	}

	// Update status snapshot
	d.status.Timestamp = now
	d.status.UptimeSeconds = int64(now.Sub(d.startTime).Seconds())
	d.status.SocTemperature = socT
	d.status.GpuTemperature = gpuT
	d.status.MaxTemperature = maxT
	d.status.TargetTemperature = d.pid.Target()
	d.status.ThrottleLevel = activeTier
	d.status.ThrottleTierName = activeTier.String()
	d.status.ManualOverride = d.manualOverride
	d.status.ActiveCores = int32(d.hw.GetActiveCores())
	d.status.CpuMaxFreqKHz = d.hw.GetCpuMaxFreq()
	d.status.CpuCurFreqKHz = d.hw.GetCpuCurFreq()
	d.status.CpuGovernor = d.hw.GetCpuGovernor()
	d.status.GpuMaxFreqHz = d.hw.GetGpuMaxFreq()
	d.status.GpuCurFreqHz = d.hw.GetGpuCurFreq()
	d.status.BacklightClamped = d.hw.IsBacklightClamped()
	d.status.PidError = pidErr
	d.status.PidP = p
	d.status.PidI = i
	d.status.PidD = deriv
	d.status.PidOutput = out
	d.status.WatchdogAlive = true

	// Periodic Heartbeat to syslog every 60s
	if now.Sub(d.lastHeartbeat) >= time.Duration(d.cfg.HeartbeatSec)*time.Second {
		d.logger.Printf("[INFO] [HEARTBEAT] Temp: %.1f°C (SoC: %.1f°C, GPU: %.1f°C) | Target: %.1f°C | %s | Cores: %d | Freq: %dMHz | Gov: %s | PID err: %.1f",
			maxT, socT, gpuT, d.pid.Target(), activeTier, d.status.ActiveCores, d.status.CpuMaxFreqKHz/1000, d.status.CpuGovernor, pidErr)
		d.lastHeartbeat = now
	}

	// Write alive heartbeat file for external supervisor
	d.touchAliveFile(now)

	// Persist status JSON file for fast IPC / Web UI inspection
	d.writeStatusFile()
}

func (d *Daemon) touchAliveFile(now time.Time) {
	path := d.cfg.AliveFilePath
	if path == "" {
		return
	}
	// "COUNTER UNIXTIME". The supervisor asks only whether COUNTER is different from the last look (never "greater": a wrap
	// would not matter), so the wall clock, which time sync can step, plays no part. The time is for people.
	content := fmt.Sprintf("%d %d\n", d.beats.Add(1), now.Unix())
	_ = writeFileAtomic(path, []byte(content))
}

// writeFileAtomic writes to a temporary file and renames it over path, so a reader sees the old content or the new, never an
// empty or half-written file. os.WriteFile truncates first: the supervisor read the alive file in that window, got nothing,
// took it for a heartbeat from 1970 and killed a healthy daemon every hour or so.
func writeFileAtomic(path string, data []byte) error {
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0644); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func (d *Daemon) writeStatusFile() {
	path := d.cfg.StatusPath
	if path == "" {
		return
	}
	data, err := json.MarshalIndent(d.status, "", "  ")
	if err == nil {
		_ = writeFileAtomic(path, data)
	}
}

// Shutdown gracefully stops the daemon, logs the event, and reverts hardware to baseline.
func (d *Daemon) Shutdown(reason string) {
	d.mu.Lock()
	if !d.running {
		d.mu.Unlock()
		return
	}
	d.running = false
	d.status.WatchdogAlive = false
	d.mu.Unlock()

	_, _, maxT, _ := ReadTemperatures()
	d.logger.Printf("[NOTICE] Thermal watchdog shutting down (%s, final temp: %.1f°C, tier: %s). Reverting hardware baseline.",
		reason, maxT, d.status.ThrottleLevel)

	d.hw.RestoreBaseline()
	_ = os.Remove(d.cfg.AliveFilePath)
}

// GetStatus returns a copy of current thermal status.
func (d *Daemon) GetStatus() Status {
	d.mu.RLock()
	defer d.mu.RUnlock()
	return d.status
}

// SetTargetTemperature updates the regulation ceiling.
func (d *Daemon) SetTargetTemperature(target float64) error {
	if target < 50.0 || target > 80.0 {
		return fmt.Errorf("target temperature %.1f°C out of allowable range (50°C - 80°C)", target)
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	d.pid.SetTarget(target)
	d.status.TargetTemperature = target
	d.logger.Printf("[NOTICE] Thermal target ceiling updated to %.1f°C", target)
	return nil
}

// SetManualOverride forces a manual throttle tier (-1 to restore automatic PID).
func (d *Daemon) SetManualOverride(tier int32) error {
	if tier < -1 || tier > 4 {
		return fmt.Errorf("invalid throttle override level %d (allowable: -1 to 4)", tier)
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	d.manualOverride = tier
	d.status.ManualOverride = tier
	if tier == -1 {
		d.logger.Printf("[NOTICE] Thermal manual override cleared. Resuming automatic PID regulation.")
		d.pid.SetCurrentTier(d.status.ThrottleLevel)
	} else {
		d.logger.Printf("[WARN] Thermal manual override set to %s.", ThrottleTier(tier))
		d.pid.SetCurrentTier(ThrottleTier(tier))
	}
	return nil
}

// SetGovernor sets the active cpufreq governor (gatekeeper validation).
func (d *Daemon) SetGovernor(gov string) error {
	d.mu.Lock()
	defer d.mu.Unlock()

	switch gov {
	case "interactive", "conservative", "powersave", "ondemand", "performance":
		// If thermal throttling is active at Tier 2+, forbid setting "performance" governor
		if d.status.ThrottleLevel >= Tier2Moderate && gov == "performance" {
			return fmt.Errorf("cannot set performance governor while thermal throttle is active (%s)", d.status.ThrottleLevel)
		}
		err := d.hw.setGovernor(gov)
		if err == nil {
			d.logger.Printf("[NOTICE] CPU governor changed to %s", gov)
		}
		return err
	default:
		return fmt.Errorf("unsupported governor %q", gov)
	}
}
