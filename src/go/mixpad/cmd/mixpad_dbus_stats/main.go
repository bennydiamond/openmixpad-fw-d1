// Package main implements mixpad_dbus_stats: a high-resolution D-Bus traffic
// monitor and statistics profiler for the Orvibo MixPad D1.
package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"sort"
	"strings"
	"sync"
	"syscall"
	"time"
	"unsafe"

	"github.com/godbus/dbus/v5"
)

type winsize struct {
	Row    uint16
	Col    uint16
	Xpixel uint16
	Ypixel uint16
}

func getTerminalSize() (int, int, bool) {
	var ws winsize
	_, _, err := syscall.Syscall(syscall.SYS_IOCTL, os.Stdout.Fd(), uintptr(syscall.TIOCGWINSZ), uintptr(unsafe.Pointer(&ws)))
	if err != 0 || ws.Col == 0 {
		return 120, 30, false
	}
	return int(ws.Col), int(ws.Row), true
}

type msgKey struct {
	mType  string
	path   string
	opKey  string
}

type statCount struct {
	lastSecond   int
	total        int
	latestDetail string
}

func typeStr(t dbus.Type) string {
	switch t {
	case dbus.TypeMethodCall:
		return "MethodCall"
	case dbus.TypeMethodReply:
		return "MethodReturn"
	case dbus.TypeError:
		return "Error"
	case dbus.TypeSignal:
		return "Signal"
	default:
		return fmt.Sprintf("Type(%d)", t)
	}
}

func cleanIface(iface string) string {
	iface = strings.TrimPrefix(iface, "org.freedesktop.DBus.")
	iface = strings.TrimPrefix(iface, "org.mixpad.")
	return iface
}

func formatVariant(v any) string {
	switch val := v.(type) {
	case dbus.Variant:
		return formatVariant(val.Value())
	case string:
		if len(val) > 22 {
			return `"` + val[:19] + `..."`
		}
		return `"` + val + `"`
	case bool:
		if val {
			return "true"
		}
		return "false"
	case []byte:
		return fmt.Sprintf("[%dB]", len(val))
	case []any:
		var items []string
		for _, it := range val {
			items = append(items, formatVariant(it))
			if len(items) >= 3 {
				items = append(items, "...")
				break
			}
		}
		return "[" + strings.Join(items, ", ") + "]"
	default:
		s := fmt.Sprintf("%v", val)
		if len(s) > 22 {
			return s[:19] + "..."
		}
		return s
	}
}

func formatPropMap(m map[string]dbus.Variant) (string, string) {
	if len(m) == 0 {
		return "", "{}"
	}
	var keys []string
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)

	var pairs []string
	for _, k := range keys {
		pairs = append(pairs, fmt.Sprintf("%s: %s", k, formatVariant(m[k])))
	}
	return strings.Join(keys, ","), "{" + strings.Join(pairs, ", ") + "}"
}

func parseCallOrSignal(msg *dbus.Message, iface, member string) (opKey string, detail string) {
	shortIface := cleanIface(iface)

	// 1. PropertiesChanged
	if member == "PropertiesChanged" && len(msg.Body) >= 2 {
		if props, ok := msg.Body[1].(map[string]dbus.Variant); ok {
			keys, repr := formatPropMap(props)
			if keys != "" {
				return "PropertiesChanged[" + keys + "]", "PropertiesChanged " + repr
			}
		}
		return "PropertiesChanged", "PropertiesChanged {}"
	}

	// 2. StateChanged (org.mixpad.*.StateChanged carries map[string]dbus.Variant in Body[0])
	if member == "StateChanged" && len(msg.Body) >= 1 {
		if props, ok := msg.Body[0].(map[string]dbus.Variant); ok {
			_, repr := formatPropMap(props)
			return "StateChanged", "StateChanged " + repr
		}
		return "StateChanged", fmt.Sprintf("StateChanged(%s)", formatVariant(msg.Body[0]))
	}

	// 3. Properties.Get
	if (shortIface == "Properties" || iface == "org.freedesktop.DBus.Properties") && member == "Get" && len(msg.Body) >= 2 {
		targetIface, _ := msg.Body[0].(string)
		propName, _ := msg.Body[1].(string)
		targetShort := cleanIface(targetIface)
		return fmt.Sprintf("Properties.Get(%s.%s)", targetShort, propName),
			fmt.Sprintf("Properties.Get(%s.%s)", targetShort, propName)
	}

	// 4. Properties.GetAll
	if (shortIface == "Properties" || iface == "org.freedesktop.DBus.Properties") && member == "GetAll" && len(msg.Body) >= 1 {
		targetIface, _ := msg.Body[0].(string)
		targetShort := cleanIface(targetIface)
		return fmt.Sprintf("Properties.GetAll(%s)", targetShort),
			fmt.Sprintf("Properties.GetAll(%s)", targetShort)
	}

	// 5. Properties.Set
	if (shortIface == "Properties" || iface == "org.freedesktop.DBus.Properties") && member == "Set" && len(msg.Body) >= 3 {
		targetIface, _ := msg.Body[0].(string)
		propName, _ := msg.Body[1].(string)
		targetShort := cleanIface(targetIface)
		valStr := formatVariant(msg.Body[2])
		return fmt.Sprintf("Properties.Set(%s.%s)", targetShort, propName),
			fmt.Sprintf("Properties.Set(%s.%s, val=%s)", targetShort, propName, valStr)
	}

	// 6. Generic Method or Signal with arguments
	prefix := member
	if shortIface != "" && shortIface != "Properties" {
		prefix = shortIface + "." + member
	}

	if len(msg.Body) == 0 {
		return prefix, prefix + "()"
	}

	var args []string
	for _, arg := range msg.Body {
		args = append(args, formatVariant(arg))
		if len(args) >= 4 {
			args = append(args, "...")
			break
		}
	}
	return prefix, fmt.Sprintf("%s(%s)", prefix, strings.Join(args, ", "))
}

