# UI Performance Reviews

Dated reviews of how the LCD UI (`mixpad_gui`, the Flutter app in `src/ui/mixpad_flutter_gui`) and the daemons that
feed it use the device: what was measured, what was found, what was fixed and what is still open. The rules that
come out of a review live in [`flutter_ui_performance_guidelines.md`](flutter_ui_performance_guidelines.md), which
also explains the measuring tools (§7); this file keeps the evidence and the state of each finding.

Each review is a section, newest first. A finding is **Fixed** (with the commit), **Open**, or **Not a problem**.
Numbers are **[Measured]** on the device unless marked **[Code review]**: found by reading the code, not measured.

---

## Review 2: 2026-12-21

### State of the project compared with review 1

| | Review 1 (2026-11-09) | Review 2 (2026-12-21) |
| :--- | :--- | :--- |
| Question asked | Why does a slider drag on the dimmer page stutter? | Does the UI stall, use too much memory, or keep the device busy for nothing, over hours of normal use? |
| What was measured | One interaction: frame rate, frame cost, throttling during a drag | Sustained use: resident memory and GPU memory over 16 minutes on a camera page, per-thread CPU at rest, CPU with the display asleep, CPU with animated pages shown and hidden |
| UI at that time | One dimmer page, a test page | Home Assistant cards for some 40 domains, camera snapshots refreshed every second, popups, notifications, voice overlay, LCD deghoster |
| Result | 29 fps with 47 ms stalls → 60 fps, worst stall 1 ms (four fixes, see the guidelines §2) | Memory stable instead of growing until swap filled; daemon CPU on a camera page halved; a sleeping display costs 1–2% of a core instead of 70–78% under animated cards |
| Still open after the review | Raster cache, sheet and swipe costs (guidelines §9) | See *Open findings* below: per-entity updates, the runner's vsync, animations under popups and video, voice CPU |

Review 1 made interaction fast; the UI has since grown from one page to a Home Assistant dashboard, and the cost that
grew with it was background cost: work done while nobody touches the screen or nobody can see it. Review 2 measured
that cost and removed its three largest parts.

### Device and build

- Device: MixPad D1 on the bench (RK3326, 4× Cortex-A35, Mali-G31, 480 MB RAM, 30 MB zram swap), linked to the dev
  Home Assistant (`scripts/ha.sh`).
- Before the fixes: `main` at `32b2d1c`. Fixes, in order: `3ed4355`, `ea9eccb`, `522539c`, `8fc6e91` (merged into
  `main` as `44cf723`), then `c0e10d5` (branch `perf/pause-animations-asleep`, not merged when this was written).
- The dev deploy over SSH leaves the UI's threads at nice −15 (finding 9); all the figures below were taken in that
  state, before and after alike.

### Method

- CPU: `utime + stime` from `/proc/<pid>/stat` and `/proc/<pid>/task/*/stat`, over 30 or 60 s windows, given as a
  percentage of one core.
- Interrupts: the `gpu`, `vop` and `mali` lines of `/proc/interrupts` summed, per second.
- Memory: `VmRSS` of `mixpad_gui`, the UI's pages in `/sys/kernel/debug/mali0/gpu_memory` (4 KiB each),
  `MemAvailable` and `SwapFree` from `/proc/meminfo`.
- Stalls: an ftrace capture of `sched_switch`, `sched_wakeup`, `mali_JM_SUBMIT` and `drm_vblank_event` across a page
  change.
- Animated pages: three test pages of 1u and 2u cards: two fans that are on (spinning icon, one title long enough to
  scroll), rainy and sunny weather (animated icons), two mowing lawn mowers and a cleaning vacuum (moving status
  icons).

### Fixed findings

**1. Every camera snapshot stayed in memory as a GPU texture. Fixed: `ea9eccb`.**
`mixpad_webd` writes each snapshot to a new file whose name carries a hash of its content, so Flutter's image cache
(100 MiB, 1000 images by default) saw a new picture every second and kept every one.

