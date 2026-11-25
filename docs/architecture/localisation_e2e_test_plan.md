# End-to-end test plan: language and locale

This plan covers the whole feature of [`localisation_design.md`](localisation_design.md), phase by phase (L1 to L5), on a
real device and the dev Home Assistant. It follows the method of the colour work
([`widget_colour_rules_e2e_test_plan.md`](widget_colour_rules_e2e_test_plan.md)): a scripted run, **both views of every
scenario** (the dialog's preview picture and the real LCD capture, which must agree), and a report per phase that contains
every picture, which the owner reviews.

**Status (2026-11-23): plan.** The harness (`tests/e2e_i18n/`) is written phase by phase, with the phase.

## 1. What is being proved

1. **The words are Home Assistant's.** For every state of every domain the cards draw, the LCD shows the word Home
   Assistant itself gives in the instance language, not our English.
2. **The language follows, and can be overridden.** Changing the instance language changes the device (in `auto`); setting
   a language by hand wins and survives a change of the instance language; the LCD and the web console are independent, and
   neither changes Home Assistant's own language.
3. **Nothing breaks without Home Assistant's words**: an entity with no translation, a language Home Assistant has
   no file for, a device not associated, an integration that is down: the cards still draw, in English.
4. **Our own strings are complete and consistent**: no key missing, no placeholder lost, no English literal left in a card or
   in the page.
5. **Nothing is kept**: Home Assistant's words live in memory only and never reach the device's storage; a restart shows none until Home Assistant reconnects.
6. **The English is one**: the English Home Assistant sends and the device's own fallback are the same strings, and the few wording changes that follow are listed and approved.
7. **It fits**: a longer word is not clipped in a way that hides it, on every card and size.

## 2. Tools and what each can prove

| Tool | Used for | Limits |
| :--- | :--- | :--- |
| Dev Home Assistant (`scripts/ha.sh`), REST for states | virtual entities (`*.e2e_*`), as in the colour harness | cannot change the language |
| Home Assistant WebSocket (`config/core/update`, Python `websockets`) | switch the instance language (`en`, `fr`, a language with no device table) and put it back | needs the dev token, as the harness already does |
| Home Assistant's own translation files in the container (`components/<domain>/translations/<lang>.json`) | the **expected word** for each state, read from the instance, never hard-coded | the plan then proves the pipeline, not that Home Assistant's French is good |
| Device web API (`/api/ha/entities`, `/api/config`, `/api/i18n/<lang>`) | check each stage of the pipeline: the entity arrives with `labels`; the language is stored | |
| Real LCD capture and the preview picture | the picture the person sees | pixels, not text: see OCR below |
| OCR (`tesseract`, English data only on this host) | read the word off the picture | no French data: match with accents folded and a fuzzy ratio, and flag low confidence for a person to look at; French data can be installed if the owner wants stricter checks |
| Flutter widget tests (`scripts/test.sh`) | the exact text of each card for a given `labels` map, in every size | no device |
| Headless Chromium over the DevTools protocol (`/usr/bin/chromium`, `websockets`) | the web console: open the page, set the language, read the text of each pill, screenshot | no browser is installed for the user, only on this PC |
| `scripts/i18n.sh check` (in `scripts/test.sh`) | the copy of Home Assistant's English equals the pinned image's, key for key | proves the copy, not the cards |
| Read-only `ssh` scan of the device's flash (`scripts/local.env` identity) | no Home Assistant word was written to storage | a word split across a compression format would be missed: the configuration store and `/userdata` are plain files |
| Source scans (a test script) | no English literal left in `lib/widgets/*.dart` or `index.html` outside the table; key parity of `src/i18n/*.json` | a literal in a string the scan does not know is missed: the scan's allow-list is reviewed |

**Pixels do not prove text, so every picture is checked three ways**: (1) the pipeline data (`labels` has the expected word);
(2) the widget test (the card draws exactly that text); (3) OCR of the real LCD capture and of the preview, which must read
the same word, plus the picture in the report for a person.

## 3. The harness

`tests/e2e_i18n/`, reusing `tests/e2e_colours/` (`hapi.py`, `devapi.py`, `pngio.py`, the report builder) by import, with:

- `ha_ws.py`: a small WebSocket client (login with the dev token, `config/core/update`, `frontend/get_translations` for
  cross-checking the files);
- `expected.py`: the expected word for (domain, device class, state, language), read from the instance's translation files
  with the lookup order of the design (§4, layer 1), written from the design, not from the integration's code;
- `ocr.py`: crop the card, upscale, run `tesseract`, fold accents and case, fuzzy-match;
- `cases.py`, `checks.py`, `run.py` (`--phase L1..L5 --tier full|smoke --device HOST --only`), reports in
  `build/e2e/i18n/<phase>/` (`report.html`, `report_single_file.html` under about 11 MB, `results.json`, `png/`).

**Safety, as in the colour work.** It temporarily changes the instance language, the device's `locale` setting, the device's
main page and the allowlist, and **restores all of them in a `finally`** (the language of the instance first, then the
rest), verified by reading each back at the end. The Home Assistant token is renewed on a 401. The run refuses to start if
the instance language is not `en` at the start (so a crashed earlier run cannot leave it in French unnoticed) unless
`--restore` is given. Nothing else on the device is written.

## 4. Phase L1: the copy of Home Assistant's English, and its live words on the LCD

**Languages:** `en` (the control), `fr`, `de` (a language with a different structure), `xx-test` (a code Home Assistant has no
file for: its fallback is English), and a language the device has no table for but Home Assistant has (every language but
`en`: the words must still be in it).

**A. The copy of Home Assistant's English (script and widget tests, no device):**

1. `scripts/i18n.sh check` passes: `src/i18n/ha_words.en.json` equals the English translation files of the pinned Home
   Assistant image, key for key (run by `scripts/test.sh`); a deliberately edited copy makes it fail.
2. **The copy is complete for the cards:** for every state of every domain and device class the cards word (the list the
   scenarios below use), a key exists; the lookup finds a word for it.
3. **English sent equals English fallback:** for each of those states, the English `labels` the integration produces for an
   English instance equal what the device's lookup gives from the copy alone, string for string (a unit test, and a check on
   the device with the labels removed: the picture does not change).
