# Plan: move the UI from Flutter 3.0.4 to a newer Flutter

**Goal:** run the touch UI on a Flutter newer than 3.0.4 (Dart 2.17), built entirely from this repository's tooling,
without breaking any of the device's hard limits. This follows [`own_flutter_backend_plan.md`](own_flutter_backend_plan.md),
which built the display backend from source on 3.0.4 and left "moving to a newer Flutter" as a separate project. This
document owns that project and its progress. Tick a box only when the step is done and verified. The work happens on the
branch `flutter-upgrade`; `main` keeps running 3.0.4 until the new stack is measured on the device.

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
- [ ] Look at it in the simulator (`scripts/simulator.sh`)

### Phase 3: the device stack from source
- [ ] Rebase backend patches 0001 and 0003 onto the 3.27.1 backend tag; build it
- [ ] Add `libfontconfig` (and dependencies) to the sysroot with licenses
- [ ] Build `libapp.so`, the runner and the backend (`docker/run.sh app-so`)
- [ ] Check every library the runner, engine and backend need exists on the device (`readelf -d`, then `ldd`-style check)

### Phase 4: on the device
- [ ] Deploy the stack; the UI starts, draws, takes touch
- [ ] Fonts: text renders (Roboto from the app, fallback through `fontconfig`)
- [ ] Measure against 3.0.4 with `tools/perf/perf_capture.sh -p 0`: frame rate, CPU per frame, resident and peak memory, start time
- [ ] Check the frame stalls noted in the runner plan: better, same or worse
- [ ] Long run: several hours, memory flat

### Phase 5: decide and land
- [ ] If the numbers are not worse: update the pins and every document that says 3.0.4, merge to `main`
- [ ] If not: record what failed, go back to `main`, or step down a version

## Progress
- 2026-11-15: Phase 1 done: Flutter 3.27.1 / Dart 3.6.0 / engine `cb4b5fff73` run in the build container; the engine needs `GLIBC_2.18` and `libfontconfig` only. Phase 2 (code): `pubspec.yaml` constraint raised to `>=3.6.0 <4.0.0`, no errors or warnings; 41 deprecation notices fixed (`withOpacity` to `withValues`, the tests' `binding.window` to `tester.view`); lint and all 13 widget tests pass. Not yet looked at in the simulator.
- 2026-11-15: constraints checked against the real engine artifacts, plan written; nothing built yet.
