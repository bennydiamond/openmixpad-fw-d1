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

type fakeVideoBackend struct {
	fakeBackend
	onFrame func(int, int, []byte)
}

func (f *fakeVideoBackend) StartVideoStream(ctx context.Context, url string, onFrame func(int, int, []byte)) (func() error, func(bool) error, func(), error) {
	f.mu.Lock()
	f.onFrame = onFrame
	f.mu.Unlock()
	return f.StartStream(ctx, url)
}

func TestVideoStreamDetectionAndState(t *testing.T) {
	if !IsVideoStream("http://127.0.0.1:8123/api/hls/tok/master_playlist.m3u8", "application/vnd.apple.mpegurl") {
		t.Fatalf("expected HLS stream to be detected as video")
	}
	if !IsVideoStream("rtsp://192.168.1.10/stream1", "") {
		t.Fatalf("expected RTSP URL to be detected as video")
	}
	if IsVideoStream("http://127.0.0.1:8123/media/local/test_chime.mp3", "audio/mpeg") {
		t.Fatalf("expected MP3 to not be detected as video")
	}

	fb := &fakeVideoBackend{}
	m := New(Options{
		StatePath: filepath.Join(t.TempDir(), "media.json"),
		Backend:   fb,
	})
	st, err := m.PlayMedia("http://127.0.0.1:8123/api/hls/tok/master_playlist.m3u8", "application/vnd.apple.mpegurl", "Front Door")
	if err != nil || st.State != StatePlaying || !st.VideoActive {
		t.Fatalf("PlayMedia(video) = %+v, err=%v", st, err)
	}
	st = m.Stop()
	if st.State != StateIdle || st.VideoActive {
		t.Fatalf("Stop() = %+v", st)
	}
}

func TestStepVolumeSnapsToFivePercent(t *testing.T) {
	m := New(Options{
		StatePath: filepath.Join(t.TempDir(), "media.json"),
		Backend:   &fakeBackend{},
	})
	_, _ = m.SetVolume(0.62)
	st, err := m.StepVolume(0.05)
	if err != nil || st.VolumeLevel != 0.65 {
		t.Fatalf("StepVolume(+0.05 from 0.62) = %+v, err=%v", st, err)
	}
	_, _ = m.SetVolume(0.62)
	st, err = m.StepVolume(-0.05)
	if err != nil || st.VolumeLevel != 0.60 {
		t.Fatalf("StepVolume(-0.05 from 0.62) = %+v, err=%v", st, err)
	}
}

type fakeMetaBackend struct {
	fakeBackend
	tagTitle  string
	tagArtist string
	tagAlbum  string
}

func (f *fakeMetaBackend) StartStreamWithMeta(ctx context.Context, url string, onMeta MetadataFunc) (func() error, func(bool) error, func(), error) {
	waitFn, pauseFn, stopFn, err := f.StartStream(ctx, url)
	if err == nil && onMeta != nil {
		go onMeta(f.tagTitle, f.tagArtist, f.tagAlbum)
	}
	return waitFn, pauseFn, stopFn, err
}

func TestMetadataAllOrNothingFallback(t *testing.T) {
	fb := &fakeMetaBackend{
		tagTitle:  "Ambient Chords",
		tagArtist: "MixPad Synth",
		tagAlbum:  "Local Test Tracks",
	}
	changes := make(chan Status, 8)
	m := New(Options{
		StatePath: filepath.Join(t.TempDir(), "media.json"),
		Backend:   fb,
		OnChange:  func(s Status) { changes <- s },
	})

	// 1. No caller metadata -> uses all embedded tags once the stream reports them.
	if _, err := m.PlayMediaWithMeta("http://127.0.0.1:8123/media/local/ambient_chords.mp3", "audio/mpeg", "", "", ""); err != nil {
		t.Fatalf("PlayMediaWithMeta() err=%v", err)
	}
	deadline := time.After(time.Second)
	for {
		st := m.State()
		if st.MediaTitle == "Ambient Chords" && st.MediaArtist == "MixPad Synth" && st.MediaAlbumName == "Local Test Tracks" {
			break
		}
		select {
		case <-changes:
		case <-deadline:
			t.Fatalf("expected embedded tags fallback, got %+v", st)
		}
	}
	m.Stop()

	// 2. Caller supplies even one tag -> embedded tags are completely ignored.
	st, err := m.PlayMediaWithMeta("http://127.0.0.1:8123/media/local/ambient_chords.mp3", "audio/mpeg", "Doorbell Chime", "", "")
	if err != nil {
		t.Fatalf("PlayMediaWithMeta() err=%v", err)
	}
	time.Sleep(30 * time.Millisecond)
	st = m.State()
	if st.MediaTitle != "Doorbell Chime" || st.MediaArtist != "" || st.MediaAlbumName != "" {
		t.Fatalf("expected caller-only metadata (all-or-nothing), got %+v", st)
	}
	m.Stop()
}

