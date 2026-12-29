package pl7211

import (
	"fmt"
	"os"
	"syscall"
	"time"
	"unsafe"
)

const (
	frameSync0    = 0x55
	frameSync1    = 0xAA
	broadcastAddr = 0xFF
	pl7211Ack     = 0x5A
	cmdRead       = 0x01
	cmdWrite      = 0x02

	tiocexcl = 0x540C
	tcflush  = 0x540B
)

// DefaultPort and DefaultResetGPIO match the MixPad D1 board.
const (
	DefaultPort      = "/dev/ttyS5"
	DefaultResetGPIO = 104
)

// Chip talks to a real PL7211 over UART.
type Chip struct {
	fd        int
	resetGPIO int
	Logf      func(format string, args ...any)
}

// Open opens the UART in raw 115200 8N1 mode with exclusive access.
func Open(path string, resetGPIO int) (*Chip, error) {
	fd, err := syscall.Open(path, syscall.O_RDWR|syscall.O_NOCTTY|syscall.O_NDELAY, 0)
	if err != nil {
		return nil, fmt.Errorf("open %s: %w", path, err)
	}
	var tio syscall.Termios
	if err := ioctl(fd, syscall.TCGETS, unsafe.Pointer(&tio)); err != nil {
		syscall.Close(fd)
		return nil, fmt.Errorf("tcgets: %w", err)
	}
	tio.Cflag = syscall.B115200 | syscall.CS8 | syscall.CREAD | syscall.CLOCAL
	tio.Iflag, tio.Oflag, tio.Lflag = 0, 0, 0
	tio.Cc[syscall.VMIN] = 0
	tio.Cc[syscall.VTIME] = 1
	if err := ioctl(fd, syscall.TCSETS, unsafe.Pointer(&tio)); err != nil {
		syscall.Close(fd)
		return nil, fmt.Errorf("tcsets: %w", err)
	}
	// Exclusive: no other process may open the UART while the daemon owns it.
	if err := ioctl(fd, tiocexcl, nil); err != nil {
		syscall.Close(fd)
		return nil, fmt.Errorf("TIOCEXCL: %w", err)
	}
	_ = ioctlInt(fd, tcflush, 2)
	return &Chip{fd: fd, resetGPIO: resetGPIO, Logf: func(string, ...any) {}}, nil
}

func ioctl(fd int, req uintptr, p unsafe.Pointer) error {
	if _, _, e := syscall.Syscall(syscall.SYS_IOCTL, uintptr(fd), req, uintptr(p)); e != 0 {
		return e
	}
	return nil
}

func ioctlInt(fd int, req uintptr, v int) error {
	if _, _, e := syscall.Syscall(syscall.SYS_IOCTL, uintptr(fd), req, uintptr(v)); e != 0 {
		return e
	}
	return nil
}

// Close releases the UART.
func (c *Chip) Close() error {
	if c.fd >= 0 {
		err := syscall.Close(c.fd)
		c.fd = -1
		return err
	}
	return nil
}

// CRC8 matches Orvibo's SerialbusDimmer_checksumCRC8.
func CRC8(data []byte) byte {
	var crc byte
	for _, b := range data {
		for i := 0; i < 8; i++ {
			c7 := crc&0x80 != 0
			d7 := b&0x80 != 0
			crc = (crc << 1) & 0xFE
			if c7 {
				crc ^= 0x07
			}
			if d7 {
				crc ^= 0x07
			}
			b <<= 1
		}
	}
	return crc
}

func (c *Chip) drain() {
	var dump [64]byte
	for {
		n, _ := syscall.Read(c.fd, dump[:])
		if n <= 0 {
			return
		}
	}
}

func (c *Chip) write(reg uint16, data []byte) error {
	for attempt := 0; attempt < 3; attempt++ {
		frame := make([]byte, 6+len(data)+1)
		frame[0], frame[1], frame[2] = frameSync0, frameSync1, broadcastAddr
		frame[3] = (cmdWrite << 4) | byte(len(data)&0x0F)
		frame[4], frame[5] = byte(reg>>8), byte(reg)
		copy(frame[6:], data)
		frame[6+len(data)] = CRC8(data)

		c.drain()
		if _, err := syscall.Write(c.fd, frame); err != nil {
			return fmt.Errorf("uart write: %w", err)
		}
		start := time.Now()
		var ack [1]byte
		for time.Since(start) < 60*time.Millisecond {
			if n, _ := syscall.Read(c.fd, ack[:]); n > 0 && ack[0] == pl7211Ack {
				return nil
			}
			time.Sleep(5 * time.Millisecond)
		}
	}
	return fmt.Errorf("no ACK for write 0x%04X", reg)
}

