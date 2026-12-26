package voiced

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"sync"
	"time"
)

// SessionState represents the Voice Satellite state machine.
type SessionState string

const (
	StateDisabled  SessionState = "disabled"
	StateIdle      SessionState = "idle"
	StateListening SessionState = "listening"
	StateThinking  SessionState = "thinking"
	StateSpeaking  SessionState = "speaking"
)

// StatusSnapshot is exposed over D-Bus / Web UI / diagnostics.
type StatusSnapshot struct {
	Enabled      bool         `json:"enabled"`
	State        SessionState `json:"state"`
	WakeWord     string       `json:"wake_word"`
	HAConnected  bool         `json:"ha_connected"`
	AmplitudeRMS float64      `json:"amplitude_rms"`
	ListenAddr   string       `json:"listen_addr"`
}

// VoiceSettings holds runtime-configurable Voice Satellite settings from configd.
type VoiceSettings struct {
	Enabled         bool
	WakeWord        string
	Sensitivity     float64
	VADSilenceMs    int
	Volume          int
	Chime           bool
	FollowNightMode bool
	DuckMedia       bool
	Port            int
}

// Config configures a VoiceServer instance.
type Config struct {
	ListenAddr   string
	Name         string
	Area         string
	WakeWord     string
	Enabled      bool
	Volume       int
	VADSilenceMs int
	Chime        bool
	Sink         TTSSink
	Log          *log.Logger
	OnState      func(StatusSnapshot)
	OnPauseMedia func(paused bool)
	OnDuckMedia  func(ducked bool)
	OnWakeChime  func(volPct int)
}

// VoiceServer implements the Home Assistant Wyoming Satellite TCP server and session arbiter.
type VoiceServer struct {
	cfg     Config
	arbiter *Arbiter
	log     *log.Logger

	mu            sync.Mutex
	enabled       bool
	wakeWord      string
	sensitivity   float64
	vadSilenceMs  int
	volume        int
	chime         bool
	followNight   bool
	duckMedia     bool
	ducked        bool
	state         SessionState
	amplitude     float64
	clientConn    net.Conn
	clientW       io.Writer
	pipelineRun   bool
	thinkingTimer *time.Timer
	thinkingGen   uint64
	// The utterance being streamed to Home Assistant, and whether Home Assistant has yet to hear its end.
	utterance     uint64
	utteranceOpen bool

	ln net.Listener
}

// NewVoiceServer creates a VoiceServer.
func NewVoiceServer(cfg Config) *VoiceServer {
	if cfg.ListenAddr == "" {
		cfg.ListenAddr = ":10700"
	}
	if cfg.WakeWord == "" {
		cfg.WakeWord = "okay_nabu"
	}
	if cfg.Volume <= 0 {
		cfg.Volume = 80
	}
	if cfg.VADSilenceMs <= 0 {
		cfg.VADSilenceMs = 1200
	}
	if cfg.Sink == nil {
		cfg.Sink = &ALSASink{}
	}
	l := cfg.Log
	if l == nil {
		l = log.Default()
	}
	initState := StateDisabled
	if cfg.Enabled {
		initState = StateIdle
	}
	s := &VoiceServer{
		cfg:          cfg,
		arbiter:      NewArbiter(cfg.OnPauseMedia),
		log:          l,
		enabled:      cfg.Enabled,
		wakeWord:     cfg.WakeWord,
		sensitivity:  0.5,
		vadSilenceMs: cfg.VADSilenceMs,
		volume:       cfg.Volume,
		chime:        cfg.Chime,
		followNight:  true,
		duckMedia:    true,
		state:        initState,
	}
	if sink, ok := cfg.Sink.(*ALSASink); ok && sink.OnAmplitude == nil {
		sink.OnAmplitude = func(rms float64) {
			s.setState(StateSpeaking, rms)
		}
	}
	return s
}

// Listen starts the Wyoming TCP listener.
func (s *VoiceServer) Listen(ctx context.Context) error {
	return s.ListenReady(ctx, nil)
}

// ListenReady starts the Wyoming TCP listener and closes ready once bound.
func (s *VoiceServer) ListenReady(ctx context.Context, ready chan<- struct{}) error {
	ln, err := net.Listen("tcp", s.cfg.ListenAddr)
	if err != nil {
		return err
	}
	s.mu.Lock()
	s.ln = ln
	s.mu.Unlock()
	if ready != nil {
		close(ready)
	}

	go func() {
		<-ctx.Done()
		_ = ln.Close()
	}()

	for {
		conn, err := ln.Accept()
		if err != nil {
			if ctx.Err() != nil || errors.Is(err, net.ErrClosed) {
				return nil
			}
			return err
		}
		go s.handleConn(ctx, conn)
	}
}

