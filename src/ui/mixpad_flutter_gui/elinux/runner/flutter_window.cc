// Copyright 2021 Sony Corporation. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter_window.h"

#include <dlfcn.h>
#include <fcntl.h>
#include <flutter/plugin_registrar.h>
#include <flutter/standard_method_codec.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

#include <chrono>
#include <cmath>
#include <cstring>
#include <iostream>
#include <thread>

#include "flutter/generated_plugin_registrant.h"

namespace {

constexpr uint32_t kGlTexture2D = 0x0DE1;
constexpr uint32_t kGlRgba = 0x1908;
constexpr uint32_t kGlUnsignedByte = 0x1401;
constexpr uint32_t kGlTextureMinFilter = 0x2801;
constexpr uint32_t kGlTextureMagFilter = 0x2800;
constexpr uint32_t kGlTextureWrapS = 0x2802;
constexpr uint32_t kGlTextureWrapT = 0x2803;
constexpr uint32_t kGlLinear = 0x2601;
constexpr uint32_t kGlClampToEdge = 0x812F;

constexpr int32_t kEglWidth = 0x3057;
constexpr int32_t kEglHeight = 0x3056;
constexpr int32_t kEglNone = 0x3038;
constexpr uint32_t kEglGlTexture2DKhr = 0x30B1;
constexpr uint32_t kEglLinuxDmaBufExt = 0x3270;
constexpr int32_t kEglLinuxDmaBufFourccExt = 0x3271;
constexpr int32_t kEglDmaBufPlane0FdExt = 0x3272;
constexpr int32_t kEglDmaBufPlane0OffsetExt = 0x3273;
constexpr int32_t kEglDmaBufPlane0PitchExt = 0x3274;
constexpr int32_t kDrmFormatAbgr8888 = 0x34324241; /* R,G,B,A in memory */

struct EglGlProcs {
  void* (*eglGetCurrentDisplay)(void);
  void* (*eglGetProcAddress)(const char* procname);
  void* (*eglCreateImageKHR)(void* dpy, void* ctx, uint32_t target,
                             void* buffer, const int32_t* attrib_list);
  uint32_t (*eglDestroyImageKHR)(void* dpy, void* image);
  void (*glGenTextures)(int32_t n, uint32_t* textures);
  void (*glDeleteTextures)(int32_t n, const uint32_t* textures);
  void (*glBindTexture)(uint32_t target, uint32_t texture);
  void (*glTexParameteri)(uint32_t target, uint32_t pname, int32_t param);
  void (*glTexImage2D)(uint32_t target, int32_t level, int32_t internalformat,
                       int32_t width, int32_t height, int32_t border,
                       uint32_t format, uint32_t type, const void* data);
  bool valid;
  bool dmabuf_valid;
};

const EglGlProcs& GetEglGlProcs() {
  static EglGlProcs p = {};
  static bool initialized = false;
  if (initialized) return p;
  initialized = true;

  void* egl_lib = dlopen("libmali.so.1", RTLD_NOLOAD | RTLD_LAZY);
  if (!egl_lib) egl_lib = dlopen("libEGL.so.1", RTLD_LAZY);
  if (!egl_lib) return p;

  p.eglGetCurrentDisplay = reinterpret_cast<void* (*)(void)>(
      dlsym(egl_lib, "eglGetCurrentDisplay"));
  p.eglGetProcAddress = reinterpret_cast<void* (*)(const char*)>(
      dlsym(egl_lib, "eglGetProcAddress"));
  if (!p.eglGetCurrentDisplay || !p.eglGetProcAddress) return p;

  p.glGenTextures = reinterpret_cast<decltype(p.glGenTextures)>(
      p.eglGetProcAddress("glGenTextures"));
  p.glDeleteTextures = reinterpret_cast<decltype(p.glDeleteTextures)>(
      p.eglGetProcAddress("glDeleteTextures"));
  p.glBindTexture = reinterpret_cast<decltype(p.glBindTexture)>(
      p.eglGetProcAddress("glBindTexture"));
  p.glTexParameteri = reinterpret_cast<decltype(p.glTexParameteri)>(
      p.eglGetProcAddress("glTexParameteri"));
  p.glTexImage2D = reinterpret_cast<decltype(p.glTexImage2D)>(
      p.eglGetProcAddress("glTexImage2D"));
  p.valid = p.glGenTextures && p.glDeleteTextures && p.glBindTexture &&
            p.glTexParameteri && p.glTexImage2D;

  p.eglCreateImageKHR = reinterpret_cast<decltype(p.eglCreateImageKHR)>(
      p.eglGetProcAddress("eglCreateImageKHR"));
  p.eglDestroyImageKHR = reinterpret_cast<decltype(p.eglDestroyImageKHR)>(
      p.eglGetProcAddress("eglDestroyImageKHR"));
  p.dmabuf_valid = p.valid && p.eglCreateImageKHR && p.eglDestroyImageKHR;
  return p;
}

}  // namespace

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

