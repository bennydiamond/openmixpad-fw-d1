# Design: language and locale, from Home Assistant first

**Status (2026-11-25): implemented and run end to end on the feature branch `feature/localisation` (phases L1 to L5), reviewed by the
owner, with the review's changes made (e2e plan §11, "After the review").** The LCD and the web console each speak `auto` (the instance's language) or a language set by hand; French is
the first extra language (written by the assistant, to be reviewed by a French speaker). Results and what was not tested:
[`localisation_e2e_test_plan.md`](localisation_e2e_test_plan.md), section 11. The test plan is
[`localisation_e2e_test_plan.md`](localisation_e2e_test_plan.md). Things below are marked **from the source** (read in this
repository), **measured** (run on the dev Home Assistant) or **decided** (by the owner).

## 1. Goal and decisions

The device should speak the language of the Home Assistant instance it is paired with, on the LCD and in the web console,
and a person can override each of the two by hand. **Decided (owner, 2026-11-23):**

1. **By default the LCD and the web console speak the instance's language.**
2. **Each can be set by hand**, from the *System* pill of the web console: the console's own language, and the LCD's. Setting
   one never changes the other, and neither changes Home Assistant. **This works for the LCD because the integration can ask
   Home Assistant for its words in any language, whatever the instance's own language is** (the translation helper takes the
   language as a parameter; **measured:** the integration's tests read French words on an instance set to English). A short
   version of this decision was reversed and restored on 2026-11-23: the LCD setting was dropped on the assumption that Home
   Assistant could only send its own language, which is not so.
3. **Rely on data fed by Home Assistant wherever Home Assistant has the words**, so there is as little as possible to
   translate and maintain here. What Home Assistant does not have is centralised in one i18n-style table.
4. **First step: the integration sends Home Assistant's own state words.** French as our first extra language comes
   after, for the words that are ours.
5. **The words Home Assistant sends are volatile**: kept in memory only, never written to the device's storage.
6. **The web console has its own translations** for everything that is the console's (its menus, dialogs, messages); only
   what comes from Home Assistant about entities is Home Assistant's.
