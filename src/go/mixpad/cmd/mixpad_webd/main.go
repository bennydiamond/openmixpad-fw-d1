// Command mixpad_webd serves the MixPad D1 web control and configuration console
// over HTTP/HTTPS + Server-Sent Events (SSE), backed by the System D-Bus.
package main

import (
	"context"
	"flag"
	"net"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"mixpad/internal/buildinfo"
	"mixpad/internal/logx"
	"mixpad/internal/webd"
)

func newHTTPServer(addr string, handler http.Handler) *http.Server {
	return &http.Server{
		Addr:              addr,
		Handler:           handler,
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       5 * time.Minute,
		IdleTimeout:       120 * time.Second,
		MaxHeaderBytes:    16 * 1024,
	}
}

func main() {
	buildinfo.ExitIfVersionRequested()
	var (
		bus        = flag.String("bus", "system", "D-Bus to connect to: system|session|<address>")
		addr       = flag.String("addr", ":8080", "Primary HTTP listen address")
		alsoPort80 = flag.Bool("port80", true, "Also listen on :80 when available in Station mode")
		webRoot    = flag.String("webroot", "/oem/www", "Disk directory override for static web assets (falls back to embedded assets)")
		basicAuth  = flag.String("auth", "", "Optional HTTP Basic Auth credentials in user:password format")
		tlsAddr    = flag.String("tls-addr", ":8443", "HTTPS listen address when -tls-cert and -tls-key are provided")
		tlsCert    = flag.String("tls-cert", "", "Path to TLS certificate PEM file for HTTPS")
		tlsKey     = flag.String("tls-key", "", "Path to TLS private key PEM file for HTTPS")
		logPath    = flag.String("log-file", "/var/log/messages", "Path to syslog file for /api/logs")
		screenSock = flag.String("screen-sock", "/tmp/mixpad_screen.sock", "Path to mixpad_drm_view socket")
		stderr     = flag.Bool("stderr", false, "Log to stderr instead of syslog")
	)
	flag.Parse()

	logger := logx.New("mixpad_webd", *stderr)

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	srv, err := webd.New(ctx, webd.Options{
		Bus:        *bus,
		WebRoot:    *webRoot,
		BasicAuth:  *basicAuth,
		LogPath:    *logPath,
		ScreenSock: *screenSock,
		Log:        logger,
	})
	if err != nil {
		logger.Fatalf("init webd: %v", err)
	}
	defer srv.Close()

	httpSrv := newHTTPServer(*addr, srv.Handler())

	ln, err := net.Listen("tcp", *addr)
	if err != nil {
		logger.Fatalf("listen %s: %v", *addr, err)
	}
	logger.Printf("notice: listening on %s (webroot=%s)", *addr, *webRoot)
	go func() {
		if err := httpSrv.Serve(ln); err != nil && err != http.ErrServerClosed {
			logger.Printf("error: serve %s: %v", *addr, err)
		}
	}()

	var httpSrv80 *http.Server
	if *alsoPort80 && *addr != ":80" {
		if ln80, err := net.Listen("tcp", ":80"); err == nil {
			httpSrv80 = newHTTPServer(":80", srv.Handler())
			logger.Printf("notice: listening on :80")
			go func() {
				if err := httpSrv80.Serve(ln80); err != nil && err != http.ErrServerClosed {
					logger.Printf("error: serve :80: %v", err)
				}
			}()
		} else {
			logger.Printf("warning: port :80 unavailable (%v); serving on %s only", err, *addr)
		}
	}

	var httpsSrv *http.Server
	if *tlsCert != "" && *tlsKey != "" {
		if lnTLS, err := net.Listen("tcp", *tlsAddr); err == nil {
			httpsSrv = newHTTPServer(*tlsAddr, srv.Handler())
			logger.Printf("notice: listening TLS on %s", *tlsAddr)
			go func() {
				if err := httpsSrv.ServeTLS(lnTLS, *tlsCert, *tlsKey); err != nil && err != http.ErrServerClosed {
					logger.Printf("error: serve TLS %s: %v", *tlsAddr, err)
				}
			}()
		} else {
			logger.Printf("warning: TLS port %s unavailable (%v)", *tlsAddr, err)
		}
	}

	<-ctx.Done()
	shutCtx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	_ = httpSrv.Shutdown(shutCtx)
	if httpSrv80 != nil {
		_ = httpSrv80.Shutdown(shutCtx)
	}
	if httpsSrv != nil {
		_ = httpsSrv.Shutdown(shutCtx)
	}
}
