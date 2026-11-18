// mixpad_dimmer - CLI controller for the Orvibo MixPad D1 dimmer.
// By default, commands are routed via D-Bus (org.mixpad.DimmerCoordinator).
// If --direct is passed, it accesses the PL7211 UART directly (requires mixpad_dimmerd to be stopped).
package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/godbus/dbus/v5"

	"mixpad/internal/buildinfo"
	"mixpad/internal/pl7211"
)

func main() {
	buildinfo.ExitIfVersionRequested()
	portFlag := flag.String("port", pl7211.DefaultPort, "UART device path (direct mode)")
	gpioFlag := flag.Int("reset-gpio", pl7211.DefaultResetGPIO, "PL7211 reset GPIO number")
	directFlag := flag.Bool("direct", false, "force direct UART access instead of D-Bus")
	busFlag := flag.String("bus", "system", "D-Bus bus: system|session")
	flag.Parse()

	args := flag.Args()
	if len(args) == 0 {
		printUsage()
		return
	}
	cmd := strings.ToLower(args[0])

	if *directFlag {
		runDirect(cmd, args, *portFlag, *gpioFlag)
		return
	}

	// Try the coordinator API first; direct UART access is only for explicit recovery.
	conn, err := connectBus(*busFlag)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Warning: D-Bus connection failed (%v). Falling back to --direct UART mode.\n", err)
		runDirect(cmd, args, *portFlag, *gpioFlag)
		return
	}
	defer conn.Close()

	if isServiceRunning(conn, "org.mixpad.DimmerCoordinator") {
		runDBus(conn, "org.mixpad.DimmerCoordinator", "/org/mixpad/DimmerCoordinator", cmd, args)
		return
	}
	if isServiceRunning(conn, "org.mixpad.Dimmer") {
		fmt.Println("Notice: mixpad_dimmer_coordinator is not active; using org.mixpad.Dimmer directly on D-Bus.")
		runDBus(conn, "org.mixpad.Dimmer", "/org/mixpad/Dimmer", cmd, args)
		return
	}
	if cmd == "push-dsp" || cmd == "upload-dsp" || cmd == "init" {
		runDirect(cmd, args, *portFlag, *gpioFlag)
		return
	}
	fmt.Println("Notice: neither coordinator nor dimmerd is active on D-Bus. Falling back to --direct mode.")
	runDirect(cmd, args, *portFlag, *gpioFlag)
}

func connectBus(busType string) (*dbus.Conn, error) {
	if busType == "session" {
		return dbus.ConnectSessionBus()
	}
	return dbus.ConnectSystemBus()
}

func isServiceRunning(conn *dbus.Conn, name string) bool {
	var hasOwner bool
	err := conn.BusObject().Call("org.freedesktop.DBus.NameHasOwner", 0, name).Store(&hasOwner)
	return err == nil && hasOwner
}

