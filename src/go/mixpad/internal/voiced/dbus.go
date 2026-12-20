package voiced

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"os/exec"
	"strconv"
	"sync"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/busutil"
	"mixpad/internal/configd"
)

const (
	BusName = "org.mixpad.Voice"
	Path    = dbus.ObjectPath("/org/mixpad/Voice")
	Iface   = "org.mixpad.Voice"
)

const introspectXML = `<node>
  <interface name="org.mixpad.Voice">
    <method name="GetState">
      <arg name="state" type="s" direction="out"/>
    </method>
    <method name="TriggerWake">
      <arg name="ok" type="b" direction="out"/>
    </method>
    <property name="Enabled" type="b" access="read"/>
    <property name="State" type="s" access="read"/>
    <property name="HAConnected" type="b" access="read"/>
    <property name="AmplitudeRMS" type="d" access="read"/>
    <property name="ListenPort" type="u" access="read"/>
  </interface>
</node>`

type dbusAPI struct {
	d *Daemon
}

func (a *dbusAPI) GetState() (string, *dbus.Error) {
	b, _ := json.Marshal(a.d.srv.Status())
	return string(b), nil
}

func (a *dbusAPI) TriggerWake() (bool, *dbus.Error) {
	return a.d.srv.Status().Enabled, nil
}

// Daemon binds VoiceServer to D-Bus (org.mixpad.Voice) and configd ("voice" namespace).
type Daemon struct {
	srv          *VoiceServer
	svc          *busutil.Service
	log          *log.Logger
	wakeMu       sync.Mutex
	wakeCancel   context.CancelFunc
	wakeWord     string
	threshold    float64
	vadSilenceMs int

	listenMu     sync.Mutex
	listenCancel context.CancelFunc
	listenPort   int
	parentCtx    context.Context
}

// NewDaemon creates a Daemon on the given D-Bus ("system" or "session").
func NewDaemon(cfg Config, bus string, l *log.Logger) *Daemon {
	d := &Daemon{log: l}
	var sysConn *dbus.Conn
	if cfg.OnPauseMedia == nil {
		cfg.OnPauseMedia = func(paused bool) {
			if sysConn == nil {
				return
			}
			action := "resume"
			if paused {
				action = "pause"
			}
			payload, _ := json.Marshal(map[string]string{"action": action})
			obj := sysConn.Object("org.mixpad.UI", dbus.ObjectPath("/org/mixpad/UI"))
			var out string
			_ = obj.Call("org.mixpad.UI.MediaControl", 0, string(payload)).Store(&out)
		}
	}
	if cfg.OnDuckMedia == nil {
		cfg.OnDuckMedia = func(ducked bool) {
			if sysConn == nil {
				return
			}
			action := "unduck"
			if ducked {
				action = "duck"
			}
			payload, _ := json.Marshal(map[string]string{"action": action})
			obj := sysConn.Object("org.mixpad.UI", dbus.ObjectPath("/org/mixpad/UI"))
			var out string
			_ = obj.Call("org.mixpad.UI.MediaControl", 0, string(payload)).Store(&out)
		}
	}
	if cfg.OnWakeChime == nil {
		cfg.OnWakeChime = PlayWakeChime
	}
	d.srv = NewVoiceServer(cfg)
	var notifyMu sync.Mutex
	var lastNotify time.Time
	var lastState SessionState
	var lastEnabled, lastHA bool
	d.srv.cfg.OnState = func(snap StatusSnapshot) {
		if d.svc == nil {
			return
		}
		now := time.Now()
		notifyMu.Lock()
		changed := snap.State != lastState || snap.Enabled != lastEnabled || snap.HAConnected != lastHA
		if !changed && now.Sub(lastNotify) < 40*time.Millisecond {
			notifyMu.Unlock()
			return
		}
		lastState, lastEnabled, lastHA = snap.State, snap.Enabled, snap.HAConnected
		lastNotify = now
		notifyMu.Unlock()
		d.svc.Notify()
	}
	d.svc = &busutil.Service{
		Bus:      bus,
		Name:     BusName,
		Path:     Path,
		Iface:    Iface,
		XML:      introspectXML,
		Methods:  &dbusAPI{d},
		Snapshot: d.snapshot,
		Log:      l,
		OnReady: func(conn *dbus.Conn) error {
			sysConn = conn
			return configd.WatchNamespace(conn, "voice", l, func(v map[string]string, _ bool) {
				st := parseVoiceSettings(v)
				d.srv.UpdateSettings(st)
				d.syncListener(st.Port)
				d.syncWakeLoop(st)
			})
		},
	}
	return d
}

// Run starts the Wyoming TCP listener, mDNS responder, and D-Bus service until ctx is cancelled.
func (d *Daemon) Run(ctx context.Context) error {
	d.listenMu.Lock()
	d.parentCtx = ctx
	d.listenMu.Unlock()
	d.syncListener(10700)
	defer d.stopListener()
	defer d.syncWakeLoop(VoiceSettings{})
	go d.svc.Run(ctx)
	<-ctx.Done()
	return nil
}

func (d *Daemon) stopListener() {
	d.listenMu.Lock()
	if d.listenCancel != nil {
		d.listenCancel()
		d.listenCancel = nil
	}
	d.listenMu.Unlock()
}

