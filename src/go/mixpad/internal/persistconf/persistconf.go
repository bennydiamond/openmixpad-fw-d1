// Package persistconf stores versioned MixPad configuration documents.
package persistconf

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"syscall"
	"time"
)

const (
	Format        = "org.mixpad.config"
	SchemaVersion = 1
	LockTimeout   = 500 * time.Millisecond
)

var ErrInvalid = errors.New("invalid persisted configuration")

type document struct {
	Format        string            `json:"format"`
	SchemaVersion int               `json:"schema_version"`
	Owner         string            `json:"owner"`
	Namespace     string            `json:"namespace"`
	Data          map[string]string `json:"data"`
}

// Load reads a configuration document and falls back to path+".bak" if needed.
// A missing primary and backup represent an empty configuration.
func Load(path, owner, namespace string) (map[string]string, error) {
	unlock, err := AcquireLock(path)
	if err != nil {
		return nil, err
	}
	defer unlock()

	raw, err := os.ReadFile(path)
	if err == nil {
		if data, parseErr := decode(raw, owner, namespace); parseErr == nil {
			return data, nil
		}
	}
	if err != nil && !os.IsNotExist(err) {
		return nil, err
	}

	backupPath := path + ".bak"
	backup, backupErr := os.ReadFile(backupPath)
	if backupErr == nil {
		data, parseErr := decode(backup, owner, namespace)
		if parseErr != nil {
			return nil, fmt.Errorf("%w: %s and %s", ErrInvalid, path, backupPath)
		}
		if healErr := atomicWrite(path, backup); healErr != nil {
			return nil, fmt.Errorf("restore %s from backup: %w", path, healErr)
		}
		return data, nil
	}
	if !os.IsNotExist(backupErr) {
		return nil, backupErr
	}
	if os.IsNotExist(err) {
		return map[string]string{}, nil
	}
	return nil, fmt.Errorf("%w: %s", ErrInvalid, path)
}

// Save writes a versioned JSON document atomically and preserves a valid backup.
// It returns written=false if the serialized document is unchanged.
func Save(path, owner, namespace string, keys []string, values map[string]string) (written bool, err error) {
	unlock, err := AcquireLock(path)
	if err != nil {
		return false, err
	}
	defer unlock()

	data := make(map[string]string, len(keys))
	for _, key := range keys {
		data[key] = values[key]
	}
	raw, err := json.MarshalIndent(document{
		Format:        Format,
		SchemaVersion: SchemaVersion,
		Owner:         owner,
		Namespace:     namespace,
		Data:          data,
	}, "", "  ")
	if err != nil {
		return false, fmt.Errorf("encode %s: %w", path, err)
	}
	raw = append(raw, '\n')

	if old, readErr := os.ReadFile(path); readErr == nil {
		if bytes.Equal(old, raw) {
			return false, nil
		}
		if _, decodeErr := decode(old, owner, namespace); decodeErr == nil {
			if err := atomicWrite(path+".bak", old); err != nil {
				return false, fmt.Errorf("backup %s: %w", path, err)
			}
		}
	} else if !os.IsNotExist(readErr) {
		return false, readErr
	}
	if err := atomicWrite(path, raw); err != nil {
		return false, err
	}
	return true, nil
}

// AcquireLock locks the stable sidecar path+".lock" until the returned
// function is called. Locks are released by the OS if the process exits.
func AcquireLock(path string) (func(), error) {
	lockPath := path + ".lock"
	if err := os.MkdirAll(filepath.Dir(lockPath), 0755); err != nil {
		return nil, fmt.Errorf("create config directory for lock %s: %w", lockPath, err)
	}
	f, err := os.OpenFile(lockPath, os.O_CREATE|os.O_RDWR, 0644)
	if err != nil {
		return nil, fmt.Errorf("open config lock %s: %w", lockPath, err)
	}
	deadline := time.Now().Add(LockTimeout)
	for {
		err = syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			return func() { unlockFile(f) }, nil
		}
		if err != syscall.EWOULDBLOCK && err != syscall.EAGAIN {
			_ = f.Close()
			return nil, fmt.Errorf("lock config %s: %w", lockPath, err)
		}
		if time.Now().After(deadline) {
			_ = f.Close()
			return nil, fmt.Errorf("timed out after %s waiting for config lock %s", LockTimeout, lockPath)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func unlockFile(f *os.File) {
	_ = syscall.Flock(int(f.Fd()), syscall.LOCK_UN)
	_ = f.Close()
}

func decode(raw []byte, owner, namespace string) (map[string]string, error) {
	var doc document
	if err := json.Unmarshal(raw, &doc); err != nil {
		return nil, err
	}
	if doc.Format != Format || doc.SchemaVersion != SchemaVersion ||
		doc.Owner != owner || doc.Namespace != namespace || doc.Data == nil {
		return nil, ErrInvalid
	}
	return doc.Data, nil
}

func atomicWrite(path string, data []byte) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0755); err != nil {
		return fmt.Errorf("mkdir %s: %w", dir, err)
	}
	tmp := path + ".tmp"
	f, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0644)
	if err != nil {
		return fmt.Errorf("open %s: %w", tmp, err)
	}
	if _, err := f.Write(data); err != nil {
		_ = f.Close()
		return fmt.Errorf("write %s: %w", tmp, err)
	}
	if err := f.Sync(); err != nil {
		_ = f.Close()
		return fmt.Errorf("sync %s: %w", tmp, err)
	}
	if err := f.Close(); err != nil {
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		return fmt.Errorf("rename %s to %s: %w", tmp, path, err)
	}
	df, err := os.Open(dir)
	if err != nil {
		return fmt.Errorf("open directory %s: %w", dir, err)
	}
	defer df.Close()
	if err := df.Sync(); err != nil {
		return fmt.Errorf("sync directory %s: %w", dir, err)
	}
	return nil
}
