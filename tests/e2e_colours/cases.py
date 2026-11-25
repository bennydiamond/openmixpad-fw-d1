"""The scenarios of each phase (see docs/architecture/widget_colour_rules_e2e_test_plan.md)."""

from __future__ import annotations

from typing import Any

from engine import Case, Expect, Step

SIZES = ("small", "medium", "large")


# ---- the reference model of a colour rule, written from the specification (not from the app's code) ----
def band_for(bands: list[dict[str, Any]], value: float) -> str:
    colour = bands[0]["color"]
    for b in bands[1:]:
        if value >= b["at"]:
            colour = b["color"]
    return colour


def values_for(bands: list[dict[str, Any]]) -> list[tuple[str, str]]:
    """(label, state) pairs that exercise every threshold: just below, on, just above; and the ends."""
    out: list[tuple[str, str]] = []
    ats = [b["at"] for b in bands[1:]]
    if ats:
        out.append(("below-first", _fmt(ats[0] - 25)))
    else:
        out.append(("any-value", "42"))
    for i, a in enumerate(ats, 1):
        out += [(f"t{i}-below", _fmt(a - 0.1)), (f"t{i}-on", _fmt(a)), (f"t{i}-above", _fmt(a + 0.1))]
    if ats:
        out.append(("above-last", _fmt(ats[-1] + 1000)))
    return out


def _fmt(v: float) -> str:
    return str(int(v)) if float(v).is_integer() else f"{v:.1f}"


EDGE_VALUES = [("zero", "0"), ("negative", "-5"), ("huge", "1000000"), ("decimal", "35.4"), ("scientific", "1e2")]
NOT_NUMBERS = [("unavailable", "unavailable"), ("unknown", "unknown"), ("text", "abc")]


def numeric_steps(bands: list[dict[str, Any]], tint: bool, *, edges: bool, not_numbers: bool) -> list[Step]:
    steps: list[Step] = []
    pairs = values_for(bands)
    if edges:
        pairs += EDGE_VALUES
    for label, state in pairs:
        colour = band_for(bands, float(state))
        steps.append(Step(label, state, Expect(glyph=colour, tint=tint)))
    if not_numbers:
        for label, state in NOT_NUMBERS:
            steps.append(Step(label, state, Expect(glyph="baseline", tint="baseline")))
    return steps


# ---- phase 0: number bands on the Sensor card and the air quality card ----
SIX = [
    {"color": "emerald"},
    {"at": 10, "color": "cyan"},
    {"at": 20, "color": "sky"},
    {"at": 30, "color": "violet"},
    {"at": 40, "color": "amber"},
    {"at": 50, "color": "rose"},
]
RULES: dict[str, list[dict[str, Any]]] = {
    "one": [{"color": "rose"}],
    "two": [{"color": "emerald"}, {"at": 12, "color": "rose"}],
    "six": SIX,
    "hex": [{"color": "#FFD60A"}, {"at": 100, "color": "#9f1239"}],
    "same": [{"color": "sky"}, {"at": 5, "color": "sky"}, {"at": 10, "color": "amber"}],
    "decimal": [{"color": "emerald"}, {"at": 35.5, "color": "rose"}],
    "negative": [{"color": "sky"}, {"at": -5, "color": "emerald"}, {"at": 0, "color": "rose"}],
}
PRESETS: dict[str, list[dict[str, Any]]] = {
    "pm25": [
        {"color": "emerald"},
        {"at": 9.1, "color": "#FFD60A"},
        {"at": 35.5, "color": "amber"},
        {"at": 55.5, "color": "rose"},
        {"at": 125.5, "color": "violet"},
        {"at": 225.5, "color": "#9F1239"},
    ],
    "battery": [{"color": "rose"}, {"at": 21, "color": "#FFD60A"}, {"at": 41, "color": "emerald"}],
    "co2": [{"color": "emerald"}, {"at": 1000, "color": "#FFD60A"}, {"at": 1500, "color": "rose"}],
    "temperature": [
        {"color": "violet"},
        {"at": 0, "color": "sky"},
        {"at": 16, "color": "emerald"},
        {"at": 24, "color": "amber"},
        {"at": 30, "color": "rose"},
    ],
    "worse_up": [{"color": "emerald"}, {"at": 50, "color": "amber"}, {"at": 80, "color": "rose"}],
    "worse_down": [{"color": "rose"}, {"at": 20, "color": "amber"}, {"at": 50, "color": "emerald"}],
}

