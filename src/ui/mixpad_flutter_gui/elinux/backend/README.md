# Changes to the Flutter display backend

The display backend, `libflutter_elinux_gbm.so`, is built from Sony's open-source
[`flutter-embedded-linux`](https://github.com/sony/flutter-embedded-linux) at the commit pinned in
`docker/run.sh` (`FLUTTER_EMBEDDED_LINUX_COMMIT`, tag `cb4b5fff73`, the Flutter 3.27.1 engine) by
`docker/run.sh backend`. That command exports the pinned commit from the clone in `tools/` into `build/backend-src`,
applies the patches in [`patches/`](patches/) in name order, and builds the result. The clone is never modified.

The plan and the reasons are in
[`docs/architecture/own_flutter_backend_plan.md`](../../../../../docs/architecture/own_flutter_backend_plan.md).

| Patch | What it changes | Why |
| :--- | :--- | :--- |
| `0001-epoll-shim-for-libuv.patch` | A new header-only `window/uv_shim/uv.h`: the few libuv calls `elinux_window_drm.h` uses (one loop, two poll handles, a non-blocking run), over `epoll`. `cmake/package.cmake` uses it when neither `libsystemd` nor `libuv` is installed instead of stopping with an error; `cmake/build.cmake` adds its include directory. | Upstream needs `libsystemd` or `libuv` for the touch (libinput) and DRM hotplug (udev) descriptors. The device has neither, and we would rather not ship a library for it. (Before the 3.27 upgrade this patch was a rewrite of the window code to use `epoll` instead of `sd_event`.) |
| `0002-gbm-display-through-eglgetplatformdisplayext.patch` | `surface/environment_egl.h`: on the GBM backend the EGL display is requested with `eglGetPlatformDisplayEXT(EGL_PLATFORM_GBM_KHR, ...)`, falling back to `eglGetDisplay()` when the extension is missing or fails. | The device's Mali EGL answers `eglGetDisplay(gbm_device)` with `EGL_NO_DISPLAY`. Orvibo's own runner asks for the GBM platform too. |
| `0003-drm-master-check-without-drmismaster.patch` | `window/native_window_drm_gbm.cc`: the "are we the DRM master" test is done with `drmAuthMagic()`, as libdrm implements `drmIsMaster()` itself. | The device's libdrm has `drmAuthMagic` but no `drmIsMaster`, so the library would not load. |
| `0004-drm-connector-usb-fallback.patch` | `window/native_window_drm.cc`: defines `DRM_MODE_CONNECTOR_USB` (20, the kernel's value) when the header lacks it. | Only the build container's libdrm headers (Ubuntu 20.04) are too old for it; the device is not affected. |
| `0005-drm-page-flip-when-crtc-active.patch` | `window/native_window_drm_gbm.{h,cc}`: checks `drm_crtc_` state (`mode_valid`, `buffer_id != 0`, matching mode timings) at startup and uses `drmModePageFlip` (`DRM_MODE_PAGE_FLIP_EVENT` + `poll`/`drmHandleEvent`) instead of calling `drmModeSetCrtc` on every `SwapBuffers()`, falling back to `drmModeSetCrtc` when unconfigured or if page-flip fails. | Avoids redundant `drmModeSetCrtc` mode sets on already-configured CRTCs and per-frame mode commits in `SwapBuffers()`. |
| `0006-wait-for-events-instead-of-sleeping.patch` | A new exported function, `FlutterDesktopViewWaitForEvent(view, timeout)`: sleeps on the window's epoll descriptor (touch, hotplug) and on an `eventfd` that `TaskRunner` writes when another thread posts a task. | Upstream leaves the platform loop to sleep for a fixed time, so a touch or a posted task waited for up to 16 ms and an idle UI woke 62 times a second. The runner (`elinux/runner/flutter_window.cc`) looks the function up at run time and sleeps as before when it is missing (the simulator's backend). |
| `0007-egl-config-for-the-gbm-surface-format.patch` | `surface/context_egl.cc`: among the EGL configs that fit, picks one whose native format is ARGB8888 or XRGB8888, the format of the window surface. It keeps the first one, as before, when none says so. | Our base image (`base_image/`) uses Mesa, which sorts 10-bit configs first and refuses to create a surface from a config of another format. |

To add a patch: edit a clean export of the pinned commit, `git diff` it into the next numbered file here, and
add a row above.
