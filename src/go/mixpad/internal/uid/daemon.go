// Package uid implements mixpad_uid: the user interface and navigation coordinator
// daemon on D-Bus (org.mixpad.UI). It coordinates remote navigation inputs (TCP, Web,
// D-Bus, and physical button gestures) and pipes them into the native Flutter UI.
package uid

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"math"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/i18n"
	"mixpad/internal/media"
	"mixpad/internal/pl7211"
	"mixpad/internal/sysreboot"
)

const (
	BusName    = "org.mixpad.UI"
	Path       = dbus.ObjectPath("/org/mixpad/UI")
	Iface      = "org.mixpad.UI"
	UnixSocket = "/tmp/mixpad_ui.sock"
)

// State represents the live D-Bus properties of org.mixpad.UI.
type State struct {
	CurrentPage       uint32
	NotificationsOpen bool
	SettingsOpen      bool
	ListenButton      bool
	ConnectedClients  int32
	EntityName        string
	// UIReady: the touch UI has put its first frame on the LCD and is still connected. The web console's screen capture
	// waits for it: before that frame the LCD shows the kernel's boot logo, and capturing that panics the kernel.
	UIReady bool
}

// Options configures the UI daemon.
type Options struct {
	TCPAddr      string // e.g. ":9090"
	UnixPath     string // e.g. "/tmp/mixpad_ui.sock"
	ListenButton bool
	Log          *log.Logger
	OnChange     func()
	OnNavigated  func(command string)
	OnClicked    func(x, y int32)
	// OnCameraStream is told when the screen asks to play a camera's stream; the daemon also emits the D-Bus signal
	// CameraStreamRequested for mixpad_webd, which asks Home Assistant for the stream address.
	OnCameraStream   func(entityID string)
	OnHAAction       func(reqID, entityID, service, dataJSON string)
	OnHANotifyEvent  func(tag, action, severity string)
	OnHANotifyState  func(active, critical int)
	ChimePlayer      ChimePlayer
	NightModeChecker func() bool
	WakeDisplayFn    func() error
	RebootFn         func() error
	MediaStatePath   string
	MediaBackend     media.Backend
	// The Wi-Fi supervisor's state file and its two triggers (wifi_setup.go); empty for the defaults in /tmp.
	WiFiStatePath    string
	WiFiForceAPPath  string
	WiFiForceSTAPath string
}

type clientConn struct {
	conn net.Conn
	enc  *json.Encoder
}

// Daemon is the UI navigation coordinator.
type Daemon struct {
	o                     Options
	mu                    sync.RWMutex
	st                    State
	clients               map[net.Conn]*clientConn
	readyConn             net.Conn // the client that sent ui_ready, while it stays connected
	busConn               *dbus.Conn
	mode                  string // dimmer operating mode ("dimmer" | "switch"); empty until configd reports it
	iconSVG               string // HA-supplied light icon SVG path (24x24 viewBox), or "" for default power icon
	doublePressBrightness int    // target brightness % (1..100) for double-press ON on 1u/2u main dimmer tile
	layoutPages           string // JSON array of custom pages from configd ui.pages
	mainPage              string // JSON object of Page 0 (switch mode) from configd ui.main_page
	cameraBundles         string // JSON object of camera/video overlay bundles from configd ui.camera_bundles
	popup                 buttonPopup
	langSetting           string // configd locale.language_lcd: "auto" or a language code
	langInstance          string // the Home Assistant instance's language (configd ha_link.instance_language), "" when not associated
	langStrings           []byte // the set_strings message for the language in use (nil until a language other than English is needed)
	lang                  string // the language in use
	haAssociated          bool
	haConnected           bool
	haEntityStates        string                     // the latest full set, for a client that connects
	haEntities            map[string]json.RawMessage // haEntityStates by entity id, to send clients only what changed
	notifications         []HANotification           // volatile RAM-only notification queue
	nextNotifySeq         uint64
	update                updateNotice // the drawer row for a new release (update_notice.go)
	keepAwakeCancel       context.CancelFunc
	improvIdentifyCancel  context.CancelFunc
	deghosterMu           sync.Mutex
	deghosterActive       bool
	deghosterTimer        *time.Timer
	dimmerCurve           int
	dimmerMinStep         uint32
	dimmerMaxStep         uint32
	dimmerRawStep         uint32
	dimmerHasRaw          bool
	mediaVolumePct        uint32
	mediaMuted            bool
	mediaVideoActive      bool
	mediaPlaybackState    string
	mediaTitle            string
	mediaArtist           string
	mediaAlbumName        string
	mediaShuffle          bool
	mediaRepeat           string
	mediaDuration         float64
	mediaPosition         float64
	mediaContentType      string
	mediaContentID        string
	mediaEntityID         string
	mediaKnown            bool
	media                 *media.Manager
	sysKnown              bool
	wifiSetup             WiFiSetup
	wifiSetupKnown        bool
	bleProxy              BLEProxy
	bleProxyKnown         bool
	voiceState            VoiceState
	voiceStateKnown       bool
	voiceConfig           VoiceConfig
	voiceConfigKnown      bool
	wifiConnected         bool
	wifiSSID              string
	wifiRSSI              int
	deviceIP              string
	socTempC              float64
}

// New constructs a Daemon.
func New(opts Options) *Daemon {
	if opts.UnixPath == "" {
		opts.UnixPath = UnixSocket
	}
	if opts.Log == nil {
		opts.Log = log.New(io.Discard, "", 0)
	}
	if opts.ChimePlayer == nil {
		opts.ChimePlayer = &systemChimePlayer{}
	}
	d := &Daemon{
		o: opts,
		st: State{
			CurrentPage:       0,
			NotificationsOpen: false,
			SettingsOpen:      false,
			ListenButton:      opts.ListenButton,
			ConnectedClients:  0,
			EntityName:        "Living Room",
		},
		clients:               make(map[net.Conn]*clientConn),
		dimmerCurve:           pl7211.DefaultCurve,
		dimmerMinStep:         1,
		dimmerMaxStep:         1024,
		mediaVolumePct:        80,
		doublePressBrightness: 100,
		popup:                 buttonPopup{enabled: true, timeoutSec: defaultButtonPopupSec, controlsLight: true},
	}
	d.media = media.New(media.Options{
		StatePath: opts.MediaStatePath,
		Backend:   opts.MediaBackend,
		OnChange: func(st media.Status) {
			d.updateMediaStatus(st)
			d.emitMediaStateChanged(st)
		},
	})
	initSt := d.media.State()
	d.mediaVolumePct = uint32(math.Round(initSt.VolumeLevel * 100))
	d.mediaMuted = initSt.IsVolumeMuted
	d.mediaVideoActive = initSt.VideoActive
	d.mediaPlaybackState = string(initSt.State)
	d.mediaTitle = initSt.MediaTitle
	d.mediaArtist = initSt.MediaArtist
	d.mediaAlbumName = initSt.MediaAlbumName
	d.mediaShuffle = initSt.Shuffle
	d.mediaRepeat = initSt.Repeat
	d.mediaContentType = initSt.MediaContentType
	d.mediaContentID = initSt.MediaContentID
	d.mediaEntityID = initSt.MediaEntityID
	return d
}

// Snapshot returns the D-Bus properties.
func (d *Daemon) Snapshot() map[string]dbus.Variant {
	d.mu.RLock()
	defer d.mu.RUnlock()
	return map[string]dbus.Variant{
		"CurrentPage":       dbus.MakeVariant(d.st.CurrentPage),
		"NotificationsOpen": dbus.MakeVariant(d.st.NotificationsOpen),
		"SettingsOpen":      dbus.MakeVariant(d.st.SettingsOpen),
		"ListenButton":      dbus.MakeVariant(d.st.ListenButton),
		"ConnectedClients":  dbus.MakeVariant(d.st.ConnectedClients),
		"EntityName":        dbus.MakeVariant(d.st.EntityName),
		"UIReady":           dbus.MakeVariant(d.st.UIReady),
	}
}

// SetProperty updates a writable D-Bus property.
func (d *Daemon) SetProperty(key string, val any) error {
	d.mu.Lock()
	defer d.mu.Unlock()
	switch key {
	case "ListenButton":
		if b, ok := val.(bool); ok {
			d.st.ListenButton = b
			d.notifyChange()
			return nil
		}
		return fmt.Errorf("ListenButton must be boolean")
	case "CurrentPage":
		if p, ok := val.(uint32); ok {
			d.st.CurrentPage = p
			d.notifyChange()
			return nil
		}
		return fmt.Errorf("CurrentPage must be uint32")
	case "EntityName":
		if s, ok := val.(string); ok && strings.TrimSpace(s) != "" {
			d.SetEntityName(s)
			return nil
		}
		return fmt.Errorf("EntityName must be non-empty string")
	default:
		return fmt.Errorf("property %s is not writable", key)
	}
}

// SetConn registers the active D-Bus connection for daemon operations.
func (d *Daemon) SetConn(conn *dbus.Conn) {
	d.mu.Lock()
	d.busConn = conn
	if conn != nil {
		d.mediaKnown = true
	}
	d.mu.Unlock()
}

// SetDimmerBrightness controls org.mixpad.DimmerCoordinator directly via D-Bus without spawning processes.
func (d *Daemon) SetDimmerBrightness(pct uint32) error {
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	if conn == nil {
		return fmt.Errorf("no bus connection")
	}
	obj := conn.Object("org.mixpad.DimmerCoordinator", "/org/mixpad/DimmerCoordinator")
	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	defer cancel()
	var ok bool
	return obj.CallWithContext(ctx, "org.mixpad.DimmerCoordinator.SetBrightness", 0, pct).Store(&ok)
}

