package uid

import (
	"strings"
	"time"
)

// The "a new release is available" row of the notification drawer. It comes from the device, not from Home
// Assistant, so it is kept apart from d.notifications: Home Assistant neither clears nor counts it, and hears
// nothing about it. It is RAM only, as is its dismissal.
const updateNoticeID = "update"

type updateNotice struct {
	version   string // the release on offer; empty for none
	dismissed string // the version the user dismissed, which is not shown again
	open      bool   // its popup is in the foreground
	createdAt int64
}

func (n updateNotice) visible() bool { return n.version != "" && n.version != n.dismissed }

// item is the drawer row: silent, so it sorts last and never pops up or sounds by itself. The UI writes its
// words, in the device's language.
func (n updateNotice) item() HANotification {
	return HANotification{
		ID:            updateNoticeID,
		Severity:      "silent",
		Minimized:     !n.open,
		CreatedAt:     n.createdAt,
		UpdateVersion: n.version,
	}
}

// SetUpdateNotice shows the release on offer, replaces the one shown, or with an empty version removes it.
func (d *Daemon) SetUpdateNotice(version string) {
	version = strings.TrimSpace(version)
	d.mu.Lock()
	if d.update.version == version {
		d.mu.Unlock()
		return
	}
	d.update.version = version
	d.update.createdAt = time.Now().UnixMilli()
	if version == "" {
		d.update.open = false
	}
	payload := d.notificationsPayloadLocked("")
	d.mu.Unlock()
	d.broadcast(payload)
}

// ResetUpdateNotice removes the notice and forgets what was dismissed, for when the device's release check is
// turned off: turned on again, it announces the release anew.
func (d *Daemon) ResetUpdateNotice() {
	d.mu.Lock()
	shown := d.update.visible()
	d.update = updateNotice{}
	payload := d.notificationsPayloadLocked("")
	d.mu.Unlock()
	if shown {
		d.broadcast(payload)
	}
}

// updateNoticeActionLocked applies a UI command to the notice; it returns the popup to open, and whether
// anything changed. Commands about other notifications only close the notice's popup, or dismiss it with them.
func (d *Daemon) updateNoticeActionLocked(cmd, id string) (openID string, changed bool) {
	switch {
	case cmd == "notify_clear_all" && d.update.visible():
		d.update.dismissed, d.update.open, changed = d.update.version, false, true
	case id != updateNoticeID:
		if cmd == "notify_open" && d.update.open {
			d.update.open, changed = false, true
		}
	case !d.update.visible():
	case cmd == "notify_open":
		d.update.open, openID, changed = true, updateNoticeID, true
	case cmd == "notify_minimize":
		changed, d.update.open = d.update.open, false
	case cmd == "notify_dismiss":
		d.update.dismissed, d.update.open, changed = d.update.version, false, true
	}
	return openID, changed
}
