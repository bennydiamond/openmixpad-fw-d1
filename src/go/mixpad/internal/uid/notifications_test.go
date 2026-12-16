package uid

import (
	"testing"
)

func TestVolatileNotificationsQueue(t *testing.T) {
	d := New(Options{})

	// critical & normal open popup; background & silent arrive minimized in the drawer.
	d.HandleHANotify(`{"title":"Door","message":"Doorbell","severity":"normal"}`)
	d.HandleHANotify(`{"title":"Info","message":"Mail arrived","severity":"background"}`)
	d.HandleHANotify(`{"title":"Quiet","message":"Backup done","severity":"silent"}`)
	d.HandleHANotify(`{"title":"Smoke","message":"Kitchen smoke","severity":"critical"}`)

	d.mu.RLock()
	got := append([]HANotification(nil), d.notifications...)
	d.mu.RUnlock()

	if len(got) != 4 {
		t.Fatalf("expected 4 notifications, got %d", len(got))
	}
	if got[0].Severity != "critical" || !got[0].ShowPopup || got[0].Minimized {
		t.Fatalf("expected critical to force show_popup=true, got %+v", got[0])
	}
	if got[1].Severity != "silent" || got[1].ShowPopup || !got[1].Minimized {
		t.Fatalf("expected silent -> minimized, got %+v", got[1])
	}
	if got[2].Severity != "background" || got[2].ShowPopup || !got[2].Minimized {
		t.Fatalf("expected background -> minimized, got %+v", got[2])
	}
	if got[3].Severity != "normal" || !got[3].ShowPopup || !got[3].Minimized {
		t.Fatalf("expected normal with show_popup=true superseded by critical, got %+v", got[3])
	}

	// Minimize, reopen, dismiss, clear all.
	critID := got[0].ID
	d.handleNotifyUIAction("notify_minimize", critID, "")
	d.mu.RLock()
	if !d.notifications[0].Minimized {
		t.Fatalf("expected minimize to set Minimized=true")
	}
	d.mu.RUnlock()

	d.handleNotifyUIAction("notify_open", critID, "")
	d.mu.RLock()
	if d.notifications[0].Minimized {
		t.Fatalf("expected open to set Minimized=false")
	}
	d.mu.RUnlock()

	d.handleNotifyUIAction("notify_dismiss", critID, "")
	d.mu.RLock()
	if len(d.notifications) != 3 {
		t.Fatalf("expected 3 notifications after dismiss, got %d", len(d.notifications))
	}
	d.mu.RUnlock()

	d.handleNotifyUIAction("notify_clear_all", "", "")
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

func TestNotificationsPhase2Lifecycle(t *testing.T) {
	var events []string
	var lastActive, lastCrit int
	d := New(Options{
		OnHANotifyEvent: func(tag, action, severity string) {
			events = append(events, tag+":"+action+":"+severity)
		},
		OnHANotifyState: func(active, critical int) {
			lastActive, lastCrit = active, critical
		},
	})

	// 1. Tag replacement + TTL.
	d.HandleHANotify(`{"tag":"door","title":"Door","message":"v1","severity":"critical"}`)
	d.HandleHANotify(`{"tag":"door","title":"Door","message":"v2","severity":"critical"}`)
	d.HandleHANotify(`{"tag":"quiet","title":"Quiet","message":"s","severity":"silent"}`)
	d.HandleHANotify(`{"tag":"temp","title":"Temp","message":"ttl","severity":"background","ttl":5}`)

	d.mu.RLock()
	if len(d.notifications) != 3 {
		t.Fatalf("expected 3 notifications after tag replace, got %d", len(d.notifications))
	}
	crit := d.notifications[2]
	if crit.Message != "v2" {
		t.Fatalf("expected replaced critical message v2, got %+v", crit)
	}
	if lastActive != 3 || lastCrit != 1 {
		t.Fatalf("expected state (3, 1), got (%d, %d)", lastActive, lastCrit)
	}
	expAt := d.notifications[0].ExpiresAt
	d.mu.RUnlock()

	// 2. Dismiss critical -> clears in one tap + emits dismiss event.
	d.handleNotifyUIAction("notify_dismiss", crit.ID, "")
	d.mu.RLock()
	if len(d.notifications) != 2 {
		t.Fatalf("expected dismiss to clear notification, got %d", len(d.notifications))
	}
	d.mu.RUnlock()
	if len(events) != 1 || events[0] != "door:dismiss:critical" {
		t.Fatalf("expected door:dismiss:critical event, got %v", events)
	}
	if lastActive != 2 || lastCrit != 0 {
		t.Fatalf("expected state (2, 0) after ack, got (%d, %d)", lastActive, lastCrit)
	}

	// 3. TTL sweep expires temp notification.
	d.sweepExpiredNotifications(expAt + 1)
	d.mu.RLock()
	if len(d.notifications) != 1 {
		t.Fatalf("expected 1 notification after TTL expiry, got %d", len(d.notifications))
	}
	d.mu.RUnlock()

	// 4. Remote clear by tag, then clear all.
	d.HandleHANotifyClear("quiet")
	if lastActive != 0 || lastCrit != 0 {
		t.Fatalf("expected state (0, 0) after tag clear, got (%d, %d)", lastActive, lastCrit)
	}
	d.HandleHANotify(`{"tag":"extra","title":"Extra","message":"x","severity":"normal"}`)
	d.HandleHANotifyClear("")
	if lastActive != 0 || lastCrit != 0 {
		t.Fatalf("expected state (0, 0) after clear all, got (%d, %d)", lastActive, lastCrit)
	}

	// 5. Priority-based popup superseding: lower priority does not override; same/higher priority supersedes.
	d.HandleHANotify(`{"tag":"c1","title":"Crit","message":"Fire","severity":"critical"}`)
	d.HandleHANotify(`{"tag":"n1","title":"Norm","message":"Mail","severity":"normal"}`)
	d.mu.RLock()
	if len(d.notifications) != 2 {
		t.Fatalf("expected 2 notifications, got %d", len(d.notifications))
	}
	if !d.notifications[0].Minimized {
		t.Fatalf("expected incoming normal notification to stay minimized while critical is open")
	}
	if d.notifications[1].Minimized {
		t.Fatalf("expected open critical notification to remain open")
	}
	d.mu.RUnlock()

	// Same priority (critical over critical) supersedes.
	d.HandleHANotify(`{"tag":"c2","title":"Crit2","message":"Leak","severity":"critical"}`)
	d.mu.RLock()
	if d.notifications[0].Minimized || !d.notifications[2].Minimized {
		t.Fatalf("expected newer critical to supersede older critical popup")
	}
	d.mu.RUnlock()

	// Updating a currently-open silent/background popup by tag keeps it open in place.
	d.HandleHANotify(`{"tag":"s1","title":"Silent","message":"v1","severity":"silent"}`)
	d.mu.RLock()
	sID := d.notifications[0].ID
	d.mu.RUnlock()
	d.handleNotifyUIAction("notify_open", sID, "")
	d.HandleHANotify(`{"tag":"s1","title":"Silent","message":"v2","severity":"silent"}`)
	d.mu.RLock()
	if d.notifications[0].Tag != "s1" || d.notifications[0].Message != "v2" || d.notifications[0].Minimized {
		t.Fatalf("expected open silent popup updated by tag to stay open, got %+v", d.notifications[0])
	}
	d.mu.RUnlock()

	// 6. Phase 3a & 3c: custom actions (with optional entity_id) parsed & notify_action emits custom action id and clears.
	d.HandleHANotify(`{"tag":"lock_1","title":"Front Door","message":"Left unlocked","severity":"normal","actions":[{"id":"lock","title":"Lock","entity_id":"lock.front_door"},{"id":"ignore","title":"Ignore"}]}`)
	d.mu.RLock()
	if len(d.notifications[0].Actions) != 2 || d.notifications[0].Actions[0].ID != "lock" || d.notifications[0].Actions[0].EntityID != "lock.front_door" {
		t.Fatalf("expected 2 actions with entity_id, got %+v", d.notifications[0].Actions)
	}
	lockNotifID := d.notifications[0].ID
	d.mu.RUnlock()
	events = nil
	d.handleNotifyUIAction("notify_action", lockNotifID, "lock")
	if len(events) != 1 || events[0] != "lock_1:lock:normal" {
		t.Fatalf("expected lock_1:lock:normal event, got %v", events)
	}
}
