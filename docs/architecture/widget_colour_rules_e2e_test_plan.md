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

- **Home Assistant:** the dev container `mixpad-ha-dev-1` (2026.10.4, pinned in `docker/compose.yaml`).
  Entities are created through its API (template helpers, `input_number`, `input_boolean`) or, for a type the
  API cannot create, in its `configuration.yaml` followed by a restart. States are set with
  `POST /api/states/<entity>`. Entities are exposed to the device by saving the integration's options flow
  (`exposed_entities`). On 2026-11-23 the options flow returned its form and the template helper flow
  started; saving a changed allowlist is verified when phase 1 starts.
- **Device:** the real MixPad, running the build under test. Deploying that build is an explicit step the
  owner has authorised (§9). The preview endpoint writes nothing to the device.
- **Credentials:** the dev HA sign-in documented in the `scripts/ha.sh` header and the device's web
  credentials. The access token lives in memory only; neither the report nor any picture contains a token.
- **Where it lives:** a Python tool under `tools/e2e/colour_rules/` with a wrapper `scripts/e2e-colours.sh`,
  run on demand. It is **not** part of `scripts/test.sh` (it needs the device and the dev HA).
- **Cleanup:** it deletes the entities it created, restores the integration's allowlist, and puts the device's
  pages back as it found them (§9).

## 3. How a result is judged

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
| `report.html` | The report, with every picture embedded, so it can be opened or sent as one file |
| `results.json` | One record per scenario: the widget JSON, the entity's state, the expected and measured colour, the verdict, the picture's name, the render time |
| `png/` | Every picture, named by scenario |

`report.html` has, in this order:

1. **Header:** the phase, the git commit, the build, the device, the HA version, the date.
2. **Summary:** counts of pass, fail and review per group, the timings (§7), and the earlier phases'
   regression counts (every phase re-runs the scenarios of the ones before it).
3. **Failures first**, each with its picture, the widget JSON and what was expected.
4. **Every scenario**, grouped by domain and device class, each as a card: the name, the configuration, the
   state, expected against measured colour, the verdict and **its picture**.
5. **A contact sheet** of one picture per scenario, to scan quickly.
6. **Reading notes:** what is not covered (§8) and anything unusual met during the run.

At the end of the work the owner is given the reports; they can also be published as pages for review.

## 5. The phases

Each phase's run **includes the earlier phases' scenarios**.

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
`update` (on, off, installing), `calendar`, and an enum `sensor`.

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

`lock`, `cover`, `valve`, `alarm_control_panel`, `vacuum`, `lawn_mower`, `media_player`, `person` and
`device_tracker` (`home`, `not_home`, and a zone as `other`), `camera`: **every state of each**, three sizes,
tint on and off, and the same unavailable and unknown rule. The domain cards' own layouts are checked for
overflow or clipping that a different colour could expose (the picture is looked at, not only measured).

### Phase 3: bands on another reading (design §10 step 3)

`climate` (the state key is `hvac_action`, else the mode), `fan`, `humidifier`, `water_heater`, `cover`,
`valve` and `air_quality`: each reading the catalogue lists, bands on it, together with the colours per state
(B and C on one card: the status colours the icon and the card, the bands colour the number). Reading
missing, null or not a number: the card's own colour for the number. A `source` that the domain does not
list is refused.

### Phase 4: `geo_location` and `todo` (design §10 step 4)

`geo_location`: bands on the distance, a colour per alert level, and no level at all. `todo`: the three
derived states (`open`, `overdue`, `done`), driven by changing the list (items added, completed, made
overdue). **`weather` has no colour rules**: a widget of it with `colors` is refused, and its accent still
works (pictures with each accent).

## 6. Tests in every phase

- **Domains that must ignore a setting:** every domain not yet supported in the phase, with a setting
  injected through the API, must be refused by the validator; where a widget was saved before the phase
  existed, it must draw **pixel-identical** to the same widget without it.
- **The preview pipeline:** a new entity that is on no page is drawn with its state; an entity that is in
  Home Assistant but not exposed is drawn as unlisted; one that has not been reported returns a picture and
  not an error; several previews in quick succession leave the last one and no stale picture (the 504 and
  the stale-picture guard); `DELETE` removes the picture.
- **The live LCD is untouched:** a real screenshot (`/api/screen/shot`) before and after a run of previews is
  identical, which is the reason the preview is drawn offscreen.
- **Saved widgets and the real LCD** (§9): save a widget with a setting, read it back unchanged, put it on a
  page, compare the real LCD with the preview of the same widget (they must agree on the colours), drive the
  entity across a threshold or a state and check the LCD follows within the usual update delay, reopen the
  widget in the dialog and check the setting is there, and that turning it off brings the accent back and
  choosing another entity drops it. A page of three widgets with three different settings.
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
- **Temporarily changing the pages on the device** for the saved-widget tests. The pages (the `ui`
  configuration) are **backed up first, restored at the end** and compared with the backup; if a run is
  interrupted, the next run restores before it starts.

Nothing else on the device is written. A test never changes a setting other than the pages, and never touches
the light's state.

## 10. Exit criteria

A phase passes when: every scenario in its list and in §6 is a pass, or a review that a person confirmed from
its picture; the live LCD was unchanged by the previews; and the report exists with every picture. A failure
is either a bug in the feature (fixed, with a unit test added to `scripts/test.sh`) or a wrong expectation
here (this document is corrected).
