// Package inputdev finds the device's input devices by what they can do. The kernel numbers /dev/input/eventN in the
// order the drivers start, which differs between the stock kernel and ours.
package inputdev

import (
	"bufio"
	"io"
	"os"
	"strconv"
	"strings"
)

const procDevices = "/proc/bus/input/devices"

const (
	keyF2           = 60
	absMtPositionX  = 0x35
	stockButtonPath = "/dev/input/event3"
	stockTouchPath  = "/dev/input/event1"
)

// Button returns the path of the front button, or its path on the stock system when it is not found.
func Button() string {
	return fromProc(stockButtonPath, func(d device) bool { return d.has("KEY", keyF2) && d.bits["ABS"] == "" })
}

// Touch returns the path of the touch panel, or its path on the stock system when it is not found.
func Touch() string {
	return fromProc(stockTouchPath, func(d device) bool { return d.has("ABS", absMtPositionX) })
}

type device struct {
	event string
	bits  map[string]string // "KEY" -> "9000000000000000 0", as the kernel prints them
}

// has tells whether a bit is set. The kernel prints 64-bit words in hexadecimal, the most significant word first.
func (d device) has(kind string, bit int) bool {
	words := strings.Fields(d.bits[kind])
	i := len(words) - 1 - bit/64
	if i < 0 {
		return false
	}
	v, err := strconv.ParseUint(words[i], 16, 64)
	return err == nil && v>>(bit%64)&1 == 1
}

func fromProc(fallback string, match func(device) bool) string {
	f, err := os.Open(procDevices)
	if err != nil {
		return fallback
	}
	defer f.Close()
	if path := find(f, match); path != "" {
		return path
	}
	return fallback
}

func find(r io.Reader, match func(device) bool) string {
	d := device{bits: map[string]string{}}
	found := ""
	end := func() {
		if found == "" && d.event != "" && match(d) {
			found = "/dev/input/" + d.event
		}
		d = device{bits: map[string]string{}}
	}
	sc := bufio.NewScanner(r)
	for sc.Scan() {
		line := sc.Text()
		switch {
		case line == "":
			end()
		case strings.HasPrefix(line, "H: Handlers="):
			for _, h := range strings.Fields(strings.TrimPrefix(line, "H: Handlers=")) {
				if strings.HasPrefix(h, "event") {
					d.event = h
				}
			}
		case strings.HasPrefix(line, "B: "):
			if kind, value, ok := strings.Cut(line[3:], "="); ok {
				d.bits[kind] = value
			}
		}
	}
	end()
	return found
}
