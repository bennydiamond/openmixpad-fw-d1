package media

import (
	"context"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

type fakeBackend struct {
	mu      sync.Mutex
	volumes []int
	paused  []bool
	stopped bool
	gate    chan struct{}
}

func (f *fakeBackend) SetVolumePct(pct int) error {
	f.mu.Lock()
	f.volumes = append(f.volumes, pct)
	f.mu.Unlock()
	return nil
}

func (f *fakeBackend) StartStream(ctx context.Context, url string) (func() error, func(bool) error, func(), error) {
	f.mu.Lock()
	gate := make(chan struct{})
	f.gate = gate
	f.stopped = false
	f.mu.Unlock()

	waitFn := func() error {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-gate:
			return nil
		}
	}
	pauseFn := func(p bool) error {
		f.mu.Lock()
		f.paused = append(f.paused, p)
		f.mu.Unlock()
		return nil
	}
	stopFn := func() {
		f.mu.Lock()
		f.stopped = true
		f.mu.Unlock()
	}
	return waitFn, pauseFn, stopFn, nil
}

func TestVolumeAndMutePersistence(t *testing.T) {
	fb := &fakeBackend{}
	statePath := filepath.Join(t.TempDir(), "media.json")
	m := New(Options{StatePath: statePath, Backend: fb})

	st, err := m.SetVolume(0.45)
	if err != nil || st.VolumeLevel != 0.45 {
		t.Fatalf("SetVolume(0.45) = %+v, err=%v", st, err)
	}

	st, err = m.SetMuted(true)
	if err != nil || !st.IsVolumeMuted || st.VolumeLevel != 0.45 {
		t.Fatalf("SetMuted(true) = %+v, err=%v", st, err)
	}
	fb.mu.Lock()
	lastVol := fb.volumes[len(fb.volumes)-1]
	fb.mu.Unlock()
	if lastVol != 0 {
		t.Fatalf("muted mixer pct = %d, want 0", lastVol)
	}

	// Reload from disk: mute and volume are preserved
	fb2 := &fakeBackend{}
	m2 := New(Options{StatePath: statePath, Backend: fb2})
	if st2 := m2.State(); !st2.IsVolumeMuted || st2.VolumeLevel != 0.45 {
		t.Fatalf("reloaded state = %+v", st2)
	}

	st, err = m2.SetMuted(false)
	if err != nil || st.IsVolumeMuted {
		t.Fatalf("unmute = %+v, err=%v", st, err)
	}
	fb2.mu.Lock()
	unmutedVol := fb2.volumes[len(fb2.volumes)-1]
	fb2.mu.Unlock()
	if unmutedVol != 45 {
		t.Fatalf("unmuted mixer pct = %d, want 45", unmutedVol)
	}
}

func TestPlayPauseResumeStop(t *testing.T) {
	fb := &fakeBackend{}
	changes := make(chan Status, 8)
	m := New(Options{
		StatePath: filepath.Join(t.TempDir(), "media.json"),
		Backend:   fb,
		OnChange:  func(s Status) { changes <- s },
	})

	st, err := m.PlayMedia("http://127.0.0.1/tts.mp3", "music", "Announcement")
	if err != nil || st.State != StatePlaying {
		t.Fatalf("PlayMedia = %+v, err=%v", st, err)
	}
	st, err = m.Pause()
	if err != nil || st.State != StatePaused {
		t.Fatalf("Pause = %+v, err=%v", st, err)
	}
	st, err = m.Resume()
	if err != nil || st.State != StatePlaying {
		t.Fatalf("Resume = %+v, err=%v", st, err)
	}
	st = m.Stop()
	if st.State != StateIdle {
		t.Fatalf("Stop = %+v", st)
	}
	select {
	case <-changes:
	case <-time.After(time.Second):
		t.Fatal("expected OnChange callbacks")
	}
}