func parseReturn(msg *dbus.Message, orig string) (opKey string, detail string) {
	if orig == "" {
		if len(msg.Body) == 0 {
			return "return", "return ()"
		}
		var args []string
		for _, arg := range msg.Body {
			args = append(args, formatVariant(arg))
		}
		return "return", "return -> (" + strings.Join(args, ", ") + ")"
	}

	opKey = "return:" + orig

	if len(msg.Body) == 0 {
		return opKey, "return -> " + orig + "()"
	}

	// Check if body is a property map (e.g. from GetAll)
	if len(msg.Body) == 1 {
		if props, ok := msg.Body[0].(map[string]dbus.Variant); ok {
			_, repr := formatPropMap(props)
			return opKey, "return -> " + orig + " " + repr
		}
	}

	var args []string
	for _, arg := range msg.Body {
		args = append(args, formatVariant(arg))
		if len(args) >= 3 {
			args = append(args, "...")
			break
		}
	}
	return opKey, fmt.Sprintf("return -> %s(%s)", orig, strings.Join(args, ", "))
}

func main() {
	allFlag := flag.Bool("all", false, "Monitor all system D-Bus traffic, not just org.mixpad")
	dimmerFlag := flag.Bool("dimmer", false, "Filter strictly to Dimmer & DimmerCoordinator messages")
	filterFlag := flag.String("filter", "", "Custom substring filter for path/interface/member")
	intervalFlag := flag.Duration("interval", 1*time.Second, "Stats aggregation and refresh interval (e.g. 1s, 500ms)")
	rawFlag := flag.Bool("raw", false, "Stream raw message lines as they arrive instead of dashboard table")
	scrollFlag := flag.Bool("scroll", false, "Scroll periodic tables downwards instead of dynamic in-place screen updates")
	widthFlag := flag.Int("width", 0, "Override terminal column width (default: auto-detected, min 80)")
	busFlag := flag.String("bus", "system", "D-Bus bus to monitor: system or session")
	topFlag := flag.Int("top", 30, "Maximum number of stats lines to display per period")
	flag.Parse()

	var conn *dbus.Conn
	var err error
	if *busFlag == "session" {
		conn, err = dbus.ConnectSessionBus()
	} else {
		conn, err = dbus.ConnectSystemBus()
	}
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error connecting to %s bus: %v\n", *busFlag, err)
		os.Exit(1)
	}
	defer conn.Close()

	rules := []string{
		"type='signal'",
		"type='method_call'",
		"type='method_return'",
		"type='error'",
	}
	call := conn.BusObject().Call("org.freedesktop.DBus.Monitoring.BecomeMonitor", 0, rules, uint32(0))
	if call.Err != nil {
		for _, r := range rules {
			_ = conn.BusObject().Call("org.freedesktop.DBus.AddMatch", 0, r)
		}
	}

	msgChan := make(chan *dbus.Message, 2000)
	conn.Eavesdrop(msgChan)

	ctx, cancel := context.WithCancel(context.Background())
	sigChan := make(chan os.Signal, 2)
	signal.Notify(sigChan, os.Interrupt, syscall.SIGTERM)

	cols, rows, isTTY := getTerminalSize()
	if *widthFlag > 0 {
		cols = *widthFlag
	}

	// Listen for terminal resize
	winchChan := make(chan os.Signal, 1)
	signal.Notify(winchChan, syscall.SIGWINCH)
	go func() {
		for {
			select {
			case <-ctx.Done():
				return
			case <-winchChan:
				c, r, _ := getTerminalSize()
				if *widthFlag == 0 && c > 0 {
					cols = c
					rows = r
				}
			}
		}
	}()

	inPlace := isTTY && !*scrollFlag && !*rawFlag

	cleanup := func() {
		if inPlace {
			// Show cursor and restore primary screen buffer
			fmt.Print("\033[?25h\033[?1049l")
		}
	}

	go func() {
		<-sigChan
		cleanup()
		cancel()
		os.Exit(0)
	}()
	defer cleanup()

	if inPlace {
		// Enter alternate screen buffer, hide cursor, clear screen
		fmt.Print("\033[?1049h\033[?25l\033[H\033[2J")
	}

	var mu sync.Mutex
	pendingCalls := make(map[string]string) // sender:serial -> "Path|OrigMember"
	stats := make(map[msgKey]*statCount)
	var totalMsgsSec int
	var mixpadMsgsSec int

	ticker := time.NewTicker(*intervalFlag)
	defer ticker.Stop()

	go func() {
		for {
			select {
			case <-ctx.Done():
				return
			case t := <-ticker.C:
				if *rawFlag {
					continue
				}
				mu.Lock()
				durSec := intervalFlag.Seconds()
				if durSec <= 0 {
					durSec = 1.0
				}

				type rowItem struct {
					key    msgKey
					rate   float64
					tot    int
					detail string
				}
				var rowList []rowItem
				for k, v := range stats {
					rate := float64(v.lastSecond) / durSec
					rowList = append(rowList, rowItem{key: k, rate: rate, tot: v.total, detail: v.latestDetail})
					v.lastSecond = 0
				}
				totSec := float64(totalMsgsSec) / durSec
				mpSec := float64(mixpadMsgsSec) / durSec
				totalMsgsSec = 0
				mixpadMsgsSec = 0
				mu.Unlock()

				sort.Slice(rowList, func(i, j int) bool {
					if rowList[i].rate != rowList[j].rate {
						return rowList[i].rate > rowList[j].rate
					}
					return rowList[i].tot > rowList[j].tot
				})

				// Determine column widths
				cWidth := cols
				if cWidth < 80 {
					cWidth = 80
				}

				typeW := 12
				rateW := 8
				totW := 8

				pathW := 30
				if cWidth < 95 {
					pathW = 22
				} else if cWidth >= 130 {
					pathW = 32
				}

				// Remaining columns go to MEMBER / DETAIL
				// layout: ' ' + type(12) + "  " + path(pathW) + "  " + detail(detailW) + "  " + rate(8) + "  " + tot(8)
				// fixed overhead = 1 + 12 + 2 + pathW + 2 + 2 + 8 + 2 + 8 = pathW + 37
				detailW := cWidth - (pathW + 37)
				if detailW < 24 {
					detailW = 24
				}

				lineLen := pathW + detailW + 37
				sepLine := strings.Repeat("=", lineLen)
				subSepLine := strings.Repeat("-", lineLen)

				var sb strings.Builder
				if inPlace {
					sb.WriteString("\033[H") // Cursor home (top-left) without screen wipe
				} else {
					sb.WriteString("\n")
				}

				sb.WriteString(sepLine + "\033[K\n")
				filterInfo := "org.mixpad"
				if *dimmerFlag {
					filterInfo = "Dimmer & Coordinator"
				} else if *allFlag {
					filterInfo = "All Traffic"
				}
				if *filterFlag != "" {
					filterInfo += " [" + *filterFlag + "]"
				}

				sb.WriteString(fmt.Sprintf(" MixPad D-Bus Monitor -- %s | Total: %.1f msg/s | Filtered: %.1f msg/s | Mode: %s (%dx%d)\033[K\n",
					t.Format("15:04:05"), totSec, mpSec, filterInfo, cols, rows))
				sb.WriteString(subSepLine + "\033[K\n")
				sb.WriteString(fmt.Sprintf(" %-*s  %-*s  %-*s  %*s  %*s\033[K\n",
					typeW, "TYPE", pathW, "PATH", detailW, "MEMBER / DETAIL", rateW, "RATE/s", totW, "TOTAL"))
				sb.WriteString(subSepLine + "\033[K\n")

				count := 0
				for _, r := range rowList {
					if r.rate == 0 && r.tot == 0 {
						continue
					}
					p := r.key.path
					if len(p) > pathW {
						p = "..." + p[len(p)-(pathW-3):]
					}
					d := r.detail
					if len(d) > detailW {
						d = d[:detailW-3] + "..."
					}
					sb.WriteString(fmt.Sprintf(" %-*s  %-*s  %-*s  %*.1f  %*d\033[K\n",
						typeW, r.key.mType, pathW, p, detailW, d, rateW, r.rate, totW, r.tot))
					count++
					if count >= *topFlag {
						break
					}
				}
				if count == 0 {
					sb.WriteString("  (no D-Bus activity in this period)\033[K\n")
				}
				sb.WriteString(sepLine + "\033[K\n")
				if inPlace {
					sb.WriteString("\033[J") // Clear remaining lines to bottom of screen
				}

				os.Stdout.WriteString(sb.String())
			}
		}
	}()

	for {
		select {
		case <-ctx.Done():
			return
		case msg, ok := <-msgChan:
			if !ok {
				return
			}
			tStr := typeStr(msg.Type)

			var path, iface, member, sender, dest string
			if p, ok := msg.Headers[dbus.FieldPath].Value().(dbus.ObjectPath); ok {
				path = string(p)
			}
			if i, ok := msg.Headers[dbus.FieldInterface].Value().(string); ok {
				iface = i
			}
			if m, ok := msg.Headers[dbus.FieldMember].Value().(string); ok {
				member = m
			}
			if s, ok := msg.Headers[dbus.FieldSender].Value().(string); ok {
				sender = s
			}
			if d, ok := msg.Headers[dbus.FieldDestination].Value().(string); ok {
				dest = d
			}

			var opKey, detail string

			mu.Lock()
			totalMsgsSec++

			switch msg.Type {
			case dbus.TypeMethodCall:
				opKey, detail = parseCallOrSignal(msg, iface, member)
				// Track pending call for reply correlation
				k := fmt.Sprintf("%s:%d", sender, msg.Serial())
				pendingCalls[k] = fmt.Sprintf("%s|%s", path, cleanIface(member))

			case dbus.TypeMethodReply:
				origMember := ""
				if replySerial, ok := msg.Headers[dbus.FieldReplySerial].Value().(uint32); ok {
					k := fmt.Sprintf("%s:%d", dest, replySerial)
					if orig, ok := pendingCalls[k]; ok {
						parts := strings.SplitN(orig, "|", 2)
						path = parts[0]
						origMember = parts[1]
						delete(pendingCalls, k)
					}
				}
				opKey, detail = parseReturn(msg, origMember)

			case dbus.TypeError:
				errName := ""
				if e, ok := msg.Headers[dbus.FieldErrorName].Value().(string); ok {
					errName = cleanIface(e)
				}
				errDetail := ""
				if len(msg.Body) > 0 {
					errDetail = fmt.Sprintf("%v", msg.Body[0])
				}
				opKey = "Error:" + errName
				detail = fmt.Sprintf("Error %s: %s", errName, errDetail)

			case dbus.TypeSignal:
				opKey, detail = parseCallOrSignal(msg, iface, member)

			default:
				opKey = member
				detail = member
			}

			// Garbage collect stale pending calls if map exceeds threshold
			if len(pendingCalls) > 3000 {
				pendingCalls = make(map[string]string)
			}

			corpus := strings.ToLower(path + " " + iface + " " + member + " " + sender + " " + dest + " " + opKey + " " + detail)
			isMP := strings.Contains(corpus, "mixpad")

			match := *allFlag || isMP
			if *dimmerFlag {
				match = strings.Contains(corpus, "dimmer")
			}
			if *filterFlag != "" {
				match = strings.Contains(corpus, strings.ToLower(*filterFlag))
			}

			if match {
				mixpadMsgsSec++
				if *rawFlag {
					fmt.Printf("[%s] %-12s %s -> %s %s %s\n",
						time.Now().Format("15:04:05.000"), tStr, sender, dest, path, detail)
				} else {
					k := msgKey{mType: tStr, path: path, opKey: opKey}
					entry := stats[k]
					if entry == nil {
						entry = &statCount{}
						stats[k] = entry
					}
					entry.lastSecond++
					entry.total++
					entry.latestDetail = detail
				}
			}
			mu.Unlock()
		}
	}
}
