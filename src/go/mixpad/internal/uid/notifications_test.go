package uid

import (
	"testing"
)

func TestVolatileNotificationsQueue(t *testing.T) {
	d := New(Options{})

	// Critical forces show_popup=true even if requested false.
	d.HandleHANotify(`{"title":"Smoke","message":"Kitchen smoke","severity":"critical","show_popup":false}`)
	d.HandleHANotify(`{"title":"Info","message":"Mail arrived","severity":"normal","show_popup":false}`)
	d.HandleHANotify(`{"title":"Quiet","message":"Backup done","severity":"silent","show_popup":true}`)

	d.mu.RLock()
	got := append([]HANotification(nil), d.notifications...)
	d.mu.RUnlock()

	if len(got) != 3 {
		t.Fatalf("expected 3 notifications, got %d", len(got))
	}
	if got[0].Severity != "silent" || got[0].Minimized {
		t.Fatalf("expected newest silent with show_popup=true, got %+v", got[0])
	}
	if got[1].Severity != "normal" || !got[1].Minimized {
		t.Fatalf("expected normal with show_popup=false -> minimized, got %+v", got[1])
	}
	if got[2].Severity != "critical" || !got[2].ShowPopup || got[2].Minimized {
		t.Fatalf("expected critical to force show_popup=true, got %+v", got[2])
	}

	// Minimize, reopen, dismiss, clear all.
	critID := got[2].ID
	d.handleNotifyUIAction("notify_minimize", critID)
	d.mu.RLock()
	if !d.notifications[2].Minimized {
		t.Fatalf("expected minimize to set Minimized=true")
	}
	d.mu.RUnlock()

	d.handleNotifyUIAction("notify_open", critID)
	d.mu.RLock()
	if d.notifications[2].Minimized {
		t.Fatalf("expected open to set Minimized=false")
	}
	d.mu.RUnlock()

	d.handleNotifyUIAction("notify_dismiss", critID)
	d.mu.RLock()
	if len(d.notifications) != 2 {
		t.Fatalf("expected 2 notifications after dismiss, got %d", len(d.notifications))
	}
	d.mu.RUnlock()

	d.handleNotifyUIAction("notify_clear_all", "")
	d.mu.RLock()
	if len(d.notifications) != 0 {
		t.Fatalf("expected 0 notifications after clear_all, got %d", len(d.notifications))
	}
	d.mu.RUnlock()

	// Dissociating from HA wipes any queued notifications.
	d.SetHAStatus(true, true)
	d.HandleHANotify(`{"title":"Door","message":"Open","severity":"normal"}`)
	d.SetHAStatus(false, false)
	d.mu.RLock()
	if len(d.notifications) != 0 {
		t.Fatalf("expected dissociation to wipe notifications, got %d", len(d.notifications))
	}
	d.mu.RUnlock()
}
