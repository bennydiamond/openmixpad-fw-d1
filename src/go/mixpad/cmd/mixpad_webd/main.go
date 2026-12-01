// Command mixpad_webd serves the MixPad D1 web control and configuration console
// over HTTP/HTTPS + Server-Sent Events (SSE), backed by the System D-Bus.
package main

import (
	"context"
	"crypto/tls"
	"flag"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strings"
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

func redirectHTTPSHandler(httpsAddr string) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		host := r.Host
		if h, _, err := net.SplitHostPort(host); err == nil {
			host = h
		}
		if host == "" {
			host = "localhost"
		}
		target := "https://" + host
		if httpsAddr != ":443" {
			if _, port, err := net.SplitHostPort(httpsAddr); err == nil && port != "" && port != "443" {
				target += ":" + port
			}
		}
		target += r.URL.RequestURI()
		// Temporary, so that a browser does not remember it: in Recovery Mode the recovery page answers on this port, and a
		// remembered redirect would send the browser to HTTPS before it ever asked the device.
		http.Redirect(w, r, target, http.StatusTemporaryRedirect)
	})
}

func main() {
	buildinfo.ExitIfVersionRequested()
	var (
		bus          = flag.String("bus", "system", "D-Bus to connect to: system|session|<address>")
		tlsAddr      = flag.String("addr", ":443", "Primary HTTPS listen address")
		loopbackAddr = flag.String("loopback-addr", "127.0.0.1:8080", "Loopback-only HTTP listen address for local health/IPC probes (empty disables)")
		alsoPort80   = flag.Bool("port80", true, "Redirect :80 HTTP -> HTTPS when available in Station mode")
		webRoot      = flag.String("webroot", "/oem/www", "Disk directory override for static web assets (falls back to embedded assets)")
		basicAuth    = flag.String("auth", "", "Optional HTTP Basic Auth credentials in user:password format")
		tlsCert      = flag.String("tls-cert", "/userdata/cfg/tls.crt", "Path to TLS certificate PEM file for HTTPS")
		tlsKey       = flag.String("tls-key", "/userdata/cfg/tls.key", "Path to TLS private key PEM file for HTTPS")
		logPath      = flag.String("log-file", "/var/log/messages", "Path to syslog file for /api/logs")
		screenSock   = flag.String("screen-sock", "/tmp/mixpad_screen.sock", "Path to mixpad_drm_view socket")
		stderr       = flag.Bool("stderr", false, "Log to stderr instead of syslog")
	)
	flag.Parse()

	logger := logx.New("mixpad_webd", *stderr)

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	srv, err := webd.New(ctx, webd.Options{
		Bus:          *bus,
		WebRoot:      *webRoot,
		BasicAuth:    *basicAuth,
		LogPath:      *logPath,
		ScreenSock:   *screenSock,
		Log:          logger,
		LoopbackAddr: *loopbackAddr,
	})
	if err != nil {
		logger.Fatalf("init webd: %v", err)
	}
	defer srv.Close()

	cert, fp, err := webd.EnsureTLSCert(*tlsCert, *tlsKey)
	if err != nil {
		logger.Fatalf("init TLS cert: %v", err)
	}
	logger.Printf("notice: TLS cert sha256=%s", fp)

	httpsSrv := newHTTPServer(*tlsAddr, srv.Handler())
	httpsSrv.TLSConfig = &tls.Config{
		Certificates: []tls.Certificate{cert},
		MinVersion:   tls.VersionTLS12,
	}
	lnTLS, err := net.Listen("tcp", *tlsAddr)
	if err != nil {
		logger.Fatalf("listen TLS %s: %v", *tlsAddr, err)
	}
	logger.Printf("notice: listening HTTPS on %s (webroot=%s)", *tlsAddr, *webRoot)
	go func() {
		if err := httpsSrv.ServeTLS(lnTLS, "", ""); err != nil && err != http.ErrServerClosed {
			logger.Printf("error: serve TLS %s: %v", *tlsAddr, err)
		}
	}()

	var loopSrv *http.Server
	if strings.TrimSpace(*loopbackAddr) != "" {
		if lnLoop, err := net.Listen("tcp", *loopbackAddr); err == nil {
			loopSrv = newHTTPServer(*loopbackAddr, srv.Handler())
			logger.Printf("notice: listening loopback HTTP on %s", *loopbackAddr)
			go func() {
				if err := loopSrv.Serve(lnLoop); err != nil && err != http.ErrServerClosed {
					logger.Printf("error: serve loopback %s: %v", *loopbackAddr, err)
				}
			}()
		} else {
			logger.Printf("warning: loopback %s unavailable (%v)", *loopbackAddr, err)
		}
	}

	var httpSrv80 *http.Server
	if *alsoPort80 && *tlsAddr != ":80" {
		if ln80, err := net.Listen("tcp", ":80"); err == nil {
			httpSrv80 = newHTTPServer(":80", redirectHTTPSHandler(*tlsAddr))
			logger.Printf("notice: redirecting :80 -> HTTPS %s", *tlsAddr)
			go func() {
				if err := httpSrv80.Serve(ln80); err != nil && err != http.ErrServerClosed {
					logger.Printf("error: serve :80: %v", err)
				}
			}()
		} else {
			logger.Printf("warning: port :80 unavailable (%v); HTTPS on %s only", err, *tlsAddr)
		}
	}

	<-ctx.Done()
	shutCtx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	_ = httpsSrv.Shutdown(shutCtx)
	if loopSrv != nil {
		_ = loopSrv.Shutdown(shutCtx)
	}
	if httpSrv80 != nil {
		_ = httpSrv80.Shutdown(shutCtx)
	}
}
