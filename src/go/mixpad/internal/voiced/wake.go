package voiced

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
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
	if d.Threshold > 0 {
		args = append(args, "--threshold", fmt.Sprintf("%.3f", d.Threshold))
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

// SensitivityToCutoff maps user-facing sensitivity (0.0..1.0, default 0.5)
// to a microWakeWord probability cutoff (0.995 at 0.0 -> 0.97 at 0.5 -> 0.85 at 1.0).
func SensitivityToCutoff(sens float64) float64 {
	if sens < 0 {
		sens = 0
	}
	if sens > 1 {
		sens = 1
	}
	if sens <= 0.5 {
		return 0.995 - (sens/0.5)*0.025
	}
	return 0.97 - ((sens-0.5)/0.5)*0.12
}

// ResolveWakeModel resolves a wake-word name (e.g. "okay_nabu") across user-defined
// models in userDir (/userdata/wakewords) first, then built-in models in oemDir (/oem/wakewords).
func ResolveWakeModel(name, userDir, oemDir string) string {
	clean := filepath.Base(strings.TrimSpace(name))
	if clean == "" || clean == "." || clean == ".." {
		clean = "okay_nabu"
	}
	if !strings.HasSuffix(clean, ".tflite") {
		clean += ".tflite"
	}
	for _, dir := range []string{userDir, oemDir} {
		if dir == "" {
			continue
		}
		p := filepath.Join(dir, clean)
		if st, err := os.Stat(p); err == nil && !st.IsDir() {
			return p
		}
	}
	if oemDir != "" {
		return filepath.Join(oemDir, clean)
	}
	return filepath.Join(userDir, clean)
}