// SetDimmerPower controls org.mixpad.DimmerCoordinator power directly via D-Bus without spawning processes.
func (d *Daemon) SetDimmerPower(on bool) error {
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	if conn == nil {
		return fmt.Errorf("no bus connection")
	}
	obj := conn.Object("org.mixpad.DimmerCoordinator", "/org/mixpad/DimmerCoordinator")
	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	defer cancel()
	var ok bool
	method := "org.mixpad.DimmerCoordinator.TurnOff"
	if on {
		method = "org.mixpad.DimmerCoordinator.TurnOn"
	}
	return obj.CallWithContext(ctx, method, 0).Store(&ok)
}

// SetEntityName sets the entity name and broadcasts it to all UI clients.
func (d *Daemon) SetEntityName(name string) {
	name = strings.TrimSpace(name)
	if name == "" {
		name = "Living Room"
	}
	d.mu.Lock()
	if d.st.EntityName == name {
		d.mu.Unlock()
		return
	}
	d.st.EntityName = name
	mode := d.mode
	iconSVG := d.iconSVG
	doublePress := d.doublePressBrightness
	d.mu.Unlock()

	d.notifyChange()
	d.broadcast(uiConfig(name, mode, iconSVG, doublePress))
}

// uiConfig is the message that tells a UI client the light name, the dimmer operating mode
// ("dimmer" | "switch"), the HA-supplied icon SVG path ("" for default power icon), and
// the double-press ON brightness percentage.
func uiConfig(name, mode, iconSVG string, doublePressBrightness int) map[string]any {
	if doublePressBrightness < 1 || doublePressBrightness > 100 {
		doublePressBrightness = 100
	}
	msg := map[string]any{
		"cmd":                     "set_entity_name",
		"name":                    name,
		"icon_svg":                iconSVG,
		"double_press_brightness": doublePressBrightness,
	}
	if mode != "" {
		msg["mode"] = mode
	}
	return msg
}

// SetMode records the dimmer operating mode and tells every UI client, so the main page can swap
// between the slider layout and the single big switch button. Unknown values are ignored.
func (d *Daemon) SetMode(mode string) {
	if mode != "dimmer" && mode != "switch" {
		return
	}
	d.mu.Lock()
	if d.mode == mode {
		d.mu.Unlock()
		return
	}
	d.mode = mode
	name := d.st.EntityName
	iconSVG := d.iconSVG
	doublePress := d.doublePressBrightness
	d.mu.Unlock()

	d.broadcast(uiConfig(name, mode, iconSVG, doublePress))
}

// SetIconSVG records the HA-supplied light icon SVG path (or "" for default) and tells every UI client.
func (d *Daemon) SetIconSVG(svg string) {
	svg = strings.TrimSpace(svg)
	d.mu.Lock()
	if d.iconSVG == svg {
		d.mu.Unlock()
		return
	}
	d.iconSVG = svg
	name := d.st.EntityName
	mode := d.mode
	doublePress := d.doublePressBrightness
	d.mu.Unlock()

	d.broadcast(uiConfig(name, mode, svg, doublePress))
}

// SetDoublePressBrightness records the target brightness % (1..100) for double-pressing the
// 1u/2u main dimmer tile to turn ON and tells every UI client.
func (d *Daemon) SetDoublePressBrightness(pct int) {
	if pct < 1 {
		pct = 1
	} else if pct > 100 {
		pct = 100
	}
	d.mu.Lock()
	if d.doublePressBrightness == pct {
		d.mu.Unlock()
		return
	}
	d.doublePressBrightness = pct
	name := d.st.EntityName
	mode := d.mode
	svg := d.iconSVG
	d.mu.Unlock()

	d.broadcast(uiConfig(name, mode, svg, pct))
}

// SetLayoutPages records the ui.pages JSON array and broadcasts it to every UI client.
func (d *Daemon) SetLayoutPages(pagesJSON string) {
	pagesJSON = strings.TrimSpace(pagesJSON)
	if pagesJSON == "" {
		return
	}
	d.mu.Lock()
	if d.layoutPages == pagesJSON {
		d.mu.Unlock()
		return
	}
	d.layoutPages = pagesJSON
	d.mu.Unlock()

	d.broadcast(map[string]any{"cmd": "set_layout", "pages": json.RawMessage(pagesJSON)})
}

// SetCameraBundles updates the camera/video overlay bundles JSON and broadcasts it to all UI clients.
func (d *Daemon) SetCameraBundles(bundlesJSON string) {
	bundlesJSON = strings.TrimSpace(bundlesJSON)
	if bundlesJSON == "" || !json.Valid([]byte(bundlesJSON)) {
		return
	}
	d.mu.Lock()
	if d.cameraBundles == bundlesJSON {
		d.mu.Unlock()
		return
	}
	d.cameraBundles = bundlesJSON
	d.mu.Unlock()

	d.broadcast(map[string]any{"cmd": "set_camera_bundles", "camera_bundles": json.RawMessage(bundlesJSON)})
}

// SetLanguageSetting records configd's locale.language_lcd and, if the language the LCD speaks changes, sends it to the UI.
func (d *Daemon) SetLanguageSetting(setting string) {
	d.mu.Lock()
	d.langSetting = setting
	d.mu.Unlock()
	d.applyLanguage()
}

// SetInstanceLanguage records the language of the Home Assistant instance the device is associated with ("" when it is not),
// which is what "auto" follows.
func (d *Daemon) SetInstanceLanguage(lang string) {
	d.mu.Lock()
	d.langInstance = lang
	d.mu.Unlock()
	d.applyLanguage()
}

// applyLanguage works out the language the LCD speaks and, when it changes, builds the table the UI is given and broadcasts it.
// The table is also replayed to a client that connects later (the UI restarts). The UI starts in English, so English is only
// sent after another language, to switch back.
func (d *Daemon) applyLanguage() {
	d.mu.Lock()
	lang := i18n.Resolve(d.langSetting, d.langInstance)
	if lang == d.lang {
		d.mu.Unlock()
		return
	}
	first := d.lang == ""
	d.lang = lang
	msg, _ := json.Marshal(map[string]any{"cmd": "set_strings", "language": lang, "strings": i18n.LCDTable(lang)})
	d.langStrings = msg
	d.mu.Unlock()
	if first && lang == i18n.Default {
		return // the UI is in English already: nothing to say
	}
	d.broadcast(json.RawMessage(msg))
}

// Language is the language the LCD speaks (empty until the first setting arrives).
func (d *Daemon) Language() string {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.lang
}

// SetMainPage records the ui.main_page JSON object and broadcasts it to every UI client.
func (d *Daemon) SetMainPage(mainPageJSON string) {
	mainPageJSON = strings.TrimSpace(mainPageJSON)
	if mainPageJSON == "" {
		return
	}
	d.mu.Lock()
	if d.mainPage == mainPageJSON {
		d.mu.Unlock()
		return
	}
	d.mainPage = mainPageJSON
	d.mu.Unlock()

	d.broadcast(map[string]any{"cmd": "set_main_page", "main_page": json.RawMessage(mainPageJSON)})
}

// SetHAStatus updates the Home Assistant association/connection state and notifies all UI clients.
func (d *Daemon) SetHAStatus(associated, connected bool) {
	d.mu.Lock()
	if d.haAssociated == associated && d.haConnected == connected {
		d.mu.Unlock()
		return
	}
	wasAssociated := d.haAssociated
	d.haAssociated = associated
	d.haConnected = connected
	var notifyPayload map[string]any
	if !connected {
		d.haEntities = nil // the UI drops its entities on a disconnection, so the next set must be sent whole
	}
	if !associated {
		d.haEntityStates = ""
		d.haEntities = nil
		if len(d.notifications) > 0 {
			d.notifications = nil
			notifyPayload = d.notificationsPayloadLocked("")
		}
	}
	d.mu.Unlock()

	if wasAssociated && !associated && d.media != nil {
		d.media.Stop()
	}
	d.broadcast(map[string]any{"cmd": "ha_status", "associated": associated, "connected": connected})
	if notifyPayload != nil {
		d.broadcast(notifyPayload)
		d.emitNotifyState(0, 0)
	}
}

// SetEntityStates stores the latest full set of Home Assistant entity states (a JSON object keyed by entity id).
// Connected clients get only the entities that changed, with "partial": true and the ids that left the set in
// "removed"; a client that connects gets the full set.
func (d *Daemon) SetEntityStates(entitiesJSON string) {
	trimmed := strings.TrimSpace(entitiesJSON)
	var next map[string]json.RawMessage
	if trimmed == "" || json.Unmarshal([]byte(trimmed), &next) != nil || next == nil {
		return
	}
	// The delta is computed and sent under d.mu so that every client sees the deltas in order, and a client that
	// connects gets a full set no older than the last delta it was sent.
	d.mu.Lock()
	defer d.mu.Unlock()
	prev := d.haEntities
	d.haEntityStates = trimmed
	d.haEntities = next
	if prev == nil {
		d.broadcastLocked(map[string]any{"cmd": "ha_entity_states", "entities": json.RawMessage(trimmed)})
		return
	}
	changed := make(map[string]json.RawMessage)
	for id, raw := range next {
		if old, ok := prev[id]; !ok || !bytes.Equal(old, raw) {
			changed[id] = raw
		}
	}
	removed := []string{}
	for id := range prev {
		if _, ok := next[id]; !ok {
			removed = append(removed, id)
		}
	}
	if len(changed) == 0 && len(removed) == 0 {
		return
	}
	d.broadcastLocked(map[string]any{"cmd": "ha_entity_states", "partial": true, "entities": changed, "removed": removed})
}

