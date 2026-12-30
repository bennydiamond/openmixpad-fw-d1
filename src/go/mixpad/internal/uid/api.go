package uid

import (
	"encoding/json"
	"log"
	"net/http"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/busutil"
	"mixpad/internal/configd"
)

const introspectXML = `<interface name="org.mixpad.UI">
	<method name="Navigate">
		<arg name="command" type="s" direction="in"/>
		<arg name="ok" type="b" direction="out"/>
	</method>
	<method name="Click">
		<arg name="x" type="i" direction="in"/>
		<arg name="y" type="i" direction="in"/>
		<arg name="ok" type="b" direction="out"/>
	</method>
	<method name="SetHAStatus">
		<arg name="associated" type="b" direction="in"/>
		<arg name="connected" type="b" direction="in"/>
		<arg name="ok" type="b" direction="out"/>
	</method>
	<method name="SetEntityStates">
		<arg name="entities_json" type="s" direction="in"/>
		<arg name="ok" type="b" direction="out"/>
	</method>
	<method name="SetMediaState">
		<arg name="volume_pct" type="u" direction="in"/>
		<arg name="muted" type="b" direction="in"/>
		<arg name="video_active" type="b" direction="in"/>
		<arg name="ok" type="b" direction="out"/>
	</method>
	<method name="GetMediaStatus">
		<arg name="status_json" type="s" direction="out"/>
	</method>
	<method name="MediaControl">
		<arg name="cmd_json" type="s" direction="in"/>
		<arg name="status_json" type="s" direction="out"/>
	</method>
	<method name="SetPage">
		<arg name="page" type="u" direction="in"/>
		<arg name="ok" type="b" direction="out"/>
	</method>
	<method name="PreviewWidget">
		<arg name="slot_json" type="s" direction="in"/>
		<arg name="entities_json" type="s" direction="in"/>
		<arg name="ok" type="b" direction="out"/>
	</method>
	<method name="GetState">
		<arg name="state" type="a{sv}" direction="out"/>
	</method>
	<method name="Reboot">
		<arg name="ok" type="b" direction="out"/>
	</method>
	<method name="HAActionResult">
		<arg name="req_id" type="s" direction="in"/>
		<arg name="ok" type="b" direction="in"/>
		<arg name="error" type="s" direction="in"/>
	</method>
	<method name="HANotify">
		<arg name="payload" type="s" direction="in"/>
	</method>
	<method name="HANotifyClear">
		<arg name="tag" type="s" direction="in"/>
	</method>
	<method name="SetUpdateNotice">
		<arg name="version" type="s" direction="in"/>
	</method>
	<method name="ResetUpdateNotice"/>
	<method name="BLEImprovIdentify">
		<arg name="duration_ms" type="u" direction="in"/>
		<arg name="ok" type="b" direction="out"/>
	</method>
	<signal name="Navigated">
		<arg name="command" type="s"/>
	</signal>
	<signal name="Clicked">
		<arg name="x" type="i"/>
		<arg name="y" type="i"/>
	</signal>
	<signal name="MediaVolumeRequested">
		<arg name="action" type="s"/>
		<arg name="volume_pct" type="u"/>
		<arg name="muted" type="b"/>
	</signal>
	<signal name="CameraStreamRequested">
		<arg name="entity_id" type="s"/>
	</signal>
	<signal name="HAActionRequested">
		<arg name="req_id" type="s"/>
		<arg name="entity_id" type="s"/>
		<arg name="service" type="s"/>
		<arg name="data_json" type="s"/>
	</signal>
	<signal name="MediaStateChanged">
		<arg name="status_json" type="s"/>
	</signal>
	<signal name="HANotificationEvent">
		<arg name="tag" type="s"/>
		<arg name="action" type="s"/>
		<arg name="severity" type="s"/>
	</signal>
	<signal name="HANotificationStateChanged">
		<arg name="active" type="i"/>
		<arg name="critical" type="i"/>
	</signal>
	<property name="CurrentPage" type="u" access="readwrite"/>
	<property name="NotificationsOpen" type="b" access="read"/>
	<property name="SettingsOpen" type="b" access="read"/>
	<property name="ListenButton" type="b" access="readwrite"/>
	<property name="ConnectedClients" type="i" access="read"/>
	<property name="EntityName" type="s" access="readwrite"/>
	<property name="UIReady" type="b" access="read"/>
</interface>`

// API exposes the org.mixpad.UI D-Bus methods.
type API struct {
	d *Daemon
}