func TestPreviousAndNextHistory(t *testing.T) {
	m := New(Options{
		StatePath: filepath.Join(t.TempDir(), "media.json"),
		Backend:   &fakeBackend{},
	})
	_, _ = m.PlayMedia("http://127.0.0.1/track1.mp3", "audio/mpeg", "Track 1")
	_, _ = m.PlayMedia("http://127.0.0.1/track2.mp3", "audio/mpeg", "Track 2")

	st, err := m.Previous()
	if err != nil || st.MediaTitle != "Track 1" {
		t.Fatalf("Previous() = %+v, err=%v", st, err)
	}
	st, err = m.Next()
	if err != nil || st.MediaTitle != "Track 2" {
		t.Fatalf("Next() = %+v, err=%v", st, err)
	}
	// Next at end wraps to first track.
	st, err = m.Next()
	if err != nil || st.MediaTitle != "Track 1" {
		t.Fatalf("Next() wrap = %+v, err=%v", st, err)
	}

	// If current track has been playing > 3s, Previous() restarts it instead of going back.
	_, _ = m.Next()
	m.mu.Lock()
	m.startedAt = time.Now().Add(-4 * time.Second)
	m.mu.Unlock()
	st, err = m.Previous()
	if err != nil || st.MediaTitle != "Track 2" {
		t.Fatalf("Previous() after >3s = %+v, err=%v", st, err)
	}
	// A quick second Previous() (< 3s) now moves to Track 1.
	st, err = m.Previous()
	if err != nil || st.MediaTitle != "Track 1" {
		t.Fatalf("Previous() second tap = %+v, err=%v", st, err)
	}
	m.Stop()
}

func TestShuffleAndRepeat(t *testing.T) {
	fb := &fakeBackend{}
	m := New(Options{
		StatePath: filepath.Join(t.TempDir(), "media.json"),
		Backend:   fb,
	})
	st, err := m.SetShuffle(true)
	if err != nil || !st.Shuffle {
		t.Fatalf("SetShuffle(true) = %+v, err=%v", st, err)
	}
	st, err = m.SetRepeat("one")
	if err != nil || st.Repeat != "one" {
		t.Fatalf("SetRepeat(one) = %+v, err=%v", st, err)
	}
	if _, err := m.SetRepeat("bogus"); err == nil {
		t.Fatal("expected invalid repeat mode error")
	}
	_, _ = m.PlayMedia("http://127.0.0.1/track1.mp3", "audio/mpeg", "Track 1")
	_, _ = m.PlayMedia("http://127.0.0.1/track2.mp3", "audio/mpeg", "Track 2")
	// Shuffle Next() picks a different track when >1 track exists.
	st, err = m.Next()
	if err != nil || st.MediaTitle != "Track 1" {
		t.Fatalf("Next() with shuffle on 2 tracks = %+v, err=%v", st, err)
	}
	m.Stop()
}

