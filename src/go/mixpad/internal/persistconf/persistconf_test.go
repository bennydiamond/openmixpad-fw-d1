package persistconf

import (
	"os"
	"path/filepath"
	"syscall"
	"testing"
	"time"
)

func TestRoundTripAndBackupRecovery(t *testing.T) {
	path := filepath.Join(t.TempDir(), "dimmer.json")
	keys := []string{"mode", "brightness"}
	values := map[string]string{"mode": "dimmer", "brightness": "40"}
	if written, err := Save(path, "mixpad_configd", "dimmer", keys, values); err != nil || !written {
		t.Fatalf("initial save: written=%v err=%v", written, err)
	}
	loaded, err := Load(path, "mixpad_configd", "dimmer")
	if err != nil || loaded["mode"] != "dimmer" || loaded["brightness"] != "40" {
		t.Fatalf("load returned %v, err=%v", loaded, err)
	}

	values["brightness"] = "75"
	if written, err := Save(path, "mixpad_configd", "dimmer", keys, values); err != nil || !written {
		t.Fatalf("updated save: written=%v err=%v", written, err)
	}
	if err := os.WriteFile(path, []byte("{"), 0644); err != nil {
		t.Fatal(err)
	}
	loaded, err = Load(path, "mixpad_configd", "dimmer")
	if err != nil || loaded["brightness"] != "40" {
		t.Fatalf("backup recovery returned %v, err=%v", loaded, err)
	}
}

func TestLoadRejectsWrongMetadata(t *testing.T) {
	path := filepath.Join(t.TempDir(), "settings.json")
	if _, err := Save(path, "mixpad_configd", "network", []string{"dhcp"}, map[string]string{"dhcp": "true"}); err != nil {
		t.Fatal(err)
	}
	if _, err := Load(path, "other_owner", "network"); err == nil {
		t.Fatal("expected owner mismatch to be rejected")
	}
}

func TestConfigLockTimesOutAndReleasesOnClose(t *testing.T) {
	path := filepath.Join(t.TempDir(), "settings.json")
	lockPath := path + ".lock"
	lock, err := os.OpenFile(lockPath, os.O_CREATE|os.O_RDWR, 0644)
	if err != nil {
		t.Fatal(err)
	}
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX); err != nil {
		t.Fatal(err)
	}

	start := time.Now()
	if _, err := Load(path, "mixpad_configd", "network"); err == nil {
		t.Fatal("expected read to fail while another process holds the lock")
	}
	if elapsed := time.Since(start); elapsed < LockTimeout || elapsed > LockTimeout+250*time.Millisecond {
		t.Fatalf("lock timeout elapsed %s, expected approximately %s", elapsed, LockTimeout)
	}

	if err := lock.Close(); err != nil {
		t.Fatal(err)
	}
	if _, err := Save(path, "mixpad_configd", "network", []string{"dhcp"}, map[string]string{"dhcp": "true"}); err != nil {
		t.Fatalf("lock was not released when descriptor closed: %v", err)
	}
}
