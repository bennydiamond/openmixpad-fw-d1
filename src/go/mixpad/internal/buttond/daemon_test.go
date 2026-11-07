package buttond

import (
	"context"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
)

func TestButtonDaemonGesturePublishing(t *testing.T) {
	dir := t.TempDir()
	conf := filepath.Join(dir, "button.conf")

	var actions []string
	var actMu sync.Mutex

	d := New(Options{
		ConfPath: conf,
		OnAction: func(g string, ms uint32) {
			actMu.Lock()
			actions = append(actions, g)
			actMu.Unlock()
		},
	})

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go d.Run(ctx)

	t0 := time.Now()
	// Single click: press at t0, release at t0 + 50ms
	d.FeedEvent(KeyEvent{Pressed: true, At: t0})
	d.FeedEvent(KeyEvent{Pressed: false, At: t0.Add(50 * time.Millisecond)})

	time.Sleep(600 * time.Millisecond)

	actMu.Lock()
	hasSingle := false
	for _, a := range actions {
		if a == GSingle {
			hasSingle = true
		}
	}
	actMu.Unlock()

	if !hasSingle {
		t.Fatalf("expected single_click in actions, got %v", actions)
	}

	snap := d.Snapshot()
	if snap["LastGesture"].Value().(string) != GSingle {
		t.Fatalf("LastGesture should report single_click, got %q", snap["LastGesture"].Value())
	}
}

func TestButtonDaemonConfigure(t *testing.T) {
	dir := t.TempDir()
	conf := filepath.Join(dir, "button.conf")

	d := New(Options{ConfPath: conf})

	err := d.OpConfigure(map[string]dbus.Variant{
		"ClickTimeoutMs":  dbus.MakeVariant(uint32(250)),
		"HoldThresholdMs": dbus.MakeVariant(uint32(500)),
	})
	if err != nil {
		t.Fatalf("OpConfigure failed: %v", err)
	}

	snap := d.Snapshot()
	if snap["ClickTimeoutMs"].Value().(uint32) != 250 {
		t.Errorf("expected ClickTimeoutMs=250, got %v", snap["ClickTimeoutMs"].Value())
	}
	if snap["HoldThresholdMs"].Value().(uint32) != 500 {
		t.Errorf("expected HoldThresholdMs=500, got %v", snap["HoldThresholdMs"].Value())
	}
}
