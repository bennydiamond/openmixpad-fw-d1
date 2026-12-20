package voiced

import (
	"encoding/binary"
	"fmt"
	"io"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"sync"
	"time"
)

// TTSSink receives synthesized 16-bit PCM audio chunks for playback or test capture.
type TTSSink interface {
	Start(rate, width, channels int) error
	Write(pcm []byte) error
	Stop() error
}

// WAVFileSink writes TTS audio to numbered WAV files in a directory (for PC testing).
type WAVFileSink struct {
	mu       sync.Mutex
	dir      string
	seq      int
	f        *os.File
	rate     int
	width    int
	channels int
	written  uint32
	LastPath string
}

// NewWAVFileSink creates a sink that writes TTS WAV files to dir.
func NewWAVFileSink(dir string) *WAVFileSink {
	return &WAVFileSink{dir: dir}
}

func (s *WAVFileSink) Start(rate, width, channels int) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := os.MkdirAll(s.dir, 0o755); err != nil {
		return err
	}
	s.seq++
	p := filepath.Join(s.dir, fmt.Sprintf("tts_%03d.wav", s.seq))
	f, err := os.Create(p)
	if err != nil {
		return err
	}
	if rate <= 0 {
		rate = 22050
	}
	if width <= 0 {
		width = 2
	}
	if channels <= 0 {
		channels = 1
	}
	s.f = f
	s.rate = rate
	s.width = width
	s.channels = channels
	s.written = 0
	s.LastPath = p
	// Placeholder 44-byte WAV header; patched in Stop().
	_, err = f.Write(make([]byte, 44))
	return err
}

func (s *WAVFileSink) Write(pcm []byte) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.f == nil {
		return nil
	}
	n, err := s.f.Write(pcm)
	s.written += uint32(n)
	return err
}

func (s *WAVFileSink) Stop() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.f == nil {
		return nil
	}
	hdr := make([]byte, 44)
	copy(hdr[0:4], "RIFF")
	binary.LittleEndian.PutUint32(hdr[4:8], 36+s.written)
	copy(hdr[8:12], "WAVE")
	copy(hdr[12:16], "fmt ")
	binary.LittleEndian.PutUint32(hdr[16:20], 16)
	binary.LittleEndian.PutUint16(hdr[20:22], 1)
	binary.LittleEndian.PutUint16(hdr[22:24], uint16(s.channels))
	binary.LittleEndian.PutUint32(hdr[24:28], uint32(s.rate))
	binary.LittleEndian.PutUint32(hdr[28:32], uint32(s.rate*s.channels*s.width))
	binary.LittleEndian.PutUint16(hdr[32:34], uint16(s.channels*s.width))
	binary.LittleEndian.PutUint16(hdr[34:36], uint16(s.width*8))
	copy(hdr[36:40], "data")
	binary.LittleEndian.PutUint32(hdr[40:44], s.written)
	_, _ = s.f.WriteAt(hdr, 0)
	err := s.f.Close()
	s.f = nil
	return err
}

// ALSASink streams TTS PCM to `aplay` on the target device, pacing 40 ms slices
// after a 120 ms pre-buffer so OnAmplitude tracks real-time audio playback.
type ALSASink struct {
	OnAmplitude func(float64)

	mu           sync.Mutex
	cmd          *exec.Cmd
	in           io.WriteCloser
	bytesPerSec  int
	frameBytes   int
	startTime    time.Time
	writtenBytes int64
}

func (s *ALSASink) Start(rate, width, channels int) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if rate <= 0 {
		rate = 22050
	}
	if width <= 0 {
		width = 2
	}
	if channels <= 0 {
		channels = 1
	}
	format := "S16_LE"
	if width == 4 {
		format = "S32_LE"
	}
	cmd := exec.Command("aplay", "-q", "-t", "raw", "-f", format, "-r", fmt.Sprintf("%d", rate), "-c", fmt.Sprintf("%d", channels))
	in, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		_ = in.Close()
		return err
	}
	s.cmd = cmd
	s.in = in
	s.frameBytes = channels * width
	s.bytesPerSec = rate * s.frameBytes
	s.startTime = time.Now()
	s.writtenBytes = 0
	return nil
}