func (d *Daemon) mediaStatePayloadLocked() map[string]any {
	state := d.mediaPlaybackState
	if state == "" {
		state = string(media.StateIdle)
	}
	repeat := d.mediaRepeat
	if repeat == "" {
		repeat = "off"
	}
	payload := map[string]any{
		"cmd":          "media_state",
		"volume_pct":   d.mediaVolumePct,
		"muted":        d.mediaMuted,
		"video_active": d.mediaVideoActive,
		"state":        state,
		"shuffle":      d.mediaShuffle,
		"repeat":       repeat,
	}
	if d.mediaTitle != "" {
		payload["media_title"] = d.mediaTitle
	}
	if d.mediaArtist != "" {
		payload["media_artist"] = d.mediaArtist
	}
	if d.mediaAlbumName != "" {
		payload["media_album_name"] = d.mediaAlbumName
	}
	if d.mediaContentType != "" {
		payload["media_content_type"] = d.mediaContentType
	}
	if d.mediaContentID != "" {
		payload["media_content_id"] = d.mediaContentID
	}
	if d.mediaEntityID != "" {
		payload["media_entity_id"] = d.mediaEntityID
	}
	if d.mediaDuration > 0 {
		payload["media_duration"] = d.mediaDuration
	}
	if d.mediaPosition > 0 || d.mediaDuration > 0 {
		payload["media_position"] = d.mediaPosition
	}
	return payload
}

// SetMediaState updates the cached speaker volume/mute/video state and broadcasts it to UI clients.
func (d *Daemon) SetMediaState(volumePct uint32, muted, videoActive bool) {
	if volumePct > 100 {
		volumePct = 100
	}
	d.mu.Lock()
	if d.mediaKnown && d.mediaVolumePct == volumePct && d.mediaMuted == muted && d.mediaVideoActive == videoActive {
		d.mu.Unlock()
		return
	}
	d.mediaVolumePct = volumePct
	d.mediaMuted = muted
	d.mediaVideoActive = videoActive
	d.mediaKnown = true
	payload := d.mediaStatePayloadLocked()
	d.mu.Unlock()

	d.broadcast(payload)
}

func (d *Daemon) updateMediaStatus(st media.Status) {
	vol := uint32(math.Round(st.VolumeLevel * 100))
	if vol > 100 {
		vol = 100
	}
	state := string(st.State)
	if state == "" {
		state = string(media.StateIdle)
	}
	d.mu.Lock()
	if d.mediaKnown &&
		d.mediaVolumePct == vol &&
		d.mediaMuted == st.IsVolumeMuted &&
		d.mediaVideoActive == st.VideoActive &&
		d.mediaPlaybackState == state &&
		d.mediaTitle == st.MediaTitle &&
		d.mediaArtist == st.MediaArtist &&
		d.mediaAlbumName == st.MediaAlbumName &&
		d.mediaShuffle == st.Shuffle &&
		d.mediaRepeat == st.Repeat &&
		d.mediaContentType == st.MediaContentType &&
		d.mediaContentID == st.MediaContentID &&
		d.mediaEntityID == st.MediaEntityID &&
		d.mediaDuration == st.MediaDuration &&
		d.mediaPosition == st.MediaPosition {
		d.mu.Unlock()
		return
	}
	d.mediaVolumePct = vol
	d.mediaMuted = st.IsVolumeMuted
	d.mediaVideoActive = st.VideoActive
	d.mediaPlaybackState = state
	d.mediaTitle = st.MediaTitle
	d.mediaArtist = st.MediaArtist
	d.mediaAlbumName = st.MediaAlbumName
	d.mediaShuffle = st.Shuffle
	d.mediaRepeat = st.Repeat
	d.mediaContentType = st.MediaContentType
	d.mediaContentID = st.MediaContentID
	d.mediaEntityID = st.MediaEntityID
	d.mediaDuration = st.MediaDuration
	d.mediaPosition = st.MediaPosition
	d.mediaKnown = true
	payload := d.mediaStatePayloadLocked()
	d.mu.Unlock()

	d.broadcast(payload)
	go d.reportRadioPressure(st)
}

func (d *Daemon) requestMediaChange(action string, volumePct uint32, muted bool) {
	if volumePct > 100 {
		volumePct = 100
	}
	if d.media != nil {
		switch action {
		case "volume_set":
			_, _ = d.media.SetVolume(float64(volumePct) / 100.0)
		case "volume_mute":
			_, _ = d.media.SetMuted(muted)
		case "play", "resume":
			_, _ = d.media.Resume()
		case "pause":
			_, _ = d.media.Pause()
		case "play_pause":
			if d.media.State().State == media.StatePlaying {
				_, _ = d.media.Pause()
			} else if d.media.State().State == media.StatePaused {
				_, _ = d.media.Resume()
			}
		case "stop":
			_ = d.media.Stop()
		case "previous", "prev":
			_, _ = d.media.Previous()
		case "next":
			_, _ = d.media.Next()
		}
	}
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	if conn != nil {
		_ = conn.Emit(Path, Iface+".MediaVolumeRequested", action, volumePct, muted)
	}
}

// requestCameraStream passes the screen's request to play a camera's stream on to mixpad_webd (a D-Bus signal), which
// knows how to reach Home Assistant. mixpad_uid itself knows nothing about cameras or streams.
func (d *Daemon) requestCameraStream(entityID string) {
	if d.o.OnCameraStream != nil {
		d.o.OnCameraStream(entityID)
	}
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	if conn != nil {
		_ = conn.Emit(Path, Iface+".CameraStreamRequested", entityID)
	}
}

// requestHAAction forwards an interactive widget service call to mixpad_webd via D-Bus.
func (d *Daemon) requestHAAction(reqID, entityID, service, dataJSON string) {
	if d.o.OnHAAction != nil {
		d.o.OnHAAction(reqID, entityID, service, dataJSON)
	}
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	if conn != nil {
		_ = conn.Emit(Path, Iface+".HAActionRequested", reqID, entityID, service, dataJSON)
	}
}

// HANotifyAction is a custom action button attached to a Home Assistant notification.
type HANotifyAction struct {
	ID       string `json:"id"`
	Title    string `json:"title"`
	EntityID string `json:"entity_id,omitempty"`
}

// HANotification is a volatile RAM-only notification item owned by mixpad_uid.
type HANotification struct {
	UpdateVersion string           `json:"update_version,omitempty"` // set only on the device\'s own update notice
	ID            string           `json:"id"`
	Tag           string           `json:"tag,omitempty"`
	Title         string           `json:"title"`
	Message       string           `json:"message"`
	Severity      string           `json:"severity"` // "critical" | "normal" | "background" | "silent"
	ShowPopup     bool             `json:"show_popup"`
	Color         string           `json:"color,omitempty"`
	ImageFile     string           `json:"image_file,omitempty"`
	Actions       []HANotifyAction `json:"actions,omitempty"`
	Minimized     bool             `json:"minimized"`
	Acknowledged  bool             `json:"acknowledged"`
	KeepAwake     bool             `json:"keep_awake,omitempty"`
	Sticky        bool             `json:"sticky,omitempty"`
	HoldToConfirm bool             `json:"hold_to_confirm,omitempty"`
	CreatedAt     int64            `json:"created_at"`
	ExpiresAt     int64            `json:"expires_at,omitempty"`
}

func normalizeNotificationSeverity(s string) string {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "critical":
		return "critical"
	case "background":
		return "background"
	case "silent":
		return "silent"
	default:
		return "normal"
	}
}

func notificationPriority(sev string) int {
	switch sev {
	case "critical":
		return 3
	case "normal", "background":
		return 2
	case "silent":
		return 1
	default:
		return 2
	}
}

func normalizeNotificationColor(s string) string {
	s = strings.ToLower(strings.TrimSpace(s))
	if len(s) != 7 || s[0] != '#' {
		return ""
	}
	for i := 1; i < 7; i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return ""
		}
	}
	return s
}

func (d *Daemon) notificationsPayloadLocked(openID string) map[string]any {
	items := make([]HANotification, len(d.notifications))
	copy(items, d.notifications)
	if d.update.visible() {
		items = append(items, d.update.item())
	}
	msg := map[string]any{
		"cmd":           "ha_notifications",
		"notifications": items,
	}
	if openID != "" {
		msg["open_id"] = openID
	}
	return msg
}

func (d *Daemon) notificationCountsLocked() (active, critical int) {
	active = len(d.notifications)
	for _, n := range d.notifications {
		if n.Severity == "critical" && !n.Acknowledged {
			critical++
		}
	}
	return active, critical
}

func (d *Daemon) emitNotifyState(active, critical int) {
	if d.o.OnHANotifyState != nil {
		d.o.OnHANotifyState(active, critical)
	}
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	if conn != nil {
		_ = conn.Emit(Path, Iface+".HANotificationStateChanged", int32(active), int32(critical))
	}
}

func (d *Daemon) emitNotifyEvent(tag, action, severity string) {
	if action == "" {
		return
	}
	if d.o.OnHANotifyEvent != nil {
		d.o.OnHANotifyEvent(tag, action, severity)
	}
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	if conn != nil {
		_ = conn.Emit(Path, Iface+".HANotificationEvent", tag, action, severity)
	}
}

