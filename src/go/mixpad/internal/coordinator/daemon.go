package coordinator

import (
	"context"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/persistconf"
	"mixpad/internal/pl7211"
)

const (
	dimmerName          = "org.mixpad.Dimmer"
	dimmerPath          = dbus.ObjectPath("/org/mixpad/Dimmer")
	dimmerIface         = "org.mixpad.Dimmer"
	buttonName          = "org.mixpad.Button"
	maxHoldDuration     = 30 * time.Second
	holdAtMinOffDelayMs = uint32(1500)
	holdAtMinOffDelay   = 1500 * time.Millisecond
	holdFromOffPauseMs  = uint32(500)
	holdFromOffPause    = 500 * time.Millisecond
)

// OpError carries a typed org.mixpad.Error.<Kind> D-Bus error.
type OpError struct {
	Kind string
	Msg  string
}

func (e *OpError) Error() string { return e.Kind + ": " + e.Msg }

func busyErr(msg string) error {
	return &OpError{Kind: "Busy", Msg: msg}
}

type Daemon struct {
	confPath string
	logger   *log.Logger
	onChange func()

	mu                 sync.RWMutex
	opsMu              sync.Mutex
	conn               *dbus.Conn
	props              map[string]dbus.Variant
	listen             bool
	holdRamp           bool
	rampDir            string
	holding            bool
	holdUntil          time.Time
	atMinSince         time.Time
	atMinDurationMs    uint32
	energizeSince      time.Time
	energizeDurationMs uint32
	dimmerUp           bool
	buttonUp           bool
	synced             bool
}

func New(confPath string, logger *log.Logger, onChange func()) *Daemon {
	if logger == nil {
		logger = log.New(os.Stderr, "mixpad_dimmer_coordinator: ", log.LstdFlags)
	}
	if onChange == nil {
		onChange = func() {}
	}
	d := &Daemon{
		confPath: confPath,
		logger:   logger,
		onChange: onChange,
		props:    defaultDimmerProperties(),
		listen:   true,
		holdRamp: true,
		rampDir:  "up",
	}
	d.loadConfig()
	return d
}

func defaultDimmerProperties() map[string]dbus.Variant {
	return map[string]dbus.Variant{
		"Mode":                dbus.MakeVariant("switch"),
		"State":               dbus.MakeVariant(false),
		"Brightness":          dbus.MakeVariant(uint32(100)),
		"MinBrightnessStep":   dbus.MakeVariant(uint32(150)),
		"MaxBrightnessStep":   dbus.MakeVariant(uint32(1024)),
		"Curve":               dbus.MakeVariant(pl7211.CurveNames[pl7211.DefaultCurve]),
		"FadeOnMs":            dbus.MakeVariant(uint32(200)),
		"FadeOutMs":           dbus.MakeVariant(uint32(200)),
		"FadeMs":              dbus.MakeVariant(uint32(200)),
		"PowerOnBehavior":     dbus.MakeVariant("restore"),
		"DefaultOnBrightness": dbus.MakeVariant(uint32(0)),
		"DefaultOnEnabled":    dbus.MakeVariant(false),
		"MinOnBrightness":     dbus.MakeVariant(uint32(10)),
		"RawConductionStep":   dbus.MakeVariant(uint32(0)),
		"RelayClosed":         dbus.MakeVariant(false),
		"DspRunning":          dbus.MakeVariant(false),
		"DspVersion":          dbus.MakeVariant(""),
		"VoltageRms":          dbus.MakeVariant(float64(0)),
		"PowerWatts":          dbus.MakeVariant(float64(0)),
		"AlarmRaw":            dbus.MakeVariant(uint32(0)),
		"AlarmStatus":         dbus.MakeVariant("unknown"),
	}
}

