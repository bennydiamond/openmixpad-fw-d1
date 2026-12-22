package btd

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

const toolTimeout = 3 * time.Second // every Bluetooth tool runs under it: bluetoothctl-like hangs must not block us

// SystemHost is the real device.
type SystemHost struct {
	WiFiStatePath  string
	ImprovLockPath string
	OwnerPath      string
	KeyPath        string
	BondDir        string
	StatusPath     string
	ControlSocket  string
	Log            *log.Logger

	channelMu sync.Mutex
	channel   int
	channelAt time.Time
}

// WiFiMode reads the mode line of wifi_failover.sh's state file.
func (h *SystemHost) WiFiMode() string {
	raw, err := os.ReadFile(h.WiFiStatePath)
	if err != nil {
		return ""
	}
	for _, line := range strings.Split(string(raw), "\n") {
		if v, ok := strings.CutPrefix(strings.TrimSpace(line), "mode="); ok {
			return v
		}
	}
	return ""
}

// ImprovActive reports whether BLE Improv holds its lock. A lock naming a process that is gone does not count; one
// that names no process does, to be safe.
func (h *SystemHost) ImprovActive() bool {
	raw, err := os.ReadFile(h.ImprovLockPath)
	if err != nil {
		return false
	}
	pid, err := strconv.Atoi(strings.TrimSpace(string(raw)))
	if err != nil || pid <= 0 {
		return true
	}
	_, err = os.Stat(fmt.Sprintf("/proc/%d", pid))
	return err == nil
}

// BluetoothdRunning reports whether bluetoothd runs: btproxy's kernel backend refuses to share the controller.
func (h *SystemHost) BluetoothdRunning() bool {
	return len(pidsNamed("bluetoothd")) > 0
}

// Facts reads the hostname, wlan0's MAC and the Wi-Fi channel.
func (h *SystemHost) Facts() Facts {
	host, _ := os.Hostname()
	mac, _ := os.ReadFile("/sys/class/net/wlan0/address")
	return Facts{Hostname: host, MAC: strings.TrimSpace(string(mac)), WiFiChannel: h.wifiChannelCached()}
}

// channelReadInterval bounds how often the channel is read: each read starts a wpa_cli process, and Facts is asked for
// every second. An unknown channel (0) is read again at once.
const channelReadInterval = 30 * time.Second

var readWiFiChannel = wifiChannel

func (h *SystemHost) wifiChannelCached() int {
	h.channelMu.Lock()
	defer h.channelMu.Unlock()
	if h.channel == 0 || time.Since(h.channelAt) >= channelReadInterval {
		h.channel, h.channelAt = readWiFiChannel(), time.Now()
	}
	return h.channel
}

// wifiChannel is the 2.4 GHz channel wlan0 is on, from wpa_supplicant's freq=; 0 when unknown.
func wifiChannel() int {
	out, err := tool("wpa_cli", "-i", "wlan0", "status")
	if err != nil {
		return 0
	}
	return channelFromStatus(out)
}

func channelFromStatus(out []byte) int {
	for _, line := range strings.Split(string(out), "\n") {
		if v, ok := strings.CutPrefix(strings.TrimSpace(line), "freq="); ok {
			if f, err := strconv.Atoi(v); err == nil {
				switch {
				case f == 2484:
					return 14
				case f >= 2412 && f <= 2472:
					return (f - 2407) / 5
				}
			}
		}
	}
	return 0
}

// RadioUp brings hci0 up and switches off any advertising left by Improv (the command wifi_failover.sh uses).
func (h *SystemHost) RadioUp() error {
	if _, err := tool("hciconfig", "hci0", "up"); err != nil {
		return err
	}
	if _, err := tool("hcitool", "-i", "hci0", "cmd", "0x08", "0x000a", "00"); err != nil {
		h.Log.Printf("disable advertising: %v", err)
	}
	return nil
}

// RadioDown brings hci0 down: Bluetooth stays off when nothing uses it.
func (h *SystemHost) RadioDown() error {
	_, err := tool("hciconfig", "hci0", "down")
	return err
}

// SetOwner writes /tmp/bt_owner, which wifi_failover.sh waits on before it starts Improv.
func (h *SystemHost) SetOwner(owner string) {
	if owner != "" {
		owner += "\n"
	}
	if err := writeFileAtomic(h.OwnerPath, []byte(owner), 0o644); err != nil {
		h.Log.Printf("write %s: %v", h.OwnerPath, err)
	}
}

// EnsureKey makes the API encryption key once: 32 random bytes in base64, readable by root only (§4.1). It also
// makes the directory for the bonds.
func (h *SystemHost) EnsureKey() error {
	if err := os.MkdirAll(h.BondDir, 0o700); err != nil {
		return err
	}
	if _, err := os.Stat(h.KeyPath); err == nil {
		return nil
	}
	key := make([]byte, 32)
	if _, err := rand.Read(key); err != nil {
		return err
	}
	if err := writeFileAtomic(h.KeyPath, []byte(base64.StdEncoding.EncodeToString(key)+"\n"), 0o600); err != nil {
		return err
	}
	h.Log.Printf("made the Bluetooth proxy's API encryption key %s", h.KeyPath)
	return nil
}

// ProxyStatus reads btproxy's status file.
func (h *SystemHost) ProxyStatus(now time.Time) (ProxyStatus, bool) {
	return ReadProxyStatus(h.StatusPath, now)
}