func (d *Daemon) isNightModeActive() bool {
	if d.o.NightModeChecker != nil {
		return d.o.NightModeChecker()
	}
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	if conn == nil {
		return false
	}
	var asleep bool
	var pct uint32
	var nightActive bool
	if err := conn.Object("org.mixpad.Config", "/org/mixpad/Config").Call("org.mixpad.Config.GetDisplayPowerState", 0).Store(&asleep, &pct, &nightActive); err != nil {
		return false
	}
	return nightActive
}

func (d *Daemon) triggerWakeDisplay() {
	if d.o.WakeDisplayFn != nil {
		_ = d.o.WakeDisplayFn()
		return
	}
	_ = d.WakeDisplay()
}

func (d *Daemon) removeUnusedNotifyImageLocked(path string) {
	if path == "" {
		return
	}
	base := filepath.Base(path)
	if !strings.HasPrefix(base, "notify-") || filepath.Dir(path) != "/tmp/mixpad_pictures" {
		return
	}
	for _, n := range d.notifications {
		if n.ImageFile == path {
			return
		}
	}
	_ = os.Remove(path)
}

func (d *Daemon) syncKeepAwakeLocked() {
	want := false
	for _, n := range d.notifications {
		if !n.Minimized && n.KeepAwake {
			want = true
			break
		}
	}
	if !want {
		if d.keepAwakeCancel != nil {
			d.keepAwakeCancel()
			d.keepAwakeCancel = nil
		}
		return
	}
	if d.keepAwakeCancel != nil {
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	d.keepAwakeCancel = cancel
	go func() {
		ticker := time.NewTicker(5 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				d.triggerWakeDisplay()
			}
		}
	}()
}

// HandleHANotify queues a volatile Home Assistant notification in RAM and broadcasts it to UI clients.
func (d *Daemon) HandleHANotify(payloadJSON string) {
	var raw struct {
		Tag           string           `json:"tag"`
		Title         string           `json:"title"`
		Message       string           `json:"message"`
		Severity      string           `json:"severity"`
		Color         string           `json:"color"`
		TTL           int              `json:"ttl"`
		Actions       []HANotifyAction `json:"actions"`
		Sound         string           `json:"sound"`
		Volume        *int             `json:"volume"`
		WakeScreen    bool             `json:"wake_screen"`
		KeepAwake     bool             `json:"keep_awake"`
		Sticky        bool             `json:"sticky"`
		HoldToConfirm bool             `json:"hold_to_confirm"`
		ImageFile     string           `json:"image_file"`
	}
	if err := json.Unmarshal([]byte(payloadJSON), &raw); err != nil {
		return
	}
	msgText := strings.TrimSpace(raw.Message)
	if msgText == "" {
		return
	}
	sev := normalizeNotificationSeverity(raw.Severity)
	showPopup := sev == "critical" || sev == "normal"
	now := time.Now().UnixMilli()
	var expiresAt int64
	if raw.TTL > 0 {
		expiresAt = now + int64(raw.TTL)*1000
	}
	tag := strings.TrimSpace(raw.Tag)

	d.mu.Lock()
	if tag != "" {
		for _, n := range d.notifications {
			if n.Tag == tag && !n.Minimized {
				showPopup = true
				break
			}
		}
	}
	incomingPrio := notificationPriority(sev)
	for _, n := range d.notifications {
		if !n.Minimized && (tag == "" || n.Tag != tag) && incomingPrio < notificationPriority(n.Severity) {
			showPopup = false
			break
		}
	}
	if showPopup {
		d.update.open = false
		for i := range d.notifications {
			if !d.notifications[i].Minimized {
				d.notifications[i].Minimized = true
			}
		}
	}
	var actions []HANotifyAction
	for _, a := range raw.Actions {
		aid := strings.TrimSpace(a.ID)
		atitle := strings.TrimSpace(a.Title)
		if aid != "" && atitle != "" {
			actions = append(actions, HANotifyAction{
				ID:       aid,
				Title:    atitle,
				EntityID: strings.TrimSpace(a.EntityID),
			})
		}
	}
	d.nextNotifySeq++
	id := fmt.Sprintf("n_%d", d.nextNotifySeq)
	item := HANotification{
		ID:            id,
		Tag:           tag,
		Title:         strings.TrimSpace(raw.Title),
		Message:       msgText,
		Severity:      sev,
		ShowPopup:     showPopup,
		Color:         normalizeNotificationColor(raw.Color),
		ImageFile:     strings.TrimSpace(raw.ImageFile),
		Actions:       actions,
		Minimized:     !showPopup,
		KeepAwake:     raw.KeepAwake,
		Sticky:        raw.Sticky,
		HoldToConfirm: raw.HoldToConfirm,
		CreatedAt:     now,
		ExpiresAt:     expiresAt,
	}
	var removedImages []string
	if tag != "" {
		kept := d.notifications[:0]
		for _, n := range d.notifications {
			if n.Tag == tag {
				if n.ImageFile != "" {
					removedImages = append(removedImages, n.ImageFile)
				}
				continue
			}
			kept = append(kept, n)
		}
		d.notifications = kept
	}
	// Prepend newest first.
	d.notifications = append([]HANotification{item}, d.notifications...)
	if len(d.notifications) > 20 {
		for _, dropped := range d.notifications[20:] {
			if dropped.ImageFile != "" {
				removedImages = append(removedImages, dropped.ImageFile)
			}
		}
		d.notifications = d.notifications[:20]
	}
	for _, img := range removedImages {
		d.removeUnusedNotifyImageLocked(img)
	}
	sound := strings.TrimSpace(raw.Sound)
	d.syncKeepAwakeLocked()
	openID := ""
	if showPopup {
		openID = id
	}
	payload := d.notificationsPayloadLocked(openID)
	active, critical := d.notificationCountsLocked()
	d.mu.Unlock()
	d.broadcast(payload)
	d.emitNotifyState(active, critical)
	if raw.WakeScreen || (raw.KeepAwake && showPopup) {
		go d.triggerWakeDisplay()
	}
	if sound != "" {
		go func(s string, vol *int, severity string) {
			if severity != "critical" && d.isNightModeActive() {
				return
			}
			_ = d.o.ChimePlayer.Play(context.Background(), s, vol)
		}(sound, raw.Volume, sev)
	}
}

// BLEImprovIdentify wakes the LCD, broadcasts a visual cue to UI clients, and plays a loud
// repetitive chime for durationMs (default 5000 ms). Calling it again restarts the timer.
func (d *Daemon) BLEImprovIdentify(durationMs uint32) {
	if durationMs == 0 {
		durationMs = 5000
	} else if durationMs > 30000 {
		durationMs = 30000
	}
	d.mu.Lock()
	if d.improvIdentifyCancel != nil {
		d.improvIdentifyCancel()
		d.improvIdentifyCancel = nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Duration(durationMs)*time.Millisecond)
	d.improvIdentifyCancel = cancel
	d.mu.Unlock()

	go d.triggerWakeDisplay()
	if payload, err := json.Marshal(map[string]any{
		"cmd":         "ble_improv_identify",
		"duration_ms": durationMs,
	}); err == nil {
		d.broadcast(payload)
	}

	if d.o.ChimePlayer != nil {
		go func() {
			defer cancel()
			vol := 95
			_ = d.o.ChimePlayer.Play(ctx, "/oem/audio/improv_identify.wav", &vol)
		}()
	}
}

// HandleHANotifyClear removes notifications matching tag (or all when tag is empty).
func (d *Daemon) HandleHANotifyClear(tag string) {
	tag = strings.TrimSpace(tag)
	d.mu.Lock()
	changed := false
	if tag == "" {
		if len(d.notifications) > 0 {
			d.notifications = nil
			changed = true
		}
	} else {
		kept := d.notifications[:0]
		for _, n := range d.notifications {
			if n.Tag == tag {
				changed = true
				continue
			}
			kept = append(kept, n)
		}
		d.notifications = kept
	}
	var payload map[string]any
	var active, critical int
	if changed {
		d.syncKeepAwakeLocked()
		payload = d.notificationsPayloadLocked("")
		active, critical = d.notificationCountsLocked()
	}
	d.mu.Unlock()
	if payload != nil {
		d.broadcast(payload)
		d.emitNotifyState(active, critical)
	}
}

func (d *Daemon) sweepExpiredNotifications(nowMs int64) {
	d.mu.Lock()
	if len(d.notifications) == 0 {
		d.mu.Unlock()
		return
	}
	changed := false
	kept := d.notifications[:0]
	for _, n := range d.notifications {
		if n.ExpiresAt > 0 && nowMs >= n.ExpiresAt {
			changed = true
			continue
		}
		kept = append(kept, n)
	}
	if !changed {
		d.mu.Unlock()
		return
	}
	d.notifications = kept
	d.syncKeepAwakeLocked()
	payload := d.notificationsPayloadLocked("")
	active, critical := d.notificationCountsLocked()
	d.mu.Unlock()
	d.broadcast(payload)
	d.emitNotifyState(active, critical)
}

