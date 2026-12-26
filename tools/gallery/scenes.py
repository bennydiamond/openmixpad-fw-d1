"""What the gallery shows. Only the dev Home Assistant's demo entities and made-up ones: a real camera, place or
sensor must never end up in a published picture."""

from __future__ import annotations

import datetime
from typing import Any

TOMORROW = datetime.date.today() + datetime.timedelta(days=1)

SIZES = {1: "small", 2: "medium", 3: "large"}


def ha(entity_id: str, units: int, title: str = "", control: bool = True, **extra: Any) -> dict[str, Any]:
    kind = "ha_control" if control else "ha_sensor"
    return {"entity_id": entity_id, "widget_type": kind, "size": SIZES[units], "title": title, "icon": "", **extra}


def ro(entity_id: str, units: int, title: str = "", **extra: Any) -> dict[str, Any]:
    return ha(entity_id, units, title, control=False, **extra)


def light(units: int) -> dict[str, Any]:
    return {
        "entity_id": "openmixpad.light",
        "widget_type": "local_control",
        "size": SIZES[units],
        "title": "",
        "icon": "",
    }


def _weather(state: str, temperature: float, name: str) -> tuple[str, dict[str, Any]]:
    return state, {
        "friendly_name": name, "temperature": temperature, "temperature_unit": "°C", "humidity": 64,
        "wind_speed": 12, "wind_speed_unit": "km/h", "pressure": 1013, "pressure_unit": "hPa",
    }  # fmt: skip


# Entities a scene needs besides its own cards (the camera's overlay buttons, from the device's camera_bundles).
DEPENDS = {"camera.dev_stream_camera": ["light.dev_porch_light", "script.temp_unlock_front_door"]}

# Entities made up for the gallery: created before the pictures, deleted afterwards.
VIRTUAL: dict[str, tuple[str, dict[str, Any]]] = {
    "weather.gallery_rain": _weather("rainy", 9, "Harbour"),
    "weather.gallery_snow": _weather("snowy", -6, "Chalet"),
    "weather.gallery_storm": _weather("lightning", 19, "Lake"),
    "weather.gallery_night": _weather("clear-night", 11, "Garden"),
    "weather.gallery_partly": _weather("partlycloudy", 17, "Downtown"),
    "weather.gallery_fog": _weather("fog", 4, "Valley"),
    "weather.gallery_windy": _weather("windy", 13, "Hilltop"),
    "sensor.gallery_temperature": (
        "21.4",
        {"friendly_name": "Living Room", "device_class": "temperature", "unit_of_measurement": "°C"},
    ),
    "sensor.gallery_humidity": (
        "47",
        {"friendly_name": "Bathroom", "device_class": "humidity", "unit_of_measurement": "%"},
    ),
    "sensor.gallery_co2": (
        "1240",
        {"friendly_name": "Office CO2", "device_class": "carbon_dioxide", "unit_of_measurement": "ppm"},
    ),
    "sensor.gallery_battery": (
        "18",
        {"friendly_name": "Door Sensor", "device_class": "battery", "unit_of_measurement": "%"},
    ),
    "sensor.gallery_power": ("742", {"friendly_name": "Power", "device_class": "power", "unit_of_measurement": "W"}),
    # The dev Home Assistant's own person, camera and agenda carry a real photo or test text.
    "person.gallery_sam": ("home", {"friendly_name": "Sam"}),
    "calendar.gallery_agenda": (
        "on",
        {
            "friendly_name": "Agenda",
            "message": "Team lunch",
            "all_day": False,
            "location": "Café",
            "description": "",
            "start_time": f"{TOMORROW} 12:00:00",
            "end_time": f"{TOMORROW} 13:00:00",
        },
    ),
    "media_player.gallery_tv": (
        "playing",
        {
            "friendly_name": "Lounge",
            "device_class": "tv",
            "media_content_type": "tvshow",
            "media_series_title": "Nature",
            "media_title": "Forests",
            "media_season": 1,
            "media_episode": 2,
            "media_duration": 3600,
            "media_position": 900,
            "volume_level": 0.4,
            "supported_features": 21437,
        },
    ),
}

BANDS_CO2 = {
    "bands": [{"color": "emerald"}, {"at": 800, "color": "amber"}, {"at": 1200, "color": "rose"}],
    "tint": True,
}
BANDS_TEMP = {"bands": [{"color": "sky"}, {"at": 19, "color": "emerald"}, {"at": 25, "color": "rose"}], "tint": True}
BANDS_BATTERY = {
    "bands": [{"color": "rose"}, {"at": 25, "color": "amber"}, {"at": 60, "color": "emerald"}],
    "tint": True,
}

