# Plan: build the Flutter display backend from source

**Goal:** stop shipping the prebuilt `libflutter_elinux_gbm.so` (Flutter display, touch and EGL backend) from
the flutter-elinux SDK, and build it from its source, so that we can fix what the prebuilt one gets wrong on this
device instead of working around it, and drop the last dependencies on Orvibo's `/rom/usr/share/libflutter`.

> **History:** written against Flutter 3.0.4. The stack has since moved to 3.27.1 (see [`flutter_upgrade_plan.md`](flutter_upgrade_plan.md)); the 3.0.4 details here describe commit `5c0be4c` and earlier.

This follows [`own_flutter_runner_plan.md`](own_flutter_runner_plan.md), which replaced Orvibo's runner with one
built from this repository and found the prebuilt backend needs shims on this device. This document owns this plan
and its progress. Tick a box only when the step is done and verified.

## Why

What the prebuilt backend costs us today (all found in the runner plan, Phase 3 and the follow-up):

| Today | With the backend built from source |
| :--- | :--- |
| Needs `libsystemd.so.0` for four `sd_event_*` calls; the device has none, so `libsystemd`, `libgcrypt`, `libgpg-error`, `liblz4` and `liblzma` are loaded from Orvibo's `/rom/usr/share/libflutter` | Replace the four calls with `epoll` in `elinux_window_drm.h`: no systemd, and none of those five libraries |
| Calls `drmIsMaster()`, missing from the device's libdrm; our runner defines it | Source change (or a small local replacement) in `native_window_drm_gbm.cc`; no shim |
| Asks `eglGetDisplay(gbm_device)`, which the device's Mali EGL rejects; our runner overrides `eglGetDisplay` | Ask for the GBM platform display in `environment_egl.h`; no override |
| Cannot take a shader-cache path | Pass `persistent_cache_path` to the engine; add `-c` |
| `libinput` and `libwacom` come from `/rom/usr/share/libflutter` only because that directory is first on the library path | Verify the system `libinput` works, then drop the directory from the launch lines |
| Release build logs nothing | Our own build can keep the logger on (`ENABLE_ELINUX_EMBEDDER_LOG`), at a level we choose |

## What we know about the source