func (d *Daemon) handleNotifyUIAction(cmd, id, actionID string) {
	id = strings.TrimSpace(id)
	actionID = strings.TrimSpace(actionID)
	d.mu.Lock()
	changed := false
	openID := ""
	var evTag, evAction, evSeverity string
	if id == updateNoticeID {
		openID, changed = d.updateNoticeActionLocked(cmd, id)
		if openID != "" {
			for i := range d.notifications {
				d.notifications[i].Minimized = true
			}
		}
	} else if _, closed := d.updateNoticeActionLocked(cmd, id); closed {
		changed = true
	}
	switch cmd {
	case "notify_minimize":
		for i := range d.notifications {
			if d.notifications[i].ID == id && !d.notifications[i].Minimized {
				d.notifications[i].Minimized = true
				changed = true
			}
		}
	case "notify_open":
		for i := range d.notifications {
			if d.notifications[i].ID == id {
				d.notifications[i].Minimized = false
				openID = id
				changed = true
			} else if !d.notifications[i].Minimized {
				d.notifications[i].Minimized = true
				changed = true
			}
		}
	case "notify_action":
		if actionID != "" && d.haConnected {
			kept := d.notifications[:0]
			for _, n := range d.notifications {
				if n.ID == id {
					evTag = n.Tag
					evAction = actionID
					evSeverity = n.Severity
					changed = true
					if n.Sticky {
						n.Minimized = true
						kept = append(kept, n)
					}
					continue
				}
				kept = append(kept, n)
			}
			d.notifications = kept
		}
	case "notify_dismiss":
		kept := d.notifications[:0]
		for _, n := range d.notifications {
			if n.ID == id {
				if n.Sticky && d.haConnected {
					kept = append(kept, n)
					continue
				}
				evTag = n.Tag
				evAction = "dismiss"
				evSeverity = n.Severity
				changed = true
				continue
			}
			kept = append(kept, n)
		}
		d.notifications = kept
	case "notify_clear_all":
		kept := d.notifications[:0]
		for _, n := range d.notifications {
			if n.Sticky && d.haConnected {
				kept = append(kept, n)
				continue
			}
			changed = true
		}
		d.notifications = kept
	}
	var payload map[string]any
	var active, critical int
	if changed {
		d.syncKeepAwakeLocked()
		payload = d.notificationsPayloadLocked(openID)
		active, critical = d.notificationCountsLocked()
	}
	d.mu.Unlock()
	if payload != nil {
		d.broadcast(payload)
		d.emitNotifyState(active, critical)
	}
	if evAction != "" {
		d.emitNotifyEvent(evTag, evAction, evSeverity)
	}
}

// SendHAActionResult broadcasts the result of a ha_action request to connected UI clients.
func (d *Daemon) SendHAActionResult(reqID string, ok bool, errMsg string) {
	msg := map[string]any{
		"cmd":    "ha_action_result",
		"req_id": reqID,
		"ok":     ok,
	}
	if errMsg != "" {
		msg["error"] = errMsg
	}
	d.broadcast(msg)
}

// RedactSensitiveJSON replaces sensitive keys (code, pin, password, token) in a JSON object with "***".
func RedactSensitiveJSON(raw string) string {
	var m map[string]any
	if err := json.Unmarshal([]byte(raw), &m); err != nil {
		return "{}"
	}
	redactMap(m)
	b, err := json.Marshal(m)
	if err != nil {
		return "{}"
	}
	return string(b)
}

func redactMap(m map[string]any) {
	for k, v := range m {
		switch strings.ToLower(k) {
		case "code", "pin", "password", "token":
			m[k] = "***"
		default:
			if sub, ok := v.(map[string]any); ok {
				redactMap(sub)
			}
		}
	}
}

func (d *Daemon) emitMediaStateChanged(st media.Status) {
	b, err := json.Marshal(st)
	if err != nil {
		return
	}
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	if conn != nil {
		_ = conn.Emit(Path, Iface+".MediaStateChanged", string(b))
	}
}

// GetMediaStatusJSON returns the current media player status as JSON.
func (d *Daemon) GetMediaStatusJSON() string {
	if d.media == nil {
		return `{"state":"idle","volume_level":0.8,"is_volume_muted":false}`
	}
	b, _ := json.Marshal(d.media.State())
	return string(b)
}

// MediaControlRequest represents a media command routed to org.mixpad.UI.
type MediaControlRequest struct {
	Action           string   `json:"action"`
	VolumeLevel      *float64 `json:"volume_level,omitempty"`
	IsVolumeMuted    *bool    `json:"is_volume_muted,omitempty"`
	MediaContentID   string   `json:"media_content_id,omitempty"`
	MediaContentType string   `json:"media_content_type,omitempty"`
	MediaEntityID    string   `json:"media_entity_id,omitempty"`
	MediaTitle       string   `json:"media_title,omitempty"`
	MediaArtist      string   `json:"media_artist,omitempty"`
	MediaAlbumName   string   `json:"media_album_name,omitempty"`
	Shuffle          *bool    `json:"shuffle,omitempty"`
	Repeat           string   `json:"repeat,omitempty"`
}

// MediaControlJSON executes a media command on the UI daemon's media manager.
func (d *Daemon) MediaControlJSON(cmdJSON string) (string, error) {
	if d.media == nil {
		return "", fmt.Errorf("media manager unavailable")
	}
	var req MediaControlRequest
	if err := json.Unmarshal([]byte(cmdJSON), &req); err != nil {
		return "", err
	}
	action := strings.ToLower(strings.TrimSpace(req.Action))
	var (
		st  media.Status
		err error
	)
	switch action {
	case "play_media":
		st, err = d.media.PlayMediaWithEntity(req.MediaContentID, req.MediaContentType, req.MediaTitle, req.MediaArtist, req.MediaAlbumName, req.MediaEntityID)
	case "stop":
		st = d.media.Stop()
	case "pause":
		st, err = d.media.Pause()
	case "resume", "play":
		st, err = d.media.Resume()
	case "duck":
		st, err = d.media.SetDucked(true)
	case "unduck":
		st, err = d.media.SetDucked(false)
	case "volume_set":
		if req.VolumeLevel == nil {
			return "", fmt.Errorf("volume_level is required")
		}
		st, err = d.media.SetVolume(*req.VolumeLevel)
	case "volume_mute":
		if req.IsVolumeMuted == nil {
			return "", fmt.Errorf("is_volume_muted is required")
		}
		st, err = d.media.SetMuted(*req.IsVolumeMuted)
	case "volume_up":
		st, err = d.media.StepVolume(0.05)
	case "volume_down":
		st, err = d.media.StepVolume(-0.05)
	case "shuffle_set":
		if req.Shuffle == nil {
			return "", fmt.Errorf("shuffle is required")
		}
		st, err = d.media.SetShuffle(*req.Shuffle)
	case "repeat_set":
		if strings.TrimSpace(req.Repeat) == "" {
			return "", fmt.Errorf("repeat is required")
		}
		st, err = d.media.SetRepeat(req.Repeat)
	case "next_track", "next":
		st, err = d.media.Next()
	case "previous_track", "previous":
		st, err = d.media.Previous()
	case "":
		if req.VolumeLevel != nil {
			st, err = d.media.SetVolume(*req.VolumeLevel)
		} else if req.IsVolumeMuted != nil {
			st, err = d.media.SetMuted(*req.IsVolumeMuted)
		} else {
			st = d.media.State()
		}
	default:
		return "", fmt.Errorf("unknown media action %q", req.Action)
	}
	if err != nil {
		return "", err
	}
	b, _ := json.Marshal(st)
	return string(b), nil
}

// SetDisplayBrightness writes display.brightness to org.mixpad.Config.
func (d *Daemon) SetDisplayBrightness(pct uint32) error {
	if pct > 100 {
		pct = 100
	}
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	if conn == nil {
		return fmt.Errorf("no bus connection")
	}
	obj := conn.Object("org.mixpad.Config", "/org/mixpad/Config")
	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	defer cancel()
	return obj.CallWithContext(ctx, "org.mixpad.Config.Set", 0, "display", map[string]string{
		"brightness": strconv.Itoa(int(pct)),
	}).Store()
}

// ClientCount returns the number of currently connected UI clients.
func (d *Daemon) ClientCount() int {
	d.mu.RLock()
	defer d.mu.RUnlock()
	return len(d.clients)
}

// SetSystemStatus updates Wi-Fi and SoC temperature telemetry and broadcasts changes to UI clients.
func (d *Daemon) SetSystemStatus(wifiConnected bool, wifiSSID string, wifiRSSI int, ip string, socTempC float64) {
	d.mu.Lock()
	if d.sysKnown &&
		d.wifiConnected == wifiConnected &&
		d.wifiSSID == wifiSSID &&
		d.wifiRSSI == wifiRSSI &&
		d.deviceIP == ip &&
		d.socTempC == socTempC {
		d.mu.Unlock()
		return
	}
	d.sysKnown = true
	d.wifiConnected = wifiConnected
	d.wifiSSID = wifiSSID
	d.wifiRSSI = wifiRSSI
	d.deviceIP = ip
	d.socTempC = socTempC
	d.mu.Unlock()

	d.broadcast(map[string]any{
		"cmd":            "system_status",
		"wifi_connected": wifiConnected,
		"wifi_ssid":      wifiSSID,
		"wifi_rssi":      wifiRSSI,
		"ip":             ip,
		"soc_temp_c":     socTempC,
	})
}

func (d *Daemon) notifyChange() {
	if d.o.OnChange != nil {
		d.o.OnChange()
	}
}