# (name, section, caption, slots)
PAGES: list[tuple[str, str, str, list[dict[str, Any]]]] = [
    ("size_3u", "sizes", "3u: one card fills the screen", [ha("climate.heatpump", 3, "Heat Pump")]),
    ("size_2u_1u", "sizes", "2u + 1u", [ha("climate.heatpump", 2, "Heater"), ro("sensor.gallery_temperature", 1)]),
    (
        "size_1u",
        "sizes",
        "Three 1u cards",
        [
            ha("climate.heatpump", 1, "Heat Pump"),
            ha("light.kitchen_lights", 1, "Kitchen"),
            ha("cover.living_room_window", 1, "Window"),
        ],
    ),
    (
        "lights",
        "control",
        "Lights and switches",
        [ha("light.kitchen_lights", 2, "Kitchen"), ha("switch.decorative_lights", 1, "Fairy Lights")],
    ),
    ("climate", "control", "Thermostats", [ha("climate.ecobee", 2, "Bed"), ha("climate.hvac", 1, "Office")]),
    (
        "covers",
        "control",
        "Covers and valves",
        [
            ha("cover.living_room_window", 1, "Living Room"),
            ha("cover.garage_door", 1, "Garage"),
            ha("valve.front_garden", 1, "Garden Water"),
        ],
    ),
    ("cover_3u", "control", "A cover at 3u", [ha("cover.living_room_window", 3, "Living Room")]),
    (
        "security",
        "control",
        "Locks and alarm",
        [ha("alarm_control_panel.security", 2, "Alarm"), ha("lock.front_door", 1, "Front Door")],
    ),
    (
        "fans",
        "control",
        "Fan and humidifier",
        [ha("fan.ceiling_fan", 2, "Ceiling Fan"), ha("humidifier.humidifier", 1, "Humidifier")],
    ),
    (
        "water",
        "control",
        "Water heater and dehumidifier",
        [ha("water_heater.demo_water_heater", 2, "Water Heater"), ha("humidifier.dehumidifier", 1, "Basement")],
    ),
    (
        "cleaning",
        "control",
        "Vacuum and lawn mower",
        [ha("vacuum.busy_vacuum", 2, "Vacuum"), ha("lawn_mower.test_mower", 1, "Mower")],
    ),
    ("media_3u", "control", "Media player at 3u", [ha("media_player.walkman", 3, "Walkman")]),
    (
        "media_2u",
        "control",
        "Media players at 2u and 1u",
        [ha("media_player.gallery_tv", 2), ha("media_player.kitchen", 1, "Kitchen")],
    ),
    (
        "timers",
        "control",
        "Timer, counter and button",
        [
            ha("timer.kitchen", 1, "Eggs"),
            ha("counter.cycles", 1, "Wash Cycles"),
            ha("scene.scene1_on", 1, "Movie Night"),
        ],
    ),
    (
        "helpers",
        "control",
        "Numbers, lists and dates",
        [ha("number.volume", 1, "Volume"), ha("select.speed", 1, "Speed"), ha("input_datetime.dev_both", 1, "Wake Up")],
    ),
    ("devices", "control", "Remote and siren", [ha("remote.living_tv", 2, "TV Remote"), ha("siren.siren", 1, "Siren")]),
    ("weather_3u", "read", "Weather at 3u", [ro("weather.gallery_partly", 3)]),
    ("weather_2u", "read", "Weather at 2u and 1u", [ro("weather.gallery_night", 2), ro("weather.gallery_snow", 1)]),
    (
        "weather_1u",
        "read",
        "Weather at 1u",
        [ro("weather.gallery_storm", 1), ro("weather.gallery_fog", 1), ro("weather.gallery_windy", 1)],
    ),
    (
        "sensors",
        "read",
        "Sensors coloured by value",
        [ro("sensor.gallery_co2", 2, colors=BANDS_CO2), ro("sensor.gallery_temperature", 1, colors=BANDS_TEMP)],
    ),
    (
        "sensors_1u",
        "read",
        "Sensors at 1u",
        [
            ro("sensor.gallery_humidity", 1),
            ro("sensor.gallery_battery", 1, colors=BANDS_BATTERY),
            ro("sensor.gallery_power", 1),
        ],
    ),
    (
        "presence",
        "read",
        "Person, motion and leak",
        [
            ro("person.gallery_sam", 1),
            ro("binary_sensor.movement_backyard", 1, "Backyard"),
            ro("binary_sensor.basement_floor_wet", 1, "Basement Leak"),
        ],
    ),
    (
        "air",
        "read",
        "Air quality and calendar",
        [ro("air_quality.dev_air_quality", 2, "Air Quality"), ro("calendar.gallery_agenda", 1, "Agenda")],
    ),
    ("lists", "read", "To-do list", [ha("todo.chores", 2, "Chores"), ro("calendar.gallery_agenda", 1, "Agenda")]),
    ("camera", "read", "Camera snapshot at 3u", [ha("camera.dev_stream_camera", 3, "Driveway")]),
]

