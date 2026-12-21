/*
 * mixpad_media_player.c - Hardware-Accelerated A/V Media Engine for MixPad D1
 *
 * Invoked via `/userdata/flutter_gui/mixpad_gui --play-media [--audio-only] <url>`
 * by mixpad_uid.
 *
 * Architecture:
 * - Zero-copy Rockchip VPU hardware decoding (h264_rkmpp, hevc_rkmpp, vp8_rkmpp, vp9_rkmpp)
 *   using AV_PIX_FMT_DRM_PRIME (DMA-BUF fd directly from MPP).
 * - Rockchip 2D RGA hardware downscaling & NV12 -> RGBA8888 conversion (c_RkRgaBlit)
 *   directly into the back slot of /tmp/mixpad_video.shm (zero CPU reads of 1080p+ frames).
 * - 3-thread pipeline (Demux -> Audio ALSA Master Clock & Video RGA + PTS Sync) with
 *   fixed pre-allocated packet ring queues (zero steady-state malloc/free) and pre-scale
 *   frame dropping so audio never underruns and A/V stays locked.
 */

#include "video_shm.h"

#ifdef MIXPAD_HAVE_RK_MEDIA

#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <fcntl.h>
#include <signal.h>
#include <pthread.h>
#include <math.h>
#include <time.h>
#include <errno.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <libdrm/drm.h>
#include <syslog.h>

#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <libswscale/swscale.h>
#include <libswresample/swresample.h>
#include <libavutil/time.h>
#include <libavutil/opt.h>
#include <libavutil/channel_layout.h>
#include <libavutil/pixdesc.h>
#include <alsa/asoundlib.h>

/* Rockchip RGA C API (from librga.so.2, verified against libavcodec.so rkmppdec) */
extern int c_RkRgaInit(void);
extern int c_RkRgaBlit(void *src, void *dst, void *lut);

#define RK_FORMAT_RGBA_8888    0x0000
#define RK_FORMAT_YCbCr_420_SP 0x0a00 /* NV12 */
#define RK_PIX_FMT_DRM_PRIME   181    /* AV_PIX_FMT_DRM_PRIME in FFmpeg 4.1 */
#define MIXPAD_VIDEO_ZOOM_FACTOR 2.0f /* Max hardware source-crop zoom (capped to screen height) */

typedef struct {
    int xoffset;   /* +32 */
    int yoffset;   /* +36 */
    int width;     /* +40 */
    int height;    /* +44 */
    int wstride;   /* +48 */
    int hstride;   /* +52 */
    int format;    /* +56 */
    int size;      /* +60 */
} rga_rect_t;

typedef struct {
    int fd;               /* +0  */
    void *virAddr;        /* +8  */
    void *phyAddr;        /* +16 */
    unsigned int hnd;     /* +24 */
    int color;            /* +28 */
    rga_rect_t rect;      /* +32 .. +63 */
    unsigned int blend;   /* +64 */
    int bufferSize;       /* +68 */
    int rotation;         /* +72 */
    int color_space_mode; /* +76 */
    int scale_mode;       /* +80 */
    int mmuFlag;          /* +84 */
    uint8_t _pad[600];    /* pad to >= 680 bytes (0x2a8) */
} rga_info_t;

/* Fixed pre-allocated packet ring buffer (zero steady-state malloc) */
#define MAX_QUEUE_CAP 256

typedef struct {
    AVPacket *slots[MAX_QUEUE_CAP];
    int cap;
    int head;
    int tail;
    int count;
    int eof;
    pthread_mutex_t mu;
    pthread_cond_t cond;
} pkt_queue_t;

static volatile int g_stop_requested = 0;
static volatile int g_paused = 0;
static mixpad_video_shm_t *g_shm = NULL;
static int      g_dmabuf_drm_fd = -1;
static uint32_t g_dmabuf_handles[2] = {0, 0};
static int      g_dmabuf_fds[2] = {-1, -1};
static uint8_t *g_dmabuf_maps[2] = {NULL, NULL};
static uint32_t g_dmabuf_pitch = 0;
static uint64_t g_dmabuf_size = 0;
static int      g_dmabuf_ok = 0;

/* Master audio clock (stream PTS in microseconds) updated by audio_thread */
static int64_t g_audio_pts_us   = 0;
static int64_t g_audio_mono_us  = 0;
static int     g_audio_clock_ok = 0;
static int64_t g_first_v_pts_us = 0;
static int     g_first_v_pts_ok = 0;

static void sig_handler(int sig) {
    if (sig == SIGUSR1) {
        g_paused = 1;
        return;
    }
    if (sig == SIGUSR2) {
        __atomic_store_n(&g_audio_mono_us, ((int64_t)time(NULL) * 0), __ATOMIC_RELEASE);
        g_paused = 0;
        return;
    }
    g_stop_requested = 1;
}

static int64_t get_monotonic_us(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ((int64_t)ts.tv_sec * 1000000LL) + ((int64_t)ts.tv_nsec / 1000LL);
}

static int av_interrupt_cb(void *ctx) {
    (void)ctx;
    return g_stop_requested ? 1 : 0;
}

static int pkt_queue_init(pkt_queue_t *q, int cap) {
    memset(q, 0, sizeof(*q));
    if (cap > MAX_QUEUE_CAP) cap = MAX_QUEUE_CAP;
    q->cap = cap;
    pthread_mutex_init(&q->mu, NULL);
    pthread_cond_init(&q->cond, NULL);
    for (int i = 0; i < cap; i++) {
        q->slots[i] = av_packet_alloc();
        if (!q->slots[i]) return -1;
    }
    return 0;
}

static void pkt_queue_destroy(pkt_queue_t *q) {
    for (int i = 0; i < q->cap; i++) {
        if (q->slots[i]) {
            av_packet_unref(q->slots[i]);
            av_packet_free(&q->slots[i]);
        }
    }
    pthread_mutex_destroy(&q->mu);
    pthread_cond_destroy(&q->cond);
}

static void pkt_queue_set_eof(pkt_queue_t *q) {
    pthread_mutex_lock(&q->mu);
    q->eof = 1;
    pthread_cond_broadcast(&q->cond);
    pthread_mutex_unlock(&q->mu);
}

static void pkt_queue_wake(pkt_queue_t *q) {
    pthread_mutex_lock(&q->mu);
    pthread_cond_broadcast(&q->cond);
    pthread_mutex_unlock(&q->mu);
}