// Addr returns the bound listener address (useful when ListenAddr is ":0").
func (s *VoiceServer) Addr() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.ln == nil {
		return s.cfg.ListenAddr
	}
	return s.ln.Addr().String()
}

// UpdateSettings updates runtime Voice Satellite settings and applies enable/disable.
func (s *VoiceServer) UpdateSettings(st VoiceSettings) {
	s.mu.Lock()
	if st.WakeWord != "" {
		s.wakeWord = st.WakeWord
	}
	if st.Sensitivity >= 0 && st.Sensitivity <= 1 {
		s.sensitivity = st.Sensitivity
	}
	if st.VADSilenceMs >= 500 && st.VADSilenceMs <= 3000 {
		s.vadSilenceMs = st.VADSilenceMs
	}
	if st.Volume >= 0 && st.Volume <= 100 {
		s.volume = st.Volume
	}
	s.chime = st.Chime
	s.followNight = st.FollowNightMode
	s.duckMedia = st.DuckMedia
	s.mu.Unlock()
	s.SetEnabled(st.Enabled)
}

// SetEnabled enables or disables the Voice Satellite.
func (s *VoiceServer) SetEnabled(enabled bool) {
	s.mu.Lock()
	s.enabled = enabled
	if !enabled {
		s.state = StateDisabled
		s.amplitude = 0
		s.pipelineRun = false
	} else if s.state == StateDisabled {
		s.state = StateIdle
	}
	snap := s.snapshotLocked()
	s.mu.Unlock()

	if !enabled {
		s.arbiter.ReleaseMic(PriorityWakeListener)
		s.arbiter.ReleaseMic(PriorityVoiceSession)
		s.arbiter.ReleaseSpeaker(PriorityVoiceSession)
	} else {
		s.arbiter.AcquireMic(PriorityWakeListener)
	}
	s.emitState(snap)
}

// Status returns the current StatusSnapshot.
func (s *VoiceServer) Status() StatusSnapshot {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.snapshotLocked()
}

// Arbiter returns the priority arbiter so external components (e.g. critical notify, future intercom)
// can coordinate mic and speaker ownership.
func (s *VoiceServer) Arbiter() *Arbiter {
	return s.arbiter
}

// StreamUtterance runs a wake-word-initiated Assist pipeline turn with the provided 16 kHz S16_LE PCM
// chunks (e.g. from a WAV file on PC or live mic capture on the device).
func (s *VoiceServer) StreamUtterance(pcm []byte, wakeWord string) error {
	s.mu.Lock()
	if !s.enabled {
		s.mu.Unlock()
		return errors.New("voice satellite is disabled")
	}
	w := s.clientW
	if w == nil {
		s.mu.Unlock()
		return errors.New("no Home Assistant Wyoming client connected")
	}
	if wakeWord == "" {
		wakeWord = s.cfg.WakeWord
	}
	s.mu.Unlock()

	if !s.arbiter.AcquireMic(PriorityVoiceSession) {
		return errors.New("microphone owned by higher priority source")
	}
	defer s.arbiter.ReleaseMic(PriorityVoiceSession)

	s.setState(StateListening, 0)

	if err := WriteEvent(w, Event{
		Type: "detection",
		Data: map[string]any{
			"name": wakeWord,
		},
	}); err != nil {
		s.setState(StateIdle, 0)
		return err
	}
	if err := WriteEvent(w, Event{
		Type: "run-pipeline",
		Data: map[string]any{
			"start_stage": "asr",
			"end_stage":   "tts",
		},
	}); err != nil {
		s.setState(StateIdle, 0)
		return err
	}
	if err := WriteEvent(w, Event{
		Type: "audio-start",
		Data: map[string]any{
			"rate":     16000,
			"width":    2,
			"channels": 1,
		},
	}); err != nil {
		s.setState(StateIdle, 0)
		return err
	}

	const chunkBytes = 1024 // 32 ms at 16 kHz mono 16-bit
	for off := 0; off < len(pcm); off += chunkBytes {
		end := off + chunkBytes
		if end > len(pcm) {
			end = len(pcm)
		}
		chunk := pcm[off:end]
		s.setState(StateListening, ComputeRMS(chunk))
		if err := WriteEvent(w, Event{
			Type: "audio-chunk",
			Data: map[string]any{
				"rate":     16000,
				"width":    2,
				"channels": 1,
			},
			Payload: chunk,
		}); err != nil {
			s.setState(StateIdle, 0)
			return err
		}
	}

	if err := WriteEvent(w, Event{Type: "audio-stop"}); err != nil {
		s.setState(StateIdle, 0)
		return err
	}
	s.setState(StateThinking, 0)
	return nil
}

