package kvconf

import (
	"os"
	"path/filepath"
	"testing"
)

func TestRoundTripAndNoRewrite(t *testing.T) {
	p := filepath.Join(t.TempDir(), "sub", "a.conf")
	keys := []string{"b", "a"}
	w, err := Save(p, keys, map[string]string{"a": "1", "b": "two"})
	if err != nil || !w {
		t.Fatalf("first save: %v %v", w, err)
	}
	m, err := Load(p)
	if err != nil || m["a"] != "1" || m["b"] != "two" {
		t.Fatalf("%v (err=%v)", m, err)
	}
	w, err = Save(p, keys, map[string]string{"a": "1", "b": "two"})
	if err != nil || w {
		t.Fatalf("identical content must not be rewritten: %v %v", w, err)
	}
	if _, err := os.Stat(p + ".tmp"); err == nil {
		t.Fatal("tmp file left behind")
	}
}

func TestLoadMissingAndComments(t *testing.T) {
	m, err := Load(filepath.Join(t.TempDir(), "none"))
	if err != nil || len(m) != 0 {
		t.Fatal("missing file must be empty, no error")
	}
	p := filepath.Join(t.TempDir(), "c")
	_ = os.WriteFile(p, []byte("# c\n\nx = 5 \nbad\n"), 0644)
	m, err = Load(p)
	if err != nil || m["x"] != "5" || len(m) != 1 {
		t.Fatalf("%v (err=%v)", m, err)
	}
}

func TestBackupFallbackAndSelfHealingOnCorruption(t *testing.T) {
	p := filepath.Join(t.TempDir(), "dimmer.conf")
	keys := []string{"mode", "brightness"}

	// First save: v1
	if _, err := Save(p, keys, map[string]string{"mode": "dimmer", "brightness": "40"}); err != nil {
		t.Fatal(err)
	}
	// Second save: v2 (rotates v1 into dimmer.conf.bak)
	if _, err := Save(p, keys, map[string]string{"mode": "dimmer", "brightness": "75"}); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(p + ".bak"); err != nil {
		t.Fatalf("expected .bak file after second save: %v", err)
	}

	// Simulate sudden power-outage corruption (truncated / bad CRC in primary file).
	if err := os.WriteFile(p, []byte("mode=dimmer\nbrightness=99\n# crc32=deadbeef\n"), 0644); err != nil {
		t.Fatal(err)
	}

	// Load must detect CRC mismatch, fall back to .bak (v1: brightness=40), and self-heal primary.
	m, err := Load(p)
	if err != nil {
		t.Fatalf("expected automatic recovery from .bak, got error: %v", err)
	}
	if m["mode"] != "dimmer" || m["brightness"] != "40" {
		t.Fatalf("expected .bak state (dimmer/40), got %v", m)
	}

	// Subsequent Load must succeed from the self-healed primary file even if .bak is removed.
	_ = os.Remove(p + ".bak")
	m2, err := Load(p)
	if err != nil || m2["brightness"] != "40" {
		t.Fatalf("primary file was not self-healed: %v (err=%v)", m2, err)
	}
}
