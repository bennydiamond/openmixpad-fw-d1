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

	"github.com/godbus/dbus/v5"
)

type msgKey struct {
	mType  string
	path   string
	detail string
}

type statCount struct {
	lastSecond int
	total      int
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

func shortenDetail(d string) string {
	d = strings.TrimPrefix(d, "org.freedesktop.DBus.")
	d = strings.TrimPrefix(d, "org.mixpad.")
	return d
}

func main() {
	allFlag := flag.Bool("all", false, "Monitor all system D-Bus traffic, not just org.mixpad")
	dimmerFlag := flag.Bool("dimmer", false, "Filter strictly to Dimmer & DimmerCoordinator messages")
	filterFlag := flag.String("filter", "", "Custom substring filter for path/interface/member")
	intervalFlag := flag.Duration("interval", 1*time.Second, "Stats aggregation and print interval (e.g. 1s, 500ms)")
	rawFlag := flag.Bool("raw", false, "Stream raw message lines as they arrive instead of periodic table")
	busFlag := flag.String("bus", "system", "D-Bus bus to monitor: system or session")
	topFlag := flag.Int("top", 25, "Maximum number of stats lines to display per period")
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

	// Become a D-Bus monitor. Empty rules matches everything on the bus.
	rules := []string{
		"type='signal'",
		"type='method_call'",
		"type='method_return'",
		"type='error'",
	}
	call := conn.BusObject().Call("org.freedesktop.DBus.Monitoring.BecomeMonitor", 0, rules, uint32(0))
	if call.Err != nil {
		fmt.Fprintf(os.Stderr, "Warning: BecomeMonitor failed (%v); falling back to match rules\n", call.Err)
		for _, r := range rules {
			_ = conn.BusObject().Call("org.freedesktop.DBus.AddMatch", 0, r)
		}
	}

	msgChan := make(chan *dbus.Message, 1000)
	conn.Eavesdrop(msgChan)

	ctx, cancel := context.WithCancel(context.Background())
	sigChan := make(chan os.Signal, 1)
	signal.Notify(sigChan, os.Interrupt, syscall.SIGTERM)
	go func() {
		<-sigChan
		cancel()
	}()

	var mu sync.Mutex
	pendingCalls := make(map[string]string) // sender:serial -> "Path Interface.Member"
	stats := make(map[msgKey]*statCount)
	var totalMsgsSec int
	var mixpadMsgsSec int

	fmt.Printf("Monitoring D-Bus (%s bus, interval %v)... Press Ctrl+C to stop.\n", *busFlag, *intervalFlag)
	if *dimmerFlag {
		fmt.Println("Filtering: Dimmer & Coordinator traffic only")
	} else if !*allFlag {
		fmt.Println("Filtering: org.mixpad related traffic only (use --all to show everything)")
	}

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

				type row struct {
					key  msgKey
					rate float64
					tot  int
				}
				var rows []row
				for k, v := range stats {
					rate := float64(v.lastSecond) / durSec
					rows = append(rows, row{key: k, rate: rate, tot: v.total})
					v.lastSecond = 0
				}
				totSec := float64(totalMsgsSec) / durSec
				mpSec := float64(mixpadMsgsSec) / durSec
				totalMsgsSec = 0
				mixpadMsgsSec = 0
				mu.Unlock()

				sort.Slice(rows, func(i, j int) bool {
					if rows[i].rate != rows[j].rate {
						return rows[i].rate > rows[j].rate
					}
					return rows[i].tot > rows[j].tot
				})

				fmt.Printf("\n%s\n", strings.Repeat("=", 92))
				fmt.Printf(" MixPad D-Bus Monitor -- %s | Total: %.1f msg/s | Target: %.1f msg/s\n",
					t.Format("15:04:05"), totSec, mpSec)
				fmt.Printf("%s\n", strings.Repeat("-", 92))
				fmt.Printf(" %-12s  %-30s  %-32s  %7s  %7s\n",
					"TYPE", "PATH", "MEMBER / DETAIL", "RATE/s", "TOTAL")
				fmt.Printf("%s\n", strings.Repeat("-", 92))

				count := 0
				for _, r := range rows {
					if r.rate == 0 && r.tot == 0 {
						continue
					}
					p := r.key.path
					if len(p) > 30 {
						p = "..." + p[len(p)-27:]
					}
					d := shortenDetail(r.key.detail)
					if len(d) > 32 {
						d = d[:29] + "..."
					}
					fmt.Printf(" %-12s  %-30s  %-32s  %7.1f  %7d\n",
						r.key.mType, p, d, r.rate, r.tot)
					count++
					if count >= *topFlag {
						break
					}
				}
				if count == 0 {
					fmt.Println("  (no D-Bus activity in this period)")
				}
				fmt.Printf("%s\n", strings.Repeat("=", 92))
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

			detail := member
			if iface != "" {
				detail = iface + "." + member
			}

			mu.Lock()
			totalMsgsSec++

			// Correlate MethodReturns back to original MethodCall
			if msg.Type == dbus.TypeMethodCall {
				key := fmt.Sprintf("%s:%d", sender, msg.Serial())
				pendingCalls[key] = fmt.Sprintf("%s|%s", path, detail)
			} else if msg.Type == dbus.TypeMethodReply {
				if replySerial, ok := msg.Headers[dbus.FieldReplySerial].Value().(uint32); ok {
					key := fmt.Sprintf("%s:%d", dest, replySerial)
					if orig, ok := pendingCalls[key]; ok {
						parts := strings.SplitN(orig, "|", 2)
						path = parts[0]
						detail = "(return) " + parts[1]
						delete(pendingCalls, key)
					}
				}
			}

			// Clean up old pending calls if table grows too large
			if len(pendingCalls) > 2000 {
				pendingCalls = make(map[string]string)
			}

			corpus := strings.ToLower(path + " " + iface + " " + member + " " + sender + " " + dest + " " + detail)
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
						time.Now().Format("15:04:05.000"), tStr, sender, dest, path, shortenDetail(detail))
				} else {
					k := msgKey{mType: tStr, path: path, detail: detail}
					entry := stats[k]
					if entry == nil {
						entry = &statCount{}
						stats[k] = entry
					}
					entry.lastSecond++
					entry.total++
				}
			}
			mu.Unlock()
		}
	}
}
