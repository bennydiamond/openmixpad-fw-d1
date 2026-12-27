# Test plan: end-to-end tests of widget colours, phase by phase, with a report

**Status (2026-11-23): the plan being followed.** The widgets and their colour settings are built in the
phases of [`widget_colour_configuration_design.md`](widget_colour_configuration_design.md). **Every phase
ends with the end-to-end run defined here and a report that contains every picture the run generated.** The
owner reviews those reports; a phase is not finished without one (the rule is design §12).

The pieces under test are owned by [`web_api_and_ha_integration.md`](web_api_and_ha_integration.md) (the
dialog and the saved format), the [Flutter UI README](../../src/ui/mixpad_flutter_gui/README.md#pages) (how the
screen applies a setting) and [`lcd_ui_process_and_widget_preview.md`](lcd_ui_process_and_widget_preview.md)
(the preview these tests read).

## 1. What this adds to the unit tests

Unit tests (`scripts/test.sh`) cover the logic in isolation: band and state lookup, the validator, the
preview endpoint, the dialog's functions in node. They do not run the real chain, which is what this plan
does, on the device and the dev Home Assistant:

```
HA state --> openmixpad integration --> mixpad_webd --> mixpad_uid --> mixpad_gui (device renderer) --> PNG
```

Only an end-to-end run shows the real card code on the real renderer and fonts, the state arriving from Home
Assistant, the allowlist, the preview path, and the cost on the RK3326.

## 2. Setup