// Navigate executes a named navigation command, forwarding it to all connected UI clients.
func (d *Daemon) Navigate(cmd string) error {
	cmd = strings.TrimSpace(cmd)
	if cmd == "" {
		return fmt.Errorf("command required")
	}

	d.mu.Lock()
	switch cmd {
	case "home":
		d.st.CurrentPage = 0
		d.st.NotificationsOpen = false
		d.st.SettingsOpen = false
	case "notifications_show":
		d.st.NotificationsOpen = true
		d.st.SettingsOpen = false
	case "notifications_hide":
		d.st.NotificationsOpen = false
	case "notifications":
		d.st.NotificationsOpen = !d.st.NotificationsOpen
		d.st.SettingsOpen = false
	case "settings_show":
		d.st.SettingsOpen = true
		d.st.NotificationsOpen = false
	case "settings_hide":
		d.st.SettingsOpen = false
	case "settings":
		d.st.SettingsOpen = !d.st.SettingsOpen
		d.st.NotificationsOpen = false
	case "next":
		d.st.CurrentPage++
		d.st.NotificationsOpen = false
		d.st.SettingsOpen = false
	case "prev":
		if d.st.CurrentPage > 0 {
			d.st.CurrentPage--
		}
		d.st.NotificationsOpen = false
		d.st.SettingsOpen = false
	}
	d.mu.Unlock()

	d.broadcast(map[string]any{
		"cmd":    "navigate",
		"target": cmd,
	})

	if d.o.OnNavigated != nil {
		d.o.OnNavigated(cmd)
	}
	d.notifyChange()
	return nil
}

// Click forwards coordinate tap to connected UI clients.
func (d *Daemon) Click(x, y int32) error {
	d.broadcast(map[string]any{
		"cmd": "click",
		"x":   x,
		"y":   y,
	})
	if d.o.OnClicked != nil {
		d.o.OnClicked(x, y)
	}
	return nil
}

// LongPress forwards coordinate long press to connected UI clients.
func (d *Daemon) LongPress(x, y int32) error {
	d.broadcast(map[string]any{
		"cmd": "long_press",
		"x":   x,
		"y":   y,
	})
	return nil
}

// Reboot commits persisted daemon/filesystem state and triggers a system reboot.
func (d *Daemon) Reboot() error {
	d.o.Log.Printf("notice: system reboot requested via UI daemon")
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	sysreboot.Trigger(conn, d.o.Log.Printf, d.o.RebootFn)
	return nil
}

// PreviewWidget asks the UI to draw a draft widget offscreen, with the same code as a saved widget, and write the picture
// to a file (the LCD is not touched and does not wake); an empty slotJSON asks it to delete the picture.
func (d *Daemon) PreviewWidget(slotJSON, entitiesJSON string) error {
	slotJSON = strings.TrimSpace(slotJSON)
	if slotJSON == "" {
		d.broadcast(map[string]any{"cmd": "preview_clear"})
		return nil
	}
	if len(slotJSON) > 4096 {
		return fmt.Errorf("widget preview too large (%d bytes, max 4096)", len(slotJSON))
	}
	var probe map[string]any
	if err := json.Unmarshal([]byte(slotJSON), &probe); err != nil {
		return fmt.Errorf("widget preview must be a JSON object: %w", err)
	}
	msg := map[string]any{"cmd": "preview_widget", "slot": json.RawMessage(slotJSON)}
	if entitiesJSON = strings.TrimSpace(entitiesJSON); entitiesJSON != "" {
		if len(entitiesJSON) > 65536 {
			return fmt.Errorf("widget preview entity too large (%d bytes, max 65536)", len(entitiesJSON))
		}
		var ents map[string]any
		if err := json.Unmarshal([]byte(entitiesJSON), &ents); err != nil {
			return fmt.Errorf("widget preview entities must be a JSON object: %w", err)
		}
		msg["entities"] = json.RawMessage(entitiesJSON)
	}
	d.broadcast(msg)
	return nil
}

// SetPage jumps directly to a specific page index.
func (d *Daemon) SetPage(page uint32) error {
	d.mu.Lock()
	d.st.CurrentPage = page
	d.st.NotificationsOpen = false
	d.st.SettingsOpen = false
	d.mu.Unlock()

	d.broadcast(map[string]any{
		"cmd":  "set_page",
		"page": page,
	})
	d.notifyChange()
	return nil
}

func (d *Daemon) broadcast(msg any) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.broadcastLocked(msg)
}

// broadcastLocked sends msg to every client. The caller holds d.mu.
func (d *Daemon) broadcastLocked(msg any) {
	for c, client := range d.clients {
		if err := client.enc.Encode(msg); err != nil {
			d.o.Log.Printf("client write error: %v; closing", err)
			c.Close()
			d.dropClientLocked(c)
			go d.notifyChange()
		}
	}
}

// Run starts the Unix and TCP server listeners until ctx is cancelled.
func (d *Daemon) Run(ctx context.Context) {
	// 1. Remove old unix socket if present
	_ = os.Remove(d.o.UnixPath)

	unixListener, err := net.Listen("unix", d.o.UnixPath)
	if err != nil {
		d.o.Log.Printf("error listening on unix socket %s: %v", d.o.UnixPath, err)
	} else {
		_ = os.Chmod(d.o.UnixPath, 0666)
		go d.acceptLoop(ctx, unixListener, "unix")
		defer func() {
			unixListener.Close()
			_ = os.Remove(d.o.UnixPath)
		}()
	}

	// 2. TCP listener for remote control units (default :9090)
	if d.o.TCPAddr != "" {
		tcpListener, err := net.Listen("tcp", d.o.TCPAddr)
		if err != nil {
			d.o.Log.Printf("error listening on tcp %s: %v", d.o.TCPAddr, err)
		} else {
			d.o.Log.Printf("tcp remote control listening on %s", d.o.TCPAddr)
			go d.acceptLoop(ctx, tcpListener, "tcp")
			defer tcpListener.Close()
		}
	}

	ttlTicker := time.NewTicker(1 * time.Second)
	defer ttlTicker.Stop()
	go func() {
		for {
			select {
			case <-ctx.Done():
				return
			case now := <-ttlTicker.C:
				d.sweepExpiredNotifications(now.UnixMilli())
			}
		}
	}()

	<-ctx.Done()
	if d.media != nil {
		_ = d.media.Stop()
	}
	d.mu.Lock()
	for c := range d.clients {
		c.Close()
	}
	d.clients = make(map[net.Conn]*clientConn)
	d.readyConn = nil
	d.st.UIReady = false
	d.mu.Unlock()
}

// dropClientLocked forgets a client; when it was the UI that reported ready, the UI is no longer ready.
func (d *Daemon) dropClientLocked(c net.Conn) {
	delete(d.clients, c)
	d.st.ConnectedClients = int32(len(d.clients))
	if d.readyConn == c {
		d.readyConn = nil
		d.st.UIReady = false
	}
}

// markUIReady records that the client on conn has its first frame on the LCD.
func (d *Daemon) markUIReady(conn net.Conn) {
	d.mu.Lock()
	if _, ok := d.clients[conn]; !ok || d.readyConn == conn {
		d.mu.Unlock()
		return
	}
	d.readyConn = conn
	d.st.UIReady = true
	d.mu.Unlock()
	d.o.Log.Printf("the touch UI is on screen")
	d.notifyChange()
}

func (d *Daemon) acceptLoop(ctx context.Context, l net.Listener, network string) {
	for {
		conn, err := l.Accept()
		if err != nil {
			select {
			case <-ctx.Done():
				return
			default:
				d.o.Log.Printf("%s accept error: %v", network, err)
				time.Sleep(100 * time.Millisecond)
				continue
			}
		}

		d.mu.Lock()
		client := &clientConn{
			conn: conn,
			enc:  json.NewEncoder(conn),
		}
		d.clients[conn] = client
		d.st.ConnectedClients = int32(len(d.clients))
		currName := d.st.EntityName
		currMode := d.mode
		currIcon := d.iconSVG
		currDoublePress := d.doublePressBrightness
		currLayout := d.layoutPages
		currMainPage := d.mainPage
		currCameraBundles := d.cameraBundles
		currStrings := d.langStrings
		currLang := d.lang
		currHAAssoc := d.haAssociated
		currHAConn := d.haConnected
		mediaKnown := d.mediaKnown
		var mediaPayload map[string]any
		if mediaKnown {
			mediaPayload = d.mediaStatePayloadLocked()
		}
		sysKnown := d.sysKnown
		wifiSetup, wifiSetupKnown := d.wifiSetup, d.wifiSetupKnown
		bleProxy, bleProxyKnown := d.bleProxy, d.bleProxyKnown
		voiceState, voiceStateKnown := d.voiceState, d.voiceStateKnown
		voiceConfig, voiceConfigKnown := d.voiceConfig, d.voiceConfigKnown
		wConn := d.wifiConnected
		wSSID := d.wifiSSID
		wRSSI := d.wifiRSSI
		wIP := d.deviceIP
		socT := d.socTempC
		var notifyPayload map[string]any
		if len(d.notifications) > 0 || d.update.visible() {
			notifyPayload = d.notificationsPayloadLocked("")
		}
		d.mu.Unlock()
		d.notifyChange()

		// Send initial config (name, mode, icon, layout, and HA/system status when known) to the newly connected client
		_ = client.enc.Encode(uiConfig(currName, currMode, currIcon, currDoublePress))
		if currLayout != "" {
			_ = client.enc.Encode(map[string]any{"cmd": "set_layout", "pages": json.RawMessage(currLayout)})
		}
		if currMainPage != "" {
			_ = client.enc.Encode(map[string]any{"cmd": "set_main_page", "main_page": json.RawMessage(currMainPage)})
		}
		if currCameraBundles != "" {
			_ = client.enc.Encode(map[string]any{"cmd": "set_camera_bundles", "camera_bundles": json.RawMessage(currCameraBundles)})
		}
		if len(currStrings) > 0 && currLang != "" && currLang != i18n.Default {
			_ = client.enc.Encode(json.RawMessage(currStrings))
		}
		if currHAAssoc || currHAConn {
			_ = client.enc.Encode(map[string]any{"cmd": "ha_status", "associated": currHAAssoc, "connected": currHAConn})
		}
		d.mu.Lock()
		if d.haEntityStates != "" {
			_ = client.enc.Encode(map[string]any{"cmd": "ha_entity_states", "entities": json.RawMessage(d.haEntityStates)})
		}
		d.mu.Unlock()
		if notifyPayload != nil {
			_ = client.enc.Encode(notifyPayload)
		}
		if mediaKnown {
			_ = client.enc.Encode(mediaPayload)
		}
		if wifiSetupKnown {
			_ = client.enc.Encode(wifiSetup.message())
		}
		if bleProxyKnown {
			_ = client.enc.Encode(bleProxy.message())
		}
		if voiceConfigKnown {
			_ = client.enc.Encode(voiceConfig.message())
		}
		if voiceStateKnown {
			_ = client.enc.Encode(voiceState.message())
		}
		if sysKnown {
			_ = client.enc.Encode(map[string]any{
				"cmd":            "system_status",
				"wifi_connected": wConn,
				"wifi_ssid":      wSSID,
				"wifi_rssi":      wRSSI,
				"ip":             wIP,
				"soc_temp_c":     socT,
			})
		}
		go func(c *clientConn) {
			d.sendInitialDimmerState(c)
			d.sendInitialDisplayState(c)
		}(client)

		go d.handleClient(conn)
	}
}