4. **No English label function is left in a card** (a source scan); every card word goes through the one lookup.
5. **The table of English wording changes** (old text, new text, per card and state) is generated, shown in the report, and
   **approved by the owner before the phase is merged**; the end-to-end English pictures are compared with the pictures
   before L1 and **may differ only where that table says so** (the check lists any other difference as a failure).

**B. Scenarios (each in every language, `medium` size, `small` and `large` for a sample):**

| Group | Entities and states | Expected |
| :--- | :--- | :--- |
| Locks | every lock state | the instance word |
| Covers | every state, and device classes `garage`, `curtain`, `door` | the device class word where one exists |
| Valves, alarm panels, vacuums, lawn mowers, media players, cameras, updates, sirens, remotes, input booleans, fans | every state of each | the instance word |
| Binary sensors | **every device class**, `on` and `off` | the device class wording in the language (a door `Ouvert`/`Fermé`) |
| Climate | `hvac_action` x `hvac_mode` | the action word (the action wins), the mode word when there is no action |
| Humidifier, water heater | every action and operation mode | the instance word |
| Weather | every condition | the instance word |
| Person, device tracker | `home`, `not_home`, a named zone | `home` and `not_home` translated; a zone keeps its own name |
| Enum sensor | options with and without a `translation_key` | the integration's word when it has one (in **every** language, English included), else the raw option |
| Numeric sensors, number, timestamps | nothing | **unchanged** (no `labels.state`; the number is not a word) |
| Updates in progress, a siren sounding | states Home Assistant has no key for | our own word from the table, in every language |

**C. Pipeline checks (once per language):**

1. After the language is switched, an entity pushed again carries `labels` in the new language within a few seconds
   (the integration reacts to the core configuration event), with no restart of anything.
2. `GET /api/ha/entities` on the device shows `labels` (for English too); the UI receives them (the preview picture proves it).
3. `ha.locale` reaches the device (`/api/ha` shows the language, country and time zone of the instance).
4. **Fallbacks:** a state with no key in Home Assistant's language falls back to Home Assistant's English (the copy's
   text); a state with no key at all draws the raw state; a weather entity in `xx-test` reads English.
5. **Outages:** an `unavailable` or `unknown` entity carries **no** `state` word, draws `Offline`/`No value`/`Unavailable`/
   `Unknown` as today (English until L2) in grey, and a stale word injected with the entity JSON (the UI test, and a
   hand-sent `ha.entity_states`) is ignored.
