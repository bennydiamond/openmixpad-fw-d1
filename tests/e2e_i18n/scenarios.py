"""The entities and states of the language run: one virtual entity per (domain, device class), driven through its states.

The expected word of each is not written here: it is read from the instance's own translations (ha_ws.words), with the order
of the design (docs/architecture/localisation_design.md, layer 1): the word of the device class, else of the domain."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any


@dataclass
class Entity:
    entity_id: str
    dc: str  # device class ("" for none)
    states: list[str]
    attrs: dict[str, Any] = field(default_factory=dict)
    action_attr: str = ""  # the attribute whose value is a word that wins over the state (climate hvac_action)
    ours: bool = False  # the card words it with the device's own English (siren on/off, presence): not read off the picture in English
    picture: bool = True  # also checked on the card's picture


def dom(e: Entity) -> str:
    return e.entity_id.split(".")[0]


ENTITIES: list[Entity] = [
    Entity("lock.e2e_lock", "", ["locked", "unlocked", "locking", "unlocking", "jammed", "open"]),
    Entity("cover.e2e_cover", "", ["open", "closed", "opening", "closing"]),
    Entity("cover.e2e_garage", "garage", ["open", "closed"]),
    Entity("binary_sensor.e2e_door", "door", ["on", "off"]),
    Entity("binary_sensor.e2e_motion", "motion", ["on", "off"]),
    Entity("binary_sensor.e2e_window", "window", ["on", "off"], picture=False),
    Entity("binary_sensor.e2e_presence", "presence", ["on", "off"], ours=True),
    Entity("binary_sensor.e2e_smoke", "smoke", ["on", "off"], picture=False),
    Entity("climate.e2e_climate", "", ["heat", "cool", "off", "fan_only", "dry"], {"hvac_modes": ["heat", "cool", "off"], "current_temperature": 20, "temperature": 21}),
    Entity("weather.e2e_weather", "", ["sunny", "rainy", "cloudy", "snowy-rainy", "windy-variant", "clear-night"], {"temperature": 5, "temperature_unit": "°C"}),
    Entity("vacuum.e2e_vacuum", "", ["docked", "cleaning", "returning", "paused", "error"]),
    Entity("media_player.e2e_player", "", ["playing", "paused", "idle", "off", "buffering"], {"volume_level": 0.4}),
    Entity("alarm_control_panel.e2e_alarm", "", ["disarmed", "armed_home", "armed_away", "triggered", "pending"], {"code_arm_required": False}),
    Entity("siren.e2e_siren", "", ["on", "off"], ours=True),
    Entity("valve.e2e_valve", "", ["open", "closed", "opening", "closing"], {"supported_features": 3}, picture=False),
    Entity("fan.e2e_fan", "", ["on", "off"], picture=False),
    Entity("humidifier.e2e_humidifier", "", ["on", "off"], {"humidity": 40}, picture=False),
    Entity("water_heater.e2e_heater", "", ["eco", "electric", "off"], {"temperature": 50, "current_temperature": 45}, picture=False),
    Entity("lawn_mower.e2e_mower", "", ["mowing", "docked", "paused", "error", "returning"], picture=False),
    Entity("person.e2e_person", "", ["home", "not_home"], {"latitude": 1, "longitude": 1, "source": "device_tracker.x"}),
    Entity("device_tracker.e2e_tracker", "", ["home", "not_home"], picture=False),
    Entity("remote.e2e_remote", "", ["on", "off"], picture=False),
    Entity("camera.e2e_camera", "", ["idle", "recording", "streaming"], picture=False),
    Entity("sensor.e2e_number", "", ["21.5"], {"unit_of_measurement": "°C", "state_class": "measurement"}, picture=False),
    Entity("update.e2e_update", "", ["on", "off"], {"installed_version": "1", "latest_version": "2", "in_progress": False}, picture=False),
]

# states that carry no word at all: the card says what it always said, in its own phrase
OUTAGE = ["unavailable", "unknown"]
