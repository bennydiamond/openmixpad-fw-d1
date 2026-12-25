// Package main implements mixpad_touch_stats: a hardware-level touch input
// profiler and event rate analyzer for the MixPad D1 FocalTech FT6336 touchscreen.
package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"sync"
	"syscall"
	"time"

	"mixpad/internal/inputdev"
)

// Linux input_event struct (64-bit kernel: 24 bytes, 32-bit: 16 bytes).
// On ARM64 (Linux 64-bit):
// timeval: 8 bytes sec + 8 bytes usec = 16 bytes
// type:    2 bytes
// code:    2 bytes
// value:   4 bytes
// Total = 24 bytes.

type inputEvent64 struct {
	Sec   int64
	Usec  int64
	Type  uint16
	Code  uint16
	Value int32
}

const (
	evSyn           = 0x00
	evKey           = 0x01
	evAbs           = 0x03
	synReport       = 0x00
	btnTouch        = 0x14a // 330
	absMtSlot       = 0x2f
	absMtPosTouchX  = 0x35
	absMtPosTouchY  = 0x36
	absMtTrackingID = 0x39
)

func main() {
	devFlag := flag.String("dev", inputdev.Touch(), "Input event device path")
	intervalFlag := flag.Duration("interval", 1*time.Second, "Stats aggregation interval")
	flag.Parse()

	f, err := os.Open(*devFlag)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error opening %s: %v\n", *devFlag, err)
		os.Exit(1)
	}
	defer f.Close()

	ctx, cancel := context.WithCancel(context.Background())
	sigChan := make(chan os.Signal, 1)
	signal.Notify(sigChan, os.Interrupt, syscall.SIGTERM)
	go func() {
		<-sigChan
		cancel()
	}()

	var mu sync.Mutex
	type touchSample struct {
		deltaMs   float64
		kernelLag float64
		x, y      int32
	}

	var samples []touchSample
	var touchDown bool
	var totalReports int
	var lastEventTime time.Time
	var currentX, currentY int32

	fmt.Printf("========================================================================================\n")
	fmt.Printf(" MixPad Touch Profiler -- Monitoring %s (FT6336 I2C Touchscreen)\n", *devFlag)
	fmt.Printf(" Drag finger on LCD screen to measure physical touch polling rate and latency jitter.\n")
	fmt.Printf("========================================================================================\n\n")

	ticker := time.NewTicker(*intervalFlag)
	defer ticker.Stop()

	go func() {
		for {
			select {
			case <-ctx.Done():
				return
			case t := <-ticker.C:
				mu.Lock()
				n := len(samples)
				if n == 0 {
					status := "IDLE (No Touch)"
					if touchDown {
						status = fmt.Sprintf("HOLDING stationary at (%d, %d)", currentX, currentY)
					}
					fmt.Printf("[%s] State: %-28s | Rate: %5.1f Hz | Jitter: --- ms | Kernel Lag: --- ms\n",
						t.Format("15:04:05"), status, 0.0)
					mu.Unlock()
					continue
				}

				var sumDelta, minDelta, maxDelta float64
				var sumLag float64
				minDelta = 9999.0

				for _, s := range samples {
					sumDelta += s.deltaMs
					sumLag += s.kernelLag
					if s.deltaMs < minDelta {
						minDelta = s.deltaMs
					}
					if s.deltaMs > maxDelta {
						maxDelta = s.deltaMs
					}
				}
				avgDelta := sumDelta / float64(n)
				avgLag := sumLag / float64(n)
				hz := float64(n) / intervalFlag.Seconds()
				status := fmt.Sprintf("DRAGGING at (%d, %d)", currentX, currentY)
				samples = nil
				mu.Unlock()

				fmt.Printf("[%s] State: %-28s | Rate: %5.1f Hz | Avg: %4.1fms (min:%4.1f max:%4.1f) | Lag: %4.1fms\n",
					t.Format("15:04:05"), status, hz, avgDelta, minDelta, maxDelta, avgLag)
			}
		}
	}()

	buf := make([]byte, 24)
	for {
		select {
		case <-ctx.Done():
			return
		default:
		}

		_, err := f.Read(buf)
		if err != nil {
			if ctx.Err() != nil {
				return
			}
			fmt.Fprintf(os.Stderr, "Read error: %v\n", err)
			return
		}

		var ev inputEvent64
		if err := binary.Read(bytes.NewReader(buf), binary.LittleEndian, &ev); err != nil {
			continue
		}

		now := time.Now()
		evTime := time.Unix(ev.Sec, ev.Usec*1000)

		mu.Lock()
		switch ev.Type {
		case evKey:
			if ev.Code == btnTouch {
				touchDown = ev.Value == 1
			}
		case evAbs:
			if ev.Code == absMtPosTouchX {
				currentX = ev.Value
			} else if ev.Code == absMtPosTouchY {
				currentY = ev.Value
			}
		case evSyn:
			if ev.Code == synReport {
				totalReports++
				var deltaMs float64
				if !lastEventTime.IsZero() {
					deltaMs = float64(now.Sub(lastEventTime).Microseconds()) / 1000.0
				}
				lastEventTime = now
				kernelLag := float64(now.Sub(evTime).Microseconds()) / 1000.0
				if kernelLag < 0 {
					kernelLag = 0
				}

				if touchDown && deltaMs > 0 && deltaMs < 500 {
					samples = append(samples, touchSample{
						deltaMs:   deltaMs,
						kernelLag: kernelLag,
						x:         currentX,
						y:         currentY,
					})
				}
			}
		}
		mu.Unlock()
	}
}
