// mixpad_configd - central configuration owner for all MixPad daemons; exposes
// org.mixpad.Config on D-Bus and persists versioned JSON in /userdata/cfg/.
package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"syscall"

	"mixpad/internal/buildinfo"
	"mixpad/internal/busutil"
	"mixpad/internal/configd"
	"mixpad/internal/logx"
)

func main() {
	buildinfo.ExitIfVersionRequested()
	confDir := flag.String("dir", "/userdata/cfg", "persistent config directory")
	lock := flag.String("lock", "/var/run/mixpad_configd.lock", "single-instance lock file")
	bus := flag.String("bus", "system", "D-Bus to use: system|session")
	stderr := flag.Bool("stderr", false, "log to stderr instead of syslog")
	flag.Parse()

	logger := logx.New("mixpad_configd", *stderr)

	lf, err := os.OpenFile(*lock, os.O_CREATE|os.O_RDWR, 0644)
	if err != nil {
		logger.Fatalf("lock file: %v", err)
	}
	if err := syscall.Flock(int(lf.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		logger.Fatalf("another mixpad_configd is already running")
	}

	var svc *busutil.Service
	onChange, onNsChanged := configd.BusHooks(func() *busutil.Service { return svc })
	d := configd.New(configd.Options{
		ConfDir:               *confDir,
		ApplySystem:           *bus == "system",
		Log:                   logger,
		OnChange:              onChange,
		OnNamespaceChanged:    onNsChanged,
		OnDisplayPowerChanged: configd.DisplayBusHook(func() *busutil.Service { return svc }),
	})
	svc = configd.NewService(d, *bus, logger)

	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer cancel()

	svc.Run(ctx)
	d.Flush()
	fmt.Fprintln(os.Stderr, "mixpad_configd: stopped")
}