func (d *Daemon) syncListener(port int) {
	if port < 1024 || port > 65535 {
		port = 10700
	}
	d.listenMu.Lock()
	parent := d.parentCtx
	if parent == nil || parent.Err() != nil {
		d.listenMu.Unlock()
		return
	}
	if d.listenCancel != nil && d.listenPort == port {
		d.listenMu.Unlock()
		return
	}
	if d.listenCancel != nil {
		d.listenCancel()
		d.listenCancel = nil
	}
	lctx, cancel := context.WithCancel(parent)
	d.listenCancel = cancel
	d.listenPort = port
	d.muPortNotify()
	d.listenMu.Unlock()

	d.srv.mu.Lock()
	d.srv.cfg.ListenAddr = fmt.Sprintf(":%d", port)
	d.srv.mu.Unlock()

	ready := make(chan struct{})
	go func() {
		if err := d.srv.ListenReady(lctx, ready); err != nil && lctx.Err() == nil && d.log != nil {
			d.log.Printf("voiced listen :%d: %v", port, err)
		}
	}()
	go func() {
		select {
		case <-ready:
			RunWyomingMDNS(lctx, d.srv.cfg.Name, port, d.log)
		case <-lctx.Done():
		}
	}()
}

func (d *Daemon) muPortNotify() {
	if d.svc != nil {
		go d.svc.Notify()
	}
}

func parseVoiceSettings(v map[string]string) VoiceSettings {
	sens, err := strconv.ParseFloat(v["sensitivity"], 64)
	if err != nil {
		sens = 0.5
	}
	vad, err := strconv.Atoi(v["vad_silence_ms"])
	if err != nil || vad < 500 || vad > 3000 {
		vad = 1200
	}
	vol, err := strconv.Atoi(v["volume"])
	if err != nil || vol < 0 || vol > 100 {
		vol = 80
	}
	ww := v["wake_word"]
	if ww == "" {
		ww = "okay_nabu"
	}
	port, err := strconv.Atoi(v["port"])
	if err != nil || port < 1024 || port > 65535 {
		port = 10700
	}
	return VoiceSettings{
		Enabled:         v["enabled"] == "true",
		WakeWord:        ww,
		Sensitivity:     sens,
		VADSilenceMs:    vad,
		Volume:          vol,
		Chime:           v["chime"] != "false",
		FollowNightMode: v["follow_night_mode"] != "false",
		DuckMedia:       v["duck_media"] != "false",
		Port:            port,
	}
}

func (d *Daemon) syncWakeLoop(st VoiceSettings) {
	wakeWord := st.WakeWord
	if wakeWord == "" {
		wakeWord = "okay_nabu"
	}
	thresh := SensitivityToCutoff(st.Sensitivity)
	vadMs := st.VADSilenceMs
	if vadMs < 500 || vadMs > 3000 {
		vadMs = 1200
	}

	d.wakeMu.Lock()
	if !st.Enabled {
		if d.wakeCancel != nil {
			d.wakeCancel()
			d.wakeCancel = nil
		}
		d.wakeMu.Unlock()
		return
	}
	if d.wakeCancel != nil && d.wakeWord == wakeWord && d.threshold == thresh && d.vadSilenceMs == vadMs {
		d.wakeMu.Unlock()
		return
	}
	if d.wakeCancel != nil {
		d.wakeCancel()
		d.wakeCancel = nil
	}
	wctx, cancel := context.WithCancel(context.Background())
	d.wakeCancel = cancel
	d.wakeWord = wakeWord
	d.threshold = thresh
	d.vadSilenceMs = vadMs
	d.wakeMu.Unlock()

	modelPath := ResolveWakeModel(wakeWord, "/userdata/wakewords", "/oem/wakewords")
	go func() {
		for wctx.Err() == nil {
			mc := exec.CommandContext(wctx, "/oem/mixpad_mic_stream", "--stdout")
			pcmOut, err := mc.StdoutPipe()
			if err != nil {
				d.log.Printf("voiced mic pipe: %v", err)
				return
			}
			if err := mc.Start(); err != nil {
				d.log.Printf("voiced mic start: %v", err)
				time.Sleep(3 * time.Second)
				continue
			}
			det := &SubprocessWakeDetector{
				Binary:    "/oem/mixpad_wakeword",
				ModelPath: modelPath,
				Threshold: thresh,
			}
			_ = d.srv.RunWakeLoop(wctx, pcmOut, det, time.Duration(vadMs)*time.Millisecond)
			_ = mc.Wait()
			if wctx.Err() == nil {
				time.Sleep(1 * time.Second)
			}
		}
	}()
}

func (d *Daemon) snapshot() map[string]dbus.Variant {
	st := d.srv.Status()
	d.listenMu.Lock()
	port := d.listenPort
	d.listenMu.Unlock()
	if port <= 0 {
		port = 10700
	}
	return map[string]dbus.Variant{
		"Enabled":      dbus.MakeVariant(st.Enabled),
		"State":        dbus.MakeVariant(string(st.State)),
		"HAConnected":  dbus.MakeVariant(st.HAConnected),
		"AmplitudeRMS": dbus.MakeVariant(st.AmplitudeRMS),
		"ListenPort":   dbus.MakeVariant(uint32(port)),
	}
}