| On a page with a 2u camera card | Before | After (16 minutes) |
| :--- | :--- | :--- |
| `mixpad_gui` resident memory | 89 MB, growing to 222–245 MB within minutes | 88–91 MB, flat |
| Mali memory of the UI's context | ~41,000 pages (~160 MB) | 1,758–2,148 pages (7–8.4 MB) |
| `MemAvailable` | ~148 MB | ~242–251 MB |
| Free swap (of 30 MB) | 1.2 MB | 18.6–19.2 MB |

With memory that tight, `kswapd` reclaimed the engine's and the driver's code pages; during a page change the
raster thread then waited about 60 ms on flash reads to fault them back in, a visible stall. The fix caps the image
cache in `main()` (32 images, 8 MiB) and decodes snapshots with `SnapshotLoader` (`lib/widgets/snapshot_image.dart`),
outside the cache, keeping only the picture on show and the one being decoded: one picture per card at rest, two
while the next one is decoded. Notification pictures got a `cacheWidth`.

**2. `mixpad_webd` decoded and re-encoded every snapshot. Fixed: `ea9eccb`.**
It decoded each frame in Go, scaled it to 640 px and encoded it again at quality 85, once a second per camera on
screen: 22% of a core on a camera page at rest. The camera's own 640×360 JPEG of about 45 KB came out at about
62 KB: a re-encode at a higher quality spends more bytes, and encodes the first encoder's artefacts as detail. A JPEG
whose long side is at most 1280 px is now written as it came; a larger one is asked from Home Assistant's camera
proxy at 640 px (Home Assistant scales by n/8 while decoding); only a PNG, a CMYK JPEG or a frame still too large is
decoded and encoded on the device. A snapshot identical to the one on show is not sent to the UI again. `mixpad_webd`
went from 22% to 10–11% of a core on the camera page. The details are in
[`web_api_and_ha_integration.md`](web_api_and_ha_integration.md).

**3. The UI's decode of each snapshot. Reduced: `8fc6e91`.**
After fix 1 the UI decoded each snapshot to the exact size of its card (about 332×187 for 640×360); Skia decodes a
JPEG at the nearest 1/2, 1/4 or 1/8 scale libjpeg-turbo supports and then resizes the rest of the way on the CPU.
The UI now asks only for the picture's own size or an exact 1/2, 1/4 or 1/8 of it, and the GPU scales it when
drawing.

| Decode thread (`io.worker.1`) per snapshot | |
| :--- | :--- |
| Before fix 1 (decoding the 62 KB re-encoded file, ftrace) | ~13 ms |
| After fix 1 (exact card size: decode + CPU resize) | 40–73 ms per burst, ~47 ms on average |
| After fix 3 (native size, 59 snapshots in 60 s) | ~19.5 ms |

The UI as a whole went from 10% to 8% of a core on the camera page, for about 1.5 MB more GPU memory. Why fix 1
raised the cost above the 13 ms of the original is not proven: on a host the exact-size decode measured cheaper
(1.2 ms against 1.6 ms for the native size), and on the device the cores spent 37% of the time at their lowest
408 MHz step once the total load fell, which stretches a short burst. The figure after fix 3 is the one to compare
against in the next review.

**4. Animations kept running while the display was asleep. Fixed: `c0e10d5`.**
Asleep, the UI draws a black veil over the page and the backlight is off, but every running animation (a scrolling
title, a fan icon, a weather icon, a moving status icon) still asked for frames, each built, rasterised and flipped.
`PauseWhileAsleep` (`lib/services/display_state.dart`) now turns Flutter's `TickerMode` off for every page, popup and
drawer while the display is asleep. The voice overlay, the BLE identify overlay and the LCD deghoster stay outside
it, because they are meant to show on a sleeping screen.

| Test page | Awake: CPU, interrupts/s | Asleep: CPU, interrupts/s |
| :--- | :--- | :--- |
| Three 1u cards (fan, weather, mower) | 77%, 537 | 1.8%, 60 |
| 1u vacuum and 2u fan | 78%, 603 | 1.0%, 37 |
| 2u weather and 1u mower | 70%, 378 | 1.3%, 62 |

