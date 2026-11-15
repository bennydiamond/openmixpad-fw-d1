// Copyright 2021 Sony Corporation. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>

#include <iostream>
#include <memory>
#include <string>

#include "flutter_embedder_options.h"
#include "flutter_window.h"

#if defined(FLUTTER_TARGET_BACKEND_GBM)
#include <dlfcn.h>
#include <errno.h>
#include <sys/ioctl.h>

// The device's libdrm (2.4.0, from 2017-2024 vendor builds) predates drmIsMaster(), which the prebuilt GBM
// backend (libflutter_elinux_gbm.so) calls. Provide it here, exactly as libdrm implements it: only the DRM
// master may authenticate a magic number, so EACCES means "not master". The runner exports it (the
// backend library references it, so the linker puts it in the dynamic symbol table).
extern "C" __attribute__((visibility("default"))) int drmIsMaster(int fd) {
  unsigned int auth_magic = 0;  // struct drm_auth
  if (ioctl(fd, _IOW('d', 0x11, unsigned int), &auth_magic) == 0) {
    return 1;
  }
  return errno != EACCES;
}

// The EGL types and constants used below, declared here because the device sysroot has no EGL headers.
// They are the ones of EGL 1.5 on a 64-bit target; EGL_PLATFORM_GBM_KHR is from EGL_KHR_platform_gbm.
using EGLDisplay = void*;
using EGLNativeDisplayType = void*;
using EGLenum = unsigned int;
using EGLint = int;
constexpr EGLenum EGL_PLATFORM_GBM_KHR = 0x31D7;
#define EGL_NO_DISPLAY (static_cast<EGLDisplay>(nullptr))

// The prebuilt backend asks for its display with eglGetDisplay(gbm_device). The device's Mali EGL
// (libmali, built with several platforms) rejects that and returns EGL_NO_DISPLAY; it has to be asked
// for the GBM platform explicitly, through eglGetPlatformDisplayEXT, which is what Orvibo's runner does.
// The backend's call to eglGetDisplay resolves to this function, because the runner comes first in the
// symbol lookup order.
extern "C" __attribute__((visibility("default"))) EGLDisplay eglGetDisplay(
    EGLNativeDisplayType native_display) {
  using GetPlatformDisplayExt = EGLDisplay (*)(EGLenum, void*, const EGLint*);
  using GetProcAddress = void* (*)(const char*);
  auto get_proc = reinterpret_cast<GetProcAddress>(
      dlsym(RTLD_NEXT, "eglGetProcAddress"));
  if (get_proc) {
    auto get_platform_display = reinterpret_cast<GetPlatformDisplayExt>(
        get_proc("eglGetPlatformDisplayEXT"));
    if (get_platform_display) {
      EGLDisplay display = get_platform_display(
          EGL_PLATFORM_GBM_KHR, reinterpret_cast<void*>(native_display),
          nullptr);
      if (display != EGL_NO_DISPLAY) {
        return display;
      }
    }
  }
  using GetDisplay = EGLDisplay (*)(EGLNativeDisplayType);
  auto real = reinterpret_cast<GetDisplay>(dlsym(RTLD_NEXT, "eglGetDisplay"));
  return real ? real(native_display) : EGL_NO_DISPLAY;
}
#endif

int main(int argc, char** argv) {
  FlutterEmbedderOptions options;
  if (!options.Parse(argc, argv)) {
    return 0;
  }

  // Creates the Flutter project.
  const auto bundle_path = options.BundlePath();
  const std::wstring fl_path(bundle_path.begin(), bundle_path.end());
  flutter::DartProject project(fl_path);
  auto command_line_arguments = std::vector<std::string>();
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  flutter::FlutterViewController::ViewProperties view_properties = {};
  view_properties.width = options.WindowWidth();
  view_properties.height = options.WindowHeight();
  view_properties.view_mode = options.WindowViewMode();
  view_properties.view_rotation = options.WindowRotation();
  view_properties.use_mouse_cursor = options.IsUseMouseCursor();
  view_properties.use_onscreen_keyboard = options.IsUseOnscreenKeyboard();
  view_properties.use_window_decoration = options.IsUseWindowDecoraation();

  // The Flutter instance hosted by this window.
  FlutterWindow window(view_properties, project);
  if (!window.OnCreate()) {
    return 0;
  }
  window.Run();
  window.OnDestroy();

  return 0;
}
