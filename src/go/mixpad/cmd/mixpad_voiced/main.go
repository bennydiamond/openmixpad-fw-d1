package main

import (
	"bufio"
	"context"
	"flag"
	"log"
	"net"
	"os"
	"os/signal"
	"syscall"
	"time"

	"mixpad/internal/voiced"
)

func main() {
	listen := flag.String("listen", ":10700", "Wyoming TCP listen address")
	name := flag.String("name", "OpenMixPad Voice Satellite", "Satellite name")
	area := flag.String("area", "", "Home Assistant area")
	wakeWord := flag.String("wake-word", "okay_nabu", "Active wake word")
	enabled := flag.Bool("enabled", true, "Enable voice satellite on start")
	pcmIn := flag.String("pcm-in", "", "PC test mode: WAV/PCM file to stream after peer connects")
	ttsOut := flag.String("tts-out", "", "PC test mode: directory to write received TTS WAV files")
	mockHA := flag.Bool("mock-ha", false, "PC test mode: run an in-process mock Wyoming HA Assist peer")
	flag.Parse()

	var sink voiced.TTSSink = &voiced.ALSASink{}
	if *ttsOut != "" {
		sink = voiced.NewWAVFileSink(*ttsOut)
	}

	srv := voiced.NewVoiceServer(voiced.Config{
		ListenAddr: *listen,
		Name:       *name,
		Area:       *area,
		WakeWord:   *wakeWord,
		Enabled:    *enabled,
		Sink:       sink,
		OnState: func(snap voiced.StatusSnapshot) {
			log.Printf("state=%s ha=%v amp=%.3f", snap.State, snap.HAConnected, snap.AmplitudeRMS)
		},
	})

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	go func() {
		if err := srv.Listen(ctx); err != nil {
			log.Fatalf("listen: %v", err)
		}
	}()

	if *mockHA {
		go runMockHAPeer(ctx, srv.Addr())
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
