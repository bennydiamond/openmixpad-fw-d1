# Plan: move the UI from Flutter 3.0.4 to a newer Flutter

**Goal:** run the touch UI on a Flutter newer than 3.0.4 (Dart 2.17), built entirely from this repository's tooling,
without breaking any of the device's hard limits. This follows [`own_flutter_backend_plan.md`](own_flutter_backend_plan.md),
which built the display backend from source on 3.0.4 and left "moving to a newer Flutter" as a separate project. This
document owns that project and its progress. **Status: adopted (2026-11-15).** The stack on `main` and on the device is Flutter 3.27.1; the 3.0.4 stack is kept on the branch `flutter-3.0.4` and as a copy on the device (see *Rolling back to 3.0.4*). Tick a box only when the step is done and verified. The work was done on the
branch `flutter-upgrade`, merged into `main` once the new stack ran on the device.

## Why we upgraded, and what it gave us

**Why.** Flutter 3.0.4 (mid-2022) and Dart 2.17 were the oldest thing in the stack, and everything else about the UI was
going to grow on top of it. Staying put meant: no Dart 3 language (records, patterns, sealed classes), no newer Flutter APIs
or packages (a package that needs a newer SDK cannot be used), and none of the framework and engine fixes of two and a half
years (text, scrolling, leaks, gestures). The display backend's upstream improvements after the 3.0.4 generation could not
be taken without a newer engine (see [`own_flutter_backend_plan.md`](own_flutter_backend_plan.md)). The UI is about to get
much more complex, so the cost of moving only goes up. We did not upgrade for speed, and we did not expect it.

**What it gave us, measured on the device:**
- Frame rate and frame intervals: no measurable difference, with an injected drag or a real finger (two runs each).
- Resident memory: the same (about 77 MB against 80 MB). Address space: 707 MB against 858 MB.
- Raster CPU per frame: about 25% higher (3.3 to 4.2 ms injected; 14% to 15 to 17% of a core under a finger).
- Dependencies: `libsystemd` is gone; `libfontconfig` is new (already on the device).
- The person using the unit finds 3.27.1 smoother. The frame intervals do not show why; touch latency was not measured.

**Why 3.27.1.** It is the newest version with a flutter-elinux release, and every limit we could check passes
(`docker/flutter-compat.sh`). 3.24.5 and 3.22.3 were the fallbacks if it had failed on the device; it did not.

**Decision (2026-11-15).** Keep 3.27.1 as the stack although the frame measurements are neutral. Keep the branch
`flutter-3.0.4` (pushed to origin) and a copy of the 3.0.4 stack on the device, so going back is cheap (*Rolling back to
3.0.4* below). Not done before adopting it: a several-hour memory run.

## The hard limits, and what we measured (2026-11-15)

| Limit | Value | Check |
| :--- | :--- | :--- |
| glibc on the device | 2.29 | Every engine from 3.0.4 to 3.27.1 (`libflutter_engine.so`, arm64 release) needs at most `GLIBC_2.18`; none needs a `libstdc++` version (it is linked in). **Not a limit** |
| `libstdc++` on the device | 6.0.28 (GLIBCXX 3.4.28) | The prebuilt backends need at most `GLIBCXX_3.4.21`; our own build is made with the Ubuntu 20.04 GCC 9 toolchain, as now |
| Host tools in the build container (Ubuntu 20.04, glibc 2.31) | | `gen_snapshot` (all versions) needs at most `GLIBC_2.17`; the Dart 3.6.0 `dart` binary needs `GLIBC_2.17`. **Not a limit** |
| Libraries the engine links | | Up to 3.10.6 only libc, libm, libdl, libpthread. **From 3.13 on, also `libfontconfig.so.1`.** The device already has it (1.12.0), with FreeType, expat, libuuid and `/etc/fonts/fonts.conf`; all 44 `Fc*` symbols the 3.27.1 engine imports exist in it. Not in `sysroot/` yet |
| Backend build | CMake 3.10+, C++17 | Same at the 3.19, 3.24 and 3.27 tags; the image has both |
| Kernel 4.4, Mali GLES driver, 471 MB RAM | | **Not checkable without running it.** The risks are a newer Skia needing a GL feature the Mali driver lacks, a larger memory and CPU cost, and the frame stalls seen on 3.0.4 changing |
| The UI's own code | Dart `>=2.17.0 <3.0.0`, no pub packages | Dart 3 raises the language floor and removes old Flutter APIs; found by compiling |

