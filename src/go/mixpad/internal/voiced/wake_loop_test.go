package voiced

import (
	"bytes"
	"context"
	"io"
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