static int pkt_queue_push(pkt_queue_t *q, AVPacket *pkt, int drop_oldest_on_full) {
    pthread_mutex_lock(&q->mu);
    while (q->count >= q->cap && !g_stop_requested) {
        if (drop_oldest_on_full) {
            av_packet_unref(q->slots[q->head]);
            q->head = (q->head + 1) % q->cap;
            q->count--;
            break;
        }
        pthread_cond_wait(&q->cond, &q->mu);
    }
    if (g_stop_requested) {
        pthread_mutex_unlock(&q->mu);
        av_packet_unref(pkt);
        return -1;
    }
    av_packet_move_ref(q->slots[q->tail], pkt);
    q->tail = (q->tail + 1) % q->cap;
    q->count++;
    pthread_cond_signal(&q->cond);
    pthread_mutex_unlock(&q->mu);
    return 0;
}

static int pkt_queue_pop(pkt_queue_t *q, AVPacket *out) {
    pthread_mutex_lock(&q->mu);
    while (q->count == 0 && !q->eof && !g_stop_requested) {
        pthread_cond_wait(&q->cond, &q->mu);
    }
    if (g_stop_requested || (q->count == 0 && q->eof)) {
        pthread_mutex_unlock(&q->mu);
        return -1;
    }
    av_packet_move_ref(out, q->slots[q->head]);
    q->head = (q->head + 1) % q->cap;
    q->count--;
    pthread_cond_signal(&q->cond);
    pthread_mutex_unlock(&q->mu);
    return 0;
}

typedef struct {
    AVStream *stream;
    AVCodecContext *ctx;
    snd_pcm_t *pcm;
    pkt_queue_t *q;
} audio_worker_t;

static void *audio_thread_main(void *arg) {
    audio_worker_t *w = (audio_worker_t *)arg;
    AVPacket *pkt = av_packet_alloc();
    AVFrame *aframe = av_frame_alloc();
    SwrContext *swr = NULL;
    const int alsa_rate = 48000;
    const int alsa_channels = 2;
    int16_t *audio_out_buf = (int16_t *)malloc(16384 * alsa_channels * sizeof(int16_t));
    double tb = av_q2d(w->stream->time_base);

    while (!g_stop_requested && pkt_queue_pop(w->q, pkt) == 0) {
        while (g_paused && !g_stop_requested) {
            usleep(15000);
            __atomic_store_n(&g_audio_mono_us, get_monotonic_us(), __ATOMIC_RELEASE);
        }
        if (avcodec_send_packet(w->ctx, pkt) == 0) {
            while (!g_stop_requested && avcodec_receive_frame(w->ctx, aframe) == 0) {
                if (!swr) {
                    uint64_t in_ch_layout = aframe->channel_layout ? aframe->channel_layout :
                                            (uint64_t)av_get_default_channel_layout(w->ctx->channels);
                    swr = swr_alloc_set_opts(NULL,
                                             AV_CH_LAYOUT_STEREO, AV_SAMPLE_FMT_S16, alsa_rate,
                                             (int64_t)in_ch_layout, (enum AVSampleFormat)aframe->format,
                                             w->ctx->sample_rate, 0, NULL);
                    if (swr) swr_init(swr);
                }
                if (!swr || !audio_out_buf) continue;

                int max_out = (int)av_rescale_rnd(swr_get_delay(swr, w->ctx->sample_rate) +
                                                  aframe->nb_samples, alsa_rate, w->ctx->sample_rate, AV_ROUND_UP);
                if (max_out > 16000) max_out = 16000;

                uint8_t *out_planes[1] = { (uint8_t *)audio_out_buf };
                int converted = swr_convert(swr, out_planes, max_out,
                                            (const uint8_t **)aframe->data, aframe->nb_samples);

                int64_t ts = (aframe->best_effort_timestamp != AV_NOPTS_VALUE)
                             ? aframe->best_effort_timestamp : aframe->pts;
                int64_t pts_start_us = (ts != AV_NOPTS_VALUE) ? (int64_t)((double)ts * tb * 1e6) : 0;
                int64_t frame_dur_us = (converted > 0)
                                       ? (((int64_t)converted * 1000000LL) / alsa_rate) : 0;

                /* Fast-skip leading audio frames that precede the first video keyframe by > 80 ms */
                if (ts != AV_NOPTS_VALUE && __atomic_load_n(&g_first_v_pts_ok, __ATOMIC_ACQUIRE)) {
                    int64_t first_v = __atomic_load_n(&g_first_v_pts_us, __ATOMIC_ACQUIRE);
                    int64_t a_end = pts_start_us + frame_dur_us;
                    if (a_end + 80000 < first_v && (first_v - a_end) < 10000000LL) {
                        __atomic_store_n(&g_audio_pts_us, a_end, __ATOMIC_RELEASE);
                        __atomic_store_n(&g_audio_mono_us, get_monotonic_us(), __ATOMIC_RELEASE);
                        __atomic_store_n(&g_audio_clock_ok, 1, __ATOMIC_RELEASE);
                        continue;
                    }
                }

                if (converted > 0) {
                    snd_pcm_sframes_t written = snd_pcm_writei(w->pcm, audio_out_buf, (snd_pcm_uframes_t)converted);
                    if (written < 0) {
                        snd_pcm_recover(w->pcm, (int)written, 1);
                    }
                }

                if (ts != AV_NOPTS_VALUE) {
                    snd_pcm_sframes_t delay_frames = 0;
                    int64_t delay_us = 0;
                    if (snd_pcm_delay(w->pcm, &delay_frames) == 0 && delay_frames > 0) {
                        delay_us = ((int64_t)delay_frames * 1000000LL) / alsa_rate;
                    }
                    int64_t audible_pts_us = pts_start_us + frame_dur_us - delay_us;
                    __atomic_store_n(&g_audio_pts_us, audible_pts_us, __ATOMIC_RELEASE);
                    __atomic_store_n(&g_audio_mono_us, get_monotonic_us(), __ATOMIC_RELEASE);
                    __atomic_store_n(&g_audio_clock_ok, 1, __ATOMIC_RELEASE);
                }
            }
        }
        av_packet_unref(pkt);
    }

    if (audio_out_buf) free(audio_out_buf);
    if (swr) swr_free(&swr);
    if (aframe) av_frame_free(&aframe);
    if (pkt) av_packet_free(&pkt);
    return NULL;
}

