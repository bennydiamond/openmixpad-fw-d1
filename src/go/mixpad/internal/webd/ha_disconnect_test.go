package webd

import (
	"net"
	"sync/atomic"
	"testing"
)

func TestDropHAOnWiFiLoss(t *testing.T) {
	var wifiUp atomic.Bool
	wifiUp.Store(true)

	s := newTestServer(t, Options{WiFiUp: wifiUp.Load})

	c1, c2 := net.Pipe()
	defer c2.Close()
	ws := &wsConn{conn: c1}
	s.ha.set(ws, "inst-1")

	// While Wi-Fi is up, the HA connection stays tracked.
	s.dropHAIfWiFiDown()
	if !s.ha.hasConnections() {
		t.Fatal("expected HA connection to stay open while Wi-Fi is up")
	}

	// Once Wi-Fi drops, the HA connection is closed and dropped immediately.
	wifiUp.Store(false)
	s.dropHAIfWiFiDown()
	if s.ha.hasConnections() {
		t.Fatal("expected HA connection to be dropped when Wi-Fi goes down")
	}
	buf := make([]byte, 1)
	if _, err := c2.Read(buf); err == nil {
		t.Fatal("expected peer socket to be closed")
	}
}
