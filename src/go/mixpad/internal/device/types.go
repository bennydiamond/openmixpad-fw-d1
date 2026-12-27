package device

import (
	"log"
	"time"

	"mixpad/internal/btd"
)

// Event represents a normalized state change or hardware event broadcast across transports.
type Event struct {
	Type string `json:"type"` // "state", "dimmer", "button", "display", "sensors", "config", "fault", "energy"
	Data any    `json:"data"`
}

// DimmerControl represents parameters for controlling the dimmer output.
type DimmerControl struct {
	State   string `json:"state,omitempty"`   // "ON" | "OFF" | "TOGGLE"
	Powered *bool  `json:"powered,omitempty"` // Legacy / Home Assistant helper
	// Brightness, BrightnessPct and Brightness255 are three spellings of one setting: give at most one.
	// 0 is off in all three; anything above 0 is on, never below 1%.
	Brightness    *uint32 `json:"brightness,omitempty"`     // 0..255 (Home Assistant's scale); same as Brightness255
	BrightnessPct *uint32 `json:"brightness_pct,omitempty"` // 0..100
	Brightness255 *uint32 `json:"brightness_255,omitempty"` // 0..255, the name Home Assistant uses for it
	Delta         *int32  `json:"delta,omitempty"`          // Step adjustment
	Mode          string  `json:"mode,omitempty"`           // "dimmer" | "switch"
	Curve         string  `json:"curve,omitempty"`          // "linear" | "logarithmic" | etc.
}

// DisplayControl represents parameters for controlling the LCD display & backlight.
type DisplayControl struct {
	State                string  `json:"state,omitempty"`          // "ON" | "OFF" | "TOGGLE"
	Powered              *bool   `json:"powered,omitempty"`        // Legacy helper
	Brightness           *uint32 `json:"brightness,omitempty"`     // 0..255
	BrightnessPct        *uint32 `json:"brightness_pct,omitempty"` // 0..100
	AutoBrightness       *bool   `json:"auto_brightness,omitempty"`
	NightModeEnabled     *bool   `json:"night_mode_enabled,omitempty"`
	NightBrightness      *int    `json:"night_brightness,omitempty"`
	NightScreenOff       *bool   `json:"night_screen_off,omitempty"`
	NightSleepTimeoutSec *int    `json:"night_sleep_timeout_sec,omitempty"`
	NightWakeOnButton    *bool   `json:"night_wake_on_button,omitempty"`
	NightStart           string  `json:"night_start,omitempty"`
	NightEnd             string  `json:"night_end,omitempty"`
	AutoHomeEnabled      *bool   `json:"auto_home_enabled,omitempty"`
	AutoHomeTimeoutSec   *int    `json:"auto_home_timeout_sec,omitempty"`
	ScreenCommand        string  `json:"screen_command,omitempty"`
}

// TimeControl represents parameters for configuring timezone, NTP, and system clock.
type TimeControl struct {
	Timezone   string `json:"timezone,omitempty"`
	NTPEnabled *bool  `json:"ntp_enabled,omitempty"`
	NTPServers string `json:"ntp_servers,omitempty"`
	DateTime   string `json:"datetime,omitempty"`
	Date       string `json:"date,omitempty"`
	Time       string `json:"time,omitempty"`
}

// WSCommand represents an incoming command from WebSocket clients.
type WSCommand struct {
	ID               any               `json:"id,omitempty"`
	Cmd              string            `json:"cmd"`
	Action           string            `json:"action,omitempty"`
	State            string            `json:"state,omitempty"`
	Powered          *bool             `json:"powered,omitempty"`
	Value            *uint32           `json:"value,omitempty"`
	Brightness       *uint32           `json:"brightness,omitempty"`
	BrightnessPct    *uint32           `json:"brightness_pct,omitempty"`
	Brightness255    *uint32           `json:"brightness_255,omitempty"`
	Delta            *int32            `json:"delta,omitempty"`
	Mode             string            `json:"mode,omitempty"`
	Curve            string            `json:"curve,omitempty"`
	Namespace        string            `json:"namespace,omitempty"`
	Settings         map[string]string `json:"settings,omitempty"`
	Command          string            `json:"command,omitempty"`
	AutoBrightness   *bool             `json:"auto_brightness,omitempty"`
	NightModeEnabled *bool             `json:"night_mode_enabled,omitempty"`
	X                *int32            `json:"x,omitempty"`
	Y                *int32            `json:"y,omitempty"`
	Page             *uint32           `json:"page,omitempty"`
}

// Options configures the Device Manager.
type Options struct {
	Bus        string      // "system" | "session" | address
	ScreenSock string      // IPC socket path for mixpad_drm_view
	LogPath    string      // Path to syslog file
	Log        *log.Logger // Logger
}

// Device is the primary interface for all hardware queries, controls, and event pub/sub.
// It is completely independent of HTTP, WebSockets, or any other transport.
type Device interface {
	// Queries
	GetSensors() map[string]any
	GetState() map[string]any
	GetInfo() map[string]any
	GetDimmer() map[string]any
	GetDisplay() map[string]any
	GetButton() map[string]any
	GetConfig() map[string]map[string]string
	GetConfigNamespace(ns string) (map[string]string, bool)
	GetWiFiStatus() map[string]any
	ScanWiFi(refresh bool) ([]map[string]any, error)
	GetThermal() map[string]any
	GetBluetooth() map[string]any
	GetBluetoothDevices() (btd.DevicesSnapshot, error)
	GetVoiceStatus() map[string]any
	SetRadioPressure(source, level, reason string)
	GetTime() map[string]any

	// Controls
	SetDimmer(ctrl DimmerControl) (map[string]any, error)
	ExecuteDimmerAction(action string, val *uint32, delta *int32, mode, curve string) (map[string]any, error)
	SetDisplay(ctrl DisplayControl) (map[string]any, error)
	SetThermal(target *float64, override *int32, gov string) (map[string]any, error)
	SetTime(ctrl TimeControl) (map[string]any, error)
	SyncTime() (map[string]any, error)
	SetConfigKey(namespace, key, value string) error
	SetConfigNamespace(namespace string, settings map[string]string) error
	ResetConfigNamespace(namespace string) error
	SendScreenCommand(command string) error
	SendScreenClick(x, y int32) error
	SendScreenLongPress(x, y int32) error
	SetUIPage(page uint32) error
	PreviewWidget(slotJSON, entitiesJSON string) error
	UIReady() (bool, error)
	SetHAStatus(associated, connected bool)
	SetHAEntityStates(entitiesJSON string)
	SendHAActionResult(reqID string, ok bool, errMsg string)
	SendHANotify(payloadJSON string)
	SendHANotifyClear(tag string)
	SetUpdateNotice(version string)
	ResetUpdateNotice()
	SetMediaState(volumePct uint32, muted, videoActive bool)
	GetMediaStatus() (map[string]any, error)
	MediaControl(cmdJSON string) (map[string]any, error)
	ExecuteWSCommand(cmd WSCommand) (any, error)
	ConnectWiFi(ssid, password string) error
	Reboot() error
	// CommitSettings writes the settings still held in memory to flash (as before a reboot, without it).
	CommitSettings() error

	// Pub/Sub
	Subscribe() (ch <-chan Event, cancel func())
	Close() error
}

// ButtonStats represents cached button gesture telemetry.
type ButtonStats struct {
	LastGesture  string
	LastDuration uint32
	LastTime     time.Time
	PressCount   uint32
}