7. **The device's English fallback is a permanent copy of Home Assistant's English strings**, stored on the device, so
   that **there is no difference between the English Home Assistant sends and the fallback**. (This replaces the first
   draft's "do not send English": English is now sent like any language and the copy is what the device falls back on.)
8. **`unavailable` and `unknown` are ours**, a few phrases translated in our table (§4, layer 2, and §7).

Out of scope for now: a language per Home Assistant user (see §2), right-to-left scripts, number formatting (decimal comma),
scripts the LCD's font does not cover (checked in phase L5).

## 2. What Home Assistant has, and who it belongs to

**From the source and measured on the dev instance (2026.10.4):**

- **System-wide**, readable by an integration: `hass.config.language` (`en` on the dev instance), `country`, `time_zone`,
  `units`. Set in *Settings, System, General*.
- **Per user**: language, number, date and time format, first weekday are *frontend profile* settings, stored in the
  user's frontend data. An integration runs on the server, not for a user, so it cannot know them, and a wall panel is not a
  user. **Only the instance defaults are meaningful for the device.**
- **Home Assistant ships its translations**: the dev image holds about 47 languages per integration, e.g.
  `components/lock/translations/fr.json`, and the translation helper
  (`homeassistant.helpers.translation.async_get_translations(hass, language, category, integrations)`) reads them. A
  state in the state machine is a raw key (`unlocked`); the frontend translates it, and so can the integration.
- Entity **names** (`friendly_name`) are built on the server in the instance language, or are what the user typed. They need
  nothing.
- **What Home Assistant's backend does not have:** the generic words for `unavailable` and `unknown`. **Measured:** the
  component translation files carry them only inside a handful of specific domains (6 of the French files), and the generic
  ones live in the frontend's own bundle, which an integration cannot read. They are ours.

The words the dev instance has for French, **measured**: lock `locked`/`unlocked`/`jammed`... are `Verrouillé`,
`Déverrouillé`, `Bloqué`; a door sensor `on`/`off` is `Ouvert`/`Fermé` and a motion sensor `Détecté`/`Non détecté`; a climate
action `heating` is `Chauffe`; weather conditions are translated too.

## 3. Where the LCD's and the web console's text comes from

| Text | Today | Source after this design |
| :--- | :--- | :--- |
| Entity names | Home Assistant (`friendly_name`) | unchanged |
| State words (`Unlocked`, `Docked`, `Armed Away`, `Heating`, a door `Open`) | English label functions in the card code (about 25) | **Home Assistant's words, live** (layer 1); the **permanent copy of its English** (layer 0) as the fallback; the label functions go |
| Attribute words (a climate's action and mode, a humidifier's action) | the same English functions | the same two sources |
| Weather conditions (`Sunny`) | English function | the same two sources |
| Fixed phrases (`Overdue`, `Today`, `Offline`, `No value`, `Unavailable`, `Unknown`, `All done`, `N to do`, `Level:`, `Waiting for HA...`, `Not in HA allowlist`) | English literals in the cards | **our table** (layer 2) |
| Dates (weekday and month names, `Today`/`Tomorrow`) | English from the `moment_dart` package | the same package, driven by `setUiLocale` with the language (L3); the clock stays 24 h |
| The web console's own text (all of `index.html`, its toasts and dialogs) | English literals | **our table** (layer 2), served to the page |
| Entity-related text in the web console (a state's name in the colour editor, the names of domains and device classes in the entity picker) | our English in the page; Home Assistant's words in `colourcat` | **Home Assistant's words** where it has them (§6), our English otherwise |
| Messages from the daemons (HTTP error bodies) | English | stay English (they are for developers), except the few the page shows to a person |

## 4. Architecture: layers 0 to 3

```
 Home Assistant (language L_ha)                          device
 ┌──────────────────────┐   labels, locale    ┌─────────────────────────────────────────────────┐
 │ integration          │ ──────────────────▶ │ mixpad_webd (RAM only) ── labels ──▶ UI (RAM)    │
 │  translations helper │                     │  flash: src/i18n/ha_words.en.json  (layer 0)     │
 │  (language asked by  │ ◀────────────────── │         src/i18n/en.json, fr.json  (layer 2)     │
 │   the device)        │  language_lcd       │         config: locale.language_lcd / _web       │
 └──────────────────────┘                     └─────────────────────────────────────────────────┘
```

### Layer 0: the permanent copy of Home Assistant's English (phase L1)

**One file, `src/i18n/ha_words.en.json`**: the flat keys Home Assistant itself uses, mapped to its English string,
for every state and state attribute a card words, for the domains the device draws
(`component.lock.entity_component._.state.locked` is `Locked`, `component.binary_sensor.entity_component.door.state.on` is
`Open`, `component.climate.entity_component._.state_attributes.hvac_action.state.heating` is `Heating`, the weather
conditions, and so on).

- **It is a copy, not a rewrite.** `scripts/i18n.sh sync` reads the English translation files in the Home Assistant image
  the tests pin (`docker/compose.yaml`) and writes the file; nobody types a word. `scripts/i18n.sh check` fails when the file
  differs from the pinned image, and `scripts/test.sh` runs it, so a Home Assistant upgrade shows exactly which English
  words moved. This is what makes "no difference between the English Home Assistant sends and the fallback" a tested fact.
- **It is on the device permanently**: bundled in the UI (an asset) and embedded in `mixpad_webd`.
- **The cards lose their English functions.** One lookup replaces the 25: the entity's `labels` from Home Assistant
  first, then this copy by the same key (device class first, then the domain's `_`, then the attribute), then, for the few
  words Home Assistant has no key for (`Installing` for an update in progress, a siren's `Sounding`...), our own table
  (layer 2). If nothing is found the raw state is shown, as today.
- **English wording changes, once and reviewed.** The copy is Home Assistant's English, which differs in places from what
  the cards say now: `Armed away` and `Armed night` (lower case) for `Armed Away` and `Armed Night`, `Armed custom bypass` for
  `Armed Custom`, `Returning to dock` for `Returning` on a vacuum, `Up-to-date` for `Up to date`, and a siren or an input
  boolean reading `On`/`Off` where the card says `Sounding`/`Silent`. The conversion produces the full table of every changed
  English text (old and new) for the owner to approve **before** it is merged; an old wording the owner wants to keep is
  moved to our own table as an override, deliberately and visibly.

### Layer 1: Home Assistant's live words (phase L1)

The integration adds to each entity payload a `labels` map, **in the language the device asked for and in every language,
English included** (an entity's own words, such as an enum sensor's, exist only in Home Assistant, so English must be sent
too):

```json
"labels": { "state": "Verrouillé", "hvac_action": "Chauffe", "hvac_mode": "Chauffage/Climatisation" }
```

Keys are the attribute names whose value is a word (`state`, `hvac_action`, `action` for a humidifier...); a key is
**absent** when Home Assistant has no word, never empty.

Where each word is looked up (in the `entity_component` and `entity` categories of the translation helper, **from the
source** of Home Assistant's `strings.json` layout, **measured** for lock, binary sensor, climate, weather), most specific
first:

1. `component.<platform>.entity.<domain>.<translation_key>.state.<state>`, from the entity registry's `platform` and
   `translation_key` (an enum sensor);
2. `component.<domain>.entity_component.<device_class>.state.<state>` (a door, a motion sensor);
3. `component.<domain>.entity_component._.state.<state>`;
4. for an attribute, `component.<domain>.entity_component._.state_attributes.<attribute>.state.<value>` (or the
   entity's own `component.<platform>.entity.<domain>.<translation_key>.state_attributes.<attribute>.state.<value>`
   first).

For multi-value lists that belong to one entity payload, `widget_sync.py` also sends lookup maps in `attributes` using
the same resolution rules:

- **`vacuum.*` → `attributes["fan_speed_labels"]`** (`StateWords.attribute_words_for`): translations for `fan_speed` and
  `fan_speed_list` entries.
- **`weather.*` (with `forecast`) → `attributes["condition_labels"]`** (`StateWords.state_words_for`): translations for
  each forecast day's `condition`.

A word is used **as Home Assistant writes it**, so the device's words match Home Assistant's own interface exactly. If
the language has no translation for a key, Home Assistant's own fallback (English) applies, which is the copy's text.

**The language is the one the device asks for**: the integration reads `locale.language_lcd` from the device's
configuration (it already reads the configuration to know which entities are on pages, and is told when it changes).
`auto` or empty means the instance's language (`hass.config.language`); any other value is asked of Home Assistant as it
stands, so an English instance can feed a French LCD. The integration also pushes the instance's locale (`ha.locale`:
`language`, `country`, `time_zone`, unit names) on connect and when the core configuration changes, so the device knows what
`auto` means.

### Layer 2: our own strings, centralised (phases L2 and L4)

**One table per language, in one place**: `src/i18n/en.json`, `src/i18n/fr.json`, ... flat keys to strings
(`"todo.overdue": "Overdue"`, `"todo.count": "{n} to do"`), with `{name}` placeholders and plural forms by a `_one` and
`_other` suffix where a language needs them. `mixpad_webd` embeds them and serves them: `GET /api/i18n/<lang>`; the web page
loads the one it needs and has a `t(key, params)` function; the UI process receives its table over the socket as
`set_strings`. **Adding a language is adding one JSON file**, with no rebuild of the UI and no Dart code to write.
English is built in and is the fallback **per key**: a key missing from a language shows the English, never a key name.

It holds what Home Assistant cannot give: the fixed phrases of the cards, the dates, the outage phrases (§7), the few state
words Home Assistant has no key for, and everything the web console says itself.

**As built (phase L2, complete in English, 2026-11-23).** `src/i18n/en.json` is the table (178 strings); `scripts/i18n.sh sync`
generates from it the Dart constant the UI is built with (`lib/l10n/strings_en.g.dart`, never edited), and `lib/l10n/strings.dart`
has `t(key, params)`: English built in and the fallback per key, `setStrings` to install another language's table, `{name}`
values, `_one`/`_other` plurals when a table has them, a missing key shown as the key and reported in debug. **Every phrase a card
or the Quick Settings panel writes is in it**: the default name of each card, the outage words, the placeholders, the labels of
the popups, the relative times, the calendar and to-do phrases, the Sensor card's chips and details, the weather card's phrases and
the Quick Settings and reboot texts. **Delivering another language's table to the UI (`set_strings` from `mixpad_webd`) is phase
L3**; until then the UI is English.

**Dates need no table.** The names of days and months and `Today`/`Tomorrow` already come from the `moment_dart` package
(`lib/widgets/moment_format.dart`, `setUiLocale`), which has many languages; the weather forecast's day names now use it too.
L3 calls `setUiLocale` with the language the LCD speaks.

**Guarded.** `tools/i18n/literals.py check`, run by `scripts/i18n.sh check` and so by `scripts/test.sh`, fails when (1) a new
English literal appears in the UI that is neither in the table, nor in `tools/i18n/literals_ignored.txt` (what is not text a
person reads: widget keys, units, the frame-rate HUD and log lines, the product's name, each group with its reason), nor in
`tools/i18n/literals_deferred.txt` (empty now: the way to defer a phrase on purpose), (2) the code uses a key the table lacks (a
typo would show the key on the LCD), or (3) the table holds a key nothing uses. A phrase moves by being replaced with `t('key')`
and added to `en.json`. `scripts/i18n.sh fit` re-measures the layout with any language.

## 5. What is kept where

| What | Where | Lifetime |
| :--- | :--- | :--- |
| Home Assistant's words (`labels`) | the integration (memory), `mixpad_webd`'s entity cache (memory, never written: **from the source**, nothing in `ha.go` persists `haEntities`), the UI (memory) | gone when the process stops; rebuilt when Home Assistant reconnects and pushes |
| The instance locale (`ha.locale`) | `mixpad_webd` (memory) | same |
| The copy of Home Assistant's English, our tables | flash: in the UI bundle and in the `mixpad_webd` binary | permanent, part of the image |
| `locale.language_lcd`, `locale.language_web` | the configuration store, like every setting | permanent, survives a reboot |
| The widget preview picture, scaled avatars | RAM (`/tmp`) | as today |

After a reboot there is no entity state at all until Home Assistant reconnects (the cards say `Waiting for HA...`, as
today), so **no stale word can be shown from a previous run**. The test plan scans the device's flash for a word after a run
in another language, to prove nothing was written.

## 6. The web console

**Decided and built (phase L4): the page keeps its English at its source and is translated in the browser, gettext style.**
`static/i18n.js` reads `GET /api/locale`, fetches `GET /api/i18n/web/<language>` (a table keyed by the page's own English text)
and swaps text in place: at load, and again whenever the page changes (a `MutationObserver`), so the dialogs and toasts the
page builds are translated too. English is the page's own language: nothing is fetched. A text with no entry stays English.

- **Units:** a text node, an attribute a person reads (`title`, `placeholder`, `aria-label`, `alt`), or an element that mixes text
  with simple inline markup, whose whole content is one sentence written `<b>..</b>`; the translation keeps the page's inline
  elements (and their handlers) in order. A text with a value in it is a template (`{0} components installed`), and a value
  that is itself a text of the page is translated inside it. `alert`, `confirm` and `prompt` are wrapped.
- **The table** is `src/i18n/web.<language>.json`. `tools/i18n/web_strings.py` lists the page's texts the way the browser sees them
  (it was checked equal to Chromium on the static page), and `check` (run by `scripts/i18n.sh check`, so by `scripts/test.sh`)
  fails when a language lacks one, holds a stale one or changes a placeholder. Texts the same in every language are in
  `tools/i18n/web_identical.txt`; the few the scan cannot see (a lone word in capitals) are in `web_extra.txt`.
- **Entity-derived text** (names, states in the entity list) is Home Assistant's, not translated here. Language names are shown in
  their own language (`français`, `English`) on purpose.
- **Not done, optional (decided):** a Home Assistant vocabulary for the entity picker's group names (Home Assistant names a domain
  in the singular where the picker says `Sensors`). Text produced by the device's daemons (log lines, zone names, paths, version
  strings) stays as it is.
- **Test:** `tests/e2e_i18n/web_console.py` opens every tab in headless Chromium in a language and lists the page's texts that were
  not translated; zero are missing in French.
- The language of the console is `locale.language_web` (default `auto`), independent of the LCD's.

## 7. `unavailable` and `unknown`

Home Assistant's state machine holds the raw words `unavailable` and `unknown`, and its backend has no generic translation
for them (§2). The device already treats them specially on purpose: a card in either state is drawn in grey with its own
text (`Offline`, `No value`, `Unavailable`, `Unknown`, `—`), is never coloured by a colour setting, and is never given a
word from `labels`. **The safeguard is therefore two small rules, not a gap:** the integration sends no `state` word for an
entity in either state, and the UI ignores labels for them even if a stale one arrives (so a word describing the old state
never describes an outage). The few phrases for an outage are **in our table (layer 2)** with a translation per language:
four or five strings (`Offline`, `Unavailable`, `Unknown`, `No value`, `Not yet`), which is no burden.

## 8. Phases

| Phase | Delivers | Shape |
| :--- | :--- | :--- |
| **L1** | The permanent copy of Home Assistant's English (layer 0) and its sync and check script, the single lookup replacing the card label functions, Home Assistant's live words (layer 1, every language), `ha.locale`, the table of English wording changes approved | integration (submodule), `scripts/i18n.sh`, webd, UI |
| **L2** | Our central table and every phrase of the cards and the Quick Settings panel from it (English only), and the guard. **Done** | `src/i18n/en.json`, `t()`, `tools/i18n/literals.py` |
| **L3** | The language settings, `auto` by default, for the LCD and the web console, and the control on the *System* pill | `locale` namespace, the integration reading `language_lcd`, `set_strings` for the chosen language |
| **L4** | The web console translated, and **French** (layer 2), and the optional vocabulary for the console's entity text | `t()` in `index.html`, `fr.json`, `ha.vocabulary` |
| **L5** | Layout and font: long words, accents, the preview | tests of clipping in French; font coverage |

Each phase is a working feature on its own, tested end to end ([test plan](localisation_e2e_test_plan.md)) before the next,
with a report that contains every picture, as for the colour work.

## 9. Decisions taken while building L1, and the corner cases deferred (2026-11-23)

**The goal is to limit custom changes to get localisation going; corner cases are identified now and tackled afterwards.**

- **A word that is too wide scrolls.** The status line of the cards that used to cut a word with an ellipsis (alarm, climate,
  cover, lock, media player, vacuum, weather) now uses the same one-way scrolling line as every other long text on the LCD
  (`MarqueeText`), so every word can be read in full. Measured with `scripts/i18n.sh fit fr`: **no word is cut any more**;
  the cases where French is worse than English are **53 that scroll** and **3 that are drawn smaller** (the climate Mode chip
  at 3u scales `Chauffage`, `Climatisation` and `Déshumidification` down).
- **Deferred corner cases** (all listed with pictures by `scripts/i18n.sh fit <language>`, which also takes any other
  language Home Assistant has):
  1. **Shorten the words (done for six, 2026-11-25).** *Owner's suggestion:* where a Home Assistant word is long, a short form
     of ours is used instead for that key: `src/i18n/ha_words.fr.overrides.json` (the same kind of file as the English one,
     with a `_comment`; `scripts/i18n.sh sync` builds it into `ha_words_overrides.g.dart`, `check` fails on a key Home Assistant's
     English lacks). `Armed home/away/vacation` read `Présence`/`Absence`/`Vacances`, a docked vacuum `À la base`, a buffering
     media player `Chargement`, a playing one `En lecture`; `scripts/i18n.sh fit fr` measures the short forms (all fit; `Chargement`
     is the tightest, 123 of 132 px on the large media card). In French the short form replaces whatever Home Assistant sent for
     that key (the device holds no copy of Home Assistant's French to compare with), where the English override replaces only
     Home Assistant's English. The words are ours, so they need a French speaker's review. More are added case by case from
     the `fit` report, after the scrolling is judged on the device.
  2. A **scrolling line costs CPU** (about 75 % of a core in the guide's worst case, three scrolling cards); French makes
     more lines scroll. To be measured on the device with French cards.
  3. The **3u climate Mode chip** shrinks long words instead of scrolling.
  4. Words **Home Assistant does not translate** into a language come in English (its own fallback).
  5. Our **own phrases** (layer 2) have not been measured: they have no French yet. Some are long (`Save dimmer state & reboot?`,
     `Removed from Home Assistant allowlist`, `Nothing done lately`).

### English wording changes (taking Home Assistant's English as the fallback; approved 2026-11-23)

The cards used their own English; they now draw Home Assistant's English words (the copy), so these texts change. Everything not
listed is the same word. **Kept in English by the owner's decision (2026-11-23):** a siren says `Sounding`/`Silent` and a presence sensor
`Detected`/`Clear`, not Home Assistant's `On`/`Off` and `Home`/`Away` (`src/i18n/ha_words.en.overrides.json`, under Home Assistant's own keys; `scripts/i18n.sh sync` builds
`kOurEnglishWording` from it and `check` fails on a key Home Assistant's English lacks). They replace **only Home Assistant's English** for that key: in another language the card shows the
word Home Assistant sent. They stay a separate file so that `ha_words.en.json` remains an exact copy of the pinned image.

**No state word is typed twice** (a rule for the code and for the tests):
- *Go:* package `hawords` embeds the same two files (`scripts/i18n.sh sync` copies them; `check` compares) and finds a word the way
  `ha_words.dart` does. The colour editor's state names and its binary sensor wording (`colourcat`) come from it, so the editor
  says `Sounding` and `Detected` like the card. A state Home Assistant has no word for keeps a label of its own, or names one of
  our phrases in `en.json` (`Phrase`); `colourcat` fails at start if a state has neither.
- *Dart tests:* the expected English word is `haWord(domain, state)` (`test/support/ha_text.dart`), our phrases are `t('key')`,
  and a "word sent in another language" is `sentWord(english)`, never a real translation. A few literals stay in
  `ha_words_test.dart` to pin the lookup rules.
- *A Home Assistant bump:* `scripts/i18n.sh sync` prints the words added, removed and changed, flags a long one (18 characters or
  more) and an overridden key that changed; `check` fails on an override equal to Home Assistant's own word.

| Domain / device class | State | Was | Now (Home Assistant's) |
| :--- | :--- | :--- | :--- |
| alarm_control_panel | `armed` | armed | Armed |
| alarm_control_panel | `armed_away` | Armed Away | Armed away |
| alarm_control_panel | `armed_custom_bypass` | Armed Custom | Armed custom bypass |
| alarm_control_panel | `armed_home` | Armed Home | Armed home |
| alarm_control_panel | `armed_night` | Armed Night | Armed night |
| alarm_control_panel | `armed_vacation` | Armed Vacation | Armed vacation |
| alarm_control_panel | `disarming` | disarming | Disarming |
| binary_sensor / battery_charging | `off` | Off | Not charging |
| binary_sensor / battery_charging | `on` | On | Charging |
| binary_sensor / carbon_monoxide | `off` | OK | Clear |
| binary_sensor / carbon_monoxide | `on` | Alert | Detected |
| binary_sensor / cold | `off` | Off | Normal |
| binary_sensor / cold | `on` | On | Cold |
| binary_sensor / connectivity | `off` | Offline | Disconnected |
| binary_sensor / gas | `off` | OK | Clear |
| binary_sensor / gas | `on` | Alert | Detected |
| binary_sensor / glass_break | `off` | Off | Clear |
| binary_sensor / glass_break | `on` | On | Glass break detected |
| binary_sensor / heat | `off` | Off | Normal |
| binary_sensor / heat | `on` | On | Hot |
| binary_sensor / light | `off` | Off | No light |
| binary_sensor / light | `on` | On | Light detected |
| binary_sensor / moving | `off` | Off | Not moving |
| binary_sensor / moving | `on` | On | Moving |
| binary_sensor / plug | `off` | Off | Unplugged |
| binary_sensor / plug | `on` | On | Plugged in |
| binary_sensor / problem | `on` | Alert | Problem |
| binary_sensor / running | `off` | Off | Not running |
| binary_sensor / running | `on` | On | Running |
| binary_sensor / safety | `off` | OK | Safe |
| binary_sensor / safety | `on` | Alert | Unsafe |
| binary_sensor / smoke | `off` | OK | Clear |
| binary_sensor / smoke | `on` | Alert | Detected |
| binary_sensor / sound | `off` | Off | Clear |
| binary_sensor / sound | `on` | On | Detected |
| binary_sensor / tamper | `off` | OK | Clear |
| binary_sensor / tamper | `on` | Alert | Tampering detected |
| binary_sensor / update | `off` | Off | Up-to-date |
| binary_sensor / update | `on` | On | Update available |
| binary_sensor / vibration | `off` | Off | Clear |
| binary_sensor / vibration | `on` | On | Detected |
| climate | `fan_only` | Fan Only | Fan only |
| climate | `heat_cool` | Heat / Cool | Heat/Cool |
| cover | `stopped` | stopped | Stopped |
| update | `off` | Up to date | Up-to-date |
| vacuum | `off` | off | Off |
| vacuum | `on` | on | On |
| vacuum | `returning` | Returning | Returning to dock |
| valve | `stopped` | stopped | Stopped |
| weather | `clear-night` | Clear Night | Clear, night |
| weather | `lightning-rainy` | Thunderstorm | Lightning, rainy |
| weather | `partlycloudy` | Partly Cloudy | Partly cloudy |
| weather | `snowy-rainy` | Sleet | Snowy, rainy |
| weather | `windy-variant` | Windy | Windy, cloudy |

## 10. Risks

- **A word longer than the card.** French words run longer. **Measured before the cards scrolled (2026-11-23,
  `scripts/i18n.sh fit fr`, the device's own font, Home Assistant's French and English words, every card at 1u, 2u and 3u):**
  58 (word, size) cases out of 489 were worse in French than in English, 37 distinct words: 34 cut with an ellipsis, 21
  scrolling, 3 drawn smaller. **After making the status lines scroll (§9): 53 scroll and 3 are drawn smaller, none is cut.** The report with every picture is generated into `build/i18n_fit/`. (An
  earlier remark here that the 1u lock card overflows by 18 px came from a widget test run with the test engine's wide
  square font, not the device's: it was wrong, and with the real font that card fits.)
- **English text changes in places** (§4, layer 0), by the owner's decision. They are listed and approved before merging.
- **The words are Home Assistant's, so they change with Home Assistant.** `scripts/i18n.sh check` makes a change visible at
  the next version bump; the end-to-end test reads expected words from the instance instead of hard-coding them.
- **Entities not in the registry** (a state set through the API, as the tests do) have no `translation_key`; layer 1 then
  uses the domain and device class only.
- **Size.** `labels` adds a few dozen bytes per entity; the copy is one JSON file of a few tens of kilobytes.
- **The font.** Not measured: whether the LCD's font draws every accent and every script Home Assistant offers.
