package configd

import (
	"encoding/binary"
	"fmt"
	"log"
	"os"
	"strings"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/busutil"
	"mixpad/internal/inputdev"
)

const (
	BusName = "org.mixpad.Config"
	Path    = dbus.ObjectPath("/org/mixpad/Config")
	Iface   = "org.mixpad.Config"
)

// API exposes org.mixpad.Config methods on D-Bus.
type API struct {
	d   *Daemon
	svc *busutil.Service
}

func toDBus(err error) *dbus.Error {
	if err == nil {
		return nil
	}
	if oe, ok := err.(*OpError); ok {
		return busutil.Err(oe.Kind, "%s", oe.Msg)
	}
	return busutil.Err("Persistence", "%v", err)
}

func (a *API) GetNamespace(ns string) (map[string]string, *dbus.Error) {
	m, err := a.d.GetNamespace(ns)
	return m, toDBus(err)
}

func (a *API) GetAllNamespaces() (map[string]map[string]string, *dbus.Error) {
	return a.d.GetAllNamespaces(), nil
}

func (a *API) Set(ns string, values map[string]string) (bool, *dbus.Error) {
	if err := a.d.Set(ns, values); err != nil {
		return false, toDBus(err)
	}
	return true, nil
}

func (a *API) ResetNamespace(ns string) (bool, *dbus.Error) {
	if err := a.d.ResetNamespace(ns); err != nil {
		return false, toDBus(err)
	}
	return true, nil
}

func (a *API) EmitState() (bool, *dbus.Error) {
	a.svc.EmitFull()
	for _, ns := range NamespaceOrder {
		if m, err := a.d.GetNamespace(ns); err == nil {
			a.svc.EmitSignal("NamespaceChanged", ns, m)
		}
	}
	return true, nil
}

// Flush immediately persists any debounced namespace writes to disk.
func (a *API) Flush() (bool, *dbus.Error) {
	a.d.Flush()
	return true, nil
}

// WakeDisplay temporarily wakes the LCD backlight out of Night Mode dimming or manual sleep.
func (a *API) WakeDisplay() (bool, *dbus.Error) {
	_, pct := a.d.WakeDisplay("dbus")
	return pct > 0, nil
}

// SleepDisplay turns the LCD backlight off until WakeDisplay is called.
func (a *API) SleepDisplay() (bool, *dbus.Error) {
	a.d.SleepDisplay()
	return true, nil
}

// GetDisplayPowerState returns (asleep, brightnessPct, nightActive).
func (a *API) GetDisplayPowerState() (bool, uint32, bool, *dbus.Error) {
	asleep, pct, nightActive := a.d.GetDisplayPowerState()
	return asleep, pct, nightActive, nil
}

// ReapplyDisplay rewrites the backlight to the level the display state calls for and returns (asleep, brightnessPct,
// nightActive). mixpad_uid calls it when a UI connects, so a backlight changed by something else is put right.
func (a *API) ReapplyDisplay() (bool, uint32, bool, *dbus.Error) {
	asleep, pct, nightActive := a.d.ReapplyDisplayBacklight()
	return asleep, pct, nightActive, nil
}

// DisplayBusHook wires Daemon display sleep/wake transitions to DisplayPowerChanged signals.
func DisplayBusHook(get func() *busutil.Service) func(asleep bool, brightnessPct uint32, nightActive bool) {
	return func(asleep bool, brightnessPct uint32, nightActive bool) {
		if s := get(); s != nil {
			s.EmitSignal("DisplayPowerChanged", asleep, brightnessPct, nightActive)
		}
	}
}

// Snapshot returns D-Bus properties for org.mixpad.Config.
func (d *Daemon) Snapshot() map[string]dbus.Variant {
	return map[string]dbus.Variant{
		"Namespaces": dbus.MakeVariant(strings.Join(NamespaceOrder, ",")),
	}
}

// BusHooks wires Service notifications to Daemon callbacks.
func BusHooks(get func() *busutil.Service) (onChange func(), onNamespaceChanged func(string, map[string]string)) {
	return func() {
			if s := get(); s != nil {
				s.Notify()
			}
		}, func(ns string, values map[string]string) {
			if s := get(); s != nil {
				s.EmitSignal("NamespaceChanged", ns, values)
			}
		}
}

