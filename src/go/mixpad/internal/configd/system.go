package configd

import (
	"fmt"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"syscall"

	"mixpad/internal/logx"
)

const (
	syslogEnvPath       = "/tmp/syslogd.env"
	syslogAppliedPath   = "/tmp/syslogd.applied"
	hostnameTmpPath     = "/tmp/hostname"
	s01LoggingScript    = "/etc/init.d/S01logging"
	backlightBrightPath = "/sys/class/backlight/backlight/brightness"
	backlightPowerPath  = "/sys/class/backlight/backlight/bl_power"
)

// BuildSyslogdArgs constructs the BusyBox syslogd command-line flags from the
// "syslog" configuration namespace.
func BuildSyslogdArgs(cfg map[string]string) string {
	sizeKB := cfg["local_size_kb"]
	if sizeKB == "" {
		sizeKB = "5120"
	}
	rot := cfg["local_rotate"]
	if rot == "" {
		rot = "2"
	}
	sev, ok := logx.ParseSeverity(cfg["max_severity"])
	if !ok {
		sev = logx.SevInfo
	}
	level := logx.BusyBoxLogLevel(sev)

	args := fmt.Sprintf("-n -s %s -b %s -l %d", sizeKB, rot, level)
	srv := strings.TrimSpace(cfg["server"])
	port := strings.TrimSpace(cfg["port"])
	if port == "" {
		port = "514"
	}
	if cfg["enabled"] == "true" && srv != "" {
		args += fmt.Sprintf(" -L -R %s:%s", srv, port)
	}
	return args
}

func (d *Daemon) applySystemSettings() {
	all := d.GetAllNamespaces()
	hostname := strings.TrimSpace(all["network"]["hostname"])
	syslogCfg := all["syslog"]
	displayCfg := all["display"]

	d.applyDisplayBacklight(displayCfg)

	if hostname != "" {
		if cur, err := os.Hostname(); err != nil || cur != hostname {
			if err := syscall.Sethostname([]byte(hostname)); err != nil {
				d.o.Log.Printf("warning: set hostname %q failed: %v", hostname, err)
			} else {
				d.o.Log.Printf("notice: system hostname set to %s", hostname)
			}
		}
		_ = os.WriteFile(hostnameTmpPath, []byte(hostname+"\n"), 0644)
	}

	if st, err := os.Stat("/oem/apply_network.sh"); err == nil && !st.IsDir() {
		if err := exec.Command("/oem/apply_network.sh").Run(); err != nil {
			d.o.Log.Printf("warning: apply_network.sh failed: %v", err)
		} else {
			d.o.Log.Printf("notice: network IP configuration applied live")
		}
	}

	args := BuildSyslogdArgs(syslogCfg)
	envContent := fmt.Sprintf("SYSLOGD_ARGS=%q\n", args)
	_ = os.WriteFile(syslogEnvPath, []byte(envContent), 0644)

	signature := fmt.Sprintf("hostname=%s\nargs=%s\n", hostname, args)
	if prev, err := os.ReadFile(syslogAppliedPath); err == nil && string(prev) == signature {
		return
	}
	_ = os.WriteFile(syslogAppliedPath, []byte(signature), 0644)

	if st, err := os.Stat(s01LoggingScript); err == nil && !st.IsDir() {
		if err := exec.Command(s01LoggingScript, "restart").Run(); err != nil {
			d.o.Log.Printf("warning: restart syslogd failed: %v", err)
		} else {
			d.o.Log.Printf("notice: syslogd updated (%s, hostname=%s)", args, hostname)
		}
	}
}

func (d *Daemon) applyDisplayBacklight(displayCfg map[string]string) {
	if displayCfg == nil {
		return
	}
	pct, err := strconv.Atoi(strings.TrimSpace(displayCfg["brightness"]))
	if err != nil || pct < 0 || pct > 100 {
		return
	}
	raw := (pct*255 + 50) / 100
	if _, err := os.Stat(backlightBrightPath); err == nil {
		if raw == 0 {
			_ = os.WriteFile(backlightBrightPath, []byte("0\n"), 0644)
			_ = os.WriteFile(backlightPowerPath, []byte("4\n"), 0644)
		} else {
			_ = os.WriteFile(backlightPowerPath, []byte("0\n"), 0644)
			_ = os.WriteFile(backlightBrightPath, []byte(fmt.Sprintf("%d\n", raw)), 0644)
		}
	}
}

