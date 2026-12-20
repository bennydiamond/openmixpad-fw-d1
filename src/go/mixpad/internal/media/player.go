// Package media provides non-blocking, parallel audio/video playback, volume, and mute
// control on the MixPad D1.
//
// Owned by mixpad_uid (org.mixpad.UI). Media streams are decoded and rendered by
// `/userdata/flutter_gui/mixpad_gui --play-media` (Rockchip MPP zero-copy
// AV_PIX_FMT_DRM_PRIME + 2D RGA -> /tmp/mixpad_video.shm external texture + ALSA
// master audio clock), keeping mixpad_webd completely out of the media data path.
package media

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"math/rand"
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
	MediaEntityID    string        `json:"media_entity_id,omitempty"`
	MediaTitle       string        `json:"media_title,omitempty"`
	MediaArtist      string        `json:"media_artist,omitempty"`
	MediaAlbumName   string        `json:"media_album_name,omitempty"`
	MediaDuration    float64       `json:"media_duration,omitempty"`
	MediaPosition    float64       `json:"media_position,omitempty"`
	Shuffle          bool          `json:"shuffle"`
	Repeat           string        `json:"repeat"`
}

// MetadataFunc is invoked when a media backend discovers embedded stream tags.
type MetadataFunc func(title, artist, album string)

// DurationFunc is invoked when a media backend discovers stream duration in seconds.
type DurationFunc func(durationSec float64)

// Backend abstracts OS audio/video commands so Manager can be unit-tested without hardware.
type Backend interface {
	SetVolumePct(pct int) error
	StartStream(ctx context.Context, url string) (waitFn func() error, pauseFn func(paused bool) error, stopFn func(), err error)
}

// MetadataBackend is optionally implemented by Backend to report embedded stream metadata.
type MetadataBackend interface {
	StartStreamWithMeta(ctx context.Context, url string, onMeta MetadataFunc) (waitFn func() error, pauseFn func(paused bool) error, stopFn func(), err error)
}

// VideoBackend is optionally implemented by Backend to launch hardware-decoded video+audio streams.
type VideoBackend interface {
	StartVideoStream(ctx context.Context, url string, onFrame func(width, height int, rgba []byte)) (waitFn func() error, pauseFn func(paused bool) error, stopFn func(), err error)
}

