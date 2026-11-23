# The LCD UI process, and how the widget preview is drawn offscreen

This document owns two things: how the touch UI on the LCD is put together as a process (who tells it what
to draw, and how a widget gets from a saved setting to a card on the screen), and the technique behind the
**widget preview** in the web console's widget dialog, with the reasons it is built that way.

The UI's files, build and deploy are in the [Flutter UI README](../../src/ui/mixpad_flutter_gui/README.md);
the web API and the dialog are in [`web_api_and_ha_integration.md`](web_api_and_ha_integration.md). This
document is about *why*. If you are about to draw a widget anywhere other than the Flutter UI, read §3 first.

**Status (2026-11-22).** The preview works end to end in tests (a real PNG is produced in the Flutter test
suite) and is deployed on the device. Its render time and GPU memory on the RK3326 are **not measured**.

Things below are marked **from the source** (read in this repository), **measured**, or **not verified**.

## 1. The LCD UI process

**One process draws the screen.** `mixpad_gui` (our runner, built from `elinux/runner/`) hosts the Flutter
engine and our Dart code (`libapp.so`). It draws straight to DRM/KMS through GBM and the Mali GPU: there is
no compositor, and it needs exclusive use of the display. The screen is 170x320, portrait. The UI does not
speak D-Bus. **From the source.**

**It is told what to show over one socket.** `mixpad_uid` owns the other end: a Unix socket
(`/tmp/mixpad_ui.sock`, fallback TCP `127.0.0.1:9090`) carrying newline-delimited JSON. The UI sends touch
and state reports (`dimmer`, `wake_display`, `state`, `camera_stream`); `mixpad_uid` sends what to display
(`dimmer_state`, `display_state`, `set_entity_name`, navigation, `set_layout`, `set_main_page`, Home
Assistant entity states, and, since the preview, `preview_widget` and `preview_clear`). Everything else
(`mixpad_webd`, the configuration daemon) reaches the screen through `mixpad_uid`, over D-Bus
(`org.mixpad.UI`). The message list is owned by the [Flutter UI README](../../src/ui/mixpad_flutter_gui/README.md).

**How a widget gets on the screen.**

1. The person edits a page in the web console. `mixpad_webd` saves it in the configuration daemon
   (namespace `ui`, keys `pages` and `main_page`), which validates it (`validateUIPage`: at most 3 units
   per page, known widget types and sizes, a known accent).
2. `mixpad_uid` hears of the change and pushes the layout to the UI as `set_layout` / `set_main_page`.
3. The UI parses it (`lib/models/layout_config.dart`) and every page is drawn by **one widget,
   `TileSlotPage`** (`lib/widgets/tile_slot_view.dart`), which picks the card for each slot: the local light
   by `_buildMainWidget` in `lib/main.dart`, a Home Assistant entity by its domain (`sensor`, `climate`,
   `cover`, `camera` and so on), using the entity states `mixpad_uid` forwards.

So there is exactly one place where a widget's layout is decided: Dart code in `lib/`, running in the UI
process. Fonts, sizes, the way a name scrolls, which lines a 2u card drops when it is short of room, the
colours: all of it is there and nowhere else.

## 2. The problem: show a widget before it is saved

The widget dialog lets a person choose an entity (or the local light), a size, a name and an accent. They
wanted to *see the result before saving it*, and to keep adjusting. A new widget is not on any page yet, so
there is nothing on the screen to look at.

Three requirements, in the order the user stated them:

1. **Do not write a second copy of the widgets.** Any drawing of a card done in the web page (HTML and CSS)
   would have to be kept in step with the Dart code by hand, and every change to a card would need two
   edits. It would drift, and a preview that disagrees with the screen is worse than none.
2. **Do not interfere with what is on the LCD.** The screen is the device's face: it shows the page
   someone is using, may be asleep at night, may be playing a camera, and a touch on it can switch a light.
3. **Work for a widget that is not saved.**

## 3. Options we considered

| Option | Result |
| :--- | :--- |
| **Mimic the cards in HTML and CSS** in the dialog | Rejected by the user. It is the duplicate code of requirement 1: every card in Flutter (a dozen domains, three sizes, many states) would need a second implementation and a second set of fixes. |
| **Show the draft alone on the real LCD** and capture the screen with the existing `/api/screen/shot` (ffmpeg `kmsgrab`) | Built first and deployed. It satisfies requirement 1 (the real cards draw it) but breaks requirement 2: the draft covers whatever is on the LCD, wakes a sleeping display, shuts the popups, and needs an end condition (a 20 s timeout, an 8 s keep-alive from the page, "a touch ends it"), plus a capture that lags by about a second. The user asked for something that does not take the screen over. |
| **A second Flutter process just for rendering** | Not built. It would fight the UI for the DRM device and the GPU, and the device has little RAM. |
| **Compile the same widgets to Flutter web** and run them in the dialog | Not built. It also reuses the layout code, but it needs conditional imports around the native video and socket code and a renderer bundled with the page (the build has no network), for no gain over the option below. |
| **Draw offscreen, inside the running UI, and send a PNG** | **Chosen.** Real card code, nothing shown, no screen state touched. |

## 4. The technique: an offscreen render tree

Flutter does not need a screen to draw. A widget is turned into render objects, laid out, painted into
layers, and a layer can be rasterised to an image: the screen is only one place the result may go. Flutter's
own golden tests do exactly this. We do it in the production UI, in
[`lib/services/offscreen_render.dart`](../../src/ui/mixpad_flutter_gui/lib/services/offscreen_render.dart),
`renderWidgetToPng(widget, size:, pixelRatio:)`:

