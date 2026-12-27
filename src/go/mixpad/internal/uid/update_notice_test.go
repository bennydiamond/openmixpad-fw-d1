package uid

import "testing"

func TestUpdateNotice(t *testing.T) {
	d := &Daemon{}
	rows := func() []HANotification {
		items, _ := d.notificationsPayloadLocked("")["notifications"].([]HANotification)
		return items
	}
	d.SetUpdateNotice("2026.12.3")
	if got := rows(); len(got) != 1 || got[0].UpdateVersion != "2026.12.3" || got[0].Severity != "silent" || !got[0].Minimized {
		t.Fatalf("notice: %+v", got)
	}
	// Home Assistant neither counts nor clears it.
	d.HandleHANotifyClear("")
	if active, _ := d.notificationCountsLocked(); active != 0 || len(rows()) != 1 {
		t.Fatalf("active=%d rows=%d", active, len(rows()))
	}
	d.handleNotifyUIAction("notify_open", updateNoticeID, "")
	if got := rows(); got[0].Minimized {
		t.Fatal("not opened")
	}
	d.handleNotifyUIAction("notify_dismiss", updateNoticeID, "")
	d.SetUpdateNotice("")
	d.SetUpdateNotice("2026.12.3")
	if len(rows()) != 0 {
		t.Fatal("a dismissed version came back")
	}
	d.SetUpdateNotice("2026.12.4")
	if len(rows()) != 1 {
		t.Fatal("a newer version is not shown")
	}
	d.SetUpdateNotice("")
	if len(rows()) != 0 {
		t.Fatal("not removed")
	}
	// Turning the release check off forgets the dismissal.
	d.SetUpdateNotice("2026.12.4")
	d.handleNotifyUIAction("notify_dismiss", updateNoticeID, "")
	d.ResetUpdateNotice()
	d.SetUpdateNotice("2026.12.4")
	if len(rows()) != 1 {
		t.Fatal("still dismissed after a reset")
	}
}