- Upstream is `github.com/sony/flutter-embedded-linux`. Its **tags are named after the Flutter engine revision
  they target** (first 10 characters): `6ba2af10bb` (2022-04-22) is what the flutter-elinux SDK's prebuilt backend
  and engine were built for, and `e85ea0e79c` (2022-07-11) is the official Flutter 3.0.4 engine, the revision of
  the stock engine on the device (and, we assume, the base of Orvibo's own embedder).
- `HEAD` (2025) targets a much newer engine. Our UI is an AOT snapshot of Flutter 3.0.4 / Dart 2.17, which needs
  an engine of that generation, so **the upstream improvements we can take are those up to the `e85ea0e79c` tag**,
  plus whatever we backport. Moving to newer upstream means moving Flutter itself; that is a different project.
- At `e85ea0e79c`, `sd_event` is used only in `window/elinux_window_drm.h`, `drmIsMaster()` only in
  `window/native_window_drm_gbm.cc`, and `eglGetDisplay()` only in `surface/environment_egl.h`. The engine
  header (`embedder.h`) is in the same repository.
- It is a CMake project that wants clang and fetches RapidJSON; the build container has clang 10, cmake 3.16 and
  ninja, but no `libinput`, `libudev` or `libgbm` headers (checked in the container).

## Decisions to make along the way

- **Revision:** `e85ea0e79c` or `6ba2af10bb`? Default: `e85ea0e79c` (newer fixes, matches the engine that already runs
  on the device). Whichever is chosen, the engine in the bundle must match it; step A2 checks that.
- **How to carry our changes:** a patch series applied to a pinned checkout (small, reviewable, easy to rebase)
  versus a fork. Default: patch files in the repository, applied by the build.
- **Engine:** we still ship the SDK's prebuilt `libflutter_engine.so` (that is Google's build of the engine, not
  Sony's code). Building the engine is out of scope.

## Phase A: source and scope

- [x] A1 Pinned commit: tag `e85ea0e79c` = `3e81d39749197adad07b6edf883e4b792b02c0b9`. **Finding: the two tags are
  the same code.** Between `6ba2af10bb` and `e85ea0e79c` there are two commits, a README line and a one-line change to
  `embedder.h`; so the SDK's prebuilt backend and a build of `e85ea0e79c` differ in nothing we would notice, and
  the "bug fixes from upstream" we hoped for do not exist at this engine generation. They are in the 100 commits
  after it (to 2025-05), which target newer engines. Candidates worth backporting, if they do not need a newer
  engine API (each to be checked when we get to it):
  `595f7f5` libuv instead of systemd (2024-06, what C1 does by hand), `cff33ca` DRM initialisation enhancements
  (2023-06), `48a047c` multiple DRI cards (2022-10; the prebuilt one already reads `FLUTTER_DRM_DEVICE`),
  `9dc1156` choose the DRM connector (2024-09), `9d0ff07` destroy textures on the raster thread (2024-09,
  matters for the video plugin later), `c01f99b` vsync option (2022-08). Not backportable without a newer engine:
  dirty-region management and partial repaints (`c71ea47`, `6b14cf0`), Impeller (`9f08f4c`), the settings plugin.
- [x] A2 Revision: `e85ea0e79c`. It is the same code as the prebuilt one (A1), and its tag names the stock engine
  that ran our `libapp.so` on the device before the runner plan; the SDK's engine (`6ba2af10bb`) runs it too
  (runner plan, Phase 3).
- [x] A3 `docker/run.sh setup` clones `tools/flutter-embedded-linux` at the pinned commit (git-ignored, like the
  flutter-elinux SDK). RapidJSON is already in that repository (`src/third_party/rapidjson`), so the build needs no
  network.

## Phase B: build the unmodified backend in the container

- [x] B1 `libinput-dev`, `libudev-dev`, `libgbm-dev` and `libsystemd-dev` added to `docker/Dockerfile` (headers only; the
  device's libraries are linked from `sysroot/`). Image rebuilt with `scripts/init.sh --no-pull`; the published image
  is rebuilt when this is pushed.
- [x] B2 `sysroot/` now also holds `libinput`, `libevdev`, `libmtdev`, `libudev`, `libGLESv2` and, from the device's
  `/rom/usr/share/libflutter/`, `libsystemd` with `libgcrypt`, `libgpg-error`, `liblz4` and `liblzma` (43 libraries,
  28 MB; 38 and 27 MB after C1), via `sysroot/refresh.py` (new roots, the extra directory, and `.so` development symlinks the device lacks for
  `libsystemd` and `libudev`); `sysroot/README.md` has the rows (licences are upstream's, not verified in the
  binaries). (The `libsystemd` group was removed again at C1.)
  **Finding:** the system `libinput.so.10.13.0` (`/rom/usr/lib`) is a different build from the one in
  `/rom/usr/share/libflutter` and does **not** need `libwacom`; the latter does. That makes dropping the Orvibo
  directory from the library path (D2) plausible.
- [x] B3 `docker/run.sh backend` (`scripts/shell.sh docker/run.sh backend`) configures and builds the GBM backend with
  clang for aarch64 against `sysroot/`, into `build/backend/` (about a minute). No toolchain file is needed; the
  compiler check builds a static library because the sysroot has no C start-up files. The CMake files link the
  engine from a fixed place in the source tree, so the command links the SDK's engine there (`tools/`, ignored).
- [x] B4 Compared with the SDK's prebuilt backend: same `NEEDED` libraries (apart from `libpthread`), same exported
  `Flutter*` API, needs at most `GLIBC_2.17` and `GLIBCXX_3.4.26`, 987 KB vs 956 KB. Run on the device in place of the
  prebuilt one with the runner's shims: starts, the embedder logger prints (it is on in our build), display and touch
  work, and the synthetic drag measured 59.5 fps, ui and raster CPU per frame 3.6 and 3.4 ms, 75 MB resident: the
  same as before.

## Phase C: our changes (one patch each, each tested on the device)

- [x] C1 `sd_event` replaced by `epoll` (`elinux/backend/patches/0001-epoll-instead-of-sd-event.patch`: a 90-line
  `epoll_event_loop.h` and edits to `elinux_window_drm.h`, plus the two CMake lines). The patch also fixes an
  uninitialised `sd_event*` the window's constructor left behind on early failure. `docker/run.sh backend` now exports
  the pinned commit to `build/backend-src` (its own git repository, so `git apply` cannot touch the enclosing checkout),
  applies the patches and builds. Result: the backend's `NEEDED` list loses `libsystemd`, no `sd_` symbols remain,
  and on the device `libsystemd`, `libgcrypt`, `libgpg-error`, `liblz4` and `liblzma` are no longer mapped. Synthetic
  drag after the change: 59.1 fps, 500 touch reports, 75 MB resident. Building again from scratch gives a byte-identical
  library. `libsystemd` and the four libraries it needed are out of `sysroot/`, and `libsystemd-dev` out of the image.
  Only `libinput` and `libwacom` still come from `/rom/usr/share/libflutter` (see D2).
- [x] C2 `0002-gbm-display-through-eglgetplatformdisplayext.patch`: `EnvironmentEgl::GetDisplay()` asks for the GBM
  platform display through `eglGetPlatformDisplayEXT` on the GBM backend and falls back to `eglGetDisplay`. The
  `eglGetDisplay` override is gone from the runner.
- [x] C3 `0003-drm-master-check-without-drmismaster.patch`: the master test uses `drmAuthMagic()`, the same test libdrm
  uses inside `drmIsMaster()`, which the device's libdrm lacks. `drmIsMaster` is gone from the runner, and
  `runner/main.cc` is the unmodified flutter-elinux template again. The backend no longer imports `drmIsMaster`.
  Verified on the device. Intermittent frame stalls showed up during the synthetic drags (310 to 450 ms in some
  runs), so the state before C2 and C3 (runner shims, patch 1 only) and the state after were built, deployed and
  measured six drags each, back to back: before, 59.7 / 58.1 / 59.7 / 53.5 / 56.9 / 59.5 fps with stalls of 83, 449 and
  199 ms in three runs; after, 59.7 / 59.9 / 59.7 / 57.5 / 55.5 / 57.9 fps with stalls of 83 and 100 ms in two. The
  stalls are in both, so they come from something else on the device (not yet investigated), not from these patches.
- [x] C4 Persistent cache path: decided not needed (2026-12-20). Cold first-drag without cache already measured
  59.5 fps / 0 frames over 34 ms on 3.0.4 and ~58 fps on 3.27.1 (`flutter_upgrade_plan.md`), with no blur or
  heavy shader compilation in this UI.
- [x] C5 Logger on, at a quiet level. It turned out the logger is compiled in by default
  (`ENABLE_ELINUX_EMBEDDER_LOG` is ON in upstream's CMake files, unlike the SDK's prebuilt release backend, which
  printed nothing); `docker/run.sh backend` now says so explicitly. Its default level is WARNING and it is read from
  `FLUTTER_LOG_LEVELS` (TRACE, DEBUG, INFO, WARNING, ERROR, FATAL) at run time, so no patch was needed. The launch
  lines set `FLUTTER_DRM_DEVICE=/dev/dri/card0`, which removes the single warning the backend printed at every
  start; the log is empty on a normal start. Documented in the UI README ("Logging").
- [x] C6 Decided not needed (2026-12-20): Orvibo's `set dart old gen heap size:70` and `set low memory threshold:180`
  are unnecessary on our build — over a 5h 40m soak on 3.27.1 (`192.168.1.231`), `mixpad_gui`'s entire process
  `VmRSS` stayed flat at `83.5–84.8 MB` (`VmHWM` `86.1 MB`) with `~302 MB` `MemAvailable` and zero OOMs.

## Phase D: ship it

- [x] D1 `docker/run.sh app-so` (so `scripts/build.sh flutter`) builds the backend from source and stages it in
  `build/flutter_gui/`; the `mixpad_flutter_backend` package component carries our build. (The `runner` command still
  bundles the SDK's prebuilt one; it is the old comparison build.)
- [x] D2 The launch lines (`user_services.sh`, `wifi_failover.sh`, `dev-push.sh`) now set
  `LD_LIBRARY_PATH=/userdata/flutter_gui/bundle/lib` only. On the device the UI maps `libinput.so.10.13.0` from
  `/usr/lib` and `libudev` from `/lib`, nothing from `/rom/usr/share/libflutter`, and the "failed to load the device
  quirks" libinput warnings in the log are gone. Touch delivered all 500 injected reports; the first drag right after
  the restart measured 57.7 fps (three intervals over 34 ms), the next two 59.7 fps with no interval over 34 ms.
  Nothing was deleted from the device: that directory is part of the read-only rootfs and Orvibo's other Flutter
  libraries in it are simply unused.
- [x] D3 Benchmarks and reboot/recovery verified: 59.3–59.5 fps / 3.6 & 3.4 ms ui & raster / 75.7 MB on 3.0.4
  (`own_flutter_runner_plan.md` §3.4 & §4.5), ~58 fps on 3.27.1 (`flutter_upgrade_plan.md` Phase 4), 5h 40m
  stability soak (`84.7 MB` RSS, 0 restarts), and live `perf_capture.sh` touch/system check (`500/500` touch
  reports at 103 Hz, 0 cgroup throttling, 4 cores online, SoC `55.2–55.5 °C`).
- [x] D4 Docs synced (2026-12-20): UI README, `sysroot/README.md`, `own_flutter_runner_plan.md`, and
  `own_flutter_backend_plan.md` verified current; `docker/README.md` updated to remove `libsystemd`.

## Later (not part of this plan)

- Moving to a newer Flutter and the matching upstream backend.
- Our own video/intercom plugin on top of the external-texture support in this backend.

## Progress log

- 2026-12-20: C4, C6, D3, D4 completed: decided against persistent cache (`C4`) and Orvibo Dart heap caps (`C6`) based on cold-drag and 5h 40m soak data; verified live device telemetry (`D3`) and synced `docker/README.md` + plan docs (`D4`).
- 2026-11-15: C5 done: no patch needed; explicit DRM device in the launch lines, logging documented.
- 2026-11-15: C2 and C3 done: the runner is the stock template again; the two device workarounds are patches in the backend.
- 2026-11-15: D2 done: the UI runs with no library from Orvibo's `/rom/usr/share/libflutter`. Left: C2 and C3 (the two runner shims), then the optional C4 to C6.
- 2026-11-15: C1 done: the backend no longer uses `libsystemd`; the next dependency to remove is the Orvibo `libinput`/`libwacom` (D2), then the two runner shims (C2, C3).
- 2026-11-15: Phase B done and D1: the unmodified backend builds from source in the container and runs on the device (59.5 fps); `build/flutter_gui` now holds our build. The whole Flutter stack except Google's engine is built from source.
- 2026-11-15: Phase A done: the tags are the same code; upstream improvements start after the 3.0.4 engine generation.
- 2026-11-15: plan written. Upstream cloned to `tools/flutter-embedded-linux` for study; its tags map to engine
  revisions, `sd_event`/`drmIsMaster`/`eglGetDisplay` each live in one file at `e85ea0e79c`.
