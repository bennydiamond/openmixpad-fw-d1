package btd

import (
	"encoding/base64"
	"fmt"
	"io"
	"log"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestSystemHostFiles(t *testing.T) {
	dir := t.TempDir()
	h := &SystemHost{WiFiStatePath: filepath.Join(dir, "state"), ImprovLockPath: filepath.Join(dir, "lock"),
		OwnerPath: filepath.Join(dir, "owner"), KeyPath: filepath.Join(dir, "key"),
		BondDir: filepath.Join(dir, "bonds"), Log: log.New(io.Discard, "", 0)}

	if h.WiFiMode() != "" || h.ImprovActive() {
		t.Error("no files: no mode, no Improv")
	}
	os.WriteFile(h.WiFiStatePath, []byte("page=0\nmode=sta\nconfigured=1\n"), 0o644)
	if m := h.WiFiMode(); m != "sta" {
		t.Errorf("mode %q", m)
	}

	os.WriteFile(h.ImprovLockPath, []byte(fmt.Sprintf("%d\n", os.Getpid())), 0o644)
	if !h.ImprovActive() {
		t.Error("a live lock holder")
	}
	os.WriteFile(h.ImprovLockPath, []byte("999999999\n"), 0o644)
	if h.ImprovActive() {
		t.Error("a lock holder that is gone")
	}
	os.WriteFile(h.ImprovLockPath, []byte("garbage"), 0o644)
	if !h.ImprovActive() {
		t.Error("a lock naming no process counts, to be safe")
	}

	h.SetOwner("btproxy 42")
	if b, _ := os.ReadFile(h.OwnerPath); string(b) != "btproxy 42\n" {
		t.Errorf("owner %q", b)
	}
	h.SetOwner("")
	if b, _ := os.ReadFile(h.OwnerPath); len(b) != 0 {
		t.Errorf("owner %q", b)
	}

	if err := h.EnsureKey(); err != nil {
		t.Fatal(err)
	}
	first, _ := os.ReadFile(h.KeyPath)
	if k, err := base64.StdEncoding.DecodeString(strings.TrimSpace(string(first))); err != nil || len(k) != 32 {
		t.Fatalf("key %q: %v", first, err)
	}
	if fi, _ := os.Stat(h.KeyPath); fi.Mode().Perm() != 0o600 {
		t.Errorf("key mode %v", fi.Mode())
	}
	if err := h.EnsureKey(); err != nil {
		t.Fatal(err)
	}
	if again, _ := os.ReadFile(h.KeyPath); string(again) != string(first) {
		t.Error("the key must be made once")
	}
	if fi, err := os.Stat(h.BondDir); err != nil || !fi.IsDir() {
		t.Error("bond directory not made")
	}
}

func TestWiFiChannelIsReadAtMostEveryIntervalUnlessUnknown(t *testing.T) {
	old := readWiFiChannel
	defer func() { readWiFiChannel = old }()
	reads, ch := 0, 0
	readWiFiChannel = func() int { reads++; return ch }

	h := &SystemHost{}
	h.wifiChannelCached()
	h.wifiChannelCached()
	if reads != 2 {
		t.Fatalf("an unknown channel was not read again: %d reads", reads)
	}
	ch = 6
	h.wifiChannelCached()
	if got := h.wifiChannelCached(); got != 6 || reads != 3 {
		t.Fatalf("got channel %d after %d reads, want 6 after 3", got, reads)
	}
	h.channelAt = h.channelAt.Add(-channelReadInterval)
	ch = 11
	if got := h.wifiChannelCached(); got != 11 || reads != 4 {
		t.Fatalf("not read again after the interval: channel %d, %d reads", got, reads)
	}
}