# (entity id, attributes). Virtual entities written straight into the state machine.
NUMERIC_ENTITIES: dict[str, dict[str, Any]] = {
    "sensor.e2e_temp_c": {"device_class": "temperature", "unit_of_measurement": "°C"},
    "sensor.e2e_temp_f": {"device_class": "temperature", "unit_of_measurement": "°F"},
    "sensor.e2e_humidity": {"device_class": "humidity", "unit_of_measurement": "%"},
    "sensor.e2e_pressure": {"device_class": "pressure", "unit_of_measurement": "hPa"},
    "sensor.e2e_illuminance": {"device_class": "illuminance", "unit_of_measurement": "lx"},
    "sensor.e2e_power": {"device_class": "power", "unit_of_measurement": "W"},
    "sensor.e2e_energy": {"device_class": "energy", "unit_of_measurement": "kWh", "state_class": "total_increasing"},
    "sensor.e2e_battery": {"device_class": "battery", "unit_of_measurement": "%"},
    "sensor.e2e_co2": {"device_class": "carbon_dioxide", "unit_of_measurement": "ppm"},
    "sensor.e2e_pm25": {"device_class": "pm25", "unit_of_measurement": "µg/m³"},
    "sensor.e2e_pm10": {"device_class": "pm10", "unit_of_measurement": "µg/m³"},
    "sensor.e2e_aqi": {"device_class": "aqi"},
    "sensor.e2e_wind": {"device_class": "wind_speed", "unit_of_measurement": "km/h"},
    "sensor.e2e_rain": {"device_class": "precipitation", "unit_of_measurement": "mm"},
    "sensor.e2e_moisture": {"device_class": "moisture", "unit_of_measurement": "%"},
    "sensor.e2e_plain_unit": {"unit_of_measurement": "units"},
    "sensor.e2e_plain": {},
    "number.e2e_number": {"min": -50, "max": 2000000, "step": 0.1, "mode": "box", "unit_of_measurement": "°C"},
    "input_number.e2e_input": {"min": -50, "max": 2000000, "step": 0.1, "mode": "box", "unit_of_measurement": "W"},
    "air_quality.e2e_air": {"particulate_matter_2_5": 14, "particulate_matter_10": 23, "nitrogen_oxide": 100, "unit_of_measurement": "µg/m³"},
}
FULL_SWEEP = ("sensor.e2e_battery", "sensor.e2e_pm25", "number.e2e_number")


def _slot(size: str, title: str, colors: dict[str, Any] | None, **extra: Any) -> dict[str, Any]:
    slot: dict[str, Any] = {"widget_type": "sensor", "size": size, "title": title}
    if colors is not None:
        slot["colors"] = colors
    slot.update(extra)
    return slot


def _case(entity: str, rule: str, size: str, tint: bool, steps: list[Step], group: str, bands: list[dict[str, Any]]) -> Case:
    short = entity.split(".")[1].replace("e2e_", "")
    colors: dict[str, Any] = {"bands": bands}
    if tint:
        colors["tint"] = True
    cid = f"p0.{short}.{rule}.{size}.{'tint' if tint else 'plain'}"
    return Case(cid, group, entity, NUMERIC_ENTITIES[entity], _slot(size, short, colors), steps)


PRESET_ENTITIES = ("sensor.e2e_battery", "sensor.e2e_pm25", "sensor.e2e_co2", "number.e2e_number")


