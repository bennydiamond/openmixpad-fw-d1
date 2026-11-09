package dimmerd

import (
	"log"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/busutil"
	"mixpad/internal/configd"
)

// Bus identity of the dimmer service.
const (
	BusName = "org.mixpad.Dimmer"
	Path    = dbus.ObjectPath("/org/mixpad/Dimmer")
	Iface   = "org.mixpad.Dimmer"
)

// API exposes the org.mixpad.Dimmer methods.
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
	return busutil.Err("HardwareUnavailable", "%v", err)
}

func (a *API) TurnOn() (bool, *dbus.Error) {
	return true, toDBus(a.d.exec(func() error { return a.d.opSetOn(true) }))
}
func (a *API) TurnOff() (bool, *dbus.Error) {
	return true, toDBus(a.d.exec(func() error { return a.d.opSetOn(false) }))
}

func (a *API) Toggle() (bool, *dbus.Error) {
	var on bool
	err := a.d.exec(func() (e error) { on, e = a.d.opToggle(); return })
	return on, toDBus(err)
}

func (a *API) SetBrightness(b uint32) (bool, *dbus.Error) {
	return true, toDBus(a.d.exec(func() error { return a.d.opSetBrightness(b) }))
}

func (a *API) StepBrightness(delta int32) (uint32, *dbus.Error) {
	var nb uint32
	err := a.d.exec(func() (e error) { nb, e = a.d.opStep(delta); return })
	return nb, toDBus(err)
}

func (a *API) SetMode(mode string) (bool, *dbus.Error) {
	return a.configure(map[string]dbus.Variant{"Mode": dbus.MakeVariant(mode)})
}

func (a *API) SetRange(min, max uint32) (bool, *dbus.Error) {
	return a.configure(map[string]dbus.Variant{
		"MinBrightnessStep": dbus.MakeVariant(min), "MaxBrightnessStep": dbus.MakeVariant(max)})
}

func (a *API) SetCurve(curve string) (bool, *dbus.Error) {
	return a.configure(map[string]dbus.Variant{"Curve": dbus.MakeVariant(curve)})
}

func (a *API) Configure(settings map[string]dbus.Variant) (bool, *dbus.Error) {
	return a.configure(settings)
}

func (a *API) configure(m map[string]dbus.Variant) (bool, *dbus.Error) {
	return true, toDBus(a.d.exec(func() error { return a.d.opApply(m) }))
}

func (a *API) GetState() (map[string]dbus.Variant, *dbus.Error) { return a.d.Snapshot(), nil }

func (a *API) EmitState() (bool, *dbus.Error) {
	a.svc.EmitFull()
	return true, nil
}

func (a *API) ResetChip() (bool, *dbus.Error) {
	return true, toDBus(a.d.exec(a.d.opReset))
}

// NewService builds the D-Bus service for a dimmer daemon. Wire the daemon's
// OnChange/OnFault options to the returned service's Notify/EmitSignal (see
// WireOptions) before calling Daemon.Run.
func NewService(d *Daemon, bus string, logger *log.Logger) *busutil.Service {
	svc := &busutil.Service{
		Bus: bus, Name: BusName, Path: Path, Iface: Iface, XML: introspectXML, Log: logger,
		Writable: map[string]bool{
			"Mode": true, "State": true, "Brightness": true, "MinBrightnessStep": true, "MaxBrightnessStep": true,
			"Curve": true, "FadeOnMs": true, "FadeOutMs": true, "FadeMs": true, "PowerOnBehavior": true, "DefaultOnBrightness": true, "DefaultOnEnabled": true, "MinOnBrightness": true,
		},
		Snapshot: d.Snapshot,
		Set: func(m map[string]dbus.Variant) *dbus.Error {
			return toDBus(d.exec(func() error { return d.opApply(m) }))
		},
	}
	svc.Methods = &API{d: d, svc: svc}
	svc.OnReady = func(conn *dbus.Conn) error {
		return configd.WatchNamespace(conn, "dimmer", logger, d.ApplyNamespace)
	}
	return svc
}

// BusHooks returns the Notify/Fault callbacks to place into Options. The
// service pointer is resolved lazily so Options can be built before the service.
func BusHooks(get func() *busutil.Service) (onChange func(), onFault func(uint32, string)) {
	return func() {
			if s := get(); s != nil {
				s.Notify()
			}
		}, func(raw uint32, status string) {
			if s := get(); s != nil {
				s.EmitSignal("HardwareFault", raw, status)
			}
		}
}

const introspectXML = `<interface name="org.mixpad.Dimmer">
<property name="Mode" type="s" access="readwrite"/>
<property name="State" type="b" access="readwrite"/>
<property name="Brightness" type="u" access="readwrite"/>
<property name="MinBrightnessStep" type="u" access="readwrite"/>
<property name="MaxBrightnessStep" type="u" access="readwrite"/>
<property name="Curve" type="s" access="readwrite"/>
<property name="FadeOnMs" type="u" access="readwrite"/>
<property name="FadeOutMs" type="u" access="readwrite"/>
<property name="FadeMs" type="u" access="readwrite"/>
<property name="PowerOnBehavior" type="s" access="readwrite"/>
<property name="DefaultOnBrightness" type="u" access="readwrite"/>
<property name="DefaultOnEnabled" type="b" access="readwrite"/>
<property name="MinOnBrightness" type="u" access="readwrite"/>
<property name="RawConductionStep" type="u" access="read"/>
<property name="RelayClosed" type="b" access="read"/>
<property name="DspRunning" type="b" access="read"/>
<property name="DspVersion" type="s" access="read"/>
<property name="VoltageRms" type="u" access="read"/>
<property name="PowerWatts" type="u" access="read"/>
<property name="AlarmRaw" type="u" access="read"/>
<property name="AlarmStatus" type="s" access="read"/>
<method name="TurnOn"><arg name="ok" type="b" direction="out"/></method>
<method name="TurnOff"><arg name="ok" type="b" direction="out"/></method>
<method name="Toggle"><arg name="new_state" type="b" direction="out"/></method>
<method name="SetBrightness"><arg name="brightness" type="u" direction="in"/><arg name="ok" type="b" direction="out"/></method>
<method name="StepBrightness"><arg name="delta_percent" type="i" direction="in"/><arg name="new_brightness" type="u" direction="out"/></method>
<method name="SetMode"><arg name="mode" type="s" direction="in"/><arg name="ok" type="b" direction="out"/></method>
<method name="SetRange"><arg name="min_step" type="u" direction="in"/><arg name="max_step" type="u" direction="in"/><arg name="ok" type="b" direction="out"/></method>
<method name="SetCurve"><arg name="curve" type="s" direction="in"/><arg name="ok" type="b" direction="out"/></method>
<method name="Configure"><arg name="settings" type="a{sv}" direction="in"/><arg name="ok" type="b" direction="out"/></method>
<method name="GetState"><arg name="state" type="a{sv}" direction="out"/></method>
<method name="EmitState"><arg name="ok" type="b" direction="out"/></method>
<method name="ResetChip"><arg name="ok" type="b" direction="out"/></method>
<signal name="StateChanged"><arg name="state" type="a{sv}"/></signal>
<signal name="HardwareFault"><arg name="alarm_raw" type="u"/><arg name="alarm_status" type="s"/></signal>
</interface>`
