# Changes to the Flutter display backend

The display backend, `libflutter_elinux_gbm.so`, is built from Sony's open-source
[`flutter-embedded-linux`](https://github.com/sony/flutter-embedded-linux) at the commit pinned in
`docker/run.sh` (`FLUTTER_EMBEDDED_LINUX_COMMIT`, tag `e85ea0e79c`, the Flutter 3.0.4 engine generation) by
`docker/run.sh backend`. That command exports the pinned commit from the clone in `tools/` into `build/backend-src`,
applies the patches in [`patches/`](patches/) in name order, and builds the result. The clone is never modified.

The plan and the reasons are in
[`docs/architecture/own_flutter_backend_plan.md`](../../../../docs/architecture/own_flutter_backend_plan.md).

| Patch | What it changes | Why |
| :--- | :--- | :--- |
| `0001-epoll-instead-of-sd-event.patch` | `window/elinux_window_drm.h` and a new `window/epoll_event_loop.h`: the touch (libinput) and DRM hotplug (udev) descriptors are watched with `epoll` instead of systemd's `sd_event`; the CMake files no longer link `libsystemd`. Also fixes an uninitialised event-loop pointer in the window's constructor. | The device has no `libsystemd` of its own; it was loaded, with four more libraries, from Orvibo's `/rom/usr/share/libflutter`. |
| `0002-gbm-display-through-eglgetplatformdisplayext.patch` | `surface/environment_egl.h`: on the GBM backend the EGL display is requested with `eglGetPlatformDisplayEXT(EGL_PLATFORM_GBM_KHR, ...)`, falling back to `eglGetDisplay()` when the extension is missing or fails. | The device's Mali EGL answers `eglGetDisplay(gbm_device)` with `EGL_NO_DISPLAY`. Orvibo's own runner asks for the GBM platform too. |
| `0003-drm-master-check-without-drmismaster.patch` | `window/native_window_drm_gbm.cc`: the "are we the DRM master" test is done with `drmAuthMagic()`, as libdrm implements `drmIsMaster()` itself. | The device's libdrm has `drmAuthMagic` but no `drmIsMaster`, so the library would not load. |
| `0004-engine-switch-old-gen-heap-size-in-release.patch` | `common/engine_switches.cc`: a release build takes engine switches from the environment (`FLUTTER_ENGINE_SWITCHES=1 FLUTTER_ENGINE_SWITCH_1=old-gen-heap-size=96`) again, but only the whitelisted `old-gen-heap-size=`. | Orvibo's runner capped the Dart heap at 70 MB. **Not shown to work:** a test with a 64 MB cap did not stop the heap growing past 200 MB, so do not rely on it; no launch line sets it. See the process document, "When the system hangs". |

To add a patch: edit a clean export of the pinned commit, `git diff` it into the next numbered file here, and
add a row above.
