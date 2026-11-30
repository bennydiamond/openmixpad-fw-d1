package webd

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// A stub mixpad_updater for backups: it records its arguments, lists items, writes a fake archive for
// --create, refuses an upload whose content is "bad", and exits with 3 when the file "fail" exists.
func backupTestServer(t *testing.T) (s *Server, dev *mockDevice, root string, calls func() string, clock *time.Time) {
	t.Helper()
	dir := t.TempDir()
	root = filepath.Join(dir, "root")
	if err := os.MkdirAll(filepath.Join(root, "tmp"), 0o755); err != nil {
		t.Fatal(err)
	}
	args := filepath.Join(dir, "args")
	fail := filepath.Join(dir, "fail")
	script := `#!/bin/sh
echo "$*" >> '` + args + `'
[ -f '` + fail + `' ] && { echo "error=the stub failed"; exit 3; }
out=""; prev=""
for a in "$@"; do [ "$prev" = "--out" ] && out="$a"; prev="$a"; done
case "$1 $2" in
"backup --list") echo '{"items":[{"id":"ui","files":1,"size":4354},{"id":"bluetooth","files":0,"size":0}]}' ;;
"backup --create") printf 'archive' > "$out"; echo '{"file":"'"$out"'","name":"mixpad-backup-Salle-20261130-1812.tar.gz","size":7,"files":3}' ;;
"restore --inspect") if [ "$(cat "$3")" = bad ]; then echo "error=not a MixPad backup (backup.json must come first)"; exit 1; fi
	echo '{"format":1,"device_name":"Salle","same_device":true,"items":[{"id":"ui","known":true,"files":1,"size":10}]}' ;;
esac
exit 0
`
	bin := filepath.Join(dir, "mixpad_updater")
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	now := time.Date(2026, 11, 30, 18, 0, 0, 0, time.UTC)
	clock = &now
	dev = newMockDevice()
	s = newTestServer(t, Options{Device: dev, UpdateRoot: root, UpdaterBinary: bin, Now: func() time.Time { return *clock }})
	t.Cleanup(func() { s.Close() })
	calls = func() string {
		b, _ := os.ReadFile(args)
		return string(b)
	}
	t.Cleanup(func() { _ = os.Remove(fail) })
	return s, dev, root, calls, clock
}