func runDBus(conn *dbus.Conn, busName string, objPath dbus.ObjectPath, cmd string, args []string) {
	obj := conn.Object(busName, objPath)
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()

	switch cmd {
	case "on":
		var ok bool
		if err := obj.CallWithContext(ctx, busName+".TurnOn", 0).Store(&ok); err != nil {
			fatalf("TurnOn failed: %v", err)
		}
		fmt.Println("[SUCCESS] Dimmer output turned ON (via D-Bus)")

	case "off":
		var ok bool
		if err := obj.CallWithContext(ctx, busName+".TurnOff", 0).Store(&ok); err != nil {
			fatalf("TurnOff failed: %v", err)
		}
		fmt.Println("[SUCCESS] Dimmer output turned OFF (via D-Bus)")

	case "toggle":
		var newState bool
		if err := obj.CallWithContext(ctx, busName+".Toggle", 0).Store(&newState); err != nil {
			fatalf("Toggle failed: %v", err)
		}
		stateStr := "OFF"
		if newState {
			stateStr = "ON"
		}
		fmt.Printf("[SUCCESS] Dimmer toggled -> %s\n", stateStr)

	case "brightness":
		if len(args) < 2 {
			fatalf("Usage: mixpad_dimmer brightness <1-100>")
		}
		val, err := strconv.Atoi(args[1])
		if err != nil || val < 1 || val > 100 {
			fatalf("Brightness must be 1 to 100%%")
		}
		var ok bool
		if err := obj.CallWithContext(ctx, busName+".SetBrightness", 0, uint32(val)).Store(&ok); err != nil {
			fatalf("SetBrightness failed: %v", err)
		}
		fmt.Printf("[SUCCESS] Brightness set to %d%% (via D-Bus)\n", val)

	case "mode":
		if len(args) < 2 {
			variant, err := obj.GetProperty(busName + ".Mode")
			if err != nil {
				fatalf("failed to get mode: %v", err)
			}
			fmt.Printf("Current mode: %s\n", variant.Value())
			return
		}
		mode := strings.ToLower(args[1])
		var ok bool
		if err := obj.CallWithContext(ctx, busName+".SetMode", 0, mode).Store(&ok); err != nil {
			fatalf("SetMode failed: %v", err)
		}
		fmt.Printf("[SUCCESS] Mode set to %s (via D-Bus)\n", strings.ToUpper(mode))

	case "curve":
		if len(args) < 2 {
			variant, err := obj.GetProperty(busName + ".Curve")
			if err != nil {
				fatalf("failed to get curve: %v", err)
			}
			fmt.Printf("Current curve: %s\n", variant.Value())
			return
		}
		var ok bool
		if err := obj.CallWithContext(ctx, busName+".SetCurve", 0, args[1]).Store(&ok); err != nil {
			fatalf("SetCurve failed: %v", err)
		}
		fmt.Printf("[SUCCESS] Curve set to %s (via D-Bus)\n", args[1])

	case "min-on":
		if len(args) < 2 {
			variant, err := obj.GetProperty(busName + ".MinOnBrightness")
			if err != nil {
				fatalf("failed to get MinOnBrightness: %v", err)
			}
			fmt.Printf("Current MinOnBrightness: %v%%\n", variant.Value())
			return
		}
		val, err := strconv.Atoi(strings.TrimSuffix(args[1], "%"))
		if err != nil || val < 1 || val > 100 {
			fatalf("MinOnBrightness must be 1 to 100%%")
		}
		var ok bool
		if err := obj.CallWithContext(ctx, busName+".Configure", 0, map[string]dbus.Variant{
			"MinOnBrightness": dbus.MakeVariant(uint32(val)),
		}).Store(&ok); err != nil {
			fatalf("Configure MinOnBrightness failed: %v", err)
		}
		fmt.Printf("[SUCCESS] MinOnBrightness set to %d%% (via D-Bus)\n", val)

	case "fade":
		if len(args) < 2 {
			variantOn, _ := obj.GetProperty(busName + ".FadeOnMs")
			variantOff, _ := obj.GetProperty(busName + ".FadeOutMs")
			fmt.Printf("Current fade: ON %v ms, OFF %v ms\n", variantOn.Value(), variantOff.Value())
			return
		}
		onVal, err := strconv.Atoi(args[1])
		if err != nil || onVal < 0 || onVal > 5000 {
			fatalf("Fade ON duration must be 0 to 5000 ms")
		}
		offVal := onVal
		if len(args) >= 3 {
			offVal, err = strconv.Atoi(args[2])
			if err != nil || offVal < 0 || offVal > 5000 {
				fatalf("Fade OFF duration must be 0 to 5000 ms")
			}
		}
		var ok bool
		if err := obj.CallWithContext(ctx, busName+".Configure", 0, map[string]dbus.Variant{
			"FadeOnMs":  dbus.MakeVariant(uint32(onVal)),
			"FadeOutMs": dbus.MakeVariant(uint32(offVal)),
		}).Store(&ok); err != nil {
			fatalf("Configure Fade failed: %v", err)
		}
		fmt.Printf("[SUCCESS] Transition fade set to ON %d ms / OFF %d ms (via D-Bus)\n", onVal, offVal)

	case "range":
		if len(args) < 3 {
			fatalf("Usage: mixpad_dimmer range <min_step: 1-1024> <max_step: 1-1024>")
		}
		minVal, _ := strconv.Atoi(args[1])
		maxVal, _ := strconv.Atoi(args[2])
		var ok bool
		if err := obj.CallWithContext(ctx, busName+".SetRange", 0, uint32(minVal), uint32(maxVal)).Store(&ok); err != nil {
			fatalf("SetRange failed: %v", err)
		}
		fmt.Printf("[SUCCESS] Conduction step range set to [%d .. %d]\n", minVal, maxVal)

	case "reset":
		var ok bool
		if err := obj.CallWithContext(ctx, busName+".ResetChip", 0).Store(&ok); err != nil {
			fatalf("ResetChip failed: %v", err)
		}
		fmt.Println("[SUCCESS] PL7211 hardware reset & DSP microcode reloaded (via D-Bus)")

	case "status":
		var props map[string]dbus.Variant
		call := obj.CallWithContext(ctx, "org.freedesktop.DBus.Properties.GetAll", 0, busName)
		if err := call.Store(&props); err != nil {
			fatalf("GetAll failed: %v", err)
		}

		fmt.Println("==================================================")
		fmt.Println("         Orvibo MixPad D1 Dimmer (D-Bus)          ")
		fmt.Println("==================================================")
		fmt.Printf("Operating Mode       : %s\n", getStr(props, "Mode"))
		fmt.Printf("Output State         : %s\n", stateBool(props, "State"))
		fmt.Printf("Target Brightness    : %d%%\n", getU(props, "Brightness"))
		fmt.Printf("Min Conduction Step  : %d / 1024\n", getU(props, "MinBrightnessStep"))
		fmt.Printf("Max Conduction Step  : %d / 1024\n", getU(props, "MaxBrightnessStep"))
		fmt.Printf("Dimmer Curve         : %s\n", getStr(props, "Curve"))
		fadeOn := getU(props, "FadeOnMs")
		fadeOff := getU(props, "FadeOutMs")
		if fadeOn == 0 && fadeOff == 0 {
			fadeOn = getU(props, "FadeMs")
			fadeOff = fadeOn
		}
		fmt.Printf("Transition Fade      : ON %d ms / OFF %d ms\n", fadeOn, fadeOff)
		fmt.Printf("Min Turn-On Level    : %d%%\n", getU(props, "MinOnBrightness"))
		fmt.Printf("Power-On Behavior    : %s\n", getStr(props, "PowerOnBehavior"))

		fmt.Println("\n--- Live Prolific PL7211 Hardware Telemetry ---")
		fmt.Printf("DSP Running          : %v\n", getBool(props, "DspRunning"))
		fmt.Printf("DSP Microcode Version: %s\n", getStr(props, "DspVersion"))
		fmt.Printf("Physical Relay       : %s\n", relayState(props, "RelayClosed"))
		fmt.Printf("Active Conduction    : %d / 1024 steps\n", getU(props, "RawConductionStep"))
		fmt.Printf("AC Line Voltage      : %.2f V RMS\n", getF(props, "VoltageRms"))
		fmt.Printf("Active Real Power    : %.2f W\n", getF(props, "PowerWatts"))
		fmt.Printf("Hardware Alarm       : %s (0x%04X)\n", getStr(props, "AlarmStatus"), getU(props, "AlarmRaw"))
		fmt.Println("==================================================")

	default:
		fatalf("Unknown command: %s (run without args for help)", cmd)
	}
}