func (d *Daemon) Snapshot() map[string]dbus.Variant {
	d.mu.RLock()
	defer d.mu.RUnlock()
	m := make(map[string]dbus.Variant, len(d.props)+5)
	for k, v := range d.props {
		m[k] = v
	}
	m["ListenButton"] = dbus.MakeVariant(d.listen)
	m["HoldRampEnabled"] = dbus.MakeVariant(d.holdRamp)
	m["RampDirection"] = dbus.MakeVariant(d.rampDir)
	m["DimmerAvailable"] = dbus.MakeVariant(d.dimmerUp)
	m["ButtonAvailable"] = dbus.MakeVariant(d.buttonUp)
	m["OutputSynchronized"] = dbus.MakeVariant(d.outputSynchronizedLocked())
	return m
}

func (d *Daemon) outputSynchronizedLocked() bool {
	if !d.dimmerUp || !d.synced {
		return false
	}
	state := variantBool(d.props["State"])
	relay := variantBool(d.props["RelayClosed"])
	running := variantBool(d.props["DspRunning"])
	rawStep := variantU32(d.props["RawConductionStep"])
	if state != relay || !running {
		return false
	}
	expected := uint32(0)
	if state {
		mode, _ := d.props["Mode"].Value().(string)
		switch mode {
		case "switch":
			expected = 1024
		case "dimmer":
			curve, _ := d.props["Curve"].Value().(string)
			id, ok := pl7211.CurveID(curve)
			min, max := variantU32(d.props["MinBrightnessStep"]), variantU32(d.props["MaxBrightnessStep"])
			if !ok || min > max {
				return false
			}
			expected = uint32(pl7211.MapCurve(id, int(variantU32(d.props["Brightness"])), uint16(min), uint16(max)))
		default:
			return false
		}
	}
	return rawStep == expected
}

func variantBool(v dbus.Variant) bool {
	b, _ := v.Value().(bool)
	return b
}

func variantU32(v dbus.Variant) uint32 {
	switch n := v.Value().(type) {
	case uint32:
		return n
	case uint16:
		return uint32(n)
	case uint8:
		return uint32(n)
	default:
		return 0
	}
}

func (d *Daemon) setConnection(c *dbus.Conn) {
	d.mu.Lock()
	d.conn = c
	d.mu.Unlock()
}

func (d *Daemon) connection() *dbus.Conn {
	d.mu.RLock()
	defer d.mu.RUnlock()
	return d.conn
}

func (d *Daemon) isButtonHolding() bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	if !d.holding {
		return false
	}
	if !d.listen || !d.dimmerUp || (!d.holdUntil.IsZero() && time.Now().After(d.holdUntil)) {
		d.clearHoldLocked()
		return false
	}
	return true
}

func (d *Daemon) clearHoldLocked() {
	d.holding = false
	d.holdUntil = time.Time{}
	d.atMinSince = time.Time{}
	d.atMinDurationMs = 0
	d.energizeSince = time.Time{}
	d.energizeDurationMs = 0
}

func (d *Daemon) setAvailability(name string, available bool) {
	d.mu.Lock()
	switch name {
	case dimmerName:
		if d.dimmerUp != available {
			d.dimmerUp = available
		}
		if !available {
			d.synced = false
			d.clearHoldLocked()
		}
	case buttonName:
		d.buttonUp = available
		if !available {
			d.clearHoldLocked()
		}
	}
	d.mu.Unlock()
	d.onChange()
}

func (d *Daemon) setProperties(props map[string]dbus.Variant) {
	d.mu.Lock()
	changed := false
	for k, v := range props {
		if k != "ListenButton" && k != "RampDirection" {
			old, exists := d.props[k]
			if !exists || old.Value() != v.Value() {
				d.props[k] = v
				changed = true
			}
		}
	}
	d.synced = true
	d.mu.Unlock()
	if changed {
		d.onChange()
	}
}

func (d *Daemon) GetDimmerState(ctx context.Context, c *dbus.Conn) error {
	var props map[string]dbus.Variant
	if err := c.Object(dimmerName, dimmerPath).
		CallWithContext(ctx, "org.freedesktop.DBus.Properties.GetAll", 0, dimmerIface).
		Store(&props); err != nil {
		return fmt.Errorf("read dimmer state: %w", err)
	}
	d.setProperties(props)
	return nil
}

func (d *Daemon) callDimmer(ctx context.Context, c *dbus.Conn, method string, args ...any) *dbus.Call {
	return c.Object(dimmerName, dimmerPath).CallWithContext(ctx, dimmerIface+"."+method, 0, args...)
}

