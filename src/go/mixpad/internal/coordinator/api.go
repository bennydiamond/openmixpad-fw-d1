package coordinator

import (
	"log"
	"strings"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/busutil"
)

type API struct {
	d   *Daemon
	svc *busutil.Service
}

func toDBus(err error) *dbus.Error {
	if err == nil {
		return nil
	}
	if opErr, ok := err.(*OpError); ok {
		return busutil.Err(opErr.Kind, "%s", opErr.Msg)
	}
	if remote, ok := err.(*dbus.Error); ok {
		if strings.HasPrefix(remote.Name, "org.mixpad.Error.") {
			return remote
		}
	}
	return busutil.Err("HardwareUnavailable", "%v", err)
}

func (a *API) invoke(method string, args ...any) ([]any, *dbus.Error) {
	a.d.opMu.Lock()
	defer a.d.opMu.Unlock()
	result, err := a.d.invoke(method, args...)
	if err != nil {
		return nil, toDBus(err)
	}
	return result, nil
}

func boolResult(result []any) (bool, *dbus.Error) {
	if len(result) == 0 {
		return false, busutil.Err("HardwareUnavailable", "dimmerd returned no result")
	}
	value, ok := result[0].(bool)
	if !ok {
		return false, busutil.Err("HardwareUnavailable", "dimmerd returned an invalid result")
	}
	return value, nil
}

func (a *API) TurnOn() (bool, *dbus.Error) {
	result, err := a.invoke("TurnOn")
	if err != nil {
		return false, err
	}
	return boolResult(result)
}

func (a *API) TurnOff() (bool, *dbus.Error) {
	result, err := a.invoke("TurnOff")
	if err != nil {
		return false, err
	}
	return boolResult(result)
}

func (a *API) Toggle() (bool, *dbus.Error) {
	result, err := a.invoke("Toggle")
	if err != nil {
		return false, err
	}
	if len(result) == 0 {
		return false, busutil.Err("HardwareUnavailable", "dimmerd returned no state")
	}
	on, ok := result[0].(bool)
	if !ok {
		return false, busutil.Err("HardwareUnavailable", "dimmerd returned an invalid state")
	}
	return on, nil
}

func (a *API) SetBrightness(brightness uint32) (bool, *dbus.Error) {
	result, err := a.invoke("SetBrightness", brightness)
	if err != nil {
		return false, err
	}
	return boolResult(result)
}

func (a *API) StepBrightness(delta int32) (uint32, *dbus.Error) {
	result, err := a.invoke("StepBrightness", delta)
	if err != nil {
		return 0, err
	}
	if len(result) == 0 {
		return 0, busutil.Err("HardwareUnavailable", "dimmerd returned no brightness")
	}
	value, ok := asUint32(result[0])
	if !ok {
		return 0, busutil.Err("HardwareUnavailable", "dimmerd returned an invalid brightness")
	}
	return value, nil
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
	if err := a.d.Configure(settings); err != nil {
		return false, toDBus(err)
	}
	return true, nil
}

func (a *API) GetState() (map[string]dbus.Variant, *dbus.Error) {
	return a.d.Snapshot(), nil
}

func (a *API) EmitState() (bool, *dbus.Error) {
	a.svc.EmitFull()
	return true, nil
}

func NewService(d *Daemon, bus string, logger *log.Logger) *busutil.Service {
	svc := &busutil.Service{
		Bus:      bus,
		Name:     BusName,
		Path:     Path,
		Iface:    Iface,
		XML:      introspectXML,
		Log:      logger,
		Writable: writableProperties,
		Snapshot: d.Snapshot,
		Set: func(settings map[string]dbus.Variant) *dbus.Error {
			return toDBus(d.Configure(settings))
		},
	}
	svc.Methods = &API{d: d, svc: svc}
	return svc
}

