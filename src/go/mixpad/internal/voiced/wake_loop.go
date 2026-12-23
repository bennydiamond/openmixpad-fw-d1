package voiced

import (
	"context"
	"io"
	"os"
	"time"
)

// micChunkBytes is 32 ms at 16 kHz mono S16_LE: what mixpad_mic_stream --stdout writes at a time (its STDOUT_BATCH).
const micChunkBytes = 1024

// StreamReaderUtterance streams a live 16 kHz mono S16_LE PCM reader to the connected
// Wyoming peer until Home Assistant reports the end of speech, trailing silence exceeds vadSilence (after speech),
// or maxDur elapses.
func (s *VoiceServer) StreamReaderUtterance(ctx context.Context, r io.Reader, wakeWord string, vadSilence, maxDur time.Duration) error {
	s.mu.Lock()
	if !s.enabled {
		s.mu.Unlock()
		return nil
	}
	w := s.clientW
	if w == nil {
		s.mu.Unlock()
		if s.log != nil {
			s.log.Printf("wake word %q detected, but no Home Assistant Wyoming client is connected on %s", wakeWord, s.cfg.ListenAddr)
		}
		return nil
	}
	if wakeWord == "" {
		wakeWord = s.cfg.WakeWord
	}
	s.mu.Unlock()

	if vadSilence <= 0 {
		vadSilence = 1200 * time.Millisecond
	}
	if maxDur <= 0 {
		maxDur = 10 * time.Second
	}

	if !s.arbiter.AcquireMic(PriorityVoiceSession) {
		return nil
	}
	defer s.arbiter.ReleaseMic(PriorityVoiceSession)

	s.mu.Lock()
	chimeOn := s.chime
	vol := s.volume
	chimeFn := s.cfg.OnWakeChime
	s.mu.Unlock()
	if chimeOn && chimeFn != nil {
		go chimeFn(vol)
	}

	utterance := s.beginUtterance()
	defer s.endUtterance()
	s.setState(StateListening, 0)
	if s.log != nil {
		s.log.Printf("wake detected: %s", wakeWord)
	}
	_ = WriteEvent(w, Event{Type: "detection", Data: map[string]any{"name": wakeWord}})
	_ = WriteEvent(w, Event{Type: "run-pipeline", Data: map[string]any{"start_stage": "asr", "end_stage": "tts"}})
	time.Sleep(50 * time.Millisecond)
	_ = WriteEvent(w, Event{Type: "audio-start", Data: map[string]any{"rate": 16000, "width": 2, "channels": 1}})

	buf := make([]byte, micChunkBytes)
	start := time.Now()
	lastSpeech := time.Now()
	const speechRMSThreshold = 0.015
	totalBytes := 0
	peakRMS := 0.0

	haDone := false
	for ctx.Err() == nil && time.Since(start) < maxDur {
		n, err := io.ReadFull(r, buf)
		if n > 0 {
			totalBytes += n
			chunk := make([]byte, n)
			copy(chunk, buf[:n])
			rms := ComputeRMS(chunk)
			if rms > peakRMS {
				peakRMS = rms
			}
			if rms >= speechRMSThreshold {
				lastSpeech = time.Now()
			}
			if !s.setListening(utterance, rms) {
				haDone = true
				break
			}
			if werr := WriteEvent(w, Event{
				Type:    "audio-chunk",
				Data:    map[string]any{"rate": 16000, "width": 2, "channels": 1},
				Payload: chunk,
			}); werr != nil {
				s.setState(StateIdle, 0)
				return werr
			}
			if time.Since(start) > 600*time.Millisecond && time.Since(lastSpeech) >= vadSilence {
				break
			}
		}
		if err != nil {
			break
		}
	}

	_ = WriteEvent(w, Event{Type: "audio-stop"})
	if s.log != nil {
		s.log.Printf("utterance end: %d bytes (%.2fs) peak_rms=%.4f ha_end=%v", totalBytes, time.Since(start).Seconds(), peakRMS, haDone)
	}
	// Home Assistant may already be answering (speaking) or done (idle).
	s.setStateIf(StateListening, StateThinking)
	return nil
}

// RunWakeLoop runs detector on pcm and triggers StreamReaderUtterance on each wake detection.
func (s *VoiceServer) RunWakeLoop(ctx context.Context, pcm io.Reader, detector WakeDetector, vadSilence time.Duration) error {
	// An OS pipe, not io.Pipe: a subprocess detector then reads it as its stdin directly, with no copying goroutine.
	pr, pw, err := os.Pipe()
	if err != nil {
		return err
	}
	defer pr.Close()
	wakeCh := make(chan WakeEvent, 4)
	detErr := make(chan error, 1)

	go func() {
		detErr <- detector.Run(ctx, pr, func(ev WakeEvent) {
			select {
			case wakeCh <- ev:
			default:
			}
		})
	}()

	buf := make([]byte, micChunkBytes)
	for ctx.Err() == nil {
		select {
		case ev := <-wakeCh:
			if s.isEnabled() && s.Status().State == StateIdle {
				_ = s.StreamReaderUtterance(ctx, pcm, ev.Wake, vadSilence, 10*time.Second)
				// Drain any stale wake events queued during the utterance/TTS.
				for {
					select {
					case <-wakeCh:
					default:
						goto drained
					}
				}
			drained:
			}
		default:
		}

		n, err := io.ReadFull(pcm, buf)
		if n > 0 && s.isEnabled() && s.Status().State == StateIdle {
			_, _ = pw.Write(buf[:n])
		}
		if err != nil {
			_ = pw.Close()
			<-detErr
			return nil
		}
	}
	_ = pw.Close()
	return <-detErr
}
