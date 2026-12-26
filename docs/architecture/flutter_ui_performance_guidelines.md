# Flutter UI Performance & Embedded Graphics Guidelines
**Target Hardware:** Orvibo MixPad D1 (Rockchip RK3326 / Quad Cortex-A35, Mali-G31 GPU, 170x320 Display, Linux 4.4 DRM/KMS)

This document mixes three kinds of statements. Each rule is tagged so you know how much weight it carries:

| Tag | Meaning |
| :--- | :--- |
| **[Measured]** | Observed on the D1 with ftrace, cgroup counters and synthetic/real touch drags (2026-11-09). Numbers are from those runs. |
| **[Framework]** | Follows from how Flutter 3.0 / Skia work. True in general, but its cost was not measured on this device. |
| **[Unverified]** | A plausible rule carried over from earlier revisions of this document, with no measurement behind it. Treat the stated magnitude with caution. |

---

## 1. Platform Facts

| Item | Value | Tag |
| :--- | :--- | :--- |
| Flutter / Dart | Flutter 3.27.1, Dart 3.6.0 (Skia backend, no Impeller): the version of the local flutter-elinux SDK whose AOT snapshot the engine loads. Do not use APIs newer than Flutter 3.27. The measurements below were made on 3.0.4; on 3.27.1 a real-finger drag showed no measurable difference in frame intervals (see [`flutter_upgrade_plan.md`](flutter_upgrade_plan.md)). | [Measured] |
| Engine build | `libflutter_engine.so` of the flutter-elinux SDK, shipped in `bundle/lib`, **release mode**. The numbers below were measured on 2026-11-09 with the stock engine from `/rom/usr/share/libflutter`; the same drag measured the same on our engine and runner on 2026-11-15 ([`own_flutter_runner_plan.md`](own_flutter_runner_plan.md), step 3.4). No Dart VM service, so no DevTools, no timeline, no hot reload on the device. | [Measured] |
| Frame presentation | 60 Hz. Vblank events arrive every 16.6 ms while the UI animates; the DRM mode's nominal "2453 Hz" is not the frame rate. | [Measured] |
| Idle behavior | No frames are produced when nothing changes (0 GPU/VOP interrupts in 10 s). The process idles at about 2% of one core (its event loop woke ~66 times a second; since `a3515fe`, 2026-12-23, about 9 times). Measured again on 2026-11-21 on the dimmer page with a single 2u dimmer: 1.1–1.4% of one core. On that run the `gpu`, `vop` and `mali` lines of `/proc/interrupts` summed together still rose by 16–66 a second (not 0); the check in 7.2 reads only `gpu` and `vop`, and the three were not told apart, so whether this contradicts the zero above is open. On 2026-12-21 the same counters rose by 14–56 a second on the dimmer page, awake or asleep, while the UI's Dart and raster threads used about 0.3% of a core, so they are not UI frames ([`ui_performance_review.md`](ui_performance_review.md), review 2, finding 8). | [Measured] |
| Touch input | FT6336 reports at 96 Hz (10.4 ms spacing, max 14 ms). Kernel-to-userspace delivery is under 1 ms. Until `a3515fe` (2026-12-23) the runner's event loop woke about every 15 ms; it now wakes for each report, 0.2 ms later on average. | [Measured] |
| Touch-to-Dart latency | Median 12 ms from touch report to the Dart handler having the value (real finger), measured before `a3515fe`, which took about 7.5 ms on average off the first step. | [Measured] |
| GPU | Mali-G31 (Bifrost g2p0, kernel and userspace matched). During a drag it is 6–7% utilised and never leaves its lowest 200 MHz step. **The GPU is not the bottleneck; the CPU-side raster work (Skia plus the Mali userspace driver) is.** | [Measured] |
| CPU | Four Cortex-A35 cores online, `interactive` governor. During a drag the governor sits mostly at 1.2 GHz; forcing `performance` gave no extra frames. | [Measured] |

---

## 2. The Frame Budget, Measured

At 60 fps a frame has 16.6 ms. The simplest interactive page we have (the isolated test slider: five rounded rects, two gradients, one text) costs, **per frame**:

| Thread | CPU per frame | What it does |
| :--- | :---: | :--- |
| `io.flutter.ui` | ~3.5 ms | Dart: pointer handling, build, layout, paint recording |
| raster thread (shows up as a second `mixpad_gui` thread) | ~3.2 ms | Skia: turns the recorded picture into GL calls |
| `mali-cmar-backe` | ~0.7 ms | Mali userspace driver command thread |
| GPU hardware | ~1.3 ms busy | 1 vertex/tiler job + 1 fragment job |

Consequences:

- **An animating UI costs about 45% of one CPU core, however simple it is.** That is the floor for any continuous animation, and the reason the UI process must not sit under a 50% CPU quota (see §6).
- The raster thread also *blocks* about 11 ms per frame waiting for the page flip. That wait is not work, but it is included in Flutter's `rasterDuration` (see the HUD warning in §7).
- **Rule of thumb: each extra offscreen render pass costs about 1 ms of raster-thread CPU plus 0.5 ms on the Mali driver thread.** Derived from the blur case below (about 5 extra passes cost 5.4 ms + 2.4 ms). An effect that needs three passes eats a quarter of the frame on its own.

### What the 2026-11-09 investigation fixed

A slider drag on the dimmer page ran at 29 fps with stalls up to 47 ms. Four independent causes, all now fixed:

| Cause | Evidence | Fix |
| :--- | :--- | :--- |
| UI process capped at 50% of one core | Throttled in 30 of 53 cgroup periods (~1.5 s frozen out of 5 s) | `mixpad_gui` removed from the `userland` cgroup |
| Two of four cores offlined | 40 fps on two cores vs 54 fps on four (quota removed in both) | All four cores online |
| Blurred `BoxShadow` on the power button re-blurred every frame | 11 GPU jobs and 8.6 ms raster CPU per frame vs 2 jobs / 3.2 ms without it | Glow pre-blurred once into a `ui.Image` |
| `mixpad_webd` fetched six config namespaces on every `StateChanged` | `webd` + `dbus-daemon` + `configd` at ~28% of a core during a drag | Dimmer name cached (now ~8%) |

Result: 60 fps, no throttling, worst raster-thread stall 1 ms, raster CPU 3.5 ms per frame.

### What the 2026-12-21 review fixed

The second review ([`ui_performance_review.md`](ui_performance_review.md), review 2, which holds the measurements and the open findings) looked at sustained use instead of one interaction: memory over time, CPU at rest, and CPU while the display sleeps.

| Cause | Evidence | Fix |
| :--- | :--- | :--- |
| Flutter's image cache kept every camera snapshot (a new file name each second) | `mixpad_gui` 89 → 245 MB resident, ~160 MB of Mali memory, swap full, a ~60 ms raster stall on flash reads during a page change | Cache capped in `main()`; snapshots decoded by `SnapshotLoader`, one kept per card (§3) |
| `mixpad_webd` decoded and re-encoded every snapshot | 22% of a core on a camera page; a 45 KB frame written as 62 KB | A JPEG up to 1280 px written as it came (now 10–11%) |
| Animations kept running under the black veil of a sleeping display | 70–78% of a core asleep on animated pages | `PauseWhileAsleep` (§4.6): 1.0–1.8% asleep |
| The web console's Screen tab grabbed the LCD every ~2 s from a hidden browser tab | `mixpad_drm_view grab` processes in the trace | Polling stops while the page is hidden |

Result: memory flat at about 90 MB, a camera page at about 8% (UI) plus 10% (`mixpad_webd`), a sleeping display at idle cost.

---

## 3. Technique Cost Reference

