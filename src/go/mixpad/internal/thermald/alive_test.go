package thermald

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func newAliveTestDaemon(t *testing.T) *Daemon {
	t.Helper()
	cfg := DefaultConfig()
	cfg.AliveFilePath = filepath.Join(t.TempDir(), "alive")
	return NewDaemon(cfg, nil)
}

// The alive file holds a counter that goes up by one with every heartbeat, then the time.
func TestAliveFileCountsHeartbeats(t *testing.T) {
	d := newAliveTestDaemon(t)
	for want := 1; want <= 3; want++ {
		d.touchAliveFile(time.Now())
		b, err := os.ReadFile(d.cfg.AliveFilePath)
		if err != nil {
			t.Fatal(err)
		}
		var counter, unix int64
		if _, err := fmt.Sscanf(string(b), "%d %d", &counter, &unix); err != nil || counter != int64(want) || unix == 0 {
			t.Fatalf("heartbeat %d: file %q (counter %d, time %d, err %v)", want, b, counter, unix, err)
		}
	}
}

// A reader polling the alive file while the loop rewrites it never sees an empty or partial file.
func TestAliveFileIsNeverSeenEmpty(t *testing.T) {
	d := newAliveTestDaemon(t)
	d.touchAliveFile(time.Now())
	stop := make(chan struct{})
	done := make(chan int)
	go func() {
		bad := 0
		for {
			select {
			case <-stop:
				done <- bad
				return
			default:
			}
			b, err := os.ReadFile(d.cfg.AliveFilePath)
			if err != nil || len(b) == 0 || b[len(b)-1] != '\n' {
				bad++
			}
		}
	}()
	for i := 0; i < 20000; i++ {
		d.touchAliveFile(time.Now())
	}
	close(stop)
	if bad := <-done; bad != 0 {
		t.Fatalf("a reader saw the alive file empty or partial %d times", bad)
	}
}
