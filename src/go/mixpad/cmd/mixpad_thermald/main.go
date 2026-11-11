package main

import (
	"context"
	"flag"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/buildinfo"
	"mixpad/internal/logx"
	"mixpad/internal/thermald"
)

func main() {
	buildinfo.ExitIfVersionRequested()
	targetTemp := flag.Float64("target", 65.0, "Thermal target ceiling in Celsius (default 65.0)")
	pollInterval := flag.Duration("poll", 1*time.Second, "Temperature polling resolution")
	heartbeatSec := flag.Int("heartbeat", 60, "Syslog heartbeat interval in seconds")
	stableSec := flag.Int("stable", 10, "Seconds below threshold before reducing throttle tier")
	aliveFile := flag.String("alive", "/var/run/thermal_watchdog.alive", "Path to heartbeat alive file")
	statusFile := flag.String("status", "/var/run/thermal_watchdog.status", "Path to JSON status file")
	stderr := flag.Bool("stderr", false, "Log to stderr instead of syslog")
	flag.Parse()

	logger := logx.New("mixpad_thermald", *stderr)

	cfg := thermald.Config{
		TargetTemp:    *targetTemp,
		PollInterval:  *pollInterval,
		HeartbeatSec:  *heartbeatSec,
		StableWindow:  time.Duration(*stableSec) * time.Second,
		AliveFilePath: *aliveFile,
		StatusPath:    *statusFile,
	}

	daemon := thermald.NewDaemon(cfg, logger)

	// Attempt D-Bus connection (non-fatal if D-Bus is temporarily starting)
	conn, err := dbus.ConnectSystemBus()
	if err != nil {
		logger.Printf("[WARN] Unable to connect to system D-Bus: %v. Running in standalone sysfs mode.", err)
	} else {
		defer conn.Close()
		if _, err := thermald.RegisterDbus(conn, daemon); err != nil {
			logger.Printf("[WARN] Unable to register D-Bus service %s: %v", thermald.DbusInterface, err)
		} else {
			logger.Printf("[INFO] Exported D-Bus interface %s at %s", thermald.DbusInterface, thermald.DbusPath)
		}
	}

	ctx, cancel := context.WithCancel(context.Background())

	// Handle graceful shutdown signals
	sigChan := make(chan os.Signal, 1)
	signal.Notify(sigChan, os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)

	go func() {
		sig := <-sigChan
		daemon.Shutdown(sig.String())
		cancel()
		os.Exit(0)
	}()

	if err := daemon.Start(ctx); err != nil {
		logger.Printf("[ERROR] Thermal watchdog daemon terminated with error: %v", err)
		os.Exit(1)
	}
}