func (d *Daemon) invoke(method string, args ...any) (*dbus.Call, error) {
	if d.isButtonHolding() {
		return nil, busyErr("physical button hold in progress")
	}
	d.opsMu.Lock()
	defer d.opsMu.Unlock()
	if d.isButtonHolding() {
		return nil, busyErr("physical button hold in progress")
	}
	c := d.connection()
	if c == nil {
		return nil, fmt.Errorf("D-Bus connection unavailable")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	call := d.callDimmer(ctx, c, method, args...)
	if call.Err != nil {
		return call, fmt.Errorf("%s: %w", method, call.Err)
	}
	if method != "SetBrightness" && method != "TurnOn" && method != "TurnOff" && method != "Toggle" {
		if err := d.GetDimmerState(ctx, c); err != nil {
			d.logger.Printf("warning: command %s succeeded but status refresh failed: %v", method, err)
		}
	}
	return call, nil
}

func (d *Daemon) Configure(settings map[string]dbus.Variant) error {
	if d.isButtonHolding() {
		return busyErr("physical button hold in progress")
	}
	d.opsMu.Lock()
	defer d.opsMu.Unlock()
	if d.isButtonHolding() {
		return busyErr("physical button hold in progress")
	}

	apply := make(map[string]dbus.Variant, len(settings))
	var updateListen bool
	var listenEnabled bool
	var updateHoldRamp bool
	var holdRampEnabled bool
	for k, v := range settings {
		if k == "ListenButton" {
			var ok bool
			listenEnabled, ok = v.Value().(bool)
			if !ok {
				return &OpError{Kind: "InvalidArgument", Msg: "ListenButton must be boolean"}
			}
			updateListen = true
			continue
		}
		if k == "HoldRampEnabled" {
			var ok bool
			holdRampEnabled, ok = v.Value().(bool)
			if !ok {
				return &OpError{Kind: "InvalidArgument", Msg: "HoldRampEnabled must be boolean"}
			}
			updateHoldRamp = true
			continue
		}
		apply[k] = v
	}
	var conn *dbus.Conn
	if len(apply) > 0 {
		conn = d.connection()
		if conn == nil {
			return fmt.Errorf("D-Bus connection unavailable")
		}
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		call := d.callDimmer(ctx, conn, "Configure", apply)
		cancel()
		if call.Err != nil {
			return fmt.Errorf("configure dimmer: %w", call.Err)
		}
	}

	if updateListen || updateHoldRamp {
		d.mu.RLock()
		targetListen := d.listen
		if updateListen {
			targetListen = listenEnabled
		}
		targetHoldRamp := d.holdRamp
		if updateHoldRamp {
			targetHoldRamp = holdRampEnabled
		}
		d.mu.RUnlock()

		if err := d.saveConfig(targetListen, targetHoldRamp); err != nil {
			return fmt.Errorf("save coordinator config: %w", err)
		}
		d.mu.Lock()
		d.listen = targetListen
		d.holdRamp = targetHoldRamp
		if !targetListen || !targetHoldRamp {
			d.clearHoldLocked()
		}
		d.mu.Unlock()
		d.onChange()
	}
	if len(apply) > 0 {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		err := d.GetDimmerState(ctx, conn)
		cancel()
		if err != nil {
			d.logger.Printf("warning: dimmer configured but status refresh failed: %v", err)
		}
	}
	return nil
}

func (d *Daemon) HandleButtonAction(c *dbus.Conn, gesture string, durationMs uint32) {
	if gesture == "release" {
		d.mu.Lock()
		d.clearHoldLocked()
		d.mu.Unlock()
		return
	}

	d.opsMu.Lock()
	defer d.opsMu.Unlock()

	d.mu.Lock()
	if !d.listen || !d.dimmerUp || !d.synced {
		if gesture == "hold_release" {
			d.clearHoldLocked()
		}
		d.mu.Unlock()
		return
	}
	on := variantBool(d.props["State"])
	brightness := variantU32(d.props["Brightness"])
	direction := d.rampDir
	mode, _ := d.props["Mode"].Value().(string)
	isSwitch := mode == "switch"

	var method string
	var args []any
	switch gesture {
	case "single_click":
		d.clearHoldLocked()
		method = "Toggle"
	case "double_click":
		d.clearHoldLocked()
		method, args = "SetBrightness", []any{uint32(100)}
	case "hold_start":
		if !d.holdRamp || isSwitch {
			d.mu.Unlock()
			return
		}
		d.holding = true
		d.holdUntil = time.Now().Add(maxHoldDuration)
		d.atMinSince = time.Time{}
		d.atMinDurationMs = 0
		if !on {
			// Holding from OFF overrides the previous brightness: immediately turn ON at 1%
			// and pause for 500ms at 1% to let the bulb energize before ramping up.
			direction = "up"
			d.rampDir = direction
			d.energizeSince = time.Now()
			d.energizeDurationMs = durationMs
			if d.energizeDurationMs == 0 {
				d.energizeDurationMs = 400
			}
			method, args = "SetBrightness", []any{uint32(1)}
			if c == nil {
				d.props["State"] = dbus.MakeVariant(true)
				d.props["Brightness"] = dbus.MakeVariant(uint32(1))
				d.mu.Unlock()
				d.onChange()
				return
			}
			break
		}
		d.energizeSince = time.Time{}
		d.energizeDurationMs = 0
		if brightness <= 10 {
			direction = "up"
		} else if brightness >= 90 {
			direction = "down"
		}
		d.rampDir = direction
		d.mu.Unlock()
		d.onChange()
		return
	case "hold_tick":
		if !d.holdRamp || isSwitch {
			d.mu.Unlock()
			return
		}
		d.holding = true
		d.holdUntil = time.Now().Add(maxHoldDuration)
		if direction == "down" {
			if !on {
				d.mu.Unlock()
				return
			}
			if brightness <= 1 {
				if d.atMinSince.IsZero() && d.atMinDurationMs == 0 {
					d.atMinSince = time.Now()
					d.atMinDurationMs = durationMs
					d.mu.Unlock()
					return
				}
				elapsedByDuration := durationMs > 0 && d.atMinDurationMs > 0 &&
					durationMs >= d.atMinDurationMs &&
					durationMs-d.atMinDurationMs >= holdAtMinOffDelayMs
				elapsedByClock := !d.atMinSince.IsZero() && time.Since(d.atMinSince) >= holdAtMinOffDelay
				if !elapsedByDuration && !elapsedByClock {
					d.mu.Unlock()
					return
				}
				d.atMinSince = time.Time{}
				d.atMinDurationMs = 0
				method = "TurnOff"
				if c == nil {
					d.props["State"] = dbus.MakeVariant(false)
					d.mu.Unlock()
					d.onChange()
					return
				}
				break
			}
			method, args = "StepBrightness", []any{int32(-5)}
		} else {
			d.atMinSince = time.Time{}
			d.atMinDurationMs = 0
			if !d.energizeSince.IsZero() || d.energizeDurationMs > 0 {
				elapsedByDuration := durationMs > 0 && d.energizeDurationMs > 0 &&
					durationMs >= d.energizeDurationMs &&
					durationMs-d.energizeDurationMs >= holdFromOffPauseMs
				elapsedByClock := !d.energizeSince.IsZero() && time.Since(d.energizeSince) >= holdFromOffPause
				if !elapsedByDuration && !elapsedByClock {
					d.mu.Unlock()
					return
				}
				d.energizeSince = time.Time{}
				d.energizeDurationMs = 0
			}
			if c == nil {
				nb := brightness + 5
				if nb > 100 {
					nb = 100
				}
				d.props["State"] = dbus.MakeVariant(true)
				d.props["Brightness"] = dbus.MakeVariant(nb)
				d.mu.Unlock()
				d.onChange()
				return
			}
			method, args = "StepBrightness", []any{int32(5)}
		}
	case "hold_release":
		d.clearHoldLocked()
		if !d.holdRamp || isSwitch {
			d.mu.Unlock()
			return
		}
		if !on || brightness <= 10 {
			direction = "up"
		} else if brightness >= 90 {
			direction = "down"
		} else if direction == "up" {
			direction = "down"
		} else {
			direction = "up"
		}
		d.rampDir = direction
		d.mu.Unlock()
		d.onChange()
		return
	default:
		d.mu.Unlock()
		return
	}
	d.mu.Unlock()

	if c == nil {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	call := d.callDimmer(ctx, c, method, args...)
	cancel()
	if call.Err != nil {
		d.logger.Printf("button action %s: %v", gesture, call.Err)
		return
	}
	if gesture == "hold_tick" && method == "StepBrightness" && direction == "down" {
		var updated uint32
		if err := call.Store(&updated); err == nil && updated <= 1 {
			d.mu.Lock()
			if d.atMinSince.IsZero() && d.atMinDurationMs == 0 {
				d.atMinSince = time.Now()
				d.atMinDurationMs = durationMs
			}
			d.mu.Unlock()
		}
	}
	ctx, cancel = context.WithTimeout(context.Background(), 5*time.Second)
	if err := d.GetDimmerState(ctx, c); err != nil {
		d.logger.Printf("button action %s succeeded but status refresh failed: %v", gesture, err)
	}
	cancel()
}

func (d *Daemon) loadConfig() {
	if d.confPath == "" {
		return
	}
	m, err := persistconf.Load(d.confPath, "mixpad_configd", "coordinator")
	if err != nil {
		d.logger.Printf("load coordinator config %s: %v", d.confPath, err)
		return
	}
	hasKeys := false
	if value, ok := m["listen_button"]; ok {
		d.listen = value != "false" && value != "0"
		hasKeys = true
	}
	if value, ok := m["hold_ramp_enabled"]; ok {
		d.holdRamp = value != "false" && value != "0"
		hasKeys = true
	}
	if hasKeys {
		return
	}
	legacyPath := filepath.Join(filepath.Dir(d.confPath), "dimmer.json")
	legacy, err := persistconf.Load(legacyPath, "mixpad_configd", "dimmer")
	if err != nil {
		d.logger.Printf("load legacy button policy %s: %v", legacyPath, err)
		return
	}
	if value, ok := legacy["listen_button"]; ok {
		d.listen = value != "false" && value != "0"
		if err := d.saveConfig(d.listen, d.holdRamp); err != nil {
			d.logger.Printf("migrate button policy to %s: %v", d.confPath, err)
		}
	}
}

func (d *Daemon) saveConfig(listenEnabled, holdRampEnabled bool) error {
	if d.confPath == "" {
		return nil
	}
	_, err := persistconf.Save(d.confPath, "mixpad_configd", "coordinator", []string{"listen_button", "hold_ramp_enabled"}, map[string]string{
		"listen_button":     strconv.FormatBool(listenEnabled),
		"hold_ramp_enabled": strconv.FormatBool(holdRampEnabled),
	})
	return err
}

// ApplyNamespace applies configuration pushed or pulled from org.mixpad.Config.
func (d *Daemon) ApplyNamespace(m map[string]string, fromSync bool) {
	d.mu.Lock()
	changed := false
	if v, ok := m["listen_button"]; ok {
		enabled := v != "false" && v != "0"
		if d.listen != enabled {
			d.listen = enabled
			changed = true
			if !enabled {
				d.clearHoldLocked()
			}
		}
	}
	if v, ok := m["hold_ramp_enabled"]; ok {
		enabled := v != "false" && v != "0"
		if d.holdRamp != enabled {
			d.holdRamp = enabled
			changed = true
			if !enabled {
				d.clearHoldLocked()
			}
		}
	}
	d.mu.Unlock()
	if changed {
		d.onChange()
	}
}

func (d *Daemon) disconnected(conn *dbus.Conn) {
	d.mu.Lock()
	if d.conn != conn {
		d.mu.Unlock()
		return
	}
	d.conn = nil
	d.dimmerUp = false
	d.buttonUp = false
	d.synced = false
	d.clearHoldLocked()
	d.mu.Unlock()
	d.onChange()
}
