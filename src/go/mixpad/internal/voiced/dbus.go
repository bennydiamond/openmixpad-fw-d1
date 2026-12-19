package voiced

import (
	"context"
	"encoding/json"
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
	if cfg.OnWakeChime == nil {
		cfg.OnWakeChime = PlayWakeChime
	}
	d.srv = NewVoiceServer(cfg)
	d.srv.cfg.OnState = func(_ StatusSnapshot) {
		if d.svc != nil {
			d.svc.Notify()
		}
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
				d.syncWakeLoop(st)
			})
		},
	}
	return d
}

// Run starts the Wyoming TCP listener and D-Bus service until ctx is cancelled.
func (d *Daemon) Run(ctx context.Context) error {
	defer d.syncWakeLoop(VoiceSettings{})
	go d.svc.Run(ctx)
	return d.srv.Listen(ctx)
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
	return VoiceSettings{
		Enabled:         v["enabled"] == "true",
		WakeWord:        ww,
		Sensitivity:     sens,
		VADSilenceMs:    vad,
		Volume:          vol,
		Chime:           v["chime"] != "false",
		FollowNightMode: v["follow_night_mode"] != "false",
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
	return map[string]dbus.Variant{
		"Enabled":     dbus.MakeVariant(st.Enabled),
		"State":       dbus.MakeVariant(string(st.State)),
		"HAConnected": dbus.MakeVariant(st.HAConnected),
	}
}
