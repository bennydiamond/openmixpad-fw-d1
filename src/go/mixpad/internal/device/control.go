package device

import (
	"errors"
	"fmt"
	"math"
	"net"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/configd"
	"mixpad/internal/coordinator"
	"mixpad/internal/sysreboot"
	"mixpad/internal/uid"
)

// SetDimmer controls the dimmer using high-level state, brightness, or mode parameters.
func (m *Manager) SetDimmer(ctrl DimmerControl) (map[string]any, error) {
	if m.conn == nil {
		return nil, errors.New("dbus unavailable")
	}
	obj := m.conn.Object(coordinator.BusName, coordinator.Path)

	// Mode change
	if ctrl.Mode != "" {
		call := obj.Call(coordinator.Iface+".SetMode", 0, ctrl.Mode)
		if call.Err != nil {
			return nil, call.Err
		}
	}

	// Curve change
	if ctrl.Curve != "" {
		call := obj.Call(coordinator.Iface+".SetCurve", 0, ctrl.Curve)
		if call.Err != nil {
			return nil, call.Err
		}
	}

	// Step delta
	if ctrl.Delta != nil {
		call := obj.Call(coordinator.Iface+".StepBrightness", 0, *ctrl.Delta)
		if call.Err != nil {
			return nil, call.Err
		}
		return m.GetDimmer(), nil
	}

	// State toggle
	if strings.EqualFold(ctrl.State, "TOGGLE") {
		call := obj.Call(coordinator.Iface+".Toggle", 0)
		if call.Err != nil {
			return nil, call.Err
		}
		return m.GetDimmer(), nil
	}

	// Turn OFF
	if strings.EqualFold(ctrl.State, "OFF") || (ctrl.Powered != nil && !*ctrl.Powered) {
		call := obj.Call(coordinator.Iface+".TurnOff", 0)
		if call.Err != nil {
			return nil, call.Err
		}
		return m.GetDimmer(), nil
	}

	// Turn ON / Set Brightness
	var targetPct *uint32
	if ctrl.BrightnessPct != nil {
		p := *ctrl.BrightnessPct
		if p > 100 {
			p = 100
		}
		targetPct = &p
	} else if ctrl.Brightness != nil {
		b := *ctrl.Brightness
		if b > 255 {
			b = 255
		}
		p := uint32(math.Round(float64(b) * 100.0 / 255.0))
		if p == 0 && b > 0 {
			p = 1
		}
		targetPct = &p
	}

	if targetPct != nil {
		call := obj.Call(coordinator.Iface+".SetBrightness", 0, *targetPct)
		if call.Err != nil {
			return nil, call.Err
		}
	} else if strings.EqualFold(ctrl.State, "ON") || (ctrl.Powered != nil && *ctrl.Powered) {
		call := obj.Call(coordinator.Iface+".TurnOn", 0)
		if call.Err != nil {
			return nil, call.Err
		}
	}

	return m.GetDimmer(), nil
}

// ExecuteDimmerAction executes a discrete named dimmer action.
func (m *Manager) ExecuteDimmerAction(action string, val *uint32, delta *int32, mode, curve string) (map[string]any, error) {
	if m.conn == nil {
		return nil, errors.New("dbus unavailable")
	}
	obj := m.conn.Object(coordinator.BusName, coordinator.Path)
	var call *dbus.Call

	switch strings.ToLower(action) {
	case "on", "turn_on":
		call = obj.Call(coordinator.Iface+".TurnOn", 0)
	case "off", "turn_off":
		call = obj.Call(coordinator.Iface+".TurnOff", 0)
	case "toggle":
		call = obj.Call(coordinator.Iface+".Toggle", 0)
	case "brightness", "set_brightness":
		target := uint32(0)
		if val != nil {
			target = *val
		}
		call = obj.Call(coordinator.Iface+".SetBrightness", 0, target)
	case "step", "step_brightness":
		d := int32(0)
		if delta != nil {
			d = *delta
		}
		call = obj.Call(coordinator.Iface+".StepBrightness", 0, d)
	case "mode", "set_mode":
		call = obj.Call(coordinator.Iface+".SetMode", 0, mode)
	case "curve", "set_curve":
		call = obj.Call(coordinator.Iface+".SetCurve", 0, curve)
	case "reset_chip":
		call = obj.Call(coordinator.Iface+".ResetChip", 0)
	default:
		return nil, fmt.Errorf("unknown dimmer action %q", action)
	}

	if call.Err != nil {
		return nil, call.Err
	}
	return m.GetDimmer(), nil
}