func (a *API) Navigate(cmd string) (bool, *dbus.Error) {
	if err := a.d.Navigate(cmd); err != nil {
		return false, busutil.Err("InvalidArgument", "%v", err)
	}
	return true, nil
}

func (a *API) Click(x, y int32) (bool, *dbus.Error) {
	if err := a.d.Click(x, y); err != nil {
		return false, busutil.Err("InvalidArgument", "%v", err)
	}
	return true, nil
}

func (a *API) LongPress(x, y int32) (bool, *dbus.Error) {
	if err := a.d.LongPress(x, y); err != nil {
		return false, busutil.Err("InvalidArgument", "%v", err)
	}
	return true, nil
}

func (a *API) SetHAStatus(associated, connected bool) (bool, *dbus.Error) {
	a.d.SetHAStatus(associated, connected)
	return true, nil
}

func (a *API) SetEntityStates(entitiesJSON string) (bool, *dbus.Error) {
	a.d.SetEntityStates(entitiesJSON)
	return true, nil
}

func (a *API) SetMediaState(volumePct uint32, muted, videoActive bool) (bool, *dbus.Error) {
	a.d.SetMediaState(volumePct, muted, videoActive)
	return true, nil
}

func (a *API) GetMediaStatus() (string, *dbus.Error) {
	return a.d.GetMediaStatusJSON(), nil
}

func (a *API) MediaControl(cmdJSON string) (string, *dbus.Error) {
	out, err := a.d.MediaControlJSON(cmdJSON)
	if err != nil {
		return "", busutil.Err("InvalidArgument", "%v", err)
	}
	return out, nil
}

func (a *API) SetPage(page uint32) (bool, *dbus.Error) {
	if err := a.d.SetPage(page); err != nil {
		return false, busutil.Err("InvalidArgument", "%v", err)
	}
	return true, nil
}

// PreviewWidget asks the UI to draw a draft widget offscreen, with the state of its entity; an empty slot deletes the picture.
func (a *API) PreviewWidget(slotJSON, entitiesJSON string) (bool, *dbus.Error) {
	if err := a.d.PreviewWidget(slotJSON, entitiesJSON); err != nil {
		return false, busutil.Err("InvalidArgument", "%v", err)
	}
	return true, nil
}

func (a *API) GetState() (map[string]dbus.Variant, *dbus.Error) {
	return a.d.Snapshot(), nil
}

func (a *API) Reboot() (bool, *dbus.Error) {
	if err := a.d.Reboot(); err != nil {
		return false, busutil.Err("Failed", "%v", err)
	}
	return true, nil
}

// HAActionResult forwards the outcome of a ha_action call back to UI clients.
func (a *API) HAActionResult(reqID string, ok bool, errMsg string) *dbus.Error {
	a.d.SendHAActionResult(reqID, ok, errMsg)
	return nil
}

// HANotify queues a volatile Home Assistant notification in RAM and broadcasts it to UI clients.
func (a *API) HANotify(payload string) *dbus.Error {
	a.d.HandleHANotify(payload)
	return nil
}

// SetUpdateNotice sets the drawer's notice of a new release; an empty version removes it.
func (a *API) SetUpdateNotice(version string) *dbus.Error {
	a.d.SetUpdateNotice(version)
	return nil
}

// ResetUpdateNotice removes the notice of a new release and forgets its dismissal.
func (a *API) ResetUpdateNotice() *dbus.Error {
	a.d.ResetUpdateNotice()
	return nil
}

// HANotifyClear clears volatile notifications matching tag (or all when tag is empty).
func (a *API) HANotifyClear(tag string) *dbus.Error {
	a.d.HandleHANotifyClear(tag)
	return nil
}

// BLEImprovIdentify wakes the display, plays a loud identify chime, and shows the identify cue for duration_ms.
func (a *API) BLEImprovIdentify(durationMs uint32) (bool, *dbus.Error) {
	a.d.BLEImprovIdentify(durationMs)
	return true, nil
}

