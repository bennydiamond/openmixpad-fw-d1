package energyd

import (
	"path/filepath"
	"testing"
	"time"
)

func TestEnergyStoreAndIntegration(t *testing.T) {
	dir := t.TempDir()
	storeFile := filepath.Join(dir, "energy.json")

	d, err := NewDaemon(Options{
		StorePath: storeFile,
	})
	if err != nil {
		t.Fatalf("NewDaemon: %v", err)
	}

	// 1. Initial state
	snap := d.Snapshot()
	if snap["EnergyTodayWh"].Value().(float64) != 0.0 {
		t.Fatalf("expected 0 initial today energy")
	}

	// 2. Simulate 3600W for 1 second = 1.0 Wh
	d.UpdatePower(3600.0, 120.0)
	d.lastTick = time.Now().Add(-1 * time.Second)
	d.Tick()

	snap = d.Snapshot()
	wh := snap["EnergyTodayWh"].Value().(float64)
	if wh < 0.9 || wh > 1.1 {
		t.Fatalf("expected ~1.0 Wh, got %v", wh)
	}

	// 3. Graceful shutdown sync
	d.Shutdown()

	// 4. Reload from disk with new daemon instance
	d2, err := NewDaemon(Options{
		StorePath: storeFile,
	})
	if err != nil {
		t.Fatalf("reload daemon: %v", err)
	}

	snap2 := d2.Snapshot()
	wh2 := snap2["EnergyTodayWh"].Value().(float64)
	if wh2 < 0.9 || wh2 > 1.1 {
		t.Fatalf("expected persisted ~1.0 Wh on reload, got %v", wh2)
	}

	// 5. ResetDaily
	d2.ResetDaily()
	snap3 := d2.Snapshot()
	if snap3["EnergyTodayWh"].Value().(float64) != 0.0 {
		t.Fatalf("expected 0 today energy after reset")
	}
}

func TestMidnightRollover(t *testing.T) {
	dir := t.TempDir()
	storeFile := filepath.Join(dir, "energy.json")

	d, err := NewDaemon(Options{
		StorePath: storeFile,
	})
	if err != nil {
		t.Fatalf("NewDaemon: %v", err)
	}

	// Simulate yesterday having 250 Wh
	d.store.rec.Date = "2020-01-01"
	d.store.rec.EnergyTodayWh = 250.0

	// Tick should trigger rollover
	d.Tick()

	snap := d.Snapshot()
	yest := snap["EnergyYesterdayKwh"].Value().(float64)
	if yest != 0.250 {
		t.Fatalf("expected 0.250 kWh yesterday, got %v", yest)
	}
	today := snap["EnergyTodayWh"].Value().(float64)
	if today != 0.0 {
		t.Fatalf("expected 0 today energy after rollover, got %v", today)
	}
}

