package uid

import (
	"context"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/btd"
)

// BLEProxy is what the Quick Settings sheet's "BLE proxy:" line needs from mixpad_btd
// (docs/architecture/ha_bluetooth_proxy_design.md section 8.3). The UI words it.
type BLEProxy struct {
	State       string // btd.State*
	HAClients   int
	Connections int
	ScanFailed  bool
}

func (b BLEProxy) message() map[string]any {
	return map[string]any{"cmd": "ble_proxy_status", "state": b.State, "ha_clients": b.HAClients,
		"connections": b.Connections, "scan_failed": b.ScanFailed}
}

// BLEProxyFromProperties reads org.mixpad.Bluetooth's properties.
func BLEProxyFromProperties(props map[string]dbus.Variant) BLEProxy {
	var b BLEProxy
	b.State, _ = props["State"].Value().(string)
	if v, ok := props["HAClients"].Value().(int32); ok {
		b.HAClients = int(v)
	}
	if v, ok := props["Connections"].Value().(int32); ok {
		b.Connections = int(v)
	}
	b.ScanFailed, _ = props["ScanFailed"].Value().(bool)
	return b
}

// SetBLEProxy records the proxy's state and tells the UI when it changed.
func (d *Daemon) SetBLEProxy(b BLEProxy) {
	d.mu.Lock()
	if d.bleProxyKnown && d.bleProxy == b {
		d.mu.Unlock()
		return
	}
	d.bleProxy, d.bleProxyKnown = b, true
	d.mu.Unlock()
	d.broadcast(b.message())
}

// PollBLEProxy asks mixpad_btd for its state. Without mixpad_btd nothing is sent, and the UI shows no line.
func (d *Daemon) PollBLEProxy() {
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	if conn == nil {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	defer cancel()
	var props map[string]dbus.Variant
	if err := conn.Object(btd.BusName, btd.Path).CallWithContext(ctx, "org.freedesktop.DBus.Properties.GetAll", 0,
		btd.Iface).Store(&props); err != nil {
		return
	}
	d.SetBLEProxy(BLEProxyFromProperties(props))
}
