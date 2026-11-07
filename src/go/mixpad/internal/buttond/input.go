package buttond

import (
	"context"
	"encoding/binary"
	"io"
	"log"
	"os"
	"time"
)

// KeyEvent is one physical press/release of the watched key.
type KeyEvent struct {
	Pressed bool
	At      time.Time
}

// linux struct input_event on 64-bit targets (arm64, amd64): 24 bytes.
type inputEvent struct {
	Sec, Usec int64
	Type      uint16
	Code      uint16
	Value     int32
}

const (
	evKey  = 1
	KeyF2  = 60 // the MixPad D1 front button
	evSize = 24
)

// ReadKey streams press/release events for `code` from an evdev node. The
// device is opened read-only and never grabbed, so Layer 1 keeps receiving
// every event. If the node disappears it is re-opened every 2 s.
func ReadKey(ctx context.Context, path string, code uint16, lg *log.Logger) <-chan KeyEvent {
	out := make(chan KeyEvent, 64)
	go func() {
		defer close(out)
		for ctx.Err() == nil {
			f, err := os.Open(path)
			if err != nil {
				lg.Printf("open %s: %v (retry in 2s)", path, err)
				select {
				case <-ctx.Done():
					return
				case <-time.After(2 * time.Second):
				}
				continue
			}
			lg.Printf("reading %s (key code %d)", path, code)
			go func() { <-ctx.Done(); f.Close() }()
			buf := make([]byte, evSize)
			for {
				if _, err := io.ReadFull(f, buf); err != nil {
					if ctx.Err() == nil {
						lg.Printf("read %s: %v", path, err)
					}
					break
				}
				var ev inputEvent
				ev.Sec = int64(binary.LittleEndian.Uint64(buf[0:8]))
				ev.Usec = int64(binary.LittleEndian.Uint64(buf[8:16]))
				ev.Type = binary.LittleEndian.Uint16(buf[16:18])
				ev.Code = binary.LittleEndian.Uint16(buf[18:20])
				ev.Value = int32(binary.LittleEndian.Uint32(buf[20:24]))
				if ev.Type != evKey || ev.Code != code || (ev.Value != 0 && ev.Value != 1) {
					continue // ignore sync, other keys and auto-repeat (value 2)
				}
				select {
				case out <- KeyEvent{Pressed: ev.Value == 1, At: time.Now()}:
				default:
					lg.Printf("event queue full, dropping")
				}
			}
			f.Close()
			select {
			case <-ctx.Done():
				return
			case <-time.After(time.Second):
			}
		}
	}()
	return out
}