Within 3 s of waking, the UI was back at 71%: the animations resume. The raster thread accounted for 14 of the 23 s of
CPU per 30 s window while awake. Before this fix a sleeping display cost what the page cost awake (the veil was
drawn over it); that state was not measured separately.

**5. The web console polled the LCD while its tab was hidden. Fixed: `522539c`.**
The Screen tab grabs the LCD (`/api/screen/shot`, which runs `mixpad_drm_view grab`) about every 2 s while it is
open, and a browser tab left on it in the background kept doing so. It now stops while the page is hidden and starts
again when it is shown. A tab opened before this fix keeps polling until it is reloaded.

**6. A vertical fling on a zoomed snapshot closed its popup. Fixed: `3ed4355`.**
Found while testing fix 1: the popup's swipe-up-to-close caught the drag meant to pan a zoomed picture. The popup
now closes on a vertical swipe only at normal size.

### Measured, not a problem

**7. Pages that are not on screen cost nothing.** With the three animated pages present and the dimmer page shown,
the UI used 0.8% of a core and the interrupt counters rose by 14 a second. The pages are a `PageView` that builds
only the page on screen (no implicit scrolling, no widget kept alive), so a page you have left has no running
animation. During a swipe both pages are on screen and both animate.

**8. The interrupts at rest are not UI frames.** On the dimmer page, awake or asleep, the `gpu`, `vop` and `mali`
counters rose by 14–56 a second while the UI's Dart and raster threads used about 0.3% of a core; a single animation
costs about 45%. Which device raises them was not identified.

### Open findings

**9. After a dev deploy the UI ran at nice −15. Fixed after the review: `5822cc9`. [Measured]**
`deploy/dev-push.sh` restarts the UI from an SSH session, and the SSH server runs at nice −15 (`S50dropbear`), so the
UI inherited −15: BusyBox `nice -n 0` adds 0 to the inherited value instead of setting it, and `proc_limits.sh`
renices only the main thread back to 0. The UI's
other threads stayed above the daemons' priority until the next boot, so figures taken after a dev deploy did not match
a device that booted normally. The deploy shell now sets itself to nice 0 before it launches anything, which covers the
daemons it restarts too. On 2026-12-24, after a dev deploy of the UI, all its threads were at nice 0, as after a boot;
the daemons were not redeployed.

**10. Every new snapshot sent every entity to the UI, which rebuilt from its root. Fixed after the review: `48c4fce`.
[Measured] and [Code review]**
On a camera page `mixpad_webd` forwarded all subscribed entities (about 3.6 KB of JSON over D-Bus) once a second, and
the UI's home screen called `setState` for each Home Assistant update; `HaEntityState` has no `==`, so nothing below
could tell an unchanged entity from a changed one. Fix 2 removed the push for an unchanged snapshot only. Now:
- `mixpad_uid` keeps the last set by entity id and sends the UI only the entities that changed (`"partial": true`),
  and the full set to a UI that connects.
- The UI keeps the entities in `HaEntityStore`, with one notifier per entity; each card listens to its own entities,
  so a change rebuilds only its card (guidelines §5.5).
- `mixpad_webd` keeps the list of entities the pages show until the `ui` settings change, instead of asking
  `mixpad_configd` for the layout over D-Bus on every update.

Measured against the build before it, in two 60 s windows per page, as a percentage of one core:

| Page | `mixpad_gui` (its Dart thread) | `mixpad_webd` | `mixpad_uid` |
| :--- | :--- | :--- | :--- |
| 3u camera card, a snapshot a second | 8.1–8.2% (2.6–2.7%) → 8.1–8.2% (2.3%) | 12.1–12.2% → 10.7–11.0% | 1.6% → 1.4% |
| Dimmer page | 1.2–1.5% → 1.1–1.2% | 9.4–9.6% → 8.1–8.3% | 0.7% → 0.7% |

