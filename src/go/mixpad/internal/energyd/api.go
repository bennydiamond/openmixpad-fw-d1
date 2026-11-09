package energyd

import (
	"context"
	"log"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/busutil"
)

type API struct {
	d *Daemon
}

func (a *API) GetState() (map[string]dbus.Variant, *dbus.Error) {
	return a.d.Snapshot(), nil
}

func (a *API) ResetDaily() (bool, *dbus.Error) {
	a.d.ResetDaily()
	return true, nil
}

func (a *API) ResetTotal() (bool, *dbus.Error) {
	a.d.ResetTotal()
	return true, nil
}

func (a *API) Sync() (bool, *dbus.Error) {
	if err := a.d.Sync(); err != nil {
		return false, busutil.Err("IOError", "%v", err)
	}
	return true, nil
}

// NewService constructs the busutil.Service for mixpad_energyd.
func NewService(d *Daemon, bus string, logger *log.Logger) *busutil.Service {
	api := &API{d: d}
	return &busutil.Service{
		Bus:      bus,
		Name:     BusName,
		Path:     Path,
		Iface:    Iface,
		XML:      introspectXML,
		Methods:  api,
		Snapshot: d.Snapshot,
		Log:      logger,
		OnReady: func(conn *dbus.Conn) error {
			go d.Run(context.Background(), conn)
			return nil
		},
	}
}