func failUpdater(t *testing.T, s *Server) {
	t.Helper()
	dir := filepath.Dir(s.o.UpdaterBinary)
	if err := os.WriteFile(filepath.Join(dir, "fail"), nil, 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestBackupItemsComeFromTheSuite(t *testing.T) {
	s, _, _, calls, _ := backupTestServer(t)
	rr := serve(s, http.MethodGet, "/api/backup/items", "", "")
	if rr.Code != http.StatusOK || !strings.Contains(rr.Body.String(), `{"id":"ui","files":1`) {
		t.Fatalf("items: %d %s", rr.Code, rr.Body.String())
	}
	if !strings.Contains(calls(), "backup --list --json --root") {
		t.Fatalf("updater called with %q", calls())
	}
}

func TestBackupIsMadeThenDownloadedOnce(t *testing.T) {
	s, dev, root, calls, _ := backupTestServer(t)
	rr := serve(s, http.MethodPost, "/api/backup", "application/json", `{"items":["ui","wifi"]}`)
	if rr.Code != http.StatusOK {
		t.Fatalf("backup: %d %s", rr.Code, rr.Body.String())
	}
	if dev.committed != 1 {
		t.Fatalf("the settings were not written out before the backup (%d)", dev.committed)
	}
	file := filepath.Join(root, "tmp", "mixpad-backup", "backup.tar.gz")
	if !strings.Contains(calls(), "backup --create --items ui,wifi --out "+file+" --root "+root) {
		t.Fatalf("updater called with %q", calls())
	}
	var made struct {
		Name, Download string
		Size           int64
	}
	if err := json.Unmarshal(rr.Body.Bytes(), &made); err != nil || made.Download != "/api/backup/mixpad-backup-Salle-20261130-1812.tar.gz" {
		t.Fatalf("answer %s", rr.Body.String())
	}

	rr = serve(s, http.MethodGet, made.Download, "", "")
	if rr.Code != http.StatusOK || rr.Body.String() != "archive" {
		t.Fatalf("download: %d %q", rr.Code, rr.Body.String())
	}
	if cd := rr.Header().Get("Content-Disposition"); cd != "attachment; filename=mixpad-backup-Salle-20261130-1812.tar.gz" {
		t.Fatalf("Content-Disposition %q", cd)
	}
	if _, err := os.Stat(file); !os.IsNotExist(err) {
		t.Fatal("the archive stayed in /tmp after its download")
	}
	if rr := serve(s, http.MethodGet, made.Download, "", ""); rr.Code != http.StatusNotFound {
		t.Fatalf("second download: %d, want 404", rr.Code)
	}
}

func TestBackupNobodyDownloadsIsDropped(t *testing.T) {
	s, _, root, _, clock := backupTestServer(t)
	serve(s, http.MethodPost, "/api/backup", "application/json", `{"items":["ui"]}`)
	*clock = clock.Add(11 * time.Minute)
	if rr := serve(s, http.MethodGet, "/api/backup/mixpad-backup-Salle-20261130-1812.tar.gz", "", ""); rr.Code != http.StatusNotFound {
		t.Fatalf("after 11 minutes: %d, want 404", rr.Code)
	}
	if _, err := os.Stat(filepath.Join(root, "tmp", "mixpad-backup", "backup.tar.gz")); !os.IsNotExist(err) {
		t.Fatal("a stale backup stayed in /tmp")
	}
	if rr := serve(s, http.MethodGet, "/api/backup/mixpad-backup-Other.tar.gz", "", ""); rr.Code != http.StatusNotFound {
		t.Fatalf("unknown name: %d, want 404", rr.Code)
	}
}

func TestBackupRefusals(t *testing.T) {
	s, dev, _, calls, _ := backupTestServer(t)
	for _, c := range []struct {
		ct, body string
		want     int
	}{
		{"text/plain", `{"items":["ui"]}`, http.StatusUnsupportedMediaType},
		{"application/json", `{"items":[]}`, http.StatusBadRequest},
		{"application/json", `{"items":["../x"]}`, http.StatusBadRequest},
		{"application/json", `nope`, http.StatusBadRequest},
	} {
		if rr := serve(s, http.MethodPost, "/api/backup", c.ct, c.body); rr.Code != c.want {
			t.Fatalf("%s %s: %d, want %d", c.ct, c.body, rr.Code, c.want)
		}
	}
	if calls() != "" || dev.committed != 0 {
		t.Fatalf("a refused request reached the updater: %q", calls())
	}
	failUpdater(t, s)
	rr := serve(s, http.MethodPost, "/api/backup", "application/json", `{"items":["ui"]}`)
	if rr.Code != http.StatusBadRequest || !strings.Contains(rr.Body.String(), "the stub failed") {
		t.Fatalf("updater failure: %d %s", rr.Code, rr.Body.String())
	}
}

func TestRestoreInspectsTheUpload(t *testing.T) {
	s, _, root, _, _ := backupTestServer(t)
	rr := serve(s, http.MethodPost, "/api/restore/inspect", "application/gzip", "an archive")
	if rr.Code != http.StatusOK || !strings.Contains(rr.Body.String(), `"same_device":true`) {
		t.Fatalf("inspect: %d %s", rr.Code, rr.Body.String())
	}
	upload := filepath.Join(root, "tmp", "mixpad-restore", "upload.tar.gz")
	if b, _ := os.ReadFile(upload); string(b) != "an archive" {
		t.Fatal("the upload is not kept for the restore")
	}
	rr = serve(s, http.MethodPost, "/api/restore/inspect", "application/gzip", "bad")
	if rr.Code != http.StatusBadRequest || !strings.Contains(rr.Body.String(), "backup.json must come first") {
		t.Fatalf("bad archive: %d %s", rr.Code, rr.Body.String())
	}
	if _, err := os.Stat(upload); !os.IsNotExist(err) {
		t.Fatal("a refused upload stayed in /tmp")
	}
	if rr := serve(s, http.MethodPost, "/api/restore/inspect", "application/gzip", ""); rr.Code != http.StatusBadRequest {
		t.Fatalf("empty upload: %d, want 400", rr.Code)
	}
}

func TestRestoreStagesThenRestarts(t *testing.T) {
	s, dev, root, calls, _ := backupTestServer(t)
	if rr := serve(s, http.MethodPost, "/api/restore", "application/json", `{"items":["ui"]}`); rr.Code != http.StatusConflict {
		t.Fatalf("without an upload: %d, want 409", rr.Code)
	}
	serve(s, http.MethodPost, "/api/restore/inspect", "application/gzip", "an archive")
	if rr := serve(s, http.MethodPost, "/api/restore", "text/plain", `{"items":["ui"]}`); rr.Code != http.StatusUnsupportedMediaType {
		t.Fatalf("not JSON: %d, want 415", rr.Code)
	}
	if dev.rebootCalled {
		t.Fatal("restarted on a refused request")
	}
	rr := serve(s, http.MethodPost, "/api/restore", "application/json", `{"items":["ui","light"],"reset_first":true}`)
	if rr.Code != http.StatusAccepted {
		t.Fatalf("restore: %d %s", rr.Code, rr.Body.String())
	}
	upload := filepath.Join(root, "tmp", "mixpad-restore", "upload.tar.gz")
	if !strings.Contains(calls(), "restore --request --archive "+upload+" --items ui,light --source web --reset-first --root") {
		t.Fatalf("updater called with %q", calls())
	}
	if !dev.rebootCalled {
		t.Fatal("the device did not restart")
	}
	if _, err := os.Stat(upload); !os.IsNotExist(err) {
		t.Fatal("the upload stayed in /tmp once staged")
	}
}

func TestRestoreRefusals(t *testing.T) {
	s, dev, _, _, _ := backupTestServer(t)
	serve(s, http.MethodPost, "/api/restore/inspect", "application/gzip", "an archive")
	s.updateMu.Lock()
	s.updateRunning = true
	s.updateMu.Unlock()
	if rr := serve(s, http.MethodPost, "/api/restore", "application/json", `{"items":["ui"]}`); rr.Code != http.StatusConflict {
		t.Fatalf("during an update: %d, want 409", rr.Code)
	}
	s.updateMu.Lock()
	s.updateRunning = false
	s.updateMu.Unlock()
	if rr := serve(s, http.MethodPost, "/api/restore", "application/json", `{"items":[]}`); rr.Code != http.StatusBadRequest {
		t.Fatalf("no item: %d, want 400", rr.Code)
	}
	failUpdater(t, s)
	rr := serve(s, http.MethodPost, "/api/restore", "application/json", `{"items":["ui"]}`)
	if rr.Code != http.StatusBadRequest || !strings.Contains(rr.Body.String(), "the stub failed") {
		t.Fatalf("updater failure: %d %s", rr.Code, rr.Body.String())
	}
	if dev.rebootCalled {
		t.Fatal("restarted although the restore was not staged")
	}
}
