// mixpad_energyd is an independent energy monitoring daemon that tracks daily
// and total energy consumption, persisting to /userdata/cfg/energy.json.
package main

import (
	"context"
	"flag"
	"os"
	"os/signal"
	"syscall"

	"mixpad/internal/buildinfo"
	"mixpad/internal/busutil"
	"mixpad/internal/energyd"
	"mixpad/internal/logx"
)

func main() {
	buildinfo.ExitIfVersionRequested()
	storePath := flag.String("store", energyd.DefaultStorePath, "path to energy JSON store")
	lock := flag.String("lock", "/var/run/mixpad_energyd.lock", "single-instance lock file")
	bus := flag.String("bus", "system", "D-Bus to use: system|session")
	stderr := flag.Bool("stderr", false, "log to stderr instead of syslog")
	flag.Parse()

	logger := logx.New("mixpad_energyd", *stderr)
	lf, err := os.OpenFile(*lock, os.O_CREATE|os.O_RDWR, 0644)
	if err != nil {
		logger.Fatalf("lock file: %v", err)
	}
	if err := syscall.Flock(int(lf.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		logger.Fatalf("another mixpad_energyd is already running")
	}

	var svc *busutil.Service
	d, err := energyd.NewDaemon(energyd.Options{
		StorePath: *storePath,
		Bus:       *bus,
		Log:       logger,
		OnChange: func() {
			if svc != nil {
				svc.Notify()
			}
		},
	})
	if err != nil {
		logger.Fatalf("init daemon: %v", err)
	}

	svc = energyd.NewService(d, *bus, logger)

	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP)
	defer cancel()

	logger.Printf("mixpad_energyd starting on %s bus (store: %s)", *bus, *storePath)
	svc.Run(ctx)
	d.Shutdown()
}