func TestManagerPauseTimeoutStopsPlayback(t *testing.T) {
	b := &fakeBackend{}
	m := New(Options{
		StatePath: filepath.Join(t.TempDir(), "media.json"),
		Backend:   b,
	})
	m.SetPauseTimeout(40 * time.Millisecond)

	if _, err := m.PlayMedia("http://127.0.0.1/track1.mp3", "audio/mpeg", "Track 1"); err != nil {
		t.Fatalf("PlayMedia() error = %v", err)
	}
	if _, err := m.Pause(); err != nil {
		t.Fatalf("Pause() error = %v", err)
	}

	deadline := time.Now().Add(500 * time.Millisecond)
	for m.State().State != StateIdle && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if st := m.State(); st.State != StateIdle {
		t.Fatalf("expected StateIdle after pause timeout, got %s", st.State)
	}

	// Disabling timeout (0) keeps playback paused.
	m.SetPauseTimeout(0)
	if _, err := m.PlayMedia("http://127.0.0.1/track2.mp3", "audio/mpeg", "Track 2"); err != nil {
		t.Fatalf("PlayMedia() error = %v", err)
	}
	if _, err := m.Pause(); err != nil {
		t.Fatalf("Pause() error = %v", err)
	}
	time.Sleep(60 * time.Millisecond)
	if st := m.State(); st.State != StatePaused {
		t.Fatalf("expected StatePaused with timeout disabled, got %s", st.State)
	}
	m.Stop()
}

type fakeDurationBackend struct {
	fakeBackend
	durationSec float64
}

func (f *fakeDurationBackend) StartStreamWithMetaAndDuration(ctx context.Context, url string, onMeta MetadataFunc, onDuration DurationFunc) (func() error, func(bool) error, func(), error) {
	if onDuration != nil && f.durationSec > 0 {
		go onDuration(f.durationSec)
	}
	return f.StartStream(ctx, url)
}

func TestManagerDurationAndPosition(t *testing.T) {
	b := &fakeDurationBackend{durationSec: 185.5}
	m := New(Options{
		StatePath: filepath.Join(t.TempDir(), "media.json"),
		Backend:   b,
	})
	if _, err := m.PlayMedia("http://127.0.0.1/track.mp3", "audio/mpeg", "Track"); err != nil {
		t.Fatalf("PlayMedia() error = %v", err)
	}
	deadline := time.Now().Add(500 * time.Millisecond)
	for m.State().MediaDuration != 185.5 && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if st := m.State(); st.MediaDuration != 185.5 {
		t.Fatalf("MediaDuration = %v, want 185.5", st.MediaDuration)
	}
	time.Sleep(30 * time.Millisecond)
	if _, err := m.Pause(); err != nil {
		t.Fatalf("Pause() error = %v", err)
	}
	if st := m.State(); st.MediaPosition <= 0 {
		t.Fatalf("expected MediaPosition > 0 after playing, got %v", st.MediaPosition)
	}
	st := m.Stop()
	if st.MediaDuration != 0 || st.MediaPosition != 0 {
		t.Fatalf("expected zero duration/position on Stop, got dur=%v pos=%v", st.MediaDuration, st.MediaPosition)
	}
}

func TestSetDuckedWhilePlaying(t *testing.T) {
	b := &fakeBackend{}
	m := New(Options{
		StatePath: filepath.Join(t.TempDir(), "media.json"),
		Backend:   b,
	})
	if _, err := m.SetVolume(0.80); err != nil {
		t.Fatalf("SetVolume() error = %v", err)
	}
	// Ducking when idle is a no-op.
	if _, err := m.SetDucked(true); err != nil {
		t.Fatalf("SetDucked(true) idle error = %v", err)
	}
	if got := b.volumes[len(b.volumes)-1]; got != 80 {
		t.Fatalf("expected volume to stay 80 when idle, got %d", got)
	}

	if _, err := m.PlayMedia("http://127.0.0.1/track.mp3", "audio/mpeg", "Track"); err != nil {
		t.Fatalf("PlayMedia() error = %v", err)
	}
	if _, err := m.SetDucked(true); err != nil {
		t.Fatalf("SetDucked(true) playing error = %v", err)
	}
	if got := b.volumes[len(b.volumes)-1]; got != 20 {
		t.Fatalf("expected ducked mixer volume 20, got %d", got)
	}
	// Configured VolumeLevel must remain 0.80.
	if st := m.State(); st.VolumeLevel != 0.80 {
		t.Fatalf("expected stored VolumeLevel 0.80 while ducked, got %v", st.VolumeLevel)
	}
	if _, err := m.SetDucked(false); err != nil {
		t.Fatalf("SetDucked(false) error = %v", err)
	}
	if got := b.volumes[len(b.volumes)-1]; got != 80 {
		t.Fatalf("expected restored mixer volume 80, got %d", got)
	}
	m.Stop()
}