The saving is about 1.5% of a core in all, mostly the `mixpad_configd` round trip in `mixpad_webd`. The UI saves
little here because the camera page has a single card; the per-card saving grows with the cards on the page, which
was not measured. `mixpad_webd` still marshals the full set and sends it to `mixpad_uid` over D-Bus on every change,
and still used about 8% of a core on the dimmer page, where no picture is on show (broken down in finding 16). Smaller messages from the Home Assistant integration are an exploration task in
[`TODO.md`](../TODO.md). The system status (every 5 s) still rebuilds the home screen from its root.

**11. Wake word and voice used about 18% of a core at rest. Partly fixed after the review: `ccbb5ef`, `c8eb00d`,
`b87f765`.
[Measured]**
With the voice satellite enabled and nobody speaking, three processes run all the time
([`ha_voice_satellite_design.md`](ha_voice_satellite_design.md) owns the design). Two 30 s windows each, as a
percentage of one core; the "after" figures follow a dev deploy, with the three at their documented nice 10:

| Process | Before | After |
| :--- | :--- | :--- |
| `mixpad_wakeword` (runs the model every 30 ms) | 10.4–10.8% | 5.0–5.2% |
| `mixpad_voiced` (passes the microphone on) | 5.2%, 417 context switches a second | 3.4–3.5%, 278 a second |
| `mixpad_mic_stream` (changed later, see below) | 2.2% | 2.0–2.2% |

- Timed per operator with the TFLite Micro profiler on 60 s of audio, Conv2D took 2.45 of 4.2 s: the reference int8
  kernel computed two 4-D tensor offsets for every multiply, so GCC did not vectorize the loop. The vendored kernel
  now takes both row pointers once per filter tap (marked as a local change in `conv.h`); Conv2D went to 0.43 s and
  the whole run from 3.75 to 1.54 s. The arithmetic is unchanged: a checksum of every model output is the same on
  noise, silence and two recordings. `-O3` and `-mcpu=cortex-a35` gained nothing.
- `mixpad_voiced` gave the wake word an `io.Pipe`, so `os/exec` copied each 20 ms chunk to its stdin in a goroutine
  of its own; it now passes an OS pipe, which the subprocess reads directly.
- `mixpad_mic_stream` wrote 16 ms of audio at a time and `mixpad_voiced`, which wakes for every write, read 20 ms.
  Since `b87f765` both use 32 ms, and with `--stdout` the microphone reader skips the three signals only its HTTP
  clients can ask for. Three 15 s windows each on 2026-12-23, at 634–668 MHz on average before and after (a lower
  clock than in the table above, so the percentages are higher): `mixpad_voiced` 4.2% → 2.4%, `mixpad_mic_stream`
  2.7% → 1.5%, `mixpad_wakeword` 7.2% → 6.9%, together 14.1% → 10.8%. The samples are identical and arrive up to
  16 ms later.
- Left: depthwise conv (0.6 s a minute of audio, would need its loops reordered in the vendored kernel) and the
  audio frontend (0.5 s). Tested on the device after the change: the spoken wake phrase woke the satellite and a
  voice command went through Home Assistant Assist (`listening`, `responding`, back to `idle` in 8 s).

**12. `proc_limits.sh protect` used about 0.4 s of CPU once a minute. Fixed after the review: `702aba7`, `25fba84`.
[Measured]**
A short burst: one run started 325 `tr` processes to find the tiered scripts, and a `renice` for every tiered process.
It now finds the scripts with one `pgrep` each and renices only what differs (finding 17).

**13. Animations still ran under popups and under the video player. Fixed after the review: `75940e8`.
[Measured]**
Popups are routes with `opaque: false`, so the page below kept building and animating, and nothing paused the pages
while the video overlay covered them. The pages now stop once a popup has finished opening, start again as soon as it
starts closing, and stop while the video overlay is up (guidelines §4.6). Measured against the build before it, in 8 s
windows of the UI process alone:

| Scenario | Before | After |
| :--- | :--- | :--- |
| Fan popup (spinning itself) over a 2u fan and a 1u vacuum | 85% average (79, 91, 86), ~620 interrupts/s | 76% average (six runs, 72–79), ~620 interrupts/s |
| 15 fps 640×360 camera stream over a fan and a weather card | 80–83%, 655–674 interrupts/s | 15–17%, 183–205 interrupts/s |

A popup that animates itself keeps the frame rate up, so only the page's share of each frame is saved. Under a popup
that does not animate the saving should come close to the asleep case (fix 4); that was not measured, because none of
the read-only test cards opens a still popup. The video player runs as its own process
(`mixpad_gui --play-media`) and is not counted.

**14. Hidden or wasteful animations and repaints. Open. [Code review]**
- The notification shade and the quick-settings sheet are always built, so a long notification title in the hidden
  shade kept scrolling. Fixed after the review: `8531cea`. Each drawer's animations stop once it has slid out and
  start again when it opens (guidelines §4.6). [Measured] on the dimmer page with one `background` notification
  whose title overflows its row, two 30 s windows of the UI process: 53% of a core (15.9 and 16.1 s), ~395 GPU and
  display interrupts a second before; 1.3% (0.38 and 0.40 s), 41–65 a second after. With the shade open the title
  scrolls again (45% of a core, 400 interrupts a second over 20 s), and closing it brings the UI back to 1%.
- `MarqueeText` measures its text again on every rebuild and keeps its ticker running through its pauses.
- `LightIcon` parses its SVG path again on every build, and its painter's `shouldRepaint` always returns true.
- The switch thumb has a blurred `BoxShadow` (guidelines §4.1).

**15. The runner's event loop and display flip. Loop fixed after the review: `a3515fe`; the rest open. [Measured] and
[Code review]**
The platform loop of the GBM runner ([`own_flutter_runner_plan.md`](own_flutter_runner_plan.md)) slept for up to 16 ms
between checks. It now waits on its descriptors: touch, hotplug, and an `eventfd` written when another thread posts a
task (backend patch 0006). Measured 2026-12-23 against the build before it, both after a dev deploy:

| | Before | After |
| :--- | :--- | :--- |
| Idle: loop wakeups a second | 61 | 9 |
| Idle: loop thread, % of a core | 0.76–0.78% | 0.16–0.17% |
| Touch report to the loop running (two 8 s injected drags, 800 reports each): mean | 7.7–7.8 ms | 0.2–0.3 ms |
| The same, 99th percentile | 15.6–15.7 ms | 1.0–2.3 ms |
| Animated page (fan, weather, mower): UI process | 76–78%, 60 frames a second | 77–80%, 60 frames a second |

The drags were made on the on/off page, which draws nothing for them, because the dimmer was in `switch` mode: the
delay to the next frame on a slider was not measured. The remaining wakeups look for the video player's frames, which
are announced only in shared memory: every 100 ms while nothing plays, every 4 ms while something does.

Still open, from reading the code:
- There is no DRM vsync source: `SwapBuffers` blocks on the page flip. When a flip takes more than 100 ms it stops
  waiting, and the late completion can then be taken for the next frame's.
- No thread priorities are set for the UI and raster threads, and engine switches cannot be passed.
- In the CPU fallback for video frames, `glTexImage2D` may orphan the EGLImage the texture was bound to.
- A blocking `recvmsg` runs on the raster thread.
- Touch timestamps are kept in 32 bits of milliseconds and overflow after 49 days of uptime.

**16. `mixpad_webd` built a new gzip compressor for every response. Fixed after the review: `063ecd2`, `2813884`,
`ab0ed60`, `8c33e15`. [Measured]**
The 8% on the dimmer page (finding 10) came from a web console tab left open on the Screen page, which asks for a
screenshot 1.5 s after the last one arrives and also polls the thermal and Bluetooth endpoints. A visible tab is
meant to poll; the cost was in how `mixpad_webd` answered. A 60 s CPU and allocation profile (`net/http/pprof`) showed:
- 70 MB allocated a minute, about 59 MB of it in `withCompression`, which created a gzip compressor per response
  (several hundred kilobytes each) and dropped it; the screenshot PNG was gzipped a second time;