func (s *VoiceServer) handleConn(ctx context.Context, conn net.Conn) {
	defer conn.Close()
	// Unblocks the read below when the listener is stopped.
	defer context.AfterFunc(ctx, func() { _ = conn.Close() })()
	s.mu.Lock()
	isPrimary := false
	if s.clientConn == nil {
		s.clientConn = conn
		s.clientW = conn
		isPrimary = true
	}
	snap := s.snapshotLocked()
	s.mu.Unlock()
	if isPrimary {
		s.emitState(snap)
	}

	ttsActive := false
	defer func() {
		if ttsActive {
			_ = s.cfg.Sink.Stop()
			ttsActive = false
			s.arbiter.ReleaseSpeaker(PriorityVoiceSession)
		}
		s.mu.Lock()
		wasPrimary := false
		if s.clientConn == conn {
			s.clientConn = nil
			s.clientW = nil
			if s.enabled {
				s.state = StateIdle
			}
			s.amplitude = 0
			wasPrimary = true
		}
		snap := s.snapshotLocked()
		s.mu.Unlock()
		if wasPrimary {
			s.arbiter.ReleaseSpeaker(PriorityVoiceSession)
			s.emitState(snap)
		}
	}()

	r := bufio.NewReader(conn)
	for {
		if ctx.Err() != nil {
			return
		}
		_ = conn.SetReadDeadline(time.Now().Add(60 * time.Second))
		ev, err := ReadEvent(r)
		if err != nil {
			if ne, ok := err.(net.Error); ok && ne.Timeout() {
				continue
			}
			return
		}

		switch ev.Type {
		case "describe":
			_ = WriteEvent(conn, DescribeInfoEvent(s.cfg.Name, s.cfg.Area, s.cfg.WakeWord))
		case "ping":
			_ = WriteEvent(conn, Event{Type: "pong", Data: ev.Data})
		case "run-pipeline":
			s.promoteConn(conn)
			s.setState(StateListening, 0)
		case "voice-stopped", "transcript", "synthesize":
			s.endUtterance()
		case "audio-start":
			s.endUtterance()
			s.promoteConn(conn)
			rate := intFromAny(ev.Data["rate"], 22050)
			width := intFromAny(ev.Data["width"], 2)
			channels := intFromAny(ev.Data["channels"], 1)
			if s.arbiter.AcquireSpeaker(PriorityVoiceSession) {
				if err := s.cfg.Sink.Start(rate, width, channels); err != nil {
					s.log.Printf("tts sink start error: %v", err)
					s.arbiter.ReleaseSpeaker(PriorityVoiceSession)
				} else {
					ttsActive = true
					s.setState(StateSpeaking, 0)
				}
			}
		case "audio-chunk":
			if ttsActive {
				s.mu.Lock()
				vol := s.volume
				s.mu.Unlock()
				pcm := ScalePCMVolume(ev.Payload, vol)
				if _, isALSA := s.cfg.Sink.(*ALSASink); !isALSA {
					s.setState(StateSpeaking, ComputeRMS(pcm))
				}
				if err := s.cfg.Sink.Write(pcm); err != nil {
					s.log.Printf("tts sink write error: %v", err)
				}
			}
		case "audio-stop":
			if ttsActive {
				_ = s.cfg.Sink.Stop()
				ttsActive = false
				s.arbiter.ReleaseSpeaker(PriorityVoiceSession)
			}
			// Before the state goes idle: a session started after that must not be taken for the finished one.
			_ = WriteEvent(conn, Event{Type: "played"})
			if s.isEnabled() {
				s.setState(StateIdle, 0)
			} else {
				s.setState(StateDisabled, 0)
			}
		case "error":
			s.endUtterance()
			msg := fmt.Sprint(ev.Data["text"])
			s.log.Printf("wyoming error from peer: %s", msg)
			if ttsActive {
				_ = s.cfg.Sink.Stop()
				ttsActive = false
				s.arbiter.ReleaseSpeaker(PriorityVoiceSession)
			}
			if s.isEnabled() {
				s.setState(StateIdle, 0)
			}
		}
	}
}

