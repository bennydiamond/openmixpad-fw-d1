package energyd

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"sync"
	"time"

	"mixpad/internal/persistconf"
)

// Record represents the persistent daily and cumulative energy state.
type Record struct {
	Date              string  `json:"date"` // "YYYY-MM-DD" local time
	EnergyTodayWh     float64 `json:"energy_today_wh"`
	EnergyYesterdayWh float64 `json:"energy_yesterday_wh"`
	EnergyTotalKWh    float64 `json:"energy_total_kwh"`
	LastUpdateEpoch   int64   `json:"last_update_epoch"`
}

// Store handles resilient atomic file persistence with fsync.
type Store struct {
	mu   sync.Mutex
	path string
	rec  Record
}

func roundFloat(val float64, decimals int) float64 {
	pow := math.Pow(10, float64(decimals))
	return math.Round(val*pow) / pow
}

// NewStore initializes or loads energy data from disk.
func NewStore(path string) (*Store, error) {
	if path == "" {
		path = DefaultStorePath
	}
	s := &Store{path: path}
	if err := s.load(); err != nil {
		// Initialize empty record if file does not exist
		s.rec = Record{
			Date:            time.Now().Format("2006-01-02"),
			LastUpdateEpoch: time.Now().Unix(),
		}
	}
	return s, nil
}

func (s *Store) load() error {
	unlock, err := persistconf.AcquireLock(s.path)
	if err != nil {
		return err
	}
	defer unlock()

	b, err := os.ReadFile(s.path)
	if err != nil {
		return err
	}
	if err := json.Unmarshal(b, &s.rec); err != nil {
		return err
	}
	// Check midnight rollover on load
	today := time.Now().Format("2006-01-02")
	if s.rec.Date == "" {
		s.rec.Date = today
	} else if s.rec.Date != today {
		s.rec.EnergyYesterdayWh = s.rec.EnergyTodayWh
		s.rec.EnergyTodayWh = 0.0
		s.rec.Date = today
		if err := s.saveUnlocked(); err != nil {
			return err
		}
	}
	return nil
}

// Save commits the energy state to disk atomically with fsync.
func (s *Store) Save() error {
	return s.save()
}

func (s *Store) save() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	unlock, err := persistconf.AcquireLock(s.path)
	if err != nil {
		return err
	}
	defer unlock()
	return s.saveUnlocked()
}

func (s *Store) saveUnlocked() error {
	dir := filepath.Dir(s.path)
	if err := os.MkdirAll(dir, 0755); err != nil {
		return fmt.Errorf("mkdir %s: %w", dir, err)
	}

	b, err := json.MarshalIndent(s.rec, "", "  ")
	if err != nil {
		return err
	}

	tmp := s.path + ".tmp"
	f, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0644)
	if err != nil {
		return fmt.Errorf("open tmp %s: %w", tmp, err)
	}
	if _, err := f.Write(b); err != nil {
		_ = f.Close()
		return fmt.Errorf("write tmp: %w", err)
	}
	if err := f.Sync(); err != nil {
		_ = f.Close()
		return fmt.Errorf("fsync tmp: %w", err)
	}
	if err := f.Close(); err != nil {
		return err
	}

	if err := os.Rename(tmp, s.path); err != nil {
		return fmt.Errorf("rename %s -> %s: %w", tmp, s.path, err)
	}

	// Sync parent directory to ensure metadata is flushed
	if df, err := os.Open(dir); err == nil {
		_ = df.Sync()
		_ = df.Close()
	}
	return nil
}
