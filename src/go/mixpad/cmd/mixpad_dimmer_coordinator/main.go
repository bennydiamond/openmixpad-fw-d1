// mixpad_dimmer_coordinator coordinates control sources and mirrors dimmer state.
package main

import (
	"context"
	"flag"
	"os"
	"os/signal"
	"syscall"

	"mixpad/internal/buildinfo"
	"mixpad/internal/busutil"
	"mixpad/internal/coordinator"
	"mixpad/internal/logx"
)

func main() {
	buildinfo.ExitIfVersionRequested()
	conf := flag.String("conf", "", "optional standalone config file (default empty: stateless, uses org.mixpad.Config)")
	lock := flag.String("lock", "/var/run/mixpad_dimmer_coordinator.lock", "single-instance lock file")
	bus := flag.String("bus", "system", "D-Bus to use: system|session")
	stderr := flag.Bool("stderr", false, "log to stderr instead of syslog")
	flag.Parse()

	logger := logx.New("mixpad_dimmer_coordinator", *stderr)
	lf, err := os.OpenFile(*lock, os.O_CREATE|os.O_RDWR, 0644)
	if err != nil {
		logger.Fatalf("lock file: %v", err)
	}
	if err := syscall.Flock(int(lf.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		logger.Fatalf("another mixpad_dimmer_coordinator is already running")
	}

	var svc *busutil.Service
	d := coordinator.New(*conf, logger, func() {
		if svc != nil {
			svc.Notify()
		}
	})
	svc = coordinator.NewService(d, *bus, logger)

	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer cancel()
	svc.Run(ctx)
}