// NewService creates the D-Bus service for mixpad_configd and subscribes to
// PropertiesChanged from dimmerd, coordinator, and buttond so live changes
// are automatically persisted.
func NewService(d *Daemon, bus string, logger *log.Logger) *busutil.Service {
	svc := &busutil.Service{
		Bus:      bus,
		Name:     BusName,
		Path:     Path,
		Iface:    Iface,
		XML:      introspectXML,
		Log:      logger,
		Snapshot: d.Snapshot,
	}
	svc.Methods = &API{d: d, svc: svc}
	svc.OnReady = d.OnReady
	return svc
}

func (d *Daemon) OnReady(conn *dbus.Conn) error {
	rules := [][]dbus.MatchOption{
		{dbus.WithMatchPathNamespace(dbus.ObjectPath("/org/mixpad")), dbus.WithMatchInterface("org.freedesktop.DBus.Properties"), dbus.WithMatchMember("PropertiesChanged")},
		{dbus.WithMatchSender("org.mixpad.Button"), dbus.WithMatchInterface("org.mixpad.Button"), dbus.WithMatchMember("Action")},
	}
	for _, r := range rules {
		if err := conn.AddMatchSignal(r...); err != nil {
			return fmt.Errorf("subscribe to signals: %w", err)
		}
	}

	sigCh := make(chan *dbus.Signal, 64)
	conn.Signal(sigCh)
	go func() {
		for {
			select {
			case <-conn.Context().Done():
				conn.RemoveSignal(sigCh)
				return
			case sig := <-sigCh:
				if sig == nil {
					continue
				}
				if sig.Name == "org.mixpad.Button.Action" {
					d.ButtonPressed()
					continue
				}
				d.handleBusSignal(sig)
			}
		}
	}()

	if d.o.ApplySystem {
		go d.runDisplayScheduler(conn.Context().Done())
		go d.runTouchWakeMonitor(conn.Context().Done(), inputdev.Touch())
	}
	return nil
}

func (d *Daemon) runDisplayScheduler(done <-chan struct{}) {
	ticker := time.NewTicker(500 * time.Millisecond)
	defer ticker.Stop()
	for {
		select {
		case <-done:
			return
		case <-ticker.C:
			d.SyncDisplayBacklight()
		}
	}
}

func (d *Daemon) runTouchWakeMonitor(done <-chan struct{}, devPath string) {
	f, err := os.Open(devPath)
	if err != nil {
		return
	}
	go func() {
		<-done
		_ = f.Close()
	}()

	const (
		evKey            = 0x01
		evAbs            = 0x03
		btnTouch         = 0x14a
		absMtTrackingID  = 0x39
		inputEventSize64 = 24
	)
	var buf [inputEventSize64]byte
	lastWake := time.Time{}
	lastActivity := time.Time{}

	for {
		n, err := f.Read(buf[:])
		if err != nil || n < inputEventSize64 {
			return
		}
		evType := binary.LittleEndian.Uint16(buf[16:18])
		evCode := binary.LittleEndian.Uint16(buf[18:20])
		evVal := int32(binary.LittleEndian.Uint32(buf[20:24]))

		isTouchDown := (evType == evKey && evCode == btnTouch && evVal == 1) ||
			(evType == evAbs && evCode == absMtTrackingID && evVal >= 0)
		isTouchUp := (evType == evKey && evCode == btnTouch && evVal == 0) ||
			(evType == evAbs && evCode == absMtTrackingID && evVal == -1)
		isTouchMove := evType == evAbs

		if isTouchDown {
			now := time.Now()
			if now.Sub(lastWake) < 100*time.Millisecond {
				continue
			}
			lastWake = now
			lastActivity = now
			d.WakeDisplay("touch")
			continue
		}
		if isTouchUp {
			lastActivity = time.Now()
			d.TouchDisplayActivity()
			continue
		}
		if isTouchMove {
			now := time.Now()
			if now.Sub(lastActivity) < 250*time.Millisecond {
				continue
			}
			lastActivity = now
			d.TouchDisplayActivity()
		}
	}
}

