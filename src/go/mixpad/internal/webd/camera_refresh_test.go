package webd

import (
	"bytes"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"mixpad/internal/device"
)

func TestWantedCamerasFollowThePageAndTheSize(t *testing.T) {
	ui := map[string]string{
		"main_page": `{"slots":[{"entity_id":"camera.porch","size":"small"},{"entity_id":"sensor.x","size":"large"}]}`,
		"pages": `[{"slots":[{"entity_id":"camera.door","size":"medium"},{"entity_id":"camera.yard","size":"large"},` +
			`{"entity_id":"camera.door","size":"small"},{"entity_id":"image.map","size":"large"},{"entity_id":"camera.old"}]},` +
			`{"slots":[{"entity_id":"light.a","size":"small"}]}]`,
	}
	got := wantedCameras(ui, 0)
	if len(got) != 1 || got[0].ID != "camera.porch" || got[0].Every != 2*time.Second {
		t.Errorf("main page = %+v, want camera.porch every 2s (1u)", got)
	}
	got = wantedCameras(ui, 1)
	want := map[string]time.Duration{"camera.door": time.Second, "camera.yard": time.Second, "camera.old": 2 * time.Second}
	if len(got) != len(want) {
		t.Fatalf("page 1 = %+v, want %v", got, want)
	}
	for _, c := range got {
		if want[c.ID] != c.Every {
			t.Errorf("%s every %v, want %v (an image is never refreshed, a camera twice takes the faster pace)", c.ID, c.Every, want[c.ID])
		}
	}
	if got := wantedCameras(ui, 2); len(got) != 0 {
		t.Errorf("page 2 has no camera, got %+v", got)
	}
	if got := wantedCameras(ui, 9); len(got) != 0 {
		t.Errorf("a page that does not exist has no camera, got %+v", got)
	}
	if got := wantedCameras(map[string]string{"pages": "not json", "main_page": "{"}, 0); len(got) != 0 {
		t.Errorf("garbage has no camera, got %+v", got)
	}
}

func TestCameraViewStopsWhenAsleepOrPlayingVideo(t *testing.T) {
	var v cameraView
	if page, ok := v.showing(); !ok || page != 0 {
		t.Fatalf("start = %d %v, want page 0 showing", page, ok)
	}
	v.observe(device.Event{Type: "display", Data: map[string]any{"current_page": uint32(3)}})
	if page, ok := v.showing(); !ok || page != 3 {
		t.Errorf("after a page change = %d %v, want page 3", page, ok)
	}
	v.observe(device.Event{Type: "display", Data: map[string]any{"asleep": true}})
	if _, ok := v.showing(); ok {
		t.Error("an asleep display must not refresh cameras")
	}
	v.observe(device.Event{Type: "display", Data: map[string]any{"asleep": false}})
	v.observe(device.Event{Type: "media", Data: map[string]any{"video_active": true}})
	if _, ok := v.showing(); ok {
		t.Error("the video player has the screen: no refresh")
	}
	v.observe(device.Event{Type: "media", Data: map[string]any{"video_active": false}})
	if _, ok := v.showing(); !ok {
		t.Error("video ended: refresh again")
	}
	// The real status leaves the key out when no video is playing: that must also end it.
	v.observe(device.Event{Type: "media", Data: map[string]any{"video_active": true}})
	v.observe(device.Event{Type: "media", Data: map[string]any{"state": "idle", "volume_level": 0.82}})
	if _, ok := v.showing(); !ok {
		t.Error("a media status without video_active means no video: refresh again")
	}
	v.observe(device.Event{Type: "dimmer", Data: map[string]any{"asleep": true}})
	if _, ok := v.showing(); !ok {
		t.Error("an unrelated event must change nothing")
	}
}

func TestRefreshPictureKeepsItsPaceAndNeverStacks(t *testing.T) {
	src := image.NewRGBA(image.Rect(0, 0, 64, 36))
	for y := 0; y < 36; y++ {
		for x := 0; x < 64; x++ {
			src.Set(x, y, color.RGBA{uint8(x * 4), uint8(y * 7), 90, 255})
		}
	}
	var jpg bytes.Buffer
	if err := jpeg.Encode(&jpg, src, nil); err != nil {
		t.Fatal(err)
	}
	var hits atomic.Int32
	release := make(chan struct{})
	slow := false
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		if slow {
			<-release
		}
		_, _ = io.Copy(w, bytes.NewReader(jpg.Bytes()))
	}))
	defer srv.Close()

	s := &Server{o: Options{Log: log.New(io.Discard, "", 0)}}
	s.pictures.dir = t.TempDir()
	s.pictures.m = map[string]*pictureEntry{"camera.door": {url: srv.URL + "/snap"}}
	wait := func(want int32) {
		t.Helper()
		for i := 0; i < 200 && hits.Load() < want; i++ {
			time.Sleep(10 * time.Millisecond)
		}
		// Let the fetch finish and record its result.
		for i := 0; i < 200; i++ {
			s.pictures.mu.Lock()
			busy := s.pictures.m["camera.door"].fetching
			s.pictures.mu.Unlock()
			if !busy {
				break
			}
			time.Sleep(10 * time.Millisecond)
		}
		if got := hits.Load(); got != want {
			t.Fatalf("fetches = %d, want %d", got, want)
		}
	}

	t0 := time.Now()
	s.refreshPicture("camera.door", time.Second, t0)
	wait(1)
	if s.pictures.m["camera.door"].path == "" {
		t.Error("the snapshot was not stored")
	}
	s.refreshPicture("camera.door", time.Second, t0.Add(500*time.Millisecond))
	time.Sleep(50 * time.Millisecond)
	if hits.Load() != 1 {
		t.Errorf("a second fetch started after 0.5 s: %d fetches, want 1", hits.Load())
	}
	s.refreshPicture("camera.door", time.Second, t0.Add(1100*time.Millisecond))
	wait(2)

	// A slow camera is never fetched twice at once.
	slow = true
	s.refreshPicture("camera.door", time.Second, t0.Add(2200*time.Millisecond))
	for i := 0; i < 200 && hits.Load() < 3; i++ {
		time.Sleep(10 * time.Millisecond)
	}
	s.refreshPicture("camera.door", time.Second, t0.Add(3500*time.Millisecond))
	s.refreshPicture("camera.door", time.Second, t0.Add(5000*time.Millisecond))
	time.Sleep(50 * time.Millisecond)
	if hits.Load() != 3 {
		t.Errorf("fetches = %d while one is still running, want 3", hits.Load())
	}
	close(release)
	slow = false

	// An unknown camera, or one that failed a moment ago, is left alone.
	s.refreshPicture("camera.unknown", time.Second, t0.Add(9*time.Second))
	s.pictures.mu.Lock()
	for i := 0; i < 100 && s.pictures.m["camera.door"].fetching; i++ {
		s.pictures.mu.Unlock()
		time.Sleep(10 * time.Millisecond)
		s.pictures.mu.Lock()
	}
	s.pictures.m["camera.door"].failedAt = t0.Add(20 * time.Second)
	s.pictures.mu.Unlock()
	before := hits.Load()
	s.refreshPicture("camera.door", time.Second, t0.Add(25*time.Second))
	time.Sleep(50 * time.Millisecond)
	if hits.Load() != before {
		t.Error("a camera that failed 5 s ago was fetched again")
	}
	s.refreshPicture("camera.door", time.Second, t0.Add(31*time.Second))
	time.Sleep(100 * time.Millisecond)
	if hits.Load() == before {
		t.Error("a camera that failed 11 s ago should be tried again")
	}
}