func getStr(m map[string]dbus.Variant, k string) string {
	if v, ok := m[k]; ok {
		return fmt.Sprint(v.Value())
	}
	return "unknown"
}

func getU(m map[string]dbus.Variant, k string) uint32 {
	if v, ok := m[k]; ok {
		if u, ok := v.Value().(uint32); ok {
			return u
		}
	}
	return 0
}

func getF(m map[string]dbus.Variant, k string) float64 {
	if v, ok := m[k]; ok {
		if f, ok := v.Value().(float64); ok {
			return f
		}
	}
	return 0
}

func getBool(m map[string]dbus.Variant, k string) bool {
	if v, ok := m[k]; ok {
		if b, ok := v.Value().(bool); ok {
			return b
		}
	}
	return false
}

func stateBool(m map[string]dbus.Variant, k string) string {
	if getBool(m, k) {
		return "ON"
	}
	return "OFF"
}

func relayState(m map[string]dbus.Variant, k string) string {
	if getBool(m, k) {
		return "ENERGIZED / CLOSED (0x56)"
	}
	return "DE-ENERGIZED / OPEN (0x16)"
}

func runDirect(cmd string, args []string, portPath string, gpio int) {
	switch cmd {
	case "reset":
		c := &pl7211.Chip{}
		c.Reset()
		fmt.Println("[SUCCESS] Direct GPIO reset pulse completed.")

	case "push-dsp", "upload-dsp", "init":
		chip, err := pl7211.Open(portPath, gpio)
		if err != nil {
			fatalf("failed to open %s: %v", portPath, err)
		}
		defer chip.Close()
		chip.Logf = func(f string, a ...any) { fmt.Printf(f+"\n", a...) }
		fmt.Println("[Direct] Performing cold initialization & microcode upload...")
		if err := chip.ColdInit(); err != nil {
			fatalf("ColdInit failed: %v", err)
		}
		fmt.Println("[SUCCESS] PL7211 microcode uploaded and initialized.")

	case "status":
		chip, err := pl7211.Open(portPath, gpio)
		if err != nil {
			fatalf("failed to open %s: %v", portPath, err)
		}
		defer chip.Close()
		tel, err := chip.Telemetry()
		if err != nil {
			fatalf("Telemetry failed: %v", err)
		}
		fmt.Println("--- Direct PL7211 Telemetry ---")
		fmt.Printf("DSP Running   : %v (version %s)\n", tel.DspRunning, tel.DspVersion)
		fmt.Printf("Relay Closed  : %v\n", tel.RelayClosed)
		fmt.Printf("Raw Step      : %d / 1024\n", tel.Step)
		fmt.Printf("Voltage       : %.2f V RMS\n", tel.VoltageRMS)
		fmt.Printf("Power         : %.2f W\n", tel.PowerWatts)
		fmt.Printf("Alarm Status  : %s (0x%04X)\n", tel.AlarmStatus(), tel.AlarmRaw)

	default:
		fatalf("Direct command %q not supported. Use on/off/brightness via D-Bus, or start mixpad_dimmerd.", cmd)
	}
}