// NewService builds the busutil.Service for org.mixpad.UI.
func NewService(d *Daemon, busType string, logger *log.Logger) *busutil.Service {
	api := &API{d: d}

	svc := &busutil.Service{
		Bus:      busType,
		Name:     BusName,
		Path:     Path,
		Iface:    Iface,
		XML:      introspectXML,
		Methods:  api,
		Writable: map[string]bool{"ListenButton": true, "CurrentPage": true, "EntityName": true},
		Snapshot: d.Snapshot,
		Set: func(props map[string]dbus.Variant) *dbus.Error {
			for k, v := range props {
				if err := d.SetProperty(k, v.Value()); err != nil {
					return busutil.Err("InvalidArgument", "%v", err)
				}
			}
			return nil
		},
		OnReady: func(conn *dbus.Conn) error {
			d.SetConn(conn)

			// Watch configd for dimmer entity name, mode, and icon updates
			go func() {
				_ = configd.WatchNamespace(conn, "dimmer", logger, func(values map[string]string, fromSync bool) {
					if n, ok := values["name"]; ok && n != "" {
						d.SetEntityName(n)
					}
					if m, ok := values["mode"]; ok {
						d.SetMode(m)
					}
					if svg, ok := values["icon_svg"]; ok {
						d.SetIconSVG(svg)
					}
					if rawDP, ok := values["double_press_brightness"]; ok && rawDP != "" {
						if v, err := strconv.Atoi(rawDP); err == nil {
							d.SetDoublePressBrightness(v)
						}
					}
				})
			}()

			// Watch configd for the LCD's language, and for the Home Assistant instance's language it follows by default
			go func() {
				_ = configd.WatchNamespace(conn, "locale", logger, func(values map[string]string, fromSync bool) {
					if v, ok := values["language_lcd"]; ok {
						d.SetLanguageSetting(v)
					}
				})
			}()
			go func() {
				_ = configd.WatchNamespace(conn, "ha_link", logger, func(values map[string]string, fromSync bool) {
					lang := ""
					if strings.TrimSpace(values["instance_id"]) != "" {
						lang = values["instance_language"]
					}
					d.SetInstanceLanguage(lang)
				})
			}()

			// Watch configd for whether the physical button controls the local light
			go func() {
				_ = configd.WatchNamespace(conn, "coordinator", logger, func(values map[string]string, fromSync bool) {
					if v, ok := values["listen_button"]; ok {
						d.setButtonControlsLight(v != "false" && v != "0")
					}
				})
			}()

			// Watch configd for UI page layout updates
			go func() {
				_ = configd.WatchNamespace(conn, "ui", logger, func(values map[string]string, fromSync bool) {
					if p, ok := values["pages"]; ok && p != "" {
						d.SetLayoutPages(p)
					}
					if mp, ok := values["main_page"]; ok && mp != "" {
						d.SetMainPage(mp)
					}
					if cb, ok := values["camera_bundles"]; ok && cb != "" {
						d.SetCameraBundles(cb)
					}
				})
			}()

			// Subscribe to org.mixpad.Button.Action
			_ = conn.AddMatchSignal(
				dbus.WithMatchSender("org.mixpad.Button"),
				dbus.WithMatchInterface("org.mixpad.Button"),
				dbus.WithMatchMember("Action"),
			)

			// Subscribe to org.mixpad.DimmerCoordinator PropertiesChanged
			_ = conn.AddMatchSignal(
				dbus.WithMatchSender("org.mixpad.DimmerCoordinator"),
				dbus.WithMatchObjectPath("/org/mixpad/DimmerCoordinator"),
				dbus.WithMatchInterface("org.freedesktop.DBus.Properties"),
				dbus.WithMatchMember("PropertiesChanged"),
			)

			// Subscribe to org.mixpad.Voice PropertiesChanged
			_ = conn.AddMatchSignal(
				dbus.WithMatchSender("org.mixpad.Voice"),
				dbus.WithMatchObjectPath("/org/mixpad/Voice"),
				dbus.WithMatchInterface("org.freedesktop.DBus.Properties"),
				dbus.WithMatchMember("PropertiesChanged"),
			)

			// Subscribe to org.mixpad.Config.DisplayPowerChanged and NamespaceChanged
			_ = conn.AddMatchSignal(
				dbus.WithMatchSender(configd.BusName),
				dbus.WithMatchObjectPath(configd.Path),
				dbus.WithMatchInterface(configd.Iface),
				dbus.WithMatchMember("DisplayPowerChanged"),
			)
			_ = conn.AddMatchSignal(
				dbus.WithMatchSender(configd.BusName),
				dbus.WithMatchObjectPath(configd.Path),
				dbus.WithMatchInterface(configd.Iface),
				dbus.WithMatchMember("NamespaceChanged"),
			)
			signals := make(chan *dbus.Signal, 20)
			conn.Signal(signals)
			go d.RefreshDisplaySettings()
			go d.RefreshVoiceSettings()
			go d.PollVoiceState()

			go func() {
				for sig := range signals {
					if sig.Name == "org.mixpad.Button.Action" && len(sig.Body) >= 2 {
						gesture, _ := sig.Body[0].(string)
						dur, _ := sig.Body[1].(uint32)
						d.HandleButtonAction(gesture, dur)
						d.NotifyButtonActivity(gesture)
					} else if sig.Name == configd.Iface+".DisplayPowerChanged" && len(sig.Body) >= 3 {
						asleep, _ := sig.Body[0].(bool)
						pct, _ := sig.Body[1].(uint32)
						nightActive, _ := sig.Body[2].(bool)
						d.HandleDisplayPowerState(asleep, pct, nightActive)
					} else if sig.Name == configd.Iface+".NamespaceChanged" && len(sig.Body) >= 1 {
						if ns, _ := sig.Body[0].(string); ns == "display" {
							go d.RefreshDisplaySettings()
						} else if ns == "voice" {
							go d.RefreshVoiceSettings()
						}
					} else if sig.Name == "org.freedesktop.DBus.Properties.PropertiesChanged" && len(sig.Body) >= 2 {
						iface, _ := sig.Body[0].(string)
						if props, ok := sig.Body[1].(map[string]dbus.Variant); ok {
							if iface == "org.mixpad.Voice" {
								d.ApplyVoiceProperties(props)
							} else {
								d.HandleDimmerProperties(props)
							}
						}
					}
				}
			}()

			// Periodically poll Wi-Fi, SoC temperature, HA status and the Bluetooth proxy for Quick Settings / Notification drawer.
			go func() {
				poll := func() {
					wConn, wSSID, wRSSI, ip, socT := readSystemStatus()
					d.SetSystemStatus(wConn, wSSID, wRSSI, ip, socT)
					d.PollWiFiSetup()
					d.PollBLEProxy()
					if assoc, conn, ok := readHAStatus(); ok {
						d.SetHAStatus(assoc, conn)
					}
				}
				poll()
				ticker := time.NewTicker(5 * time.Second)
				defer ticker.Stop()
				for range ticker.C {
					if d.ClientCount() > 0 {
						poll()
					}
				}
			}()
			return nil
		},
		Log: logger,
	}

	return svc
}

