/*
 * video_shm.h - Fixed shared-memory double buffer between the --play-media
 * hardware decoder worker and the Flutter external texture registrar.
 *
 * Allocated once in /tmp/mixpad_video.shm (tmpfs RAM); zero per-frame allocations.
 */

#ifndef MIXPAD_VIDEO_SHM_H
#define MIXPAD_VIDEO_SHM_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define MIXPAD_VIDEO_SHM_PATH    "/tmp/mixpad_video.shm"
#define MIXPAD_VIDEO_DMABUF_SOCK "/tmp/mixpad_video_dmabuf.sock"
#define MIXPAD_VIDEO_MAGIC       0x4D505631u /* "MPV1" */
#define MIXPAD_VIDEO_W           170
#define MIXPAD_VIDEO_H           320
#define MIXPAD_VIDEO_STRIDE      (MIXPAD_VIDEO_W * 4)
#define MIXPAD_VIDEO_SLOT_SZ     (MIXPAD_VIDEO_W * MIXPAD_VIDEO_H * 4)

typedef struct {
    uint32_t session;
    uint32_t width;
    uint32_t height;
    uint32_t pitch;
} mixpad_video_dmabuf_msg_t;

typedef struct {
    uint32_t magic;        /* MIXPAD_VIDEO_MAGIC */
    uint32_t width;        /* MIXPAD_VIDEO_W (170) */
    uint32_t height;       /* MIXPAD_VIDEO_H (320) */
    uint32_t active_slot;  /* 0 or 1 (front buffer read by Flutter GL upload) */
    uint32_t frame_seq;      /* monotonically incremented on each flipped frame */
    uint32_t playing;        /* 1 while video playback is active, 0 when stopped */
    uint32_t zoom_mode;      /* 0 = 1.0x full fit, 1 = zoomed (up to MIXPAD_VIDEO_ZOOM_FACTOR) hardware source-crop zoom */
    int32_t  pan_x_permille; /* horizontal pan in zoom mode: -1000 (left) .. 0 (center) .. +1000 (right) */
    uint32_t frames_presented; /* frames shown since this player started; 0 until the first one (the UI waits on it) */
    uint32_t overlay_bottom_px; /* bottom overlay height in px (0 = none, 72 = 1 btn, 128 = 2 btns) */
    uint32_t dmabuf_session;    /* non-zero when active slots use zero-copy DMA-BUFs */
    uint32_t dmabuf_pitch;      /* byte stride of each DMA-BUF slot */
    uint32_t reserved[4];       /* pad header to 64 bytes */
    uint8_t  slots[2][MIXPAD_VIDEO_SLOT_SZ];
} mixpad_video_shm_t;

int mixpad_media_player_main(int argc, char **argv);

#ifdef __cplusplus
}
#endif

#endif /* MIXPAD_VIDEO_SHM_H */