- **Home Assistant:** the dev container `mixpad-ha-dev-1` (2026.10.4, pinned in openmixpad-ha's `docker/compose.yaml`).
  Entities are created through its API (template helpers, `input_number`, `input_boolean`) or, for a type the
  API cannot create, in its `configuration.yaml` followed by a restart. States are set with
  `POST /api/states/<entity>`. Entities are exposed to the device by saving the integration's options flow
  (`exposed_entities`). On 2026-11-23 the options flow returned its form and the template helper flow
  started; saving a changed allowlist is verified when phase 1 starts.
- **Device:** the real MixPad, running the build under test. Deploying that build is an explicit step the
  owner has authorised (§9). The preview endpoint writes nothing to the device.
- **Credentials:** the dev HA sign-in documented in the header of openmixpad-ha's `scripts/ha.sh` and the device's web
  password, which the tool reads from the environment (`MIXPAD_WEB_PASSWORD`) and never stores. The access
  tokens live in memory only; neither the report nor any picture contains a secret.
- **Where it lives:** a Python tool under `tools/e2e/colour_rules/` with a wrapper `scripts/e2e-colours.sh`,
  run on demand. It is **not** part of `scripts/test.sh` (it needs the device and the dev HA).
- **Cleanup:** it deletes the entities it created, restores the integration's allowlist, and puts the device's
  pages back as it found them (§9).

## 3. Two views of every scenario, both checked

**Every scenario is judged in two places, and both must be as expected**, not one or the other:

1. **The preview in the configuration dialog:** the PNG the dialog shows (`GET /api/screen/preview`, drawn
   offscreen, 340x640).
2. **The real LCD:** the same widget placed on a real page, the screen turned to that page, and the picture
   taken from the display itself (`GET /api/screen/shot`, the kernel's own capture of the panel, 170x320).

They are checked against the same expected colours, and then **against each other** (the colours of the two
must agree), so a card that is right in the dialog and wrong on the panel (or the other way round) is a
failure. A scenario passes only when both views pass. The report shows the two pictures side by side.

Because the real LCD needs a saved page, the saved widgets are grouped: a page holds three units, so the
test saves a page of up to three widgets once, then drives **only the entity's state** through the values, and
captures both views at each value. Page saves are therefore far fewer than scenarios (the report counts
them), and the panel is captured only after the display is awake and has settled on the page.

### How a result is judged

The expected colour is computed from the **specification**, never from an earlier picture, so a regression
cannot become the new "correct" answer. The picture is the 340x640 PNG of `GET /api/screen/preview`, decoded
with Python's standard library (`zlib`, `struct`); nothing is installed on the host. The card is located by
its outline; then:

| What | How it is checked | Expected |
| :--- | :--- | :--- |
| Icon and value colour | The dominant saturated colour of the glyph pixels inside the card, ignoring anti-aliased edge pixels | The configured colour, within a tolerance per colour |
| Tint on | The flat fill inside the card away from text, and the outline | Fill: the colour at alpha 0.14 over the page; outline: alpha 0.75 |
| Tint off | Same pixels | The plain card: fill `#161616`, outline `#262626` (air quality `#26262A`) |
| No setting, or `unavailable`, `unknown`, not a number | Same pixels | The card's own colours (the grey for an outage) |
| A domain with no setting for this | Whole picture | **Pixel-identical** to the same widget without the setting |

Tolerances are tight enough to tell two neighbouring colours apart and loose enough for anti-aliasing. A
scenario whose colour cannot be measured reliably (a glyph too thin to sample) is marked as **review**, and
a person looks at its picture; the report says so and does not count it as a pass.

## 4. The report

One self-contained **HTML file per phase** plus the data behind it, in `build/e2e/colour_rules/<phase>/`
(not committed; `build/e2e/` is ignored, since a run produces hundreds of pictures):

| File | Contents |
| :--- | :--- |
| `report.html` | The report; it refers to the pictures in `png/` (the folder is the report) |
| `report_single_file.html` | The same with every picture embedded, written when the pictures fit in about 11 MB (so it can be sent as one file) |
| `results.json` | One record per scenario: the widget JSON, the entity's state, the expected and measured colour, the verdict, the picture's name, the render time |
| `png/` | Every picture, named by scenario and view (`<scenario>.preview.png`, `<scenario>.lcd.png`) |

`report.html` has, in this order:

1. **Header:** the phase, the git commit, the build, the device, the HA version, the date.
2. **Summary:** counts of pass, fail and review per group, the timings (§7), and the earlier phases'
   regression counts (the smoke tier of each earlier phase is re-run).
3. **Failures first**, each with its picture, the widget JSON and what was expected.
4. **Every scenario**, grouped by domain and device class, each as a card: the name, the configuration, the
   state, expected against measured colour for **each view**, the verdict and **both pictures side by side**
   (the dialog's preview and the real LCD).
5. **A contact sheet** of one picture per scenario, to scan quickly.
6. **Reading notes:** what is not covered (§8) and anything unusual met during the run.

At the end of the work the owner is given the reports; they can also be published as pages for review.

## 5. The phases

Each phase's run is the **full tier of that phase** plus the **smoke tier of every earlier phase** (a sample of each
of their scenario families, so a later change cannot silently break an earlier one). A full run of every phase
together closes the work. The tiers exist because the full matrix of one phase already takes over an hour on
the device.

### Phase 0: number bands on the Sensor card and the air quality card (built)

Kind A. Entities: `sensor` by device class (temperature in °C and °F, humidity, pressure, illuminance, power,
energy, battery, carbon_dioxide, pm25, pm10, aqi, wind_speed, precipitation, moisture), a plain number with
and without a unit, `number`, `input_number` (with and without a unit, a decimal step, a negative range) and
`air_quality`.

- **Sizes:** 1u, 2u and 3u (each is drawn by its own code path).
- **Rules:** 1, 2 and 6 bands; the five presets; every named colour and custom hex in both cases; the same
  colour twice in a row; tint on and off; accent plus rule (the rule must win).
- **Values**, for every rule and band: on the threshold, just below, just above, the middle, below the first,
  above the last, zero, negative, a decimal, very large, scientific notation.
- **Not numbers:** `unavailable`, `unknown`, empty, `abc`, `NaN`, `inf`: the card's own colours.
- **Built-in colours** (battery, CO₂, PM2.5 and the others) are overridden by a rule and return when it is
  removed.
- **Validation:** every refusal (no bands, seven bands, `at` on the first band, no `at` on a later one, `at`
  not increasing, an empty, `default` or unknown colour, a huge `at`, `colors` on the local light or a
  non-colourable widget, an oversize payload, malformed JSON) and the valid edges (one band, six bands,
  negative and decimal `at`), on the preview endpoint and on saving.
- **Dialog logic** (node): toggle, add, edit, sort, remove, presets, the accent saved as Auto while a rule is
  on and restored when it is off, the colour section offered only for the right entities.

### Phase 1: colour per state, on the Sensor card (design §10 step 1)

`binary_sensor` (**every device class**, both states, in both polarities), `input_boolean`, `siren`, `remote`,
`update` (on, off, installing), and an enum `sensor`. (`calendar` has a card of its own: phase 2.)

- Every state of every entity takes its configured colour; every other state keeps the built-in one.
- `unavailable` and `unknown` stay grey whatever is configured, and **cannot be configured** (refused).
- A new enum option has no entry and is drawn grey; a stale key is kept and ignored.
- Tint on and off, all three sizes, the accent saved as Auto, a device class that has no wording.
- Validation: a state key that the domain does not list is refused; `states` on a domain without kind B is
  refused; both `states` and `bands` together are accepted where the domain supports both; a `colors` object
  with neither is refused; more than 16 entries is refused.
- The dialog: the state table for each entity, with the device class's wording ("Open" and "Closed" for a
  door), "Default" per state, and the **contrast warning** (a colour below 3:1 against `#161616` shows it and
  is still accepted; a good colour shows none), checked with known colours.

### Phase 2: the multi-state cards (design §10 step 2)

`calendar`, `lock`, `cover`, `valve`, `alarm_control_panel`, `vacuum`, `lawn_mower`, `media_player`, `person`
and `device_tracker` (`home`, `not_home`, and a zone as `other`), `camera`: **every state of each**, three sizes,
and the same unavailable and unknown rule. These cards have **no separate tint** (a state colour is the card's
accent), so there is no tint on/off pair. A card paints its colour on the glyph, the fill or the outline, so the
step expects the chosen colour **somewhere on the card** (`Expect.where`), and a state with no colour (and
unavailable, unknown) expects **none of the chosen colours anywhere** (`Expect.absent`); the colours are picked far
in hue from every built-in colour so a built-in cannot pass for a chosen one. The domain cards' own layouts are checked for
overflow or clipping that a different colour could expose (the picture is looked at, not only measured).

### Phase 3: bands on another reading (design §10 step 3)

`climate` (the state key is `hvac_action`, else the mode), `fan`, `humidifier`, `water_heater`, `cover`,
`valve` and `air_quality`: each reading the catalogue lists, bands on it, together with the colours per state
(B and C on one card: the status colours the icon and the card, the bands colour the number). Reading
missing, null or not a number: the card's own colour. A `source` that the domain does not
list is refused. As built, the colour of a band or of a state is the card's accent (design §8), so a step expects
the band's colour somewhere on the card and none of the other bands' colours; each reading is tested just
below, on, between and above its thresholds, with the reading missing, and unavailable.

### Phase 4: `geo_location` and `todo` (design §10 step 4)

`geo_location`: bands on the distance, a colour per alert level, and no level at all. `todo`: the three
derived states (`open`, `overdue`, `done`), driven by changing the list (items added, completed, made
overdue). **`weather` has no colour rules**: a widget of it with `colors` is refused, and its accent still
works (pictures with each accent).

As run: the `todo` states are read from the dev Home Assistant's real lists, never changed (`todo.shopping_list` has no due
date, so it is `open`; `todo.chores` has overdue items, so it is `overdue`); `done` and `unavailable` cannot be produced on a real
list without changing it, so they are covered by the unit tests only. `geo_location` and `weather` use virtual entities.