// SetDisplay controls LCD power, backlight brightness, and night mode settings.
func (m *Manager) SetDisplay(ctrl DisplayControl) (map[string]any, error) {
	if ctrl.ScreenCommand != "" {
		if err := m.SendScreenCommand(ctrl.ScreenCommand); err != nil {
			return nil, err
		}
	}

	var targetBrightness255 *uint32
	if ctrl.Brightness != nil {
		b := *ctrl.Brightness
		if b > 255 {
			b = 255
		}
		targetBrightness255 = &b
	} else if ctrl.BrightnessPct != nil {
		p := *ctrl.BrightnessPct
		if p > 100 {
			p = 100
		}
		b := uint32(math.Round(float64(p) * 255.0 / 100.0))
		targetBrightness255 = &b
	}

	if strings.EqualFold(ctrl.State, "OFF") || (ctrl.Powered != nil && !*ctrl.Powered) {
		zero := uint32(0)
		targetBrightness255 = &zero
	} else if strings.EqualFold(ctrl.State, "ON") || (ctrl.Powered != nil && *ctrl.Powered) {
		if targetBrightness255 == nil {
			defaultBr := uint32(204)
			targetBrightness255 = &defaultBr
		}
	}

	if targetBrightness255 != nil {
		valStr := strconv.Itoa(int(*targetBrightness255))
		_ = os.WriteFile(backlightDir+"/brightness", []byte(valStr+"\n"), 0644)
	}

	// Update display.json settings via configd
	if m.conn != nil {
		updates := make(map[string]string)
		if ctrl.AutoBrightness != nil {
			v := "false"
			if *ctrl.AutoBrightness {
				v = "true"
			}
			updates["auto_brightness"] = v
		}
		if ctrl.NightModeEnabled != nil {
			v := "false"
			if *ctrl.NightModeEnabled {
				v = "true"
			}
			updates["night_mode_enabled"] = v
		}
		if ctrl.NightBrightness != nil {
			updates["night_brightness"] = strconv.Itoa(*ctrl.NightBrightness)
		}
		if ctrl.NightStart != "" {
			updates["night_start"] = ctrl.NightStart
		}
		if ctrl.NightEnd != "" {
			updates["night_end"] = ctrl.NightEnd
		}
		if targetBrightness255 != nil && *targetBrightness255 > 0 {
			pct := int(math.Round(float64(*targetBrightness255) * 100.0 / 255.0))
			updates["brightness"] = strconv.Itoa(pct)
		}
		if len(updates) > 0 {
			obj := m.conn.Object(configd.BusName, configd.Path)
			var ok bool
			_ = obj.Call(configd.Iface+".Set", 0, "display", updates).Store(&ok)
		}
	}

	return m.GetDisplay(), nil
}

// SetConfigKey updates a single key in a configuration namespace.
func (m *Manager) SetConfigKey(namespace, key, value string) error {
	return m.SetConfigNamespace(namespace, map[string]string{key: value})
}

// SetConfigNamespace updates multiple keys in a namespace atomically.
func (m *Manager) SetConfigNamespace(namespace string, settings map[string]string) error {
	if m.conn == nil {
		return errors.New("dbus unavailable")
	}
	obj := m.conn.Object(configd.BusName, configd.Path)
	var ok bool
	if err := obj.Call(configd.Iface+".Set", 0, namespace, settings).Store(&ok); err != nil {
		return err
	}
	return nil
}