6. **The colour regression** (the smoke tiers of the colour phases) still passes, except where the approved table of English
   wording changes explains a difference.

**D. Nothing is kept (the volatility rule, design §5):**

1. After a run in `fr`, a read-only scan of the device's persistent storage (`/userdata`, the configuration store, the
   `mixpad_webd` data directory; `ssh`, `grep -r` for a few French words that only Home Assistant could have sent, such as
   `Verrouillé`) finds **none**; the same words are found in the RAM (`/proc/<pid>/mem` is not read: the preview picture and
   `GET /api/ha/entities` prove they were in use).
2. Restart `mixpad_webd`, then the UI, then reboot the device: **until Home Assistant reconnects, no card shows a word**
   (`Waiting for HA...` as today); after it reconnects the words return, in the instance language, with no action.
3. Change the language, restart the integration: no old-language word is ever shown after the new one (a picture every second
   for ten seconds, each OCR-read).

**Both views:** every scenario's preview picture and LCD capture are read by OCR and must give the expected word; the
two must give the same word.

## 5. Phase L2: the central table and the device's fixed phrases (English only)

- **Table integrity (script, no device):** every key used by a card or by the page is in `src/i18n/en.json`; no key in the
  table is unused (allow-list for the ones the daemons use); every placeholder is used; plural forms are complete.
- **No literal left (done, and guarded):** `tools/i18n/literals.py check` (run by `scripts/test.sh`) finds no English phrase in the
  UI that is not in the table, ignored with a reason (`literals_ignored.txt`) or deferred (the list is empty); it also fails on a
  key the code uses and the table lacks, and on a table key nothing uses. A deliberately added literal, and a deliberately
  misspelled key, make it fail (tested).
- **Behaviour (device):** every fixed phrase appears as before, in every card and size: `Overdue`, `Today`, `Offline`,
  `No value`, `All done`, `N to do` (with N = 0, 1, many), `Level: x`, `Waiting for HA...`, `Not in HA allowlist`, the clock
  and the dates (12 and 24 h from `ha_locale`'s country where it decides, else as now). **Every picture identical to the one
  before L2.**
- **Delivery:** `set_strings` reaches the UI at start, after a language change and after the UI restarts; a UI that
  has not received a table draws English (kill the UI and look at the first frame).
- **A key missing from a table** falls back per key to English and never shows the key name (test with a deliberately
  broken table, then restore).

## 6. Phase L3: the language settings

**The matrix** (LCD and web console each, independently): instance language `en` and `fr` x setting `auto`, `en`, `fr` x the
device associated and not associated.

| Scenario | Expected |
| :--- | :--- |
| `auto`, instance `fr` | LCD: Home Assistant's words French (layer 1) and our phrases French when the table exists; console French |
| `auto`, instance changed `fr` to `en` while running | LCD and console follow within a few seconds, no restart, no old word left |
| **LCD set to `fr` by hand, instance `en`** | LCD French: the integration asks Home Assistant for French words, so the words are Home Assistant's French; **the instance's own language is still `en` (read back from Home Assistant), and the console is still English** |
| Console set to `fr` by hand, instance `en` | console French, LCD English |
| LCD set to `en` by hand, instance `fr` | LCD English (Home Assistant's English, the copy's text), console French in `auto` |
| Manual setting, then the instance language changes | the manual setting **stays** |
| Back to `auto` | follows the instance again |
| Instance in a language with Home Assistant words but **no device table**, both on `auto` | LCD: Home Assistant's words in that language and **our phrases in English** (the documented mixed screen); console English |
| A language with no device table in the API | refused (`400`) with a message, nothing stored; the *System* pill offers only languages the device has a table for |
| Device not associated | `auto` is English; a manual setting works for the console and for our phrases on the LCD (there are no Home Assistant words to ask for) |
| Reboot of the device and of the UI | both settings persist; the LCD's words return after Home Assistant reconnects |
| The integration reads the setting | changing `language_lcd` reaches Home Assistant's side within a few seconds and the entities are re-sent in the new language, with no restart of the integration |

**Surfaces:** the *System* pill's *Language* control with its two selectors (open, change, read back, reload, screenshot with the
browser) and the LCD capture for each row. **API:** `PUT /api/config` for the `locale` namespace, validated like the others.

## 7. Phase L4: the web console and French