typedef struct {
    AVStream *stream;
    AVCodecContext *ctx;
    pkt_queue_t *q;
    int rga_ok;
} video_worker_t;

static int64_t get_master_pts_us(int64_t first_v_pts_us, int64_t v_start_mono_us) {
    if (__atomic_load_n(&g_audio_clock_ok, __ATOMIC_ACQUIRE)) {
        int64_t a_pts = __atomic_load_n(&g_audio_pts_us, __ATOMIC_ACQUIRE);
        int64_t a_mono = __atomic_load_n(&g_audio_mono_us, __ATOMIC_ACQUIRE);
        int64_t elapsed = g_paused ? 0 : (get_monotonic_us() - a_mono);
        if (elapsed < 0) elapsed = 0;
        return a_pts + elapsed;
    }
    return first_v_pts_us + (get_monotonic_us() - v_start_mono_us);
}

static int rga_scale_drm_prime_to_rgba(const AVFrame *frame,
                                       int dst_fd, uint8_t *dst_slot, int dst_wstride,
                                       int src_x, int src_y, int src_crop_w, int src_crop_h,
                                       int dst_x, int dst_y, int dst_w, int dst_h) {
    const uint8_t *desc = frame->data[0];
    if (!desc) return -1;

    /* AVDRMFrameDescriptor offsets verified from libavcodec.so 0x569e50..0x569ed8 */
    int dma_fd = *(const int *)(desc + 8);
    int64_t hor_stride64 = *(const int64_t *)(desc + 168);
    int64_t uv_offset64  = *(const int64_t *)(desc + 184);
    if (dma_fd < 0 || hor_stride64 <= 0) return -1;

    int hor_stride = (int)hor_stride64;
    int ver_stride = (uv_offset64 > 0) ? (int)(uv_offset64 / hor_stride64) : ((frame->height + 15) & ~15);
    if (src_crop_w <= 0 || src_crop_h <= 0) return -1;

    rga_info_t src;
    rga_info_t dst;
    memset(&src, 0, sizeof(src));
    memset(&dst, 0, sizeof(dst));

    src.fd = dma_fd;
    src.mmuFlag = 1;
    src.rect.xoffset = src_x;
    src.rect.yoffset = src_y;
    src.rect.width = src_crop_w;
    src.rect.height = src_crop_h;
    src.rect.wstride = hor_stride;
    src.rect.hstride = ver_stride;
    src.rect.format = RK_FORMAT_YCbCr_420_SP;

    if (dst_fd >= 0) {
        dst.fd = dst_fd;
        dst.virAddr = NULL;
    } else {
        dst.fd = -1;
        dst.virAddr = dst_slot;
    }
    dst.mmuFlag = 1;
    dst.rect.xoffset = dst_x;
    dst.rect.yoffset = dst_y;
    dst.rect.width = dst_w;
    dst.rect.height = dst_h;
    dst.rect.wstride = dst_wstride;
    dst.rect.hstride = MIXPAD_VIDEO_H;
    dst.rect.format = RK_FORMAT_RGBA_8888;

    return c_RkRgaBlit(&src, &dst, NULL);
}

