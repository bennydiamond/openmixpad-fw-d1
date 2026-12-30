package uid

import (
	"bufio"
	"context"
	"encoding/json"
	"net"
	"path/filepath"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
)

// A gesture reaches the UI only when the popup is on, the button controls the light and the light is a dimmer.
func TestButtonActivity(t *testing.T) {
	sock := filepath.Join(t.TempDir(), "ui.sock")
	d := New(Options{UnixPath: sock})
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go d.Run(ctx)
	time.Sleep(50 * time.Millisecond)
	conn, err := net.Dial("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()

	msgs := make(chan map[string]any, 64)
	go func() {
		sc := bufio.NewScanner(conn)
		for sc.Scan() {
			var m map[string]any
			if json.Unmarshal(sc.Bytes(), &m) == nil && m["cmd"] == "button_activity" {
				msgs <- m
			}
		}
	}()
	for i := 0; i < 100 && d.ClientCount() == 0; i++ {
		time.Sleep(10 * time.Millisecond)
	}

	expect := func(what string, timeoutSec float64) {
		t.Helper()
		d.NotifyButtonActivity("press")
		select {
		case m := <-msgs:
			if m["gesture"] != "press" || m["timeout_sec"] != timeoutSec {
				t.Fatalf("%s: message = %v, want press with timeout %v", what, m, timeoutSec)
			}
		case <-time.After(2 * time.Second):
			t.Fatalf("%s: no message", what)
		}
	}
	silent := func(what string) {
		t.Helper()
		d.NotifyButtonActivity("press")
		select {
		case m := <-msgs:
			t.Fatalf("%s: unexpected message %v", what, m)
		case <-time.After(100 * time.Millisecond):
		}
	}

	silent("mode not known yet")
	d.SetMode("dimmer")
	expect("defaults", 10)
	d.setButtonPopupSettings(map[string]string{"button_popup_enabled": "true", "button_popup_timeout_sec": "25"})
	expect("own timeout", 25)

	d.SetMode("switch")
	silent("switch mode")
	d.SetMode("dimmer")

	d.HandleDimmerProperties(map[string]dbus.Variant{"ListenButton": dbus.MakeVariant(false)})
	silent("button decoupled")
	d.HandleDimmerProperties(map[string]dbus.Variant{"Brightness": dbus.MakeVariant(uint32(40))})
	silent("an update without ListenButton changes nothing")
	d.HandleDimmerProperties(map[string]dbus.Variant{"ListenButton": dbus.MakeVariant(true)})
	expect("coupled again", 25)

	d.setButtonPopupSettings(map[string]string{"button_popup_enabled": "false", "button_popup_timeout_sec": "25"})
	silent("popup off")

	// An older configd does not have the keys; a value out of range is not used either.
	d.setButtonPopupSettings(map[string]string{})
	expect("no keys", 10)
	d.setButtonPopupSettings(map[string]string{"button_popup_timeout_sec": "0"})
	expect("bad timeout", 10)
}
