// Package busutil implements the shared D-Bus plumbing for the MixPad daemons:
// connection management with reconnect, org.freedesktop.DBus.Properties with
// batched PropertiesChanged, the org.mixpad.*.StateChanged full-state signal,
// introspection, and the Properties-based initial-sync protocol described in
// docs/architecture/dbus_daemons_and_ipc.md.
package busutil

import (
	"context"
	"fmt"
	"log"
	"sync"
	"time"

	"github.com/godbus/dbus/v5"
)

const (
	propsIface = "org.freedesktop.DBus.Properties"
	introIface = "org.freedesktop.DBus.Introspectable"
)

// Err builds an org.mixpad.Error.<kind> D-Bus error.
func Err(kind, format string, a ...any) *dbus.Error {
	return dbus.NewError("org.mixpad.Error."+kind, []any{fmt.Sprintf(format, a...)})
}

// Service describes one exported object (bus name + path + interface).
type Service struct {
	Bus      string // "system" or "session"
	Name     string // well-known bus name
	Path     dbus.ObjectPath
	Iface    string
	XML      string // <interface> element(s) for Iface (standard interfaces are added automatically)
	Methods  any    // object whose exported methods implement Iface
	Writable map[string]bool
	Volatile map[string]bool // properties whose change must not trigger StateChanged

	// Snapshot returns every property as a concrete-typed variant. Must be goroutine-safe.
	Snapshot func() map[string]dbus.Variant
	// Set validates and applies a (possibly multi-property) update atomically.
	Set func(map[string]dbus.Variant) *dbus.Error
	// OnReady initializes each connection; an error closes it and triggers reconnect.
	OnReady func(conn *dbus.Conn) error

	Log *log.Logger

	mu     sync.Mutex
	conn   *dbus.Conn
	last   map[string]dbus.Variant
	notify chan struct{}
	full   chan struct{}
	once   sync.Once
}

func (s *Service) init() {
	s.once.Do(func() {
		s.notify = make(chan struct{}, 1)
		s.full = make(chan struct{}, 1)
		s.last = map[string]dbus.Variant{}
	})
}

// Conn returns the current connection (nil while disconnected).
func (s *Service) Conn() *dbus.Conn {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.conn
}

// Notify requests emission of changed properties (coalesced, non-blocking).
func (s *Service) Notify() {
	s.init()
	select {
	case s.notify <- struct{}{}:
	default:
	}
}

// EmitFull requests a complete PropertiesChanged + StateChanged broadcast.
func (s *Service) EmitFull() {
	s.init()
	select {
	case s.full <- struct{}{}:
	default:
	}
}

// EmitSignal emits an interface signal (e.g. "Action") if connected.
func (s *Service) EmitSignal(member string, args ...any) {
	if c := s.Conn(); c != nil {
		if err := c.Emit(s.Path, s.Iface+"."+member, args...); err != nil {
			s.logf("emit %s: %v", member, err)
		}
	}
}

func (s *Service) logf(f string, a ...any) {
	if s.Log != nil {
		s.Log.Printf(f, a...)
	}
}

func (s *Service) connect() (*dbus.Conn, error) {
	var c *dbus.Conn
	var err error
	if s.Bus == "session" {
		c, err = dbus.ConnectSessionBus()
	} else {
		c, err = dbus.ConnectSystemBus()
	}
	if err != nil {
		return nil, err
	}
	if err := c.Export(&propsObj{s}, s.Path, propsIface); err != nil {
		c.Close()
		return nil, err
	}
	if err := c.Export(&introObj{s}, s.Path, introIface); err != nil {
		c.Close()
		return nil, err
	}
	if err := c.Export(s.Methods, s.Path, s.Iface); err != nil {
		c.Close()
		return nil, err
	}
	reply, err := c.RequestName(s.Name, dbus.NameFlagDoNotQueue)
	if err != nil {
		c.Close()
		return nil, err
	}
	if reply != dbus.RequestNameReplyPrimaryOwner {
		c.Close()
		return nil, fmt.Errorf("bus name %s already owned", s.Name)
	}
	return c, nil
}