static void *video_thread_main(void *arg) {
    video_worker_t *w = (video_worker_t *)arg;
    AVPacket *pkt = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    struct SwsContext *sws_ctx = NULL;
    double tb = av_q2d(w->stream->time_base);

    int last_src_w = 0, last_src_h = 0, last_src_fmt = -1;
    uint32_t last_zoom_mode = 0xFFFFFFFFu;
    uint32_t last_overlay_h = 0xFFFFFFFFu;
    int src_x = 0, src_y = 0, src_crop_w = 0, src_crop_h = 0;
    int dst_x = 0, dst_y = 0, dst_w = MIXPAD_VIDEO_W, dst_h = MIXPAD_VIDEO_H;
    int clear_back_slots = 2;
    int64_t first_v_pts_us = AV_NOPTS_VALUE;
    int64_t v_start_mono_us = 0;
    int64_t av_offset_us = 0;
    int frames_presented = 0;
    int dropped_in_row = 0;

    if (g_shm) {
        memset(g_shm->slots[0], 0, MIXPAD_VIDEO_SLOT_SZ);
        memset(g_shm->slots[1], 0, MIXPAD_VIDEO_SLOT_SZ);
        /* Zoom and pan are not reset here: the UI owns them and may have set them while the stream was still opening
         * (init_video_shm resets them when the process starts). */
        __atomic_store_n(&g_shm->playing, 1, __ATOMIC_RELEASE);
    }

    while (!g_stop_requested && pkt_queue_pop(w->q, pkt) == 0) {
        while (g_paused && !g_stop_requested) {
            usleep(15000);
            __atomic_store_n(&g_audio_mono_us, get_monotonic_us(), __ATOMIC_RELEASE);
        }

        int pkt_pending = 1;
        while (!g_stop_requested && pkt_pending) {
            int send_rc = avcodec_send_packet(w->ctx, pkt);
            if (send_rc == 0 || send_rc != AVERROR(EAGAIN)) {
                pkt_pending = 0;
            }
            while (!g_stop_requested && avcodec_receive_frame(w->ctx, frame) == 0) {
                int64_t ts = (frame->best_effort_timestamp != AV_NOPTS_VALUE)
                             ? frame->best_effort_timestamp : frame->pts;
                int64_t v_pts_us = 0;
                if (ts != AV_NOPTS_VALUE) {
                    v_pts_us = (int64_t)((double)ts * tb * 1e6);
                    if (first_v_pts_us == AV_NOPTS_VALUE) {
                        first_v_pts_us = v_pts_us;
                        v_start_mono_us = get_monotonic_us();
                        __atomic_store_n(&g_first_v_pts_us, v_pts_us, __ATOMIC_RELEASE);
                        __atomic_store_n(&g_first_v_pts_ok, 1, __ATOMIC_RELEASE);
                    }
                } else {
                    if (first_v_pts_us == AV_NOPTS_VALUE) {
                        first_v_pts_us = 0;
                        v_start_mono_us = get_monotonic_us();
                    }
                    v_pts_us = first_v_pts_us + (get_monotonic_us() - v_start_mono_us);
                }

                int64_t master_pts_us = get_master_pts_us(first_v_pts_us, v_start_mono_us);
                int64_t diff_us = (v_pts_us + av_offset_us) - master_pts_us;

                /* Re-anchor only on true stream epoch discontinuity (#EXT-X-DISCONTINUITY > 10 s) */
                if (llabs(diff_us) > 10000000LL) {
                    av_offset_us = master_pts_us - v_pts_us;
                    diff_us = 0;
                }

                /* Pre-scale frame drop if video lags master audio clock (> 250 ms fast catch-up, > 60 ms mild) */
                int max_drops = (diff_us < -250000) ? 60 : 2;
                if (frames_presented > 0 && diff_us < -60000 && dropped_in_row < max_drops) {
                    dropped_in_row++;
                    av_frame_unref(frame);
                    continue;
                }
                dropped_in_row = 0;

                uint32_t cur_zoom = g_shm ? __atomic_load_n(&g_shm->zoom_mode, __ATOMIC_ACQUIRE) : 0u;
                uint32_t cur_overlay_h = g_shm ? __atomic_load_n(&g_shm->overlay_bottom_px, __ATOMIC_ACQUIRE) : 0u;
                if (cur_overlay_h > 200u) cur_overlay_h = 200u;
                int32_t cur_pan_x = (g_shm && cur_zoom != 0u)
                                    ? __atomic_load_n(&g_shm->pan_x_permille, __ATOMIC_ACQUIRE) : 0;
                if (cur_pan_x < -1000) cur_pan_x = -1000;
                if (cur_pan_x > 1000) cur_pan_x = 1000;

                if (frame->width != last_src_w || frame->height != last_src_h ||
                    cur_zoom != last_zoom_mode || cur_overlay_h != last_overlay_h) {
                    last_src_w = frame->width;
                    last_src_h = frame->height;
                    last_zoom_mode = cur_zoom;
                    last_overlay_h = cur_overlay_h;

                    /* Reserve top 44 px (y = 0..43) so the top-left zoom and top-right close buttons
                     * are never overlaid on top of the active video viewport, and cap zoom up to
                     * MIXPAD_VIDEO_ZOOM_FACTOR. When bottom overlay buttons are active, shift the
                     * viewport up into the free space above overlay_top (320 - cur_overlay_h); if
                     * zoomed height exceeds overlay_top, crop top vs bottom-under-overlay in a 1:2 ratio. */
                    const int top_safe_y = 44;
                    const int max_video_h = (MIXPAD_VIDEO_H - top_safe_y) & ~1; /* 276 px */
                    const int overlay_top = MIXPAD_VIDEO_H - (int)cur_overlay_h;

                    float scale_w = (float)MIXPAD_VIDEO_W / (float)last_src_w;
                    float scale_h = (float)max_video_h / (float)last_src_h;
                    float base_scale = (scale_w < scale_h) ? scale_w : scale_h;
                    float zoom_factor = (cur_zoom != 0u) ? MIXPAD_VIDEO_ZOOM_FACTOR : 1.0f;
                    float scale = base_scale * zoom_factor;
                    if (scale > scale_h) {
                        scale = scale_h;
                    }

                    float virt_w = (float)last_src_w * scale;
                    float virt_h = (float)last_src_h * scale;
                    dst_w = ((int)(virt_w > (float)MIXPAD_VIDEO_W ? (float)MIXPAD_VIDEO_W : virt_w)) & ~1;
                    dst_h = ((int)(virt_h > (float)MIXPAD_VIDEO_H ? (float)MIXPAD_VIDEO_H : virt_h)) & ~1;
                    if (dst_w < 2) dst_w = 2;
                    if (dst_h < 2) dst_h = 2;
                    dst_x = ((MIXPAD_VIDEO_W - dst_w) / 2) & ~1;

                    int even_src_w = last_src_w & ~1;
                    int even_src_h = last_src_h & ~1;
                    src_crop_w = ((int)roundf((float)dst_w / scale)) & ~1;
                    if (src_crop_w > even_src_w) src_crop_w = even_src_w;
                    if (src_crop_w < 2) src_crop_w = 2;
                    src_crop_h = even_src_h;
                    src_y = 0;

                    if (cur_overlay_h == 0u) {
                        if (dst_h > max_video_h) dst_h = max_video_h;
                        dst_y = ((MIXPAD_VIDEO_H - dst_h) / 2) & ~1;
                        if (dst_y < top_safe_y) {
                            dst_y = (top_safe_y + ((max_video_h - dst_h) / 2)) & ~1;
                        }
                        if (dst_y + dst_h > MIXPAD_VIDEO_H) {
                            dst_y = (MIXPAD_VIDEO_H - dst_h) & ~1;
                        }
                    } else if (dst_h <= overlay_top - top_safe_y) {
                        dst_y = (top_safe_y + ((overlay_top - top_safe_y) - dst_h) / 2) & ~1;
                    } else if (dst_h <= overlay_top) {
                        dst_y = ((overlay_top - dst_h) / 2) & ~1;
                    } else {
                        int excess = dst_h - overlay_top;
                        int top_crop = (excess / 3) & ~1;
                        int crop_src_y = ((int)roundf((float)top_crop / scale)) & ~1;
                        if (crop_src_y > even_src_h - 2) crop_src_y = even_src_h - 2;
                        if (crop_src_y < 0) crop_src_y = 0;
                        src_y = crop_src_y;
                        src_crop_h = (even_src_h - src_y) & ~1;
                        dst_y = 0;
                        dst_h = (dst_h - top_crop) & ~1;
                        if (dst_h > MIXPAD_VIDEO_H) dst_h = MIXPAD_VIDEO_H;
                    }
                    if (src_crop_h < 2) src_crop_h = 2;

                    if (sws_ctx) {
                        sws_freeContext(sws_ctx);
                        sws_ctx = NULL;
                    }
                    clear_back_slots = 2;
                }

                {
                    int even_src_w = last_src_w & ~1;
                    int max_offset_x = even_src_w - src_crop_w;
                    if (max_offset_x < 0) max_offset_x = 0;
                    int center_x = max_offset_x / 2;
                    int shift_x = (max_offset_x * (int)cur_pan_x) / 2000;
                    int raw_x = center_x + shift_x;
                    if (raw_x < 0) raw_x = 0;
                    if (raw_x > max_offset_x) raw_x = max_offset_x;
                    src_x = raw_x & ~1;
                }

                uint32_t back_slot = 0;
                int scaled = 0;
                if (g_shm) {
                    uint32_t cur_slot = __atomic_load_n(&g_shm->active_slot, __ATOMIC_ACQUIRE);
                    back_slot = (cur_slot == 0) ? 1u : 0u;
                    uint8_t *dst_buf = g_shm->slots[back_slot];

                    if (g_dmabuf_ok && w->rga_ok && frame->format == RK_PIX_FMT_DRM_PRIME) {
                        if (clear_back_slots > 0) {
                            if (g_dmabuf_maps[back_slot]) {
                                memset(g_dmabuf_maps[back_slot], 0, (size_t)g_dmabuf_size);
                            }
                            clear_back_slots--;
                        }
                        if (rga_scale_drm_prime_to_rgba(frame, g_dmabuf_fds[back_slot], NULL,
                                                        (int)(g_dmabuf_pitch / 4),
                                                        src_x, src_y, src_crop_w, src_crop_h,
                                                        dst_x, dst_y, dst_w, dst_h) == 0) {
                            scaled = 1;
                        }
                    }

                    if (!scaled) {
                        if (__atomic_load_n(&g_shm->dmabuf_session, __ATOMIC_ACQUIRE) != 0u) {
                            __atomic_store_n(&g_shm->dmabuf_session, 0u, __ATOMIC_RELEASE);
                        }
                        if (clear_back_slots > 0) {
                            memset(dst_buf, 0, MIXPAD_VIDEO_SLOT_SZ);
                            clear_back_slots--;
                        }
                        if (w->rga_ok && frame->format == RK_PIX_FMT_DRM_PRIME) {
                            if (rga_scale_drm_prime_to_rgba(frame, -1, dst_buf, MIXPAD_VIDEO_W,
                                                            src_x, src_y, src_crop_w, src_crop_h,
                                                            dst_x, dst_y, dst_w, dst_h) == 0) {
                                scaled = 1;
                            }
                        }
                    }

                    if (!scaled && frame->format != RK_PIX_FMT_DRM_PRIME) {
                        if (!sws_ctx || frame->format != last_src_fmt) {
                            if (sws_ctx) sws_freeContext(sws_ctx);
                            last_src_fmt = frame->format;
                            sws_ctx = sws_getContext(src_crop_w, src_crop_h, (enum AVPixelFormat)last_src_fmt,
                                                     dst_w, dst_h, AV_PIX_FMT_RGBA,
                                                     SWS_FAST_BILINEAR, NULL, NULL, NULL);
                        }
                        if (sws_ctx) {
                            const uint8_t *src_data[4] = {
                                frame->data[0] ? (frame->data[0] + src_y * frame->linesize[0] + src_x) : NULL,
                                frame->data[1] ? (frame->data[1] + (src_y / 2) * frame->linesize[1] + (src_x / 2)) : NULL,
                                frame->data[2] ? (frame->data[2] + (src_y / 2) * frame->linesize[2] + (src_x / 2)) : NULL,
                                NULL
                            };
                            uint8_t *dst_data[4] = { dst_buf + (dst_y * MIXPAD_VIDEO_STRIDE) + (dst_x * 4), NULL, NULL, NULL };
                            int dst_linesize[4] = { MIXPAD_VIDEO_STRIDE, 0, 0, 0 };
                            sws_scale(sws_ctx, src_data, frame->linesize,
                                      0, src_crop_h, dst_data, dst_linesize);
                            scaled = 1;
                        }
                    }
                }

                /* Release the hardware DRM_PRIME MppBuffer back to the VPU pool BEFORE sleeping */
                av_frame_unref(frame);

                if (scaled && g_shm) {
                    if (frames_presented > 0) {
                        while (!g_stop_requested && !g_paused) {
                            int64_t now_pts_us = get_master_pts_us(first_v_pts_us, v_start_mono_us);
                            int64_t wait_us = (v_pts_us + av_offset_us) - now_pts_us;
                            if (wait_us <= 1500) break;
                            if (wait_us > 10000000LL) {
                                av_offset_us = now_pts_us - v_pts_us;
                                break;
                            }
                            usleep((useconds_t)(wait_us > 6000 ? 4500 : wait_us));
                        }
                    }

                    __atomic_store_n(&g_shm->active_slot, back_slot, __ATOMIC_RELEASE);
                    __atomic_add_fetch(&g_shm->frame_seq, 1u, __ATOMIC_ACQ_REL);
                    __atomic_add_fetch(&g_shm->frames_presented, 1u, __ATOMIC_ACQ_REL);
                    frames_presented++;
                }
            }
        }
        av_packet_unref(pkt);
    }

    if (g_shm) {
        __atomic_store_n(&g_shm->playing, 0, __ATOMIC_RELEASE);
        __atomic_add_fetch(&g_shm->frame_seq, 1u, __ATOMIC_ACQ_REL);
    }
    if (sws_ctx) sws_freeContext(sws_ctx);
    if (frame) av_frame_free(&frame);
    if (pkt) av_packet_free(&pkt);
    return NULL;
}