def phase0(tier: str = "full") -> list[Case]:
    cases: list[Case] = []
    for entity in NUMERIC_ENTITIES:
        group = f"{entity.split('.')[0]}: {entity.split('.')[1].replace('e2e_', '')}"
        if tier == "smoke":
            plan = [("two", "medium", False), ("two", "medium", True)]
        elif entity in FULL_SWEEP:
            # the two main rules at every size, with and without a tint; the others at medium size
            plan = [(r, sz, t) for r in ("two", "six") for sz in SIZES for t in (False, True)]
            plan += [(r, "medium", False) for r in RULES if r not in ("two", "six")]
        else:
            plan = [("two", "medium", False), ("two", "medium", True)]
        for rule, size, tint in plan:
            bands = RULES[rule]
            full = entity in FULL_SWEEP and tier == "full"
            steps = numeric_steps(
                bands, tint, edges=full and rule == "two" and size == "medium" and not tint, not_numbers=rule == "two" and size == "medium"
            )
            cases.append(_case(entity, rule, size, tint, steps, group, bands))
        if tier == "full" and entity in PRESET_ENTITIES:
            for pname, bands in PRESETS.items():
                steps = numeric_steps(bands, False, edges=False, not_numbers=False)
                cases.append(_case(entity, "preset-" + pname, "medium", False, steps, group, bands))
    if tier == "full":
        cases += _accent_and_builtin()
    return cases


def _accent_and_builtin() -> list[Case]:
    out: list[Case] = []
    bands = RULES["two"]
    for accent in ("violet", "#FF6600"):
        slot = _slot("medium", "accent", {"bands": bands}, accent=accent)
        steps = [Step("below", "5", Expect("emerald", False)), Step("above", "50", Expect("rose", False))]
        out.append(Case(f"p0.accent-wins.{accent.strip('#')}", "accent plus rule: the rule wins", "sensor.e2e_battery", NUMERIC_ENTITIES["sensor.e2e_battery"], slot, steps))
    # the built-in colours, with no rule: they are what a rule overrides and what comes back without one
    for entity, rows in (
        ("sensor.e2e_battery", [("low", "15", "rose"), ("ok", "80", "emerald")]),
        ("sensor.e2e_co2", [("high", "1500", "rose"), ("ok", "500", "emerald")]),
    ):
        steps = [Step(label, state, Expect(colour, None)) for label, state, colour in rows]
        short = entity.split(".")[1]
        out.append(Case(f"p0.builtin.{short}", "built-in colours without a rule", entity, NUMERIC_ENTITIES[entity], _slot("medium", short, None), steps))
    return out


# ---- phase 1: a colour per state, on the Sensor card ----
BINARY_CLASSES = (
    "battery battery_charging carbon_monoxide cold connectivity door garage_door gas heat light lock moisture motion moving "
    "occupancy opening plug power presence problem running safety smoke sound tamper update vibration window"
).split()
PAIRS = [("rose", "emerald"), ("sky", "amber"), ("violet", "cyan"), ("#FFD60A", "#9F1239"), ("amber", "sky"), ("emerald", "rose")]


def _state_case(cid: str, group: str, entity: str, attrs: dict[str, Any], size: str, colors: dict[str, Any], steps: list[Step]) -> Case:
    slot = {"widget_type": "sensor", "size": size, "title": entity.split(".")[1].replace("e2e_", ""), "colors": colors}
    return Case(cid, group, entity, attrs, slot, steps)


def _on_off(on: str, off: str, tint: bool) -> list[Step]:
    return [
        Step("on", "on", Expect(on, tint)),
        Step("off", "off", Expect(off, tint)),
        Step("unavailable", "unavailable", Expect("baseline", "baseline")),
        Step("unknown", "unknown", Expect("baseline", "baseline")),
    ]