func (s *VoiceServer) promoteConn(conn net.Conn) {
	s.mu.Lock()
	if s.clientConn == conn {
		s.mu.Unlock()
		return
	}
	if s.clientConn != nil {
		_ = s.clientConn.Close()
	}
	s.clientConn = conn
	s.clientW = conn
	snap := s.snapshotLocked()
	s.mu.Unlock()
	s.emitState(snap)
}

func (s *VoiceServer) beginUtterance() uint64 {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.utterance++
	s.utteranceOpen = true
	return s.utterance
}

func (s *VoiceServer) endUtterance() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.utteranceOpen = false
}

// setListening shows the microphone level while Home Assistant has yet to hear the end of utterance id, and reports
// whether it has yet to.
func (s *VoiceServer) setListening(id uint64, rms float64) bool {
	return s.setStateWhen(func() bool { return s.utteranceOpen && s.utterance == id }, StateListening, rms)
}

// setStateIf sets the state to st only while it is still from.
func (s *VoiceServer) setStateIf(from, st SessionState) {
	s.setStateWhen(func() bool { return s.state == from }, st, 0)
}

func (s *VoiceServer) isEnabled() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.enabled
}

func (s *VoiceServer) setState(st SessionState, amp float64) {
	s.setStateWhen(nil, st, amp)
}

// setStateWhen sets the state if cond, checked under s.mu, holds (or is nil), and reports whether it did.
func (s *VoiceServer) setStateWhen(cond func() bool, st SessionState, amp float64) bool {
	s.mu.Lock()
	if cond != nil && !cond() {
		s.mu.Unlock()
		return false
	}
	prev := s.state
	s.state = st
	s.amplitude = amp
	if st == StateThinking && prev != StateThinking {
		s.thinkingGen++
		gen := s.thinkingGen
		if s.thinkingTimer != nil {
			s.thinkingTimer.Stop()
		}
		s.thinkingTimer = time.AfterFunc(20*time.Second, func() {
			s.mu.Lock()
			if s.state != StateThinking || s.thinkingGen != gen {
				s.mu.Unlock()
				return
			}
			next := StateDisabled
			if s.enabled {
				next = StateIdle
			}
			s.state = next
			s.amplitude = 0
			s.thinkingTimer = nil
			snap := s.snapshotLocked()
			s.mu.Unlock()
			if s.log != nil {
				s.log.Printf("state: thinking -> %s (thinking timeout)", next)
			}
			s.emitState(snap)
		})
	} else if st != StateThinking && s.thinkingTimer != nil {
		s.thinkingTimer.Stop()
		s.thinkingTimer = nil
	}
	wantDuck := st == StateListening && s.duckMedia
	duckChanged := wantDuck != s.ducked
	if duckChanged {
		s.ducked = wantDuck
	}
	snap := s.snapshotLocked()
	duckCB := s.cfg.OnDuckMedia
	s.mu.Unlock()
	if prev != st && s.log != nil {
		s.log.Printf("state: %s -> %s (ha=%v)", prev, st, snap.HAConnected)
	}
	if duckCB != nil && duckChanged {
		duckCB(wantDuck)
	}
	s.emitState(snap)
	return true
}

func (s *VoiceServer) snapshotLocked() StatusSnapshot {
	ww := s.wakeWord
	if ww == "" {
		ww = s.cfg.WakeWord
	}
	return StatusSnapshot{
		Enabled:      s.enabled,
		State:        s.state,
		WakeWord:     ww,
		HAConnected:  s.clientConn != nil,
		AmplitudeRMS: s.amplitude,
		ListenAddr:   s.cfg.ListenAddr,
	}
}

func (s *VoiceServer) emitState(snap StatusSnapshot) {
	if s.cfg.OnState != nil {
		s.cfg.OnState(snap)
	}
}

func intFromAny(v any, def int) int {
	switch n := v.(type) {
	case float64:
		return int(n)
	case int:
		return n
	case int64:
		return int(n)
	default:
		return def
	}
}
