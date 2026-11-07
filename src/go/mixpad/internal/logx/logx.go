// Package logx provides a tiny logger that writes to syslog when available
// (so daemon logs survive without extra redirection) and to stderr otherwise.
package logx

import (
	"fmt"
	"log"
	"log/syslog"
	"os"
)

// New returns a *log.Logger tagged with the daemon name.
func New(tag string, toStderr bool) *log.Logger {
	if !toStderr {
		if w, err := syslog.New(syslog.LOG_DAEMON|syslog.LOG_INFO, tag); err == nil {
			return log.New(w, "", 0)
		}
	}
	return log.New(os.Stderr, fmt.Sprintf("%s: ", tag), log.LstdFlags)
}
