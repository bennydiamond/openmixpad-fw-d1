package uid

import (
	"bufio"
	"context"
	"encoding/json"
	"net"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"
)

func TestUIDaemonNavigateAndBroadcast(t *testing.T) {
	sockDir := t.TempDir()
	sockPath := filepath.Join(sockDir, "test_ui.sock")

	var lastNavigated string
	d := New(Options{
		UnixPath: sockPath,
		TCPAddr:  "127.0.0.1:0", // random ephemeral port
		OnNavigated: func(cmd string) {
			lastNavigated = cmd
		},
	})

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	go d.Run(ctx)
	time.Sleep(50 * time.Millisecond)

	// Connect a mock UI client
	conn, err := net.Dial("unix", sockPath)
	if err != nil {
		t.Fatalf("failed to connect to unix socket: %v", err)
	}
	defer conn.Close()

	time.Sleep(50 * time.Millisecond)
	if d.st.ConnectedClients != 1 {
		t.Fatalf("expected 1 connected client, got %d", d.st.ConnectedClients)
	}

	scanner := bufio.NewScanner(conn)

	// Initial greeting from daemon
	if !scanner.Scan() {
		t.Fatalf("expected initial greeting on client socket")
	}
	var initMsg map[string]any
	if err := json.Unmarshal([]byte(scanner.Text()), &initMsg); err != nil {
		t.Fatalf("failed to parse initial message: %v", err)
	}
	if initMsg["cmd"] != "set_entity_name" || initMsg["name"] != "Living Room" {
		t.Fatalf("unexpected initial greeting: %v", initMsg)
	}

	// 1. Send navigate "home"
	if err := d.Navigate("home"); err != nil {
		t.Fatalf("Navigate home failed: %v", err)
	}
	if lastNavigated != "home" {
		t.Fatalf("expected lastNavigated home, got %s", lastNavigated)
	}

	// Read message from client
	if !scanner.Scan() {
		t.Fatalf("expected message on client socket")
	}
	var msg map[string]any
	if err := json.Unmarshal([]byte(scanner.Text()), &msg); err != nil {
		t.Fatalf("failed to parse client message: %v", err)
	}
	if msg["cmd"] != "navigate" || msg["target"] != "home" {
		t.Fatalf("unexpected message payload: %v", msg)
	}

	// 2. Client sends state back
	clientState := `{"type":"state","page":2,"notifications":true,"settings":false}` + "\n"
	if _, err := conn.Write([]byte(clientState)); err != nil {
		t.Fatalf("failed to write client state: %v", err)
	}

	time.Sleep(50 * time.Millisecond)
	snap := d.Snapshot()
	if snap["CurrentPage"].Value().(uint32) != 2 {
		t.Fatalf("expected page 2, got %v", snap["CurrentPage"].Value())
	}
	if snap["NotificationsOpen"].Value().(bool) != true {
		t.Fatalf("expected notifications open")
	}

	// 3. Test Button Action hook
	d.st.ListenButton = true
	d.HandleButtonAction("double_click", 200)
	if lastNavigated != "next" {
		t.Fatalf("expected double click to trigger next, got %s", lastNavigated)
	}
}

func TestUIDaemonRebootCommand(t *testing.T) {
	sockDir := t.TempDir()
	sockPath := filepath.Join(sockDir, "test_ui_reboot.sock")

	var rebooted atomic.Bool
	d := New(Options{
		UnixPath: sockPath,
		RebootFn: func() error {
			rebooted.Store(true)
			return nil
		},
	})

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go d.Run(ctx)
	time.Sleep(50 * time.Millisecond)

	conn, err := net.Dial("unix", sockPath)
	if err != nil {
		t.Fatalf("failed to connect: %v", err)
	}
	defer conn.Close()

	if _, err := conn.Write([]byte(`{"cmd":"reboot"}` + "\n")); err != nil {
		t.Fatalf("write failed: %v", err)
	}

	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		if rebooted.Load() {
			return
		}
		time.Sleep(25 * time.Millisecond)
	}
	t.Fatal("expected reboot callback to run after {\"cmd\":\"reboot\"}")
}