func (d *Daemon) handleClient(conn net.Conn) {
	defer func() {
		conn.Close()
		d.mu.Lock()
		d.dropClientLocked(conn)
		d.mu.Unlock()
		d.notifyChange()
	}()

	scanner := bufio.NewScanner(conn)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" {
			continue
		}

		// Support both plain text commands: "home", "next", "prev", "settings", "notifications"
		// and JSON payloads: {"cmd": "navigate", "target": "home"}
		if strings.HasPrefix(line, "{") {
			var msg struct {
				Type          string          `json:"type"`
				Cmd           string          `json:"cmd"`
				Target        string          `json:"target"`
				X             *int32          `json:"x"`
				Y             *int32          `json:"y"`
				Page          *uint32         `json:"page"`
				EntityID      string          `json:"entity_id"`
				Notifications *bool           `json:"notifications"`
				Settings      *bool           `json:"settings"`
				Brightness    *uint32         `json:"brightness"`
				VolumePct     *uint32         `json:"volume_pct"`
				Muted         *bool           `json:"muted"`
				State         *bool           `json:"state"`
				Shuffle       *bool           `json:"shuffle"`
				Repeat        string          `json:"repeat"`
				ReqID         string          `json:"req_id"`
				ID            string          `json:"id"`
				Action        string          `json:"action"`
				Service       string          `json:"service"`
				Data          json.RawMessage `json:"data"`
			}
			if err := json.Unmarshal([]byte(line), &msg); err == nil {
				if msg.Type == "state" {
					d.mu.Lock()
					if msg.Page != nil {
						d.st.CurrentPage = *msg.Page
					}
					if msg.Notifications != nil {
						d.st.NotificationsOpen = *msg.Notifications
					}
					if msg.Settings != nil {
						d.st.SettingsOpen = *msg.Settings
					}
					d.mu.Unlock()
					d.notifyChange()
					continue
				}

				cmd := msg.Cmd
				if cmd == "ui_ready" {
					d.markUIReady(conn)
					continue
				}
				if cmd == "wifi_setup_full" || cmd == "wifi_try_now" {
					d.requestWiFi(cmd)
					continue
				}
				if (cmd == "dimmer" || cmd == "brightness") && msg.Brightness != nil {
					go func(b uint32) {
						_ = d.SetDimmerBrightness(b)
					}(*msg.Brightness)
					continue
				}
				if (cmd == "dimmer" || cmd == "power") && msg.State != nil {
					go func(s bool) {
						_ = d.SetDimmerPower(s)
					}(*msg.State)
					continue
				}
				if cmd == "display_brightness" && msg.Brightness != nil {
					go func(b uint32) {
						_ = d.SetDisplayBrightness(b)
					}(*msg.Brightness)
					continue
				}
				if cmd == "media_volume" && msg.VolumePct != nil {
					go func(v uint32) {
						d.requestMediaChange("volume_set", v, false)
					}(*msg.VolumePct)
					continue
				}
				if cmd == "media_mute" && msg.Muted != nil {
					go func(m bool) {
						d.requestMediaChange("volume_mute", 0, m)
					}(*msg.Muted)
					continue
				}
				if cmd == "media_stop" {
					go d.requestMediaChange("stop", 0, false)
					continue
				}
				if cmd == "media_play" {
					go d.requestMediaChange("play", 0, false)
					continue
				}
				if cmd == "media_pause" {
					go d.requestMediaChange("pause", 0, false)
					continue
				}
				if cmd == "media_play_pause" {
					go d.requestMediaChange("play_pause", 0, false)
					continue
				}
				if cmd == "media_previous" {
					go d.requestMediaChange("previous", 0, false)
					continue
				}
				if cmd == "media_next" {
					go d.requestMediaChange("next", 0, false)
					continue
				}
				if cmd == "media_shuffle" && msg.Shuffle != nil {
					go func(s bool) {
						if d.media != nil {
							_, _ = d.media.SetShuffle(s)
						}
					}(*msg.Shuffle)
					continue
				}
				if cmd == "media_repeat" && msg.Repeat != "" {
					go func(r string) {
						if d.media != nil {
							_, _ = d.media.SetRepeat(r)
						}
					}(msg.Repeat)
					continue
				}
				if cmd == "camera_stream" && strings.TrimSpace(msg.EntityID) != "" {
					go d.requestCameraStream(strings.TrimSpace(msg.EntityID))
					continue
				}
				if cmd == "notify_minimize" || cmd == "notify_open" || cmd == "notify_action" || cmd == "notify_dismiss" || cmd == "notify_clear_all" {
					d.handleNotifyUIAction(cmd, msg.ID, msg.Action)
					continue
				}
				if cmd == "ha_action" && strings.TrimSpace(msg.EntityID) != "" && strings.TrimSpace(msg.Service) != "" {
					dataJSON := "{}"
					if len(msg.Data) > 0 {
						dataJSON = string(msg.Data)
					}
					go d.requestHAAction(strings.TrimSpace(msg.ReqID), strings.TrimSpace(msg.EntityID), strings.TrimSpace(msg.Service), dataJSON)
					continue
				}
				if cmd == "navigate" && msg.Target != "" {
					cmd = msg.Target
				}
				if cmd == "click" && msg.X != nil && msg.Y != nil {
					_ = d.Click(*msg.X, *msg.Y)
					continue
				}
				if cmd == "long_press" && msg.X != nil && msg.Y != nil {
					_ = d.LongPress(*msg.X, *msg.Y)
					continue
				}
				if cmd == "set_page" && msg.Page != nil {
					_ = d.SetPage(*msg.Page)
					continue
				}
				if cmd == "reboot" || cmd == "system.reboot" {
					_ = d.Reboot()
					continue
				}
				if cmd == "wake_display" {
					go func() { _ = d.WakeDisplay() }()
					continue
				}
				if cmd == "sleep_display" {
					go func() { _ = d.SleepDisplay() }()
					continue
				}
				if cmd == "set_lcd_deghoster" && msg.State != nil {
					go func(en bool) { _ = d.SetLcdDeghoster(en) }(*msg.State)
					continue
				}
				if cmd != "" {
					_ = d.Navigate(cmd)
				}
			}
		} else {
			// Plain string command
			parts := strings.Fields(line)
			if len(parts) == 0 {
				continue
			}
			cmd := strings.ToLower(parts[0])
			if (cmd == "brightness" || cmd == "dimmer") && len(parts) >= 2 {
				var val uint32
				if _, err := fmt.Sscanf(parts[1], "%d", &val); err == nil {
					go func(b uint32) {
						_ = d.SetDimmerBrightness(b)
					}(val)
					continue
				}
			}
			if cmd == "on" {
				go func() { _ = d.SetDimmerPower(true) }()
				continue
			}
			if cmd == "off" {
				go func() { _ = d.SetDimmerPower(false) }()
				continue
			}
			if cmd == "reboot" {
				_ = d.Reboot()
				continue
			}
			if cmd == "click" && len(parts) >= 3 {
				var x, y int32
				if _, err := fmt.Sscanf(parts[1], "%d", &x); err == nil {
					if _, err := fmt.Sscanf(parts[2], "%d", &y); err == nil {
						_ = d.Click(x, y)
						continue
					}
				}
			}
			_ = d.Navigate(cmd)
		}
	}
}

// HandleDisplayPowerState broadcasts display sleep/wake state to UI clients.
func (d *Daemon) HandleDisplayPowerState(asleep bool, brightnessPct uint32, nightActive bool) {
	d.broadcast(map[string]any{
		"cmd":            "display_state",
		"asleep":         asleep,
		"brightness_pct": brightnessPct,
		"night_active":   nightActive,
	})
}

// WakeDisplay asks mixpad_configd to wake the LCD out of Night Mode or manual sleep.
func (d *Daemon) WakeDisplay() error {
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	if conn == nil {
		return nil
	}
	var ok bool
	return conn.Object("org.mixpad.Config", "/org/mixpad/Config").Call("org.mixpad.Config.WakeDisplay", 0).Store(&ok)
}

// SleepDisplay asks mixpad_configd to turn off the LCD backlight until touched.
func (d *Daemon) SleepDisplay() error {
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	if conn == nil {
		return nil
	}
	var ok bool
	return conn.Object("org.mixpad.Config", "/org/mixpad/Config").Call("org.mixpad.Config.SleepDisplay", 0).Store(&ok)
}