void FlutterWindow::ReleaseDmabufResources(void* egl_display) {
  const auto& gl = GetEglGlProcs();
  void* dpy =
      egl_display ? egl_display
                  : (gl.eglGetCurrentDisplay ? gl.eglGetCurrentDisplay()
                                             : nullptr);
  for (int i = 0; i < 2; i++) {
    if (dmabuf_egl_images_[i] && dpy && gl.eglDestroyImageKHR) {
      gl.eglDestroyImageKHR(dpy, dmabuf_egl_images_[i]);
      dmabuf_egl_images_[i] = nullptr;
    }
    if (dmabuf_fds_[i] >= 0) {
      close(dmabuf_fds_[i]);
      dmabuf_fds_[i] = -1;
    }
  }
  dmabuf_ready_ = false;
  dmabuf_session_ = 0;
}

void FlutterWindow::PollDmabufSocket(void* egl_display) {
  if (dmabuf_listen_fd_ < 0) return;
  for (;;) {
    int cfd = accept4(dmabuf_listen_fd_, nullptr, nullptr, SOCK_CLOEXEC);
    if (cfd < 0) break;

    mixpad_video_dmabuf_msg_t payload = {};
    struct iovec iov = {&payload, sizeof(payload)};
    char cbuf[CMSG_SPACE(sizeof(int) * 2)] = {};
    struct msghdr msg = {};
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    msg.msg_control = cbuf;
    msg.msg_controllen = sizeof(cbuf);

    ssize_t n = recvmsg(cfd, &msg, 0);
    close(cfd);
    if (n != static_cast<ssize_t>(sizeof(payload))) continue;

    int new_fds[2] = {-1, -1};
    for (struct cmsghdr* cmsg = CMSG_FIRSTHDR(&msg); cmsg != nullptr;
         cmsg = CMSG_NXTHDR(&msg, cmsg)) {
      if (cmsg->cmsg_level == SOL_SOCKET && cmsg->cmsg_type == SCM_RIGHTS &&
          cmsg->cmsg_len >= CMSG_LEN(sizeof(int) * 2)) {
        std::memcpy(new_fds, CMSG_DATA(cmsg), sizeof(int) * 2);
        break;
      }
    }
    if (new_fds[0] < 0 || new_fds[1] < 0) {
      if (new_fds[0] >= 0) close(new_fds[0]);
      if (new_fds[1] >= 0) close(new_fds[1]);
      continue;
    }

    ReleaseDmabufResources(egl_display);
    const auto& gl = GetEglGlProcs();
    if (!gl.dmabuf_valid || !egl_display) {
      close(new_fds[0]);
      close(new_fds[1]);
      continue;
    }

    dmabuf_fds_[0] = new_fds[0];
    dmabuf_fds_[1] = new_fds[1];
    bool ok = true;
    for (int i = 0; i < 2; i++) {
      const int32_t attrs[] = {
          kEglWidth,
          static_cast<int32_t>(payload.width),
          kEglHeight,
          static_cast<int32_t>(payload.height),
          kEglLinuxDmaBufFourccExt,
          kDrmFormatAbgr8888,
          kEglDmaBufPlane0FdExt,
          dmabuf_fds_[i],
          kEglDmaBufPlane0OffsetExt,
          0,
          kEglDmaBufPlane0PitchExt,
          static_cast<int32_t>(payload.pitch),
          kEglNone,
      };
      dmabuf_egl_images_[i] = gl.eglCreateImageKHR(
          egl_display, nullptr, kEglLinuxDmaBufExt, nullptr, attrs);
      if (!dmabuf_egl_images_[i]) {
        ok = false;
        break;
      }
    }

    if (ok) {
      dmabuf_session_ = payload.session;
      dmabuf_ready_ = true;
    } else {
      ReleaseDmabufResources(egl_display);
    }
  }
}

