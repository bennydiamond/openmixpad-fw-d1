// Copyright 2021 Sony Corporation. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter_window.h"

#include <fcntl.h>
#include <flutter/plugin_registrar.h>
#include <flutter/standard_method_codec.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include <chrono>
#include <cmath>
#include <cstring>
#include <iostream>
#include <thread>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(
    const flutter::FlutterViewController::ViewProperties view_properties,
    const flutter::DartProject project)
    : view_properties_(view_properties), project_(project) {}

const FlutterDesktopPixelBuffer* FlutterWindow::OnCopyPixelBuffer(
    size_t /*width*/, size_t /*height*/, void* user_data) {
  auto* self = static_cast<FlutterWindow*>(user_data);
  if (!self || !self->video_shm_) {
    return nullptr;
  }
  uint32_t slot =
      __atomic_load_n(&self->video_shm_->active_slot, __ATOMIC_ACQUIRE) & 1u;
  self->pixel_buffer_.buffer = self->video_shm_->slots[slot];
  self->pixel_buffer_.width = MIXPAD_VIDEO_W;
  self->pixel_buffer_.height = MIXPAD_VIDEO_H;
  self->pixel_buffer_.release_callback = nullptr;
  self->pixel_buffer_.release_context = nullptr;
  return &self->pixel_buffer_;
}

void FlutterWindow::InitVideoTexture() {
  int fd = open(MIXPAD_VIDEO_SHM_PATH, O_CREAT | O_RDWR, 0666);
  if (fd >= 0) {
    (void)fchmod(fd, 0666);
    if (ftruncate(fd, static_cast<off_t>(sizeof(mixpad_video_shm_t))) == 0) {
      void* map = mmap(nullptr, sizeof(mixpad_video_shm_t),
                       PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
      if (map != MAP_FAILED) {
        video_shm_ = static_cast<mixpad_video_shm_t*>(map);
        if (video_shm_->magic != MIXPAD_VIDEO_MAGIC) {
          std::memset(video_shm_, 0, sizeof(mixpad_video_shm_t));
          video_shm_->magic = MIXPAD_VIDEO_MAGIC;
          video_shm_->width = MIXPAD_VIDEO_W;
          video_shm_->height = MIXPAD_VIDEO_H;
        }
        last_video_seq_ =
            __atomic_load_n(&video_shm_->frame_seq, __ATOMIC_ACQUIRE);
      }
    }
    close(fd);
  }

  auto raw_registrar =
      flutter_view_controller_->engine()->GetRegistrarForPlugin("MixpadVideo");
  if (!raw_registrar) {
    return;
  }
  texture_registrar_ = FlutterDesktopRegistrarGetTextureRegistrar(raw_registrar);
  if (texture_registrar_) {
    FlutterDesktopTextureInfo info = {};
    info.type = kFlutterDesktopPixelBufferTexture;
    info.pixel_buffer_config.callback = &FlutterWindow::OnCopyPixelBuffer;
    info.pixel_buffer_config.user_data = this;
    video_texture_id_ =
        FlutterDesktopTextureRegistrarRegisterExternalTexture(
            texture_registrar_, &info);
  }

  auto* cpp_registrar =
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrar>(raw_registrar);
  if (cpp_registrar) {
    video_channel_ =
        std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
            cpp_registrar->messenger(), "org.mixpad/video",
            &flutter::StandardMethodCodec::GetInstance());
    video_channel_->SetMethodCallHandler(
        [this](const flutter::MethodCall<flutter::EncodableValue>& call,
               std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                   result) {
          if (call.method_name() == "getTextureId") {
            result->Success(flutter::EncodableValue(video_texture_id_));
          } else if (call.method_name() == "setZoom") {
            bool zoomed = false;
            int32_t pan_x = 0;
            uint32_t overlay_bottom_px = 0;
            if (const auto* b =
                    std::get_if<bool>(call.arguments())) {
              zoomed = *b;
            } else if (const auto* m =
                           std::get_if<flutter::EncodableMap>(call.arguments())) {
              auto z_it = m->find(flutter::EncodableValue("zoomed"));
              if (z_it != m->end()) {
                if (const auto* zb = std::get_if<bool>(&z_it->second)) {
                  zoomed = *zb;
                }
              }
              auto p_it = m->find(flutter::EncodableValue("pan_x"));
              if (p_it != m->end()) {
                if (const auto* pi = std::get_if<int32_t>(&p_it->second)) {
                  pan_x = *pi;
                } else if (const auto* pl = std::get_if<int64_t>(&p_it->second)) {
                  pan_x = static_cast<int32_t>(*pl);
                }
              }
              auto o_it = m->find(flutter::EncodableValue("overlay_bottom_px"));
              if (o_it != m->end()) {
                int32_t ov = 0;
                if (const auto* oi = std::get_if<int32_t>(&o_it->second)) {
                  ov = *oi;
                } else if (const auto* ol = std::get_if<int64_t>(&o_it->second)) {
                  ov = static_cast<int32_t>(*ol);
                }
                if (ov > 0) {
                  overlay_bottom_px = static_cast<uint32_t>(ov > 200 ? 200 : ov);
                }
              }
            }
            if (pan_x < -1000) pan_x = -1000;
            if (pan_x > 1000) pan_x = 1000;
            if (video_shm_) {
              __atomic_store_n(&video_shm_->overlay_bottom_px,
                               overlay_bottom_px, __ATOMIC_RELEASE);
              __atomic_store_n(&video_shm_->pan_x_permille,
                               zoomed ? pan_x : 0, __ATOMIC_RELEASE);
              __atomic_store_n(&video_shm_->zoom_mode, zoomed ? 1u : 0u,
                               __ATOMIC_RELEASE);
            }
            result->Success(flutter::EncodableValue(zoomed));
          } else if (call.method_name() == "resetVideo") {
            // Blank the picture and forget the last session: the player is killed without a chance to clean up, so its
            // last frame (zoomed or not) would otherwise stay in the buffer and be shown by the next overlay until
            // the new stream's first frame replaces it.
            if (video_shm_) {
              std::memset(video_shm_->slots, 0, sizeof(video_shm_->slots));
              __atomic_store_n(&video_shm_->zoom_mode, 0u, __ATOMIC_RELEASE);
              __atomic_store_n(&video_shm_->pan_x_permille, 0, __ATOMIC_RELEASE);
              __atomic_store_n(&video_shm_->overlay_bottom_px, 0u,
                               __ATOMIC_RELEASE);
              __atomic_store_n(&video_shm_->playing, 0u, __ATOMIC_RELEASE);
              __atomic_store_n(&video_shm_->frames_presented, 0u,
                               __ATOMIC_RELEASE);
              __atomic_add_fetch(&video_shm_->frame_seq, 1u, __ATOMIC_ACQ_REL);
            }
            result->Success(flutter::EncodableValue(true));
          } else if (call.method_name() == "getFrames") {
            // How many frames the current player has shown (0 until the first).
            int32_t frames =
                video_shm_ ? static_cast<int32_t>(__atomic_load_n(
                                 &video_shm_->frames_presented,
                                 __ATOMIC_ACQUIRE))
                           : 0;
            result->Success(flutter::EncodableValue(frames));
          } else {
            result->NotImplemented();
          }
        });
  }
}