- with a 2 MB live heap and `GOGC=50` (`services/user_services.sh`) that started a garbage collection about twice a
  second, 36% of `mixpad_webd`'s CPU. Raising `GOMEMLIMIT` from 16 to 32 MiB changed nothing, since `GOGC` sets the goal.

The screenshot itself (`mixpad_drm_view grab`) costs about 1% of a core. Compressors now come from a `sync.Pool` at
`gzip.BestSpeed`, and images, archives, bodies under 1400 bytes of known length and 204, 206 and 304 responses go out
uncompressed. With the same console tab open, measured against the build before it:

| `mixpad_webd`, dimmer page | Before | After |
| :--- | :--- | :--- |
| CPU, two 60 s windows | 6.5%, 6.5% | 5.1%, 5.5% |
| Garbage collections in 60 s (`GODEBUG=gctrace=1`) | 138 | 0 |

A second pair of profiles after that fix, with the tab open and then closed:

| `mixpad_webd`, after `063ecd2` | Console tab open | No console open |
| :--- | :--- | :--- |
| CPU over 60 s | 5.2% | 2.75% |
| Allocated a minute | 29 MB | 16 MB |
| Garbage collector's share of the CPU | 23% | 26% |
| Sensor frame (`collectSensors`) | 18% | 15% |

- JSON replies declare no length, so every one was still compressed, however short. `mixpad_uid` asks for `/api/ha`
  (291 bytes) every 5 s, and that alone was about 11 of the 16 MB allocated a minute with no console open.
- Each WebSocket connection collected its own sensor frame every 5 s (five D-Bus calls and several `/proc` reads), so
  a console tab doubled the work the Home Assistant connection already caused.

Fixed in `2813884` and `ab0ed60`: a reply of unknown length is held until it reaches 1400 bytes and sent uncompressed
if it ends sooner, and one sensor frame is collected per interval for all connections. Monitoring readings are read
less often within that frame ([`web_api_and_ha_integration.md`](web_api_and_ha_integration.md), `sensors`); what a
person acts on is still read every frame or pushed as an event. With no console open, against the same build before:

| `mixpad_webd`, no console open | Before | After |
| :--- | :--- | :--- |
| CPU over 60 s (profiling build) | 2.7%, 2.75% | 2.3% |
| CPU over 60 s (release build, two windows) | | 2.0%, 2.5% |
| Allocated a minute, without the profiler's own | 16 MB | about 5 MB |
| Garbage collector, CPU seconds a minute | 0.35 s | 0.21 s |

With a console open the saving should be larger (one sensor frame instead of two, and the console's small JSON
replies no longer compressed); that was not measured against the build before.

What a console tab costs, measured on 2026-12-24 with Home Assistant connected (two 30 s windows, percentage of one core;
the row marked * is two 20 s windows):