func (d *Daemon) handleBusSignal(sig *dbus.Signal) {
	if sig.Name != "org.freedesktop.DBus.Properties.PropertiesChanged" || len(sig.Body) < 2 {
		return
	}
	iface, _ := sig.Body[0].(string)
	changed, _ := sig.Body[1].(map[string]dbus.Variant)
	if len(changed) == 0 {
		return
	}

	switch iface {
	case "org.mixpad.Dimmer":
		updates := map[string]string{}
		for k, v := range changed {
			switch k {
			case "Mode":
				if s, ok := v.Value().(string); ok {
					updates["mode"] = s
				}
			case "Curve":
				if s, ok := v.Value().(string); ok {
					updates["curve"] = s
				}
			case "MinBrightnessStep":
				updates["min_step"] = fmt.Sprint(v.Value())
			case "MaxBrightnessStep":
				updates["max_step"] = fmt.Sprint(v.Value())
			case "FadeOnMs":
				updates["fade_on_ms"] = fmt.Sprint(v.Value())
			case "FadeOutMs":
				updates["fade_out_ms"] = fmt.Sprint(v.Value())
			case "FadeMs":
				updates["fade_ms"] = fmt.Sprint(v.Value())
			case "PowerOnBehavior":
				if s, ok := v.Value().(string); ok {
					updates["power_on"] = s
				}
			case "DefaultOnBrightness":
				updates["default_on"] = fmt.Sprint(v.Value())
			case "DefaultOnEnabled":
				updates["default_on_enabled"] = fmt.Sprint(v.Value())
			case "MinOnBrightness":
				updates["min_on"] = fmt.Sprint(v.Value())
			case "State":
				if b, ok := v.Value().(bool); ok {
					if b {
						updates["state"] = "on"
					} else {
						updates["state"] = "off"
					}
				}
			case "Brightness":
				updates["brightness"] = fmt.Sprint(v.Value())
			}
		}
		if _, ok := updates["fade_on_ms"]; !ok && updates["fade_ms"] != "" {
			updates["fade_on_ms"] = updates["fade_ms"]
		}
		if _, ok := updates["fade_out_ms"]; !ok && updates["fade_ms"] != "" {
			updates["fade_out_ms"] = updates["fade_ms"]
		}
		if len(updates) > 0 {
			_ = d.setInternal("dimmer", updates, false)
		}

	case "org.mixpad.DimmerCoordinator":
		if v, ok := changed["ListenButton"]; ok {
			if b, ok := v.Value().(bool); ok {
				_ = d.setInternal("coordinator", map[string]string{
					"listen_button": fmt.Sprint(b),
				}, false)
			}
		}

	case "org.mixpad.Button":
		updates := map[string]string{}
		if v, ok := changed["ClickTimeoutMs"]; ok {
			updates["click_timeout_ms"] = fmt.Sprint(v.Value())
		}
		if v, ok := changed["HoldThresholdMs"]; ok {
			updates["hold_threshold_ms"] = fmt.Sprint(v.Value())
		}
		if len(updates) > 0 {
			_ = d.setInternal("button", updates, false)
		}
	}
}

const introspectXML = `<interface name="org.mixpad.Config">
<property name="Namespaces" type="s" access="read"/>
<method name="GetNamespace">
  <arg name="namespace" type="s" direction="in"/>
  <arg name="values" type="a{ss}" direction="out"/>
</method>
<method name="GetAllNamespaces">
  <arg name="all" type="a{sa{ss}}" direction="out"/>
</method>
<method name="Set">
  <arg name="namespace" type="s" direction="in"/>
  <arg name="values" type="a{ss}" direction="in"/>
  <arg name="ok" type="b" direction="out"/>
</method>
<method name="ResetNamespace">
  <arg name="namespace" type="s" direction="in"/>
  <arg name="ok" type="b" direction="out"/>
</method>
<method name="EmitState">
  <arg name="ok" type="b" direction="out"/>
</method>
<method name="Flush">
  <arg name="ok" type="b" direction="out"/>
</method>
<method name="WakeDisplay">
  <arg name="ok" type="b" direction="out"/>
</method>
<method name="SleepDisplay">
  <arg name="ok" type="b" direction="out"/>
</method>
<method name="GetDisplayPowerState">
  <arg name="asleep" type="b" direction="out"/>
  <arg name="brightness_pct" type="u" direction="out"/>
  <arg name="night_active" type="b" direction="out"/>
</method>
<method name="ReapplyDisplay">
  <arg name="asleep" type="b" direction="out"/>
  <arg name="brightness_pct" type="u" direction="out"/>
  <arg name="night_active" type="b" direction="out"/>
</method>
<signal name="NamespaceChanged">
  <arg name="namespace" type="s"/>
  <arg name="values" type="a{ss}"/>
</signal>
<signal name="DisplayPowerChanged">
  <arg name="asleep" type="b"/>
  <arg name="brightness_pct" type="u"/>
  <arg name="night_active" type="b"/>
</signal>
<signal name="StateChanged">
  <arg name="state" type="a{sv}"/>
</signal>
</interface>`
