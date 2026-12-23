package voiced

import (
	"bufio"
	"bytes"
	"context"
	"io"
	"net"
	"sync"
	"testing"
	"time"
)

type countingDetector struct{ got []byte }

func (d *countingDetector) Run(_ context.Context, pcm io.Reader, _ func(WakeEvent)) error {
	var err error
	d.got, err = io.ReadAll(pcm)
	return err
}

func TestWakeLoopFeedsTheDetectorEveryIdleByteAndEndsWithTheMic(t *testing.T) {
	srv := NewVoiceServer(Config{Enabled: true})
	mic := bytes.Repeat([]byte{1, 2, 3, 4}, 16000) // 2 s of 16 kHz S16_LE
	det := &countingDetector{}

	done := make(chan error, 1)
	go func() { done <- srv.RunWakeLoop(context.Background(), bytes.NewReader(mic), det, time.Second) }()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("RunWakeLoop: %v", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("RunWakeLoop did not end when the mic stream ended")
	}
	if !bytes.Equal(det.got, mic) {
		t.Fatalf("detector got %d bytes, want the mic's %d", len(det.got), len(mic))
	}
}

// loudMic gives 20 ms of loud audio every 20 ms, like a speaker playing into the microphone.
type loudMic struct{}

func (loudMic) Read(p []byte) (int, error) {
	time.Sleep(20 * time.Millisecond)
	for i := range p {
		if i%2 == 1 {
			p[i] = 0x40
		} else {
			p[i] = 0
		}
	}
	return len(p), nil
}

func TestUtteranceStopsWhenHomeAssistantHearsTheEndAndTheReplyKeepsSpeaking(t *testing.T) {
	var mu sync.Mutex
	var states []SessionState
	srv := NewVoiceServer(Config{
		ListenAddr: "127.0.0.1:0",
		WakeWord:   "okay_nabu",
		Enabled:    true,
		Sink:       NewWAVFileSink(t.TempDir()),
		OnState: func(st StatusSnapshot) {
			mu.Lock()
			if len(states) == 0 || states[len(states)-1] != st.State {
				states = append(states, st.State)
			}
			mu.Unlock()
		},
	})
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go func() { _ = srv.Listen(ctx) }()

	var conn net.Conn
	var err error
	for i := 0; i < 40; i++ {
		if conn, err = net.Dial("tcp", srv.Addr()); err == nil {
			break
		}
		time.Sleep(25 * time.Millisecond)
	}
	if err != nil {
		t.Fatalf("dial: %v", err)
	}
	defer conn.Close()
	r := bufio.NewReader(conn)
	if err := WriteEvent(conn, Event{Type: "describe"}); err != nil {
		t.Fatal(err)
	}
	if ev, err := ReadEvent(r); err != nil || ev.Type != "info" {
		t.Fatalf("expected info, got %+v err=%v", ev, err)
	}

	done := make(chan time.Duration, 1)
	go func() {
		start := time.Now()
		_ = srv.StreamReaderUtterance(ctx, loudMic{}, "okay_nabu", time.Second, 10*time.Second)
		done <- time.Since(start)
	}()

	for chunks := 0; chunks < 5; {
		ev, err := ReadEvent(r)
		if err != nil {
			t.Fatalf("ReadEvent: %v", err)
		}
		if ev.Type == "audio-chunk" {
			chunks++
		}
	}
	go func() {
		for {
			if _, err := ReadEvent(r); err != nil {
				return
			}
		}
	}()
	_ = WriteEvent(conn, Event{Type: "voice-stopped"})
	_ = WriteEvent(conn, Event{Type: "transcript", Data: map[string]any{"text": "what time is it"}})
	_ = WriteEvent(conn, Event{Type: "audio-start", Data: map[string]any{"rate": 22050, "width": 2, "channels": 1}})
	for i := 0; i < 10; i++ {
		_ = WriteEvent(conn, Event{Type: "audio-chunk", Payload: make([]byte, 882)})
		time.Sleep(20 * time.Millisecond)
	}

	select {
	case d := <-done:
		if d > 2*time.Second {
			t.Fatalf("the utterance streamed for %v after Home Assistant heard its end", d)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("the utterance was still streaming after Home Assistant heard its end")
	}
	_ = WriteEvent(conn, Event{Type: "audio-stop"})
	deadline := time.Now().Add(2 * time.Second)
	for srv.Status().State != StateIdle && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}

	mu.Lock()
	defer mu.Unlock()
	spoke := false
	for _, st := range states {
		if st == StateSpeaking {
			spoke = true
		} else if spoke && st != StateIdle {
			t.Fatalf("state went to %s while or after the reply played: %v", st, states)
		}
	}
	if !spoke || states[len(states)-1] != StateIdle {
		t.Fatalf("want listening, then speaking, then idle; got %v", states)
	}
}
