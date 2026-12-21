// Copyright 2021 Sony Corporation. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_WINDOW_
#define FLUTTER_WINDOW_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter_plugin_registrar.h>
#include <flutter_texture_registrar.h>

#include <cstdint>
#include <memory>

#include "video_shm.h"

class FlutterWindow {
 public:
  explicit FlutterWindow(
      const flutter::FlutterViewController::ViewProperties view_properties,
      const flutter::DartProject project);
  ~FlutterWindow() = default;

  // Prevent copying.
  FlutterWindow(FlutterWindow const&) = delete;
  FlutterWindow& operator=(FlutterWindow const&) = delete;

  bool OnCreate();
  void OnDestroy();
  void Run();

 private:
  static const FlutterDesktopPixelBuffer* OnCopyPixelBuffer(
      size_t width, size_t height, void* user_data);
  static const FlutterDesktopEGLImage* OnEGLImageTexture(
      size_t width, size_t height, void* egl_display, void* egl_context,
      void* user_data);

  void InitVideoTexture();
  void PollDmabufSocket(void* egl_display);
  void ReleaseDmabufResources(void* egl_display);

  flutter::FlutterViewController::ViewProperties view_properties_;
  flutter::DartProject project_;
  std::unique_ptr<flutter::FlutterViewController> flutter_view_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      video_channel_;
  FlutterDesktopTextureRegistrarRef texture_registrar_ = nullptr;
  int64_t video_texture_id_ = -1;
  mixpad_video_shm_t* video_shm_ = nullptr;
  uint32_t last_video_seq_ = 0;
  FlutterDesktopPixelBuffer pixel_buffer_ = {};
  FlutterDesktopEGLImage egl_image_ = {};
  int dmabuf_listen_fd_ = -1;
  int dmabuf_fds_[2] = {-1, -1};
  void* dmabuf_egl_images_[2] = {nullptr, nullptr};
  void* fallback_egl_image_ = nullptr;
  uint32_t fallback_gl_tex_ = 0;
  uint32_t dmabuf_session_ = 0;
  bool dmabuf_ready_ = false;
};

#endif  // FLUTTER_WINDOW_
