package btd

import (
	"io"
	"log"
	"testing"
	"time"
)

func TestDevicesPassive(t *testing.T) {
	h := &fakeHost{
		mode:     "sta",
		statusOK: true,
		seen: []NearbyDevice{
			{
				Address:      "AA:BB:CC:DD:EE:02",
				AddressType:  0,
				RSSI:         -45,
				AgeMS:        500,
				Connectable:  false,
				Name:         "Strong",
				Manufacturer: 0x004c,
			},
		},
	}
	r := &fakeRunner{}
	s := NewSupervisor(h, r, Paths{KeyFile: "/k", BondDir: "/b", StatusFile: "/s"}, log.New(io.Discard, "", 0))
	s.Apply(Settings{Enabled: true, ScanMode: "passive"})

	// Empty before btproxy runs.
	if snap := s.Devices(); len(snap.Nearby) != 0 {
		t.Fatalf("expected empty list while btproxy is not running, got %+v", snap.Nearby)
	}

	now := time.Unix(1000, 0)
	s.Step(now)
	s.Step(now.Add(staSettle))

	snap := s.Devices()
	if len(snap.Nearby) != 1 || snap.Nearby[0].Address != "AA:BB:CC:DD:EE:02" {
		t.Fatalf("expected passive device list, got %+v", snap.Nearby)
	}

	// Updating AdvDeny applies at runtime via SetAdvFilter without restarting btproxy.
	s.Apply(Settings{Enabled: true, ScanMode: "passive", AdvDeny: "AA:BB:CC:DD:EE:02"})
	s.Step(now.Add(staSettle + time.Second))
	if len(r.started) != 1 {
		t.Fatalf("expected btproxy not to restart on AdvDeny change, started=%d", len(r.started))
	}
	if len(h.advFilters) != 1 || h.advFilters[0] != "AA:BB:CC:DD:EE:02" {
		t.Fatalf("expected SetAdvFilter to be called, got %+v", h.advFilters)
	}
}
