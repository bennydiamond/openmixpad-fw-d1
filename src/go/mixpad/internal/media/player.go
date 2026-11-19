// Package media provides non-blocking, parallel audio/video playback, volume, and mute
// control on the MixPad D1.
//
// Owned by mixpad_uid (org.mixpad.UI). Media streams are decoded and rendered by
// `/userdata/flutter_gui/mixpad_gui --play-media` (Rockchip MPP zero-copy
// AV_PIX_FMT_DRM_PRIME + 2D RGA -> /tmp/mixpad_video.shm external texture + ALSA
// master audio clock), keeping mixpad_webd completely out of the media data path.
package media

import (
	"context"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"
)

// PlaybackState represents the current media player state.
type PlaybackState string

const (
	StateIdle    PlaybackState = "idle"
	StatePlaying PlaybackState = "playing"
	StatePaused  PlaybackState = "paused"
)

// Status is the JSON snapshot exposed to uid, webd, and Home Assistant.
type Status struct {
	State            PlaybackState `json:"state"`
	VolumeLevel      float64       `json:"volume_level"`
	IsVolumeMuted    bool          `json:"is_volume_muted"`
	VideoActive      bool          `json:"video_active,omitempty"`
	MediaContentID   string        `json:"media_content_id,omitempty"`
	MediaContentType string        `json:"media_content_type,omitempty"`
	MediaTitle       string        `json:"media_title,omitempty"`
}

// Backend abstracts OS audio/video commands so Manager can be unit-tested without hardware.
type Backend interface {
	SetVolumePct(pct int) error
	StartStream(ctx context.Context, url string) (waitFn func() error, pauseFn func(paused bool) error, stopFn func(), err error)
}

// VideoBackend is optionally implemented by Backend to launch hardware-decoded video+audio streams.
type VideoBackend interface {
	StartVideoStream(ctx context.Context, url string, onFrame func(width, height int, rgba []byte)) (waitFn func() error, pauseFn func(paused bool) error, stopFn func(), err error)
}

const guiRunnerBin = "/userdata/flutter_gui/mixpad_gui"

type alsaBackend struct{}

func (alsaBackend) SetVolumePct(pct int) error {
	if pct < 0 {
		pct = 0
	}
	if pct > 100 {
		pct = 100
	}
	if pct == 0 {
		_ = exec.Command("amixer", "-q", "sset", "Playback Path", "OFF").Run()
	} else {
		_ = exec.Command("amixer", "-q", "sset", "Playback Path", "SPK_HP").Run()
	}
	return exec.Command("amixer", "-q", "sset", "Media", fmt.Sprintf("%d%%", pct)).Run()
}

func startRunnerMediaProcess(ctx context.Context, url string, audioOnly bool) (func() error, func(bool) error, func(), error) {
	var cmd *exec.Cmd
	useRunner := false
	if st, err := os.Stat(guiRunnerBin); err == nil && !st.IsDir() {
		useRunner = true
		args := []string{"--play-media"}
		if audioOnly {
			args = append(args, "--audio-only")
		}
		args = append(args, url)
		cmd = exec.Command(guiRunnerBin, args...)
		cmd.Env = append(os.Environ(), "LD_LIBRARY_PATH=/userdata/flutter_gui/bundle/lib")
	} else {
		cmd = exec.Command("sh", "-c", `ffmpeg -nostdin -loglevel error -i "$1" -f s16le -acodec pcm_s16le -ac 2 -ar 48000 - | aplay -q -D media -t raw -f S16_LE -c 2 -r 48000 -`, "mixpad-media", url)
	}
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	if err := cmd.Start(); err != nil {
		return nil, nil, nil, err
	}
	pgid := cmd.Process.Pid
	stopFn := func() {
		_ = syscall.Kill(-pgid, syscall.SIGTERM)
		time.AfterFunc(80*time.Millisecond, func() {
			_ = syscall.Kill(-pgid, syscall.SIGKILL)
		})
	}
	pauseFn := func(paused bool) error {
		if useRunner {
			sig := syscall.SIGUSR2
			if paused {
				sig = syscall.SIGUSR1
			}
			return syscall.Kill(-pgid, sig)
		}
		sig := syscall.SIGCONT
		if paused {
			sig = syscall.SIGSTOP
		}
		return syscall.Kill(-pgid, sig)
	}
	waitFn := func() error {
		done := make(chan error, 1)
		go func() { done <- cmd.Wait() }()
		select {
		case <-ctx.Done():
			stopFn()
			return <-done
		case err := <-done:
			return err
		}
	}
	return waitFn, pauseFn, stopFn, nil
}

