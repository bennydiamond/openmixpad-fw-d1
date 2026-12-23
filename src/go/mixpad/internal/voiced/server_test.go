package voiced

import (
	"bufio"
	"bytes"
	"context"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestArbiterPriorityAndMediaRestore(t *testing.T) {
	var pausedHistory []bool
	arb := NewArbiter(func(paused bool) {
		pausedHistory = append(pausedHistory, paused)
	})

	if !arb.AcquireMic(PriorityWakeListener) {
		t.Fatal("wake listener should acquire idle mic")
	}
	if !arb.AcquireMic(PriorityVoiceSession) {
		t.Fatal("voice session should preempt wake listener mic")
	}
	if arb.AcquireMic(PriorityWakeListener) {
		t.Fatal("wake listener must not preempt active voice session")
	}
	if !arb.AcquireMic(PriorityIntercom) {
		t.Fatal("intercom should preempt voice session mic")
	}
	arb.ReleaseMic(PriorityIntercom)

	if !arb.AcquireSpeaker(PriorityVoiceSession) {
		t.Fatal("voice session should acquire speaker")
	}
	if arb.AcquireSpeaker(PriorityBackground) {
		t.Fatal("background media must not preempt voice session speaker")
	}
	if !arb.AcquireSpeaker(PriorityCriticalNotify) {
		t.Fatal("critical notify must preempt voice session speaker")
	}
	arb.ReleaseSpeaker(PriorityCriticalNotify)
	arb.ReleaseSpeaker(PriorityVoiceSession)

	if len(pausedHistory) != 2 || !pausedHistory[0] || pausedHistory[1] {
		t.Fatalf("unexpected pause/restore history: %v", pausedHistory)
	}
}

func TestWyomingRoundTripDescribeUtteranceAndTTS(t *testing.T) {
	tmpDir := t.TempDir()
	sink := NewWAVFileSink(tmpDir)
	srv := NewVoiceServer(Config{
		ListenAddr: "127.0.0.1:0",
		Name:       "Test MixPad",
		WakeWord:   "okay_nabu",
		Enabled:    true,
		Sink:       sink,
	})

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go func() { _ = srv.Listen(ctx) }()

	var conn net.Conn
	var err error
	for i := 0; i < 40; i++ {
		conn, err = net.Dial("tcp", srv.Addr())
		if err == nil {
			break
		}
		time.Sleep(25 * time.Millisecond)
	}
	if err != nil {
		t.Fatalf("dial wyoming server: %v", err)
	}
	defer conn.Close()

	r := bufio.NewReader(conn)
	if err := WriteEvent(conn, Event{Type: "describe"}); err != nil {
		t.Fatal(err)
	}
	info, err := ReadEvent(r)
	if err != nil || info.Type != "info" {
		t.Fatalf("expected info, got %+v err=%v", info, err)
	}

	// Stream synthetic 16 kHz utterance from satellite to mock HA peer.
	pcm := make([]byte, 3200) // 100 ms
	pcm[0] = 0x10
	pcm[1] = 0x20
	if err := srv.StreamUtterance(pcm, "okay_nabu"); err != nil {
		t.Fatalf("StreamUtterance: %v", err)
	}

	var types []string
	for len(types) < 20 {
		ev, err := ReadEvent(r)
		if err != nil {
			t.Fatalf("ReadEvent: %v", err)
		}
		types = append(types, ev.Type)
		if ev.Type == "audio-stop" {
			break
		}
	}
	if types[0] != "detection" || types[1] != "run-pipeline" || types[2] != "audio-start" || types[len(types)-1] != "audio-stop" {
		t.Fatalf("unexpected wyoming sequence: %v", types)
	}

	// Mock HA peer sends TTS audio back.
	_ = WriteEvent(conn, Event{Type: "audio-start", Data: map[string]any{"rate": 22050, "width": 2, "channels": 1}})
	_ = WriteEvent(conn, Event{Type: "audio-chunk", Payload: make([]byte, 882)})
	_ = WriteEvent(conn, Event{Type: "audio-stop"})
	_ = conn.SetReadDeadline(time.Now().Add(2 * time.Second))
	if ev, err := ReadEvent(r); err != nil || ev.Type != "played" {
		t.Fatalf("expected played after the reply, got %+v err=%v", ev, err)
	}

	// Wait briefly for sink to close WAV.
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		if srv.Status().State == StateIdle && sink.LastPath != "" {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if sink.LastPath == "" {
		t.Fatal("expected TTS WAV file to be written")
	}
	st, err := os.Stat(filepath.Clean(sink.LastPath))
	if err != nil || st.Size() != 44+882 {
		t.Fatalf("unexpected TTS WAV size: st=%v err=%v", st, err)
	}
}

type countingWriter struct {
	bytes.Buffer
	writes int
}

func (c *countingWriter) Write(p []byte) (int, error) {
	c.writes++
	return c.Buffer.Write(p)
}

func TestWriteEventUsesOneWrite(t *testing.T) {
	var w countingWriter
	payload := []byte{1, 2, 3, 4}
	if err := WriteEvent(&w, Event{Type: "audio-chunk", Data: map[string]any{"rate": 16000}, Payload: payload}); err != nil {
		t.Fatal(err)
	}
	if w.writes != 1 {
		t.Fatalf("expected 1 write, got %d", w.writes)
	}
	ev, err := ReadEvent(bufio.NewReader(&w.Buffer))
	if err != nil || ev.Type != "audio-chunk" || ev.Data["rate"] != 16000.0 || !bytes.Equal(ev.Payload, payload) {
		t.Fatalf("event did not survive the round trip: %+v err=%v", ev, err)
	}
}

func TestResolveWakeModelPrefersUserDir(t *testing.T) {
	userDir := t.TempDir()
	oemDir := t.TempDir()
	oemModel := filepath.Join(oemDir, "okay_nabu.tflite")
	if err := os.WriteFile(oemModel, []byte("oem"), 0o644); err != nil {
		t.Fatal(err)
	}
	if got := ResolveWakeModel("okay_nabu", userDir, oemDir); got != oemModel {
		t.Fatalf("expected oem fallback %q, got %q", oemModel, got)
	}

	userModel := filepath.Join(userDir, "okay_nabu.tflite")
	if err := os.WriteFile(userModel, []byte("user"), 0o644); err != nil {
		t.Fatal(err)
	}
	if got := ResolveWakeModel("../okay_nabu", userDir, oemDir); got != userModel {
		t.Fatalf("expected user override %q, got %q", userModel, got)
	}
}

func TestSensitivityAndVolumeScaling(t *testing.T) {
	if c := SensitivityToCutoff(0.5); c < 0.969 || c > 0.971 {
		t.Fatalf("expected 0.97 at sensitivity 0.5, got %.4f", c)
	}
	if SensitivityToCutoff(1.0) >= SensitivityToCutoff(0.0) {
		t.Fatal("higher sensitivity must produce lower cutoff")
	}
	pcm := []byte{0x00, 0x40, 0x00, 0xC0} // +16384, -16384
	half := ScalePCMVolume(pcm, 50)
	if half[0] != 0x00 || half[1] != 0x20 || half[2] != 0x00 || half[3] != 0xE0 {
		t.Fatalf("unexpected 50%% scaled PCM: %v", half)
	}
	st := parseVoiceSettings(map[string]string{
		"enabled":           "true",
		"wake_word":         "hey_jarvis",
		"sensitivity":       "0.8",
		"vad_silence_ms":    "2000",
		"volume":            "45",
		"chime":             "false",
		"follow_night_mode": "true",
	})
	if !st.Enabled || st.WakeWord != "hey_jarvis" || st.VADSilenceMs != 2000 || st.Volume != 45 || st.Chime || !st.FollowNightMode {
		t.Fatalf("unexpected parsed settings: %+v", st)
	}
}

func TestVoiceServerDuckMediaOnListening(t *testing.T) {
	var duckHistory []bool
	srv := NewVoiceServer(Config{
		OnDuckMedia: func(ducked bool) {
			duckHistory = append(duckHistory, ducked)
		},
	})
	srv.UpdateSettings(VoiceSettings{DuckMedia: true})
	srv.setState(StateListening, 0.1)
	srv.setState(StateListening, 0.3)
	srv.setState(StateThinking, 0.0)
	srv.setState(StateSpeaking, 0.2)
	srv.setState(StateIdle, 0.0)

	if len(duckHistory) != 2 || !duckHistory[0] || duckHistory[1] {
		t.Fatalf("expected [true false] duck transitions, got %v", duckHistory)
	}

	// With DuckMedia disabled, listening must not duck.
	duckHistory = nil
	srv.UpdateSettings(VoiceSettings{DuckMedia: false})
	srv.setState(StateListening, 0.2)
	srv.setState(StateIdle, 0.0)
	if len(duckHistory) != 0 {
		t.Fatalf("expected no duck transitions when DuckMedia=false, got %v", duckHistory)
	}
}

type fakeTTSSink struct {
	started chan struct{}
	stopped chan struct{}
}

func (f *fakeTTSSink) Start(int, int, int) error {
	close(f.started)
	return nil
}

func (f *fakeTTSSink) Write([]byte) error { return nil }

func (f *fakeTTSSink) Stop() error {
	close(f.stopped)
	return nil
}

func TestVoiceServerStopsTTSSinkOnDisconnect(t *testing.T) {
	sink := &fakeTTSSink{
		started: make(chan struct{}),
		stopped: make(chan struct{}),
	}
	srv := NewVoiceServer(Config{Enabled: true, Sink: sink})
	c1, c2 := net.Pipe()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	done := make(chan struct{})
	go func() {
		srv.handleConn(ctx, c1)
		close(done)
	}()

	if err := WriteEvent(c2, Event{Type: "audio-start", Data: map[string]any{"rate": 22050, "width": 2, "channels": 1}}); err != nil {
		t.Fatalf("write audio-start: %v", err)
	}
	select {
	case <-sink.started:
	case <-time.After(time.Second):
		t.Fatal("timed out waiting for TTS sink Start")
	}

	_ = c2.Close()
	select {
	case <-sink.stopped:
	case <-time.After(time.Second):
		t.Fatal("expected TTS sink Stop to be called on disconnect")
	}
	<-done
	if st := srv.Status(); st.State != StateIdle || st.HAConnected {
		t.Fatalf("expected idle/disconnected after close, got %+v", st)
	}
}