func BusHooks(d *Daemon, logger *log.Logger) func(*dbus.Conn) {
	return func(conn *dbus.Conn) {
		if err := conn.AddMatchSignal(
			dbus.WithMatchInterface("org.mixpad.Dimmer"),
			dbus.WithMatchMember("StateChanged"),
			dbus.WithMatchObjectPath(dimmerPath),
		); err != nil {
			logger.Printf("subscribe to dimmerd state: %v", err)
		}
		if err := conn.AddMatchSignal(
			dbus.WithMatchInterface("org.mixpad.Button"),
			dbus.WithMatchMember("Action"),
			dbus.WithMatchObjectPath("/org/mixpad/Button"),
		); err != nil {
			logger.Printf("subscribe to button actions: %v", err)
		}
		if err := conn.AddMatchSignal(
			dbus.WithMatchInterface("org.freedesktop.DBus"),
			dbus.WithMatchMember("NameOwnerChanged"),
			dbus.WithMatchObjectPath("/org/freedesktop/DBus"),
		); err != nil {
			logger.Printf("subscribe to D-Bus service lifecycle: %v", err)
		}

		signals := make(chan *dbus.Signal, 64)
		conn.Signal(signals)
		syncOwner := func(name string) {
			var owner string
			err := conn.Object("org.freedesktop.DBus", "/org/freedesktop/DBus").
				Call("org.freedesktop.DBus.GetNameOwner", 0, name).
				Store(&owner)
			if err != nil {
				if dbusErr, ok := err.(*dbus.Error); ok && dbusErr.Name == "org.freedesktop.DBus.Error.NameHasNoOwner" {
					if name == dimmerName {
						d.setDimmerAvailable(false)
					} else {
						d.setButtonAvailable(false)
					}
					return
				}
				logger.Printf("query owner for %s: %v", name, err)
				return
			}
			if name == dimmerName {
				d.setDimmerAvailable(true)
			} else {
				d.setButtonAvailable(true)
			}
		}
		syncOwner(dimmerName)
		syncOwner("org.mixpad.Button")

		go func() {
			for {
				select {
				case <-conn.Context().Done():
					return
				case signal, ok := <-signals:
					if !ok {
						return
					}
					switch signal.Name {
					case "org.mixpad.Dimmer.StateChanged":
						if len(signal.Body) != 1 {
							logger.Printf("ignore malformed dimmerd StateChanged signal")
							continue
						}
						state, ok := signal.Body[0].(map[string]dbus.Variant)
						if !ok {
							logger.Printf("ignore dimmerd StateChanged with invalid state type %T", signal.Body[0])
							continue
						}
						d.updateState(state)
					case "org.mixpad.Button.Action":
						if len(signal.Body) < 2 {
							logger.Printf("ignore malformed button Action signal")
							continue
						}
						gesture, ok := signal.Body[0].(string)
						if !ok {
							logger.Printf("ignore button Action with invalid gesture type %T", signal.Body[0])
							continue
						}
						duration, ok := asUint32(signal.Body[1])
						if !ok {
							logger.Printf("ignore button Action with invalid duration type %T", signal.Body[1])
							continue
						}
						if err := d.HandleButtonAction(gesture, duration); err != nil {
							logger.Printf("button action %q failed: %v", gesture, err)
						}
					case "org.freedesktop.DBus.NameOwnerChanged":
						if len(signal.Body) != 3 {
							logger.Printf("ignore malformed NameOwnerChanged signal")
							continue
						}
						name, ok := signal.Body[0].(string)
						if !ok {
							continue
						}
						newOwner, ok := signal.Body[2].(string)
						if !ok {
							continue
						}
						switch name {
						case dimmerName:
							d.setDimmerAvailable(newOwner != "")
							if newOwner != "" {
								if err := d.refresh(); err != nil {
									logger.Printf("refresh dimmerd state after owner change: %v", err)
								}
							}
						case "org.mixpad.Button":
							d.setButtonAvailable(newOwner != "")
						}
					}
				}
			}
		}()
		if err := d.refresh(); err != nil {
			logger.Printf("initial dimmerd state sync: %v", err)
		}
	}
}

var writableProperties = map[string]bool{
	"Mode": true, "State": true, "Brightness": true,
	"MinBrightnessStep": true, "MaxBrightnessStep": true,
	"Curve": true, "FadeMs": true, "PowerOnBehavior": true,
	"DefaultOnBrightness": true, "ListenButton": true,
}

const introspectXML = `<interface name="org.mixpad.DimmerCoordinator">
<property name="Mode" type="s" access="readwrite"/>
<property name="State" type="b" access="readwrite"/>
<property name="Brightness" type="u" access="readwrite"/>
<property name="MinBrightnessStep" type="u" access="readwrite"/>
<property name="MaxBrightnessStep" type="u" access="readwrite"/>
<property name="Curve" type="s" access="readwrite"/>
<property name="FadeMs" type="u" access="readwrite"/>
<property name="PowerOnBehavior" type="s" access="readwrite"/>
<property name="DefaultOnBrightness" type="u" access="readwrite"/>
<property name="ListenButton" type="b" access="readwrite"/>
<property name="RampDirection" type="s" access="read"/>
<property name="DimmerAvailable" type="b" access="read"/>
<property name="ButtonAvailable" type="b" access="read"/>
<property name="OutputSynchronized" type="b" access="read"/>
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
<method name="SetBrightness">
  <arg name="brightness" type="u" direction="in"/><arg name="ok" type="b" direction="out"/>
</method>
<method name="StepBrightness">
  <arg name="delta_percent" type="i" direction="in"/><arg name="new_brightness" type="u" direction="out"/>
</method>
<method name="SetMode">
  <arg name="mode" type="s" direction="in"/><arg name="ok" type="b" direction="out"/>
</method>
<method name="SetRange">
  <arg name="min_step" type="u" direction="in"/><arg name="max_step" type="u" direction="in"/>
  <arg name="ok" type="b" direction="out"/>
</method>
<method name="SetCurve">
  <arg name="curve" type="s" direction="in"/><arg name="ok" type="b" direction="out"/>
</method>
<method name="Configure">
  <arg name="settings" type="a{sv}" direction="in"/><arg name="ok" type="b" direction="out"/>
</method>
<method name="GetState"><arg name="state" type="a{sv}" direction="out"/></method>
<method name="EmitState"><arg name="ok" type="b" direction="out"/></method>
<signal name="StateChanged"><arg name="state" type="a{sv}"/></signal>
</interface>`
