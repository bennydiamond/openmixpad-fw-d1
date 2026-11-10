// touchrec records real touch reports from an evdev node, for measuring a
// finger drag instead of a synthetic one.
//
// With -first it blocks until the first event arrives, prints TOUCH and
// exits (or prints TIMEOUT and exits 3 after -wait); the capture script uses
// this to arm a trace. Without it, it logs every SYN_REPORT for -dur:
//
//	E <kernel_realtime_s> <receive_realtime_s> <x> <y> <btn_touch>
//
// kernel_realtime is the evdev event timestamp; the difference to
// receive_realtime is the kernel-to-userspace delivery delay.
package main

import (
	"encoding/binary"
	"flag"
	"fmt"
	"os"
	"time"
)

func main() {
	dev := flag.String("dev", "/dev/input/event1", "evdev node of the touchscreen")
	first := flag.Bool("first", false, "exit as soon as any event arrives")
	wait := flag.Duration("wait", 240*time.Second, "with -first: give up after this long")
	dur := flag.Duration("dur", 12*time.Second, "record duration")
	flag.Parse()

	f, err := os.Open(*dev)
	if err != nil {
		fmt.Fprintln(os.Stderr, "touchrec:", err)
		os.Exit(1)
	}
	if *first {
		go func() { time.Sleep(*wait); fmt.Println("TIMEOUT"); os.Exit(3) }()
	} else {
		go func() { time.Sleep(*dur); os.Exit(0) }()
	}

	buf := make([]byte, 24) // struct input_event on a 64-bit kernel
	var x, y int32
	down := int32(-1) // -1 until a BTN_TOUCH event has been seen
	for {
		if _, err := f.Read(buf); err != nil {
			return
		}
		if *first {
			fmt.Println("TOUCH")
			return
		}
		sec := int64(binary.LittleEndian.Uint64(buf[0:]))
		usec := int64(binary.LittleEndian.Uint64(buf[8:]))
		typ := binary.LittleEndian.Uint16(buf[16:])
		code := binary.LittleEndian.Uint16(buf[18:])
		val := int32(binary.LittleEndian.Uint32(buf[20:]))
		switch {
		case typ == 3 && code == 0x35:
			x = val
		case typ == 3 && code == 0x36:
			y = val
		case typ == 1 && code == 0x14a:
			down = val
		case typ == 0 && code == 0:
			fmt.Printf("E %d.%06d %.6f %d %d %d\n", sec, usec, float64(time.Now().UnixNano())/1e9, x, y, down)
		}
	}
}
