// Package logx provides a syslog-aware logger for MixPad daemons with
// RFC3164/RFC5424 severity classification, daemon facility tagging, and
// configurable max-severity filtering for rsyslog / Alloy / Loki / Grafana.
package logx

import (
	"fmt"
	"log"
	"log/syslog"
	"os"
	"strings"
	"sync/atomic"
	"time"
)

// Syslog severity levels (RFC 5424 / POSIX syslog.h).
const (
	SevEmerg   = 0
	SevAlert   = 1
	SevCrit    = 2
	SevErr     = 3
	SevWarning = 4
	SevNotice  = 5
	SevInfo    = 6
	SevDebug   = 7
)

var maxSeverity atomic.Int32

func init() {
	maxSeverity.Store(SevInfo) // default: drop debug/verbose unless configured
}

// ParseSeverity converts a severity name ("emerg", "alert", "crit", "err",
// "warning", "notice", "info", "debug", "verbose") into its numeric syslog priority (0..7).
func ParseSeverity(s string) (int, bool) {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "emerg", "panic":
		return SevEmerg, true
	case "alert":
		return SevAlert, true
	case "crit", "critical", "fatal":
		return SevCrit, true
	case "err", "error":
		return SevErr, true
	case "warn", "warning":
		return SevWarning, true
	case "notice":
		return SevNotice, true
	case "info":
		return SevInfo, true
	case "debug", "verbose":
		return SevDebug, true
	default:
		return SevInfo, false
	}
}

// SeverityName returns the canonical syslog name for a numeric severity.
func SeverityName(sev int) string {
	switch sev {
	case SevEmerg:
		return "emerg"
	case SevAlert:
		return "alert"
	case SevCrit:
		return "crit"
	case SevErr:
		return "err"
	case SevWarning:
		return "warning"
	case SevNotice:
		return "notice"
	case SevInfo:
		return "info"
	default:
		return "debug"
	}
}

// BusyBoxLogLevel converts a numeric syslog severity (0..7) into the BusyBox
// `syslogd -l N` argument (1..8, where messages more urgent than N are logged).
func BusyBoxLogLevel(sev int) int {
	if sev < SevEmerg {
		return 1
	}
	if sev > SevDebug {
		return 8
	}
	return sev + 1
}

// SetMaxSeverity updates the process-wide maximum severity threshold (0..7).
// Messages with numeric severity > max (e.g. debug=7 when max=info=6) are dropped.
func SetMaxSeverity(level string) bool {
	if sev, ok := ParseSeverity(level); ok {
		maxSeverity.Store(int32(sev))
		return true
	}
	return false
}

// MaxSeverity returns the current numeric severity threshold (0..7).
func MaxSeverity() int {
	return int(maxSeverity.Load())
}

// Classify inspects a log line and returns its syslog severity (0..7) and
// cleaned message text.
func Classify(raw string) (int, string) {
	msg := strings.TrimSpace(raw)
	lower := strings.ToLower(msg)

	// Explicit bracketed or colon tags take precedence.
	switch {
	case strings.HasPrefix(lower, "[emerg]"), strings.HasPrefix(lower, "emerg:"):
		return SevEmerg, trimTag(msg)
	case strings.HasPrefix(lower, "[alert]"), strings.HasPrefix(lower, "alert:"):
		return SevAlert, trimTag(msg)
	case strings.HasPrefix(lower, "[crit]"), strings.HasPrefix(lower, "crit:"), strings.HasPrefix(lower, "fatal:"):
		return SevCrit, trimTag(msg)
	case strings.HasPrefix(lower, "[err]"), strings.HasPrefix(lower, "[error]"), strings.HasPrefix(lower, "error:"):
		return SevErr, trimTag(msg)
	case strings.HasPrefix(lower, "[warn]"), strings.HasPrefix(lower, "[warning]"), strings.HasPrefix(lower, "warning:"), strings.HasPrefix(lower, "warn:"):
		return SevWarning, trimTag(msg)
	case strings.HasPrefix(lower, "[notice]"), strings.HasPrefix(lower, "notice:"):
		return SevNotice, trimTag(msg)
	case strings.HasPrefix(lower, "[debug]"), strings.HasPrefix(lower, "debug:"), strings.HasPrefix(lower, "[verbose]"), strings.HasPrefix(lower, "verbose:"):
		return SevDebug, trimTag(msg)
	case strings.HasPrefix(lower, "[info]"), strings.HasPrefix(lower, "info:"):
		return SevInfo, trimTag(msg)
	}

	// Semantic classification for existing daemon log messages.
	switch {
	case strings.Contains(lower, "hardware alarm:"),
		strings.Contains(lower, "comm lost"),
		strings.Contains(lower, "emergency shutdown"),
		strings.Contains(lower, "failed"),
		strings.Contains(lower, "hardware error:"):
		return SevErr, msg
	case strings.Contains(lower, "recovering"),
		strings.Contains(lower, "not answering"),
		strings.Contains(lower, "missing"),
		strings.Contains(lower, "retry in"),
		strings.Contains(lower, "connection lost"):
		return SevWarning, msg
	case strings.HasPrefix(lower, "adopted "),
		strings.HasPrefix(lower, "on system bus as "),
		strings.HasPrefix(lower, "on session bus as "),
		strings.HasPrefix(lower, "saved "):
		return SevNotice, msg
	default:
		return SevInfo, msg
	}
}

func trimTag(s string) string {
	if strings.HasPrefix(s, "[") {
		if idx := strings.IndexByte(s, ']'); idx > 0 {
			return strings.TrimSpace(s[idx+1:])
		}
	}
	if idx := strings.IndexByte(s, ':'); idx > 0 {
		return strings.TrimSpace(s[idx+1:])
	}
	return s
}

type writer struct {
	tag      string
	toStderr bool
	sys      *syslog.Writer
}

func (w *writer) Write(p []byte) (int, error) {
	sev, msg := Classify(string(p))
	if sev > int(maxSeverity.Load()) {
		return len(p), nil
	}
	if w.sys != nil {
		switch sev {
		case SevEmerg:
			_ = w.sys.Emerg(msg)
		case SevAlert:
			_ = w.sys.Alert(msg)
		case SevCrit:
			_ = w.sys.Crit(msg)
		case SevErr:
			_ = w.sys.Err(msg)
		case SevWarning:
			_ = w.sys.Warning(msg)
		case SevNotice:
			_ = w.sys.Notice(msg)
		case SevDebug:
			_ = w.sys.Debug(msg)
		default:
			_ = w.sys.Info(msg)
		}
	}
	if w.toStderr || w.sys == nil {
		ts := time.Now().Format("2006/01/02 15:04:05")
		fmt.Fprintf(os.Stderr, "%s: %s [%s] %s\n", w.tag, ts, SeverityName(sev), msg)
	}
	return len(p), nil
}

// New returns a *log.Logger tagged with the daemon name (facility LOG_DAEMON).
// Even when toStderr is true, logs are also sent to syslog (/dev/log) if available
// so rsyslog / Loki always receives properly tagged and severity-graded events.
func New(tag string, toStderr bool) *log.Logger {
	sysW, _ := syslog.New(syslog.LOG_DAEMON|syslog.LOG_INFO, tag)
	return log.New(&writer{
		tag:      tag,
		toStderr: toStderr,
		sys:      sysW,
	}, "", 0)
}
