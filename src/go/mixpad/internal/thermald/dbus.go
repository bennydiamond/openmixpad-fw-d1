package thermald

import (
	"fmt"

	"github.com/godbus/dbus/v5"
)

const (
	DbusInterface = "org.mixpad.Thermal"
	DbusPath      = "/org/mixpad/Thermal"
)

// DbusServer exports thermal management over system D-Bus.
type DbusServer struct {
	daemon *Daemon
	conn   *dbus.Conn
}

// RegisterDbus exports the thermal service on D-Bus.
func RegisterDbus(conn *dbus.Conn, d *Daemon) (*DbusServer, error) {
	srv := &DbusServer{
		daemon: d,
		conn:   conn,
	}

	reply, err := conn.RequestName(DbusInterface, dbus.NameFlagDoNotQueue)
	if err != nil {
		return nil, fmt.Errorf("request dbus name %s: %w", DbusInterface, err)
	}
	if reply != dbus.RequestNameReplyPrimaryOwner {
		return nil, fmt.Errorf("dbus name %s already owned", DbusInterface)
	}

	if err := conn.Export(srv, DbusPath, DbusInterface); err != nil {
		return nil, fmt.Errorf("export dbus interface: %w", err)
	}

	return srv, nil
}

// GetStatus returns the complete state snapshot as a variant map.
func (s *DbusServer) GetStatus() (map[string]dbus.Variant, *dbus.Error) {
	st := s.daemon.GetStatus()
	res := map[string]dbus.Variant{
		"temperature":        dbus.MakeVariant(st.MaxTemperature),
		"soc_temperature":    dbus.MakeVariant(st.SocTemperature),
		"gpu_temperature":    dbus.MakeVariant(st.GpuTemperature),
		"target_temperature": dbus.MakeVariant(st.TargetTemperature),
		"throttle_level":     dbus.MakeVariant(int32(st.ThrottleLevel)),
		"throttle_tier_name": dbus.MakeVariant(st.ThrottleTierName),
		"manual_override":    dbus.MakeVariant(st.ManualOverride),
		"active_cores":       dbus.MakeVariant(st.ActiveCores),
		"cpu_max_freq_khz":   dbus.MakeVariant(st.CpuMaxFreqKHz),
		"cpu_cur_freq_khz":   dbus.MakeVariant(st.CpuCurFreqKHz),
		"cpu_governor":       dbus.MakeVariant(st.CpuGovernor),
		"gpu_max_freq_hz":    dbus.MakeVariant(st.GpuMaxFreqHz),
		"gpu_cur_freq_hz":    dbus.MakeVariant(st.GpuCurFreqHz),
		"backlight_clamped":  dbus.MakeVariant(st.BacklightClamped),
		"pid_error":          dbus.MakeVariant(st.PidError),
		"pid_p":              dbus.MakeVariant(st.PidP),
		"pid_i":              dbus.MakeVariant(st.PidI),
		"pid_d":              dbus.MakeVariant(st.PidD),
		"pid_output":         dbus.MakeVariant(st.PidOutput),
		"last_action":        dbus.MakeVariant(st.LastAction),
		"uptime_seconds":     dbus.MakeVariant(st.UptimeSeconds),
		"watchdog_alive":     dbus.MakeVariant(st.WatchdogAlive),
		"supervisor_alive":   dbus.MakeVariant(st.SupervisorAlive),
		"failsafe_active":    dbus.MakeVariant(st.FailsafeActive),
	}
	return res, nil
}

// SetTargetTemperature sets the target ceiling temperature in Celsius.
func (s *DbusServer) SetTargetTemperature(target float64) *dbus.Error {
	if err := s.daemon.SetTargetTemperature(target); err != nil {
		return dbus.MakeFailedError(err)
	}
	return nil
}

// SetGovernor sets the active cpufreq governor (acting as performance gatekeeper).
func (s *DbusServer) SetGovernor(gov string) *dbus.Error {
	if err := s.daemon.SetGovernor(gov); err != nil {
		return dbus.MakeFailedError(err)
	}
	return nil
}

// SetThrottleOverride sets manual throttling tier (-1 for automatic PID).
func (s *DbusServer) SetThrottleOverride(level int32) *dbus.Error {
	if err := s.daemon.SetManualOverride(level); err != nil {
		return dbus.MakeFailedError(err)
	}
	return nil
}