bool FlutterWindow::OnCreate() {
  flutter_view_controller_ = std::make_unique<flutter::FlutterViewController>(
      view_properties_, project_);

  // Ensure that basic setup of the controller was successful.
  if (!flutter_view_controller_->engine() ||
      !flutter_view_controller_->view()) {
    return false;
  }

  // Register Flutter plugins.
  RegisterPlugins(flutter_view_controller_->engine());
  InitVideoTexture();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (texture_registrar_ && video_texture_id_ >= 0) {
    FlutterDesktopTextureRegistrarUnregisterExternalTexture(
        texture_registrar_, video_texture_id_);
    video_texture_id_ = -1;
  }
  video_channel_ = nullptr;
  if (video_shm_) {
    munmap(video_shm_, sizeof(mixpad_video_shm_t));
    video_shm_ = nullptr;
  }
  if (flutter_view_controller_) {
    flutter_view_controller_ = nullptr;
  }
}

void FlutterWindow::Run() {
  // Main loop.
  auto next_flutter_event_time =
      std::chrono::steady_clock::time_point::clock::now();
  while (flutter_view_controller_->view()->DispatchEvent()) {
    // Wait until the next event (capped to 4 ms during active video playback
    // and 16 ms when idle so input and external texture frames are never
    // delayed by long Dart timers).
    {
      auto wait_duration =
          std::max(std::chrono::nanoseconds(0),
                   next_flutter_event_time -
                       std::chrono::steady_clock::time_point::clock::now());
      bool video_playing =
          video_shm_ &&
          (__atomic_load_n(&video_shm_->playing, __ATOMIC_ACQUIRE) != 0);
      auto max_wait = video_playing ? std::chrono::nanoseconds(4000000)
                                    : std::chrono::nanoseconds(16000000);
      wait_duration = std::min(wait_duration, max_wait);
      if (wait_duration > std::chrono::nanoseconds(0)) {
        std::this_thread::sleep_for(
            std::chrono::duration_cast<std::chrono::microseconds>(
                wait_duration));
      }
    }

    if (video_shm_ && texture_registrar_ && video_texture_id_ >= 0) {
      uint32_t seq =
          __atomic_load_n(&video_shm_->frame_seq, __ATOMIC_ACQUIRE);
      if (seq != last_video_seq_) {
        last_video_seq_ = seq;
        FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
            texture_registrar_, video_texture_id_);
      }
    }

    // Processes any pending events in the Flutter engine, and returns the
    // number of nanoseconds until the next scheduled event (or max, if none).
    auto wait_duration = flutter_view_controller_->engine()->ProcessMessages();
    {
      auto next_event_time = std::chrono::steady_clock::time_point::max();
      if (wait_duration != std::chrono::nanoseconds::max()) {
        next_event_time =
            std::min(next_event_time,
                     std::chrono::steady_clock::time_point::clock::now() +
                         wait_duration);
      } else {
        // Wait for the next frame if no events.
        auto frame_rate = flutter_view_controller_->view()->GetFrameRate();
        next_event_time = std::min(
            next_event_time,
            std::chrono::steady_clock::time_point::clock::now() +
                std::chrono::milliseconds(
                    static_cast<int>(std::trunc(1000000.0 / frame_rate))));
      }
      next_flutter_event_time = next_event_time;
    }
  }
}
