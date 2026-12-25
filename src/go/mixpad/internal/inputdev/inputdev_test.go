package inputdev

import (
	"strings"
	"testing"
)

// What a device with the stock kernel reports.
const stock = `I: Bus=0019 Vendor=0000 Product=0000 Version=0000
N: Name="rk8xx_pwrkey"
H: Handlers=kbd event0 dmcfreq cpufreq 
B: EV=3
B: KEY=10000000000000 0

N: Name="fts_ts"
H: Handlers=event1 dmcfreq cpufreq 
B: EV=b
B: KEY=400 0 0 0 0 0
B: ABS=261000000000000

N: Name="adc-keys"
H: Handlers=kbd event2 dmcfreq cpufreq 
B: EV=3
B: KEY=800 c004000000000 2

N: Name="gpio_keys"
H: Handlers=kbd event3 dmcfreq cpufreq 
B: EV=100003
B: KEY=9000000000000000

N: Name="lightsensor-level"
H: Handlers=event4 
B: EV=9
B: ABS=10010000000
`

func button(d device) bool { return d.has("KEY", keyF2) && d.bits["ABS"] == "" }
func touch(d device) bool  { return d.has("ABS", absMtPositionX) }

func TestFindOnStockNumbering(t *testing.T) {
	if got := find(strings.NewReader(stock), button); got != "/dev/input/event3" {
		t.Errorf("button: %q", got)
	}
	if got := find(strings.NewReader(stock), touch); got != "/dev/input/event1" {
		t.Errorf("touch: %q", got)
	}
}

func TestFindFollowsRenumbering(t *testing.T) {
	r := strings.NewReplacer("event1 ", "event3 ", "event3 ", "event0 ", "event0 ", "event1 ")
	if got := find(strings.NewReader(r.Replace(stock)), button); got != "/dev/input/event0" {
		t.Errorf("button: %q", got)
	}
	if got := find(strings.NewReader(r.Replace(stock)), touch); got != "/dev/input/event3" {
		t.Errorf("touch: %q", got)
	}
}

func TestFindNothing(t *testing.T) {
	if got := find(strings.NewReader("N: Name=\"x\"\nH: Handlers=event0 \nB: KEY=zz\n"), button); got != "" {
		t.Errorf("got %q", got)
	}
}
