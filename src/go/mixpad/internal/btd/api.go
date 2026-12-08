package btd

import (
	"context"
	"encoding/json"
	"log"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/busutil"
	"mixpad/internal/configd"
)

// Daemon ties the supervisor to its clock, its settings and D-Bus.
type Daemon struct {
	sup  *Supervisor
	svc  *busutil.Service
	wake chan struct{}
	log  *log.Logger
}

// NewDaemon makes the daemon and its D-Bus service on bus ("system" or "session").
func NewDaemon(sup *Supervisor, bus string, l *log.Logger) *Daemon {
	d := &Daemon{sup: sup, wake: make(chan struct{}, 1), log: l}
	d.svc = &busutil.Service{
		Bus:      bus,
		Name:     BusName,
		Path:     Path,
		Iface:    Iface,
		XML:      introspectXML,
		Methods:  &api{d},
		Snapshot: d.snapshot,
		Volatile: map[string]bool{"AdvertRate": true},
		Log:      l,
		OnReady: func(conn *dbus.Conn) error {
			// Settings arrive now if mixpad_configd runs, and again whenever it restarts or they change.
			return configd.WatchNamespace(conn, Namespace, l, func(v map[string]string, _ bool) {
				d.sup.Apply(ParseSettings(v))
				d.poke()
			})
		},
	}
	return d
}

func (d *Daemon) poke() {
	select {
	case d.wake <- struct{}{}:
	default:
	}
}

// Run steps the supervisor every second and on every change of settings, until ctx ends; then it stops btproxy.
func (d *Daemon) Run(ctx context.Context) {
	go d.svc.Run(ctx)
	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	for {
		if d.sup.Step(time.Now()) {
			d.svc.Notify()
		}
		select {
		case <-ctx.Done():
			d.sup.Shutdown()
			return
		case <-tick.C:
		case <-d.wake:
		}
	}
}

func (d *Daemon) snapshot() map[string]dbus.Variant {
	st := d.sup.Status()
	return map[string]dbus.Variant{
		"State":               dbus.MakeVariant(st.State),
		"Detail":              dbus.MakeVariant(st.Detail),
		"RadioOwner":          dbus.MakeVariant(st.RadioOwner),
		"Enabled":             dbus.MakeVariant(st.Enabled),
		"Pid":                 dbus.MakeVariant(int32(st.Pid)),
		"HAClients":           dbus.MakeVariant(int32(st.HAClients)),
		"Connections":         dbus.MakeVariant(int32(st.Connections)),
		"ConnectionSlots":     dbus.MakeVariant(int32(st.Slots)),
		"AdvertRate":          dbus.MakeVariant(st.AdvertRate),
		"ScanFailed":          dbus.MakeVariant(st.ScanFailed),
		"Restarts":            dbus.MakeVariant(st.Restarts),
		"LastError":           dbus.MakeVariant(st.LastError),
		"Version":             dbus.MakeVariant(st.Version),
		"RadioPressure":       dbus.MakeVariant(st.RadioPressure),
		"RadioPressureReason": dbus.MakeVariant(st.RadioPressureReason),
		"ScanReduced":         dbus.MakeVariant(st.ScanReduced),
		"ScanPaused":          dbus.MakeVariant(st.ScanPaused),
	}
}

type api struct{ d *Daemon }

// GetState returns every property at once.
func (a *api) GetState() (map[string]dbus.Variant, *dbus.Error) {
	return a.d.snapshot(), nil
}

// SetRadioPressure updates a consumer's radio pressure level ("normal", "elevated", "critical").
func (a *api) SetRadioPressure(source, level, reason string) *dbus.Error {
	a.d.sup.SetRadioPressure(source, level, reason)
	a.d.poke()
	return nil
}

// GetDevices returns nearby devices heard by btproxy (RAM-only) as JSON.
func (a *api) GetDevices() (string, *dbus.Error) {
	b, err := json.Marshal(a.d.sup.Devices())
	if err != nil {
		return "", dbus.MakeFailedError(err)
	}
	return string(b), nil
}