| Console tab | Page on the LCD | `mixpad_webd` | Programs it starts |
| :--- | :--- | :--- | :--- |
| Closed * | 0 | 2.1%, 2.35% | |
| Dimmer settings | 0 (not recorded, inferred from `mixpad_uid`'s CPU) | 2.9%, 3.3% | 0.5%, 0.6% |
| Closed | 1 | 5.7%, 5.4% | 0.6%, 0.6% |
| Screen | 1 | 8.1%, 8.0% | 4.1%, 4.0% |

So a tab costs about 1% of a core on the dimmer settings and about 6% on the Screen page, which fetches about 60 KB of
screenshots a second while it is visible. The page on the LCD matters as much: page 1 costs `mixpad_webd` about 3.4%
more than page 0 and receives 48 KB a second over Wi-Fi, which is what one live camera card receives (the cause was not
confirmed). Compare figures only between runs with the same page on the LCD.

Every sensor frame also ran `wpa_cli signal_poll` as a child process for the Wi-Fi signal. Since `8c33e15` the signal
is read every 30 s. Over two 60 s windows each, no console open:

| | Before | After |
| :--- | :--- | :--- |
| `mixpad_webd` CPU | 2.3%, 2.3% | 2.1%, 2.1% |
| `wpa_cli` starts a minute, whole device (ftrace `sched_process_exec`) | 96, 96 | 86, 86 |

Still left: `mixpad_webd` makes about 8 D-Bus calls a second, and every `mixpad_configd` lookup starts with a
`NameHasOwner` call.

**17. The device started about 1,000 processes a minute. Partly fixed after the review: `702aba7`, `74e3588`,
`f48bdc9`, `34a7798`, `25fba84`. [Measured]**
Counted with ftrace (`sched_process_fork` and `sched_process_exec`, each start traced to the long-running process that
forked it) and timed by each loop's own and reaped children's CPU, 60 s windows, no console open, after a normal boot:

| Loop | Process starts a minute, before → after | CPU a minute, before → after |
| :--- | :--- | :--- |
| `S50dropbear` keepalive, with `proc_limits.sh protect` once a minute | 385 → 57 | 3.0 s → 1.2 s |
| `thermal_supervisor.sh` | 173 → 58 | 2.6 s → 0.65 s |
| `user_services.sh` watchdog | 87 → 77 | 1.95 s → 1.9 s |
| `wifi_failover.sh` (unchanged) | 237 → 238 | 1.5 s → 1.55 s |
| `mixpad_btd`'s `wpa_cli` | 60 → about 2 | |
| Whole device | 981 → 484 | |

- `proc_limits.sh` found the tiered scripts by running `tr` on every process's command line (337 a run); it now uses
  one `pgrep -f` per script. The tiers were checked after the change: every nice and OOM value as documented in
  [`process_priorities_and_resource_limits.md`](process_priorities_and_resource_limits.md).
- `thermal_supervisor.sh` ran `pidof | cut` every second; it now reads the known pid's `/proc/PID/stat`, and rejects a
  zombie. A stopped `mixpad_thermald` was replaced after 3.9 s, a killed one after 0.9 s.
- `mixpad_btd` read the Wi-Fi channel with `wpa_cli` every second; now every 30 s.
- The `S50dropbear` keepalive ran `ps | tr` every tick; since `25fba84` a tick starts only `sleep`, checking the SSH
  listener through dropbear's pid file and inetd and adbd by their known pids, and the minute's `protect` renices only
  what differs. It went from 57 to 21 process starts and from 1.2 to 0.6 s of CPU a minute (the device: 484 to 449
  starts a minute). The loop also runs at its documented nice -15 and OOM -1000 now; it ran at 0/0. Tested after a
  reboot: an SSH listener killed during an open session was back after 2.1 s (before, a surviving session kept it
  from being respawned), inetd after 0.5 s, adbd after 4.1 s, and the hardware watchdog kept being kicked.
- Left on purpose: `wifi_failover.sh` (its `sleep 1` reads the 7-press trigger every second, and a test on the device
  needs a real Wi-Fi outage) and most of the UI watchdog, whose `pidof` calls look for processes that are normally
  absent, which a known pid cannot answer.

**18. A fan's card and a scrolling title cost more per frame than they had to. Fixed after the review: `5494662`,
`c04ffa8`, `aadc5e0`. [Measured]**
Every animated frame redraws the whole screen, whichever cards are shown. On top of that, a profile of the raster thread
(`perf_event` samples, 2026-12-23) and a trace of the widgets in a test showed three avoidable costs:
- The level drawn behind a fan's card used a rounded clip, for which Skia rebuilt a mask on every frame: 12-14% of the
  drawing time, 0.3% since the shape itself is drawn. Cover and valve cards use the same code.
- A scrolling title stopped at a different fraction of a pixel on every frame. Skia's text cache kept an entry for each
  and searched them all, so the search grew from 1.3 to 3.3% of the drawing time in two minutes, and to about 13% on a
  page left open for long. The text now moves on quarters of a device pixel, and the search stays at 0.1-0.2%. That
  this is the text cache is inferred from the engine's machine code: its symbols are stripped.
- The title, and the icon of the 2u and 3u fan cards, were rebuilt on every frame under a `LayoutBuilder`, which made it
  lay out and record the card around them again. A `RepaintBoundary` does not prevent that. Both now move when they are
  painted (guidelines §4.6).

Work of the UI process in millions of cycles a second (CPU time × average clock, because the governor lowers the clock
when there is less to do), mean of three 8 s windows per page:

| Page | Before, all / raster / UI thread | After, all / raster / UI thread |
| :--- | :--- | :--- |
| 2u fan on, 1u vacuum | 642 / 391 / 157 | 524 / 344 / 116 |
| 1u fan on with a scrolling title, weather, lawn mower | 682 / 421 / 176 | 568 / 381 / 135 |
| 2u weather, lawn mower (nothing changed) | 544 | 547 |

Before and after were measured about eight hours apart on the same day; the unchanged page shows how comparable they
are. Single windows of the same build differ by up to about 10%, so small differences between two builds mean nothing.
The CPU percentage falls less than the work, because of the lower clock. The longer a page with a scrolling title stays
open the more the text cache fix should save, but that was not compared between the builds.

The light card and the compact dimmer card filled their level through the same rounded clip, with a flat colour instead
of a gradient. There it cost nothing measurable; why is not known. They share the drawing of the other cards since
`e66a016`, and their level is a gradient since `68c1075`. On a page with two 1u lights on and an animated weather card,
mean of four 8 s windows, in the same unit: 431 with the clip, 433 without it, 439 with the gradient (the unchanged page:
550, 548, 551).

**Partial repaint was tried and dropped, 2026-12-23.** Every animated frame redraws the whole screen, and the raster
thread takes about half of a core. Upstream's partial repaint (`USE_DIRTY_REGION_MANAGEMENT`, off there because it
flickers, sony/flutter-embedded-linux issue 334) treats a buffer with undefined contents as four frames old, trusts a
damage history that is still too short, and sets the damage region after drawing. An experimental backend patch fixed the
first two, left the damage region out, and could be switched while the UI ran. It drew correctly: in 72 screenshots of
three animated pages, at most 2 pixels outside the moving parts differed from a full redraw, all beside the moving
icons. Popups, drawers, sleep and video were not tested, because it did not save work (same unit; 3 to 7 windows of 7 s
per page and mode, alternating):

