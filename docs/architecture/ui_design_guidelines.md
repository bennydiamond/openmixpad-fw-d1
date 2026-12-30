# UI Design Guidelines

How the 170×320 touch screen is designed: gestures, popups and the pattern that keeps them uncluttered. These rules
apply to every widget and popup. What a given Home Assistant domain adds to them is in its plan under
[`implementation_plans/`](implementation_plans/); the control pipeline is in
[`ha_entity_control_design.md`](ha_entity_control_design.md); speed and cost are in
[`flutter_ui_performance_guidelines.md`](flutter_ui_performance_guidelines.md).

---

## 1. The anti-clutter pattern

The screen is small and fingers are not. Do not cram: split.

- **One page is one thing.** A page is either one setpoint (the value, and two big `-` / `+` buttons) or one list of
  choices, never several settings side by side. A popup with many things to set has many pages.
- **A choice is a vertical list.** Several values to choose among (the speeds of a vacuum or a fan, the modes of a thermostat, the presets, the areas a vacuum can clean) are one full-width button each, one under the other from the top, 48 px high, the current one lit. The list scrolls when there are more than fit, with a scrollbar in a gutter of its own, clear of the buttons; a few do not stretch over the page. There is no grid of choices: a long list is the same list, scrolled. **Order:** levels (the speeds of a vacuum, the fan and swing modes of a thermostat) are listed highest first, and `off` (or `none`) is always last, in every list and in the rows of buttons under a setpoint; every other choice keeps the order the entity gives (`orderChoices` in `popup_controls.dart`). A name that does not fit scrolls (the marquee also checks the drawn text, which can be wider than a bare measure of it). Buttons sit side by side only in the row of at most three under a setpoint.
- **Buttons are big, and no bigger than needed:** at least about 44 px high; a choice button is 48 px and the `-` / `+` of a setpoint at most 110 px. A page with little on it keeps its controls together (a setpoint is centred, a list starts at the top) rather than stretching them over the page. A row of two or three is fine; four is not.
- **A header never shows `--`.** With no reading (a hygrostat has no humidity now) the state or action is the header, larger, and the reading is not drawn.
- **No scrolling unless the content is a list.** A page that has to scroll to show its controls is two pages.
- **Lay a choice out as Home Assistant's own dialog does.** A value that is one choice among a few (a fan's speeds and
  its Off, a thermostat's modes) is one list with Off as an entry, not a separate power button. Many speeds are stepped
  with arrows. A continuous level uses the dimmer's screen: a `Close` pill, one header button (icon, name, state; a
  tap switches), and the dimmer slider filling the rest.
- **A card shows a level as the backdrop**, as a dimmer light does (`paintProportionalBackdrop`: filled from the bottom on
  2u and 3u, from the left on 1u), and the icon and value turn white to read over it. A light keeps its own
  colour as the bright end of the fill (`lightLevelPaint`), with black or white text chosen for that colour. A light
  fills from the bottom at every size, so on 1u each line takes its colour when the level reaches it
  (`smallCardLevelInk`). An entity with no level has the plain card.
- **A 1u card is an icon over two full-width lines** (`SmallCardBody` in `lib/widgets/small_card.dart`): the icon at the
  top left, and at the bottom the name over the state or value. Nothing sits beside the text, so it has all of the card's
  width, and the content uses the card's height instead of gathering in the middle.
  - **A big figure beside the icon is only for a level that is always a percentage** (cover, light, fan, valve). A sensor's
    value can be longer than fits there, and a card must not change layout with its value, so a value with a unit goes on
    the bottom line.
  - **Only the top row leaves room for the corner badge** (`kSmallCardBadgeRoom`). A short extra (a sensor's `High`, who
    used a lock) goes at the right of that row, never on a third line.
  - Climate and weather keep a layout of their own, which already fills the card.
