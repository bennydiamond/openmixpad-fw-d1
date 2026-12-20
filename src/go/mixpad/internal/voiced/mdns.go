package voiced

import (
	"context"
	"encoding/binary"
	"log"
	"net"
	"os"
	"strings"
	"syscall"
	"time"
)

const (
	mdnsAddr       = "224.0.0.251:5353"
	wyomingService = "_wyoming._tcp.local."
	defaultMDNSTTL = 120
	soReusePort    = 15 // Linux SO_REUSEPORT (aarch64/x86_64)
)

// RunWyomingMDNS announces _wyoming._tcp.local. on all active LAN IPv4 interfaces and
// answers mDNS queries until ctx is cancelled, sending a TTL=0 goodbye packet on exit.
func RunWyomingMDNS(ctx context.Context, instanceName string, port int, l *log.Logger) {
	if port <= 0 {
		port = 10700
	}
	label := sanitizeDNSLabel(instanceName)
	if label == "" {
		if h, err := os.Hostname(); err == nil && h != "" {
			label = sanitizeDNSLabel(h)
		}
	}
	if label == "" {
		label = "openmixpad-voice"
	}
	hostTarget := label + ".local."
	svcInstance := label + "." + wyomingService

	udpAddr, err := net.ResolveUDPAddr("udp4", mdnsAddr)
	if err != nil {
		return
	}

	lc := net.ListenConfig{
		Control: func(_, _ string, c syscall.RawConn) error {
			var sockErr error
			if err := c.Control(func(fd uintptr) {
				if e := syscall.SetsockoptInt(int(fd), syscall.SOL_SOCKET, syscall.SO_REUSEADDR, 1); e != nil {
					sockErr = e
					return
				}
				_ = syscall.SetsockoptInt(int(fd), syscall.SOL_SOCKET, soReusePort, 1)
				_ = syscall.SetsockoptInt(int(fd), syscall.IPPROTO_IP, syscall.IP_MULTICAST_TTL, 255)
			}); err != nil {
				return err
			}
			return sockErr
		},
	}

	pc, err := lc.ListenPacket(ctx, "udp4", ":5353")
	if err != nil {
		if l != nil {
			l.Printf("wyoming mdns listen: %v", err)
		}
		return
	}
	conn := pc.(*net.UDPConn)
	defer conn.Close()

	raw, err := conn.SyscallConn()
	if err != nil {
		return
	}

	joined := make(map[int]bool)
	syncIfaces := func() []lanIface {
		ifaces := activeLANIfaces()
		_ = raw.Control(func(fd uintptr) {
			for _, ifc := range ifaces {
				if !joined[ifc.index] {
					m := &syscall.IPMreqn{Multiaddr: [4]byte{224, 0, 0, 251}, Ifindex: int32(ifc.index)}
					if syscall.SetsockoptIPMreqn(int(fd), syscall.IPPROTO_IP, syscall.IP_ADD_MEMBERSHIP, m) == nil {
						joined[ifc.index] = true
					}
				}
			}
		})
		return ifaces
	}

	sendAnnouncement := func(ttl uint32) {
		ifaces := syncIfaces()
		for _, ifc := range ifaces {
			pkt := buildWyomingMDNSResponse(svcInstance, hostTarget, ifc.ip, uint16(port), ttl)
			_ = raw.Control(func(fd uintptr) {
				m := &syscall.IPMreqn{Ifindex: int32(ifc.index)}
				_ = syscall.SetsockoptIPMreqn(int(fd), syscall.IPPROTO_IP, syscall.IP_MULTICAST_IF, m)
			})
			_, _ = conn.WriteToUDP(pkt, udpAddr)
		}
	}

	sendAnnouncement(defaultMDNSTTL)

	go func() {
		<-ctx.Done()
		sendAnnouncement(0)
		_ = conn.Close()
	}()

	go func() {
		t := time.NewTicker(30 * time.Second)
		defer t.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-t.C:
				sendAnnouncement(defaultMDNSTTL)
			}
		}
	}()

	buf := make([]byte, 1500)
	for {
		n, _, err := conn.ReadFromUDP(buf)
		if err != nil {
			return
		}
		if mdnsHasQueryFor(buf[:n], wyomingService, svcInstance, hostTarget) {
			sendAnnouncement(defaultMDNSTTL)
		}
	}
}

type lanIface struct {
	index int
	ip    net.IP
}

func activeLANIfaces() []lanIface {
	ifaces, err := net.Interfaces()
	if err != nil {
		return nil
	}
	var out []lanIface
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 || iface.Flags&net.FlagMulticast == 0 {
			continue
		}
		if strings.HasPrefix(iface.Name, "docker") || strings.HasPrefix(iface.Name, "br-") || strings.HasPrefix(iface.Name, "veth") {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, a := range addrs {
			if ipn, ok := a.(*net.IPNet); ok {
				if v4 := ipn.IP.To4(); v4 != nil && !v4.IsLoopback() {
					out = append(out, lanIface{index: iface.Index, ip: v4})
					break
				}
			}
		}
	}
	return out
}