const FlutterDesktopEGLImage* FlutterWindow::OnEGLImageTexture(
    size_t /*width*/, size_t /*height*/, void* egl_display, void* egl_context,
    void* user_data) {
  auto* self = static_cast<FlutterWindow*>(user_data);
  if (!self || !self->video_shm_) {
    return nullptr;
  }

  self->PollDmabufSocket(egl_display);
  uint32_t slot =
      __atomic_load_n(&self->video_shm_->active_slot, __ATOMIC_ACQUIRE) & 1u;
  uint32_t shm_session =
      __atomic_load_n(&self->video_shm_->dmabuf_session, __ATOMIC_ACQUIRE);

  if (self->dmabuf_ready_ && shm_session != 0 &&
      shm_session == self->dmabuf_session_ && self->dmabuf_egl_images_[slot]) {
    self->egl_image_.egl_image = self->dmabuf_egl_images_[slot];
    self->egl_image_.width = MIXPAD_VIDEO_W;
    self->egl_image_.height = MIXPAD_VIDEO_H;
    self->egl_image_.release_callback = nullptr;
    self->egl_image_.release_context = nullptr;
    return &self->egl_image_;
  }

  const auto& gl = GetEglGlProcs();
  if (!gl.dmabuf_valid || !egl_display || !egl_context) {
    return nullptr;
  }
  if (self->fallback_gl_tex_ == 0) {
    gl.glGenTextures(1, &self->fallback_gl_tex_);
    gl.glBindTexture(kGlTexture2D, self->fallback_gl_tex_);
    gl.glTexParameteri(kGlTexture2D, kGlTextureMinFilter, kGlLinear);
    gl.glTexParameteri(kGlTexture2D, kGlTextureMagFilter, kGlLinear);
    gl.glTexParameteri(kGlTexture2D, kGlTextureWrapS, kGlClampToEdge);
    gl.glTexParameteri(kGlTexture2D, kGlTextureWrapT, kGlClampToEdge);
    gl.glTexImage2D(kGlTexture2D, 0, kGlRgba, MIXPAD_VIDEO_W, MIXPAD_VIDEO_H, 0,
                    kGlRgba, kGlUnsignedByte, self->video_shm_->slots[slot]);
    self->fallback_egl_image_ = gl.eglCreateImageKHR(
        egl_display, egl_context, kEglGlTexture2DKhr,
        reinterpret_cast<void*>(static_cast<uintptr_t>(self->fallback_gl_tex_)),
        nullptr);
  } else {
    gl.glBindTexture(kGlTexture2D, self->fallback_gl_tex_);
    gl.glTexImage2D(kGlTexture2D, 0, kGlRgba, MIXPAD_VIDEO_W, MIXPAD_VIDEO_H, 0,
                    kGlRgba, kGlUnsignedByte, self->video_shm_->slots[slot]);
  }
  if (!self->fallback_egl_image_) {
    return nullptr;
  }
  self->egl_image_.egl_image = self->fallback_egl_image_;
  self->egl_image_.width = MIXPAD_VIDEO_W;
  self->egl_image_.height = MIXPAD_VIDEO_H;
  self->egl_image_.release_callback = nullptr;
  self->egl_image_.release_context = nullptr;
  return &self->egl_image_;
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
    dmabuf_listen_fd_ =
        socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    if (dmabuf_listen_fd_ >= 0) {
      unlink(MIXPAD_VIDEO_DMABUF_SOCK);
      struct sockaddr_un addr = {};
      addr.sun_family = AF_UNIX;
      std::snprintf(addr.sun_path, sizeof(addr.sun_path), "%s",
                    MIXPAD_VIDEO_DMABUF_SOCK);
      if (bind(dmabuf_listen_fd_, reinterpret_cast<struct sockaddr*>(&addr),
               sizeof(addr)) == 0 &&
          listen(dmabuf_listen_fd_, 4) == 0) {
        (void)chmod(MIXPAD_VIDEO_DMABUF_SOCK, 0666);
      } else {
        close(dmabuf_listen_fd_);
        dmabuf_listen_fd_ = -1;
      }
    }

    FlutterDesktopTextureInfo info = {};
    info.type = kFlutterDesktopEGLImageTexture;
    info.egl_image_config.callback = &FlutterWindow::OnEGLImageTexture;
    info.egl_image_config.user_data = this;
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
  ReleaseDmabufResources(nullptr);
  if (fallback_egl_image_) {
    const auto& gl = GetEglGlProcs();
    void* dpy = gl.eglGetCurrentDisplay ? gl.eglGetCurrentDisplay() : nullptr;
    if (dpy && gl.eglDestroyImageKHR) {
      gl.eglDestroyImageKHR(dpy, fallback_egl_image_);
    }
    fallback_egl_image_ = nullptr;
  }
  if (fallback_gl_tex_ != 0) {
    const auto& gl = GetEglGlProcs();
    if (gl.glDeleteTextures) {
      gl.glDeleteTextures(1, &fallback_gl_tex_);
    }
    fallback_gl_tex_ = 0;
  }
  if (dmabuf_listen_fd_ >= 0) {
    close(dmabuf_listen_fd_);
    dmabuf_listen_fd_ = -1;
    unlink(MIXPAD_VIDEO_DMABUF_SOCK);
  }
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