// Run keeps the service on the bus until ctx is cancelled, reconnecting with
// back-off if the bus goes away, and re-announcing the full state each time.
func (s *Service) Run(ctx context.Context) {
	s.init()
	backoff := time.Second
	for ctx.Err() == nil {
		c, err := s.connect()
		if err != nil {
			s.logf("bus connect: %v (retry in %v)", err, backoff)
			select {
			case <-ctx.Done():
				return
			case <-time.After(backoff):
			}
			if backoff < 30*time.Second {
				backoff *= 2
			}
			continue
		}
		backoff = time.Second
		s.mu.Lock()
		s.conn = c
		s.last = map[string]dbus.Variant{}
		s.mu.Unlock()
		s.logf("on %s bus as %s", s.Bus, s.Name)
		if s.OnReady != nil {
			if err := s.OnReady(c); err != nil {
				s.logf("initialize D-Bus connection: %v (retry in %v)", err, backoff)
				s.mu.Lock()
				s.conn = nil
				s.mu.Unlock()
				c.Close()
				select {
				case <-ctx.Done():
					return
				case <-time.After(backoff):
				}
				if backoff < 30*time.Second {
					backoff *= 2
				}
				continue
			}
		}
		s.emit(c, true)
		s.pump(ctx, c)
		s.mu.Lock()
		s.conn = nil
		s.mu.Unlock()
		c.Close()
	}
}

func (s *Service) pump(ctx context.Context, c *dbus.Conn) {
	for {
		select {
		case <-ctx.Done():
			return
		case <-c.Context().Done():
			s.logf("bus connection lost")
			return
		case <-s.full:
			s.emit(c, true)
		case <-s.notify:
			s.emit(c, false)
		}
	}
}

func (s *Service) emit(c *dbus.Conn, full bool) {
	snap := s.Snapshot()
	changed := map[string]dbus.Variant{}
	s.mu.Lock()
	for k, v := range snap {
		if old, ok := s.last[k]; full || !ok || old.Value() != v.Value() {
			changed[k] = v
		}
	}
	s.last = snap
	s.mu.Unlock()
	if len(changed) == 0 {
		return
	}
	if err := c.Emit(s.Path, propsIface+".PropertiesChanged", s.Iface, changed, []string{}); err != nil {
		s.logf("emit PropertiesChanged: %v", err)
		return
	}
	state := full
	for k := range changed {
		if !s.Volatile[k] {
			state = true
		}
	}
	if state {
		if err := c.Emit(s.Path, s.Iface+".StateChanged", snap); err != nil {
			s.logf("emit StateChanged: %v", err)
		}
	}
}

// propsObj implements org.freedesktop.DBus.Properties.
type propsObj struct{ s *Service }

func (p *propsObj) check(iface string) *dbus.Error {
	if iface != p.s.Iface {
		return dbus.NewError("org.freedesktop.DBus.Error.UnknownInterface", []any{iface})
	}
	return nil
}

func (p *propsObj) Get(iface, name string) (dbus.Variant, *dbus.Error) {
	if e := p.check(iface); e != nil {
		return dbus.Variant{}, e
	}
	v, ok := p.s.Snapshot()[name]
	if !ok {
		return dbus.Variant{}, dbus.NewError("org.freedesktop.DBus.Error.UnknownProperty", []any{name})
	}
	return v, nil
}

func (p *propsObj) GetAll(iface string) (map[string]dbus.Variant, *dbus.Error) {
	if e := p.check(iface); e != nil {
		return nil, e
	}
	return p.s.Snapshot(), nil
}

func (p *propsObj) Set(iface, name string, value dbus.Variant) *dbus.Error {
	if e := p.check(iface); e != nil {
		return e
	}
	if _, ok := p.s.Snapshot()[name]; !ok {
		return dbus.NewError("org.freedesktop.DBus.Error.UnknownProperty", []any{name})
	}
	if !p.s.Writable[name] {
		return dbus.NewError("org.freedesktop.DBus.Error.PropertyReadOnly", []any{name})
	}
	return p.s.Set(map[string]dbus.Variant{name: value})
}

// introObj implements org.freedesktop.DBus.Introspectable.
type introObj struct{ s *Service }

const stdIntrospect = `<interface name="org.freedesktop.DBus.Introspectable"><method name="Introspect"><arg name="xml" type="s" direction="out"/></method></interface>
<interface name="org.freedesktop.DBus.Properties">
<method name="Get"><arg name="interface" type="s" direction="in"/><arg name="name" type="s" direction="in"/><arg name="value" type="v" direction="out"/></method>
<method name="GetAll"><arg name="interface" type="s" direction="in"/><arg name="properties" type="a{sv}" direction="out"/></method>
<method name="Set"><arg name="interface" type="s" direction="in"/><arg name="name" type="s" direction="in"/><arg name="value" type="v" direction="in"/></method>
<signal name="PropertiesChanged"><arg name="interface" type="s"/><arg name="changed_properties" type="a{sv}"/><arg name="invalidated_properties" type="as"/></signal>
</interface>`

func (i *introObj) Introspect() (string, *dbus.Error) {
	return `<!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
<node>` + i.s.XML + stdIntrospect + `</node>`, nil
}
