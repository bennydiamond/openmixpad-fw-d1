package systime

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func TestValidateTimezoneName(t *testing.T) {
	valid := []string{"UTC", "Etc/GMT+5", "America/New_York", "America/Toronto", "Europe/Paris", "Asia/Tokyo"}
	for _, tz := range valid {
		if err := ValidateTimezoneName(tz); err != nil {
			t.Errorf("expected %q valid, got %v", tz, err)
		}
	}
	bad := []string{"", "/etc/passwd", "../UTC", "America//New_York", "America/New York", "UTC;rm"}
	for _, tz := range bad {
		if err := ValidateTimezoneName(tz); err == nil {
			t.Errorf("expected %q invalid", tz)
		}
	}
}

func TestListDetectApplyTimezone(t *testing.T) {
	tmp := t.TempDir()
	zi := filepath.Join(tmp, "zoneinfo")
	posixAmerica := filepath.Join(zi, "posix", "America")
	if err := os.MkdirAll(posixAmerica, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(zi, "America"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(zi, "posix", "Etc"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(zi, "Etc"), 0755); err != nil {
		t.Fatal(err)
	}
	// Copy host UTC or New_York zoneinfo if present, else dummy tzfile
	sample, err := os.ReadFile("/usr/share/zoneinfo/America/New_York")
	if err != nil {
		sample = []byte("TZif2dummy")
	}
	for _, rel := range []string{"America/New_York", "posix/America/New_York", "Etc/GMT+5", "posix/Etc/GMT+5"} {
		if err := os.WriteFile(filepath.Join(zi, rel), sample, 0644); err != nil {
			t.Fatal(err)
		}
	}
	_ = os.WriteFile(filepath.Join(zi, "zone.tab"), []byte("# tab"), 0644)

	zones := ListTimezones(zi)
	if !slices.Contains(zones, "America/New_York") || !slices.Contains(zones, "Etc/GMT+5") {
		t.Fatalf("expected America/New_York and Etc/GMT+5 in %v", zones)
	}
	if slices.Contains(zones, "zone.tab") {
		t.Fatalf("unexpected zone.tab in %v", zones)
	}

	lt := filepath.Join(tmp, "localtime")
	if err := ApplyTimezone(lt, zi, "America/New_York"); err != nil {
		t.Fatal(err)
	}
	if got := DetectTimezone(lt, zi); got != "America/New_York" {
		t.Fatalf("DetectTimezone = %q want America/New_York", got)
	}

	loc, err := LoadLocation(zi, "America/New_York")
	if err != nil || loc == nil {
		t.Fatalf("LoadLocation failed: %v", err)
	}
}

func TestParseValidateAndBuildNTP(t *testing.T) {
	if err := ValidateNTPServers("0.pool.ntp.org, 192.168.1.1 time.cloudflare.com"); err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if err := ValidateNTPServers("bad;cmd"); err == nil {
		t.Fatal("expected shell metacharacter rejection")
	}
	conf := BuildNTPConf(ParseNTPServers("time.google.com, time.cloudflare.com time.google.com"))
	if strings.Count(conf, "server ") != 2 {
		t.Fatalf("expected deduplicated 2 servers in conf:\n%s", conf)
	}
	if !strings.Contains(conf, "server time.google.com iburst") {
		t.Fatalf("missing google server in conf:\n%s", conf)
	}
}