func (alsaBackend) StartStream(ctx context.Context, url string) (func() error, func(bool) error, func(), error) {
	return startRunnerMediaProcess(ctx, url, true)
}

func (alsaBackend) StartVideoStream(ctx context.Context, url string, _ func(width, height int, rgba []byte)) (func() error, func(bool) error, func(), error) {
	return startRunnerMediaProcess(ctx, url, false)
}

// Options configures a media Manager.
type Options struct {
	StatePath string
	Backend   Backend
	OnChange  func(Status)
}

type persistedPrefs struct {
	VolumeLevel   float64 `json:"volume_level"`
	IsVolumeMuted bool    `json:"is_volume_muted"`
}

// Manager coordinates parallel media playback, volume, and mute state.
type Manager struct {
	mu      sync.Mutex
	o       Options
	backend Backend
	st      Status
	cancel  context.CancelFunc
	pauseFn func(bool) error
	stopFn  func()
	playSeq uint64
}

// New constructs a media Manager and restores persisted volume/mute preferences.
func New(opts Options) *Manager {
	if opts.Backend == nil {
		opts.Backend = alsaBackend{}
	}
	if opts.StatePath == "" {
		opts.StatePath = "/userdata/cfg/media.json"
	}
	m := &Manager{
		o:       opts,
		backend: opts.Backend,
		st: Status{
			State:       StateIdle,
			VolumeLevel: 0.8,
		},
	}
	m.loadPrefs()
	_ = m.applyMixerLocked()
	return m
}

// State returns a snapshot of the current media player status.
func (m *Manager) State() Status {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.st
}

// SetVolume sets volume_level (0.0..1.0). If muted, updates stored volume without unmuting.
func (m *Manager) SetVolume(level float64) (Status, error) {
	if math.IsNaN(level) || math.IsInf(level, 0) {
		return Status{}, fmt.Errorf("invalid volume_level")
	}
	if level < 0 {
		level = 0
	}
	if level > 1 {
		level = 1
	}
	m.mu.Lock()
	m.st.VolumeLevel = math.Round(level*100) / 100
	err := m.applyMixerLocked()
	m.savePrefsLocked()
	st := m.st
	cb := m.o.OnChange
	m.mu.Unlock()
	if cb != nil {
		cb(st)
	}
	return st, err
}

// SetMuted toggles mute without losing the configured VolumeLevel.
func (m *Manager) SetMuted(muted bool) (Status, error) {
	m.mu.Lock()
	m.st.IsVolumeMuted = muted
	err := m.applyMixerLocked()
	m.savePrefsLocked()
	st := m.st
	cb := m.o.OnChange
	m.mu.Unlock()
	if cb != nil {
		cb(st)
	}
	return st, err
}

// StepVolume adjusts volume by delta (-1.0..1.0).
func (m *Manager) StepVolume(delta float64) (Status, error) {
	m.mu.Lock()
	cur := m.st.VolumeLevel
	m.mu.Unlock()
	return m.SetVolume(cur + delta)
}

// IsVideoStream reports whether url/contentType should be rendered on the LCD video overlay.
func IsVideoStream(url, contentType string) bool {
	ct := strings.ToLower(strings.TrimSpace(contentType))
	if strings.HasPrefix(ct, "video/") || strings.Contains(ct, "mpegurl") {
		return true
	}
	base := strings.ToLower(strings.SplitN(url, "?", 2)[0])
	if strings.HasPrefix(base, "rtsp://") || strings.HasPrefix(base, "rtsps://") || strings.HasPrefix(base, "rtmp://") {
		return true
	}
	for _, ext := range []string{".m3u8", ".mp4", ".mkv", ".webm", ".mov", ".ts"} {
		if strings.HasSuffix(base, ext) {
			return true
		}
	}
	return false
}

