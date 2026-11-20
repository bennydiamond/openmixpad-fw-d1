// mixpad_uid - User interface & navigation coordinator daemon on D-Bus (org.mixpad.UI).
// Coordinates remote navigation (TCP, Web, D-Bus, button gestures) and pipes to Flutter UI.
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
	"mixpad/internal/logx"
	"mixpad/internal/uid"
)

func main() {
	buildinfo.ExitIfVersionRequested()
	tcpAddr := flag.String("tcp", "127.0.0.1:9090", "TCP remote control listen address (loopback-only by default)")
	unixSock := flag.String("socket", uid.UnixSocket, "Unix domain socket path for Flutter UI IPC")
	bus := flag.String("bus", "system", "D-Bus bus to use: system|session")
	lock := flag.String("lock", "/var/run/mixpad_uid.lock", "single-instance lock file")
	listenButton := flag.Bool("listen-button", false, "bind physical button gestures to UI navigation")
	stderr := flag.Bool("stderr", false, "log to stderr instead of syslog")
	flag.Parse()

	logger := logx.New("mixpad_uid", *stderr)

	lf, err := os.OpenFile(*lock, os.O_CREATE|os.O_RDWR, 0644)
	if err != nil {
		logger.Fatalf("lock file: %v", err)
	}
	if err := syscall.Flock(int(lf.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		logger.Fatalf("another mixpad_uid is already running")
	}

	var svc *busutil.Service
	onChange, onNavigated, onClicked := uid.BusHooks(func() *busutil.Service { return svc })

	d := uid.New(uid.Options{
		TCPAddr:      *tcpAddr,
		UnixPath:     *unixSock,
		ListenButton: *listenButton,
		Log:          logger,
		OnChange:     onChange,
		OnNavigated:  onNavigated,
		OnClicked:    onClicked,
	})

	svc = uid.NewService(d, *bus, logger)

	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer cancel()

	go svc.Run(ctx)
	d.Run(ctx)
	fmt.Fprintln(os.Stderr, "mixpad_uid: stopped")
}
