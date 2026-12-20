package uid

import (
	"context"
	"sync"
	"testing"
	"time"

	"mixpad/internal/media"
)

type fakeChimePlayer struct {
	mu    sync.Mutex
	calls []string
	vols  []int
}

func (f *fakeChimePlayer) Play(ctx context.Context, sound string, volume *int) error {
	f.mu.Lock()
	f.calls = append(f.calls, sound)
	if volume != nil {
		f.vols = append(f.vols, *volume)
	} else {
		f.vols = append(f.vols, -1)
	}
	f.mu.Unlock()
	return nil
}

func (f *fakeChimePlayer) count() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.calls)
}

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

	d.mu.Lock()
	d.haConnected = true
	d.mu.Unlock()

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

func TestHANotificationsPhase4ChimeAndWake(t *testing.T) {
	for _, name := range []string{"chime", "doorbell", "alert", "alarm", "ping"} {
		if pcm := synthesizeChimePCM(name); len(pcm) < 40000 {
			t.Fatalf("expected synthesized PCM for %s, got %d bytes", name, len(pcm))
		}
	}

	nightActive := true
	wakeCount := 0
	var wakeMu sync.Mutex
	player := &fakeChimePlayer{}

	d := New(Options{
		ChimePlayer:      player,
		NightModeChecker: func() bool { return nightActive },
		WakeDisplayFn: func() error {
			wakeMu.Lock()
			wakeCount++
			wakeMu.Unlock()
			return nil
		},
	})

	// 1. Night mode suppresses non-critical sound, but wake_screen still wakes display.
	d.HandleHANotify(`{"tag":"n1","message":"Front door","severity":"normal","sound":"doorbell","wake_screen":true}`)
	time.Sleep(50 * time.Millisecond)
	if player.count() != 0 {
		t.Fatalf("expected night mode to suppress non-critical chime, got %d plays", player.count())
	}
	wakeMu.Lock()
	wc := wakeCount
	wakeMu.Unlock()
	if wc != 1 {
		t.Fatalf("expected wake_screen to trigger WakeDisplayFn once, got %d", wc)
	}

	// 2. Critical overrides night mode and plays once at explicit volume, keeping display awake until minimized/dismissed.
	d.HandleHANotify(`{"tag":"c1","message":"Leak!","severity":"critical","sound":"alarm","volume":90,"keep_awake":true}`)
	deadline := time.Now().Add(500 * time.Millisecond)
	for time.Now().Before(deadline) && player.count() == 0 {
		time.Sleep(10 * time.Millisecond)
	}
	if player.count() == 0 {
		t.Fatalf("expected critical notification to override night mode and play chime")
	}
	player.mu.Lock()
	gotVol := player.vols[0]
	player.mu.Unlock()
	if gotVol != 90 {
		t.Fatalf("expected volume 90, got %d", gotVol)
	}

	// Dismissing releases keep_awake.
	d.mu.RLock()
	critID := d.notifications[0].ID
	d.mu.RUnlock()
	d.handleNotifyUIAction("notify_dismiss", critID, "")
	d.mu.RLock()
	hasKeepAwake := d.keepAwakeCancel != nil
	d.mu.RUnlock()
	if hasKeepAwake {
		t.Fatalf("expected keepAwake to stop on dismiss")
	}
}

func TestHANotificationsSticky(t *testing.T) {
	var events []string
	d := New(Options{
		OnHANotifyEvent: func(tag, action, severity string) {
			events = append(events, tag+":"+action+":"+severity)
		},
	})
	d.mu.Lock()
	d.haConnected = true
	d.mu.Unlock()
	d.HandleHANotify(`{"tag":"door_open","title":"Garage","message":"Open","severity":"normal","sticky":true,"actions":[{"id":"close","title":"Close"}]}`)
	d.mu.RLock()
	if len(d.notifications) != 1 || !d.notifications[0].Sticky {
		t.Fatalf("expected sticky notification, got %+v", d.notifications)
	}
	sid := d.notifications[0].ID
	d.mu.RUnlock()

	// Dismiss on device is ignored for sticky notifications.
	d.handleNotifyUIAction("notify_dismiss", sid, "")
	d.mu.RLock()
	if len(d.notifications) != 1 {
		t.Fatalf("sticky notification must not be dismissed on device")
	}
	d.mu.RUnlock()

	// Custom action fires event and minimizes sticky notification without removing it.
	d.handleNotifyUIAction("notify_action", sid, "close")
	d.mu.RLock()
	if len(d.notifications) != 1 || !d.notifications[0].Minimized {
		t.Fatalf("expected sticky notification to stay minimized after action, got %+v", d.notifications)
	}
	d.mu.RUnlock()
	if len(events) != 1 || events[0] != "door_open:close:normal" {
		t.Fatalf("expected door_open:close:normal event, got %v", events)
	}

	// Only clear_notification removes sticky notification while HA is connected.
	d.HandleHANotifyClear("door_open")
	d.mu.RLock()
	if len(d.notifications) != 0 {
		t.Fatalf("expected clear_notification to remove sticky notification")
	}
	d.mu.RUnlock()

	// When HA link is severed, sticky notifications become dismissable on device.
	d.HandleHANotify(`{"tag":"door_open_2","title":"Garage","message":"Open","severity":"normal","sticky":true,"hold_to_confirm":true}`)
	d.mu.Lock()
	if !d.notifications[0].HoldToConfirm {
		d.mu.Unlock()
		t.Fatalf("expected hold_to_confirm to be preserved, got %+v", d.notifications[0])
	}
	d.haConnected = false
	sid2 := d.notifications[0].ID
	d.mu.Unlock()
	d.handleNotifyUIAction("notify_dismiss", sid2, "")
	d.mu.RLock()
	if len(d.notifications) != 0 {
		t.Fatalf("expected severed HA link to allow dismissing sticky notification")
	}
	d.mu.RUnlock()
}