func (d *Daemon) sendInitialDisplayState(client *clientConn) {
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	if conn == nil {
		return
	}
	var asleep, nightActive bool
	var pct uint32
	// A UI has just connected, so put the backlight right as well as reading the state: something else (the recovery LCD
	// during an update) may have changed the hardware since configd last wrote it. An older configd without the method
	// falls back to the plain read.
	cfg := conn.Object("org.mixpad.Config", "/org/mixpad/Config")
	call := cfg.Call("org.mixpad.Config.ReapplyDisplay", 0)
	if call.Err != nil {
		call = cfg.Call("org.mixpad.Config.GetDisplayPowerState", 0)
	}
	if err := call.Store(&asleep, &pct, &nightActive); err == nil {
		d.mu.Lock()
		_ = client.enc.Encode(map[string]any{
			"cmd":            "display_state",
			"asleep":         asleep,
			"brightness_pct": pct,
			"night_active":   nightActive,
		})
		d.mu.Unlock()
	}
	if vals, ok := d.readDisplayNamespace(conn); ok {
		d.setButtonPopupSettings(vals)
		enabled, timeoutSec := parseAutoHomeSettings(vals)
		deghoster := parseLcdDeghoster(vals)
		d.syncDeghosterState(deghoster)
		d.mu.Lock()
		_ = client.enc.Encode(map[string]any{
			"cmd":                   "display_settings",
			"auto_home_enabled":     enabled,
			"auto_home_timeout_sec": timeoutSec,
			"lcd_deghoster":         deghoster,
		})
		d.mu.Unlock()
	}
}

func (d *Daemon) readDisplayNamespace(conn *dbus.Conn) (map[string]string, bool) {
	if conn == nil {
		return nil, false
	}
	var vals map[string]string
	if err := conn.Object("org.mixpad.Config", "/org/mixpad/Config").Call("org.mixpad.Config.GetNamespace", 0, "display").Store(&vals); err != nil {
		return nil, false
	}
	return vals, true
}

func parseAutoHomeSettings(vals map[string]string) (bool, int) {
	enabled := strings.EqualFold(strings.TrimSpace(vals["auto_home_enabled"]), "true") || strings.TrimSpace(vals["auto_home_enabled"]) == "1"
	timeoutSec := 30
	if n, err := strconv.Atoi(strings.TrimSpace(vals["auto_home_timeout_sec"])); err == nil && n >= 1 && n <= 3600 {
		timeoutSec = n
	}
	return enabled, timeoutSec
}

func parseMediaPauseTimeoutSec(vals map[string]string) int {
	timeoutSec := 300
	if n, err := strconv.Atoi(strings.TrimSpace(vals["media_pause_timeout_sec"])); err == nil && n >= 0 && n <= 86400 {
		timeoutSec = n
	}
	return timeoutSec
}

func parseLcdDeghoster(vals map[string]string) bool {
	s := strings.TrimSpace(vals["lcd_deghoster"])
	return strings.EqualFold(s, "true") || s == "1"
}

const lcdDeghosterMaxDuration = 1 * time.Hour

func (d *Daemon) syncDeghosterState(enabled bool) {
	d.deghosterMu.Lock()
	defer d.deghosterMu.Unlock()
	if enabled {
		if !d.deghosterActive {
			d.deghosterActive = true
			if d.deghosterTimer != nil {
				d.deghosterTimer.Stop()
			}
			d.deghosterTimer = time.AfterFunc(lcdDeghosterMaxDuration, func() {
				_ = d.SetLcdDeghoster(false)
			})
			go d.triggerWakeDisplay()
		}
	} else {
		d.deghosterActive = false
		if d.deghosterTimer != nil {
			d.deghosterTimer.Stop()
			d.deghosterTimer = nil
		}
	}
}

// SetLcdDeghoster writes display.lcd_deghoster to org.mixpad.Config.
func (d *Daemon) SetLcdDeghoster(enabled bool) error {
	d.syncDeghosterState(enabled)
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	if conn == nil {
		return fmt.Errorf("no system bus")
	}
	val := "false"
	if enabled {
		val = "true"
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	obj := conn.Object("org.mixpad.Config", "/org/mixpad/Config")
	return obj.CallWithContext(ctx, "org.mixpad.Config.Set", 0, "display", map[string]string{
		"lcd_deghoster": val,
	}).Err
}

// RefreshDisplaySettings reads display.json from configd and broadcasts auto-home settings to UI clients.
func (d *Daemon) RefreshDisplaySettings() {
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	vals, ok := d.readDisplayNamespace(conn)
	if !ok {
		return
	}
	if d.media != nil {
		d.media.SetPauseTimeout(time.Duration(parseMediaPauseTimeoutSec(vals)) * time.Second)
	}
	d.setButtonPopupSettings(vals)
	enabled, timeoutSec := parseAutoHomeSettings(vals)
	deghoster := parseLcdDeghoster(vals)
	d.syncDeghosterState(deghoster)
	d.broadcast(map[string]any{
		"cmd":                   "display_settings",
		"auto_home_enabled":     enabled,
		"auto_home_timeout_sec": timeoutSec,
		"lcd_deghoster":         deghoster,
	})
}

func (d *Daemon) updateDimmerCacheLocked(props map[string]dbus.Variant) (rawChanged bool) {
	if curveVar, ok := props["Curve"]; ok {
		if s, ok := curveVar.Value().(string); ok {
			if id, valid := pl7211.CurveID(s); valid {
				d.dimmerCurve = id
			}
		}
	}
	if minVar, ok := props["MinBrightnessStep"]; ok {
		if u, ok := minVar.Value().(uint32); ok && u >= 1 {
			d.dimmerMinStep = u
		}
	}
	if maxVar, ok := props["MaxBrightnessStep"]; ok {
		if u, ok := maxVar.Value().(uint32); ok && u >= 1 {
			d.dimmerMaxStep = u
		}
	}
	if rawVar, ok := props["RawConductionStep"]; ok {
		if u, ok := rawVar.Value().(uint32); ok {
			d.dimmerRawStep = u
			d.dimmerHasRaw = true
			rawChanged = true
		}
	}
	return rawChanged
}

// HandleDimmerProperties extracts dimmer state changes and broadcasts them to UI clients.
func (d *Daemon) HandleDimmerProperties(props map[string]dbus.Variant) {
	d.applyCoordinatorButton(props)
	msg := map[string]any{"cmd": "dimmer_state"}
	hasData := false

	d.mu.Lock()
	rawChanged := d.updateDimmerCacheLocked(props)
	if rawChanged {
		hasData = true
	}
	curve, minStep, maxStep, rawStep, hasRaw := d.dimmerCurve, d.dimmerMinStep, d.dimmerMaxStep, d.dimmerRawStep, d.dimmerHasRaw
	d.mu.Unlock()

	if stateVar, ok := props["State"]; ok {
		if b, ok := stateVar.Value().(bool); ok {
			msg["state"] = b
			hasData = true
		}
	}
	if brightVar, ok := props["Brightness"]; ok {
		if u, ok := brightVar.Value().(uint32); ok {
			msg["brightness"] = u
			hasData = true
		}
	}
	if rawChanged || (hasData && hasRaw) {
		msg["actual_level"] = pl7211.UnmapCurve(curve, uint16(rawStep), uint16(minStep), uint16(maxStep))
		msg["raw_step"] = rawStep
	}
	if hasData {
		d.broadcast(msg)
	}
}

func (d *Daemon) sendInitialDimmerState(client *clientConn) {
	d.mu.RLock()
	conn := d.busConn
	d.mu.RUnlock()
	if conn == nil {
		return
	}
	obj := conn.Object("org.mixpad.DimmerCoordinator", "/org/mixpad/DimmerCoordinator")
	var props map[string]dbus.Variant
	if err := obj.Call("org.freedesktop.DBus.Properties.GetAll", 0, "org.mixpad.DimmerCoordinator").Store(&props); err == nil {
		d.applyCoordinatorButton(props)
		msg := map[string]any{"cmd": "dimmer_state"}
		d.mu.Lock()
		d.updateDimmerCacheLocked(props)
		if d.dimmerHasRaw {
			msg["actual_level"] = pl7211.UnmapCurve(d.dimmerCurve, uint16(d.dimmerRawStep), uint16(d.dimmerMinStep), uint16(d.dimmerMaxStep))
			msg["raw_step"] = d.dimmerRawStep
		}
		d.mu.Unlock()
		if stateVar, ok := props["State"]; ok {
			if b, ok := stateVar.Value().(bool); ok {
				msg["state"] = b
			}
		}
		if brightVar, ok := props["Brightness"]; ok {
			if u, ok := brightVar.Value().(uint32); ok {
				msg["brightness"] = u
			}
		}
		d.mu.Lock()
		_ = client.enc.Encode(msg)
		d.mu.Unlock()
	}
}

// HandleButtonAction is invoked when an org.mixpad.Button.Action signal is received.
func (d *Daemon) HandleButtonAction(gesture string, durationMs uint32) {
	d.mu.RLock()
	listen := d.st.ListenButton
	d.mu.RUnlock()

	if !listen {
		return
	}

	d.o.Log.Printf("Button gesture received for UI: %s (duration %d ms)", gesture, durationMs)
	switch gesture {
	case "double_click":
		_ = d.Navigate("next")
	case "triple_click":
		_ = d.Navigate("prev")
	case "hold_start":
		_ = d.Navigate("settings")
	}
}
