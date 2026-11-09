package energyd

import (
	"context"
	"log"
	"sync"
	"time"

	"github.com/godbus/dbus/v5"
)

type Options struct {
	StorePath string
	Bus       string
	Log       *log.Logger
	OnChange  func()
}

type Daemon struct {
	o        Options
	store    *Store
	mu       sync.RWMutex
	watts    float64
	volts    float64
	lastTick time.Time

	lastSync time.Time
	log      *log.Logger
}

func NewDaemon(o Options) (*Daemon, error) {
	if o.Log == nil {
		o.Log = log.Default()
	}
	st, err := NewStore(o.StorePath)
	if err != nil {
		return nil, err
	}
	return &Daemon{
		o:        o,
		store:    st,
		lastTick: time.Now(),
		lastSync: time.Now(),
		log:      o.Log,
	}, nil
}

// UpdatePower updates the active power reading from telemetry.
func (d *Daemon) UpdatePower(watts, volts float64) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.watts = watts
	if volts > 0 {
		d.volts = volts
	}
}

// Tick integrates energy over the elapsed delta time.
func (d *Daemon) Tick() {
	d.mu.Lock()
	defer d.mu.Unlock()

	now := time.Now()
	today := now.Format("2006-01-02")

	// Midnight day rollover
	if d.store.rec.Date != today {
		d.store.rec.EnergyYesterdayWh = d.store.rec.EnergyTodayWh
		d.store.rec.EnergyTodayWh = 0.0
		d.store.rec.Date = today
		_ = d.store.save()
		d.log.Printf("midnight rollover: yesterday=%.1f Wh, today reset to 0", d.store.rec.EnergyYesterdayWh)
	}

	dtSec := now.Sub(d.lastTick).Seconds()
	d.lastTick = now

	// Integrate energy if delta time is sane (0..10s) and power is positive
	if dtSec > 0 && dtSec <= 10.0 && d.watts > 0 {
		wh := d.watts * (dtSec / 3600.0)
		d.store.rec.EnergyTodayWh += wh
		d.store.rec.EnergyTotalKWh += wh / 1000.0
		d.store.rec.LastUpdateEpoch = now.Unix()
	}

	// Periodic sync every 30 seconds
	if now.Sub(d.lastSync) >= 30*time.Second {
		d.lastSync = now
		if err := d.store.save(); err != nil {
			d.log.Printf("periodic sync error: %v", err)
		}
	}
}

// Shutdown gracefully flushes and syncs the current energy state to disk.
func (d *Daemon) Shutdown() {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.log.Printf("graceful shutdown: syncing energy to %s (today=%.1f Wh, total=%.3f kWh)",
		d.store.path, d.store.rec.EnergyTodayWh, d.store.rec.EnergyTotalKWh)
	d.store.rec.LastUpdateEpoch = time.Now().Unix()
	_ = d.store.save()
}

// Snapshot exports live D-Bus properties.
func (d *Daemon) Snapshot() map[string]dbus.Variant {
	d.mu.RLock()
	defer d.mu.RUnlock()

	return map[string]dbus.Variant{
		"EnergyTodayKwh":     dbus.MakeVariant(roundFloat(d.store.rec.EnergyTodayWh/1000.0, 3)),
		"EnergyTodayWh":      dbus.MakeVariant(roundFloat(d.store.rec.EnergyTodayWh, 1)),
		"EnergyYesterdayKwh": dbus.MakeVariant(roundFloat(d.store.rec.EnergyYesterdayWh/1000.0, 3)),
		"EnergyTotalKwh":     dbus.MakeVariant(roundFloat(d.store.rec.EnergyTotalKWh, 3)),
		"ActivePowerWatts":   dbus.MakeVariant(roundFloat(d.watts, 1)),
		"VoltageRMS":         dbus.MakeVariant(roundFloat(d.volts, 1)),
		"Date":               dbus.MakeVariant(d.store.rec.Date),
		"LastUpdateEpoch":    dbus.MakeVariant(d.store.rec.LastUpdateEpoch),
	}
}

// ResetDaily zeroes the today counter.
func (d *Daemon) ResetDaily() {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.store.rec.EnergyTodayWh = 0.0
	_ = d.store.save()
}

// ResetTotal zeroes the cumulative total.
func (d *Daemon) ResetTotal() {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.store.rec.EnergyTotalKWh = 0.0
	_ = d.store.save()
}

// Sync forces an immediate disk flush.
func (d *Daemon) Sync() error {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.lastSync = time.Now()
	return d.store.save()
}

// Run executes the sampling and signal subscription loop until ctx is canceled.
func (d *Daemon) Run(ctx context.Context, conn *dbus.Conn) {
	ticker := time.NewTicker(1 * time.Second)
	defer ticker.Stop()

	// Subscribe to Dimmer and DimmerCoordinator signals
	signals := make(chan *dbus.Signal, 16)
	if conn != nil {
		conn.Signal(signals)
		_ = conn.BusObject().Call("org.freedesktop.DBus.AddMatch", 0,
			"type='signal',interface='org.mixpad.DimmerCoordinator',member='StateChanged'").Err
		_ = conn.BusObject().Call("org.freedesktop.DBus.AddMatch", 0,
			"type='signal',interface='org.mixpad.Dimmer',member='StateChanged'").Err

		// Initial query to seed current power
		var props map[string]dbus.Variant
		if err := conn.Object("org.mixpad.DimmerCoordinator", "/org/mixpad/DimmerCoordinator").
			Call("org.freedesktop.DBus.Properties.GetAll", 0, "org.mixpad.DimmerCoordinator").Store(&props); err == nil {
			d.extractPowerFromProps(props)
		} else if err := conn.Object("org.mixpad.Dimmer", "/org/mixpad/Dimmer").
			Call("org.freedesktop.DBus.Properties.GetAll", 0, "org.mixpad.Dimmer").Store(&props); err == nil {
			d.extractPowerFromProps(props)
		}
	}

	for {
		select {
		case <-ctx.Done():
			d.Shutdown()
			return

		case sig := <-signals:
			if sig == nil {
				continue
			}
			if len(sig.Body) > 0 {
				if props, ok := sig.Body[0].(map[string]dbus.Variant); ok {
					d.extractPowerFromProps(props)
				}
			}

		case <-ticker.C:
			d.Tick()
			if d.o.OnChange != nil {
				d.o.OnChange()
			}
		}
	}
}

func (d *Daemon) extractPowerFromProps(props map[string]dbus.Variant) {
	var watts, volts float64
	var found bool
	if v, ok := props["PowerWatts"]; ok {
		watts = variantToFloat(v)
		found = true
	}
	if v, ok := props["VoltageRms"]; ok {
		volts = variantToFloat(v)
	}
	if found {
		d.UpdatePower(watts, volts)
	}
}

func variantToFloat(v dbus.Variant) float64 {
	switch val := v.Value().(type) {
	case uint32:
		return float64(val)
	case uint16:
		return float64(val)
	case int32:
		return float64(val)
	case int:
		return float64(val)
	case float64:
		return val
	case float32:
		return float64(val)
	default:
		return 0
	}
}

