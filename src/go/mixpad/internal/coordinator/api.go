package coordinator

import (
	"context"
	"errors"
	"fmt"
	"log"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/busutil"
	"mixpad/internal/configd"
	"mixpad/internal/logx"
)

const (
	BusName = "org.mixpad.DimmerCoordinator"
	Path    = dbus.ObjectPath("/org/mixpad/DimmerCoordinator")
	Iface   = "org.mixpad.DimmerCoordinator"
)

type API struct {
	d   *Daemon
	svc *busutil.Service
}

func toDBus(err error) *dbus.Error {
	if err == nil {
		return nil
	}
	var opErr *OpError
	if errors.As(err, &opErr) {
		return busutil.Err(opErr.Kind, "%s", opErr.Msg)
	}
	var remote dbus.Error
	if errors.As(err, &remote) && remote.Name != "" {
		return &remote
	}
	return busutil.Err("HardwareUnavailable", "%v", err)
}

func (a *API) TurnOn() (bool, *dbus.Error) {
	call, err := a.d.invoke("TurnOn")
	var ok bool
	if call != nil && call.Err == nil {
		_ = call.Store(&ok)
	}
	return ok, toDBus(err)
}

func (a *API) TurnOff() (bool, *dbus.Error) {
	call, err := a.d.invoke("TurnOff")
	var ok bool
	if call != nil && call.Err == nil {
		_ = call.Store(&ok)
	}
	return ok, toDBus(err)
}

func (a *API) Toggle() (bool, *dbus.Error) {
	call, err := a.d.invoke("Toggle")
	var on bool
	if call != nil && call.Err == nil {
		_ = call.Store(&on)
	}
	return on, toDBus(err)
}

func (a *API) SetBrightness(brightness uint32) (bool, *dbus.Error) {
	call, err := a.d.invoke("SetBrightness", brightness)
	var ok bool
	if call != nil && call.Err == nil {
		_ = call.Store(&ok)
	}
	return ok, toDBus(err)
}

func (a *API) StepBrightness(delta int32) (uint32, *dbus.Error) {
	call, err := a.d.invoke("StepBrightness", delta)
	var brightness uint32
	if call != nil && call.Err == nil {
		_ = call.Store(&brightness)
	}
	return brightness, toDBus(err)
}

func (a *API) SetMode(mode string) (bool, *dbus.Error) {
	return a.configure(map[string]dbus.Variant{"Mode": dbus.MakeVariant(mode)})
}

func (a *API) SetRange(min, max uint32) (bool, *dbus.Error) {
	return a.configure(map[string]dbus.Variant{
		"MinBrightnessStep": dbus.MakeVariant(min),
		"MaxBrightnessStep": dbus.MakeVariant(max),
	})
}

func (a *API) SetCurve(curve string) (bool, *dbus.Error) {
	return a.configure(map[string]dbus.Variant{"Curve": dbus.MakeVariant(curve)})
}

func (a *API) Configure(settings map[string]dbus.Variant) (bool, *dbus.Error) {
	return a.configure(settings)
}

func (a *API) configure(settings map[string]dbus.Variant) (bool, *dbus.Error) {
	return true, toDBus(a.d.Configure(settings))
}

func (a *API) GetState() (map[string]dbus.Variant, *dbus.Error) {
	return a.d.Snapshot(), nil
}

func (a *API) EmitState() (bool, *dbus.Error) {
	a.svc.EmitFull()
	return true, nil
}

func (a *API) ResetChip() (bool, *dbus.Error) {
	call, err := a.d.invoke("ResetChip")
	var ok bool
	if call != nil && call.Err == nil {
		_ = call.Store(&ok)
	}
	return ok, toDBus(err)
}

func NewService(d *Daemon, bus string, logger *log.Logger) *busutil.Service {
	svc := &busutil.Service{
		Bus: bus, Name: BusName, Path: Path, Iface: Iface, XML: introspectXML, Log: logger,
		Writable: map[string]bool{
			"Mode": true, "State": true, "Brightness": true, "MinBrightnessStep": true, "MaxBrightnessStep": true,
			"Curve": true, "FadeOnMs": true, "FadeOutMs": true, "FadeMs": true, "PowerOnBehavior": true, "DefaultOnBrightness": true, "DefaultOnEnabled": true, "MinOnBrightness": true, "ListenButton": true,
		},
		Snapshot: d.Snapshot,
		Set: func(m map[string]dbus.Variant) *dbus.Error {
			return toDBus(d.Configure(m))
		},
	}
	svc.Methods = &API{d: d, svc: svc}
	svc.OnReady = d.OnReady
	return svc
}

func (d *Daemon) OnReady(conn *dbus.Conn) error {
	matchRules := [][]dbus.MatchOption{
		{dbus.WithMatchSender("org.freedesktop.DBus"), dbus.WithMatchInterface("org.freedesktop.DBus"), dbus.WithMatchMember("NameOwnerChanged")},
		{dbus.WithMatchSender(dimmerName), dbus.WithMatchObjectPath(dimmerPath), dbus.WithMatchInterface("org.freedesktop.DBus.Properties"), dbus.WithMatchMember("PropertiesChanged")},
		{dbus.WithMatchSender(dimmerName), dbus.WithMatchObjectPath(dimmerPath), dbus.WithMatchInterface(dimmerIface), dbus.WithMatchMember("StateChanged")},
		{dbus.WithMatchSender(buttonName), dbus.WithMatchObjectPath(dbus.ObjectPath("/org/mixpad/Button")), dbus.WithMatchInterface(buttonName), dbus.WithMatchMember("Action")},
		{dbus.WithMatchSender(configd.BusName), dbus.WithMatchObjectPath(configd.Path), dbus.WithMatchInterface(configd.Iface), dbus.WithMatchMember("NamespaceChanged")},
	}
	for _, rule := range matchRules {
		if err := conn.AddMatchSignal(rule...); err != nil {
			return fmt.Errorf("subscribe to D-Bus signal: %w", err)
		}
	}

	d.setConnection(conn)
	sigCh := make(chan *dbus.Signal, 64)
	conn.Signal(sigCh)

	go func() {
		for {
			select {
			case <-conn.Context().Done():
				conn.RemoveSignal(sigCh)
				d.disconnected(conn)
				return
			case sig := <-sigCh:
				if sig == nil {
					continue
				}
				d.handleSignal(conn, sig)
			}
		}
	}()
	go func() {
		ctx, cancel := context.WithTimeout(conn.Context(), 5*time.Second)
		defer cancel()
		d.refreshAvailability(ctx, conn)
	}()
	return nil
}