def phase1(tier: str = "full") -> list[Case]:
    cases: list[Case] = []
    smoke = tier == "smoke"
    binaries = {f"binary_sensor.e2e_{dc}": {"device_class": dc} for dc in BINARY_CLASSES}
    binaries["binary_sensor.e2e_plain"] = {}
    if smoke:
        binaries = {k: v for k, v in binaries.items() if k.endswith(("_door", "_plain"))}
    full_sizes = {"binary_sensor.e2e_door", "binary_sensor.e2e_plain"}
    for i, (entity, attrs) in enumerate(binaries.items()):
        on, off = PAIRS[i % len(PAIRS)]
        group = f"binary_sensor: {attrs.get('device_class', 'no device class')}"
        sizes = SIZES if (entity in full_sizes and not smoke) else ("medium",)
        for size in sizes:
            for tint in (False, True):
                steps = _on_off(on, off, tint)
                cases.append(_state_case(f"p1.{entity.split('.')[1]}.{size}.{'tint' if tint else 'plain'}", group, entity, attrs, size, _colors({"on": on, "off": off}, tint), steps))
        if not smoke:
            # only one of the two states set: the other keeps the card's own colour
            steps = [Step("on", "on", Expect(on, False)), Step("off", "off", Expect("baseline", "baseline"))]
            cases.append(_state_case(f"p1.{entity.split('.')[1]}.only-on", group, entity, attrs, "medium", _colors({"on": on}, False), steps))
    for domain, label, attrs in (
        ("input_boolean", "input_boolean", {}),
        ("siren", "siren", {"available_tones": ["alarm"]}),
        ("remote", "remote", {}),
    ):
        entity = f"{domain}.e2e_{domain}"
        for size in (("medium",) if smoke else SIZES):
            for tint in (False, True):
                cases.append(_state_case(f"p1.{domain}.{size}.{'tint' if tint else 'plain'}", label, entity, attrs, size, _colors({"on": "rose", "off": "sky"}, tint), _on_off("rose", "sky", tint)))
    # update: on, off and installing (on with in_progress)
    upd = {"title": "Core", "installed_version": "1.0", "latest_version": "1.1"}
    for size in (("medium",) if smoke else SIZES):
        for tint in (False, True):
            steps = [
                Step("available", "on", Expect("amber", tint), attrs=dict(upd, in_progress=False)),
                Step("up-to-date", "off", Expect("emerald", tint), attrs=dict(upd, in_progress=False)),
                Step("installing", "on", Expect("violet", tint), attrs=dict(upd, in_progress=True)),
                Step("unavailable", "unavailable", Expect("baseline", "baseline"), attrs=upd),
            ]
            cases.append(_state_case(f"p1.update.{size}.{'tint' if tint else 'plain'}", "update", "update.e2e_update", upd, size, _colors({"on": "amber", "off": "emerald", "installing": "violet"}, tint), steps))
    # an enum sensor: a colour per option, and an option with no entry keeps the card's colour
    enum = {"device_class": "enum", "options": ["charging", "idle", "full"]}
    for size in (("medium",) if smoke else SIZES):
        for tint in (False, True):
            steps = [
                Step("charging", "charging", Expect("rose", tint)),
                Step("idle", "idle", Expect("sky", tint)),
                Step("no-entry", "full", Expect("baseline", "baseline")),
                Step("unavailable", "unavailable", Expect("baseline", "baseline")),
                Step("unknown", "unknown", Expect("baseline", "baseline")),
            ]
            cases.append(_state_case(f"p1.enum.{size}.{'tint' if tint else 'plain'}", "sensor: enum options", "sensor.e2e_enum", enum, size, _colors({"charging": "rose", "idle": "sky"}, tint), steps))
    return cases


# Colours far in hue from every built-in colour of every card, so a built-in is never mistaken for a chosen one.
PALETTE = ("#FF00AA", "#AAFF00", "#0033FF", "#FF5500")

CAL = {"message": "Meeting", "start_time": "2026-11-23 12:00:00", "end_time": "2026-11-23 13:00:00", "all_day": False}
# domain: (entity attributes, [(state the entity is put in, the key the colour is saved under)])
OWN_CARDS: dict[str, tuple[dict[str, Any], list[tuple[str, str]]]] = {
    "lock": ({}, [(k, k) for k in ("locked", "unlocked", "locking", "unlocking", "jammed", "open", "opening")]),
    "cover": ({"device_class": "garage"}, [(k, k) for k in ("open", "closed", "opening", "closing")]),
    "valve": ({"device_class": "water", "reports_position": False}, [(k, k) for k in ("open", "closed", "opening", "closing")]),
    "alarm_control_panel": ({"code_format": None}, [(k, k) for k in ("disarmed", "armed_home", "armed_away", "armed_night", "armed_vacation", "armed_custom_bypass", "pending", "arming", "disarming", "triggered")]),
    "vacuum": ({"battery_level": 80}, [(k, k) for k in ("cleaning", "docked", "idle", "paused", "returning", "error")]),
    "lawn_mower": ({}, [(k, k) for k in ("mowing", "docked", "paused", "returning", "error")]),
    "media_player": ({"media_title": "Song", "volume_level": 0.4}, [(k, k) for k in ("playing", "paused", "idle", "buffering", "on", "standby", "off")]),
    "person": ({}, [("home", "home"), ("not_home", "not_home"), ("Work", "other")]),
    "device_tracker": ({"source_type": "gps"}, [("home", "home"), ("not_home", "not_home"), ("Gym", "other")]),
    "camera": ({"entity_picture": ""}, [(k, k) for k in ("idle", "recording", "streaming")]),
    "calendar": (CAL, [("on", "on"), ("off", "off")]),
}


