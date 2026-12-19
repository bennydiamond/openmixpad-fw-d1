package voiced

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"os/exec"
)

// WakeEvent is emitted when a wake word is detected in a 16 kHz S16_LE PCM stream.
type WakeEvent struct {
	Wake  string  `json:"wake"`
	Score float64 `json:"score"`
}

// WakeDetector listens to 16 kHz mono S16_LE PCM and emits WakeEvents.
type WakeDetector interface {
	Run(ctx context.Context, pcm io.Reader, onWake func(WakeEvent)) error
}

// SubprocessWakeDetector runs an external wake-word binary (e.g. mixpad_wakeword using
// microWakeWord/tflite-micro) that reads 16 kHz mono S16_LE PCM on stdin and writes
// one JSON WakeEvent line per detection to stdout.
type SubprocessWakeDetector struct {
	Binary    string
	ModelPath string
	Threshold float64
}

func (d *SubprocessWakeDetector) Run(ctx context.Context, pcm io.Reader, onWake func(WakeEvent)) error {
	args := []string{}
	if d.ModelPath != "" {
		args = append(args, "--model", d.ModelPath)
	}
	cmd := exec.CommandContext(ctx, d.Binary, args...)
	cmd.Stdin = pcm
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		return err
	}
	sc := bufio.NewScanner(stdout)
	for sc.Scan() {
		var ev WakeEvent
		if err := json.Unmarshal(sc.Bytes(), &ev); err == nil && ev.Wake != "" {
			if d.Threshold <= 0 || ev.Score >= d.Threshold {
				onWake(ev)
			}
		}
	}
	return cmd.Wait()
}