func (d *Daemon) refreshAvailability(ctx context.Context, conn *dbus.Conn) {
	if sysVals, ok := configd.FetchNamespaceConn(conn, "syslog"); ok {
		logx.SetMaxSeverity(sysVals["max_severity"])
	}
	if vals, ok := configd.FetchNamespaceConn(conn, "coordinator"); ok {
		d.ApplyNamespace(vals, true)
	}
	buttonOwned, err := nameOwned(ctx, conn, buttonName)
	if err != nil {
		d.logger.Printf("query owner for %s: %v", buttonName, err)
	}
	d.setAvailability(buttonName, buttonOwned)
	dimmerOwned, err := nameOwned(ctx, conn, dimmerName)
	if err != nil {
		d.logger.Printf("query owner for %s: %v", dimmerName, err)
	}
	if dimmerOwned {
		d.setAvailability(dimmerName, true)
		if err := d.GetDimmerState(ctx, conn); err != nil {
			d.logger.Printf("initial dimmer state sync: %v", err)
		}
	} else {
		d.setAvailability(dimmerName, false)
	}
}

func nameOwned(ctx context.Context, conn *dbus.Conn, name string) (bool, error) {
	var owned bool
	err := conn.BusObject().CallWithContext(ctx, "org.freedesktop.DBus.NameHasOwner", 0, name).Store(&owned)
	return owned, err
}

func (d *Daemon) handleSignal(conn *dbus.Conn, sig *dbus.Signal) {
	switch sig.Name {
	case "org.freedesktop.DBus.NameOwnerChanged":
		if len(sig.Body) != 3 {
			return
		}
		name, _ := sig.Body[0].(string)
		newOwner, _ := sig.Body[2].(string)
		if name == configd.BusName && newOwner != "" {
			if sysVals, ok := configd.FetchNamespaceConn(conn, "syslog"); ok {
				logx.SetMaxSeverity(sysVals["max_severity"])
			}
			if vals, ok := configd.FetchNamespaceConn(conn, "coordinator"); ok {
				d.ApplyNamespace(vals, true)
			}
			return
		}
		if name != dimmerName && name != buttonName {
			return
		}
		d.setAvailability(name, newOwner != "")
		if name == dimmerName && newOwner != "" {
			d.mu.Lock()
			d.synced = false
			d.mu.Unlock()
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			if err := d.GetDimmerState(ctx, conn); err != nil {
				d.logger.Printf("dimmer state sync after service change: %v", err)
			}
			cancel()
		}
	case "org.freedesktop.DBus.Properties.PropertiesChanged":
		if len(sig.Body) < 2 {
			return
		}
		if iface, _ := sig.Body[0].(string); iface != dimmerIface {
			return
		}
		props, _ := sig.Body[1].(map[string]dbus.Variant)
		if len(props) > 0 {
			d.setProperties(props)
		}
	case dimmerIface + ".StateChanged":
		if len(sig.Body) == 0 {
			return
		}
		props, _ := sig.Body[0].(map[string]dbus.Variant)
		if len(props) > 0 {
			d.setProperties(props)
		}
	case buttonName + ".Action":
		if len(sig.Body) < 2 {
			return
		}
		gesture, _ := sig.Body[0].(string)
		duration, _ := sig.Body[1].(uint32)
		d.HandleButtonAction(conn, gesture, duration)
	case configd.Iface + ".NamespaceChanged":
		if len(sig.Body) == 2 {
			ns, _ := sig.Body[0].(string)
			vals, _ := sig.Body[1].(map[string]string)
			if ns == "syslog" && len(vals) > 0 {
				logx.SetMaxSeverity(vals["max_severity"])
			}
			if ns == "coordinator" && len(vals) > 0 {
				d.ApplyNamespace(vals, false)
			}
		}
	}
}

const introspectXML = `<interface name="org.mixpad.DimmerCoordinator">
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
<property name="ListenButton" type="b" access="readwrite"/>
<property name="RampDirection" type="s" access="read"/>
<property name="RawConductionStep" type="u" access="read"/>
<property name="RelayClosed" type="b" access="read"/>
<property name="DspRunning" type="b" access="read"/>
<property name="DspVersion" type="s" access="read"/>
<property name="VoltageRms" type="u" access="read"/>
<property name="PowerWatts" type="u" access="read"/>
<property name="AlarmRaw" type="u" access="read"/>
<property name="AlarmStatus" type="s" access="read"/>
<property name="DimmerAvailable" type="b" access="read"/>
<property name="ButtonAvailable" type="b" access="read"/>
<property name="OutputSynchronized" type="b" access="read"/>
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
</interface>`
