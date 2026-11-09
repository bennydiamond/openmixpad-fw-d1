package energyd

import "github.com/godbus/dbus/v5"

const (
	BusName = "org.mixpad.Energy"
	Path    = dbus.ObjectPath("/org/mixpad/Energy")
	Iface   = "org.mixpad.Energy"

	DefaultStorePath = "/userdata/cfg/energy.json"

	introspectXML = `
<interface name="org.mixpad.Energy">
  <method name="GetState">
    <arg name="state" type="a{sv}" direction="out"/>
  </method>
  <method name="ResetDaily">
    <arg name="ok" type="b" direction="out"/>
  </method>
  <method name="ResetTotal">
    <arg name="ok" type="b" direction="out"/>
  </method>
  <method name="Sync">
    <arg name="ok" type="b" direction="out"/>
  </method>

  <property name="EnergyTodayKwh" type="d" access="read"/>
  <property name="EnergyTodayWh" type="d" access="read"/>
  <property name="EnergyYesterdayKwh" type="d" access="read"/>
  <property name="EnergyTotalKwh" type="d" access="read"/>
  <property name="ActivePowerWatts" type="d" access="read"/>
  <property name="VoltageRMS" type="d" access="read"/>
  <property name="Date" type="s" access="read"/>
  <property name="LastUpdateEpoch" type="x" access="read"/>

  <signal name="StateChanged">
    <arg name="state" type="a{sv}"/>
  </signal>
</interface>
`
)

