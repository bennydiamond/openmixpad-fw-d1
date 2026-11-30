// Package systime manages system timezone (/etc/localtime), NTP synchronization,
// and manual clock updates on the MixPad D1 Linux system.
package systime

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"syscall"
	"time"
)

const (
	DefaultZoneinfoDir   = "/usr/share/zoneinfo"
	DefaultLocaltimePath = "/etc/localtime"
	DefaultTZPath        = "/etc/TZ"
	DefaultNTPConfPath   = "/tmp/ntp.conf"
	DefaultNTPServers    = "0.pool.ntp.org 1.pool.ntp.org 2.pool.ntp.org 3.pool.ntp.org"
	DefaultTimezone      = "Etc/GMT+5"
)

var (
	locMu    sync.RWMutex
	locCache = make(map[string]*time.Location)
)

// ValidateTimezoneName checks that tz is a safe relative IANA zone identifier.
func ValidateTimezoneName(tz string) error {
	tz = strings.TrimSpace(tz)
	if tz == "" {
		return errors.New("timezone must not be empty")
	}
	if strings.HasPrefix(tz, "/") || strings.Contains(tz, "..") {
		return fmt.Errorf("invalid timezone %q", tz)
	}
	parts := strings.Split(tz, "/")
	for _, p := range parts {
		if p == "" {
			return fmt.Errorf("invalid timezone %q", tz)
		}
		for i := 0; i < len(p); i++ {
			c := p[i]
			ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
				c == '_' || c == '+' || c == '-'
			if !ok {
				return fmt.Errorf("invalid character in timezone %q", tz)
			}
		}
	}
	return nil
}

// TimezoneExists checks whether zoneinfoDir/<tz> exists as a file.
func TimezoneExists(zoneinfoDir, tz string) bool {
	if zoneinfoDir == "" {
		zoneinfoDir = DefaultZoneinfoDir
	}
	if err := ValidateTimezoneName(tz); err != nil {
		return false
	}
	st, err := os.Stat(filepath.Join(zoneinfoDir, tz))
	return err == nil && !st.IsDir()
}

// DetectTimezone infers the configured IANA timezone name from localtimePath symlink.
func DetectTimezone(localtimePath, zoneinfoDir string) string {
	if localtimePath == "" {
		localtimePath = DefaultLocaltimePath
	}
	if zoneinfoDir == "" {
		zoneinfoDir = DefaultZoneinfoDir
	}
	if target, err := os.Readlink(localtimePath); err == nil {
		prefix := strings.TrimRight(zoneinfoDir, "/") + "/"
		if strings.HasPrefix(target, prefix) {
			tz := strings.TrimPrefix(target, prefix)
			tz = strings.TrimPrefix(tz, "posix/")
			if ValidateTimezoneName(tz) == nil {
				return tz
			}
		}
	}
	return DefaultTimezone
}

// ListTimezones returns sorted IANA timezone identifiers installed under zoneinfoDir.
func ListTimezones(zoneinfoDir string) []string {
	if zoneinfoDir == "" {
		zoneinfoDir = DefaultZoneinfoDir
	}
	root := filepath.Join(zoneinfoDir, "posix")
	if st, err := os.Stat(root); err != nil || !st.IsDir() {
		root = zoneinfoDir
	}
	seen := make(map[string]struct{})
	_ = filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		rel, err := filepath.Rel(root, p)
		if err != nil || rel == "." {
			return nil
		}
		name := d.Name()
		if d.IsDir() {
			if name == "posix" || name == "right" {
				return filepath.SkipDir
			}
			return nil
		}
		if strings.HasSuffix(name, ".tab") || strings.HasSuffix(name, ".list") ||
			name == "leapseconds" || name == "leap-seconds.list" || name == "tzdata.zi" ||
			name == "Factory" || name == "posixrules" {
			return nil
		}
		rel = filepath.ToSlash(rel)
		if ValidateTimezoneName(rel) == nil {
			seen[rel] = struct{}{}
		}
		return nil
	})
	out := make([]string, 0, len(seen))
	for z := range seen {
		out = append(out, z)
	}
	sort.Strings(out)
	return out
}