The flutter-elinux tags exist for 3.3.x, 3.7.x, 3.10.x, 3.13.x, 3.16.x, 3.19.x, 3.22.x, 3.24.x and 3.27.x (latest 3.27.1);
the backend source has a tag per engine revision. Engine revisions: 3.19.6 `c4cd48e186`, 3.22.3 `235db911ba`, 3.24.5
`a18df97ca5`, 3.27.1 `cb4b5fff73`.

**Target: 3.27.1** (Dart 3.6), the newest with a flutter-elinux release, since every limit we can check passes. If it fails
on the device for a reason we cannot fix, step down to 3.24.5, then 3.22.3 (the first versions after the `fontconfig`
change), and record why.

## What has to change

- The flutter-elinux SDK (`tools/flutter-elinux`, pinned in `docker/run.sh`) and its engine artifacts.
- `elinux/runner` (the flutter-elinux template for the new version) and the runner's CMake.
- The backend: patches 0001 (epoll instead of `sd_event`) and 0003 (`drmIsMaster`) no longer apply to the newer source and
  must be rebased; 0002 (GBM platform display) applies as is. Patch 0004 is the old engine-switch heap patch, which did
  nothing; drop it unless the new embedder needs it.
- `sysroot/`: add `libfontconfig` and what it needs, from the device's own copies or free-software sources, with licenses.
- `pubspec.yaml` (`sdk` constraint) and whatever the compiler finds in `lib/`.
- The documents that say 3.0.4 (README, `docker/README.md`, runner and backend plans, UI README).

## Phases

### Phase 1: the new SDK, next to the old one
- [x] Keep the 3.0.4 SDK as `tools/flutter-elinux-3.0.4` (rollback), clone flutter-elinux 3.27.1 as `tools/flutter-elinux`
- [x] `flutter-elinux precache --elinux` for 3.27.1 (host, with network); check the artifacts' glibc again from the SDK itself
- [x] `docker/run.sh` builds with the new SDK in the container (offline)

### Phase 2: the app compiles and runs in the simulator
- [x] Raise the `sdk` constraint, `flutter pub get`, `flutter analyze`: list every error
- [x] Fix the code until analyze and `scripts/test.sh` pass
- [x] Look at it in the simulator (`scripts/simulator.sh`), works: it did not link at first, because the x64 engine of 3.13 and later needs `libfontconfig.so.1` and the simulator image (`docker/Dockerfile.simulator`) lacked it; `libfontconfig1` is added and it builds and runs (confirmed by eye, 2026-11-16)

