package uid

import (
	"strconv"
	"strings"

	"github.com/godbus/dbus/v5"
)

// The LCD's brightness popup on a press of the physical button: every gesture the button makes, while it controls the
// local light and that light is a dimmer, is passed to the touch UI, which opens the popup or restarts its countdown.

const defaultButtonPopupSec = 10

type buttonPopup struct {
	enabled       bool // display.button_popup_enabled
	timeoutSec    int  // display.button_popup_timeout_sec
	controlsLight bool // coordinator.listen_button
}

// setButtonPopupSettings takes the popup's settings from the display namespace. An older configd has none: defaults.
func (d *Daemon) setButtonPopupSettings(display map[string]string) {
	enabled := strings.TrimSpace(display["button_popup_enabled"]) != "false"
	timeoutSec := defaultButtonPopupSec
	if n, err := strconv.Atoi(strings.TrimSpace(display["button_popup_timeout_sec"])); err == nil && n >= 1 && n <= 300 {
		timeoutSec = n
	}
	d.mu.Lock()
	d.popup.enabled, d.popup.timeoutSec = enabled, timeoutSec
	d.mu.Unlock()
}

// setButtonControlsLight records whether the physical button drives the local light.
func (d *Daemon) setButtonControlsLight(on bool) {
	d.mu.Lock()
	d.popup.controlsLight = on
	d.mu.Unlock()
}

// applyCoordinatorButton reads ListenButton from the coordinator's properties: a change made over D-Bus reaches configd
// without a NamespaceChanged signal, so watching the coordinator namespace is not enough.
func (d *Daemon) applyCoordinatorButton(props map[string]dbus.Variant) {
	if v, ok := props["ListenButton"]; ok {
		if on, ok := v.Value().(bool); ok {
			d.setButtonControlsLight(on)
		}
	}
}

// NotifyButtonActivity tells the touch UI about a gesture of the physical button when the brightness popup applies.
func (d *Daemon) NotifyButtonActivity(gesture string) {
	d.mu.RLock()
	p, mode := d.popup, d.mode
	d.mu.RUnlock()
	if !p.enabled || !p.controlsLight || mode != "dimmer" {
		return
	}
	d.broadcast(map[string]any{"cmd": "button_activity", "gesture": gesture, "timeout_sec": p.timeoutSec})
}