func fatalf(f string, a ...any) {
	fmt.Fprintf(os.Stderr, "Error: "+f+"\n", a...)
	os.Exit(1)
}

func printUsage() {
	fmt.Println(`Orvibo MixPad D1 Dimmer Controller CLI

Commands:
  mixpad_dimmer on                    Turn light ON
  mixpad_dimmer off                   Turn light OFF
  mixpad_dimmer toggle                Toggle light state
  mixpad_dimmer brightness <1-100>    Set brightness level
  mixpad_dimmer mode [switch|dimmer]  Get or set operating mode
  mixpad_dimmer curve [0-7|name]      Get or set dimming transfer curve
  mixpad_dimmer fade [on_ms] [off_ms] Get or set soft fade transition durations (0-5000ms)
  mixpad_dimmer range <min> <max>     Set min/max conduction step (1-1024)
  mixpad_dimmer min-on [1-100]        Get or set min brightness when turning ON from OFF
  mixpad_dimmer status                Display live status and telemetry
  mixpad_dimmer reset                 Hardware reset & reload DSP microcode

Options:
  --direct        Force direct UART access (requires mixpad_dimmerd stopped)
  -port <path>    UART path for direct mode (default: /dev/ttyS5)
  -bus <name>     D-Bus bus: system|session (default: system)`)
}