// ResetConfigNamespace resets a configuration namespace to factory defaults.
func (m *Manager) ResetConfigNamespace(namespace string) error {
	if m.conn == nil {
		return errors.New("dbus unavailable")
	}
	obj := m.conn.Object(configd.BusName, configd.Path)
	var ok bool
	if err := obj.Call(configd.Iface+".ResetNamespace", 0, namespace).Store(&ok); err != nil {
		return err
	}
	return nil
}

// SendScreenCommand sends a navigation command to the UI coordinator via D-Bus or socket.
func (m *Manager) SendScreenCommand(command string) error {
	cmd := strings.TrimSpace(command)
	if cmd == "" {
		return errors.New("empty command")
	}

	// 1. D-Bus: org.mixpad.UI.Navigate
	if m.conn != nil {
		obj := m.conn.Object(uid.BusName, uid.Path)
		var ok bool
		call := obj.Call(uid.Iface+".Navigate", 0, cmd)
		if call.Err == nil {
			_ = call.Store(&ok)
			return nil
		}
	}

	// 2. Unix socket fallback (uid.UnixSocket or m.o.ScreenSock)
	sockPath := uid.UnixSocket
	if m.o.ScreenSock != "" {
		sockPath = m.o.ScreenSock
	}
	conn, err := net.DialTimeout("unix", sockPath, 2*time.Second)
	if err != nil {
		// 3. Fallback to TCP :9090
		conn, err = net.DialTimeout("tcp", "127.0.0.1:9090", 2*time.Second)
		if err != nil {
			return fmt.Errorf("screen service unavailable: %w", err)
		}
	}
	defer conn.Close()

	_ = conn.SetDeadline(time.Now().Add(2 * time.Second))
	if !strings.HasSuffix(cmd, "\n") {
		cmd += "\n"
	}
	if _, err := conn.Write([]byte(cmd)); err != nil {
		return fmt.Errorf("screen socket write: %w", err)
	}
	return nil
}

// SendScreenClick sends simulated touch coordinates to the UI coordinator via D-Bus or socket.
func (m *Manager) SendScreenClick(x, y int32) error {
	// 1. D-Bus: org.mixpad.UI.Click
	if m.conn != nil {
		obj := m.conn.Object(uid.BusName, uid.Path)
		var ok bool
		call := obj.Call(uid.Iface+".Click", 0, x, y)
		if call.Err == nil {
			_ = call.Store(&ok)
			return nil
		}
	}

	// 2. Unix socket fallback / TCP :9090
	sockPath := uid.UnixSocket
	if m.o.ScreenSock != "" {
		sockPath = m.o.ScreenSock
	}
	conn, err := net.DialTimeout("unix", sockPath, 2*time.Second)
	if err != nil {
		conn, err = net.DialTimeout("tcp", "127.0.0.1:9090", 2*time.Second)
		if err != nil {
			return fmt.Errorf("screen service unavailable: %w", err)
		}
	}
	defer conn.Close()

	payload := fmt.Sprintf(`{"cmd":"click","x":%d,"y":%d}`+"\n", x, y)
	_ = conn.SetDeadline(time.Now().Add(2 * time.Second))
	if _, err := conn.Write([]byte(payload)); err != nil {
		return fmt.Errorf("screen click write: %w", err)
	}
	return nil
}

// Reboot commits daemon/filesystem state and executes a graceful system reboot.
func (m *Manager) Reboot() error {
	m.o.Log.Printf("notice: system reboot requested via API")
	sysreboot.Trigger(m.conn, m.o.Log.Printf, nil)
	return nil
}