def _own_card_case(domain: str, size: str) -> Case:
    attrs, states = OWN_CARDS[domain]
    chosen = {key: PALETTE[i] for i, (_, key) in enumerate(states[: len(PALETTE)])}
    steps = []
    for value, key in states:
        if key in chosen:
            steps.append(Step(key, value, Expect(where=chosen[key])))
        else:
            steps.append(Step(key, value, Expect(absent=tuple(chosen.values()))))
    steps.append(Step("unavailable", "unavailable", Expect(absent=tuple(chosen.values()))))
    steps.append(Step("unknown", "unknown", Expect(absent=tuple(chosen.values()))))
    entity = f"{domain}.e2e_{domain}"
    return _state_case(f"p2.{domain}.{size}", f"{domain} card", entity, attrs, size, _colors(chosen, False), steps)


def phase2(tier: str = "full") -> list[Case]:
    """The cards of their own take the colour of a state as their accent (no separate tint)."""
    sizes = ("medium",) if tier == "smoke" else SIZES
    return [_own_card_case(d, size) for d in OWN_CARDS for size in sizes]


# domain: (entity state, base attributes, [(reading, first threshold, second threshold)], [(state key, value, attrs)])
READINGS: dict[str, tuple[str, dict[str, Any], list[tuple[str, float, float]], list[tuple[str, str, dict[str, Any]]]]] = {
    "climate": (
        "heat",
        {"hvac_modes": ["off", "heat", "cool"], "current_temperature": 20, "temperature": 21, "hvac_action": "idle"},
        [("current_temperature", 18, 26), ("temperature", 19, 24)],
        [("heating", "heat", {"hvac_action": "heating"}), ("cooling", "cool", {"hvac_action": "cooling"}), ("idle", "heat", {"hvac_action": "idle"}), ("cool", "cool", {"hvac_action": ""}), ("off", "off", {"hvac_action": "off"})],
    ),
    "fan": ("on", {"percentage": 50}, [("percentage", 30, 70)], [("on", "on", {}), ("off", "off", {})]),
    "humidifier": (
        "on",
        {"current_humidity": 45, "humidity": 50, "action": "idle"},
        [("current_humidity", 30, 60), ("humidity", 40, 55)],
        [("humidifying", "on", {"action": "humidifying"}), ("drying", "on", {"action": "drying"}), ("idle", "on", {"action": "idle"}), ("off", "off", {"action": "off"})],
    ),
    "water_heater": (
        "eco",
        {"current_temperature": 45, "temperature": 50, "operation_list": ["eco", "performance", "off"], "operation_mode": "eco"},
        [("current_temperature", 40, 55), ("temperature", 45, 60)],
        [("eco", "eco", {"operation_mode": "eco"}), ("performance", "performance", {"operation_mode": "performance"}), ("off", "off", {"operation_mode": "off"})],
    ),
    "cover": ("open", {"device_class": "garage", "current_position": 50}, [("current_position", 20, 80)], []),
    "valve": ("open", {"device_class": "water", "reports_position": True, "current_position": 50}, [("current_position", 20, 80)], []),
    "air_quality": ("5", {"particulate_matter_2_5": 5, "carbon_dioxide": 600}, [("carbon_dioxide", 800, 1500)], []),
}


