package configd

import (
	"context"
	"fmt"
	"log"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/logx"
)

// FetchNamespace queries org.mixpad.Config.GetNamespace over a transient D-Bus
// connection (used during daemon startup before its own service loop is up).
func FetchNamespace(bus string, namespace string) (map[string]string, bool) {
	var conn *dbus.Conn
	var err error
	if bus == "session" {
		conn, err = dbus.ConnectSessionBus()
	} else {
		conn, err = dbus.ConnectSystemBus()
	}
	if err != nil {
		return nil, false
	}
	defer conn.Close()
	return FetchNamespaceConn(conn, namespace)
}

// FetchNamespaceConn queries org.mixpad.Config.GetNamespace using an existing connection.
func FetchNamespaceConn(conn *dbus.Conn, namespace string) (map[string]string, bool) {
	if conn == nil {
		return nil, false
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	var owned bool
	if err := conn.BusObject().CallWithContext(ctx, "org.freedesktop.DBus.NameHasOwner", 0, BusName).Store(&owned); err != nil || !owned {
		return nil, false
	}
	var values map[string]string
	if err := conn.Object(BusName, Path).CallWithContext(ctx, Iface+".GetNamespace", 0, namespace).Store(&values); err != nil {
		return nil, false
	}
	return values, true
}

// FlushConn asks org.mixpad.Config to immediately flush any debounced writes to disk.
func FlushConn(conn *dbus.Conn) error {
	if conn == nil {
		return fmt.Errorf("dbus connection unavailable")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	var ok bool
	if err := conn.Object(BusName, Path).CallWithContext(ctx, Iface+".Flush", 0).Store(&ok); err != nil {
		return err
	}
	if !ok {
		return fmt.Errorf("configd flush returned false")
	}
	return nil
}

// WatchNamespace subscribes a client daemon's D-Bus connection to
// org.mixpad.Config.NamespaceChanged and NameOwnerChanged for org.mixpad.Config.
// Whenever mixpad_configd starts/restarts or broadcasts NamespaceChanged for
// the given namespace, apply(values, isInitialSync) is invoked.
func WatchNamespace(conn *dbus.Conn, namespace string, logger *log.Logger, apply func(values map[string]string, fromSync bool)) error {
	rules := [][]dbus.MatchOption{
		{dbus.WithMatchSender("org.freedesktop.DBus"), dbus.WithMatchInterface("org.freedesktop.DBus"), dbus.WithMatchMember("NameOwnerChanged"), dbus.WithMatchArg(0, BusName)},
		{dbus.WithMatchSender(BusName), dbus.WithMatchObjectPath(Path), dbus.WithMatchInterface(Iface), dbus.WithMatchMember("NamespaceChanged")},
	}
	for _, r := range rules {
		if err := conn.AddMatchSignal(r...); err != nil {
			return err
		}
	}

	sigCh := make(chan *dbus.Signal, 16)
	conn.Signal(sigCh)
	go func() {
		for {
			select {
			case <-conn.Context().Done():
				conn.RemoveSignal(sigCh)
				return
			case sig := <-sigCh:
				if sig == nil {
					continue
				}
				switch sig.Name {
				case "org.freedesktop.DBus.NameOwnerChanged":
					if len(sig.Body) == 3 {
						name, _ := sig.Body[0].(string)
						newOwner, _ := sig.Body[2].(string)
						if name == BusName && newOwner != "" {
							if sysVals, ok := FetchNamespaceConn(conn, "syslog"); ok {
								logx.SetMaxSeverity(sysVals["max_severity"])
							}
							if vals, ok := FetchNamespaceConn(conn, namespace); ok {
								apply(vals, true)
							}
						}
					}
				case Iface + ".NamespaceChanged":
					if len(sig.Body) == 2 {
						ns, _ := sig.Body[0].(string)
						vals, _ := sig.Body[1].(map[string]string)
						if ns == "syslog" && len(vals) > 0 {
							logx.SetMaxSeverity(vals["max_severity"])
						}
						if ns == namespace && len(vals) > 0 {
							apply(vals, false)
						}
					}
				}
			}
		}
	}()

	// Initial pull if org.mixpad.Config is already running on the bus.
	go func() {
		if sysVals, ok := FetchNamespaceConn(conn, "syslog"); ok {
			logx.SetMaxSeverity(sysVals["max_severity"])
		}
		if vals, ok := FetchNamespaceConn(conn, namespace); ok {
			apply(vals, true)
		}
	}()
	return nil
}