// PlayMedia starts playing url in the background, replacing any active stream.
func (m *Manager) PlayMedia(url, contentType, title string) (Status, error) {
	if url == "" {
		return Status{}, fmt.Errorf("media_content_id is required")
	}
	m.mu.Lock()
	m.stopPlaybackLocked()
	_ = m.applyMixerLocked()

	ctx, cancel := context.WithCancel(context.Background())
	isVideo := IsVideoStream(url, contentType)
	var (
		waitFn  func() error
		pauseFn func(bool) error
		stopFn  func()
		err     error
	)
	if vb, ok := m.backend.(VideoBackend); ok && isVideo {
		waitFn, pauseFn, stopFn, err = vb.StartVideoStream(ctx, url, nil)
	} else {
		isVideo = false
		waitFn, pauseFn, stopFn, err = m.backend.StartStream(ctx, url)
	}
	if err != nil {
		cancel()
		m.mu.Unlock()
		return Status{}, err
	}
	m.playSeq++
	seq := m.playSeq
	m.cancel = cancel
	m.pauseFn = pauseFn
	m.stopFn = stopFn
	m.st.State = StatePlaying
	m.st.VideoActive = isVideo
	m.st.MediaContentID = url
	m.st.MediaContentType = contentType
	m.st.MediaTitle = title
	st := m.st
	cb := m.o.OnChange
	m.mu.Unlock()

	if cb != nil {
		cb(st)
	}

	go func() {
		_ = waitFn()
		m.mu.Lock()
		if m.playSeq == seq {
			m.cancel = nil
			m.pauseFn = nil
			m.stopFn = nil
			m.st.State = StateIdle
			m.st.VideoActive = false
			st := m.st
			cb := m.o.OnChange
			m.mu.Unlock()
			if cb != nil {
				cb(st)
			}
			return
		}
		m.mu.Unlock()
	}()

	return st, nil
}

// Pause pauses active playback.
func (m *Manager) Pause() (Status, error) {
	m.mu.Lock()
	if m.st.State != StatePlaying || m.pauseFn == nil {
		st := m.st
		m.mu.Unlock()
		return st, nil
	}
	err := m.pauseFn(true)
	if err == nil {
		m.st.State = StatePaused
	}
	st := m.st
	cb := m.o.OnChange
	m.mu.Unlock()
	if err == nil && cb != nil {
		cb(st)
	}
	return st, err
}

// Resume resumes paused playback.
func (m *Manager) Resume() (Status, error) {
	m.mu.Lock()
	if m.st.State != StatePaused || m.pauseFn == nil {
		st := m.st
		m.mu.Unlock()
		return st, nil
	}
	err := m.pauseFn(false)
	if err == nil {
		m.st.State = StatePlaying
	}
	st := m.st
	cb := m.o.OnChange
	m.mu.Unlock()
	if err == nil && cb != nil {
		cb(st)
	}
	return st, err
}

// Stop stops any active playback and returns to idle.
func (m *Manager) Stop() Status {
	m.mu.Lock()
	m.stopPlaybackLocked()
	m.st.State = StateIdle
	st := m.st
	cb := m.o.OnChange
	m.mu.Unlock()
	if cb != nil {
		cb(st)
	}
	return st
}

func (m *Manager) stopPlaybackLocked() {
	m.playSeq++
	m.st.VideoActive = false
	if m.stopFn != nil {
		m.stopFn()
	}
	if m.cancel != nil {
		m.cancel()
	}
	m.cancel = nil
	m.pauseFn = nil
	m.stopFn = nil
}

func (m *Manager) applyMixerLocked() error {
	pct := int(math.Round(m.st.VolumeLevel * 100))
	if m.st.IsVolumeMuted {
		pct = 0
	}
	return m.backend.SetVolumePct(pct)
}

func (m *Manager) loadPrefs() {
	raw, err := os.ReadFile(m.o.StatePath)
	if err != nil {
		return
	}
	var prefs persistedPrefs
	if json.Unmarshal(raw, &prefs) == nil {
		if prefs.VolumeLevel >= 0 && prefs.VolumeLevel <= 1 {
			m.st.VolumeLevel = math.Round(prefs.VolumeLevel*100) / 100
		}
		m.st.IsVolumeMuted = prefs.IsVolumeMuted
	}
}

func (m *Manager) savePrefsLocked() {
	if m.o.StatePath == "" {
		return
	}
	_ = os.MkdirAll(filepath.Dir(m.o.StatePath), 0o755)
	b, err := json.Marshal(persistedPrefs{
		VolumeLevel:   m.st.VolumeLevel,
		IsVolumeMuted: m.st.IsVolumeMuted,
	})
	if err == nil {
		_ = os.WriteFile(m.o.StatePath, b, 0o644)
	}
}
