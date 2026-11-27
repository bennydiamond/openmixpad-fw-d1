# Camera video on the LCD: what we hit, what we did, and what is next

This document owns the story of live camera video on the MixPad: the problems met while playing a Home
Assistant camera stream in the device's video player, the fixes in place, the limits that remain, and
the options for going further (a newer FFmpeg, and low-latency two-way audio through go2rtc).

How the feature works (the camera card, the snapshot refresh, the `ha_request_stream` frame, the loopback
proxy's behaviour) is described in [`web_api_and_ha_integration.md`](web_api_and_ha_integration.md); read
it for the mechanism. This document is about *why* it is built that way and what it cannot do yet.

**Status (2026-11-22).** Tapping a camera card plays its stream in the device's hardware-decoded video
player. Measured against a Reolink camera through a Home Assistant with `stream: ll_hls: false`, the picture
is about 1 to 2 s behind on the first open and 4 to 5 s behind when the popup is closed and reopened. There
is no audio from the device to the camera.

Things below are marked **measured** (seen on the device or in a test), **from the source** (read in a
repository or a document), or **not verified** (a judgement or an expectation that still has to be tested).

## 1. The constraint underneath everything: FFmpeg 4.1

The video player (`elinux/runner/mixpad_media_player.c`, started as `mixpad_gui --play-media <url>`) is
built on the device's own libraries: **FFmpeg 4.1** (`libavformat` 58.20, 2019) with Rockchip `rkmpp`
decoders (`h264`, `hevc`, `vp8`, `vp9`), the RGA 2D scaler and zero-copy DMA-BUF frames
(`AV_PIX_FMT_DRM_PRIME`) written to `/tmp/mixpad_video.shm`. These libraries are unmodified copies of the
firmware's files kept in [`sysroot/`](../../sysroot/README.md) (LGPL-3.0-or-later; `librga` and
`librockchip_mpp` are Apache-2.0). We do not build FFmpeg; we link what the device already has.

That choice is why the hardware decoding works at all, and also why every problem below exists: a
2019 HLS demuxer meets a 2024 Home Assistant.

## 2. Problems met, and what fixed each

### 2.1 The player showed a picture that was not the camera, then failed to open

**Symptom.** Tapping a camera started the player, but the video was a frozen image of something else, and
a diagnostic run of the player's own open call ended in `Failed to open media input`.

**Cause (measured).** Home Assistant's HLS playlists name their segments `./segment/0.m4s`. FFmpeg 4.1's
HLS demuxer joins that onto the playlist address without cleaning it and requests
`/api/hls/<token>/./segment/0.m4s`, literally. Home Assistant answers 404. The playlist loads, then
every segment fails. Home Assistant also **gzips its playlists whatever the client asks for**, and the
player's HTTP layer does not decompress them.

Turning Low-Latency HLS off did not change this; it is not a Home Assistant setting.

**Fix.** `mixpad_webd` runs a small HLS proxy on its loopback listener (`GET /api/hls/...`,
`internal/webd/hls_proxy.go`). The player is pointed at it. The proxy:

- fetches from the Home Assistant host only, after cleaning the path, GET and HEAD only, loopback clients
  only (other clients get 403) and 503 until Home Assistant has said hello;
