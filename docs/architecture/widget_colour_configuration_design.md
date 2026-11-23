# Design: colour configuration for every widget type

**Status (2026-11-23): a design. Only kind A (number bands, §3) is built, on the Sensor card and the air
quality card.** The rest is what has to be built, in what order, and what was decided. **Every phase ends
with an end-to-end test run and a report with every picture it generated (§12); a phase is not finished
until that report exists.** The tests and the report are owned by
[`widget_colour_rules_e2e_test_plan.md`](widget_colour_rules_e2e_test_plan.md).

Related, and owners of what this document builds on:
[`web_api_and_ha_integration.md`](web_api_and_ha_integration.md) (the widget dialog and the saved format),
the [Flutter UI README](../../src/ui/mixpad_flutter_gui/README.md#pages) (how the screen applies a rule), and
[`lcd_ui_process_and_widget_preview.md`](lcd_ui_process_and_widget_preview.md) (the preview).

## 1. Goal

Today a widget's colour comes from the card's built-in logic (a Sensor card has a few hard-coded thresholds,
each domain card has fixed status colours) or from one accent chosen by the person. Both are wrong for
somebody: thresholds depend on the region and the sensor, and "open" is bad on a door and fine on a vent.

The goal: **every entity a person can place can have its colours set, with the choices that make sense for
its domain and device class**, and a widget without a setting looks exactly as it does now.

**Not a goal:** free-form conditions ("if the name contains..."), colours that depend on another entity,
conditions combining several readings, animation, and changing the words on the cards.

## 2. Decisions already taken (2026-11-23)

1. **A binary sensor has one colour per state**, not a good-or-bad choice, because the two states are not
   symmetric (an open door is bad, a connected sensor being on is good).
2. **`unavailable` and `unknown` stay grey**, and are not configurable. An outage must not be dressed up.
3. **The colour goes on the icon and the value, with an optional tint of the card**, for every kind, so the
   kinds behave alike.
4. **Kind C is kept** (bands on another reading of a card whose headline is a status).
5. **Weather gets no colour rules at all**: no bands, no colour per condition. It keeps only the accent
   a person can already choose.
6. **Contrast is warned about** in the dialog (§9), never enforced.
7. **Each phase is tested end to end, with a report** (§12).

## 3. Four kinds of configuration

| Kind | The person sets | Applies to |
| :--- | :--- | :--- |
| **A. Number bands** (built) | Thresholds, and a colour per band | An entity whose state is a number |
| **B. Colour per state** | One colour for each state the domain can have; each starts as today's built-in colour | A fixed or small set of states |
| **C. Bands on another reading** | Bands (as in A), and which number they follow: the state or a named attribute | A card whose headline is a status but that also shows a number |
| **D. None** | Nothing | Free text and moments, where a colour would mean nothing |

Why C exists: a climate entity's state is `heat`, a word; its 21.5 °C is the attribute `current_temperature`.
Bands on the state would never match. C lets the person colour the temperature, the fan's speed, a cover's
position, a humidifier's humidity, a water heater's temperature or a valve's position, while B keeps
colouring the status.

## 4. The saved format

`colors` stays one optional object on a widget slot, and grows two optional members. **Every widget saved so
far stays valid and means what it did.**

```json
"colors": {
  "bands":  [ {"color": "emerald"}, {"at": 18, "color": "sky"}, {"at": 26, "color": "amber"} ],
  "source": "current_temperature",
  "states": { "heat": "amber", "cool": "sky", "off": "#64748B" },
  "tint":   true
}
```

| Member | Meaning |
| :--- | :--- |
| `bands` | As built: the first has no `at`, later ones have a strictly increasing `at`, at most 6, each colour an accent name or `#RRGGBB` |
| `source` | New, optional. What the bands follow: `"state"` (the default, and what every saved widget means) or the key of a numeric reading the domain's catalogue lists (§5). Only valid with `bands` |
| `states` | New, optional. A map from a state key to a colour. Keys must be ones the domain's catalogue lists. `unavailable` and `unknown` are refused. At most 16 entries |
| `tint` | As built: the card's outline and background take the colour too |

A widget may have `bands`, `states`, or both. A `colors` object with neither is refused. As now, the accent
is saved as Auto while any colour setting is on.

### Which colour wins

For a card, the state of the entity decides first:

1. **`unavailable`, `unknown`, or a reading that is not a number: the built-in grey or the card's own
   colours.** Nothing else applies.
2. **Colour of the icon and the status** comes from `states` when the current state has an entry, else the
   card's built-in colour for it.
3. **Colour of the number** comes from `bands` when the number is readable (from `source`), else it follows
   the icon.
4. **The tint** takes the colour of the icon (rule 2); when the card has no `states` entry and only `bands`,
   it takes the band's colour.

For a kind A entity (the state is the number) there are no statuses, so `bands` colour the icon and the value
exactly as now.

## 5. The catalogue: one place for what can be coloured

The dialog has to know, per domain and device class, which states exist, what to call them and which numbers
a card has. **That list is written once**, in a Go package that the configuration daemon (to validate) and
`mixpad_webd` (to serve it to the dialog) both use, and not repeated in the page's HTML. The dialog fetches
it (`GET /api/ha/colour-catalogue`); nothing in the page names a state.

One row per domain (and per device class where it matters):

```
domain:    "binary_sensor", device class "door"
kind:      B
states:    on  -> "Open"      off -> "Closed"
readings:  (none)
```

Two limits follow from where each part runs:

- The configuration daemon sees only the entity id, so it validates by **domain** (a state key must be in
  the domain's list; for `sensor` with an enum device class and for `select` the keys are free, within a
  length and character limit). The device class decides the **words** in the dialog, not what is valid.
- The dialog shows what each state looks like **by drawing the preview**, not by knowing the built-in colours:
  the built-in colours stay in the card code, and "Default" in a state's menu means "leave it to the card".

The words are Home Assistant's own names for a device class's states; the words on the cards do not change.

## 6. Domain by domain

States are Home Assistant's. "Readings" are the numbers a card can be coloured by (kind C).

| Domain | Kind | States (B) | Readings (C) |
| :--- | :--- | :--- | :--- |
| `sensor`, numeric | A | | the state |
| `sensor`, enum device class | B | the entity's `options` | |
| `sensor`, timestamp or text | D | | |
| `binary_sensor` | B | `on`, `off`, worded by device class (§7) | |
| `input_boolean`, `siren`, `remote` | B | `on`, `off` | |
| `calendar` | B | `on` (an event is happening), `off` (its own card, so it is done with the multi-state cards) | |
| `update` | B | `on`, `off`, `installing` | |
| `lock` | B | locked, unlocked, locking, unlocking, jammed, open, opening | |
| `cover` | B + C | open, closed, opening, closing | `current_position` |
| `valve` | B + C | open, closed, opening, closing | `current_position` |
| `alarm_control_panel` | B | disarmed, armed_home, armed_away, armed_night, armed_vacation, armed_custom_bypass, pending, arming, disarming, triggered | |
| `vacuum` | B | cleaning, docked, idle, paused, returning, error | |
| `lawn_mower` | B | mowing, docked, paused, returning, error | |
| `media_player` | B | playing, paused, idle, buffering, on, standby, off | |
| `person`, `device_tracker` | B | home, not_home, and `other` for any other zone | |
| `camera` | B | idle, recording, streaming | |
| `fan` | B + C | on, off | `percentage` |
| `humidifier` | B + C | the action (humidifying, drying, idle, off) | `current_humidity`, `humidity` (the target) |
| `water_heater` | B + C | the operation modes and off | `current_temperature`, `temperature` |
| `climate` | B + C | the action (`hvac_action`: heating, cooling, drying, fan, idle, off) | `current_temperature`, `temperature` |
| `weather` | D (accent only) | | |
| `air_quality` | A + C | | the state (PM2.5) and each reading the entity reports |
| `number`, `input_number` | A | | the state |
| `geo_location` | A + B | the alert level | the state (the distance) |
| `todo` | B | three derived states: `open` (items left, not overdue), `overdue`, `done` (list complete) | |
| `select`, `input_select`, `text`, `input_text` | D | | |
| `date`, `time`, `datetime`, `input_datetime`, `button`, `input_button`, `event`, `image` | D | | |

## 7. Binary sensors

HA gives each device class its own wording for `on` and `off`. The dialog shows it next to the colour choice,
so the person colours "Open" and "Closed", not "on" and "off":

| Device class | `on` | `off` |
| :--- | :--- | :--- |
| battery | Low | Normal |
| battery_charging | Charging | Not charging |
| carbon_monoxide, gas, smoke, sound, vibration, motion, occupancy | Detected | Clear |
| cold | Cold | Normal |
| connectivity | Connected | Disconnected |
| door, garage_door, opening, window | Open | Closed |
| heat | Hot | Normal |
| light | Light detected | No light |
| lock | Unlocked | Locked |
| moisture | Wet | Dry |
| moving | Moving | Not moving |
| plug | Plugged in | Unplugged |
| power | Power detected | No power |
| presence | Home | Away |
| problem | Problem | OK |
| running | Running | Not running |
| safety | Unsafe | Safe |
| tamper | Tampering detected | Clear |
| update | Update available | Up to date |
| (none) | On | Off |

## 8. The screen

Each domain card gets the same small change: it asks `slot.colors` for the colour of the current state and
reading, and falls back to what it does today. **A widget without `colors` is drawn by the old code path
unchanged.** The 17 domain cards differ in layout and in where their colours are used, so each is checked on
its own. The generic Sensor card gets the state table for `binary_sensor`, `update`, `siren`, `remote`,
`input_boolean` and the enum sensor.

**Cards of their own (step 2, decided while building it).** Each of these cards already derives its icon, its status
text and its outline from one status colour, and takes a chosen accent in its place. So the colour of a state is
handed to the card **as its accent** (`hasCustomAccent`), and the card draws it as it draws an accent: no card needed
new colour code. The consequence is that these cards have **no separate tint option**: their tint is whatever the card
does for an accent. The catalogue marks them `no_tint`, the dialog hides the checkbox and the validator refuses
`tint: true` on them. The cover paints its colour as the fill behind the text, the lock and the others on the icon and
status line, which is why the end-to-end test looks for the colour anywhere on the card.

**Bands on another reading (step 3, decided while building it).** The same mechanism: the colour a card is given, by
the bands of the reading in `source` or by the state, becomes the card's accent, so the icon, the status and the number
take it together (the earlier idea of colouring the number apart from the icon, in §4 rules 2 to 4, is not built: it
would need new colour code in every card). **When the reading is a number the bands win, otherwise the colour of the
state is used**, and a card with neither keeps its own colours. `source` is required on a domain whose state is not a
number (`climate`, `fan`, `humidifier`, `water_heater`, `cover`, `valve`), and is `state` or an attribute of
`air_quality`. A `climate` and a `humidifier` are coloured by what they are doing (`hvac_action`, `action`) when they
report it, else by their mode or state; `unavailable` and `unknown` are never coloured. These cards have no separate tint
either (`no_tint`); the air quality card keeps its own tint option.

**The special ones (step 4, decided while building it).** A `geo_location` is drawn by the Sensor card and its state is
the distance, so bands on the state and the `tint` option work as they do for any number; a colour per alert level is
added, keyed by the level as the feed writes it (a word that feeds differ in, so the keys are free text, the dialog offers
the level the entity reports now and lets the person type others). **A level that has a colour wins over the bands; with
no level, or one with no colour, the bands on the distance apply.** A `todo` list has three derived states (`open`,
`overdue`, `done`, from the items and the clock, not Home Assistant states) and, like the other cards of their own,
takes the colour as its accent, with no separate tint and no bands. `weather` keeps only its accent, and a widget of it
with `colors` is refused.

## 9. The dialog

The colour section is chosen by the entity's domain, from the catalogue:

- **A:** the bands editor, as built.
- **B:** a table with one row per state: its wording, a swatch, a colour menu ("Default", then the colours).
- **C:** a "Colour the number by" menu (the card's readings, or "the state") above the bands editor, where
  the domain has readings.
- **D:** no section.
- The tint option is shared. The preview shows the effect, as now.

The dialog never closes by a click outside it, and the accent is hidden and saved as Auto while any colour
setting is on (both already built).

## 10. Order of work

1. **The format and the catalogue.** Add `source` and `states` to the validator, build the catalogue package
   and its endpoint, teach the dialog the B table. First users, all drawn by the Sensor card: `binary_sensor`,
   `input_boolean`, `siren`, `remote`, `update` and the enum `sensor`. (`calendar` has a card of its own, so it
   moves to step 2.)
2. **The cards of their own:** `calendar`, `lock`, `cover`, `valve`, `alarm_control_panel`, `vacuum`,
   `lawn_mower`, `media_player`, `person`, `camera`.
3. **Bands on another reading (C)** for `climate`, `fan`, `humidifier`, `water_heater`, `cover`, `valve` and
   `air_quality`.
4. **The special ones:** `geo_location` and `todo` (weather has no colour rules).

Each step is a working feature on its own: validator, screen, dialog and docs together, and tested before
the next. Between steps nothing is half-built, because a widget with a setting its card does not yet follow
is refused by the validator.

## 11. Decisions on the open questions (2026-11-23)

- **`climate` follows the action** (`hvac_action`: what it is doing now), not the mode. A climate entity that
  reports no action is coloured by its mode, and the dialog says which it is following.
- **`weather` has no colour rules of any kind** (no bands on its numbers, no colour per condition). It keeps the accent a person can already choose.
- **`person` zones:** `home`, `not_home` and one colour, `other`, for every other zone.
- **`todo` is a colour per state, not bands.** The states are derived from the list, not Home Assistant
  states: `open` (items left, none overdue), `overdue` (at least one overdue item) and `done` (list
  complete). Today's colours are the defaults, and the badges on the items keep theirs.
- **Enum sensors:** the keys come from the entity when the person edits. A key that has since disappeared is
  kept and ignored; an option that appears later has no entry and is drawn in the card's own colour (grey).
- **Contrast:** warned about, not enforced (decided). The dialog shows a small warning beside a colour that
  would be hard to read on the card (a contrast ratio below 3:1 against the card's `#161616` background), and
  still lets it be chosen. The preview shows the result.

## 12. Testing: every phase, with a report

Each phase in §10 ends with an **end-to-end run on the device and the dev Home Assistant**, defined in
[`widget_colour_rules_e2e_test_plan.md`](widget_colour_rules_e2e_test_plan.md), and with a **report that
contains every picture the run generated** (the preview of each scenario). The report is what the owner
reviews. A phase is finished when:

1. the unit tests and the linters pass (`scripts/test.sh`, `scripts/lint.sh`);
2. the phase's end-to-end run has been executed on a device running the build under test;
3. its report exists, with every scenario's picture, the expected and the measured colour, and the verdict;
4. every failure is either fixed (and gets a unit test so it cannot return) or explained.

The next phase does not start before that. The report of each phase also re-runs the earlier phases'
scenarios, so a later change cannot break an earlier one unnoticed.