| Page | Share of the screen drawn | Full redraw, all / raster | Partial, all / raster |
| :--- | :--- | :--- | :--- |
| Two lights on, weather (one animation) | 1.5% | 448 / 284 | 444 / 273 |
| 1u fan, weather, lawn mower | 56% | 588 / 393 | 654 / 442 |
| 2u fan, 1u vacuum | about 25% | 544 / 361 | 580 / 386 |
| 2u weather, lawn mower | about 24% | 572 / 381 | 586 / 394 |

So most of the cost of a frame on this device is per frame, not per pixel or per card drawn. Why partial frames cost more
on three of the pages is not known; the driver always reported a buffer age of 1 although the display has two buffers in
turn, so it may copy the previous frame. What remains is to draw fewer frames, which the owner's rule on visible
animations excludes (guidelines §3), or a cheaper path through Skia and the driver, which was not looked into.

### Next steps, in order

The owner considers the performance good enough as of 2026-12-24, so nothing here is planned. If the work resumes:

1. The delay from a touch to the next frame on a slider (finding 15), with the dimmer in `dimmer` mode.

---

## Review 1: 2026-11-09

The slider drag on the dimmer page: 29 fps with stalls up to 47 ms, brought to 60 fps with a worst stall of 1 ms.
Its findings and fixes are in [`flutter_ui_performance_guidelines.md`](flutter_ui_performance_guidelines.md) §2,
*What the 2026-11-09 investigation fixed*, and its per-frame measurements in §2 and §3 of the same document.