- decompresses playlists (Go's HTTP client does it) and removes the leading `./` from the segment names;
- streams the init section and the segments through unchanged.

**Why a proxy and not a patch.** The alternatives were a newer FFmpeg (section 4, a large job) or a patch
to the firmware's FFmpeg (we do not have its source tree). The proxy is about 200 lines in a daemon
we already own, and `mixpad_webd` is the one component that already knows the Home Assistant address and
is already limited to that host, so the player never needs an address, a token or network permissions of its
own. It adds no measurable delay (**measured**: playlists are small and buffered, segments are streamed
without buffering).

### 2.2 The picture was 15 to 18 s behind the camera

**Cause (from the source, confirmed by the result).** FFmpeg's HLS demuxer starts a live stream three
segments back (`live_start_index` defaults to -3). Home Assistant's default Low-Latency HLS uses 6 s
segments: 3 x 6 s is the 15 to 18 s seen. The camera's own web page and Home Assistant were in step, so the
delay was between Home Assistant and the device.

**Fix.** The player opens HLS with `live_start_index=-1` (start at the newest segment). Other formats
ignore the option. Delay: about **7 s** (**measured**).

### 2.3 7 s was still too long

**Cause.** One 6 s segment plus the player's start-up.

**Fix.** `stream:` / `ll_hls: false` in Home Assistant's `configuration.yaml`. Home Assistant then cuts
**2 s segments**. First open: about **1 to 2 s** behind (**measured**). Recommend this setting to anyone who
wants to watch a camera on the LCD. It is global to Home Assistant's stream component, so it changes the
segments every viewer gets.

### 2.4 Smaller things worth remembering

- The snapshot refresher got stuck after a video: the player's status JSON omits `video_active` when it is
  false (`omitempty`), so a missing key has to mean false. Fixed in `camera_refresh.go` with a test.
- Home Assistant is asked for a stream only when a card is tapped, never for every camera, because each
  running stream costs the Home Assistant host.
- Card snapshots stop while the video overlay is up, on purpose (the screen belongs to the player).
- The device's log is a small RAM ring flooded by `GET /api/...` lines from webd. The player's lines
  (syslog tag `mixpad_media_player`) scroll away in seconds; read them right after a test.

## 3. Known limitations

| Limitation | Why | Status |
| :--- | :--- | :--- |
| 1 to 2 s delay on the first open, **4 to 5 s on a reopen** | HLS can only join at a segment boundary. A reopened stream is already running, so the newest segment started up to one segment ago, and Home Assistant cuts segments at the camera's keyframes, so the segment can be longer than 2 s if the camera's keyframe interval is long. The player's start-up adds to it. | Not measured: reading the playlist's `#EXTINF` durations would confirm it. Fixed properly by the go2rtc path (section 5) |
| HLS cannot go much below ~1 s | It is segment based by design | Needs another transport |
| Needs `ll_hls: false` for a usable delay | Home Assistant's default is 6 s segments and the setting is global | Documented |
| No audio from the device to the camera | The player only decodes; the device's microphone capture path is planned, not built; FFmpeg 4.1 has no RTSP back-channel | Section 5 |
| HA's built-in go2rtc is not reachable from the device | Its RTSP port listens on `127.0.0.1:18554` only (**measured** on the dev instance) | Section 5 |
| One video at a time | One player process and one shared-memory frame buffer | By design |
| A stream costs the Home Assistant host | Home Assistant transcodes or remuxes per active viewer | Asked only on tap |

## 4. Evaluating a newer FFmpeg on the device

Two forks carry Rockchip hardware decoding for a modern FFmpeg:

- [`nyanmisaka/ffmpeg-rockchip`](https://github.com/nyanmisaka/ffmpeg-rockchip) (the origin of the `rkmpp`
  and `rkrga` patches);
- [`jellyfin/jellyfin-ffmpeg`](https://github.com/jellyfin/jellyfin-ffmpeg), a patch series on top of
  upstream FFmpeg (its tree has `libavcodec/rkmppdec.c` and `rkmppenc.c`). Its 8.1.3-2 release publishes
  portable arm64 builds.

**What it would buy.** The `./` segment bug is fixed in current FFmpeg, so the proxy would no longer have to
rewrite playlists (gzip would still need handling). Newer demuxers and decoders. It would **not** fix the
delay in section 3 (that is segment length and keyframe spacing, not the demuxer), and it is **not needed**
for two-way audio (section 5): the return audio does not go through FFmpeg's player.

**What it would take.** Not verified as a whole; this is an estimate of the work, and the order is the order of
risk:

1. **The Rockchip user-space libraries.** The forks are written against newer `librockchip_mpp` and `librga`
   (the Jellyfin builder compiles its own copies from `nyanmisaka/rk-mirrors`, branches `jellyfin-mpp-next`
   and `jellyfin-rga-next`) than the firmware's. They also have to work with the **kernel 4.4** Rockchip
   drivers on the device (VPU/MPP service and the RGA driver). This is the biggest unknown and can only be
   answered by trying it on the device.
2. **Building in our container.** Shared (not static) LGPL libraries for aarch64, with Ubuntu 20.04's GCC 9
   against `sysroot/` (glibc 2.29), so the result needs nothing newer from the device. FFmpeg 7 and 8 may ask for
   a newer compiler than GCC 9 (**not verified**). The "do not modernise the image" rule applies: if it
   needs a newer compiler, that is a decision to make, not a default.
3. **No network at build time.** The sources and the built libraries would have to be vendored like
   `sysroot/` (with a refresh script and the license rows in `sysroot/README.md`), not fetched by the build.
4. **Porting the player.** `mixpad_media_player.c` is written for `libavformat` 58. Moving to 62 means
   the removed or reworked APIs (the channel-layout API, stream codec fields, the hardware-device
   handling around `DRM_PRIME` frames and the `rkmpp` decoders). The player is about one file, but its
   timing code (audio master clock, PTS sync, frame dropping) has to be re-verified on the device.
5. **Shipping.** The libraries would go into `/userdata/flutter_gui/bundle/lib`, which is already on
   `LD_LIBRARY_PATH` for the UI (`services/user_services.sh`); the update package and the recovery rules
   must cover them.
6. **Testing.** HLS, RTSP, HTTP, audio only, HEVC, long runs, memory, thermal, on the device.

My estimate is several days of work, dominated by items 1 and 4, with a real chance that item 1 blocks it.
For the benefit above, it is not worth it now. Revisit it if a feature needs something only a newer
FFmpeg has.

### Why the Jellyfin *portable* build does not suit us

`jellyfin-ffmpeg_8.1.3-2_portable_linuxarm64-gpl.tar.xz` does include Rockchip support (**from the
source**: its builder compiles `rkmpp` and `rkrga` statically into the arm64 target and configures
`--enable-rkmpp`). It still does not fit:

1. **It is a program, not libraries.** The release holds static `ffmpeg` and `ffprobe` executables. Our
   player links `libavformat`, `libavcodec` and the rest into `mixpad_gui` and passes the decoder's DMA-BUF
   frames to RGA and into shared memory without copying. A separate `ffmpeg` process cannot take part in
   that. Jellyfin's builder has a `gpl-shared` variant that produces the libraries, but it is not a release
   asset: we would have to run their Docker build ourselves, which pulls sources from the network.
2. **Its kernel baseline is 4.18.** The builder's README states glibc >= 2.28 and Linux >= 4.18, and the
   toolchain is built against 4.18.20 headers. The device runs **kernel 4.4**. A static glibc binary built
   for a newer kernel often refuses to start ("kernel too old") or calls a missing syscall. Not tested: it
   would mean copying the 54 MB archive to the device and running `ffmpeg -version`.
3. **The license.** The `gpl` variant includes dependencies that need the full GPL. Linking GPL libraries
   into `mixpad_gui` would put the player under the GPL, against this project's
   [PolyForm Noncommercial](../../LICENSE.md) terms for its own code and the LGPL the current libraries
   are used under. A newer FFmpeg for us would have to be built as LGPL (no `--enable-gpl`) by ourselves.
4. **Two copies of the Rockchip libraries.** The static build carries its own MPP and RGA; our player also
   calls `librga` directly (`c_RkRgaBlit`). That works, but nothing in it is shared or tested with our
   path.
5. **It does not address the delay or the audio.** See above.

## 5. The way forward: low-latency video and two-way audio through go2rtc

**Goal.** A camera card that opens in well under a second and, when the camera supports it, lets the person
talk back through the device. HLS cannot do this: it is segment based, and it carries no return channel.

**Why go2rtc.** [go2rtc](https://github.com/AlexxIT/go2rtc) takes a camera's stream once and republishes it
in several formats with low latency, and it can send audio back to cameras that accept it. Home Assistant
(recent versions with `default_config`) runs its own copy. Both facts are from its documentation and
Home Assistant's behaviour; the exact formats and the camera support below have to be **checked against the
version in use and the Reolink model** before building anything.

Plan, in order. Each step is useful alone and can be measured before the next.

### Step 0: the camera and a standalone go2rtc, no code

- On the camera, give the **sub-stream a keyframe interval of one frame rate (a keyframe every second)**, a
  small H.264 picture (about 640x360) and an audio track. This alone shortens HLS segments (section 3,
  reopen delay).
- Run a standalone go2rtc on the Home Assistant host (or the same network) that the device can reach. Home
  Assistant's built-in one listens on loopback for RTSP, and we should not ask a person to reconfigure Home
  Assistant's internals.
- Test from a PC: delay with `ffplay` over RTSP/TCP, and whether the camera model accepts a return audio
  stream through go2rtc (the test page in go2rtc's web interface has a microphone button).

Exit: a measured delay figure and a yes or no on two-way audio for the camera.

### Step 1: play go2rtc's stream in the existing player

- The player is FFmpeg 4.1, which reads RTSP and HTTP MPEG-TS/FLV well and has no segment or `./` problem on
  them. Point it at go2rtc's output instead of HLS.
- Keep the same shape as today: the screen asks, `mixpad_webd` answers with a URL and plays it. The change is
  *which* URL: a go2rtc stream name from the integration (new field in the camera's forwarded entity or in the
  `ha.stream` answer) and a go2rtc address in `mixpad_webd`'s options.
- **Credentials.** A camera RTSP address with a user and password must not end up on the player's command
  line, which any process can read. Serve it through a loopback relay in `mixpad_webd` (the HLS proxy is the
  model), or use an address without credentials that go2rtc itself protects.
- Keep HLS as the fallback when no go2rtc is configured.

Exit: first open and reopen both measured, and compared with 1 to 2 s and 4 to 5 s.

### Step 2: microphone capture on the device

- Not built. The device's microphones are on the codec's PDM inputs ([`docs/hardware/`](../hardware/));
  the capture path through ALSA has to be proven first.
- A small capture process (or a mode of an existing daemon) that produces 8 or 16 kHz mono audio frames.
- **Echo.** The speaker and the microphone are in the same box. Start **push-to-talk** (a hold-to-talk
  button in the popup; the player's audio is muted or ducked while held). Echo cancellation is a later
  decision, not a first requirement.

Exit: audio captured on the device, level and noise judged by ear.

### Step 3: return audio to go2rtc

- Encode in what the camera's back-channel wants (usually G.711 PCMU or PCMA; go2rtc converts if it has an
  FFmpeg to do so, which has to be confirmed).
- How the device hands audio to go2rtc is the main open design question. Candidates, to be settled with a
  short test: WebRTC from `mixpad_webd` (needs a Go WebRTC library and its dependencies), an RTSP publish to
  go2rtc, or an HTTP/WebSocket endpoint go2rtc offers. Pick the one go2rtc documents as supported for
  sending audio *to* a camera, and that adds the fewest dependencies to a device with a small flash.
- The control path stays the existing one: touch -> `mixpad_uid` -> D-Bus signal -> `mixpad_webd`, the same
  way `camera_stream` travels. `mixpad_uid` stays free of any network protocol.

Exit: a person speaks at the LCD and is heard at the camera, with the one-way delay measured.

### Step 4: polish and future actionable camera widget

- Echo cancellation or voice-activated talk, a visible "talking" state in the popup, behaviour when the stream drops, and the update and recovery rules for anything newly installed.
- **Dedicated actionable camera widget (future improvement):** For now, `camera` is treated as a non-actionable domain in the Home Assistant integration allowlist (live HLS viewing works from the read-only allowlist; see [`ha_entity_control_design.md`](ha_entity_control_design.md) §2 & §4). Once cameras receive specialized handling for two-way audio, consider a dedicated actionable camera widget that also exposes camera-specific controls such as toggleable motion detection (`camera.enable_motion_detection` / `disable_motion_detection`) and camera power (`turn_on` / `turn_off`).

### Risks and open questions

| Risk or question | Why it matters |
| :--- | :--- |
| Camera model does not accept return audio | Ends the two-way part; one-way low-latency video still stands (steps 0 and 1) |
| WebRTC dependencies on a small device | Flash and RAM; the reason to compare options in step 3 |
| Microphone capture quality and gain | Not yet tried on this hardware |
| Echo between the speaker and the microphone | Push-to-talk first |
| Who runs go2rtc, and its address | A new setting, and a new thing for a person to install |
| Privacy | A microphone on a wall device that streams to a network service should be opt-in, explicit and visible (a clear on-screen state while it is open) |

## 6. Summary of what to do next

1. Nothing blocks the current feature: it works, with `ll_hls: false` recommended.
2. Do step 0 of section 5 next (camera keyframe interval, standalone go2rtc, a PC test). It costs no code
   and answers whether the rest is worth building.
3. Leave a newer FFmpeg alone unless a feature needs it; if it ever does, start with item 1 of section 4
   (the Rockchip libraries on kernel 4.4) because it decides whether the rest matters.
