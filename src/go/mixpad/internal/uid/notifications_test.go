package uid

import (
	"testing"
)

func TestVolatileNotificationsQueue(t *testing.T) {
	d := New(Options{})

	// critical & normal open popup; background & silent arrive minimized in the drawer.
	d.HandleHANotify(`{"title":"Smoke","message":"Kitchen smoke","severity":"critical"}`)
	d.HandleHANotify(`{"title":"Info","message":"Mail arrived","severity":"background"}`)
	d.HandleHANotify(`{"title":"Quiet","message":"Backup done","severity":"silent"}`)
	d.HandleHANotify(`{"title":"Door","message":"Doorbell","severity":"normal"}`)

	d.mu.RLock()
	got := append([]HANotification(nil), d.notifications...)
	d.mu.RUnlock()

	if len(got) != 4 {
		t.Fatalf("expected 4 notifications, got %d", len(got))
	}
	if got[0].Severity != "normal" || !got[0].ShowPopup || got[0].Minimized {
		t.Fatalf("expected newest normal with show_popup=true, got %+v", got[0])
	}
	if got[1].Severity != "silent" || got[1].ShowPopup || !got[1].Minimized {
		t.Fatalf("expected silent -> minimized, got %+v", got[1])
	}
	if got[2].Severity != "background" || got[2].ShowPopup || !got[2].Minimized {
		t.Fatalf("expected background -> minimized, got %+v", got[2])
	}
	if got[3].Severity != "critical" || !got[3].ShowPopup || got[3].Minimized {
		t.Fatalf("expected critical to force show_popup=true, got %+v", got[3])
	}

	// Minimize, reopen, dismiss, clear all.
	critID := got[3].ID
	d.handleNotifyUIAction("notify_minimize", critID)
	d.mu.RLock()
	if !d.notifications[3].Minimized {
		t.Fatalf("expected minimize to set Minimized=true")
	}
	d.mu.RUnlock()

	d.handleNotifyUIAction("notify_open", critID)
	d.mu.RLock()
	if d.notifications[3].Minimized {
		t.Fatalf("expected open to set Minimized=false")
	}
	d.mu.RUnlock()

	d.handleNotifyUIAction("notify_dismiss", critID)
	d.mu.RLock()
	if len(d.notifications) != 3 {
		t.Fatalf("expected 3 notifications after dismiss, got %d", len(d.notifications))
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
