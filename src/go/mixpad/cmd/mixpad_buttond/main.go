// mixpad_buttond - Userland physical button event classifier & publisher on D-Bus.
// See docs/architecture/dbus_daemons_and_ipc.md.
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
	"mixpad/internal/buttond"
	"mixpad/internal/inputdev"
	"mixpad/internal/logx"
)

func main() {
	buildinfo.ExitIfVersionRequested()
	keyDev := flag.String("key", "", "evdev input device path for front button (default: found by its key code)")
	conf := flag.String("conf", "", "optional standalone config file (default empty: stateless, uses org.mixpad.Config)")
	lock := flag.String("lock", "/var/run/mixpad_buttond.lock", "single-instance lock file")
	bus := flag.String("bus", "system", "D-Bus bus to use: system|session")
	stderr := flag.Bool("stderr", false, "log to stderr instead of syslog")
	flag.Parse()
	if *keyDev == "" {
		*keyDev = inputdev.Button()
	}

	logger := logx.New("mixpad_buttond", *stderr)

	lf, err := os.OpenFile(*lock, os.O_CREATE|os.O_RDWR, 0644)
	if err != nil {
		logger.Fatalf("lock file: %v", err)
	}
	if err := syscall.Flock(int(lf.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		logger.Fatalf("another mixpad_buttond is already running")
	}

	var svc *busutil.Service
	onChange, onAction := buttond.BusHooks(func() *busutil.Service { return svc })

	d := buttond.New(buttond.Options{
		ConfPath: *conf,
		KeyPath:  *keyDev,
		KeyCode:  buttond.KeyF2,
		Log:      logger,
		OnChange: onChange,
		OnAction: onAction,
	})

	svc = buttond.NewService(d, *bus, logger)

	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer cancel()

	go svc.Run(ctx)
	d.Run(ctx)
	fmt.Fprintln(os.Stderr, "mixpad_buttond: stopped")
}