| Technique / widget / effect | Cost on the D1 | Tag | Use instead |
| :--- | :--- | :--- | :--- |
| `BoxShadow(blurRadius > 0)`, `MaskFilter.blur` in a layer that repaints | ~5 extra render passes, +5.4 ms raster CPU, +2.4 ms Mali driver CPU **per frame** | [Measured] | Pre-blur into a `ui.Image` once (§4.1), or layered sharp shadows |
| Same blur, wrapped in `RepaintBoundary` | No improvement: still 11 GPU jobs per frame | [Measured] | Pre-blur into a `ui.Image` |
| Same blur, `RepaintBoundary` + `CustomPaint(isComplex: true)` | No improvement: the engine's raster cache did not pick the layer up | [Measured] | Pre-blur into a `ui.Image` |
| `canvas.drawImageRect` of a small pre-rendered image | Negligible (page total stayed at 3.5 ms raster CPU) | [Measured] | — |
| `drawRRect` / `drawRect` with solid colors, strokes | Cheap: five of them plus the rest of the slider fit in 3.2 ms | [Measured] | — |
| 2–3 stop `LinearGradient` shader created inside `paint()` | Affordable: the slider creates two per frame within the 3.2 ms above | [Measured] | Cache the `Shader` if the rect does not change; it is free to do |
| Card backdrop: one shared two-stop `LinearGradient` (`cardBackdrop` in `lib/widgets/card_backdrop.dart`) on every card, replacing the flat fill of most of them | **No measurable cost.** Worst case, three 1u Sensor-type cards whose titles all scroll: **77.2%** of one core with flat fills (runs of 75.6, 76.5, 78.6, 77.8) against **73.1%** with the gradient (74.8, 72.4, 72.9, 73.2), 30 s per run, `/proc/<pid>/stat` utime+stime; GPU and display interrupts 370-390/s before, 310-370/s after; no throttling either way. The difference is inside the run-to-run spread (the later build ran cooler or the governor sat lower; it is not a saving). A still page stays at 1.1-1.4%. | [Measured] 2026-11-23 | Keep it to two stops, no blur, no `Opacity`, no `ShaderMask`, no clip layer, and call the helper instead of writing a gradient in a card. A page whose titles scroll is expensive (about 75%) whatever the backdrop is |
| Live text that changes every frame (e.g. `NN%`) | Affordable (inside the 3.5 ms UI figure), **but** it forces everything sharing its layer to be re-rasterized | [Measured] | Give it its own `RepaintBoundary` |
| `BackdropFilter`, `ImageFilter.blur` | Expected to be worse than a mask blur: it must read back and blur what is behind it every frame | [Framework] | Do not use. Use a flat translucent color (`Color(0xF2121212)`) |
| `Opacity` widget, `ShaderMask`, `ColorFiltered` over a subtree | Each forces a `saveLayer`: at least one extra render pass (~1.5 ms CPU by the rule of thumb) for as long as it is on screen | [Framework] | Put alpha in the `Color` / `TextStyle`; tint with `color:` |
| `canvas.clipRRect` / `clipPath` / `ClipRRect` with anti-aliasing | Stencil or coverage work per frame; `Clip.antiAliasWithSaveLayer` adds a full pass | [Framework] | Draw the final shape directly (`RRect.fromRectAndCorners`); use `Clip.hardEdge` on rectangles. A rounded clip is costly without anti-aliasing too (§4.4) |
| Non-`srcOver` blend modes (`overlay`, `hardLight`, …) | May force a destination read, i.e. an extra pass | [Framework] | `BlendMode.srcOver` or direct color tinting |
| Continuous animation (pulsing, breathing, marquee, spinner) | ~45% of one core for as long as it runs, plus heat in a sealed wall box | [Measured] (floor from §2) | An animation on screen runs for as long as it is shown (owner's rule, 2026-12-22): make each frame cheap, never stop it while visible. Stop tickers only for what is not visible: the screen asleep, a page off screen, a page under a popup or the video, a closed drawer |
| Implicit animations (`AnimatedContainer`, `AnimatedPositioned`) for a 150–260 ms transition | Fine: they stop on their own | [Framework] | — |
| `flutter_svg` with complex vectors | CPU tessellation on every rasterization | [Unverified] | Icon fonts (`Icons.*`) or pre-rasterized PNG/WebP |
| Large images scaled at runtime | Decode + texture upload cost, memory in the image cache | [Unverified] | Ship assets at display size (170x320 or smaller) |
| Person avatars and media album art (`Image.file` of a 160x160 JPEG that `mixpad_webd` wrote to `/tmp/mixpad_pictures/`) | Shown correctly on the device (confirmed by eye, 2026-11-21); decode and raster cost not measured. The device fetches and scales the picture (about 130-200 ms once per picture), so the UI never decodes a large image | [Unverified] | Keep what the device writes at or under 160 px; measure before adding more pictures per page |
| `MarqueeText` for long titles in the Home Assistant popups and cards (media player, person, vacuum, lawn mower, calendar, to-do, climate, weather) | An overflowing line animates for as long as it is on screen. A 3u to-do card with two scrolling rows took **72–76% of one core** (raster thread 43–47%, Dart 19–20%, GPU and display interrupts about 400/s; SoC 51 °C idle to 53 °C within a minute), against **1.1–1.4%** for a dimmer page with nothing moving. That is above the ~45% floor of the continuous-animation row. A popup closes itself after 12 s without a touch; a card on a page does not | [Measured] 2026-11-21 (two scrolling rows; one row was not measured, so whether the cost grows per row is unknown) | Prefer short names; do not leave a page with a scrolling line on it as the resting page |
| Spinning fan icon on the Home Assistant fan card and popup (`FanSpinner`, a rotation that repeats while the fan is on, stopped when it is off) | A page with a 2u fan that is on and a 1u vacuum: **73–75% of one core** for the UI process (raster thread 48–50%, Dart 16–17%), at an average clock of about 700 MHz | [Measured] 2026-12-23 | Accepted by the owner (2026-11-21). Keep it to fans that are on; a page with no fan on, and no scrolling text, returns to idle |
| Flutter's image cache with pictures whose file name changes with their content (every picture `mixpad_webd` writes: a hash in the name) | With the default limits (100 MiB, 1000 images) every replaced camera snapshot stayed decoded as a GPU texture: on a page with a 2u camera card, `mixpad_gui` grew from 89 to 245 MB resident in a few minutes, the Mali driver reported about 160 MB for the UI's context, swap filled, and during a page change the raster thread then waited about 60 ms on flash reads (engine and driver code paged back in). The cache saves nothing here: a replaced picture is never asked for again | [Measured] 2026-12-21 | `main()` caps the cache (32 images, 8 MiB). A picture that changes often (a camera snapshot) is decoded by `SnapshotLoader` (`lib/widgets/snapshot_image.dart`): outside the cache, keeping only the one on show and the next one, at its own size or the 1/2, 1/4 or 1/8 of it that still fills the box (libjpeg-turbo decodes those sizes directly; any other size adds a CPU resize after the decode), and the GPU scales it to the box. Give any other `Image.file` a `cacheWidth` near its displayed size |
| `Process.run` / `Process.start` from Dart | Forks a process with a ~75 MB resident set; fine once at startup, not in a touch path | [Framework] | Talk to `mixpad_uid` over the existing socket |

---

## 4. Rules for Effects and Painting

### 4.1 Blur: pre-render it, never paint it live — [Measured]
A blurred shadow or glow is the single most expensive thing we have put on screen. On the stock engine it is executed as several GPU render passes with matching CPU work in Skia and the Mali driver, every frame in which its layer is re-rasterized. Neither `RepaintBoundary` nor `isComplex` avoids that here.

The pattern that works (see `_PowerButtonGlowPainter` and `_buildGlowImages` in `lib/main.dart`):

```dart
// Once, at startup, off the frame path:
final recorder = ui.PictureRecorder();
final canvas = Canvas(recorder);
canvas.drawRRect(
  rrect,
  Paint()
    ..color = glowColor
    ..maskFilter = MaskFilter.blur(BlurStyle.normal, Shadow.convertRadiusToSigma(8)),
);
final ui.Image glow = await recorder.endRecording().toImage(width, height);

// Every frame:
canvas.drawImageRect(glow, srcRect, dstRect, Paint());   // one textured quad
```

Notes on using it:
- Leave a transparent margin in the image that covers the shadow offset plus about three sigma of blur, or the glow is cut off.
- Render one image per visual state (on / off) and switch images; do not re-render on state change.
- Dispose the images in `dispose()`. A 182x84 image is about 61 KB.
- If the look can change, layered sharp shadows (two offset `RRect`s at `0x38000000` and `0x44000000`, as on the slider knob) are the zero-setup alternative.

### 4.2 What `RepaintBoundary` does and does not do — [Measured]
- It **does** stop a repaint from re-recording its neighbours on the UI thread. Wrap anything that changes every frame (slider, live percentage text, clock seconds) so it does not drag static content into its repaint.
- It **does not** make expensive content cheap to rasterize on this device. The whole frame is re-rasterized every time anything changes, and the engine did not raster-cache the stable layers in our tests. Do not rely on "it's behind a `RepaintBoundary`, so it's only drawn once".
- A cached or separately composited layer is clipped to its own bounds. If content paints outside its box (shadows, glows), put padding *inside* the boundary so the bounds contain it.

### 4.3 Avoid offscreen passes — [Framework]
Anything that calls `saveLayer` buys at least one extra render pass: the `Opacity` widget, `ShaderMask`, `ColorFiltered`, `Clip.antiAliasWithSaveLayer`, `BackdropFilter`. Budget about 1.5 ms of CPU per pass per frame. Apply alpha directly instead:

```dart
// Forces an offscreen layer:
Opacity(opacity: 0.5, child: Container(color: Colors.amber))

// Single pass:
Container(color: const Color(0xFFFF9500).withOpacity(0.5))
```

### 4.4 Clipping — [Framework]
Do not clip inside painters that update on touch. Compute and draw the final shape with `RRect.fromRectAndCorners(...)` rather than drawing an oversized rect and clipping it. Never animate `ClipPath` geometry during interaction.

This holds for any painter on a page that animates, since the whole screen is redrawn. To fill part of a rounded shape, clip to the plain rectangle of that part and draw the whole `RRect` (`paintProportionalBackdrop` in `lib/widgets/card_backdrop.dart`). [Measured] 2026-12-23: with `clipRRect(doAntiAlias: false)` Skia rebuilt a mask on every frame, 12–14% of the drawing time for one fan card, which fills with a gradient; without it, 0.3%. The flat colour of the light cards showed no such cost.

### 4.5 Gradients — [Measured]
Simple linear gradients are affordable even when the shader is created in `paint()`. Prefer 2–3 stops, and cache the `Shader` when the geometry is constant. Radial and sweep gradients with many stops are untested here; measure before adopting them on a moving widget.

### 4.6 Animation discipline — [Measured]
Because any animating frame costs ~45% of a core, an animation that never stops is a permanent load on a fanless device in a wall box. Run tickers only during explicit transitions and make sure they complete. After changing UI code, confirm the device goes back to ~2% CPU and zero GPU interrupts when left alone.

While the display is asleep, `PauseWhileAsleep` (`lib/services/display_state.dart`) turns `TickerMode` off for the navigator (every page and popup), the two drawers and the notification popup, so a scrolling title or a spinning fan under the black veil no longer asks for frames. Timers that rebuild a widget (a media position, a running timer, `MinuteTicker`) are not tickers and still run. An overlay meant to animate on a sleeping screen (the voice overlay, the BLE identify overlay, the LCD deghoster) is built outside it; keep any new one outside too. [Measured] 2026-12-21 on three pages of 1u and 2u fan (on), weather, lawn mower (mowing) and vacuum (cleaning) cards: awake, 70–78% of one core and 380–600 GPU and display interrupts a second; asleep, 1.0–1.8% and 37–62 a second (the idle rate of the dimmer page), back to ~71% within 3 s of waking. Before this change the page under the veil should have cost the same asleep as awake (the veil was drawn over it; not measured).

The pages also stop while something hides them: a popup that has finished opening (every popup is a route with `opaque: false`, so the page under it would otherwise keep building and animating), and the video player. `PopupCoverObserver` (`lib/services/popup_cover.dart`), the navigator's observer, reports when a route above the first one has finished opening and stops reporting it as soon as that route starts closing, so the page is moving again when it shows through; the home screen turns `TickerMode` off for its pages while that is true or while the video overlay is up. The popups themselves, the open drawers and the notification popup keep animating. [Measured] 2026-12-21, this build against the one before it, 8 s windows: the fan popup (which spins itself) over a page with a spinning 2u fan and a 1u vacuum, 85% of one core on average before (79, 91, 86) and 76% after (six runs, 72–79), the same ~620 interrupts a second since the popup still animates; a 15 fps 640x360 camera stream over a page with a spinning fan and a weather card, 80–83% before and 15–17% after, interrupts 655–674 a second before and 183–205 after. The video player is its own process (`mixpad_gui --play-media`) and is not in these figures.

The notification shade and the quick-settings sheet are always built, off screen while closed, so a long notification title in a closed shade would keep scrolling. `TickersWhileShown` (`lib/widgets/tickers_while_shown.dart`) keeps each drawer's tickers on while it is open and for its 260 ms slide-out, then off until it opens again; a marquee then goes on from where it would be. Wrap any new panel that stays built while hidden the same way. [Measured] 2026-12-23 on the dimmer page with one notification whose title overflows its row: 53% of one core and ~395 interrupts a second with the shade closed before, 1.3% and 41–65 a second after.

**Move things at paint time under a `LayoutBuilder`.** An `AnimatedBuilder` or a transition such as `RotationTransition` rebuilds on every frame, and in the pinned Flutter version a widget rebuilt under a `LayoutBuilder` makes that `LayoutBuilder` lay out again, with everything up to the next relayout boundary. A `RepaintBoundary` does not stop it. Use a `Flow` whose delegate takes the animation as `repaint`: it only repaints, and it is a repaint boundary itself (`_ScrollDelegate` in `marquee_text.dart`, `_SpinDelegate` in `fan_widget.dart`). To check a widget, put a painter that counts its paints around it, as `marquee_text_test.dart` does. [Measured] 2026-12-23: 28–33% less work on the UI thread per page.

**Move text in quarters of a device pixel.** Skia's text cache keeps an entry for every other fraction and searches them all on each frame, so a scrolling line costs more the longer it runs ([`ui_performance_review.md`](ui_performance_review.md), finding 18).

### 4.7 Assets and vectors — [Unverified]
Pre-scale bitmaps to their display size, and prefer icon fonts or pre-rasterized images over runtime SVG. These are standard embedded-Flutter advice; neither has been measured on the D1.

---

## 5. State and Input Architecture

### 5.1 No root `setState()` during a drag — [Framework]
Never call `setState()` on the home screen or the `PageView` owner from a per-move callback. Use `ValueNotifier<T>` + `ValueListenableBuilder<T>` so only the knob and its label rebuild:

```dart
// Inside slider onChanged:
_brightnessNotifier.value = newPosition;   // rebuilds only its listeners
```

One remaining instance: `onDragStateChanged` calls `setState` on the home screen at the start and end of every drag (it swaps the `PageView` physics). It runs once per gesture, not per move, so it is tolerable, but it rebuilds the whole screen on the first touch frame. Moving `_isUserDraggingSlider` to a `ValueNotifier` would remove it. **[Unverified]** as a visible problem.

### 5.2 Suppress IPC echoes while touching — [Framework]
The daemon echoes every brightness change back. The UI must ignore incoming dimmer state while the user is dragging and for about 2 s after the last touch, or the knob fights the finger. Never let an incoming message call `setState()` while a gesture is in flight.

### 5.3 Throttle what you send, not what you draw — [Measured]
The knob follows the finger every frame; the brightness command is rate-limited separately in `HardwareService` (currently one send per 250 ms plus a trailing send). Keep that separation. Two things to know about the current setting:
- At 4 sends a second with `FadeMs = 0`, the **lamp** visibly steps four times a second during a drag. That is lamp latency, not UI latency, and it is easy to mistake one for the other.
- The 250 ms figure predates the fix for the D-Bus storm that each send used to set off. With that fixed, a faster rate (50–100 ms) and/or a short fade in `mixpad_dimmerd` should make the lamp track more smoothly. **[Unverified]** — measure daemon CPU during a drag before and after changing it.

### 5.4 Keep the Dart side cheap — [Framework]
- No JSON encoding, file I/O or `Process.run` per pointer event. Per-move work should be arithmetic and a notifier write.
- Avoid allocating `Paint`, `Path` and `Shader` objects per frame where a field would do; garbage collection pauses land on the UI thread.
- Do not log per frame or per touch event.

### 5.5 An entity update rebuilds only its card — [Framework]
Home Assistant entities live in `HaEntityStore` (`lib/services/ha_entity_store.dart`), not in the home screen's state. A card listens to the store's notifier for its own entities (`store.watch(ids)` in `TileSlotView`), and the store keeps the same `HaEntityState` object for an entity whose JSON did not change, so a change rebuilds only the cards that show it. `mixpad_uid` sends the UI only the entities that changed (`"partial": true`). Do not read entities through a `setState` on the home screen; listen to `store.entity(id)`, `store.watch(ids)` or, for a widget that needs the whole set, `store.all`.

---

## 6. System-Level Requirements (outside the Flutter code)

These are not Flutter rules, but breaking any of them makes correct Flutter code look slow. All **[Measured]**.

- **No CPU quota on `mixpad_gui`.** A 50% quota throttled the UI in more than half of all 100 ms periods during a drag. `proc_limits.sh` keeps the UI out of the `userland` cgroup. Check: none of the thread IDs in `ls /proc/$(pidof mixpad_gui)/task` may appear in `/dev/cgroup/cpu/userland/tasks`.
- **All four cores online.** With two, the UI/raster/Mali threads wait behind daemons and Wi-Fi kernel threads. Check: `cat /sys/devices/system/cpu/online` → `0-3`. This is bench-validated only for temperature (~52 °C); see the warning in `lean_system_and_boot.md` ([private research repository](https://github.com/bennydiamond/openmixpad-d1-research)).
- **Daemons must be quiet during interaction.** A daemon that does a D-Bus round-trip per `StateChanged` multiplies every UI command into dozens of calls. See [`dbus_daemons_and_ipc.md`](dbus_daemons_and_ipc.md) §7.3.
- **No periodic shell work above the UI's priority.** A supervisor loop running `pidof` chains every 5 s cost 23–37% of a core for about a second each time and showed up as a rhythmic hitch.
- **GPU drivers are not the lever.** The GPU is under 10% utilised; updating Mali/EGL libraries would not have helped any of the problems found so far.

---

## 7. Measuring on the Device

**Tooling: [`tools/perf/`](../../tools/perf/README.md).** `tools/perf/perf_capture.sh -p 1 <label>` injects a drag, traces it and prints frame rate, GPU jobs per frame, per-thread CPU, competing tasks and throttling in one summary; `-f` records a real finger instead. The sections below explain what it measures and give the same checks by hand.

The engine is release-only, so measurement is done from outside the app. The device has `ftrace` (with `sched`, `irq`, `mali`, `drm`, `power` events), `dbus-monitor`, `top` and `vmstat`; it has no `perf`, `strace` or `gdb`.

### 7.1 Warning: the in-app HUD under-reports — [Measured]
The frame HUD on the test page (`FPS | UI | GPU`) is built from `FrameTiming`:
- Its `GPU:` figure is `rasterDuration`, which **includes ~11 ms of waiting for the page flip**. It showed 23 ms while the raster thread was using about 3 ms of CPU.
- Its `FPS` figure is derived from `totalSpan` and showed 43 FPS while the display was flipping 58–60 times a second.

Use it to compare two builds on the same page, not as an absolute number, and never as evidence that the GPU is slow.

### 7.2 Quick checks (no tools needed)

```sh
# 1. Is the UI being CPU-throttled?  Run before and after a drag; nr_throttled must not grow.
cat /dev/cgroup/cpu/userland/cpu.stat

# 2. Per-thread CPU of the UI (ticks, 100 per second per core). Sample before/after a drag.
P=$(pidof mixpad_gui); for t in /proc/$P/task/*; do echo "$(cat $t/comm) $(awk '{print $14+$15}' $t/stat)"; done
#    io.flutter.ui = Dart; the second thread named mixpad_gui = raster; mali-cmar-backe = GPU driver.

# 3. Is anything else busy while you drag?  All mixpad_* daemons should stay in low single digits.
top -d 1

# 4. Does the UI go quiet when left alone?  Both counters must stop increasing.
grep -E "gpu|vop" /proc/interrupts
```

### 7.3 Counting render passes with ftrace — [Measured]
The number of GPU jobs per frame is the most direct sign of offscreen passes. One clean frame is 2 jobs (one vertex/tiler, one fragment), so about 120 `mali_JM_SUBMIT` events a second at 60 fps. The blurred power button produced about 11 per frame.

```sh
cd /sys/kernel/debug/tracing
echo 0 > tracing_on; echo > trace; echo 8192 > buffer_size_kb
echo 1 > events/mali/mali_JM_SUBMIT/enable
echo 1 > tracing_on;  sleep 5;  echo 0 > tracing_on      # drag the widget during the 5 s
grep -c mali_JM_SUBMIT trace                             # ~600 expected for 5 s at 60 fps
echo 0 > events/mali/mali_JM_SUBMIT/enable; echo > trace; echo 1408 > buffer_size_kb; echo 1 > tracing_on
```

Adding `events/sched/sched_switch` to the same capture shows, per thread, time on CPU and time spent runnable but waiting (which is what a quota or a busy neighbour looks like).

### 7.4 Repeatable input — [Measured]
Finger drags are not repeatable enough to compare two builds. Writing `struct input_event` records to `/dev/input/event1` injects touches that the UI cannot tell from real ones. The FT6336 driver uses multitouch protocol A; one report is `ABS_MT_TRACKING_ID`, `ABS_MT_TOUCH_MAJOR`, `ABS_MT_POSITION_X`, `ABS_MT_POSITION_Y`, (`BTN_TOUCH 1` on the first report), `SYN_MT_REPORT`, `SYN_REPORT`; release is `BTN_TOUCH 0`, `SYN_MT_REPORT`, `SYN_REPORT`. Use 100 Hz to match the real panel. A synthetic drag on the dimmer page moves the real lamp. `tools/perf/touchinject` implements this.

### 7.5 Existing tools
- `tools/perf/perf_capture.sh` + `analyze.py` — the capture and summary described above; `touchinject` / `touchrec` for synthetic and recorded touches.
- `mixpad_touch_stats` — touch report rate and jitter from `/dev/input/event1`.
- `mixpad_dbus_stats` — D-Bus message rates per sender/member; use `-dimmer` during a drag.
- `http://<device>/api/screen/capture` — a PNG of the current frame, useful to confirm a refactor did not change pixels (takes ~0.8 s; not a timing tool).

### 7.6 Remote profiling status
There is no Dart DevTools path today: the device runs a release engine. The local flutter-elinux SDK cache does contain `elinux-arm64-profile` and `-debug` engine artifacts for the same Flutter version, so a profile-mode build with a VM service is conceivable, but the flutter-elinux runner currently fails to link against the device sysroot and this route is **untested**.

---

## 8. Checklist Before Shipping a UI Change

1. No `blurRadius > 0`, `MaskFilter.blur`, `BackdropFilter`, `Opacity`, `ShaderMask` or anti-aliased clip in anything that is on screen while something animates or is dragged.
2. Anything that changes every frame has its own `RepaintBoundary`, and moves at paint time if it is under a `LayoutBuilder` (§4.6).
3. No `setState()` above the changing widget in a per-move or per-tick callback.
4. No ticker left running when the screen is static.
5. After deploying: run `tools/perf/perf_capture.sh -p 1 <label>` (or the manual checks in §7) and confirm ~60 fps, about 2 GPU jobs per frame, no throttling and quiet daemons.
6. Leave the device alone for 10 s and confirm the GPU/VOP interrupt counters stop.
7. Compare a screen capture against the previous build if the change was meant to be invisible.

---

## 9. Open Questions

- Why the engine's raster cache does not cache stable layers here (tested with `RepaintBoundary` and `isComplex`). Until this is understood, assume nothing is cached.
- Cost of `PageView` swipes (a page that is not on screen costs nothing: measured 2026-12-21, see [`ui_performance_review.md`](ui_performance_review.md)), the notification/settings sheets (`AnimatedPositioned` over a translucent full-screen container) and the native Material `Slider`: none were measured.
- SoC temperature with four cores online inside a sealed wall box.
- Whether part of the originally reported "3/4 second" lag was the 4 Hz lamp stepping (§5.3) rather than the knob.