func TestHANotificationsPhase5ImageFile(t *testing.T) {
	d := New(Options{})
	d.HandleHANotify(`{"tag":"img_1","title":"Cam","message":"Motion","image_file":"/tmp/mixpad_pictures/notify-abc123.jpg"}`)
	d.mu.RLock()
	if len(d.notifications) != 1 || d.notifications[0].ImageFile != "/tmp/mixpad_pictures/notify-abc123.jpg" {
		t.Fatalf("expected image_file preserved, got %+v", d.notifications)
	}
	d.mu.RUnlock()
}

func TestBLEImprovIdentify(t *testing.T) {
	chimes := &fakeChimePlayer{}
	woken := make(chan struct{}, 4)
	d := New(Options{
		ChimePlayer: chimes,
		WakeDisplayFn: func() error {
			woken <- struct{}{}
			return nil
		},
	})
	d.BLEImprovIdentify(120)
	select {
	case <-woken:
	case <-time.After(500 * time.Millisecond):
		t.Fatalf("expected WakeDisplayFn to be called")
	}
	time.Sleep(180 * time.Millisecond)
	chimes.mu.Lock()
	calls := len(chimes.calls)
	var firstSound string
	var firstVol int
	if calls > 0 {
		firstSound = chimes.calls[0]
		firstVol = chimes.vols[0]
	}
	chimes.mu.Unlock()
	if calls == 0 || firstSound != "/oem/audio/improv_identify.wav" || firstVol != 95 {
		t.Fatalf("expected loud identify wav (vol 95), got calls=%d sound=%q vol=%d", calls, firstSound, firstVol)
	}
	// Calling a second time restarts cleanly.
	d.BLEImprovIdentify(80)
	time.Sleep(120 * time.Millisecond)
}

type fakeMediaBackend struct {
	mu      sync.Mutex
	stopped bool
	done    chan struct{}
}

func (f *fakeMediaBackend) SetVolumePct(int) error { return nil }

func (f *fakeMediaBackend) StartStream(ctx context.Context, _ string) (func() error, func(bool) error, func(), error) {
	f.mu.Lock()
	f.done = make(chan struct{})
	done := f.done
	f.mu.Unlock()
	waitFn := func() error {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-done:
			return nil
		}
	}
	pauseFn := func(bool) error { return nil }
	stopFn := func() {
		f.mu.Lock()
		defer f.mu.Unlock()
		if !f.stopped {
			f.stopped = true
			close(done)
		}
	}
	return waitFn, pauseFn, stopFn, nil
}

func TestHADissociationStopsMediaAndClearsState(t *testing.T) {
	backend := &fakeMediaBackend{}
	d := New(Options{MediaBackend: backend})
	d.SetHAStatus(true, true)
	d.SetEntityStates(`{"light.kitchen":{"state":"on"}}`)
	d.HandleHANotify(`{"title":"Alert","message":"Check","severity":"normal"}`)

	if _, err := d.MediaControlJSON(`{"action":"play_media","media_content_id":"http://ha.local:8123/stream.m3u8","media_content_type":"application/x-mpegURL"}`); err != nil {
		t.Fatalf("play_media failed: %v", err)
	}
	if st := d.media.State(); st.State != media.StatePlaying {
		t.Fatalf("expected media playing before dissociation, got %s", st.State)
	}

	d.SetHAStatus(false, false)

	if st := d.media.State(); st.State != media.StateIdle {
		t.Fatalf("expected media idle after dissociation, got %s", st.State)
	}
	backend.mu.Lock()
	stopped := backend.stopped
	backend.mu.Unlock()
	if !stopped {
		t.Fatalf("expected media backend stream to be stopped on dissociation")
	}
	d.mu.RLock()
	nCount := len(d.notifications)
	entities := d.haEntityStates
	d.mu.RUnlock()
	if nCount != 0 {
		t.Fatalf("expected 0 notifications after dissociation, got %d", nCount)
	}
	if entities != "" {
		t.Fatalf("expected haEntityStates cleared after dissociation, got %q", entities)
	}
}