# (name, caption, the page the popup is opened from, popup pages to step through)
POPUPS: list[tuple[str, str, list[dict[str, Any]], int]] = [
    ("light", "Light", [ha("light.kitchen_lights", 3, "Kitchen")], 1),
    ("climate", "Thermostat", [ha("climate.ecobee", 3, "Bedroom")], 3),
    ("fan", "Fan", [ha("fan.ceiling_fan", 3, "Ceiling Fan")], 1),
    ("humidifier", "Humidifier", [ha("humidifier.humidifier", 3, "Humidifier")], 1),
    ("water_heater", "Water heater", [ha("water_heater.demo_water_heater", 3, "Water Heater")], 2),
    ("vacuum", "Vacuum", [ha("vacuum.demo_vacuum_0_ground_floor", 3, "Vacuum")], 2),
    ("mower", "Lawn mower", [ha("lawn_mower.test_mower", 3, "Mower")], 1),
    ("cover", "Cover", [ha("cover.living_room_window", 3, "Living Room")], 2),
    ("lock", "Lock", [ha("lock.front_door", 3, "Front Door")], 1),
    ("alarm", "Alarm", [ha("alarm_control_panel.security", 3, "Alarm")], 1),
    ("weather", "Weather forecast", [ro("weather.demo_weather_south", 3, "Forecast")], 2),
    ("calendar", "Calendar", [ro("calendar.gallery_agenda", 3, "Agenda")], 1),
    ("todo", "To-do list", [ha("todo.chores", 3, "Chores")], 1),
    ("select", "Select", [ha("select.speed", 3, "Speed")], 1),
    ("number", "Number", [ha("number.volume", 3, "Volume")], 1),
    ("air_quality", "Air quality", [ro("air_quality.dev_air_quality", 3, "Air Quality")], 1),
]

# (name, caption, slots, seconds recorded)
ANIMATIONS: list[tuple[str, str, list[dict[str, Any]], float]] = [
    (
        "weather_1u",
        "Weather icons at 1u",
        [ro("weather.gallery_rain", 1), ro("weather.gallery_snow", 1), ro("weather.gallery_storm", 1)],
        4,
    ),
    (
        "weather_2u",
        "Weather icons at 2u",
        [ro("weather.demo_weather_south", 2, "Sunny"), ro("weather.gallery_night", 1)],
        4,
    ),
    ("weather_3u", "Weather at 3u", [ro("weather.gallery_rain", 3)], 4),
    (
        "devices",
        "Fan, vacuum and mower at work",
        [
            ha("fan.ceiling_fan", 1, "Ceiling Fan"),
            ha("vacuum.busy_vacuum", 1, "Vacuum"),
            ha("lawn_mower.test_mower", 1, "Mower"),
        ],
        4,
    ),
    ("devices_2u", "Fan at 2u", [ha("fan.ceiling_fan", 2, "Ceiling Fan"), ha("vacuum.busy_vacuum", 1, "Vacuum")], 4),
]

# (popup of POPUPS by name, caption, the steps recorded). The newer popups go round, so "next" ends where it began; the
# older ones stop at their ends, so they step back.
PAGE_TURNS: list[tuple[str, str, list[str]]] = [
    ("climate", "Thermostat", ["next"] * 5),
    ("vacuum", "Vacuum", ["next"] * 4),
    ("water_heater", "Water heater", ["next"] * 2),
    ("mower", "Lawn mower", ["next"] * 2),
    ("cover", "Cover", ["next", "prev"]),
    ("weather", "Forecast", ["next"] * 3 + ["prev"] * 3),
    ("todo", "To-do list", ["next", "prev"]),
]
