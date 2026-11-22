package webd

import (
	"context"
	"encoding/json"
	"strings"
	"sync"
	"time"

	"mixpad/internal/device"
)

// A camera's card shows a snapshot, and while the card is on the screen that snapshot is fetched again at a steady
// pace: every second for a 2u or 3u card and every two seconds for a 1u card, which looks like slow video without any
// decoding. Nothing is fetched while the page is not showing, while the display is asleep, or while the video player
// has the screen, and a fetch that is still running is never started twice.
const (
	cameraRefreshLarge = time.Second     // 2u and 3u cards
	cameraRefreshSmall = 2 * time.Second // 1u cards
	cameraRetryAfter   = 10 * time.Second
	cameraTick         = 250 * time.Millisecond
	cameraWantedTTL    = 5 * time.Second // how long the layout is trusted before it is read again
)

// wantedCamera is a camera whose snapshot is wanted fresh, and how often.
type wantedCamera struct {
	ID    string
	Every time.Duration
}

func isCameraEntity(id string) bool { return strings.HasPrefix(id, "camera.") }

// wantedCameras lists the cameras on the page being shown. Page 0 is the main page; page N is the Nth page of the
// layout. A camera on the page twice is refreshed at the faster pace.
func wantedCameras(ui map[string]string, page int) []wantedCamera {
	type slotStub struct {
		EntityID string `json:"entity_id"`
		Size     string `json:"size"`
	}
	type pageStub struct {
		Slots []slotStub `json:"slots"`
	}
	var slots []slotStub
	if page == 0 {
		var mp pageStub
		if raw := strings.TrimSpace(ui["main_page"]); raw != "" && json.Unmarshal([]byte(raw), &mp) == nil {
			slots = mp.Slots
		}
	} else {
		var pages []pageStub
		if raw := strings.TrimSpace(ui["pages"]); raw != "" && json.Unmarshal([]byte(raw), &pages) == nil && page-1 < len(pages) {
			slots = pages[page-1].Slots
		}
	}
	var out []wantedCamera
	index := map[string]int{}
	for _, sl := range slots {
		id := strings.TrimSpace(sl.EntityID)
		if !isCameraEntity(id) {
			continue
		}
		every := cameraRefreshLarge
		if sl.Size == "" || sl.Size == "small" {
			every = cameraRefreshSmall
		}
		if i, ok := index[id]; ok {
			if every < out[i].Every {
				out[i].Every = every
			}
			continue
		}
		index[id] = len(out)
		out = append(out, wantedCamera{ID: id, Every: every})
	}
	return out
}

// cameraView is what decides whether snapshots are refreshed: the page showing, whether the display is awake, and
// whether the video player has the screen. It follows the device's events.
type cameraView struct {
	mu     sync.Mutex
	page   int
	asleep bool
	video  bool
}

func asInt(v any) (int, bool) {
	switch n := v.(type) {
	case uint32:
		return int(n), true
	case int:
		return n, true
	case int64:
		return int(n), true
	case float64:
		return int(n), true
	}
	return 0, false
}

func (v *cameraView) observe(ev device.Event) {
	m, ok := ev.Data.(map[string]any)
	if !ok {
		return
	}
	v.mu.Lock()
	defer v.mu.Unlock()
	switch ev.Type {
	case "display":
		if p, ok := asInt(m["current_page"]); ok {
			v.page = p
		}
		if a, ok := m["asleep"].(bool); ok {
			v.asleep = a
		}
	case "media":
		// The media status leaves `video_active` out when it is false (omitempty), so a status without it means the
		// video player is not showing anything: reading only the key's presence would leave this stuck on "playing".
		active, _ := m["video_active"].(bool)
		v.video = active
	}
}

// showing reports the page on screen, and false when nothing should be refreshed now.
func (v *cameraView) showing() (page int, ok bool) {
	v.mu.Lock()
	defer v.mu.Unlock()
	return v.page, !v.asleep && !v.video
}

// startCameraRefresh keeps the snapshots of the cameras on the page being shown fresh (see the constants above).
func (s *Server) startCameraRefresh(ctx context.Context) {
	if s.dev == nil {
		return
	}
	s.camView.observe(device.Event{Type: "display", Data: s.dev.GetDisplay()})
	if st, err := s.dev.GetMediaStatus(); err == nil {
		s.camView.observe(device.Event{Type: "media", Data: st})
	}
	go func() {
		t := time.NewTicker(cameraTick)
		defer t.Stop()
		var wanted []wantedCamera
		wantedPage, wantedAt := -1, time.Time{}
		for {
			select {
			case <-ctx.Done():
				return
			case now := <-t.C:
				page, ok := s.camView.showing()
				if !ok {
					continue
				}
				if page != wantedPage || now.Sub(wantedAt) > cameraWantedTTL {
					ui, _ := s.dev.GetConfigNamespace("ui")
					wanted, wantedPage, wantedAt = wantedCameras(ui, page), page, now
				}
				for _, c := range wanted {
					s.refreshPicture(c.ID, c.Every, now)
				}
			}
		}
	}()
}

// refreshPicture starts a fetch of a camera's snapshot when it is due: the camera is known, no fetch of it is running,
// the last one was at least [every] ago, and the last failure (if any) was a while ago.
func (s *Server) refreshPicture(id string, every time.Duration, now time.Time) {
	s.pictures.mu.Lock()
	ent := s.pictures.m[id]
	if ent == nil || ent.url == "" || ent.fetching ||
		now.Sub(ent.fetchedAt) < every ||
		(!ent.failedAt.IsZero() && now.Sub(ent.failedAt) < cameraRetryAfter) {
		s.pictures.mu.Unlock()
		return
	}
	ent.fetching = true
	ent.fetchedAt = now
	u := ent.url
	s.pictures.mu.Unlock()
	go s.loadPicture(id, u)
}
