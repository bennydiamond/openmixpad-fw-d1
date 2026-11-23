#!/usr/bin/env python3
"""Prints Home Assistant's words (English, or the language given as the argument) for the states the device's cards word, as flat JSON (to stdout).

Run in the Home Assistant image (scripts/i18n.sh does): it reads the English translation files of the pinned release
and keeps the keys the device looks up, under Home Assistant's own key names:

  component.<domain>.entity_component.<device_class or _>.state.<state>
  component.<domain>.entity_component._.state_attributes.<attribute>.state.<value>

This is the device's permanent English fallback (docs/architecture/localisation_design.md, layer 0): a copy, never typed.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

import homeassistant

# The domains the device draws (a card of their own, or the Sensor card).
DOMAINS = (
    "alarm_control_panel",
    "binary_sensor",
    "calendar",
    "camera",
    "climate",
    "cover",
    "device_tracker",
    "fan",
    "geo_location",
    "humidifier",
    "image",
    "input_boolean",
    "lawn_mower",
    "lock",
    "media_player",
    "person",
    "remote",
    "sensor",
    "siren",
    "switch",
    "todo",
    "update",
    "vacuum",
    "valve",
    "water_heater",
    "weather",
)

# The attributes whose value is a word a card shows.
WORD_ATTRIBUTES = ("hvac_action", "action")


def main() -> int:
    language = sys.argv[1] if len(sys.argv) > 1 else "en"
    root = Path(homeassistant.__file__).parent / "components"
    out: dict[str, str] = {}
    for domain in DOMAINS:
        path = root / domain / "translations" / f"{language}.json"
        if not path.exists():
            continue
        component = json.loads(path.read_text(encoding="utf-8")).get("entity_component", {})
        for device_class, block in component.items():
            if not isinstance(block, dict):
                continue
            for state, word in (block.get("state") or {}).items():
                if isinstance(word, str):
                    out[f"component.{domain}.entity_component.{device_class}.state.{state}"] = word
            if device_class == "_":
                for attribute in WORD_ATTRIBUTES:
                    values = ((block.get("state_attributes") or {}).get(attribute) or {}).get("state") or {}
                    for value, word in values.items():
                        if isinstance(word, str):
                            out[f"component.{domain}.entity_component._.state_attributes.{attribute}.state.{value}"] = word
    json.dump(dict(sorted(out.items())), sys.stdout, ensure_ascii=False, indent=1)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