func (c *Chip) read(reg uint16, n int) ([]byte, error) {
	var lastErr error
	for attempt := 0; attempt < 3; attempt++ {
		frame := []byte{frameSync0, frameSync1, broadcastAddr, (cmdRead << 4) | byte(n&0x0F), byte(reg >> 8), byte(reg)}
		c.drain()
		if _, err := syscall.Write(c.fd, frame); err != nil {
			return nil, fmt.Errorf("uart write: %w", err)
		}
		need := n + 1
		resp := make([]byte, need)
		got := 0
		start := time.Now()
		for got < need && time.Since(start) < 150*time.Millisecond {
			if k, _ := syscall.Read(c.fd, resp[got:]); k > 0 {
				got += k
			} else {
				time.Sleep(5 * time.Millisecond)
			}
		}
		if got < need {
			lastErr = fmt.Errorf("timeout reading 0x%04X", reg)
			continue
		}
		if CRC8(resp[:n]) != resp[n] {
			lastErr = fmt.Errorf("CRC mismatch reading 0x%04X", reg)
			continue
		}
		return resp[:n], nil
	}
	return nil, lastErr
}

func sleep(ms int) { time.Sleep(time.Duration(ms) * time.Millisecond) }

func writeFile(path, val string) { _ = os.WriteFile(path, []byte(val), 0644) }

// Reset pulses the reset GPIO exactly as the PoC does: 1 (20ms) -> 0 (100ms) -> 1 (100ms).
func (c *Chip) Reset() {
	base := fmt.Sprintf("/sys/class/gpio/gpio%d", c.resetGPIO)
	if _, err := os.Stat(base); err != nil {
		writeFile("/sys/class/gpio/export", fmt.Sprint(c.resetGPIO))
	}
	writeFile(base+"/direction", "out")
	writeFile(base+"/value", "1")
	sleep(20)
	writeFile(base+"/value", "0")
	sleep(100)
	writeFile(base+"/value", "1")
	sleep(100)
	c.drain()
}

// UploadDSP streams the 2048-byte microcode blob and starts the DSP core.
func (c *Chip) UploadDSP() error {
	if err := c.write(regTimeout, []byte{0x03}); err != nil {
		c.Logf("dsp upload: timeout reg: %v", err)
	}
	if err := c.write(regDspCtrl, []byte{0x00}); err != nil {
		return fmt.Errorf("pause dsp: %w", err)
	}
	if err := c.write(regChunkLen, []byte{0x10}); err != nil {
		return fmt.Errorf("burst len: %w", err)
	}
	for i := 0; i < len(dspCodeBlob)/16; i++ {
		addr := uint16(regRamStage + i*16)
		if err := c.write(addr, dspCodeBlob[i*16:(i+1)*16]); err != nil {
			return fmt.Errorf("chunk %d (0x%04X): %w", i, addr, err)
		}
	}
	if err := c.write(regChunkLen, []byte{0x00}); err != nil {
		c.Logf("dsp upload: restore burst len: %v", err)
	}
	if err := c.write(regDspCtrl, []byte{dspRunningBit}); err != nil {
		return fmt.Errorf("start dsp: %w", err)
	}
	ver, err := c.read(regRamVer, 4)
	if err != nil {
		return fmt.Errorf("verify version: %w", err)
	}
	if [4]byte{ver[0], ver[1], ver[2], ver[3]} != expectedVersion {
		return fmt.Errorf("microcode version mismatch: got %s", versionString([4]byte{ver[0], ver[1], ver[2], ver[3]}))
	}
	return nil
}

