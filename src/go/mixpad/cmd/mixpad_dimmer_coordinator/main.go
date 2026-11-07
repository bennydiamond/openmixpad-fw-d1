// mixpad_dimmer_coordinator routes button gestures and client commands through
// one D-Bus service, and republishes dimmerd state to its listeners.
package main

import (
	"context"
	"flag"
	"os"
	"os/signal"
	"syscall"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/busutil"
	"mixpad/internal/coordinator"
	"mixpad/internal/logx"
)

func main() {
	conf := flag.String("conf", "/userdata/cfg/dimmer_coordinator.conf", "coordinator configuration file")
	lock := flag.String("lock", "/var/run/mixpad_dimmer_coordinator.lock", "single-instance lock file")
	bus := flag.String("bus", "system", "D-Bus bus to use: system|session")
	stderr := flag.Bool("stderr", false, "log to stderr instead of syslog")
	flag.Parse()

	logger := logx.New("mixpad_dimmer_coordinator", *stderr)
	lockFile, err := os.OpenFile(*lock, os.O_CREATE|os.O_RDWR, 0644)
	if err != nil {
		logger.Fatalf("lock file: %v", err)
	}
	defer lockFile.Close()
	if err := syscall.Flock(int(lockFile.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		logger.Fatalf("another mixpad_dimmer_coordinator is already running")
	}

	var service *busutil.Service
	dimmer := coordinator.NewDBusDimmer(func() *dbus.Conn {
		if service == nil {
			return nil
		}
		return service.Conn()
	})
	daemon := coordinator.New(coordinator.Options{
		ConfPath: *conf,
		Log:      logger,
		Dimmer:   dimmer,
		OnChange: func() {
			if service != nil {
				service.Notify()
			}
		},
	})
	service = coordinator.NewService(daemon, *bus, logger)

	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer cancel()
	service.OnReady = coordinator.BusHooks(daemon, logger)
	service.Run(ctx)
}
