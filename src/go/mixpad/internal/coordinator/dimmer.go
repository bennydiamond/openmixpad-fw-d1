package coordinator

import (
	"fmt"

	"github.com/godbus/dbus/v5"
)

const (
	dimmerName  = "org.mixpad.Dimmer"
	dimmerPath  = dbus.ObjectPath("/org/mixpad/Dimmer")
	dimmerIface = "org.mixpad.Dimmer"
)

// Dimmer is the D-Bus surface used by the coordinator. Keeping the calls
// behind an interface lets button policy be tested without a system bus.
type Dimmer interface {
	GetState() (map[string]dbus.Variant, error)
	Invoke(method string, args ...any) ([]any, error)
}

// DBusDimmer calls the existing mixpad_dimmerd D-Bus contract.
type DBusDimmer struct {
	conn func() *dbus.Conn
}

func NewDBusDimmer(conn func() *dbus.Conn) *DBusDimmer {
	return &DBusDimmer{conn: conn}
}

func (d *DBusDimmer) connection() (*dbus.Conn, error) {
	if d.conn == nil {
		return nil, fmt.Errorf("dimmer D-Bus connection is unavailable")
	}
	conn := d.conn()
	if conn == nil {
		return nil, fmt.Errorf("dimmer D-Bus connection is unavailable")
	}
	return conn, nil
}

func (d *DBusDimmer) GetState() (map[string]dbus.Variant, error) {
	conn, err := d.connection()
	if err != nil {
		return nil, err
	}
	var state map[string]dbus.Variant
	err = conn.Object(dimmerName, dimmerPath).
		Call(dimmerIface+".GetState", 0).
		Store(&state)
	return state, err
}

func (d *DBusDimmer) Invoke(method string, args ...any) ([]any, error) {
	conn, err := d.connection()
	if err != nil {
		return nil, err
	}
	call := conn.Object(dimmerName, dimmerPath).Call(dimmerIface+"."+method, 0, args...)
	if call.Err != nil {
		return nil, call.Err
	}
	return call.Body, nil
}
