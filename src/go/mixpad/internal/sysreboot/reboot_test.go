package sysreboot

import (
	"sync/atomic"
	"testing"
	"time"
)

func TestTriggerRunsCommitAndRebootFn(t *testing.T) {
	var called atomic.Bool
	Trigger(nil, nil, func() error {
		called.Store(true)
		return nil
	})
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		if called.Load() {
			return
		}
		time.Sleep(25 * time.Millisecond)
	}
	t.Fatal("expected rebootFn to be invoked")
}