// LoadLocation returns a *time.Location for tz without relying on process-wide cached time.Local.
func LoadLocation(zoneinfoDir, tz string) (*time.Location, error) {
	if zoneinfoDir == "" {
		zoneinfoDir = DefaultZoneinfoDir
	}
	tz = strings.TrimSpace(tz)
	if tz == "" {
		tz = DefaultTimezone
	}
	if err := ValidateTimezoneName(tz); err != nil {
		return nil, err
	}
	cacheKey := zoneinfoDir + "::" + tz
	locMu.RLock()
	if loc, ok := locCache[cacheKey]; ok {
		locMu.RUnlock()
		return loc, nil
	}
	locMu.RUnlock()

	if data, err := os.ReadFile(filepath.Join(zoneinfoDir, tz)); err == nil && len(data) > 0 {
		if loc, err := time.LoadLocationFromTZData(tz, data); err == nil {
			locMu.Lock()
			locCache[cacheKey] = loc
			locMu.Unlock()
			return loc, nil
		}
	}
	if loc, err := time.LoadLocation(tz); err == nil {
		locMu.Lock()
		locCache[cacheKey] = loc
		locMu.Unlock()
		return loc, nil
	} else {
		return nil, err
	}
}

// CurrentTime returns the current wall clock time formatted in the given timezone.
func CurrentTime(zoneinfoDir, tz string) time.Time {
	loc, err := LoadLocation(zoneinfoDir, tz)
	if err != nil || loc == nil {
		return time.Now()
	}
	return time.Now().In(loc)
}

// ApplyTimezone updates localtimePath -> zoneinfoDir/<tz>, remounting /overlay rw briefly if needed.
func ApplyTimezone(localtimePath, zoneinfoDir, tz string) error {
	if localtimePath == "" {
		localtimePath = DefaultLocaltimePath
	}
	if zoneinfoDir == "" {
		zoneinfoDir = DefaultZoneinfoDir
	}
	tz = strings.TrimSpace(tz)
	if err := ValidateTimezoneName(tz); err != nil {
		return err
	}
	target := filepath.Join(zoneinfoDir, tz)
	st, err := os.Stat(target)
	if err != nil || st.IsDir() {
		return fmt.Errorf("timezone data not found for %q (%s)", tz, target)
	}
	if cur, err := os.Readlink(localtimePath); err == nil && cur == target {
		return nil
	}

	replaceLink := func() error {
		tmp := localtimePath + ".tmp"
		_ = os.Remove(tmp)
		if err := os.Symlink(target, tmp); err != nil {
			return err
		}
		if err := os.Rename(tmp, localtimePath); err != nil {
			_ = os.Remove(tmp)
			return err
		}
		return nil
	}

	err = replaceLink()
	if err != nil && errors.Is(err, syscall.EROFS) {
		if rmErr := exec.Command("mount", "-o", "rw,remount", "/overlay").Run(); rmErr == nil {
			err = replaceLink()
			syscall.Sync()
			_ = exec.Command("mount", "-o", "ro,remount", "/overlay").Run()
		}
	}
	return err
}

// ParseNTPServers splits whitespace- or comma-separated NTP servers.
func ParseNTPServers(raw string) []string {
	fields := strings.FieldsFunc(raw, func(r rune) bool {
		return r == ',' || r == ' ' || r == '\t' || r == '\n' || r == '\r'
	})
	var out []string
	seen := make(map[string]struct{}, len(fields))
	for _, f := range fields {
		f = strings.TrimSpace(f)
		if f == "" {
			continue
		}
		if _, ok := seen[f]; ok {
			continue
		}
		seen[f] = struct{}{}
		out = append(out, f)
	}
	return out
}

// ValidateNTPServers checks that each server token is a safe hostname or IP literal.
func ValidateNTPServers(raw string) error {
	for _, s := range ParseNTPServers(raw) {
		if len(s) > 253 {
			return fmt.Errorf("ntp server %q too long", s)
		}
		for i := 0; i < len(s); i++ {
			c := s[i]
			ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
				c == '.' || c == '-' || c == ':'
			if !ok {
				return fmt.Errorf("invalid ntp server %q", s)
			}
		}
	}
	return nil
}

