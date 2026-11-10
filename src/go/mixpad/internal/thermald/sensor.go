package thermald

import (
	"math"
	"os"
	"strconv"
	"strings"
)

const (
	PathThermalZone0 = "/sys/class/thermal/thermal_zone0/temp"
	PathThermalZone1 = "/sys/class/thermal/thermal_zone1/temp"
)

// ReadTemperatures queries the hardware thermal zones and returns temperatures in Celsius.
func ReadTemperatures() (socTemp float64, gpuTemp float64, maxTemp float64, err error) {
	socTemp, err = readZoneTemp(PathThermalZone0)
	if err != nil {
		socTemp = 45.0 // fallback safe reading
	}

	gpuTemp, errGpu := readZoneTemp(PathThermalZone1)
	if errGpu != nil {
		gpuTemp = socTemp
	}

	maxTemp = math.Max(socTemp, gpuTemp)
	return socTemp, gpuTemp, maxTemp, err
}

func readZoneTemp(path string) (float64, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return 0, err
	}
	raw := strings.TrimSpace(string(data))
	val, err := strconv.ParseInt(raw, 10, 64)
	if err != nil {
		return 0, err
	}
	// Sysfs thermal values are in millidegrees Celsius (e.g. 47000 = 47.0°C)
	return math.Round(float64(val)/100.0) / 10.0, nil
}