// Initialize runs the post-upload hardware init sequence from the PoC.
func (c *Chip) Initialize() {
	warn := func(what string, err error) {
		if err != nil {
			c.Logf("init %s: %v", what, err)
		}
	}
	warn("magic", c.write(regMagicInit, []byte{0x55}))
	sleep(50)
	warn("dsp run", c.write(regDspCtrl, []byte{dspRunningBit}))
	sleep(50)

	val := byte(relayOpenVal)
	if d, err := c.read(regPowerRelay, 1); err == nil {
		val = d[0]
	}
	_ = c.write(regPowerRelay, []byte{val &^ 0x10})
	sleep(100)
	_ = c.write(regPowerRelay, []byte{val | 0x10})
	sleep(100)

	_, _ = c.read(regLatchCtrl, 2)
	sleep(50)
	_, _ = c.read(regBrightness, 4)
	sleep(50)
	warn("mode", c.write(regModeConfig, []byte{0xD3}))
	sleep(20)
	warn("timeout", c.write(regTimeout, []byte{0x03}))
	sleep(20)

	_ = c.write(regLatchCtrl, []byte{0x58})
	sleep(2)
	_ = c.write(regBrightness, []byte{0, 0, 0})
	sleep(2)
	_ = c.write(regLatchCtrl, []byte{0xD8})
	sleep(2)
}

// ColdInit implements Hardware.
func (c *Chip) ColdInit() error {
	c.Reset()
	if err := c.UploadDSP(); err != nil {
		return err
	}
	c.Initialize()
	return nil
}

// SetStep implements Hardware (unlatch, write step, latch).
func (c *Chip) SetStep(step uint16) error {
	if step > 1024 {
		step = 1024
	}
	if err := c.write(regLatchCtrl, []byte{0x58}); err != nil {
		return fmt.Errorf("unlatch: %w", err)
	}
	sleep(2)
	if err := c.write(regBrightness, []byte{byte(step), 0x00, byte(step >> 8)}); err != nil {
		return fmt.Errorf("write step %d: %w", step, err)
	}
	sleep(2)
	if err := c.write(regLatchCtrl, []byte{0xD8}); err != nil {
		return fmt.Errorf("latch: %w", err)
	}
	sleep(2)
	return nil
}

// Apply implements Hardware (ensure DSP, latch step, set output enable).
func (c *Chip) Apply(step uint16, relayOn bool) error {
	_ = c.write(regDspCtrl, []byte{dspRunningBit})
	sleep(2)
	if err := c.SetStep(step); err != nil {
		return err
	}
	rb := byte(relayOpenVal)
	if relayOn {
		rb = relayClosedVal
	}
	if err := c.write(regPowerRelay, []byte{rb}); err != nil {
		return fmt.Errorf("relay 0x%02X: %w", rb, err)
	}
	return nil
}

// ReadVoltage reads only register 0x3078: 6 bytes LE, fixed point with 24 fractional bits (see Volts).
func (c *Chip) ReadVoltage() (float64, error) {
	vb, err := c.read(regVoltage, 6)
	if err != nil {
		return 0, err
	}
	return Volts(le48(vb)), nil
}

// ReadPower reads only register 0x3090: 6 bytes LE, fixed point with 24 fractional bits (see Watts).
func (c *Chip) ReadPower() (float64, error) {
	pb, err := c.read(regPower, 6)
	if err != nil {
		return 0, err
	}
	return Watts(le48(pb)), nil
}

// ReadAlarm reads only register 0x3916 (2 bytes).
func (c *Chip) ReadAlarm() (uint16, error) {
	a, err := c.read(regAlarm, 2)
	if err != nil {
		return 0, err
	}
	return uint16(a[0]) | uint16(a[1])<<8, nil
}

// Telemetry implements Hardware (full startup/CLI probe).
func (c *Chip) Telemetry() (Telemetry, error) {
	var t Telemetry
	ver, err := c.read(regRamVer, 4)
	if err != nil {
		return t, err
	}
	v := [4]byte{ver[0], ver[1], ver[2], ver[3]}
	t.DspVersion = versionString(v)
	t.VersionOK = v == expectedVersion

	d, err := c.read(regDspCtrl, 1)
	if err != nil {
		return t, err
	}
	t.DspRunning = d[0]&dspRunningBit != 0

	r, err := c.read(regPowerRelay, 1)
	if err != nil {
		return t, err
	}
	t.RelayClosed = r[0] == relayClosedVal

	b, err := c.read(regBrightness, 4)
	if err != nil {
		return t, err
	}
	t.Step = uint16(b[0]) | uint16(b[2])<<8

	if t.VoltageRMS, err = c.ReadVoltage(); err != nil {
		return t, err
	}
	if t.PowerWatts, err = c.ReadPower(); err != nil {
		return t, err
	}
	if t.AlarmRaw, err = c.ReadAlarm(); err != nil {
		return t, err
	}
	return t, nil
}

var _ Hardware = (*Chip)(nil)