// BusHooks binds D-Bus signals for Navigated and Clicked to service.
func BusHooks(getSvc func() *busutil.Service) (onChange func(), onNavigated func(string), onClicked func(int32, int32)) {
	onChange = func() {
		if s := getSvc(); s != nil {
			s.Notify()
		}
	}
	onNavigated = func(cmd string) {
		if s := getSvc(); s != nil {
			s.EmitSignal("Navigated", cmd)
		}
	}
	onClicked = func(x, y int32) {
		if s := getSvc(); s != nil {
			s.EmitSignal("Clicked", x, y)
		}
	}
	return
}

var haHTTPClient = &http.Client{Timeout: 500 * time.Millisecond}

func readHAStatus() (associated, connected, ok bool) {
	resp, err := haHTTPClient.Get("http://127.0.0.1:8080/api/ha")
	if err != nil {
		return false, false, false
	}
	defer resp.Body.Close()
	var body struct {
		Associated bool `json:"associated"`
		Connected  bool `json:"connected"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		return false, false, false
	}
	return body.Associated, body.Connected, true
}

func readSystemStatus() (wifiConnected bool, ssid string, rssi int, ip string, socTempC float64) {
	rssi = -100
	if raw, err := os.ReadFile("/sys/class/thermal/thermal_zone0/temp"); err == nil {
		if mC, err := strconv.Atoi(strings.TrimSpace(string(raw))); err == nil {
			socTempC = float64(mC) / 1000.0
		}
	}
	if raw, err := os.ReadFile("/proc/net/wireless"); err == nil {
		for _, line := range strings.Split(string(raw), "\n") {
			if strings.Contains(line, "wlan0:") {
				fields := strings.Fields(line)
				if len(fields) >= 4 {
					val := strings.TrimSuffix(fields[3], ".")
					if v, err := strconv.Atoi(val); err == nil {
						rssi = v
					}
				}
			}
		}
	}
	if out, err := exec.Command("wpa_cli", "-i", "wlan0", "status").Output(); err == nil {
		for _, line := range strings.Split(string(out), "\n") {
			parts := strings.SplitN(strings.TrimSpace(line), "=", 2)
			if len(parts) != 2 {
				continue
			}
			switch parts[0] {
			case "wpa_state":
				wifiConnected = parts[1] == "COMPLETED"
			case "ssid":
				ssid = parts[1]
			case "ip_address":
				ip = parts[1]
			}
		}
	}
	return
}
