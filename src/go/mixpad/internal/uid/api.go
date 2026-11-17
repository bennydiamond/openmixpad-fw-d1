package uid

import (
	"log"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/busutil"
	"mixpad/internal/configd"
)

const introspectXML = `<interface name="org.mixpad.UI">
	<method name="Navigate">
		<arg name="command" type="s" direction="in"/>
		<arg name="ok" type="b" direction="out"/>
	</method>
	<method name="Click">
		<arg name="x" type="i" direction="in"/>
		<arg name="y" type="i" direction="in"/>
		<arg name="ok" type="b" direction="out"/>
	</method>
	<method name="SetPage">
		<arg name="page" type="u" direction="in"/>
		<arg name="ok" type="b" direction="out"/>
	</method>
	<method name="GetState">
		<arg name="state" type="a{sv}" direction="out"/>
	</method>
	<method name="Reboot">
		<arg name="ok" type="b" direction="out"/>
	</method>
	<signal name="Navigated">
		<arg name="command" type="s"/>
	</signal>
	<signal name="Clicked">
		<arg name="x" type="i"/>
		<arg name="y" type="i"/>
	</signal>
	<property name="CurrentPage" type="u" access="readwrite"/>
	<property name="NotificationsOpen" type="b" access="read"/>
	<property name="SettingsOpen" type="b" access="read"/>
	<property name="ListenButton" type="b" access="readwrite"/>
	<property name="ConnectedClients" type="i" access="read"/>
	<property name="EntityName" type="s" access="readwrite"/>
</interface>`

// API exposes the org.mixpad.UI D-Bus methods.
type API struct {
	d *Daemon
}

func (a *API) Navigate(cmd string) (bool, *dbus.Error) {
	if err := a.d.Navigate(cmd); err != nil {
		return false, busutil.Err("InvalidArgument", "%v", err)
	}
	return true, nil
}

func (a *API) Click(x, y int32) (bool, *dbus.Error) {
	if err := a.d.Click(x, y); err != nil {
		return false, busutil.Err("InvalidArgument", "%v", err)
	}
	return true, nil
}

func (a *API) SetPage(page uint32) (bool, *dbus.Error) {
	if err := a.d.SetPage(page); err != nil {
		return false, busutil.Err("InvalidArgument", "%v", err)
	}
	return true, nil
}

func (a *API) GetState() (map[string]dbus.Variant, *dbus.Error) {
	return a.d.Snapshot(), nil
}

func (a *API) Reboot() (bool, *dbus.Error) {
	if err := a.d.Reboot(); err != nil {
		return false, busutil.Err("Failed", "%v", err)
	}
	return true, nil
}

// NewService builds the busutil.Service for org.mixpad.UI.
func NewService(d *Daemon, busType string, logger *log.Logger) *busutil.Service {
	api := &API{d: d}

	svc := &busutil.Service{
		Bus:      busType,
		Name:     BusName,
		Path:     Path,
		Iface:    Iface,
		XML:      introspectXML,
		Methods:  api,
		Writable: map[string]bool{"ListenButton": true, "CurrentPage": true, "EntityName": true},
		Snapshot: d.Snapshot,
		Set: func(props map[string]dbus.Variant) *dbus.Error {
			for k, v := range props {
				if err := d.SetProperty(k, v.Value()); err != nil {
					return busutil.Err("InvalidArgument", "%v", err)
				}
			}
			return nil
		},
		OnReady: func(conn *dbus.Conn) error {
			d.SetConn(conn)

			// Watch configd for dimmer entity name updates
			go func() {
				_ = configd.WatchNamespace(conn, "dimmer", logger, func(values map[string]string, fromSync bool) {
					if n, ok := values["name"]; ok && n != "" {
						d.SetEntityName(n)
					}
					if m, ok := values["mode"]; ok {
						d.SetMode(m)
					}
					if svg, ok := values["icon_svg"]; ok {
						d.SetIconSVG(svg)
					}
				})
			}()

			// Subscribe to org.mixpad.Button.Action
			_ = conn.AddMatchSignal(
				dbus.WithMatchSender("org.mixpad.Button"),
				dbus.WithMatchInterface("org.mixpad.Button"),
				dbus.WithMatchMember("Action"),
			)

			// Subscribe to org.mixpad.DimmerCoordinator PropertiesChanged
			_ = conn.AddMatchSignal(
				dbus.WithMatchSender("org.mixpad.DimmerCoordinator"),
				dbus.WithMatchObjectPath("/org/mixpad/DimmerCoordinator"),
				dbus.WithMatchInterface("org.freedesktop.DBus.Properties"),
				dbus.WithMatchMember("PropertiesChanged"),
			)

			// Subscribe to org.mixpad.Config.DisplayPowerChanged
			_ = conn.AddMatchSignal(
				dbus.WithMatchSender(configd.BusName),
				dbus.WithMatchObjectPath(configd.Path),
				dbus.WithMatchInterface(configd.Iface),
				dbus.WithMatchMember("DisplayPowerChanged"),
			)
			signals := make(chan *dbus.Signal, 20)
			conn.Signal(signals)

			go func() {
				for sig := range signals {
					if sig.Name == "org.mixpad.Button.Action" && len(sig.Body) >= 2 {
						gesture, _ := sig.Body[0].(string)
						dur, _ := sig.Body[1].(uint32)
						d.HandleButtonAction(gesture, dur)
					} else if sig.Name == configd.Iface+".DisplayPowerChanged" && len(sig.Body) >= 3 {
						asleep, _ := sig.Body[0].(bool)
						pct, _ := sig.Body[1].(uint32)
						nightActive, _ := sig.Body[2].(bool)
						d.HandleDisplayPowerState(asleep, pct, nightActive)
					} else if sig.Name == "org.freedesktop.DBus.Properties.PropertiesChanged" && len(sig.Body) >= 2 {
						if props, ok := sig.Body[1].(map[string]dbus.Variant); ok {
							d.HandleDimmerProperties(props)
						}
					}
				}
			}()
			return nil
		},
		Log: logger,
	}

	return svc
}

// BusHooks binds D-Bus signals for Navigated and Clicked to service.
func BusHooks(getSvc func() *busutil.Service) (onChange func(), onNavigated func(string), onClicked func(int32, int32)) {
	onChange = func() {
		if s := getSvc(); s != nil {
			s.Notify()
		}
	}
	onNavigated = func(cmd string) {
		if s := getSvc(); s != nil {
			s.EmitSignal("Navigated", cmd)
		}
	}
	onClicked = func(x, y int32) {
		if s := getSvc(); s != nil {
			s.EmitSignal("Clicked", x, y)
		}
	}
	return
}
