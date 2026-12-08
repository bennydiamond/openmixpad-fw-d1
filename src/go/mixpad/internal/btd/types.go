// Package btd is mixpad_btd: it runs btproxy, the Home Assistant Bluetooth proxy, when the settings and the radio
// allow it, builds its flags from the "bluetooth" settings, and publishes its state on D-Bus
// (docs/architecture/ha_bluetooth_proxy_design.md §4.3, §5, §6).
package btd

import (
	"time"

	"github.com/godbus/dbus/v5"
)

const (
	BusName = "org.mixpad.Bluetooth"
	Path    = dbus.ObjectPath("/org/mixpad/Bluetooth")
	Iface   = "org.mixpad.Bluetooth"

	Namespace = "bluetooth" // the mixpad_configd namespace

	DefaultBTProxy       = "/oem/btproxy"
	DefaultKeyFile       = "/userdata/cfg/btproxy.key"
	DefaultBondDir       = "/userdata/lib/btproxy"
	DefaultStatusFile    = "/tmp/btproxy-status.json"
	DefaultControlSocket = "/tmp/btproxy.sock"
	DefaultOwnerFile     = "/tmp/bt_owner"
	DefaultWiFiState     = "/tmp/wifi_setup_state"
	DefaultImprovLock    = "/tmp/ble_recovery_lock"
)

// The timing rules of the design's §6.
const (
	staSettle     = 10 * time.Second // sta must hold this long: the 30 s probe and a flapping link do not start btproxy
	stopGrace     = 5 * time.Second  // after SIGTERM, before SIGKILL
	backoffFirst  = 2 * time.Second
	backoffMax    = 60 * time.Second
	stableUptime  = 60 * time.Second // a run this long resets the back-off
	statusStale   = 15 * time.Second // btproxy writes its status file every 5 s
	leaveDelay    = 5 * time.Second  // hysteresis before stepping down from a higher radio pressure
	pauseFallback = 10 * time.Minute // after this long paused, fall back to 2% so HA keeps devices
	scanDuration  = 60 * time.Second // maximum duration of a console nearby-device scan (§6.1, §8.1)
)

// Radio pressure levels (§7.2).
const (
	PressureNormal   = "normal"
	PressureElevated = "elevated"
	PressureCritical = "critical"
)

// Owners of the Bluetooth side of the radio, as published in the RadioOwner property. The files behind it stay the
// handoff itself (/tmp/bt_owner, /tmp/ble_recovery_lock), so that wifi_failover.sh and Improv never depend on D-Bus.
const (
	OwnerNone    = "none"
	OwnerBTProxy = "btproxy"
	OwnerImprov  = "improv"
)

// States, as published in the State property. Detail says why, in words for the logs and the web console.
const (
	StateOff        = "off"          // proxy_enabled is off, or no settings yet
	StateWaitWiFi   = "waiting_wifi" // not in Wi-Fi station mode, or not for long enough
	StateImprov     = "improv"       // BLE Improv owns the radio (Wi-Fi setup)
	StateBluetoothd = "bluetoothd"   // bluetoothd holds the controller
	StateStarting   = "starting"     // btproxy runs, its status not yet known
	StateRunning    = "running"      // btproxy runs and reports its status
	StateStopping   = "stopping"     // btproxy was asked to stop
	StateRestarting = "restarting"   // btproxy exited; waiting before the next start
)

// ServiceDataEntry is one BLE Service Data AD structure (0x16, 0x20, 0x21).
type ServiceDataEntry struct {
	UUID string `json:"uuid"`
	Data string `json:"data,omitempty"`
}

// IBeaconInfo is a decoded Apple iBeacon payload (manufacturer 0x004c, type 0x02 0x15).
type IBeaconInfo struct {
	UUID    string `json:"uuid"`
	Major   uint16 `json:"major"`
	Minor   uint16 `json:"minor"`
	TxPower int8   `json:"tx_power"`
}

// NearbyDevice is one BLE device heard by btproxy (RAM-only, never logged).
type NearbyDevice struct {
	Address      string             `json:"address"`
	AddressType  uint32             `json:"address_type"`
	Name         string             `json:"name,omitempty"`
	RSSI         int8               `json:"rssi"`
	AgeMS        int64              `json:"age_ms"`
	Connectable  bool               `json:"connectable"`
	Manufacturer int32              `json:"manufacturer"` // -1 when absent
	MfgData      string             `json:"manufacturer_data,omitempty"`
	Flags        *uint8             `json:"flags,omitempty"`
	TxPower      *int8              `json:"tx_power,omitempty"`
	Appearance   *uint16            `json:"appearance,omitempty"`
	IBeacon      *IBeaconInfo       `json:"ibeacon,omitempty"`
	EddystoneUID string             `json:"eddystone_uid,omitempty"`
	AltBeacon    string             `json:"altbeacon,omitempty"`
	ServiceUUIDs []string           `json:"service_uuids,omitempty"`
	ServiceData  []ServiceDataEntry `json:"service_data,omitempty"`
}

// DevicesSnapshot is the result of GetDevices: nearby devices heard by btproxy.
type DevicesSnapshot struct {
	Nearby []NearbyDevice `json:"nearby"`
}

const introspectXML = `
<interface name="org.mixpad.Bluetooth">
  <method name="GetState">
    <arg name="state" type="a{sv}" direction="out"/>
  </method>
  <method name="SetRadioPressure">
    <arg name="source" type="s" direction="in"/>
    <arg name="level" type="s" direction="in"/>
    <arg name="reason" type="s" direction="in"/>
  </method>
  <method name="GetDevices">
    <arg name="devices" type="s" direction="out"/>
  </method>
  <property name="State" type="s" access="read"/>
  <property name="Detail" type="s" access="read"/>
  <property name="Enabled" type="b" access="read"/>
  <property name="RadioOwner" type="s" access="read"/>
  <property name="Pid" type="i" access="read"/>
  <property name="HAClients" type="i" access="read"/>
  <property name="Connections" type="i" access="read"/>
  <property name="ConnectionSlots" type="i" access="read"/>
  <property name="AdvertRate" type="d" access="read"/>
  <property name="ScanFailed" type="b" access="read"/>
  <property name="Restarts" type="u" access="read"/>
  <property name="LastError" type="s" access="read"/>
  <property name="Version" type="s" access="read"/>
  <property name="RadioPressure" type="s" access="read"/>
  <property name="RadioPressureReason" type="s" access="read"/>
  <property name="ScanReduced" type="b" access="read"/>
  <property name="ScanPaused" type="b" access="read"/>
  <signal name="StateChanged">
    <arg name="state" type="a{sv}"/>
  </signal>
</interface>
`