func (s *ALSASink) Write(pcm []byte) error {
	s.mu.Lock()
	in := s.in
	bps := s.bytesPerSec
	frame := s.frameBytes
	start := s.startTime
	onAmp := s.OnAmplitude
	s.mu.Unlock()
	if in == nil {
		return nil
	}
	if bps <= 0 || frame <= 0 {
		_, err := in.Write(pcm)
		return err
	}
	const preBuffer = 120 * time.Millisecond
	sliceBytes := (bps * 40) / 1000
	if rem := sliceBytes % frame; rem != 0 {
		sliceBytes -= rem
	}
	if sliceBytes < frame {
		sliceBytes = frame
	}
	for off := 0; off < len(pcm); {
		end := off + sliceBytes
		if end > len(pcm) {
			end = len(pcm)
		}
		chunk := pcm[off:end]
		if _, err := in.Write(chunk); err != nil {
			return err
		}
		if onAmp != nil {
			onAmp(ComputeRMS(chunk))
		}
		s.mu.Lock()
		s.writtenBytes += int64(len(chunk))
		written := s.writtenBytes
		s.mu.Unlock()

		audioElapsed := time.Duration(written) * time.Second / time.Duration(bps)
		if wait := audioElapsed - preBuffer - time.Since(start); wait > 0 {
			time.Sleep(wait)
		}
		off = end
	}
	return nil
}

func (s *ALSASink) Stop() error {
	s.mu.Lock()
	cmd := s.cmd
	in := s.in
	s.cmd = nil
	s.in = nil
	s.mu.Unlock()
	if in != nil {
		_ = in.Close()
	}
	if cmd != nil {
		return cmd.Wait()
	}
	return nil
}

// ReadWAVPCM reads raw 16-bit PCM bytes from a WAV file (skipping the 44-byte header).
func ReadWAVPCM(path string) ([]byte, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	if len(b) >= 44 && string(b[0:4]) == "RIFF" {
		return b[44:], nil
	}
	return b, nil
}

// ComputeRMS returns normalized RMS amplitude (0.0..1.0) for 16-bit little-endian PCM.
func ComputeRMS(pcm []byte) float64 {
	n := len(pcm) / 2
	if n == 0 {
		return 0
	}
	var sum float64
	for i := 0; i < n; i++ {
		s := int16(binary.LittleEndian.Uint16(pcm[i*2 : i*2+2]))
		f := float64(s) / 32768.0
		sum += f * f
	}
	rms := math.Sqrt(sum / float64(n))
	if rms > 1.0 {
		return 1.0
	}
	return rms
}

// ScalePCMVolume scales 16-bit little-endian PCM by volPct (0..100).
func ScalePCMVolume(pcm []byte, volPct int) []byte {
	if volPct >= 100 {
		return pcm
	}
	if volPct <= 0 {
		return make([]byte, len(pcm))
	}
	scale := float64(volPct) / 100.0
	out := make([]byte, len(pcm))
	n := len(pcm) / 2
	for i := 0; i < n; i++ {
		s := int16(binary.LittleEndian.Uint16(pcm[i*2 : i*2+2]))
		v := int(math.Round(float64(s) * scale))
		if v > 32767 {
			v = 32767
		} else if v < -32768 {
			v = -32768
		}
		binary.LittleEndian.PutUint16(out[i*2:i*2+2], uint16(int16(v)))
	}
	return out
}

// PlayWakeChime plays a short 160 ms two-tone confirmation ping via aplay.
func PlayWakeChime(volPct int) {
	if volPct <= 0 {
		return
	}
	const rate = 16000
	const total = rate * 160 / 1000
	pcm := make([]byte, total*2)
	for i := 0; i < total; i++ {
		t := float64(i) / rate
		freq := 880.0
		if i > total/2 {
			freq = 1318.5
		}
		env := 1.0 - float64(i)/float64(total)
		sample := int16(math.Sin(2*math.Pi*freq*t) * 12000.0 * env)
		binary.LittleEndian.PutUint16(pcm[i*2:i*2+2], uint16(sample))
	}
	scaled := ScalePCMVolume(pcm, volPct)
	cmd := exec.Command("aplay", "-q", "-t", "raw", "-f", "S16_LE", "-r", "16000", "-c", "1")
	in, err := cmd.StdinPipe()
	if err != nil {
		return
	}
	if err := cmd.Start(); err != nil {
		_ = in.Close()
		return
	}
	_, _ = in.Write(scaled)
	_ = in.Close()
	_ = cmd.Wait()
}