### Phase 3: the device stack from source
- [x] Port the backend patches onto the 3.27.1 backend tag; build it (upstream now has a libuv event loop: patch 0001 is a header-only epoll replacement for it instead of a rewrite; 0002 and 0003 as before; new 0004 defines `DRM_MODE_CONNECTOR_USB` for the container's older libdrm headers)
- [x] `libfontconfig` in the sysroot: not needed. Only the prebuilt engine uses it, the engine is not linked from the sysroot, and the device has the library
- [x] Build `libapp.so`, the runner and the backend (`docker/run.sh app-so`)
- [x] Check every library the runner, engine and backend need exists on the device (`readelf -d`, then `ldd`-style check)

### Phase 4: on the device
- [x] Deploy the stack; the UI starts and draws (frames are presented at about 58 fps during an injected drag). Looked at by eye afterwards: text and fonts render correctly
- [x] Fonts: text renders (Roboto from the app, fallback through `fontconfig`); confirmed by eye on the device, 2026-11-15
- [x] Measure against 3.0.4 with `tools/perf/perf_capture.sh -p 0`: frame rate, CPU per frame, resident and peak memory, start time
- [x] Check the frame stalls noted in the runner plan: no measurable difference under a real finger, two runs each (see Progress)
- [x] Long run: several hours, memory flat (2026-12-20: 5h 40m soak on `192.168.1.231`, 12 samples, PID `27597` unchanged, `VmRSS` `84392 → 84668 kB`, `+276 kB`, SoC `53.3–55.2 °C`)

### Phase 5: decide and land
- [x] The numbers are not worse (frame intervals, memory) and the person finds it smoother: pins and every document that said 3.0.4 updated, merged to `main`. The several-hour memory run (Phase 4) was not done before merging, by decision
- [x] (not needed) record what failed, go back, or step down a version

## Upgrading again

What worked for 3.0.4 to 3.27.1, in order. Most steps are in the build container; nothing here needs the host's compiler.

1. **Check the limits first.** `scripts/shell.sh docker/flutter-compat.sh <flutter-elinux tag>` downloads that version's engine
   and `gen_snapshot` and compares what they need with the device (glibc 2.29, GLIBCXX 3.4.28, CXXABI 1.3.12) and the build
   container (glibc 2.31), and lists the libraries the engine links that are not in `sysroot/`. Each of those must exist on the
   device. The tags are listed with `git ls-remote --tags https://github.com/sony/flutter-elinux`. What it cannot tell: whether
   the engine works with the Mali driver and kernel 4.4, and what it costs in CPU and memory. Only running it does.
2. **Get the SDK beside the old one**, so the old one stays as a rollback: `mv tools/flutter-elinux tools/flutter-elinux-<old>`,
   clone `sony/flutter-elinux` at the tag into `tools/flutter-elinux`, then
   `scripts/shell.sh tools/flutter-elinux/bin/flutter-elinux precache --elinux` (needs the network). The "should not have
   happened" lines it prints for the elinux artifacts are Flutter's generic warning about a download host that is not Google's.
3. **Pin it** in `docker/run.sh`: `FLUTTER_ELINUX_COMMIT` (the tag's commit) and `FLUTTER_EMBEDDED_LINUX_COMMIT` (the backend
   source). The backend repository's tags are the first 10 characters of the engine revision in the SDK's
   `bin/internal/engine.version`: `git -C tools/flutter-embedded-linux rev-parse <tag>^{commit}`.
4. **The app:** raise the `sdk` constraint in `pubspec.yaml`, then `scripts/lint.sh` and `scripts/test.sh`. For 3.27.1 this
   found no errors, only deprecations.
5. **The backend:** try the patches on a clean export of the new source (`git archive`, `git init`, `patch -p1 -F3`). Rebase
   what fails, drop what upstream now does itself, and regenerate the files in `elinux/backend/patches/` with `git diff`.
   Newer upstream may need a build-container tweak (for 3.27.1: a constant missing from the container's libdrm headers).
6. **The runner:** compare `tools/flutter-elinux/templates/app/` with our `elinux/` files. For 3.27.1 the runner sources were
   identical and only the CMake file differed: the new tool forces clang and expects `--target-compiler-triple` and
   `--target-sysroot` (set in `docker/run.sh`, `arm64_args`), and passes `CMAKE_SYSROOT` where the old one passed
   `FLUTTER_TARGET_PLATFORM_SYSROOT`.
7. **Build:** `scripts/build.sh flutter`. It rebuilds the whole stack whenever the SDK, the pins, the patches or the runner's
   CMake file change (a hash in `build/flutter_gui/.stack-stamp`), so swapping SDKs cannot reuse a `libapp.so` of the wrong
   version.
8. **On the device:** first copy the working stack aside (`/userdata/flutter_gui/rollback-<old>`), then
   `scripts/deploy.sh mixpad_flutter_gui mixpad_flutter_runner mixpad_flutter_engine mixpad_flutter_backend`. Measure against
   the old stack with `tools/perf/perf_capture.sh -p 0` (injected drag) and `-p 0 -f 12` (real finger; swap the stacks between
   runs and repeat, one run varies by more than the versions differ), and look at the screen: text, touch, fonts.
9. **Adopt or back out:** update the pins and every document that names the version, keep a branch of the previous stack.

## Rolling back to 3.0.4

Nothing from 3.0.4 was deleted. A stack must be one version throughout: `libapp.so` only loads in the engine that matches its
Flutter, and the runner and backend are built against that engine's embedder API.

**On the device only (fast, no build):** the 3.0.4 runner and libraries are in `/userdata/flutter_gui/rollback-3.0.4`.

```sh
ssh root@<DEVICE_IP> 'cd /userdata/flutter_gui && for f in libapp.so libflutter_engine.so libflutter_elinux_gbm.so; do
  cp -p rollback-3.0.4/$f bundle/lib/$f.tmp && mv bundle/lib/$f.tmp bundle/lib/$f; done
  cp -p rollback-3.0.4/mixpad_gui mixpad_gui.tmp && mv mixpad_gui.tmp mixpad_gui; sync; killall -9 mixpad_gui'
```

`user_services.sh` starts the UI again. This copy is not part of any update package: installing a package built from `main`
puts 3.27.1 back, and it is not in the repository, so a device that has had its `/userdata` reset no longer has it.

**From source:** the branch `flutter-3.0.4` is `main` as it was just before the upgrade (commit `1676231`): the 3.0.4 pins in
`docker/run.sh`, the old backend patches, the old runner CMake.

1. `git checkout flutter-3.0.4`.
2. Switch the SDK. `tools/` is not in git. `docker/run.sh` only clones the SDK when `tools/flutter-elinux` is absent, so move
   the 3.27.1 one away first. On the machine that made the upgrade the 3.0.4 SDK is kept as `tools/flutter-elinux-3.0.4`:
   `mv tools/flutter-elinux tools/flutter-elinux-3.27.1 && mv tools/flutter-elinux-3.0.4 tools/flutter-elinux`. On another
   machine, `mv tools/flutter-elinux tools/flutter-elinux-3.27.1` and run `scripts/init.sh` (it clones and pins 3.0.4).
3. `scripts/build.sh flutter` (builds `libapp.so`, the runner and the backend from the branch's pins; the stack stamp makes it rebuild after the SDK swap).
4. `scripts/deploy.sh mixpad_flutter_gui mixpad_flutter_runner mixpad_flutter_engine mixpad_flutter_backend`.

To go forward again: `git checkout main`, swap the SDK directories back, and repeat steps 3 and 4.

## Progress
- 2026-11-16: Found that the data the UI reads was stale on the device, because it was never in a package: `bundle/data/icudtl.dat`
  was ICU **70** data from the 3.0.4 stack while the 3.27 engine uses ICU **74**, and `flutter_assets/fonts/MaterialIcons-Regular.otf`
  was a 2,032-byte subset from Nov 9 that lacks the power icon the switch-mode button added later (the button showed nothing). ICU
  rejects data of another version, so line breaking and bidi text were probably running without ICU data; short Latin labels hid
  it. Fixed: the build stages `data/` next to the runner and the packages and dev deploys carry six new components. The ICU file
  shipped is the engine's own 0.8 MB `icudtl.dat` (same ICU 74), not the 10 MB one the flutter-elinux bundle contains, because a
  package rewrites every payload file to flash on each install. The icon font is rebuilt with every build, so a new icon now
  reaches the device with the UI that uses it.
- 2026-11-15: Build reproducibility checked from a fresh clone: `git clone`, `scripts/init.sh`, `scripts/build.sh ui`, all
  through Docker, in a different directory, with no `tools/`, `build/` or device from the working checkout. It cloned and
  pinned the SDK and the backend source, built, and produced the UI update package with the four 3.27.1 components. The
  engine, the backend and `libapp.so` are bit-for-bit identical to the working checkout's; only the runner binary differs
  (it embeds its build path). Found on the way and fixed: `scripts/build.sh flutter` did not notice a changed SDK, pins,
  backend patches or runner CMake file (see `docker/README.md`).
- 2026-11-15: Real finger drag, 12 s on the test slider, two runs per version, the same gesture asked each time, the stacks
  swapped on the device between runs (`perf_capture.sh -p 0 -f 12`). The finger was down the whole time, so only frame
  intervals under 100 ms count as "while moving"; longer ones may be pauses.

  | While moving | 3.0.4 run 1 | 3.0.4 run 2 | 3.27.1 run 1 | 3.27.1 run 2 |
  | :--- | :--- | :--- | :--- | :--- |
  | mean frame interval | 22.4 ms | 19.7 ms | 20.4 ms | 21.4 ms |
  | intervals of 34 to 100 ms (visible hitches) | 40 | 18 | 22 | 26 |
  | raster CPU per frame (share of a core) | 14% | 14% | 17% | 15% |

  **Conclusion: no measurable difference in smoothness.** The first pair looked like 45% fewer hitches on 3.27.1; the second
  pair went the other way. Run to run, the same version varies by more than the versions differ (18 to 40 hitches on 3.0.4).
  The raster cost is a little higher on 3.27.1 in both runs. The person reported 3.27.1 feels smoother; this measurement
  neither confirms nor contradicts it, so it may be something the frame intervals do not capture (touch latency, for one).
  Both 3.0.4 runs also had flash writes going on during the drag (`rkflash` 3.5% and 2.1% of a core), the 3.27.1 runs had
  none; the cause is not known and was not looked into.

- 2026-11-15: Phase 3 and most of Phase 4 on the device (rollback copy of the 3.0.4 stack in `/userdata/flutter_gui/rollback-3.0.4`).
  The whole stack builds from source on 3.27.1: engine needs `GLIBC_2.18`, runner and backend `GLIBC_2.17` and `GLIBCXX_3.4.26`;
  `libsystemd` is gone, `libfontconfig` is the one new library (on the device). Measured with `perf_capture.sh -p 0`, 5 s
  injected drag, same device, same minute:

  | | 3.0.4 | 3.27.1 (3 runs) |
  | :--- | :--- | :--- |
  | frames presented | 59.7 fps | 57.5, 58.7, 59.1 fps |
  | frame interval p99 / max | 17 / 18 ms | 17 to 33 / 33 to 166 ms (one frame over 34 ms in two of three runs) |
  | Dart (UI thread) CPU per frame | 3.6 ms | 3.2 to 3.5 ms |
  | raster (Skia) CPU per frame | 3.3 ms | 4.1 to 4.2 ms |
  | Mali driver CPU per frame | 0.7 ms | 0.8 ms |
  | resident / peak resident | 77 / 78 MB | 80 / 82 MB |
  | address space | 858 MB (peak 916) | 707 MB (peak 710) |

  So: it works, with a little less smoothness (an occasional 33 to 50 ms frame, once 166 ms) and about 25% more raster CPU.
  `tools/perf/analyze.py` now also finds the raster thread of newer engines (`io.flutter.raster`).
- 2026-11-15: Phase 1 done: Flutter 3.27.1 / Dart 3.6.0 / engine `cb4b5fff73` run in the build container; the engine needs `GLIBC_2.18` and `libfontconfig` only. Phase 2 (code): `pubspec.yaml` constraint raised to `>=3.6.0 <4.0.0`, no errors or warnings; 41 deprecation notices fixed (`withOpacity` to `withValues`, the tests' `binding.window` to `tester.view`); lint and all 13 widget tests pass. Not yet looked at in the simulator.
- 2026-11-15: constraints checked against the real engine artifacts, plan written; nothing built yet.