- **2u and 3u cards are the 1u card, larger** (`TallCardBody` in `lib/widgets/tall_card.dart`, one scale per size): the icon
  at the top left, and from the bottom up the details, the state or value, and the name on up to two lines (three on 3u). The icon takes
  what the text leaves, up to 64 px on 2u and 104 px on 3u; a picture (a person, an album) takes all of it.
  - **A number that is the point of the card is a figure on a line of its own** (a level, a humidity, a countdown), with the
    state under it. On 3u so is a sensor's number, with its unit under it. Any other sensor value can be long, so it shrinks
    by 20 %, then goes on two lines broken between words, and scrolls only when a word is wider than the card.
  - Facts too short for a line (who used a lock, its battery) go at the right of the icon, under the badge, on 2u. The icon of
    a 3u card leaves no room there: each is a line of its own under the value.
  - Climate, weather, to-do and camera keep a layout of their own, and so does a light that can be dimmed on 3u: a
    slider, under a power button that shows the level beside the icon and the name on a line of its own below.
- **The person can choose another layout for a widget** (`CardLayout` in `lib/models/layout_config.dart`, the *Layout* menu
  of the widget dialog). The two rules above are *Automatic*, what a new widget has. `SmallCardBody` and `TallCardBody` draw
  every layout, so a card gives them its parts and never lays them out itself; what a card cannot say with those parts (a
  level's text colours, a number apart from its unit) reads `slot.layout`.
  - The page margin and the card's padding are the same in every layout, and the icon is always what gives way to the text.
  - **Big number (1u)** also takes a value that is a number, when it is readable beside the icon (no smaller than 70 % of a
    figure); a longer one is drawn as *Icon on top, left*. The person asked for it, so here a card may change with its value.
  - **Icon behind the text:** the icon is at a fixed place, faint through the alpha of its colour (`FaintIcon`), never the
    `Opacity` widget; a picture fills the card, under a dark fade. The text is at the bottom on 2u and 3u, in the middle on 1u.
  - The cards with a layout of their own have no choice of layout. The local light's button in switch mode has one: its
    *Automatic* is the plain button (icon and name), and the other layouts add the state.
- **Show only what is there.** A control the entity does not support is not drawn, and a page it does not need does not
  exist; a thermostat with one setpoint and two modes is one page, with the modes as a row under the setpoint.
- **Single-line text fitting & scrolling.** Strings on the display never wrap mid-word or clip silently unless explicitly instructed to truncate/wrap:
  - **Large display strings** (e.g. status headlines such as `Humidification`): try scaling down by up to **20%** (`0.8×` base font size) to fit on a single line without scrolling; if more than a 20% reduction would be needed, keep a readable size and scroll horizontally (`MarqueeText`: scroll to the end, pause, then reset to the beginning).
  - **Small/secondary strings** (e.g. extra attribute labels/values, compact metadata) and **page/popup titles**: do not shrink (shrinking would hurt legibility); always scroll with `MarqueeText` when wider than the viewing area.

## 2. Scrollables and swipes

A swipe that scrolls competes with the swipes that change the page, close a popup or open a drawer, so a scrollable is placed
so that it cannot be mistaken for one of them.

- **Use a horizontal scrollable with care, and not at all in a view whose pages change by a horizontal swipe.** Every popup
  with pages, and the main screen, changes page that way: a horizontal list, carousel or slider inside it would fight the
  page swipe, and one would lose by accident. Find another layout (a grid, a stepper, another page).
- **A vertical scrollable keeps ample margins to both the top and the bottom edge of the screen.** An up swipe near the
  bottom edge closes a popup (or opens the settings drawer on the main screen) and a down swipe near the top edge brings the
  notification drawer; a finger that starts a scroll too near an edge would do that instead, clumsily. Keep every
  scrollable at least **30 px inside the top and the bottom edge** (the edge gestures themselves use the outer 18 px), and
  put the fixed controls (a pinned Off or Clean button, the page dots, the title row) between the list and the edge rather than the
  list itself.
- **A list that reaches its end does not hand the swipe on:** the drag belongs to the list from the moment it starts, so
  scrolling to the end never closes the popup.
- **Prefer no scrolling at all** (see the anti-clutter pattern): a list that needs it is usually a page too many choices
  for one view.

*Not audited yet:* the existing horizontal and vertical scrollables have not been checked against these two rules.

## 3. Gestures

- **A tap does the primary action and a long press opens the popup.** An action that is easy to regret opens the popup
  on a tap instead (a thermostat, a `restart` button, a closed gas valve, anything behind a PIN). A card never changes
  ahead of the answer, and a tap does nothing while the entity is unavailable.
- **Taps are `onTap` / `onLongPress`, never `onPointerDown`**, so a swipe between pages always wins.
- **Main screen:** swipe left and right between pages, with no end (the last page comes round to the first); swipe down
  from the top edge for the notification area; swipe up on a page other than the first to go home.

## 4. Popups

A popup is a route over the main screen and is the whole screen. **Every popup follows this section, read-only ones (sensors, the info popups) as much as control ones.** It answers the same swipes as the main screen, wherever they start (`PopupSwipe`, `lib/widgets/popup_swipe.dart`):

- **Left and right step the pages, with no end in either direction.** Swiping on from the last page comes round to the
  first, and swiping back from the first goes to the last, as on the main screen (`LoopingPageView`: a page view that
  starts far from its ends and shows `children[i % n]`). The same holds for `prev` / `next` from the web console's LCD
  mirror.
- **A swipe can start anywhere, the screen edge included.** The page view reaches from edge to edge of the popup and is
  never inside a side margin. Each page draws its own backdrop and its own side margin, so the rounded rectangle
  swipes with its page under the finger. A swipe from the title row or the strip under the pages steps them as well.
- **Up closes the popup. Down brings the notification area down on top of the popup without closing it**
  (`PopupNavigation.openNotifications`, set by the main screen), as a swipe down does on the main screen.
- **A control that drags (a slider) takes its own drag first.**
- **The close button, and 12 s without a touch, close it.** A popup also closes when remote control of its entity is
  withdrawn, and applying a layout closes every popup. When Home Assistant disconnects (`haConnected == false`), every HA
  card (control and read-only sensor) clears its stale state and shows *Waiting for HA...*, and every open HA popup
  (both control popups and read-only sensor/info popups) closes while local (`openmixpad.*`) popups stay open.
- **The local light's slider is the exception to both.** It is an overlay above every route, so that the physical button can
  bring it up over an open popup and leave that popup as it was. It closes after 6 s when a long press opened it, or after
  the time set in the web console (Device Experience, 10 s by default) when the physical button did.
- **A popup with more than one page registers with `PopupNavigation`** (in `initState`, and unregisters in `dispose`) and
  steps with `PopupNavigation.stepLooping`, so the web console's prev / next buttons cycle its pages. A popup with one
  page needs nothing: the main screen already keeps `prev` / `next` from moving the page behind an open popup.
- **A new multi-page popup adds a test** that swipes from the edge, from the title and across both ends, and that
  closes with up and down (`test/popup_swipe_test.dart` is the model).

**Status:** the control popups (fan, climate, humidifier, water heater, vacuum, lawn mower) follow this, and so does the read-only climate popup. Every other popup does not yet: the multi-page ones (light, cover, valve, to-do, calendar, weather) keep their page view inside the side margin, stop at their first and last pages, and ignore a swipe down; the single-page ones (the read-only vacuum and lawn mower popups, camera, person, air quality, humidifier, water heater, media player, lock, alarm, switch, trigger and the read-only fan popup's siblings) ignore a swipe down. All are to be moved over to `PopupSwipe`, and the multi-page ones to `LoopingPageView` with full-width pages that carry their own backdrop.

## 5. Building blocks

Build a control popup from the shared pieces in `lib/widgets/popup_controls.dart`, so that the rules above are kept in one
place and a test can hold every popup to them:

- `ControlPopupShell`: the frame (title and close, pages edge to edge and endless, the dots, the swipes, prev / next, the
  12 s close, closing when remote control is withdrawn).
- `SetpointStepper` with `StepButton`: a value with big `-` and `+`, hold to repeat, one call 600 ms after the last tap or
  when the popup closes, limited to the entity's range.
- `OptionList` and `CellList`: the page of choices, or of any buttons: a vertical list of full-width 48 px buttons from the top, scrolling when there are more than fit, with a scrollbar in its own gutter. A pinned button or row (Off, Away, Clean) sits under the list, outside the scrolling part.
- `ChoiceCell`, `ButtonRow` and `BigButton`: a big button, a row of at most three of them under a setpoint, and the one primary action that fills a page (Start, Pause).

Used by the climate, humidifier, water heater, vacuum and lawn mower popups. The fan popup predates them and has its own layouts.