- **Parity (script):** every key of `en.json` is in `fr.json`; placeholders and plural forms match; no value left equal to
  the English one without being on the allow-list of words that are the same in both (`OK`, `Wi-Fi`...).
- **The console in French:** headless Chromium opens every pill and every dialog (the widget dialog with the colour editor,
  the LCD pages, system, network, updates, logs...), sets `fr`, and the test checks that **no element shows an English
  string from the table** (the page text compared with the English table), screenshots each, and that a toast and an error
  message are French. The report holds the screenshots.
- **The LCD in French:** the colour phases' scenario set is replayed in `fr` (smoke tier) with the layout checks of L5.
- **The optional vocabulary (if the owner takes it):** the entity picker's group and device class names and the colour editor's state names are Home Assistant's in the instance language (read from the instance's files), and our English when it has none; a screenshot of each.
- **Round trip:** switching the console between `en` and `fr` repeatedly leaves no stale text and no console error.
- **Server-generated text** the page shows (a validation error shown in the dialog) is translated or deliberately English,
  per the list kept in the design.

## 8. Phase L5: layout, fonts, long words

- **Where to start:** `scripts/i18n.sh fit fr` already measures every Home Assistant state word, in French and English, on every
  card and size with the device's own font (PingFang, checked against the real LCD) and reports the words that are cut or
  scrolled in French where English fits, with pictures. L5 re-runs it after the cards change, adds our own phrases
  (layer 2) once their French exists, and decides each divergence.
- **Every card, every size, in `fr` and `de`** (the longest words), with every state of the domain: no text is cut so that
  the word cannot be read: a status line wider than its card **scrolls** one way like every other long text (decided
  2026-11-23), and the report lists every word that scrolls or is drawn smaller in French where English fits, for the owner
  to decide on a shorter form case by case (design §9).
- **The preview agrees with the LCD** in French (the same words, the same cuts).
- **Glyphs:** every accented letter that appears in `fr.json` and in Home Assistant's French and German words for the states is
  drawn (no tofu box): render the table's characters on a test card and look for the missing-glyph shape.
- **Cost:** the CPU measurement of the colour work's worst-case page, repeated in French, is the same within noise
  (a longer word scrolls longer, which is not a new cost).

## 9. Tiers, reports and the order of a run

- **Full tier** of the phase being finished plus the **smoke tier** of the earlier localisation phases and of the colour
  phases (a language change must not break a colour). **Smoke tier:** `en` and `fr`, one entity per group, `medium`.
- A phase is finished when `scripts/test.sh` and `scripts/lint.sh` pass, its run has been executed on a device running the
  build under test, its report exists with every picture and the OCR reading beside the expected word, and every failure is
  fixed (with a unit test) or explained.
- The report shows, per scenario: the language, the entity and state, the expected word, the pipeline data, the widget-test
  result, the OCR of each view with its confidence, the verdict, and both pictures; **failures first**, and a section for the
  low-confidence OCR readings for a person to look at.
- Every run **starts by verifying** and **ends by restoring**: instance language `en`, `locale` `auto`, pages and allowlist as found.

## 10. What is not tested, and why

- Languages other than `en`, `fr`, `de` and the fallback code: Home Assistant's own words are its responsibility, and the
  test reads them from the instance rather than judging them.
- Per-user languages: not representable on the device (design §2).
- Number formatting (decimal comma) and right-to-left scripts: out of scope for now.
- Whether Home Assistant's French is good French.

## 11. Results of the run on the feature branch (2026-11-24)

Dev Home Assistant 2026.10.4 (`scripts/ha.sh`), the real device, headless Chromium. Reports with pictures (not committed, they are
build output): `build/e2e/i18n/l3/report.html` (`tests/e2e_i18n/run.py`) and `build/e2e/i18n/web/` (`tests/e2e_i18n/web_console.py`).

| Run | Result |
| :--- | :--- |
| Instance languages `en`, `fr`, `de`: every state of 25 virtual entities (24 domains, device classes included): the word the device holds equals the word the instance itself gives; the card's picture shows it (OCR with accents folded); `unavailable`/`unknown` carry no word and the card says them in the LCD's language | **369 of 369 checks pass** |
| Settings: LCD by hand in French over an English instance (words and phrases French); it survives a change of the instance's language; the instance's own language is untouched; web and LCD independent; back to `auto` follows again; four invalid values refused and nothing changed; German instance (no device table): German words, English phrases | pass (in the 369) |
| Storage: eight French words only Home Assistant sends are absent from `/userdata` and `/orb_data` after the run in French | pass |
| Restore: instance language, device settings, allowlist, pages, no virtual entity left, each read back | pass |
| Web console in French, all 11 tabs: texts of the page without a translation | **0** (the 778+ texts of the page, 757 translated, 59 identical) |
| `scripts/test.sh` (Go, Dart, Python, `i18n.sh check`) and `scripts/lint.sh` | pass |

