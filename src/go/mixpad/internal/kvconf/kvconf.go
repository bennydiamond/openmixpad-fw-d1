// Package kvconf reads and atomically writes the tiny key=value config files
// used by the MixPad configuration daemon (/userdata/cfg/*.conf) with CRC32
// integrity footers, .bak copy-on-write backup, self-healing on Load, and
// parent-directory fsync for power-cut safety on raw NAND/FTL.
package kvconf

import (
	"bufio"
	"bytes"
	"errors"
	"fmt"
	"hash/crc32"
	"os"
	"path/filepath"
	"strings"
)

const crcPrefix = "# crc32="

// ErrCorrupt is returned when neither the primary file nor its .bak backup is valid.
var ErrCorrupt = errors.New("kvconf: config file and backup are corrupt")

// Load parses key=value lines (blank lines and '#' comments ignored).
// If the primary file is missing, empty, truncated, or fails its CRC32 footer
// check, Load automatically falls back to path+".bak" and self-heals path.
// If neither file exists, Load returns an empty map and nil error.
func Load(path string) (map[string]string, error) {
	primaryRaw, primaryErr := os.ReadFile(path)
	bakPath := path + ".bak"
	bakRaw, bakErr := os.ReadFile(bakPath)

	if os.IsNotExist(primaryErr) && os.IsNotExist(bakErr) {
		return map[string]string{}, nil
	}

	if primaryErr == nil {
		if m, hasCRC, err := parseAndVerify(primaryRaw); err == nil {
			// If primary is a valid legacy/hand-edited file or CRC-verified file, use it.
			// Only prefer .bak if primary had 0 keys and .bak is valid.
			if hasCRC || len(m) > 0 || bakErr != nil {
				return m, nil
			}
		}
	}

	if bakErr == nil {
		if m, _, err := parseAndVerify(bakRaw); err == nil {
			// Self-heal the corrupted/missing primary file from the valid backup.
			_ = atomicWriteFile(path, bakRaw)
			return m, nil
		}
	}

	if primaryErr != nil && !os.IsNotExist(primaryErr) {
		return map[string]string{}, primaryErr
	}
	return map[string]string{}, ErrCorrupt
}

func parseAndVerify(raw []byte) (m map[string]string, hasCRC bool, err error) {
	if bytes.IndexByte(raw, 0) >= 0 {
		return nil, false, ErrCorrupt
	}
	m = map[string]string{}
	var payloadEnd int = len(raw)
	var expectedCRC uint32

	// Check for trailing "# crc32=XXXXXXXX" line.
	lines := bytes.SplitAfter(raw, []byte("\n"))
	offset := 0
	for _, lineBytes := range lines {
		trimmed := strings.TrimSpace(string(lineBytes))
		if strings.HasPrefix(trimmed, crcPrefix) {
			hexStr := strings.TrimSpace(strings.TrimPrefix(trimmed, crcPrefix))
			if len(hexStr) != 8 {
				return nil, true, ErrCorrupt
			}
			var parsed uint32
			if n, scanErr := fmt.Sscanf(hexStr, "%08x", &parsed); scanErr != nil || n != 1 {
				return nil, true, ErrCorrupt
			}
			hasCRC = true
			expectedCRC = parsed
			payloadEnd = offset
			break
		}
		offset += len(lineBytes)
	}

	if hasCRC {
		actualCRC := crc32.ChecksumIEEE(raw[:payloadEnd])
		if actualCRC != expectedCRC {
			return nil, true, ErrCorrupt
		}
	}

	sc := bufio.NewScanner(bytes.NewReader(raw[:payloadEnd]))
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		if k, v, ok := strings.Cut(line, "="); ok {
			m[strings.TrimSpace(k)] = strings.TrimSpace(v)
		}
	}
	if err := sc.Err(); err != nil {
		return nil, hasCRC, err
	}
	return m, hasCRC, nil
}

// Save writes the keys in the given order atomically with a CRC32 footer,
// preserving the previous valid file at path+".bak" and fsyncing the parent
// directory. It returns written=false without touching flash when unchanged.
func Save(path string, keys []string, m map[string]string) (written bool, err error) {
	var buf bytes.Buffer
	for _, k := range keys {
		fmt.Fprintf(&buf, "%s=%s\n", k, m[k])
	}
	sum := crc32.ChecksumIEEE(buf.Bytes())
	fmt.Fprintf(&buf, "%s%08x\n", crcPrefix, sum)
	newBytes := buf.Bytes()

	if old, err := os.ReadFile(path); err == nil {
		if bytes.Equal(old, newBytes) {
			return false, nil
		}
		// Copy-on-write: if the existing primary file is valid, preserve it as .bak
		// before replacing the primary file.
		if parsed, hasCRC, vErr := parseAndVerify(old); vErr == nil && (hasCRC || len(parsed) > 0) {
			_ = atomicWriteFile(path+".bak", old)
		}
	}

	if err := atomicWriteFile(path, newBytes); err != nil {
		return false, err
	}
	return true, nil
}

func atomicWriteFile(path string, data []byte) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0755); err != nil {
		return err
	}
	tmp := path + ".tmp"
	f, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0644)
	if err != nil {
		return err
	}
	if _, err := f.Write(data); err != nil {
		f.Close()
		return err
	}
	if err := f.Sync(); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		return err
	}
	return syncDir(dir)
}

func syncDir(dir string) error {
	df, err := os.Open(dir)
	if err != nil {
		return err
	}
	defer df.Close()
	return df.Sync()
}
