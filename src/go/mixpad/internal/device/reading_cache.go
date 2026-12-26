package device

import (
	"sync"
	"time"
)

// Monitoring readings that are read at most this often for the periodic sensor frame. State that a person acts on
// (dimmer, energy, display, buttons, ambient light) is read every time.
const (
	thermalReadInterval = 10 * time.Second
	loadReadInterval    = 30 * time.Second
	wifiReadInterval    = 30 * time.Second // each read starts a wpa_cli process
)

// readingCache keeps the last result of a reading for a maximum age. The map it returns is shared and must not be
// changed.
type readingCache struct {
	mu sync.Mutex
	at time.Time
	v  map[string]any
}

func (c *readingCache) get(maxAge time.Duration, read func() map[string]any) map[string]any {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.v == nil || time.Since(c.at) >= maxAge {
		c.v, c.at = read(), time.Now()
	}
	return c.v
}

func (c *readingCache) put(v map[string]any) {
	c.mu.Lock()
	c.v, c.at = v, time.Now()
	c.mu.Unlock()
}