def _reading_case(domain: str, size: str, reading: str, t1: float, t2: float) -> Case:
    state, base, _, _ = READINGS[domain]
    bands = [{"color": PALETTE[0]}, {"at": t1, "color": PALETTE[1]}, {"at": t2, "color": PALETTE[2]}]
    colors = {"bands": bands, "source": reading}
    every = PALETTE[:3]

    def step(label: str, value: float | None, want: int | None) -> Step:
        attrs = dict(base)
        if value is None:
            attrs.pop(reading, None)
        else:
            attrs[reading] = value
        if want is None:
            return Step(label, state, Expect(absent=every), attrs=attrs)
        return Step(label, state, Expect(where=PALETTE[want], absent=tuple(c for i, c in enumerate(every) if i != want)), attrs=attrs)

    steps = [
        step("below-first", t1 - 10, 0),
        step("just-below", t1 - 0.5, 0),
        step("at-first", t1, 1),
        step("between", (t1 + t2) / 2, 1),
        step("at-second", t2, 2),
        step("above-last", t2 + 10, 2),
        step("reading-missing", None, None),
    ]
    steps.append(Step("unavailable", "unavailable", Expect(absent=every), attrs=dict(base)))
    entity = f"{domain}.e2e_{domain}"
    c = _state_case(f"p3.{domain}.{reading}.{size}", f"{domain}: bands on {reading}", entity, base, size, colors, steps)
    return c


def _status_case(domain: str, size: str) -> Case | None:
    state, base, _, states = READINGS[domain]
    if not states:
        return None
    chosen = {key: PALETTE[i] for i, (key, _, _) in enumerate(states[: len(PALETTE)])}
    steps = []
    for key, value, attrs in states:
        a = dict(base, **attrs)
        if key in chosen:
            steps.append(Step(key, value, Expect(where=chosen[key]), attrs=a))
        else:
            steps.append(Step(key, value, Expect(absent=tuple(chosen.values())), attrs=a))
    steps.append(Step("unavailable", "unavailable", Expect(absent=tuple(chosen.values())), attrs=dict(base, **states[0][2])))
    entity = f"{domain}.e2e_{domain}"
    return _state_case(f"p3.{domain}.states.{size}", f"{domain}: colour per state", entity, base, size, _colors(chosen, False), steps)


def phase3(tier: str = "full") -> list[Case]:
    """Bands on another reading (kind C), and the colour of a state, on the cards that show a number beside a status."""
    cases: list[Case] = []
    sizes = ("medium",) if tier == "smoke" else SIZES
    for domain, (_, _, readings, _) in READINGS.items():
        for size in sizes:
            for reading, t1, t2 in readings[: 1 if tier == "smoke" else len(readings)]:
                cases.append(_reading_case(domain, size, reading, t1, t2))
            sc = _status_case(domain, size)
            if sc:
                cases.append(sc)
    return cases


ACCENTS = ("amber", "sky", "emerald", "rose", "violet", "cyan", "#FF00AA")