// BuildNTPConf builds an ntpd configuration file for the requested servers.
func BuildNTPConf(servers []string) string {
	if len(servers) == 0 {
		servers = ParseNTPServers(DefaultNTPServers)
	}
	var b strings.Builder
	for _, s := range servers {
		fmt.Fprintf(&b, "server %s iburst\n", s)
	}
	b.WriteString("\nrestrict default nomodify nopeer noquery limited kod\n")
	b.WriteString("restrict 127.0.0.1\n")
	b.WriteString("restrict [::1]\n")
	return b.String()
}

// IsNTPRunning reports whether an ntpd process is currently active.
func IsNTPRunning() bool {
	return exec.Command("pidof", "ntpd").Run() == nil
}

// ApplyNTP reconciles the running ntpd daemon against enabled and rawServers.
func ApplyNTP(enabled bool, rawServers string) error {
	if !enabled {
		if IsNTPRunning() {
			_ = exec.Command("killall", "ntpd").Run()
		}
		return nil
	}

	servers := ParseNTPServers(rawServers)
	conf := BuildNTPConf(servers)
	prev, prevErr := os.ReadFile(DefaultNTPConfPath)
	running := IsNTPRunning()

	// On first boot S49ntp started ntpd with /etc/ntp.conf. If servers match
	// default /etc/ntp.conf and ntpd is already running, avoid churning it.
	if running && prevErr != nil && strings.Join(servers, " ") == DefaultNTPServers {
		_ = os.WriteFile(DefaultNTPConfPath, []byte(conf), 0644)
		return nil
	}
	if running && prevErr == nil && string(prev) == conf {
		return nil
	}

	if err := os.WriteFile(DefaultNTPConfPath, []byte(conf), 0644); err != nil {
		return err
	}
	if running {
		_ = exec.Command("killall", "ntpd").Run()
		time.Sleep(150 * time.Millisecond)
	}
	return exec.Command("/usr/sbin/ntpd", "-g", "-c", DefaultNTPConfPath).Run()
}

// SyncNTPNow performs a one-shot NTP step/sync and persists the time to the RTC.
//
// The RTC holds UTC (`hwclock -u`): the kernel reads it as UTC at boot, and BusyBox's hwclock would
// otherwise write local time (there is no /etc/adjtime), leaving every boot hours off until NTP.
func SyncNTPNow(rawServers string) error {
	servers := ParseNTPServers(rawServers)
	conf := BuildNTPConf(servers)
	if err := os.WriteFile(DefaultNTPConfPath, []byte(conf), 0644); err != nil {
		return err
	}
	wasRunning := IsNTPRunning()
	if wasRunning {
		_ = exec.Command("killall", "ntpd").Run()
		time.Sleep(150 * time.Millisecond)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	err := exec.CommandContext(ctx, "/usr/sbin/ntpd", "-q", "-g", "-c", DefaultNTPConfPath).Run()
	if err == nil {
		_ = exec.Command("/sbin/hwclock", "-w", "-u").Run()
	}
	if wasRunning {
		_ = exec.Command("/usr/sbin/ntpd", "-g", "-c", DefaultNTPConfPath).Run()
	}
	return err
}

// SetManualTime sets the system wall clock to t and writes it to the hardware RTC.
func SetManualTime(t time.Time) error {
	tv := syscall.Timeval{
		Sec:  t.Unix(),
		Usec: int64(t.Nanosecond() / 1000),
	}
	if err := syscall.Settimeofday(&tv); err != nil {
		if cmdErr := exec.Command("date", "-u", "-s", t.UTC().Format("2006-01-02 15:04:05")).Run(); cmdErr != nil {
			return fmt.Errorf("settimeofday: %v (date fallback: %v)", err, cmdErr)
		}
	}
	_ = exec.Command("/sbin/hwclock", "-w", "-u").Run()
	return nil
}
