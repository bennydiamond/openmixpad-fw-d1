// mixpad_dimmerd - owner of the Prolific PL7211 dimmer chip; exposes
// org.mixpad.Dimmer on D-Bus. See docs/architecture/dbus_daemons_and_ipc.md.
package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"syscall"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/busutil"
	"mixpad/internal/dimmerd"
	"mixpad/internal/logx"
	"mixpad/internal/pl7211"
)

func main() {
	dev := flag.String("dev", pl7211.DefaultPort, "PL7211 UART device")
	gpio := flag.Int("reset-gpio", pl7211.DefaultResetGPIO, "PL7211 reset GPIO number")
	conf := flag.String("conf", "/userdata/cfg/dimmer.conf", "persistent config file")
	marker := flag.String("marker", "/var/run/mixpad_dimmerd.started", "tmpfs marker: exists once the daemon ran since boot")
	lock := flag.String("lock", "/var/run/mixpad_dimmerd.lock", "single-instance lock file")
	bus := flag.String("bus", "system", "D-Bus to use: system|session")
	fake := flag.Bool("fake", false, "use an in-memory fake chip (bench/dev, no hardware)")
	stderr := flag.Bool("stderr", false, "log to stderr instead of syslog")
	flag.Parse()

	logger := logx.New("mixpad_dimmerd", *stderr)

	lf, err := os.OpenFile(*lock, os.O_CREATE|os.O_RDWR, 0644)
	if err != nil {
		logger.Fatalf("lock file: %v", err)
	}
	if err := syscall.Flock(int(lf.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		logger.Fatalf("another mixpad_dimmerd is already running")
	}

	var hw pl7211.Hardware
	if *fake {
		hw = pl7211.NewFake()
		logger.Printf("using FAKE chip")
	} else {
		c, err := pl7211.Open(*dev, *gpio)
		if err != nil {
			logger.Fatalf("%v", err)
		}
		c.Logf = logger.Printf
		hw = c
	}
	defer hw.Close()

	var svc *busutil.Service
	onChange, onFault := dimmerd.BusHooks(func() *busutil.Service { return svc })
	d := dimmerd.New(dimmerd.Options{
		HW: hw, ConfPath: *conf, MarkerPath: *marker, Log: logger,
		OnChange: onChange, OnFault: onFault,
	})
	svc = dimmerd.NewService(d, *bus, logger)

	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer cancel()

	svc.OnReady = func(conn *dbus.Conn) {
		err := conn.AddMatchSignal(
			dbus.WithMatchInterface("org.mixpad.Button"),
			dbus.WithMatchMember("Action"),
		)
		if err != nil {
			logger.Printf("warning: could not subscribe to Button Action signals: %v", err)
			return
		}
		sigCh := make(chan *dbus.Signal, 32)
		conn.Signal(sigCh)
		go func() {
			for {
				select {
				case <-ctx.Done():
					return
				case sig, ok := <-sigCh:
					if !ok {
						return
					}
					if sig.Name == "org.mixpad.Button.Action" && len(sig.Body) >= 2 {
						gesture, _ := sig.Body[0].(string)
						var dur uint32
						switch x := sig.Body[1].(type) {
						case uint32:
							dur = x
						case uint64:
							dur = uint32(x)
						case int:
							dur = uint32(x)
						}
						d.HandleButtonAction(gesture, dur)
					}
				}
			}
		}()
	}

	go svc.Run(ctx)
	d.Run(ctx) // returns on shutdown after flushing config
	fmt.Fprintln(os.Stderr, "mixpad_dimmerd: stopped")
}
