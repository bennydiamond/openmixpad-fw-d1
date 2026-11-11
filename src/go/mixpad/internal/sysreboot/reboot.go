// Package sysreboot coordinates flushing daemon configuration/runtime state
// and kernel filesystem buffers prior to a system reboot.
package sysreboot

import (
	"context"
	"os/exec"
	"syscall"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/configd"
)

const (
	energyBusName = "org.mixpad.Energy"
	energyPath    = dbus.ObjectPath("/org/mixpad/Energy")
	energyIface   = "org.mixpad.Energy"
	rebootDelay   = 350 * time.Millisecond
)

// CommitState flushes debounced configd namespaces (notably dimmer state,
// brightness, and DSP settings), syncs energyd counters, and calls sync(2).
func CommitState(conn *dbus.Conn, logf func(string, ...any)) {
	if logf == nil {
		logf = func(string, ...any) {}
	}
	if conn != nil {
		if err := configd.FlushConn(conn); err != nil {
			logf("warning: configd flush before reboot failed: %v", err)
		}
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		var ok bool
		if err := conn.Object(energyBusName, energyPath).CallWithContext(ctx, energyIface+".Sync", 0).Store(&ok); err != nil {
			logf("warning: energyd sync before reboot failed: %v", err)
		}
		cancel()
	}
	syscall.Sync()
}

// RunRebootCmd invokes the OS reboot command.
func RunRebootCmd() error {
	if err := exec.Command("/sbin/reboot").Run(); err != nil {
		return exec.Command("reboot").Run()
	}
	return nil
}

// Trigger commits all persisted device state synchronously, then schedules a
// delayed OS reboot so callers can finish returning HTTP/IPC responses cleanly.
func Trigger(conn *dbus.Conn, logf func(string, ...any), rebootFn func() error) {
	if logf == nil {
		logf = func(string, ...any) {}
	}
	if rebootFn == nil {
		rebootFn = RunRebootCmd
	}
	CommitState(conn, logf)
	go func() {
		time.Sleep(rebootDelay)
		syscall.Sync()
		if err := rebootFn(); err != nil {
			logf("warning: system reboot command failed: %v", err)
		}
	}()
}

