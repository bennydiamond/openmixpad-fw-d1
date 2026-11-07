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
	m, _ := Load(p)
	if m["a"] != "1" || m["b"] != "two" {
		t.Fatalf("%v", m)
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
	m, _ = Load(p)
	if m["x"] != "5" || len(m) != 1 {
		t.Fatalf("%v", m)
	}
}