1. Make a `RenderRepaintBoundary` and put it under a `RenderView` of our own whose configuration is *tight
   constraints of exactly the size asked for* (so the widget is laid out at 170x320 whatever the real screen
   is doing).
2. Make a `PipelineOwner` and a `BuildOwner` of their own. These are the objects the real app owns once;
   a second set has no connection to the real tree, the real frame schedule or the display.
3. Attach the widget to the boundary (`RenderObjectToWidgetAdapter`), then run build, layout, compositing
   bits and paint by hand, twice (a builder that runs during layout can ask for another build).
4. `boundary.toImage(pixelRatio: 2)` and encode as PNG. The picture is 340x640 for a 170x320 page.
5. Always release everything (`finally`): unmount the tree, dispose the render view and the focus manager.
   It returns null if anything went wrong; it never throws into the UI.

The widget handed to it is built by `_previewTree` in `lib/main.dart`. Nothing is inherited in a private
tree, so it wraps the widget in the `Directionality`, `MediaQuery` and `Theme` of the live app, and a black
`Material`, then puts **`TileSlotPage` with a one-slot page** under them, given the same `_buildMainWidget`,
`haEntities` and `haConnected` the real pages use. That is requirement 1: the preview is not a copy of
the widget code, it *is* the widget code, so a change to a card changes the preview with no further work.
It is also why the preview shows the real current state of the chosen entity.

The live screen is untouched (requirement 2): nothing is added to the live widget tree, no `setState`
runs, no overlay is shown, no touch can reach the draft, and the display is not woken. The only effect is a
file and a short burst of CPU and GPU work.

## 5. The path from the dialog to the picture

```
web dialog --POST /api/screen/preview {slot}--> mixpad_webd
    validates the slot with the configuration daemon's own rules (configd.ValidateWidgetSlot)
    deletes the old /tmp/mixpad_preview.png
    adds the state of the draft's entity (the UI only knows entities that are on a page)
    --D-Bus org.mixpad.UI.PreviewWidget--> mixpad_uid
    --socket {"cmd":"preview_widget","slot":{...},"entities":{...}}--> mixpad_gui
    _renderPreview -> renderWidgetToPng -> writes /tmp/mixpad_preview.png.tmp, renames it
mixpad_webd (polls up to 4 s for the file) --200--> web dialog --GET /api/screen/preview--> the PNG
```

Details that matter:

- **The draft is held to the rules of a saved widget.** A draft that would be refused when saving is
  refused here (400 with the reason), by the same validator, so the preview cannot show something that
  cannot exist.
- **The file is the hand-off.** The UI and `mixpad_webd` are separate processes on the same device, and a
  file in `/tmp` (RAM) is the simplest channel for a small picture. It is written under another name and
  renamed, so a reader never sees half a picture. `mixpad_webd` deletes the old file before asking, so the
  picture it returns always answers the latest request; a missing picture is a 504 after 4 s, not a stale
  one.
- **Changes are coalesced.** The dialog sends the draft 300 ms after the last keystroke, and discards a
  reply that comes after a newer request. In the UI, a draft that arrives while one is being drawn replaces
  the one waiting, so typing cannot queue up work.
- **Nothing is kept.** Closing the dialog, saving, or going back to the list sends `DELETE`, which removes
  the file. There is no timeout and no keep-alive, because nothing on the screen needs ending.

## 6. Limits

- **One picture, not a live view.** A widget bound to an entity shows the state it had when drawn. Nothing
  animates (a scrolling name is still, a fan does not spin).
- **No video.** A camera card shows its placeholder, because the picture comes from the video pipeline and
  the page refresh, which a private tree does not join.
- **The entity's state is the one `mixpad_webd` last had.** It travels with the draft, so a widget that is on no page is drawn with real data. Network images only if they are already on the device. A person avatar uses the picture file the
  entity already carries.
- **Cost not measured.** Rasterising a 340x640 picture on the RK3326's Mali GPU should be quick, but
  neither the time nor the memory was measured, and it competes with the live UI for the same GPU while it
  runs. If the screen stutters while a person types in the dialog, measure it (the method is in
  [`flutter_ui_performance_guidelines.md`](flutter_ui_performance_guidelines.md)) and raise the debounce.
- **API tied to Flutter 3.27.** `RenderView`, `ViewConfiguration` and `RenderObjectToWidgetAdapter` are
  framework internals; a newer Flutter changes some of them (the adapter is replaced by `RootWidget`). The
  helper is one small file, and the test below tells you when it breaks. See
  [`flutter_upgrade_plan.md`](flutter_upgrade_plan.md) before moving Flutter versions.

## 7. Rules for whoever changes this

- **Never draw a widget in the web page.** If the preview looks wrong, fix the Dart card, not the page.
  The page only shows a picture.
- **A new card needs nothing for the preview**: it is drawn by `TileSlotPage` like any other. A new widget
  *type* must be added to `validateUIPage`, as before, and the draft is then accepted.
- **Keep the draft out of the live tree.** Do not add an overlay or a state field to show it on the LCD, and
  do not let it send commands (`_buildMainWidget` is called with real handlers, but nothing can touch the
  private tree, so none can fire).
- **Testing.** `switch_mode_test.dart` sends `preview_widget` and checks that a PNG of 340x640 is written,
  that nothing from the draft is on the live screen, that a light draft sends no dimmer command, and that
  `preview_clear` deletes the file. In `flutter_test` the continuations of offscreen drawing run in the
  test's fake-async zone, so wait with a loop of `tester.runAsync(delay)` and `tester.pump()` until the file
  exists; waiting inside `runAsync` alone never finishes.
  `webd/screen_preview_test.go` covers the endpoint (served PNG, 404 after delete, 504 when nothing is
  drawn, a stale picture never answering a new request, the validator's refusals).