def phase4(tier: str = "full") -> list[Case]:
    """geo_location (bands on the distance, a colour per alert level), todo (derived states), weather (accent only)."""
    cases: list[Case] = []
    sizes = ("medium",) if tier == "smoke" else SIZES
    every = PALETTE[:3]
    geo_attrs = {"unit_of_measurement": "km", "source": "dev", "latitude": 45.5, "longitude": -73.6}
    for size in sizes:
        for tint in (False, True):
            tag = "tint" if tint else "plain"
            bands = {"bands": [{"color": PALETTE[0]}, {"at": 10, "color": PALETTE[1]}, {"at": 50, "color": PALETTE[2]}]}
            if tint:
                bands["tint"] = True
            steps = [
                Step("below-first", "4", Expect(where=PALETTE[0], absent=every[1:])),
                Step("at-first", "10", Expect(where=PALETTE[1], absent=(every[0], every[2]))),
                Step("at-second", "50", Expect(where=PALETTE[2], absent=every[:2])),
                Step("above-last", "400", Expect(where=PALETTE[2], absent=every[:2])),
                Step("unavailable", "unavailable", Expect(absent=every)),
                Step("unknown", "unknown", Expect(absent=every)),
            ]
            cases.append(Case(f"p4.geo.bands.{size}.{tag}", "geo_location: bands on the distance", "geo_location.e2e_geo", geo_attrs, {"widget_type": "sensor", "size": size, "title": "geo", "colors": bands}, steps))
            levels = {"Advice": PALETTE[0], "Watch and Act": PALETTE[1], "Emergency Warning": PALETTE[2]}
            colors: dict[str, Any] = {"states": levels}
            if tint:
                colors["tint"] = True
            steps = [Step(name, "12", Expect(where=colour, absent=tuple(c for c in every if c != colour)), attrs=dict(geo_attrs, alert_level=name)) for name, colour in levels.items()]
            steps += [
                Step("level-not-set", "12", Expect(absent=every), attrs=dict(geo_attrs, alert_level="Other")),
                Step("no-level", "12", Expect(absent=every), attrs=dict(geo_attrs)),
                Step("unavailable", "unavailable", Expect(absent=every), attrs=dict(geo_attrs, alert_level="Advice")),
            ]
            cases.append(Case(f"p4.geo.levels.{size}.{tag}", "geo_location: colour per alert level", "geo_location.e2e_geo", geo_attrs, {"widget_type": "sensor", "size": size, "title": "geo", "colors": colors}, steps))
        # a level wins over the bands; with no level the bands apply
        both = {"bands": [{"color": PALETTE[0]}, {"at": 50, "color": PALETTE[1]}], "states": {"Emergency Warning": PALETTE[3]}}
        steps = [
            Step("level-wins", "5", Expect(where=PALETTE[3], absent=PALETTE[:2]), attrs=dict(geo_attrs, alert_level="Emergency Warning")),
            Step("no-level-bands", "5", Expect(where=PALETTE[0], absent=(PALETTE[1], PALETTE[3])), attrs=dict(geo_attrs)),
            Step("no-level-bands-high", "80", Expect(where=PALETTE[1], absent=(PALETTE[0], PALETTE[3])), attrs=dict(geo_attrs)),
        ]
        cases.append(Case(f"p4.geo.both.{size}", "geo_location: level and bands", "geo_location.e2e_geo", geo_attrs, {"widget_type": "sensor", "size": size, "title": "geo", "colors": both}, steps))
        # todo: the real lists of the dev Home Assistant, only read. Shopping list has no due date (open); chores has overdue items.
        for entity, key, other, label in (("todo.shopping_list", "open", "overdue", "open"), ("todo.chores", "overdue", "open", "overdue")):
            steps = [Step(label, "", Expect(where=PALETTE[0], absent=(PALETTE[1],)))]
            slot = {"widget_type": "sensor", "size": size, "title": "todo", "colors": {"states": {key: PALETTE[0], other: PALETTE[1]}}}
            # the colour set for the state the list is in shows, the one for the other state does not
            cases.append(Case(f"p4.todo.{label}.{size}", f"todo: {label}", entity, {}, slot, steps, real=True))
        # a weather card keeps only the accent: every accent, in two conditions
        for accent in ACCENTS:
            wsteps = [
                Step("sunny", "sunny", Expect(where=accent), attrs={"temperature": 21, "humidity": 40, "temperature_unit": "°C"}),
                Step("rainy", "rainy", Expect(where=accent), attrs={"temperature": 12, "humidity": 80, "temperature_unit": "°C"}),
            ]
            slot = {"widget_type": "sensor", "size": size, "title": "weather", "accent": accent}
            cases.append(Case(f"p4.weather.{accent.lstrip('#')}.{size}", "weather: accent only", "weather.e2e_weather", {"temperature": 21, "temperature_unit": "°C"}, slot, wsteps))
    return cases


def _colors(states: dict[str, str], tint: bool) -> dict[str, Any]:
    c: dict[str, Any] = {"states": states}
    if tint:
        c["tint"] = True
    return c


def for_phase(phase: int, tier: str) -> list[Case]:
    """The cases of a run: the phase itself at `tier`, and the smoke tier of every earlier phase."""
    cases = list(globals()[f"phase{phase}"](tier))
    if tier == "full":
        for earlier in range(phase):
            cases += globals()[f"phase{earlier}"]("smoke")
    return cases
