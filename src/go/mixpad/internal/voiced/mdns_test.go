package voiced

import (
	"encoding/binary"
	"net"
	"testing"
)

func TestBuildAndMatchWyomingMDNS(t *testing.T) {
	ip := net.ParseIP("192.168.1.231")
	pkt := buildWyomingMDNSResponse("OpenMixPad._wyoming._tcp.local.", "OpenMixPad.local.", ip, 10700, 120)
	if len(pkt) < 40 {
		t.Fatalf("expected non-trivial mDNS packet, got %d bytes", len(pkt))
	}
	if binary.BigEndian.Uint16(pkt[6:8]) != 4 {
		t.Fatalf("expected 4 answers in mDNS response")
	}
	// Response packets must not match as queries.
	if mdnsHasQueryFor(pkt, wyomingService) {
		t.Fatalf("response packet matched as query")
	}

	// Build a minimal DNS query for _wyoming._tcp.local.
	q := make([]byte, 12)
	binary.BigEndian.PutUint16(q[4:6], 1)
	q = append(q, encodeDNSName(wyomingService)...)
	q = append(q, 0, 12, 0, 1) // PTR IN
	if !mdnsHasQueryFor(q, wyomingService) {
		t.Fatalf("expected query for %s to match", wyomingService)
	}
	if mdnsHasQueryFor(q, "_http._tcp.local.") {
		t.Fatalf("unexpected match for unrelated service")
	}
}