// StopStrays terminates btproxy processes left by an earlier mixpad_btd that was killed.
func (h *SystemHost) StopStrays() {
	for _, pid := range pidsNamed("btproxy") {
		h.Log.Printf("stopping a btproxy left running (pid %d)", pid)
		_ = syscall.Kill(pid, syscall.SIGTERM)
	}
}

func tool(name string, args ...string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(context.Background(), toolTimeout)
	defer cancel()
	out, err := exec.CommandContext(ctx, name, args...).CombinedOutput()
	if err != nil {
		return out, fmt.Errorf("%s %s: %w: %s", name, strings.Join(args, " "), err, bytes.TrimSpace(out))
	}
	return out, nil
}

// pidsNamed lists the processes whose command name is name.
func pidsNamed(name string) []int {
	entries, _ := os.ReadDir("/proc")
	var pids []int
	for _, e := range entries {
		pid, err := strconv.Atoi(e.Name())
		if err != nil {
			continue
		}
		comm, err := os.ReadFile(filepath.Join("/proc", e.Name(), "comm"))
		if err == nil && strings.TrimSpace(string(comm)) == name {
			pids = append(pids, pid)
		}
	}
	return pids
}

func writeFileAtomic(path string, data []byte, mode os.FileMode) error {
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, mode); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

// ExecRunner starts btproxy as a child that dies with us, its output in our log.
type ExecRunner struct {
	Path string
	Env  []string // added to ours, such as GOMEMLIMIT
	Log  *log.Logger
}

// Start starts btproxy.
func (r *ExecRunner) Start(args []string) (Proc, error) {
	cmd := exec.Command(r.Path, args...)
	cmd.Env = append(os.Environ(), r.Env...)
	// If mixpad_btd is killed (its supervisor gives SIGKILL after a second), btproxy must not keep the radio.
	cmd.SysProcAttr = &syscall.SysProcAttr{Pdeathsig: syscall.SIGTERM}
	out, err := cmd.StdoutPipe()
	if err != nil {
		return nil, err
	}
	cmd.Stderr = cmd.Stdout
	if err := cmd.Start(); err != nil {
		return nil, err
	}
	p := &execProc{cmd: cmd, done: make(chan struct{})}
	go func() {
		forwardLog(out, r.Log)
		p.err = cmd.Wait()
		close(p.done)
	}()
	return p, nil
}

// SetScanProfile sends a runtime scan profile change to btproxy over its Unix control socket.
func (h *SystemHost) SetScanProfile(intervalMS, windowMS int, paused bool) error {
	if h.ControlSocket == "" {
		return nil
	}
	return h.controlCall(2*time.Second, struct {
		Cmd        string `json:"cmd"`
		IntervalMS int    `json:"interval_ms"`
		WindowMS   int    `json:"window_ms"`
		Paused     bool   `json:"paused"`
	}{Cmd: "set_scan", IntervalMS: intervalMS, WindowMS: windowMS, Paused: paused}, nil)
}

// SetAdvFilter updates btproxy's advertisement deny filter at runtime without restarting btproxy.
func (h *SystemHost) SetAdvFilter(advDeny string, advDenyRandom bool) error {
	if h.ControlSocket == "" {
		return nil
	}
	return h.controlCall(2*time.Second, struct {
		Cmd           string `json:"cmd"`
		AdvDeny       string `json:"adv_deny"`
		AdvDenyRandom bool   `json:"adv_deny_random"`
	}{Cmd: "set_adv_deny", AdvDeny: advDeny, AdvDenyRandom: advDenyRandom}, nil)
}

// SeenDevices returns the passive nearby-device table held in btproxy's RAM.
func (h *SystemHost) SeenDevices() ([]NearbyDevice, error) {
	if h.ControlSocket == "" {
		return nil, nil
	}
	var resp struct {
		OK    bool           `json:"ok"`
		Error string         `json:"error"`
		Seen  []NearbyDevice `json:"seen"`
	}
	if err := h.controlCall(2*time.Second, struct {
		Cmd string `json:"cmd"`
	}{Cmd: "seen"}, &resp); err != nil {
		return nil, err
	}
	return resp.Seen, nil
}

func (h *SystemHost) controlCall(timeout time.Duration, req any, out any) error {
	c, err := net.DialTimeout("unix", h.ControlSocket, 2*time.Second)
	if err != nil {
		return err
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(timeout))
	b, _ := json.Marshal(req)
	if _, err := c.Write(append(b, '\n')); err != nil {
		return err
	}
	line, err := bufio.NewReader(c).ReadBytes('\n')
	if err != nil {
		return err
	}
	var status struct {
		OK    bool   `json:"ok"`
		Error string `json:"error"`
	}
	if err := json.Unmarshal(line, &status); err != nil {
		return err
	}
	if !status.OK {
		return fmt.Errorf("btproxy control: %s", status.Error)
	}
	if out != nil {
		return json.Unmarshal(line, out)
	}
	return nil
}

func forwardLog(rd io.Reader, l *log.Logger) {
	sc := bufio.NewScanner(rd)
	for sc.Scan() {
		l.Printf("btproxy: %s", sc.Text())
	}
}

type execProc struct {
	cmd  *exec.Cmd
	done chan struct{}
	err  error
}

func (p *execProc) Pid() int              { return p.cmd.Process.Pid }
func (p *execProc) Done() <-chan struct{} { return p.done }
func (p *execProc) Err() error            { return p.err }
func (p *execProc) Terminate()            { _ = p.cmd.Process.Signal(syscall.SIGTERM) }
func (p *execProc) Kill()                 { _ = p.cmd.Process.Kill() }
