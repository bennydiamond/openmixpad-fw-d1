// mixpad_btd runs btproxy, the Home Assistant Bluetooth proxy, when the "bluetooth" settings and the radio allow
// it, and publishes its state as org.mixpad.Bluetooth (docs/architecture/ha_bluetooth_proxy_design.md §4.3).
package main

import (
	"context"
	"flag"
	"os"
	"os/signal"
	"syscall"

	"mixpad/internal/btd"
	"mixpad/internal/buildinfo"
	"mixpad/internal/logx"
)

func main() {
	buildinfo.ExitIfVersionRequested()
	btproxy := flag.String("btproxy", btd.DefaultBTProxy, "btproxy binary")
	keyFile := flag.String("key", btd.DefaultKeyFile, "btproxy's API encryption key file, made on first start")
	bondDir := flag.String("bond-dir", btd.DefaultBondDir, "btproxy's directory for bonded devices")
	statusFile := flag.String("status-file", btd.DefaultStatusFile, "btproxy's status file")
	controlSock := flag.String("control-socket", btd.DefaultControlSocket, "btproxy's control socket")
	lock := flag.String("lock", "/var/run/mixpad_btd.lock", "single-instance lock file")
	bus := flag.String("bus", "system", "D-Bus to use: system|session")
	stderr := flag.Bool("stderr", false, "log to stderr instead of syslog")
	flag.Parse()

	logger := logx.New("mixpad_btd", *stderr)
	lf, err := os.OpenFile(*lock, os.O_CREATE|os.O_RDWR, 0o644)
	if err != nil {
		logger.Fatalf("lock file: %v", err)
	}
	if err := syscall.Flock(int(lf.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		logger.Fatalf("another mixpad_btd is already running")
	}
	defer lf.Close()

	host := &btd.SystemHost{
		WiFiStatePath:  btd.DefaultWiFiState,
		ImprovLockPath: btd.DefaultImprovLock,
		OwnerPath:      btd.DefaultOwnerFile,
		KeyPath:        *keyFile,
		BondDir:        *bondDir,
		StatusPath:     *statusFile,
		ControlSocket:  *controlSock,
		Log:            logger,
	}
	host.StopStrays()
	host.SetOwner("")
	runner := &btd.ExecRunner{Path: *btproxy, Env: []string{"GOMEMLIMIT=16MiB", "GOGC=50"}, Log: logger}
	sup := btd.NewSupervisor(host, runner, btd.Paths{KeyFile: *keyFile, BondDir: *bondDir, StatusFile: *statusFile,
		ControlSocket: *controlSock}, logger)

	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP)
	defer cancel()
	logger.Printf("mixpad_btd starting on %s bus (btproxy: %s)", *bus, *btproxy)
	btd.NewDaemon(sup, *bus, logger).Run(ctx)
}
