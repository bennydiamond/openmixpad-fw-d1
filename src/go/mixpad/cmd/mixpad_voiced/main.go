package main

import (
	"bufio"
	"context"
	"flag"
	"log"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"mixpad/internal/logx"
	"mixpad/internal/voiced"
)

func defaultSatelliteName() string {
	if h, err := os.Hostname(); err == nil {
		if h = strings.TrimSpace(h); h != "" {
			return h + " Voice"
		}
	}
	return "OpenMixPad Voice Satellite"
}

func main() {
	listen := flag.String("listen", ":10700", "Wyoming TCP listen address")
	name := flag.String("name", defaultSatelliteName(), "Satellite name")
	area := flag.String("area", "", "Home Assistant area")
	wakeWord := flag.String("wake-word", "okay_nabu", "Active wake word")
	enabled := flag.Bool("enabled", false, "Enable voice satellite on start (standalone mode)")
	standalone := flag.Bool("standalone", false, "Run without D-Bus/configd (for PC testing)")
	pcmIn := flag.String("pcm-in", "", "PC test mode: WAV/PCM file to stream after peer connects")
	ttsOut := flag.String("tts-out", "", "PC test mode: directory to write received TTS WAV files")
	mockHA := flag.Bool("mock-ha", false, "PC test mode: run an in-process mock Wyoming HA Assist peer")
	wakeBin := flag.String("wake-bin", "", "Path to mixpad_wakeword binary for live wake-word detection")
	wakeModel := flag.String("wake-model", "", "Path to .tflite wake-word model")
	micCmd := flag.String("mic-cmd", "", "Shell command producing 16 kHz mono S16_LE PCM on stdout (e.g. arecord)")
	stderr := flag.Bool("stderr", false, "Log to stderr instead of syslog")
	flag.Parse()

	logger := logx.New("mixpad_voiced", *stderr)

	var sink voiced.TTSSink = &voiced.ALSASink{}
	if *ttsOut != "" {
		sink = voiced.NewWAVFileSink(*ttsOut)
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	if !*standalone && *pcmIn == "" && *ttsOut == "" && !*mockHA && *micCmd == "" {
		d := voiced.NewDaemon(voiced.Config{
			ListenAddr: *listen,
			Name:       *name,
			Area:       *area,
			WakeWord:   *wakeWord,
			Enabled:    *enabled,
			Sink:       sink,
			Log:        logger,
		}, "system", logger)
		if err := d.Run(ctx); err != nil {
			logger.Fatalf("voiced daemon: %v", err)
		}
		return
	}

	srv := voiced.NewVoiceServer(voiced.Config{
		ListenAddr: *listen,
		Name:       *name,
		Area:       *area,
		WakeWord:   *wakeWord,
		Enabled:    *enabled || *pcmIn != "",
		Sink:       sink,
		OnState: func(snap voiced.StatusSnapshot) {
			log.Printf("state=%s ha=%v amp=%.3f", snap.State, snap.HAConnected, snap.AmplitudeRMS)
		},
	})

	go func() {
		if err := srv.Listen(ctx); err != nil {
			log.Fatalf("listen: %v", err)
		}
	}()

	if *mockHA {
		go runMockHAPeer(ctx, srv.Addr())
	}

	if *micCmd != "" && *wakeBin != "" && *wakeModel != "" {
		parts := strings.Fields(*micCmd)
		mc := exec.CommandContext(ctx, parts[0], parts[1:]...)
		pcmOut, err := mc.StdoutPipe()
		if err != nil {
			log.Fatalf("mic-cmd pipe: %v", err)
		}
		if err := mc.Start(); err != nil {
			log.Fatalf("mic-cmd start: %v", err)
		}
		det := &voiced.SubprocessWakeDetector{
			Binary:    *wakeBin,
			ModelPath: *wakeModel,
		}
		if err := srv.RunWakeLoop(ctx, pcmOut, det, 1200*time.Millisecond); err != nil && ctx.Err() == nil {
			log.Fatalf("wake loop: %v", err)
		}
		return
	}

	if *pcmIn != "" {
		pcm, err := voiced.ReadWAVPCM(*pcmIn)
		if err != nil {
			log.Fatalf("read pcm-in %s: %v", *pcmIn, err)
		}
		for i := 0; i < 50; i++ {
			if srv.Status().HAConnected {
				break
			}
			time.Sleep(100 * time.Millisecond)
		}
		if err := srv.StreamUtterance(pcm, *wakeWord); err != nil {
			log.Fatalf("stream utterance: %v", err)
		}
		time.Sleep(500 * time.Millisecond)
		return
	}

	<-ctx.Done()
}

func runMockHAPeer(ctx context.Context, addr string) {
	var conn net.Conn
	var err error
	for i := 0; i < 40; i++ {
		conn, err = net.Dial("tcp", addr)
		if err == nil {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	if err != nil {
		log.Printf("mock-ha dial error: %v", err)
		return
	}
	defer conn.Close()
	r := bufio.NewReader(conn)
	for ctx.Err() == nil {
		ev, err := voiced.ReadEvent(r)
		if err != nil {
			return
		}
		if ev.Type == "audio-stop" {
			_ = voiced.WriteEvent(conn, voiced.Event{
				Type: "audio-start",
				Data: map[string]any{"rate": 16000, "width": 2, "channels": 1},
			})
			_ = voiced.WriteEvent(conn, voiced.Event{
				Type:    "audio-chunk",
				Payload: make([]byte, 1600),
			})
			_ = voiced.WriteEvent(conn, voiced.Event{Type: "audio-stop"})
		}
	}
	_ = os.Stdout.Sync()
}
