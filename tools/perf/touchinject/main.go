// touchinject synthesizes a single-finger drag on an evdev touchscreen node
// and logs every injected report, so that UI performance runs are repeatable.
//
// The finger sweeps Y as a triangle wave between -y0 and -y1 at a fixed X.
// Events use multitouch protocol A, which is what the MixPad D1's FT6336
// driver (fts_ts) emits: per report ABS_MT_TRACKING_ID, ABS_MT_TOUCH_MAJOR,
// ABS_MT_POSITION_X/Y, (BTN_TOUCH 1 on the first report), SYN_MT_REPORT,
// SYN_REPORT; release is BTN_TOUCH 0, SYN_MT_REPORT, SYN_REPORT.
//
// Output, one line per report:
//
//	T <realtime_s> <monotonic_s> <y>     moving report
//	H <realtime_s> <monotonic_s> <y>     final hold report (with -hold)
//	U <realtime_s> <monotonic_s> 0       release
//
// Realtime matches dbus-monitor timestamps; monotonic matches ftrace when
// trace_clock is "mono".
package main

import (
	"encoding/binary"
	"flag"
	"fmt"
	"os"
	"syscall"
	"time"
	"unsafe"
)

type inputEvent struct {
	Sec, Usec  int64
	Type, Code uint16
	Value      int32
}

const (
	evSyn = 0x00
	evKey = 0x01
	evAbs = 0x03

	synReport   = 0
	synMtReport = 2
	btnTouch    = 0x14a

	absMtTouchMajor = 0x30
	absMtPositionX  = 0x35
	absMtPositionY  = 0x36
	absMtTrackingID = 0x39

	clockMonotonic = 1
)

func monotonic() float64 {
	var ts syscall.Timespec
	syscall.Syscall(syscall.SYS_CLOCK_GETTIME, clockMonotonic, uintptr(unsafe.Pointer(&ts)), 0)
	return float64(ts.Sec) + float64(ts.Nsec)/1e9
}

func realtime() float64 { return float64(time.Now().UnixNano()) / 1e9 }

func main() {
	dev := flag.String("dev", "/dev/input/event1", "evdev node of the touchscreen")
	x := flag.Int("x", 85, "finger X (panel is 170 wide)")
	y0 := flag.Int("y0", 110, "sweep start Y (also the release position)")
	y1 := flag.Int("y1", 260, "sweep end Y")
	hz := flag.Float64("hz", 100, "report rate; the real panel reports at ~96 Hz")
	period := flag.Duration("period", 600*time.Millisecond, "time for one full y0->y1->y0 sweep")
	dur := flag.Duration("dur", 5*time.Second, "total drag duration")
	hold := flag.Duration("hold", 0, "hold still at y0 this long before releasing")
	flag.Parse()

	f, err := os.OpenFile(*dev, os.O_WRONLY, 0)
	if err != nil {
		fmt.Fprintln(os.Stderr, "touchinject:", err)
		os.Exit(1)
	}
	defer f.Close()

	emit := func(t, c uint16, v int32) {
		if err := binary.Write(f, binary.LittleEndian, inputEvent{Type: t, Code: c, Value: v}); err != nil {
			fmt.Fprintln(os.Stderr, "touchinject: write:", err)
			os.Exit(1)
		}
	}
	report := func(y int, first bool) {
		emit(evAbs, absMtTrackingID, 0)
		emit(evAbs, absMtTouchMajor, 8)
		emit(evAbs, absMtPositionX, int32(*x))
		emit(evAbs, absMtPositionY, int32(y))
		if first {
			emit(evKey, btnTouch, 1)
		}
		emit(evSyn, synMtReport, 0)
		emit(evSyn, synReport, 0)
	}

	start := time.Now()
	interval := time.Duration(float64(time.Second) / *hz)
	n := 0
	for {
		elapsed := time.Since(start)
		if elapsed > *dur {
			break
		}
		phase := float64(elapsed%*period) / float64(*period)
		tri := phase * 2
		if tri > 1 {
			tri = 2 - tri
		}
		y := *y0 + int(tri*float64(*y1-*y0)+0.5)
		report(y, n == 0)
		fmt.Printf("T %.6f %.6f %d\n", realtime(), monotonic(), y)
		n++
		time.Sleep(time.Until(start.Add(time.Duration(n) * interval)))
	}
	if *hold > 0 {
		report(*y0, n == 0)
		fmt.Printf("H %.6f %.6f %d\n", realtime(), monotonic(), *y0)
		time.Sleep(*hold)
	}
	emit(evKey, btnTouch, 0)
	emit(evSyn, synMtReport, 0)
	emit(evSyn, synReport, 0)
	fmt.Printf("U %.6f %.6f 0\n", realtime(), monotonic())
}