**What the run found and fixed:** the lock, cover, alarm, lawn mower and vacuum cards printed the raw words `unavailable` and
`unknown` in an outage (also in English, before this work); they now say the device's own phrase (`rawStateWord`). The
browser run found 30 dynamic texts the extractor could not see (the first version of its filter dropped any text with a
`{0}` followed by a space); all are in the table now.

**Not run, and why:**

- **`xx-test`, a language Home Assistant has no file for:** Home Assistant refuses a language code it does not know (RFC 5646
  check), so it cannot be set on an instance; `de` covers "Home Assistant words with no device table".
- **Restart of `mixpad_webd`, the UI and a reboot** with the volatility check: the words are held in `mixpad_webd`'s memory and
  `mixpad_uid` replays the table, covered by unit tests; no service was restarted by the run.
- **Not-associated device:** the dev instance stayed associated; the unit tests cover `auto` without an instance language (English).
- **The LCD capture of every state:** the run reads the preview picture (the same widgets, drawn offscreen) for each state and
  puts the entities on the device's pages for the data checks; an LCD capture per state was not taken.
- **OCR is English-only:** a French word is matched by its unaccented spelling. French pictures need a person's eye; the
  pictures are in the report.
- **Our own phrases in French on every card and size** were not measured one by one: the Home Assistant words were
  (`scripts/i18n.sh fit fr`, design §9); a long phrase scrolls like any other (design §9). Glyphs: every character of `fr.json` and
  of Home Assistant's French state words is in the device's font; only the web console's symbols (`⚙`, `↻`, emoji) are not, and
  those are browser-only, like the English page.

### After the review (2026-11-25)

The owner's review led to these changes, each committed on its own; `scripts/test.sh` and `scripts/lint.sh` pass after each.

| Change | Where it is described | How it was checked |
| :--- | :--- | :--- |
| Our English wording for four Home Assistant words (siren `Sounding`/`Silent`, presence `Detected`/`Clear`) is a file, `src/i18n/ha_words.en.overrides.json`, built into the UI by `sync` and applied once, in the entity's `labels`, so every card and the editor's preview agree | design §9 | unit tests (every path: `labels`, `stateWord`, `word()`; another language and an outage untouched) |
| No state word typed twice: the colour editor's state names and binary wording (`colourcat`) come from the same copy and overrides (package `hawords`); the Dart tests read words from the copy (`haWord`) and from `en.json` (`t()`); `sync` reports what a Home Assistant bump changed | design §9 | Go and Dart tests; the editor now says `Detected` for presence, `Up-to-date`, `Returning to dock`, `Mode: Heat` |
| French short forms for six long words (`Présence`, `Absence`, `Vacances`, `À la base`, `Chargement`, `En lecture`), `src/i18n/ha_words.fr.overrides.json`; in French they replace whatever Home Assistant sent for the key | design §9, deferred case 1 | `scripts/i18n.sh fit fr` measures them (all fit; `Chargement` 123 of 132 px on the large media card); on the device, with the LCD in French, the preview pictures of the alarm, vacuum and media cards read them (OCR), and the owner looked at the real LCD |
| The status word of the 2u and 3u cards is centered again (a regression of phase L5: the scrolling line aligned its text at the start) | UI README | a widget test of seven domains at two sizes; the preview picture; the owner's eyes on the LCD |
| The 1u camera card, and a larger one with no picture, draw the shared gradient backdrop | UI README | a widget test of four cases; **not yet looked at on the LCD** (no camera was on a page) |

**Full run after these changes (2026-11-25, on `main`):** `tests/e2e_i18n/run.py` passed 369 of 369 checks
(`build/e2e/i18n/l3/report.html`), and the harness's own restore checks passed (instance language, language settings, allowlist,
virtual entities, device pages). `tests/e2e_i18n/web_console.py fr` found no page text without a French translation. The dev
instance had been left in French and was put back to English before the run (`run.py --restore`).