// SetThermal configures target ceiling temperature, manual override, or governor.
func (m *Manager) SetThermal(target *float64, override *int32, gov string) (map[string]any, error) {
	if m.conn != nil {
		obj := m.conn.Object("org.mixpad.Thermal", "/org/mixpad/Thermal")
		if target != nil {
			if err := obj.Call("org.mixpad.Thermal.SetTargetTemperature", 0, *target).Err; err != nil {
				return nil, fmt.Errorf("set target temperature: %w", err)
			}
		}
		if override != nil {
			if err := obj.Call("org.mixpad.Thermal.SetThrottleOverride", 0, *override).Err; err != nil {
				return nil, fmt.Errorf("set throttle override: %w", err)
			}
		}
		if gov != "" {
			if err := obj.Call("org.mixpad.Thermal.SetGovernor", 0, gov).Err; err != nil {
				return nil, fmt.Errorf("set governor: %w", err)
			}
		}
	}
	return m.fetchThermalMap(), nil
}

// ExecuteWSCommand executes an incoming WebSocket RPC command.
func (m *Manager) ExecuteWSCommand(cmd WSCommand) (any, error) {
	switch strings.ToLower(strings.TrimSpace(cmd.Cmd)) {
	case "ping":
		return map[string]any{"pong": time.Now().UnixMilli()}, nil

	case "get_state", "state":
		return m.GetState(), nil

	case "get_sensors", "sensors":
		return m.GetSensors(), nil

	case "get_info", "info":
		return m.GetInfo(), nil

	case "dimmer":
		if cmd.Action != "" {
			return m.ExecuteDimmerAction(cmd.Action, cmd.Value, cmd.Delta, cmd.Mode, cmd.Curve)
		}
		ctrl := DimmerControl{
			State:         cmd.State,
			Powered:       cmd.Powered,
			Brightness:    cmd.Brightness,
			BrightnessPct: cmd.BrightnessPct,
			Delta:         cmd.Delta,
			Mode:          cmd.Mode,
			Curve:         cmd.Curve,
		}
		return m.SetDimmer(ctrl)

	case "display":
		ctrl := DisplayControl{
			State:            cmd.State,
			Powered:          cmd.Powered,
			Brightness:       cmd.Brightness,
			BrightnessPct:    cmd.BrightnessPct,
			AutoBrightness:   cmd.AutoBrightness,
			NightModeEnabled: cmd.NightModeEnabled,
			ScreenCommand:    cmd.Command,
		}
		return m.SetDisplay(ctrl)

	case "config.set", "set_config":
		if cmd.Namespace == "" {
			return nil, errors.New("missing namespace")
		}
		if cmd.Settings == nil {
			return nil, errors.New("missing settings")
		}
		if err := m.SetConfigNamespace(cmd.Namespace, cmd.Settings); err != nil {
			return nil, err
		}
		vals, _ := m.GetConfigNamespace(cmd.Namespace)
		return vals, nil

	case "config.reset", "reset_config":
		if cmd.Namespace == "" {
			return nil, errors.New("missing namespace")
		}
		if err := m.ResetConfigNamespace(cmd.Namespace); err != nil {
			return nil, err
		}
		vals, _ := m.GetConfigNamespace(cmd.Namespace)
		return vals, nil

	case "screen":
		if cmd.Command == "" {
			return nil, errors.New("missing command")
		}
		if strings.EqualFold(cmd.Command, "click") {
			x := int32(0)
			y := int32(0)
			if cmd.X != nil {
				x = *cmd.X
			}
			if cmd.Y != nil {
				y = *cmd.Y
			}
			if err := m.SendScreenClick(x, y); err != nil {
				return nil, err
			}
			return map[string]any{"ok": true, "command": "click", "x": x, "y": y}, nil
		}
		if err := m.SendScreenCommand(cmd.Command); err != nil {
			return nil, err
		}
		return map[string]any{"ok": true, "command": cmd.Command}, nil

	case "reboot", "system.reboot":
		if err := m.Reboot(); err != nil {
			return nil, err
		}
		return map[string]any{"ok": true, "rebooting": true, "committed": true}, nil

	default:
		return nil, fmt.Errorf("unknown command %q", cmd.Cmd)
	}
}
