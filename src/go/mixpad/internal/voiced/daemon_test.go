package voiced

import (
	"context"
	"io"
	"log"
	"net"
	"strconv"
	"testing"
	"time"
)

func TestDaemonListensOnlyWhileTheSatelliteIsEnabled(t *testing.T) {
	probe, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := probe.Addr().(*net.TCPAddr).Port
	probe.Close()
	addr := net.JoinHostPort("127.0.0.1", strconv.Itoa(port))

	quiet := log.New(io.Discard, "", 0)
	d := NewDaemon(Config{Name: "test", Sink: NewWAVFileSink(t.TempDir()), Log: quiet}, "session", quiet)
	d.svc = nil
	d.parentCtx = context.Background()
	defer d.stopListener()

	dial := func() (net.Conn, error) {
		var conn net.Conn
		var err error
		for i := 0; i < 50; i++ {
			if conn, err = net.Dial("tcp", addr); err == nil {
				break
			}
			time.Sleep(10 * time.Millisecond)
		}
		return conn, err
	}

	d.syncListener(VoiceSettings{Port: port})
	if conn, err := net.Dial("tcp", addr); err == nil {
		conn.Close()
		t.Fatal("a disabled satellite accepts connections")
	}

	for range 3 {
		d.syncListener(VoiceSettings{Enabled: true, Port: port})
		conn, err := dial()
		if err != nil {
			t.Fatalf("enabled satellite: %v", err)
		}
		defer conn.Close()

		d.syncListener(VoiceSettings{Port: port})
		_ = conn.SetReadDeadline(time.Now().Add(2 * time.Second))
		if _, err := conn.Read(make([]byte, 1)); err != io.EOF {
			t.Fatalf("disabling left the peer connected: %v", err)
		}
		if again, err := net.Dial("tcp", addr); err == nil {
			again.Close()
			t.Fatal("a disabled satellite accepts connections")
		}
	}
}