func sanitizeDNSLabel(s string) string {
	s = strings.ToLower(strings.TrimSpace(s))
	var b strings.Builder
	prevDash := false
	for _, r := range s {
		if (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') {
			b.WriteRune(r)
			prevDash = false
		} else if !prevDash && b.Len() > 0 {
			b.WriteByte('-')
			prevDash = true
		}
	}
	return strings.Trim(b.String(), "-")
}

func encodeDNSName(name string) []byte {
	name = strings.TrimSuffix(name, ".")
	if name == "" {
		return []byte{0}
	}
	var out []byte
	for _, lbl := range strings.Split(name, ".") {
		if len(lbl) > 63 {
			lbl = lbl[:63]
		}
		out = append(out, byte(len(lbl)))
		out = append(out, lbl...)
	}
	return append(out, 0)
}

func appendRR(dst []byte, name string, rtype, rclass uint16, ttl uint32, rdata []byte) []byte {
	dst = append(dst, encodeDNSName(name)...)
	var hdr [10]byte
	binary.BigEndian.PutUint16(hdr[0:2], rtype)
	binary.BigEndian.PutUint16(hdr[2:4], rclass)
	binary.BigEndian.PutUint32(hdr[4:8], ttl)
	binary.BigEndian.PutUint16(hdr[8:10], uint16(len(rdata)))
	dst = append(dst, hdr[:]...)
	return append(dst, rdata...)
}

func buildWyomingMDNSResponse(svcInstance, hostTarget string, ip net.IP, port uint16, ttl uint32) []byte {
	// DNS header: ID=0, Flags=0x8400 (response, authoritative), QD=0, AN=4, NS=0, AR=0
	pkt := make([]byte, 12)
	binary.BigEndian.PutUint16(pkt[2:4], 0x8400)
	binary.BigEndian.PutUint16(pkt[6:8], 4)

	// 1. PTR _wyoming._tcp.local. -> svcInstance
	pkt = appendRR(pkt, wyomingService, 12, 1, ttl, encodeDNSName(svcInstance))

	// 2. SRV svcInstance -> hostTarget:port (cache-flush bit 0x8001)
	srv := make([]byte, 6)
	binary.BigEndian.PutUint16(srv[4:6], port)
	srv = append(srv, encodeDNSName(hostTarget)...)
	pkt = appendRR(pkt, svcInstance, 33, 0x8001, ttl, srv)

	// 3. TXT svcInstance -> version=0.1.0
	txt := []byte("\x0dversion=0.1.0")
	pkt = appendRR(pkt, svcInstance, 16, 0x8001, ttl, txt)

	// 4. A hostTarget -> ipv4
	v4 := ip.To4()
	if v4 == nil {
		v4 = net.IPv4zero.To4()
	}
	pkt = appendRR(pkt, hostTarget, 1, 0x8001, ttl, v4)
	return pkt
}

func mdnsHasQueryFor(pkt []byte, targets ...string) bool {
	if len(pkt) < 12 {
		return false
	}
	flags := binary.BigEndian.Uint16(pkt[2:4])
	if flags&0x8000 != 0 {
		return false // response, not query
	}
	qd := int(binary.BigEndian.Uint16(pkt[4:6]))
	off := 12
	for i := 0; i < qd && off < len(pkt); i++ {
		name, next := decodeDNSName(pkt, off)
		if next+4 > len(pkt) {
			return false
		}
		off = next + 4
		for _, t := range targets {
			if strings.EqualFold(name, strings.TrimSuffix(t, ".")) {
				return true
			}
		}
	}
	return false
}

func decodeDNSName(pkt []byte, off int) (string, int) {
	var parts []string
	cur := off
	jumped := false
	endOff := off
	for steps := 0; steps < 64 && cur < len(pkt); steps++ {
		l := int(pkt[cur])
		if l == 0 {
			if !jumped {
				endOff = cur + 1
			}
			break
		}
		if l&0xC0 == 0xC0 {
			if cur+1 >= len(pkt) {
				return "", len(pkt)
			}
			if !jumped {
				endOff = cur + 2
			}
			cur = int(binary.BigEndian.Uint16(pkt[cur:cur+2]) & 0x3FFF)
			jumped = true
			continue
		}
		cur++
		if cur+l > len(pkt) {
			return "", len(pkt)
		}
		parts = append(parts, string(pkt[cur:cur+l]))
		cur += l
		if !jumped {
			endOff = cur
		}
	}
	return strings.Join(parts, "."), endOff
}
