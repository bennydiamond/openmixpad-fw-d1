# Plan: our own Flutter runner

> **History:** written against Flutter 3.0.4. The stack has since moved to 3.27.1 (see [`flutter_upgrade_plan.md`](flutter_upgrade_plan.md)); the 3.0.4 details here describe commit `5c0be4c` and earlier.

**Goal:** stop using Orvibo's `mixpad_gui` binary. Build the runner that hosts our `libapp.so` from source in
this repository, so that nothing from the stock UI stack remains on the device (except, for now, the
video plugin, see Phase 5).

This document owns the plan and its progress. What the Orvibo runner and libraries are is in
`orvibo_flutter_runner_and_libs.md` ([private research repository](https://github.com/bennydiamond/openmixpad-d1-research)); how the
UI runs today is in [`src/ui/mixpad_flutter_gui/README.md`](../../src/ui/mixpad_flutter_gui/README.md).
Tick a box only when the step is done and verified; add a dated note under it when something unexpected
turns up.

## Starting point (what we know)

- Orvibo's runner is the **flutter-elinux GBM backend** (Sony, open source), built by Orvibo from the engine
  tree. It needs `libflutter_engine.so` (stock copy in `/rom/usr/share/libflutter/`), libgbm, libdrm,
  libinput, libudev, libxkbcommon, libEGL (Mali) and the six Orvibo libraries.
- Its Flutter engine and ours share the Skia revision `fd9c66e1…` and the Flutter 3.0.4 generation; the engine
  builds differ (see step 1.5).
- Our runner source is `src/ui/mixpad_flutter_gui/elinux/runner/` (the stock flutter-elinux template). It
  has `--bundle/-b` and `--rotation/-r`, but **no cache-directory option** (`-c` today).
- The flutter-elinux SDK (`tools/`) ships prebuilt arm64 release `libflutter_engine.so` and
  `libflutter_elinux_gbm.so`.
- The container build already cross-compiles this project against `sysroot/`, but for the Wayland backend,
  and keeps only `libapp.so`.

## Phase 1: build the runner (no device involved)

- [x] 1.1 Find out how the build is invoked (`docker/run.sh`, `scripts/build.sh flutter`, `src/Makefile`)
  and where the runner and its bundle land. `docker/run.sh full` builds from a copy and keeps the bundle
  in `build/full/bundle` (git-ignored); the build only lacked the backend switch.
- [x] 1.2 Build with `--target-backend-type=gbm` in the container. Added `docker/run.sh runner` (the
  `full` build with `MIXPAD_BACKEND=gbm`); run it with `scripts/shell.sh docker/run.sh runner`. It builds
  in about 20 s to `build/full/bundle`: `mixpad_flutter_gui` (96 KB), `lib/libflutter_elinux_gbm.so`
  (0.9 MB), `lib/libflutter_engine.so` (12 MB), `lib/libapp.so` (4 MB), `data/icudtl.dat` (10 MB).
- [x] 1.3 Fix link problems if any. None: it linked first time. The runner, the backend library and the
  engine need at most `GLIBC_2.17`, and the runner needs `GLIBCXX_3.4.26`, which the device's libstdc++
  (up to 3.4.28) provides.
- [x] 1.4 Inspect the result. The runner needs only libstdc++, libc and the two bundled libraries, with
  `RUNPATH $ORIGIN/lib`. The backend library needs libxkbcommon, libEGL, libdrm, libgbm, libinput, libudev
  and libsystemd, all present on the device. No libwayland, no libgcrypt, no Orvibo library, no libasound.
  (Orvibo's runner is 2 MB because it embeds the backend and links all that.)
- [x] 1.5 Compare the engine with the stock one. They are **not identical**: same size, 64 000 bytes differ.
  The stock engine carries revision `e85ea0e79c6d…`, the SDK's carries `6ba2af10bb05…` (the engine pinned by
  the flutter-elinux SDK, the one our `libapp.so` is built with); both carry Skia `fd9c66e1…`, so the shader
  cache key is unchanged. Our `libapp.so` already runs on the stock engine, and the new bundle pairs it with
  its own SDK engine; Phase 3 shows whether that behaves the same.

## Phase 2: close the gaps against the stock runner (source only)

- [x] 2.1 **Cache directory: decided 2026-11-15, go without a cache path** and revisit if measurements show a benefit. Findings: Investigated: the prebuilt
  `libflutter_elinux_gbm.so` does not pass a persistent cache path to the engine. The runner's C++ wrapper
  (`DartProject`, `FlutterViewController`) has no such setting either, and the engine has no environment
  variable for it. Orvibo's runner embeds a patched backend, which is where its `-c` comes from. Options:
  1. **Measure first (Phase 3), no cache.** Our UI has no blur or clipping, so shader compilation may cost
     little. The shader cache already on the device (`/userdata/mixpad_ui`) would stay unused. If first-frame
     time and the first drag are acceptable, stop here. The new runner must then **not** be given `-c`
     (an unknown option makes it print help and exit).
  2. **Build the backend from source.** Sony's `flutter-embedded-linux` is the open-source origin of
     `libflutter_elinux_gbm.so`. Building the revision that matches the SDK, with a one-line
     `persistent_cache_path` addition, gives us the cache and also removes the last prebuilt blob and any
     doubt about Orvibo's patches. More work: new SDK checkout, headers for libinput, libudev, xkbcommon
     (host `/usr/include` has them), and linking against the device libraries.
  Chosen: option 1. Source of the backend: `github.com/sony/flutter-embedded-linux` (see the runner source
  comments); Phase 3 found a second reason to build it from source one day (3.1b below).
- [x] 2.2 `FLUTTER_DRM_DEVICE`: the backend reads it and defaults to `/dev/dri/card0`, which is what the
  device uses (the stock runner shows the same variable). Nothing to do.
- [x] 2.3 Trim the runner: nothing to trim. For the GBM backend the runner accepts only `-b`/`--bundle`,
  `-n`/`--no-cursor` and `-r`/`--rotation`; the on-screen keyboard, window decoration and size options exist
  only in the Wayland and X11 builds. There are no Flutter plugins in the app (`generated_plugins.cmake` is
  empty), so no Orvibo plugin is registered.
- [x] 2.4 Review for this display: GBM mode is always fullscreen and takes the panel's native size, so
  nothing to set. Launch with `-b bundle -r 0`. Whether to add `-n` (no mouse cursor) is a Phase 3 check:
  there is no pointer device, so none should show.

## Phase 3: try it on the device (needs the owner's go-ahead)

- [x] 3.1 Install to `/userdata/flutter_gui/mixpad_gui_new` with its own `lib/` next to the stock runner.
  Nothing existing is replaced.
- [x] 3.2 Stop the UI, run the new runner by hand with `-b bundle -r 0 -c /userdata/mixpad_ui`, watch the
  log. Start the stock runner again immediately if the screen does not come up.

  **Phase 3 findings so far (2026-11-15).** The prebuilt backend did not start on this device unmodified:
  1. It needs `libsystemd` and its dependencies, which live in `/rom/usr/share/libflutter/` (not in the
     bundle): launch with `LD_LIBRARY_PATH=/rom/usr/share/libflutter`.
  2. It calls `drmIsMaster()`, which the device's libdrm does not have. The runner now provides it
     (`elinux/runner/main.cc`), implemented as libdrm does.
  3. It gets its display with `eglGetDisplay(gbm_device)`, which the device's Mali EGL rejects
     (`EGL_NO_DISPLAY`). Orvibo's runner asks for the GBM platform through `eglGetPlatformDisplayEXT`
     instead. The runner now overrides `eglGetDisplay` to do the same. Items 2 and 3 are workarounds for
     the prebuilt backend; building the backend from source would make them ordinary code.
  4. Logging is compiled out of the release backend ("Failed to create view controller." and nothing
     else). To debug, put the SDK's *debug* `libflutter_elinux_gbm.so` first in `LD_LIBRARY_PATH` and set
     `FLUTTER_LOG_LEVELS=TRACE`; it works with the release engine.
  Also found: Orvibo's runner prints `set low memory threshold:180` and `set dart old gen heap size:70`,
  so its embedder sets a Dart heap limit and a low-memory threshold; ours sets neither (to be compared in
  3.4).
  (Superseded: items 2 and 3 are now patches in the backend source, see
  [`own_flutter_backend_plan.md`](own_flutter_backend_plan.md) C2 and C3, and the runner carries no shims.)
  Result: the new runner starts, uses 76 MB resident and 15 threads, the same as the stock one, and
  connects to `mixpad_uid`. Display and touch are being checked by eye.
- [x] 3.3 Check (owner confirmed by eye, 2026-11-15: "works just fine"): image correct and upright, touch works (taps, vertical drag), brightness/dimmer commands
  round-trip with `mixpad_uid`, night-mode sleep veil and wake tap.
- [x] 3.4 Measure against [`flutter_ui_performance_guidelines.md`](flutter_ui_performance_guidelines.md)
  (2026-11-15, `tools/perf/perf_capture.sh -p 0`, synthetic 5 s drag on the isolated test slider, two cores
  online at the time, both runners under the same conditions; lamp not driven):

  | | stock runner (warm cache) | our runner (no cache) |
  | :--- | :--- | :--- |
  | fps, warm | 58.9, max interval 50 ms | 59.3, max interval 33 ms |
  | fps, first drag 4 s after start | 56.7, p99 50 ms, max 67 ms, 4 of 282 over 34 ms | 59.5, p99 33 ms, max 33 ms, 0 over 34 ms |
  | GPU jobs per frame | 2.0 | 2.0 |
  | ui / raster CPU per frame | 3.6 / 3.4 ms | 3.6 / 3.4 ms |
  | idle CPU (30 s) | 1.6 % of a core | 1.4 % (one sample at 3.2 % straight after a drag) |
  | resident memory, 15 threads | 76.6 MB | 75.7 MB |

  Not measured: the dimmer page (page 1), because the lamp follows the drag; a cold-start time to first
  frame; touch latency with a real finger.
- [x] 3.5 Shader cache: not applicable. Our runner writes nothing under `/userdata/mixpad_ui` (the directory
  is unchanged since the stock runner last wrote it). The cold-start numbers above show no penalty from the
  missing cache on this UI, so the cache path stays a "later, if it ever shows" item.
- [x] 3.6 Leave it running for a while (hours); check temperature and CPU against the stock runner (2026-12-20: 5h 40m soak on `192.168.1.231`, 12 samples, PID `27597` unchanged, `VmRSS` `84392 → 84668 kB`, SoC `53.3–55.2 °C`, 0 restarts/errors).
- [x] 4.1 Launch lines changed in `services/user_services.sh`, `services/wifi_failover.sh` and
  `deploy/dev-push.sh`: `mixpad_gui -r 0 -b bundle` (no `-c`). `proc_limits.sh` needed no change: it finds the
  process by the name `mixpad_gui`, which we kept.
- [x] 4.2 Location and name: unchanged, `/userdata/flutter_gui/mixpad_gui`, with the libraries in
  `bundle/lib/` (so `libapp.so` and the deploy tooling stay where they were). The runner finds its libraries
  through the `LD_LIBRARY_PATH` the launch lines already set (`bundle/lib` first, then `/rom/usr/share/libflutter`
  for `libsystemd` and its dependencies). `bundle/data` (`icudtl.dat`, `flutter_assets`) was not shipped at first: it
  stayed on the device from the first install, and went stale (see `flutter_upgrade_plan.md`, 2026-11-16). It is now part of
  every package and dev deploy, built with the app (components `mixpad_flutter_icu`, `_icons`, `_font_manifest`,
  `_asset_manifest`, `_notices`, `_shader_ink_sparkle`).
- [x] 4.3 Package and build: `docker/run.sh app-so` (`scripts/build.sh flutter`) now builds the GBM backend and stages
  `build/flutter_gui/{mixpad_gui,libflutter_engine.so,libflutter_elinux_gbm.so}`; `src/Makefile` copies them
  into the package; `deploy/package.json` has three new components (`mixpad_flutter_runner`,
  `mixpad_flutter_engine`, `mixpad_flutter_backend`, profiles `full` and `ui`); `dev-push.sh` knows them
  (`scripts/deploy.sh flutter` installs runner, libraries and `libapp.so`). The `ui` package was built and its
  manifest lists all five files. It has not been installed on the device.
- [x] 4.4 Deployed with `scripts/deploy.sh flutter user_services wifi_failover`. Runner pid shows
  `mixpad_gui -r 0 -b bundle`; `/proc/<pid>/maps` shows the engine and backend from `bundle/lib` and **no Orvibo
  library mapped**; one watchdog, one `wifi_failover`; `status.sh` clean.
- [x] 4.5 Reboot test passed (2026-11-15): after `reboot` the UI came up by itself with our runner, one
  watchdog, cores 0-3 online, all services running. Recovery test passed after two fixes it exposed: the UI
  watchdog restarted the UI and `mixpad_webd` over the recovery hotspot (now it yields while
  `/tmp/wifi_recovery_ap.pid` is alive; see `wifi_recovery_and_provisioning.md` section 4.4), and the success
  sound had been deleted with `/userdata/audio` (restored as `provisioning_success.wav`). The owner then
  provisioned Wi-Fi through the captive portal as intended.
- [x] 5.1 Orvibo's runner binary: gone. Our runner was installed over `/userdata/flutter_gui/mixpad_gui` in Phase 4;
  the original is in `mixpad_d1_backup/orvibo_ui_runner_and_libs/`.
- [x] 5.2 Deleted from the device (2026-11-15): `libPPCS_API`, `libguiservice`, `libplatform`,
  `libvicenter_service`, `libzlog.so.1.1`. Kept: `liborb_video_player_plugin.so`, which can no longer load as it
  stands (it needs those five); whether to stub them is a decision for when the camera work starts. The UI was
  restarted afterwards and came up normally.
- [x] 5.3 The engine and backend come from the bundle, not `/rom/usr/share/libflutter`. That directory is still on
  the library path for `libsystemd`, `libgcrypt`, `libinput` and others, which are the device's own system libraries.
- [x] 5.4 Docs updated: UI README ("What is still Orvibo's"), `lean_system_and_boot.md` catalog (section 4.1),
  `orvibo_flutter_runner_and_libs.md` (status note), the performance guidelines (engine row),
  `wifi_recovery_and_provisioning.md` (section 4.4).
## Open issues

- **Intermittent frame stalls.** In synthetic drags (`tools/perf/perf_capture.sh -p 0`), about 40% of runs show a
  single gap of roughly 80 to 450 ms between frames in an otherwise 60 fps drag (2026-11-15, after the backend work).
  Earlier the same day, about a dozen runs showed nothing above 100 ms. A before/after comparison of the backend
  patches C2 and C3 (six drags each) found the stalls in both states, so they are not caused by those changes; what
  differs from the earlier measurements is that all four cores are now online (two were offline then), the
  device's uptime and temperature (51 to 52 C), and what the rest of the system is doing. Not investigated yet.
  Next steps when it is picked up: capture with ftrace around a stall (`tools/perf/device/capture.sh`), see whether
  the raster thread blocks (page flip, `eglSwapBuffers`) or the whole process is descheduled, and repeat with two
  cores offline and with `mixpad_thermald` stopped to rule those in or out.

## Later (not part of this plan)

- Our own video/intercom plugin, using the Orvibo plugin as a guide (shared-memory layout and the
  plugin message formats are still unanalyzed).
- Removing the Wayland and other unused backends from the build.

## Progress log

- 2026-11-15: plan written; reverse-engineering of the stock runner and libraries done.
- 2026-11-15: Phase 1 done. `docker/run.sh runner` builds a GBM runner bundle with no Orvibo dependency; nothing
  has been run on the device.
- 2026-11-15: Phase 2 done except 2.1 (cache directory): the prebuilt backend cannot take a cache path; decision
  recorded in 2.1. Runner source needed no change.
- 2026-11-15: Phase 3 started: our runner runs on the device (install dir `/userdata/flutter_gui_new`), display and touch
  confirmed by the owner. Also fixed `user_services.sh`: its watchdog pid file never held the watchdog's pid, so
  every deploy left another watchdog running; now one watchdog, pid file written by the parent.
- 2026-11-15: Phase 3 measurements (3.4, 3.5) done: our runner matches or beats the stock one in frame rate and memory.
  Noted in passing: the device has cores 2 and 3 offline (`services/thermal_supervisor.sh` offlines them), while the
  performance guidelines assume four cores online. Both runners were measured in that state.
- 2026-11-15: Phase 4 done: our runner is the running UI, survives reboot, and the recovery hotspot flow works with it.
- 2026-11-15: Phase 5 done. The stock runner and five of six Orvibo libraries are gone; plan complete apart from the
  open soak check (3.6) and the "Later" items.
