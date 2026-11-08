package buttond

import (
	"log"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/busutil"
	"mixpad/internal/configd"
)

// API exposes the org.mixpad.Button D-Bus methods.
type API struct {
	d   *Daemon
	svc *busutil.Service
}

func toDBus(err error) *dbus.Error {
	if err == nil {
		return nil
	}
	return busutil.Err("InvalidArgument", "%v", err)
}

func (a *API) Configure(settings map[string]dbus.Variant) (bool, *dbus.Error) {
	return true, toDBus(a.d.OpConfigure(settings))
}

func (a *API) GetState() (map[string]dbus.Variant, *dbus.Error) {
	return a.d.Snapshot(), nil
}

func (a *API) EmitState() (bool, *dbus.Error) {
	a.svc.EmitFull()
	return true, nil
}

// NewService builds the busutil.Service for mixpad_buttond.
func NewService(d *Daemon, bus string, logger *log.Logger) *busutil.Service {
	svc := &busutil.Service{
		Bus:   bus,
		Name:  BusName,
		Path:  Path,
		Iface: Iface,
		XML:   introspectXML,
		Log:   logger,
		Writable: map[string]bool{
			"ClickTimeoutMs":  true,
			"HoldThresholdMs": true,
		},
		Snapshot: d.Snapshot,
		Set: func(m map[string]dbus.Variant) *dbus.Error {
			return toDBus(d.OpConfigure(m))
		},
	}
	svc.Methods = &API{d: d, svc: svc}
	svc.OnReady = func(conn *dbus.Conn) error {
		return configd.WatchNamespace(conn, "button", logger, d.ApplyNamespace)
	}
	return svc
}

// BusHooks returns the OnChange and OnAction callbacks to wire to busutil.Service.
func BusHooks(get func() *busutil.Service) (onChange func(), onAction func(string, uint32)) {
	return func() {
			if s := get(); s != nil {
				s.Notify()
			}
		}, func(gesture string, durationMs uint32) {
			if s := get(); s != nil {
				s.EmitSignal("Action", gesture, durationMs)
			}
		}
}

const introspectXML = `<interface name="org.mixpad.Button">
<property name="ClickTimeoutMs" type="u" access="readwrite"/>
<property name="HoldThresholdMs" type="u" access="readwrite"/>
<property name="Pressed" type="b" access="read"/>
<property name="LastGesture" type="s" access="read"/>
<method name="Configure">
  <arg name="settings" type="a{sv}" direction="in"/>
  <arg name="ok" type="b" direction="out"/>
</method>
<method name="GetState">
  <arg name="state" type="a{sv}" direction="out"/>
</method>
<method name="EmitState">
  <arg name="ok" type="b" direction="out"/>
</method>
<signal name="Action">
  <arg name="gesture" type="s"/>
  <arg name="duration_ms" type="u"/>
</signal>
<signal name="StateChanged">
  <arg name="state" type="a{sv}"/>
</signal>
</interface>`
