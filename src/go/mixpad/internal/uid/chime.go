package uid

import (
	"bytes"
	"context"
	"encoding/binary"
	"fmt"
	"math"
	"os/exec"
	"strings"
	"sync"
	"time"
)

// ChimePlayer plays a notification sound or chime once, respecting context cancellation.
type ChimePlayer interface {
	Play(ctx context.Context, sound string, volume *int) error
}

type systemChimePlayer struct {
	mu sync.Mutex
}

func (p *systemChimePlayer) Play(ctx context.Context, sound string, volume *int) error {
	if ctx.Err() != nil {
		return ctx.Err()
	}
	p.mu.Lock()
	if volume != nil {
		vol := *volume
		if vol < 0 {
			vol = 0
		} else if vol > 100 {
			vol = 100
		}
		_ = exec.CommandContext(ctx, "amixer", "-q", "sset", "System", fmt.Sprintf("%d%%", vol)).Run()
	}
	p.mu.Unlock()

	s := strings.TrimSpace(sound)
	if strings.HasPrefix(s, "/") || strings.HasPrefix(s, "http://") || strings.HasPrefix(s, "https://") {
		cmd := exec.CommandContext(
			ctx,
			"sh",
			"-c",
			`ffmpeg -nostdin -loglevel error -i "$1" -f s16le -acodec pcm_s16le -ac 2 -ar 48000 - | aplay -q -D system -t raw -f S16_LE -c 2 -r 48000 -`,
			"mixpad-chime",
			s,
		)
		return cmd.Run()
	}

	pcm := synthesizeChimePCM(s)
	cmd := exec.CommandContext(ctx, "aplay", "-q", "-D", "system", "-t", "raw", "-f", "S16_LE", "-c", "2", "-r", "48000", "-")
	cmd.Stdin = bytes.NewReader(pcm)
	return cmd.Run()
}

type chimeNote struct {
	freqHz     float64
	durationMs int
	gapMs      int
	amp        float64
}

func chimePattern(name string) []chimeNote {
	switch strings.ToLower(strings.TrimSpace(name)) {
	case "doorbell":
		return []chimeNote{
			{freqHz: 783.99, durationMs: 280, gapMs: 30, amp: 0.45}, // G5
			{freqHz: 659.25, durationMs: 420, gapMs: 0, amp: 0.45},  // E5
		}
	case "alert":
		return []chimeNote{
			{freqHz: 880.00, durationMs: 110, gapMs: 60, amp: 0.45},
			{freqHz: 880.00, durationMs: 110, gapMs: 60, amp: 0.45},
			{freqHz: 1046.50, durationMs: 180, gapMs: 0, amp: 0.48},
		}
	case "alarm":
		return []chimeNote{
			{freqHz: 987.77, durationMs: 180, gapMs: 40, amp: 0.55},
			{freqHz: 783.99, durationMs: 180, gapMs: 40, amp: 0.55},
			{freqHz: 987.77, durationMs: 180, gapMs: 0, amp: 0.55},
		}
	case "ping":
		return []chimeNote{
			{freqHz: 1046.50, durationMs: 240, gapMs: 0, amp: 0.42},
		}
	default: // "chime"
		return []chimeNote{
			{freqHz: 523.25, durationMs: 180, gapMs: 20, amp: 0.42}, // C5
			{freqHz: 659.25, durationMs: 260, gapMs: 0, amp: 0.42},  // E5
		}
	}
}

// synthesizeChimePCM generates 48 kHz stereo S16_LE PCM for a built-in chime.
func synthesizeChimePCM(name string) []byte {
	const sampleRate = 48000
	notes := chimePattern(name)
	totalSamples := 0
	for _, n := range notes {
		totalSamples += (n.durationMs + n.gapMs) * sampleRate / 1000
	}
	buf := make([]byte, totalSamples*4)
	offset := 0
	for _, n := range notes {
		durSamples := n.durationMs * sampleRate / 1000
		gapSamples := n.gapMs * sampleRate / 1000
		attack := sampleRate / 100 // 10 ms fade-in
		if attack > durSamples/3 {
			attack = durSamples / 3
		}
		for i := 0; i < durSamples; i++ {
			env := 1.0
			if i < attack && attack > 0 {
				env = float64(i) / float64(attack)
			} else {
				// Exponential decay for a natural bell/chime tail.
				t := float64(i-attack) / float64(sampleRate)
				env = math.Exp(-5.5 * t)
			}
			sample := math.Sin(2*math.Pi*n.freqHz*float64(i)/float64(sampleRate)) * n.amp * env
			v := int16(sample * 32767)
			binary.LittleEndian.PutUint16(buf[offset:], uint16(v))
			binary.LittleEndian.PutUint16(buf[offset+2:], uint16(v))
			offset += 4
		}
		offset += gapSamples * 4
	}
	return buf
}

func runChimeLoop(ctx context.Context, player ChimePlayer, sound, mode string, intervalSec int, volume *int) {
	if player == nil || strings.TrimSpace(sound) == "" {
		return
	}
	if intervalSec <= 0 {
		intervalSec = 5
	}
	interval := time.Duration(intervalSec) * time.Second

	switch strings.ToLower(strings.TrimSpace(mode)) {
	case "interval":
		ticker := time.NewTicker(interval)
		defer ticker.Stop()
		for {
			_ = player.Play(ctx, sound, volume)
			if ctx.Err() != nil {
				return
			}
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
			}
		}
	case "pause":
		for {
			_ = player.Play(ctx, sound, volume)
			if ctx.Err() != nil {
				return
			}
			timer := time.NewTimer(interval)
			select {
			case <-ctx.Done():
				timer.Stop()
				return
			case <-timer.C:
			}
		}
	default: // "once"
		_ = player.Play(ctx, sound, volume)
	}
}