static int init_video_shm(void) {
    int fd = open(MIXPAD_VIDEO_SHM_PATH, O_CREAT | O_RDWR, 0666);
    if (fd < 0) return -1;
    (void)fchmod(fd, 0666);
    if (ftruncate(fd, (off_t)sizeof(mixpad_video_shm_t)) < 0) {
        close(fd);
        return -1;
    }
    void *map = mmap(NULL, sizeof(mixpad_video_shm_t), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    close(fd);
    if (map == MAP_FAILED) return -1;

    g_shm = (mixpad_video_shm_t *)map;
    if (g_shm->magic != MIXPAD_VIDEO_MAGIC) {
        memset(g_shm, 0, sizeof(mixpad_video_shm_t));
        g_shm->magic = MIXPAD_VIDEO_MAGIC;
        g_shm->width = MIXPAD_VIDEO_W;
        g_shm->height = MIXPAD_VIDEO_H;
    }

    /* A fresh start: the previous player is usually killed (SIGTERM, then SIGKILL 80 ms later) before it can clean
     * up, so the buffer still holds its last frame and `playing` may still be 1. Clear the frame slots and
     * playback counters here, but leave zoom/pan/overlay_bottom_px untouched: the UI owns them (via resetVideo
     * and setZoom) and may have already written them while this process was starting. */
    memset(g_shm->slots[0], 0, MIXPAD_VIDEO_SLOT_SZ);
    memset(g_shm->slots[1], 0, MIXPAD_VIDEO_SLOT_SZ);
    __atomic_store_n(&g_shm->playing, 0, __ATOMIC_RELEASE);
    __atomic_store_n(&g_shm->frames_presented, 0u, __ATOMIC_RELEASE);
    __atomic_store_n(&g_shm->dmabuf_session, 0u, __ATOMIC_RELEASE);
    __atomic_store_n(&g_shm->dmabuf_pitch, 0u, __ATOMIC_RELEASE);
    __atomic_add_fetch(&g_shm->frame_seq, 1u, __ATOMIC_ACQ_REL);
    return 0;
}

static void dmabuf_slots_cleanup(void) {
    for (int i = 0; i < 2; i++) {
        if (g_dmabuf_maps[i] && g_dmabuf_maps[i] != MAP_FAILED) {
            munmap(g_dmabuf_maps[i], (size_t)g_dmabuf_size);
        }
        g_dmabuf_maps[i] = NULL;
        if (g_dmabuf_fds[i] >= 0) {
            close(g_dmabuf_fds[i]);
            g_dmabuf_fds[i] = -1;
        }
        if (g_dmabuf_drm_fd >= 0 && g_dmabuf_handles[i] != 0) {
            struct drm_mode_destroy_dumb d = { .handle = g_dmabuf_handles[i] };
            ioctl(g_dmabuf_drm_fd, DRM_IOCTL_MODE_DESTROY_DUMB, &d);
            g_dmabuf_handles[i] = 0;
        }
    }
    if (g_dmabuf_drm_fd >= 0) {
        close(g_dmabuf_drm_fd);
        g_dmabuf_drm_fd = -1;
    }
    g_dmabuf_ok = 0;
}

static void dmabuf_slots_init(void) {
    if (!g_shm) return;
    g_dmabuf_drm_fd = open("/dev/dri/card0", O_RDWR | O_CLOEXEC);
    if (g_dmabuf_drm_fd < 0) return;

    for (int i = 0; i < 2; i++) {
        struct drm_mode_create_dumb creq;
        memset(&creq, 0, sizeof(creq));
        creq.width = MIXPAD_VIDEO_W;
        creq.height = MIXPAD_VIDEO_H;
        creq.bpp = 32;
        if (ioctl(g_dmabuf_drm_fd, DRM_IOCTL_MODE_CREATE_DUMB, &creq) < 0) {
            dmabuf_slots_cleanup();
            return;
        }
        g_dmabuf_handles[i] = creq.handle;
        g_dmabuf_pitch = creq.pitch;
        g_dmabuf_size = creq.size;

        struct drm_prime_handle preq;
        memset(&preq, 0, sizeof(preq));
        preq.handle = creq.handle;
        preq.flags = DRM_CLOEXEC | DRM_RDWR;
        if (ioctl(g_dmabuf_drm_fd, DRM_IOCTL_PRIME_HANDLE_TO_FD, &preq) < 0 || preq.fd < 0) {
            dmabuf_slots_cleanup();
            return;
        }
        g_dmabuf_fds[i] = preq.fd;

        struct drm_mode_map_dumb mreq;
        memset(&mreq, 0, sizeof(mreq));
        mreq.handle = creq.handle;
        if (ioctl(g_dmabuf_drm_fd, DRM_IOCTL_MODE_MAP_DUMB, &mreq) == 0) {
            void *p = mmap(NULL, (size_t)creq.size, PROT_READ | PROT_WRITE, MAP_SHARED,
                           g_dmabuf_drm_fd, (off_t)mreq.offset);
            if (p != MAP_FAILED) {
                memset(p, 0, (size_t)creq.size);
                g_dmabuf_maps[i] = (uint8_t *)p;
            }
        }
    }

    int sfd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (sfd < 0) {
        dmabuf_slots_cleanup();
        return;
    }
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", MIXPAD_VIDEO_DMABUF_SOCK);
    if (connect(sfd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        close(sfd);
        dmabuf_slots_cleanup();
        return;
    }

    uint32_t session = (uint32_t)getpid();
    if (session == 0) session = 1;
    mixpad_video_dmabuf_msg_t payload = {
        .session = session,
        .width = MIXPAD_VIDEO_W,
        .height = MIXPAD_VIDEO_H,
        .pitch = g_dmabuf_pitch,
    };
    struct iovec iov = { .iov_base = &payload, .iov_len = sizeof(payload) };
    char cbuf[CMSG_SPACE(sizeof(int) * 2)];
    memset(cbuf, 0, sizeof(cbuf));
    struct msghdr msg;
    memset(&msg, 0, sizeof(msg));
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    msg.msg_control = cbuf;
    msg.msg_controllen = sizeof(cbuf);
    struct cmsghdr *cmsg = CMSG_FIRSTHDR(&msg);
    cmsg->cmsg_level = SOL_SOCKET;
    cmsg->cmsg_type = SCM_RIGHTS;
    cmsg->cmsg_len = CMSG_LEN(sizeof(int) * 2);
    memcpy(CMSG_DATA(cmsg), g_dmabuf_fds, sizeof(int) * 2);

    ssize_t sent = sendmsg(sfd, &msg, 0);
    close(sfd);
    if (sent != (ssize_t)sizeof(payload)) {
        dmabuf_slots_cleanup();
        return;
    }

    __atomic_store_n(&g_shm->dmabuf_pitch, g_dmabuf_pitch, __ATOMIC_RELEASE);
    __atomic_store_n(&g_shm->dmabuf_session, session, __ATOMIC_RELEASE);
    g_dmabuf_ok = 1;
    syslog(LOG_INFO, "Zero-copy DMA-BUF video slots ready (session=%u, pitch=%u)", session, g_dmabuf_pitch);
}

static void json_print_escaped(FILE *out, const char *s) {
    fputc('"', out);
    for (const unsigned char *p = (const unsigned char *)s; p && *p; p++) {
        unsigned char c = *p;
        if (c == '"' || c == '\\') {
            fprintf(out, "\\%c", c);
        } else if (c == '\n') {
            fputs("\\n", out);
        } else if (c == '\r') {
            fputs("\\r", out);
        } else if (c == '\t') {
            fputs("\\t", out);
        } else if (c < 0x20) {
            fprintf(out, "\\u%04x", c);
        } else {
            fputc(c, out);
        }
    }
    fputc('"', out);
}

static const char *lookup_meta_tag(AVFormatContext *fmt_ctx, int stream_idx, const char *key) {
    AVDictionaryEntry *e = av_dict_get(fmt_ctx->metadata, key, NULL, 0);
    if (e && e->value && e->value[0]) return e->value;
    if (stream_idx >= 0 && (unsigned int)stream_idx < fmt_ctx->nb_streams) {
        e = av_dict_get(fmt_ctx->streams[stream_idx]->metadata, key, NULL, 0);
        if (e && e->value && e->value[0]) return e->value;
    }
    return "";
}

static void emit_media_metadata(AVFormatContext *fmt_ctx, int a_stream_idx) {
    const char *title = lookup_meta_tag(fmt_ctx, a_stream_idx, "title");
    const char *artist = lookup_meta_tag(fmt_ctx, a_stream_idx, "artist");
    const char *album = lookup_meta_tag(fmt_ctx, a_stream_idx, "album");
    double dur_sec = 0.0;
    if (fmt_ctx->duration > 0 && fmt_ctx->duration != AV_NOPTS_VALUE) {
        dur_sec = (double)fmt_ctx->duration / (double)AV_TIME_BASE;
    }
    if (!title[0] && !artist[0] && !album[0] && dur_sec <= 0.0) return;
    fputs("MIX_META:{\"title\":", stdout);
    json_print_escaped(stdout, title);
    fputs(",\"artist\":", stdout);
    json_print_escaped(stdout, artist);
    fputs(",\"album\":", stdout);
    json_print_escaped(stdout, album);
    if (dur_sec > 0.0) {
        fprintf(stdout, ",\"duration_sec\":%.2f", dur_sec);
    }
    fputs("}\n", stdout);
    fflush(stdout);
}

int mixpad_media_player_main(int argc, char **argv) {
    int audio_only = 0;
    const char *url = NULL;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--audio-only") == 0) {
            audio_only = 1;
        } else {
            url = argv[i];
        }
    }
    if (!url || !url[0]) {
        fprintf(stderr, "Usage: mixpad_gui --play-media [--audio-only] <url|file>\n");
        return 1;
    }

    prctl(PR_SET_NAME, "mixpad_media", 0, 0, 0);
    signal(SIGINT, sig_handler);
    signal(SIGTERM, sig_handler);
    signal(SIGHUP, sig_handler);
    signal(SIGUSR1, sig_handler);
    signal(SIGUSR2, sig_handler);
    openlog("mixpad_media_player", LOG_PID | LOG_NDELAY, LOG_DAEMON);

    if (!audio_only) {
        (void)init_video_shm();
    }

    avformat_network_init();

    AVFormatContext *fmt_ctx = avformat_alloc_context();
    if (!fmt_ctx) return 1;
    fmt_ctx->interrupt_callback.callback = av_interrupt_cb;
    fmt_ctx->interrupt_callback.opaque = NULL;

    AVDictionary *opts = NULL;
    av_dict_set(&opts, "rtsp_transport", "tcp", 0);
    av_dict_set(&opts, "stimeout", "5000000", 0);
    av_dict_set(&opts, "rw_timeout", "5000000", 0);
    av_dict_set(&opts, "probesize", "1000000", 0);
    av_dict_set(&opts, "analyzeduration", "1500000", 0);
    /* Live HLS: start at the newest segment. FFmpeg's default is three segments back, which is about 18 s behind
     * with Home Assistant's 6 s segments. Other formats ignore the option. */
    av_dict_set(&opts, "live_start_index", "-1", 0);

    int open_rc = avformat_open_input(&fmt_ctx, url, NULL, &opts);
    if (open_rc < 0) {
        char open_err[128] = "";
        av_strerror(open_rc, open_err, sizeof(open_err));
        syslog(LOG_ERR, "Failed to open media input (%s): %s", open_err, url);
        if (opts) av_dict_free(&opts);
        avformat_network_deinit();
        return 1;
    }
    if (opts) av_dict_free(&opts);

    if (avformat_find_stream_info(fmt_ctx, NULL) < 0) {
        syslog(LOG_ERR, "Failed to find stream info: %s", url);
        avformat_close_input(&fmt_ctx);
        avformat_network_deinit();
        return 1;
    }

    AVCodec *v_codec = NULL;
    int v_stream_idx = audio_only ? -1 : av_find_best_stream(fmt_ctx, AVMEDIA_TYPE_VIDEO, -1, -1, &v_codec, 0);
    AVCodec *a_codec = NULL;
    int a_stream_idx = av_find_best_stream(fmt_ctx, AVMEDIA_TYPE_AUDIO, -1, v_stream_idx, &a_codec, 0);

    if (v_stream_idx < 0 && a_stream_idx < 0) {
        syslog(LOG_ERR, "No playable audio or video streams in: %s", url);
        avformat_close_input(&fmt_ctx);
        avformat_network_deinit();
        return 1;
    }

    emit_media_metadata(fmt_ctx, a_stream_idx);

    /* Discard unselected HLS/multi-stream variants so libavformat only downloads the chosen streams */
    for (unsigned int i = 0; i < fmt_ctx->nb_streams; i++) {
        if ((int)i != v_stream_idx && (int)i != a_stream_idx) {
            fmt_ctx->streams[i]->discard = AVDISCARD_ALL;
        }
    }

    /* Setup Video Decoder (Rockchip MPP zero-copy AV_PIX_FMT_DRM_PRIME + RGA) */
    AVCodecContext *v_ctx = NULL;
    int rga_ok = 0;
    if (v_stream_idx >= 0) {
        AVStream *v_stream = fmt_ctx->streams[v_stream_idx];
        AVCodecParameters *v_par = *(AVCodecParameters **)(((uint8_t *)v_stream) + 216);
        if (v_par) {
            uint32_t v_codec_id = ((uint32_t *)v_par)[1];
            int use_rkmpp = 0;
            AVCodec *mpp = NULL;
            if (v_codec_id == AV_CODEC_ID_H264) mpp = avcodec_find_decoder_by_name("h264_rkmpp");
            else if (v_codec_id == AV_CODEC_ID_HEVC) mpp = avcodec_find_decoder_by_name("hevc_rkmpp");
            else if (v_codec_id == AV_CODEC_ID_VP8) mpp = avcodec_find_decoder_by_name("vp8_rkmpp");
            else if (v_codec_id == AV_CODEC_ID_VP9) mpp = avcodec_find_decoder_by_name("vp9_rkmpp");
            if (mpp) {
                v_codec = mpp;
                use_rkmpp = 1;
            } else if (!v_codec) {
                v_codec = avcodec_find_decoder((enum AVCodecID)v_codec_id);
            }
            if (v_codec) {
                v_ctx = avcodec_alloc_context3(v_codec);
                if (v_ctx && avcodec_parameters_to_context(v_ctx, v_par) == 0) {
                    if (use_rkmpp) {
                        /* Request zero-copy AV_PIX_FMT_DRM_PRIME (181) at offset 136 of AVCodecContext */
                        *(int *)(((uint8_t *)v_ctx) + 136) = RK_PIX_FMT_DRM_PRIME;
                    }
                    if (avcodec_open2(v_ctx, v_codec, NULL) == 0) {
                        if (use_rkmpp && c_RkRgaInit() == 0) {
                            rga_ok = 1;
                        }
                        syslog(LOG_INFO, "Video initialized: %s (rga=%d)", v_codec->name, rga_ok);
                    } else {
                        avcodec_free_context(&v_ctx);
                    }
                } else if (v_ctx) {
                    avcodec_free_context(&v_ctx);
                }
            }
        }
        if (!v_ctx) v_stream_idx = -1;
    }

    /* Setup Audio Decoder & ALSA ("media" softvol PCM) */
    AVCodecContext *a_ctx = NULL;
    snd_pcm_t *pcm = NULL;
    if (a_stream_idx >= 0) {
        AVStream *a_stream = fmt_ctx->streams[a_stream_idx];
        AVCodecParameters *a_par = *(AVCodecParameters **)(((uint8_t *)a_stream) + 216);
        if (a_par) {
            uint32_t a_codec_id = ((uint32_t *)a_par)[1];
            if (!a_codec && a_codec_id) {
                a_codec = avcodec_find_decoder((enum AVCodecID)a_codec_id);
            }
            if (a_codec) {
                a_ctx = avcodec_alloc_context3(a_codec);
                if (a_ctx && avcodec_parameters_to_context(a_ctx, a_par) == 0 &&
                    avcodec_open2(a_ctx, a_codec, NULL) == 0) {
                    int err = snd_pcm_open(&pcm, "media", SND_PCM_STREAM_PLAYBACK, 0);
                    if (err < 0) {
                        err = snd_pcm_open(&pcm, "default", SND_PCM_STREAM_PLAYBACK, 0);
                    }
                    if (err >= 0) {
                        snd_pcm_set_params(pcm, SND_PCM_FORMAT_S16_LE, SND_PCM_ACCESS_RW_INTERLEAVED,
                                           2, 48000, 1, 200000);
                    } else {
                        avcodec_free_context(&a_ctx);
                    }
                } else if (a_ctx) {
                    avcodec_free_context(&a_ctx);
                }
            }
        }
        if (!a_ctx || !pcm) a_stream_idx = -1;
    }

    if (rga_ok) {
        dmabuf_slots_init();
    }

    pkt_queue_t audio_q, video_q;
    if (a_stream_idx >= 0) pkt_queue_init(&audio_q, 96);
    if (v_stream_idx >= 0) pkt_queue_init(&video_q, 224);

    pthread_t a_thread, v_thread;
    audio_worker_t a_worker = {
        .stream = (a_stream_idx >= 0) ? fmt_ctx->streams[a_stream_idx] : NULL,
        .ctx = a_ctx,
        .pcm = pcm,
        .q = &audio_q,
    };
    video_worker_t v_worker = {
        .stream = (v_stream_idx >= 0) ? fmt_ctx->streams[v_stream_idx] : NULL,
        .ctx = v_ctx,
        .q = &video_q,
        .rga_ok = rga_ok,
    };

    if (a_stream_idx >= 0) pthread_create(&a_thread, NULL, audio_thread_main, &a_worker);
    if (v_stream_idx >= 0) pthread_create(&v_thread, NULL, video_thread_main, &v_worker);

    AVPacket *demux_pkt = av_packet_alloc();
    while (!g_stop_requested && av_read_frame(fmt_ctx, demux_pkt) >= 0) {
        if (demux_pkt->stream_index == a_stream_idx) {
            pkt_queue_push(&audio_q, demux_pkt, 0);
        } else if (demux_pkt->stream_index == v_stream_idx) {
            pkt_queue_push(&video_q, demux_pkt, 0);
        } else {
            av_packet_unref(demux_pkt);
        }
    }
    if (demux_pkt) av_packet_free(&demux_pkt);

    if (a_stream_idx >= 0) {
        pkt_queue_set_eof(&audio_q);
        pkt_queue_wake(&audio_q);
        pthread_join(a_thread, NULL);
        pkt_queue_destroy(&audio_q);
    }
    if (v_stream_idx >= 0) {
        pkt_queue_set_eof(&video_q);
        pkt_queue_wake(&video_q);
        pthread_join(v_thread, NULL);
        pkt_queue_destroy(&video_q);
    }

    if (pcm) {
        if (!g_stop_requested) snd_pcm_drain(pcm);
        else snd_pcm_drop(pcm);
        snd_pcm_close(pcm);
    }
    if (a_ctx) avcodec_free_context(&a_ctx);
    if (v_ctx) avcodec_free_context(&v_ctx);
    avformat_close_input(&fmt_ctx);
    avformat_network_deinit();

    if (g_shm) {
        __atomic_store_n(&g_shm->playing, 0, __ATOMIC_RELEASE);
        __atomic_store_n(&g_shm->dmabuf_session, 0u, __ATOMIC_RELEASE);
        __atomic_add_fetch(&g_shm->frame_seq, 1u, __ATOMIC_ACQ_REL);
        munmap(g_shm, sizeof(mixpad_video_shm_t));
    }
    dmabuf_slots_cleanup();
    closelog();
    return 0;
}

#else /* !MIXPAD_HAVE_RK_MEDIA */

int mixpad_media_player_main(int argc, char **argv) {
    (void)argc;
    (void)argv;
    return 1;
}

#endif /* MIXPAD_HAVE_RK_MEDIA */