// VideoMetadataBackend is optionally implemented by Backend to report embedded metadata on video streams.
type VideoMetadataBackend interface {
	StartVideoStreamWithMeta(ctx context.Context, url string, onFrame func(width, height int, rgba []byte), onMeta MetadataFunc) (waitFn func() error, pauseFn func(paused bool) error, stopFn func(), err error)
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

func startRunnerMediaProcess(ctx context.Context, url string, audioOnly bool, onMeta MetadataFunc, onDuration DurationFunc) (func() error, func(bool) error, func(), error) {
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
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true, Pdeathsig: syscall.SIGKILL}
	var stdoutPipe io.ReadCloser
	if useRunner && (onMeta != nil || onDuration != nil) {
		if p, err := cmd.StdoutPipe(); err == nil {
			stdoutPipe = p
		}
	}
	if err := cmd.Start(); err != nil {
		return nil, nil, nil, err
	}
	if stdoutPipe != nil {
		go func() {
			defer stdoutPipe.Close()
			sc := bufio.NewScanner(stdoutPipe)
			for sc.Scan() {
				line := strings.TrimSpace(sc.Text())
				if !strings.HasPrefix(line, "MIX_META:") {
					continue
				}
				var meta struct {
					Title       string  `json:"title"`
					Artist      string  `json:"artist"`
					Album       string  `json:"album"`
					DurationSec float64 `json:"duration_sec"`
				}
				if json.Unmarshal([]byte(strings.TrimPrefix(line, "MIX_META:")), &meta) == nil {
					if onMeta != nil {
						onMeta(strings.TrimSpace(meta.Title), strings.TrimSpace(meta.Artist), strings.TrimSpace(meta.Album))
					}
					if onDuration != nil && meta.DurationSec > 0 {
						onDuration(meta.DurationSec)
					}
				}
			}
		}()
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
	return startRunnerMediaProcess(ctx, url, true, nil, nil)
}

func (alsaBackend) StartStreamWithMeta(ctx context.Context, url string, onMeta MetadataFunc) (func() error, func(bool) error, func(), error) {
	return startRunnerMediaProcess(ctx, url, true, onMeta, nil)
}

func (alsaBackend) StartStreamWithMetaAndDuration(ctx context.Context, url string, onMeta MetadataFunc, onDuration DurationFunc) (func() error, func(bool) error, func(), error) {
	return startRunnerMediaProcess(ctx, url, true, onMeta, onDuration)
}

func (alsaBackend) StartVideoStream(ctx context.Context, url string, _ func(width, height int, rgba []byte)) (func() error, func(bool) error, func(), error) {
	return startRunnerMediaProcess(ctx, url, false, nil, nil)
}

func (alsaBackend) StartVideoStreamWithMeta(ctx context.Context, url string, _ func(width, height int, rgba []byte), onMeta MetadataFunc) (func() error, func(bool) error, func(), error) {
	return startRunnerMediaProcess(ctx, url, false, onMeta, nil)
}

func (alsaBackend) StartVideoStreamWithMetaAndDuration(ctx context.Context, url string, _ func(width, height int, rgba []byte), onMeta MetadataFunc, onDuration DurationFunc) (func() error, func(bool) error, func(), error) {
	return startRunnerMediaProcess(ctx, url, false, onMeta, onDuration)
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

type historyItem struct {
	url           string
	contentType   string
	entityID      string
	title         string
	artist        string
	album         string
	hasCallerMeta bool
}

// Manager coordinates parallel media playback, volume, and mute state.
type Manager struct {
	mu            sync.Mutex
	o             Options
	backend       Backend
	st            Status
	cancel        context.CancelFunc
	pauseFn       func(bool) error
	stopFn        func()
	playSeq       uint64
	pauseSeq      uint64
	pauseTimeout  time.Duration
	pauseTimer    *time.Timer
	hasCallerMeta bool
	history       []historyItem
	historyIdx    int
	startedAt     time.Time
	playedElapsed time.Duration
	ducked        bool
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
		o:            opts,
		backend:      opts.Backend,
		pauseTimeout: 300 * time.Second,
		st: Status{
			State:       StateIdle,
			VolumeLevel: 0.8,
			Repeat:      "off",
		},
	}
	m.loadPrefs()
	_ = m.applyMixerLocked()
	return m
}

type durationStreamBackend interface {
	StartStreamWithMetaAndDuration(ctx context.Context, url string, onMeta MetadataFunc, onDuration DurationFunc) (waitFn func() error, pauseFn func(paused bool) error, stopFn func(), err error)
}

type durationVideoBackend interface {
	StartVideoStreamWithMetaAndDuration(ctx context.Context, url string, onFrame func(width, height int, rgba []byte), onMeta MetadataFunc, onDuration DurationFunc) (waitFn func() error, pauseFn func(paused bool) error, stopFn func(), err error)
}

func (m *Manager) currentPositionSecLocked() float64 {
	if m.st.State == StateIdle {
		return 0
	}
	elapsed := m.playedElapsed
	if m.st.State == StatePlaying && !m.startedAt.IsZero() {
		elapsed += time.Since(m.startedAt)
	}
	sec := math.Round(elapsed.Seconds()*100) / 100
	if m.st.MediaDuration > 0 && sec > m.st.MediaDuration {
		sec = m.st.MediaDuration
	}
	if sec < 0 {
		return 0
	}
	return sec
}

// State returns a snapshot of the current media player status.
func (m *Manager) State() Status {
	m.mu.Lock()
	defer m.mu.Unlock()
	st := m.st
	st.MediaPosition = m.currentPositionSecLocked()
	return st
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

// SetDucked temporarily lowers playback mixer volume while voice listening is active
// without altering or persisting the user's configured VolumeLevel.
func (m *Manager) SetDucked(ducked bool) (Status, error) {
	m.mu.Lock()
	next := ducked && m.st.State == StatePlaying
	var err error
	if m.ducked != next {
		m.ducked = next
		err = m.applyMixerLocked()
	}
	st := m.st
	m.mu.Unlock()
	return st, err
}

// StepVolume adjusts volume up or down to the next/previous 5% multiple (e.g. 62% -> 65% or 60%).
func (m *Manager) StepVolume(delta float64) (Status, error) {
	m.mu.Lock()
	curPct := int(math.Round(m.st.VolumeLevel * 100))
	m.mu.Unlock()
	if curPct < 0 {
		curPct = 0
	} else if curPct > 100 {
		curPct = 100
	}
	var nextPct int
	if delta > 0 {
		nextPct = ((curPct / 5) + 1) * 5
		if nextPct > 100 {
			nextPct = 100
		}
	} else if delta < 0 {
		if curPct <= 0 {
			nextPct = 0
		} else {
			nextPct = ((curPct - 1) / 5) * 5
		}
	} else {
		nextPct = curPct
	}
	return m.SetVolume(float64(nextPct) / 100.0)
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
	return m.PlayMediaWithMeta(url, contentType, title, "", "")
}

// PlayMediaWithMeta starts playing url with optional caller-supplied metadata. If any caller metadata field is
// non-empty, embedded stream tags are ignored (all-or-nothing fallback).
func (m *Manager) PlayMediaWithMeta(url, contentType, title, artist, album string) (Status, error) {
	return m.PlayMediaWithEntity(url, contentType, title, artist, album, "")
}

// PlayMediaWithEntity starts playing url with optional caller-supplied metadata and associated HA entity_id.
func (m *Manager) PlayMediaWithEntity(url, contentType, title, artist, album, entityID string) (Status, error) {
	if url == "" {
		return Status{}, fmt.Errorf("media_content_id is required")
	}
	title = strings.TrimSpace(title)
	artist = strings.TrimSpace(artist)
	album = strings.TrimSpace(album)
	entityID = strings.TrimSpace(entityID)
	hasCallerMeta := title != "" || artist != "" || album != ""

	item := historyItem{
		url:           url,
		contentType:   contentType,
		entityID:      entityID,
		title:         title,
		artist:        artist,
		album:         album,
		hasCallerMeta: hasCallerMeta,
	}

	m.mu.Lock()
	if len(m.history) == 0 || m.history[len(m.history)-1].url != url {
		m.history = append(m.history, item)
		if len(m.history) > 20 {
			m.history = m.history[len(m.history)-20:]
		}
		m.historyIdx = len(m.history) - 1
	} else {
		m.history[len(m.history)-1] = item
		m.historyIdx = len(m.history) - 1
	}
	return m.startItemLocked(item)
}

func (m *Manager) currentElapsedLocked() time.Duration {
	if m.st.State == StatePlaying && !m.startedAt.IsZero() {
		return m.playedElapsed + time.Since(m.startedAt)
	}
	return m.playedElapsed
}

// Previous restarts the current track if it has been playing for more than 3 seconds; otherwise it moves
// to the previous track in the local history (or restarts the first track).
func (m *Manager) Previous() (Status, error) {
	m.mu.Lock()
	if len(m.history) == 0 {
		st := m.st
		m.mu.Unlock()
		return st, nil
	}
	if m.currentElapsedLocked() <= 3*time.Second && m.historyIdx > 0 {
		m.historyIdx--
	}
	item := m.history[m.historyIdx]
	return m.startItemLocked(item)
}

// SetShuffle enables or disables shuffle mode.
func (m *Manager) SetShuffle(enabled bool) (Status, error) {
	m.mu.Lock()
	m.st.Shuffle = enabled
	st := m.st
	cb := m.o.OnChange
	m.mu.Unlock()
	if cb != nil {
		cb(st)
	}
	return st, nil
}

// SetRepeat sets repeat mode ("off", "all", or "one").
func (m *Manager) SetRepeat(mode string) (Status, error) {
	mode = strings.ToLower(strings.TrimSpace(mode))
	switch mode {
	case "", "off":
		mode = "off"
	case "all", "one":
	default:
		return Status{}, fmt.Errorf("invalid repeat mode %q", mode)
	}
	m.mu.Lock()
	m.st.Repeat = mode
	st := m.st
	cb := m.o.OnChange
	m.mu.Unlock()
	if cb != nil {
		cb(st)
	}
	return st, nil
}

// Next plays the next track in the local history (wrapping to the first track at the end, or picking
// another random track when shuffle is enabled).
func (m *Manager) Next() (Status, error) {
	m.mu.Lock()
	if len(m.history) == 0 {
		st := m.st
		m.mu.Unlock()
		return st, nil
	}
	m.advanceIndexLocked()
	item := m.history[m.historyIdx]
	return m.startItemLocked(item)
}

func (m *Manager) advanceIndexLocked() {
	n := len(m.history)
	if n <= 1 {
		m.historyIdx = 0
		return
	}
	if m.st.Shuffle {
		next := rand.Intn(n - 1)
		if next >= m.historyIdx {
			next++
		}
		m.historyIdx = next
		return
	}
	m.historyIdx = (m.historyIdx + 1) % n
}

func (m *Manager) startItemLocked(item historyItem) (Status, error) {
	m.stopPlaybackLocked()
	_ = m.applyMixerLocked()

	m.playSeq++
	seq := m.playSeq
	m.hasCallerMeta = item.hasCallerMeta

	onMeta := func(tagTitle, tagArtist, tagAlbum string) {
		if tagTitle == "" && tagArtist == "" && tagAlbum == "" {
			return
		}
		m.mu.Lock()
		if m.playSeq != seq || m.hasCallerMeta {
			m.mu.Unlock()
			return
		}
		m.st.MediaTitle = tagTitle
		m.st.MediaArtist = tagArtist
		m.st.MediaAlbumName = tagAlbum
		st := m.st
		cb := m.o.OnChange
		m.mu.Unlock()
		if cb != nil {
			cb(st)
		}
	}

	onDuration := func(durSec float64) {
		if durSec <= 0 {
			return
		}
		m.mu.Lock()
		if m.playSeq != seq {
			m.mu.Unlock()
			return
		}
		m.st.MediaDuration = math.Round(durSec*100) / 100
		m.st.MediaPosition = m.currentPositionSecLocked()
		st := m.st
		cb := m.o.OnChange
		m.mu.Unlock()
		if cb != nil {
			cb(st)
		}
	}

	ctx, cancel := context.WithCancel(context.Background())
	isVideo := IsVideoStream(item.url, item.contentType)
	var (
		waitFn  func() error
		pauseFn func(bool) error
		stopFn  func()
		err     error
	)
	if isVideo {
		if dvb, ok := m.backend.(durationVideoBackend); ok {
			waitFn, pauseFn, stopFn, err = dvb.StartVideoStreamWithMetaAndDuration(ctx, item.url, nil, onMeta, onDuration)
		} else if vmb, ok := m.backend.(VideoMetadataBackend); ok {
			waitFn, pauseFn, stopFn, err = vmb.StartVideoStreamWithMeta(ctx, item.url, nil, onMeta)
		} else if vb, ok := m.backend.(VideoBackend); ok {
			waitFn, pauseFn, stopFn, err = vb.StartVideoStream(ctx, item.url, nil)
		} else {
			isVideo = false
			if dsb, ok := m.backend.(durationStreamBackend); ok {
				waitFn, pauseFn, stopFn, err = dsb.StartStreamWithMetaAndDuration(ctx, item.url, onMeta, onDuration)
			} else if mb, ok := m.backend.(MetadataBackend); ok {
				waitFn, pauseFn, stopFn, err = mb.StartStreamWithMeta(ctx, item.url, onMeta)
			} else {
				waitFn, pauseFn, stopFn, err = m.backend.StartStream(ctx, item.url)
			}
		}
	} else {
		if dsb, ok := m.backend.(durationStreamBackend); ok {
			waitFn, pauseFn, stopFn, err = dsb.StartStreamWithMetaAndDuration(ctx, item.url, onMeta, onDuration)
		} else if mb, ok := m.backend.(MetadataBackend); ok {
			waitFn, pauseFn, stopFn, err = mb.StartStreamWithMeta(ctx, item.url, onMeta)
		} else {
			waitFn, pauseFn, stopFn, err = m.backend.StartStream(ctx, item.url)
		}
	}
	if err != nil {
		cancel()
		m.mu.Unlock()
		return Status{}, err
	}
	m.cancel = cancel
	m.pauseFn = pauseFn
	m.stopFn = stopFn
	m.st.State = StatePlaying
	m.st.VideoActive = isVideo
	m.st.MediaContentID = item.url
	m.st.MediaContentType = item.contentType
	m.st.MediaEntityID = item.entityID
	m.st.MediaTitle = item.title
	m.st.MediaArtist = item.artist
	m.st.MediaAlbumName = item.album
	m.st.MediaDuration = 0
	m.st.MediaPosition = 0
	m.playedElapsed = 0
	m.startedAt = time.Now()
	st := m.st
	cb := m.o.OnChange
	m.mu.Unlock()

	if cb != nil {
		cb(st)
	}

	go func() {
		waitErr := waitFn()
		m.mu.Lock()
		if m.playSeq == seq {
			if waitErr == nil && len(m.history) > 0 {
				if m.st.Repeat == "one" {
					item := m.history[m.historyIdx]
					_, _ = m.startItemLocked(item)
					return
				}
				if m.st.Repeat == "all" {
					m.advanceIndexLocked()
					item := m.history[m.historyIdx]
					_, _ = m.startItemLocked(item)
					return
				}
			}
			m.cancel = nil
			m.pauseFn = nil
			m.stopFn = nil
			m.st.State = StateIdle
			m.st.VideoActive = false
			m.st.MediaEntityID = ""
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

// SetPauseTimeout sets how long playback may stay paused before stopping automatically (<= 0 disables).
func (m *Manager) SetPauseTimeout(d time.Duration) {
	if d < 0 {
		d = 0
	}
	m.mu.Lock()
	m.pauseTimeout = d
	if m.st.State == StatePaused {
		if d > 0 {
			m.schedulePauseTimerLocked()
		} else {
			m.cancelPauseTimerLocked()
		}
	}
	m.mu.Unlock()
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
		if !m.startedAt.IsZero() {
			m.playedElapsed += time.Since(m.startedAt)
			m.startedAt = time.Time{}
		}
		m.st.State = StatePaused
		m.st.MediaPosition = m.currentPositionSecLocked()
		m.schedulePauseTimerLocked()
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
		m.cancelPauseTimerLocked()
		m.startedAt = time.Now()
		m.st.State = StatePlaying
		m.st.MediaPosition = m.currentPositionSecLocked()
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
	if m.ducked {
		m.ducked = false
		_ = m.applyMixerLocked()
	}
	st := m.st
	cb := m.o.OnChange
	m.mu.Unlock()
	if cb != nil {
		cb(st)
	}
	return st
}

func (m *Manager) cancelPauseTimerLocked() {
	m.pauseSeq++
	if m.pauseTimer != nil {
		m.pauseTimer.Stop()
		m.pauseTimer = nil
	}
}

func (m *Manager) schedulePauseTimerLocked() {
	m.cancelPauseTimerLocked()
	if m.pauseTimeout <= 0 {
		return
	}
	seq := m.pauseSeq
	m.pauseTimer = time.AfterFunc(m.pauseTimeout, func() {
		m.mu.Lock()
		if m.pauseSeq != seq || m.st.State != StatePaused {
			m.mu.Unlock()
			return
		}
		m.stopPlaybackLocked()
		m.st.State = StateIdle
		st := m.st
		cb := m.o.OnChange
		m.mu.Unlock()
		if cb != nil {
			cb(st)
		}
	})
}

func (m *Manager) stopPlaybackLocked() {
	m.cancelPauseTimerLocked()
	m.playSeq++
	m.st.VideoActive = false
	m.st.MediaEntityID = ""
	if m.stopFn != nil {
		m.stopFn()
	}
	if m.cancel != nil {
		m.cancel()
	}
	m.cancel = nil
	m.pauseFn = nil
	m.stopFn = nil
	m.playedElapsed = 0
	m.startedAt = time.Time{}
	m.st.MediaDuration = 0
	m.st.MediaPosition = 0
}

func (m *Manager) applyMixerLocked() error {
	pct := int(math.Round(m.st.VolumeLevel * 100))
	if m.st.IsVolumeMuted {
		pct = 0
	} else if m.ducked {
		pct = int(math.Round(float64(pct) * 0.25))
		if pct < 10 && m.st.VolumeLevel >= 0.10 {
			pct = 10
		}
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