## 6. Tests in every phase

- **Domains that must ignore a setting:** every domain not yet supported in the phase, with a setting
  injected through the API, must be refused by the validator; where a widget was saved before the phase
  existed, it must draw **pixel-identical** to the same widget without it.
- **The preview pipeline:** a new entity that is on no page is drawn with its state (Home Assistant streams changes only for entities on a page, so after a change the person, and the test, presses *Refresh state from Home Assistant* in the dialog first: `POST /api/ha/request_entities`); an entity that is in
  Home Assistant but not exposed is drawn as unlisted; one that has not been reported returns a picture and
  not an error; several previews in quick succession leave the last one and no stale picture (the 504 and
  the stale-picture guard); `DELETE` removes the picture.
- **The live LCD is untouched:** a real screenshot (`/api/screen/shot`) before and after a run of previews is
  identical, which is the reason the preview is drawn offscreen.
- **Saved widgets** (§9): save a widget with a setting and read it back unchanged; reopen it in the dialog
  and check the setting is there, that turning it off brings the accent back, and that choosing another
  entity drops it; a page of three widgets with three different settings. (Comparing the real LCD with the
  preview is part of every scenario, §3, not a separate test.)
- **Optional:** drive the dialog itself in a headless browser if one can be run in the build container;
  otherwise the dialog stays covered by the node tests.

## 7. Cost on the device

Measured over each phase's run and reported, with a limit agreed afterwards and not judged against one
invented in advance: the render time per preview (median and 95th percentile), the memory of `mixpad_gui`
before and after hundreds of renders (a leak would show as growth), the CPU during a burst, and whether the
live UI stutters meanwhile. Renders run **one at a time**, so the test never competes with itself for the
device's GPU. Because the matrix is large, scenarios are swept fully where code differs (size, entity kind,
domain) and sampled where it does not (the colour choice is shared code); the report states what was sampled.

## 8. What the plan does not cover

- Animation and scrolling text (the preview is one still picture); touch behaviour of the cards (popups,
  long press); translations and unit conversion; other Home Assistant versions (one pinned version only).
- Whether a colour looks good: only the contrast warning is automatic; taste is for the person reading the
  contact sheet.

## 9. Authorisation and safety

The owner's instruction (2026-11-23) is to do the work, run every phase's tests and present the reports.
That covers:

- **Deploying the build under test** to the device with `scripts/deploy.sh go flutter`, once per phase and
  after fixes found by the run (the device must run the build being tested).
- **Creating and deleting entities and changing the allowlist** on the dev Home Assistant (a throwaway
  instance).
- **Temporarily changing the pages on the device**, for the real-LCD view of every scenario and the
  saved-widget tests (the report counts the page saves; each is a small write to the device's flash). The pages (the `ui`
  configuration) are **backed up first, restored at the end** and compared with the backup; if a run is
  interrupted, the next run restores before it starts.

Nothing else on the device is written. A test never changes a setting other than the pages, and never touches
the light's state.

## 10. Exit criteria

A phase passes when: every scenario in its list and in §6 is a pass, or a review that a person confirmed from
its picture; the live LCD was unchanged by the previews; and the report exists with every picture. A failure
is either a bug in the feature (fixed, with a unit test added to `scripts/test.sh`) or a wrong expectation
here (this document is corrected).
