/*
 * player.c - Integrated Video & Audio Playback Engine for MixPad D1
 *
 * Uses:
 * - Rockchip MPP Hardware Decoding via FFmpeg (h264_rkmpp, hevc_rkmpp, vp8_rkmpp)
 * - libswscale for aspect-correct scaling & color conversion to DRM Dumb Buffer
 * - libswresample + ALSA (libasound) for hardware audio playback on RK809 PMIC
 */

#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <pthread.h>
#include <math.h>
#include <time.h>
#include <errno.h>
#include <syslog.h>
#include <dlfcn.h>

#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <libswscale/swscale.h>
#include <libswresample/swresample.h>
#include <libavutil/time.h>
#include <libavutil/opt.h>
#include <libavutil/channel_layout.h>
#include <libavutil/pixdesc.h>
#include <alsa/asoundlib.h>

#include "player.h"

static uint8_t *g_drm_map = NULL;
static uint32_t g_drm_w = 0;
static uint32_t g_drm_h = 0;
static uint32_t g_drm_pitch = 0;
static player_commit_fn g_commit_fn = NULL;

/* Rockchip RGA C API (from librga.so.2, verified against libavcodec.so rkmppdec) */
#define RK_FORMAT_BGRA_8888    0x0300
#define RK_FORMAT_YCbCr_420_SP 0x0a00 /* NV12 */
#define RK_PIX_FMT_DRM_PRIME   181    /* AV_PIX_FMT_DRM_PRIME in FFmpeg 4.1 */

typedef struct {
    int xoffset;
    int yoffset;
    int width;
    int height;
    int wstride;
    int hstride;
    int format;
    int size;
} player_rga_rect_t;

typedef struct {
    int fd;
    void *virAddr;
    void *phyAddr;
    unsigned int hnd;
    int color;
    player_rga_rect_t rect;
    unsigned int blend;
    int bufferSize;
    int rotation;
    int color_space_mode;
    int scale_mode;
    int mmuFlag;
    uint8_t _pad[600];
} player_rga_info_t;

typedef int (*player_rga_init_fn)(void);
typedef int (*player_rga_blit_fn)(void *src, void *dst, void *lut);

static player_rga_blit_fn g_rga_blit = NULL;

static int player_rga_init(void) {
    if (g_rga_blit) return 1;
    void *lib = dlopen("librga.so.2", RTLD_LAZY);
    if (!lib) return 0;
    player_rga_init_fn init_fn = (player_rga_init_fn)dlsym(lib, "c_RkRgaInit");
    player_rga_blit_fn blit_fn = (player_rga_blit_fn)dlsym(lib, "c_RkRgaBlit");
    if (!init_fn || !blit_fn || init_fn() != 0) return 0;
    g_rga_blit = blit_fn;
    return 1;
}

static int rga_blit_drm_prime_to_drm(const AVFrame *frame,
                                     int dst_x, int dst_y, int dst_w, int dst_h) {
    if (!g_rga_blit || !g_drm_map) return -1;
    const uint8_t *desc = frame->data[0];
    if (!desc) return -1;

    /* AVDRMFrameDescriptor offsets verified from libavcodec.so 0x569e50..0x569ed8 */
    int dma_fd = *(const int *)(desc + 8);
    int64_t hor_stride64 = *(const int64_t *)(desc + 168);
    int64_t uv_offset64  = *(const int64_t *)(desc + 184);
    if (dma_fd < 0 || hor_stride64 <= 0) return -1;

    int hor_stride = (int)hor_stride64;
    int ver_stride = (uv_offset64 > 0) ? (int)(uv_offset64 / hor_stride64) : ((frame->height + 15) & ~15);

    player_rga_info_t src, dst;
    memset(&src, 0, sizeof(src));
    memset(&dst, 0, sizeof(dst));

    src.fd = dma_fd;
    src.mmuFlag = 1;
    src.rect.width = frame->width;
    src.rect.height = frame->height;
    src.rect.wstride = hor_stride;
    src.rect.hstride = ver_stride;
    src.rect.format = RK_FORMAT_YCbCr_420_SP;

    dst.fd = -1;
    dst.virAddr = g_drm_map;
    dst.mmuFlag = 1;
    dst.rect.xoffset = dst_x;
    dst.rect.yoffset = dst_y;
    dst.rect.width = dst_w;
    dst.rect.height = dst_h;
    dst.rect.wstride = (int)(g_drm_pitch / 4);
    dst.rect.hstride = (int)g_drm_h;
    dst.rect.format = RK_FORMAT_BGRA_8888;

    return g_rga_blit(&src, &dst, NULL);
}

static pthread_t g_play_thread;
static volatile int g_is_playing = 0;
static volatile int g_stop_requested = 0;
static char g_current_path[512] = {0};
static int g_loop_flag = 0;
static player_complete_fn g_complete_cb = NULL;
static pthread_mutex_t g_play_mutex = PTHREAD_MUTEX_INITIALIZER;

static double get_monotonic_sec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + ((double)ts.tv_nsec / 1e9);
}

int player_init(uint8_t *drm_map, uint32_t width, uint32_t height, uint32_t pitch, player_commit_fn commit_fn) {
    g_drm_map = drm_map;
    g_drm_w = width;
    g_drm_h = height;
    g_drm_pitch = pitch;
    g_commit_fn = commit_fn;

    /* Initialize network subsystems for RTSP / HTTP streams */
    avformat_network_init();
    return 0;
}

void player_cleanup(void) {
    player_stop();
    avformat_network_deinit();
}

int player_is_playing(void) {
    return g_is_playing;
}

const char *player_get_current_path(void) {
    return g_is_playing ? g_current_path : NULL;
}

static void *playback_thread_main(void *arg) {
    (void)arg;
    char path[512];
    int loop = 0;

    pthread_mutex_lock(&g_play_mutex);
    strncpy(path, g_current_path, sizeof(path) - 1);
    path[sizeof(path) - 1] = '\0';
    loop = g_loop_flag;
    pthread_mutex_unlock(&g_play_mutex);

    syslog(LOG_INFO, "Player starting: '%s' (loop=%d)", path, loop);

    AVFormatContext *fmt_ctx = NULL;
    AVDictionary *opts = NULL;
    av_dict_set(&opts, "rtsp_transport", "tcp", 0);
    av_dict_set(&opts, "stimeout", "5000000", 0); /* 5s socket timeout */

    if (avformat_open_input(&fmt_ctx, path, NULL, &opts) < 0) {
        syslog(LOG_ERR, "Failed to open media input: %s", path);
        if (opts) av_dict_free(&opts);
        g_is_playing = 0;
        if (g_complete_cb) g_complete_cb();
        return NULL;
    }
    if (opts) av_dict_free(&opts);

    if (avformat_find_stream_info(fmt_ctx, NULL) < 0) {
        syslog(LOG_ERR, "Failed to find stream info for: %s", path);
        avformat_close_input(&fmt_ctx);
        g_is_playing = 0;
        if (g_complete_cb) g_complete_cb();
        return NULL;
    }

    AVCodec *v_codec = NULL;
    int v_stream_idx = av_find_best_stream(fmt_ctx, AVMEDIA_TYPE_VIDEO, -1, -1, &v_codec, 0);

    AVCodec *a_codec = NULL;
    int a_stream_idx = av_find_best_stream(fmt_ctx, AVMEDIA_TYPE_AUDIO, -1, -1, &a_codec, 0);

    if (v_stream_idx < 0) {
        syslog(LOG_ERR, "No video stream found in: %s", path);
        avformat_close_input(&fmt_ctx);
        g_is_playing = 0;
        if (g_complete_cb) g_complete_cb();
        return NULL;
    }

    /* 1. Setup Video Decoder (Prioritize Rockchip MPP hardware decoders) */
    AVStream *v_stream = fmt_ctx->streams[v_stream_idx];
    AVCodecParameters *v_par = *(AVCodecParameters **)(((uint8_t *)v_stream) + 216);

    if (!v_par) {
        syslog(LOG_ERR, "Video codec parameters missing");
        avformat_close_input(&fmt_ctx);
        g_is_playing = 0;
        if (g_complete_cb) g_complete_cb();
        return NULL;
    }

    int use_rkmpp = 0;
    uint32_t v_codec_id = ((uint32_t *)v_par)[1];
    AVCodec *mpp = NULL;
    if (v_codec_id == AV_CODEC_ID_H264) mpp = avcodec_find_decoder_by_name("h264_rkmpp");
    else if (v_codec_id == AV_CODEC_ID_HEVC) mpp = avcodec_find_decoder_by_name("hevc_rkmpp");
    else if (v_codec_id == AV_CODEC_ID_VP8) mpp = avcodec_find_decoder_by_name("vp8_rkmpp");
    else if (v_codec_id == AV_CODEC_ID_VP9) mpp = avcodec_find_decoder_by_name("vp9_rkmpp");
    if (mpp) {
        v_codec = mpp;
        use_rkmpp = 1;
    }

    if (!v_codec) {
        syslog(LOG_ERR, "No video decoder found for codec %u", v_codec_id);
        avformat_close_input(&fmt_ctx);
        g_is_playing = 0;
        if (g_complete_cb) g_complete_cb();
        return NULL;
    }

    syslog(LOG_INFO, "Using video decoder: %s (%s)", v_codec->name, v_codec->long_name);

    AVCodecContext *v_ctx = avcodec_alloc_context3(v_codec);
    if (!v_ctx || avcodec_parameters_to_context(v_ctx, v_par) < 0) {
        syslog(LOG_ERR, "Failed to initialize video decoder %s", v_codec->name);
        if (v_ctx) avcodec_free_context(&v_ctx);
        avformat_close_input(&fmt_ctx);
        g_is_playing = 0;
        if (g_complete_cb) g_complete_cb();
        return NULL;
    }
    if (use_rkmpp) {
        /* Request zero-copy AV_PIX_FMT_DRM_PRIME (181) at offset 136 of AVCodecContext */
        *(int *)(((uint8_t *)v_ctx) + 136) = RK_PIX_FMT_DRM_PRIME;
    }
    if (avcodec_open2(v_ctx, v_codec, NULL) < 0) {
        syslog(LOG_ERR, "Failed to open video decoder %s", v_codec->name);
        avcodec_free_context(&v_ctx);
        avformat_close_input(&fmt_ctx);
        g_is_playing = 0;
        if (g_complete_cb) g_complete_cb();
        return NULL;
    }
    int rga_ok = use_rkmpp ? player_rga_init() : 0;

    /* 2. Setup Audio Decoder & ALSA Output (if audio stream present) */
    AVCodecContext *a_ctx = NULL;
    snd_pcm_t *pcm = NULL;
    SwrContext *swr = NULL;
    int alsa_rate = 48000;
    int alsa_channels = 2;

    if (a_stream_idx >= 0) {
        AVStream *a_stream = fmt_ctx->streams[a_stream_idx];
        AVCodecParameters *a_codecpar = *(AVCodecParameters **)(((uint8_t *)a_stream) + 216);
        uint32_t a_codec_id = a_codecpar ? ((uint32_t *)a_codecpar)[1] : 0;
        if (!a_codec && a_codec_id) {
            a_codec = avcodec_find_decoder((enum AVCodecID)a_codec_id);
        }
        if (a_codec && a_codecpar) {
            a_ctx = avcodec_alloc_context3(a_codec);
            if (a_ctx && avcodec_parameters_to_context(a_ctx, a_codecpar) == 0 && avcodec_open2(a_ctx, a_codec, NULL) == 0) {
                int err = snd_pcm_open(&pcm, "default", SND_PCM_STREAM_PLAYBACK, 0);
                if (err < 0) {
                    err = snd_pcm_open(&pcm, "hw:0,0", SND_PCM_STREAM_PLAYBACK, 0);
                }
                if (err >= 0) {
                    snd_pcm_set_params(pcm, SND_PCM_FORMAT_S16_LE, SND_PCM_ACCESS_RW_INTERLEAVED,
                                       alsa_channels, alsa_rate, 1, 100000); /* 100ms latency */

                    uint64_t in_ch_layout = a_ctx->channel_layout ? a_ctx->channel_layout :
                                            av_get_default_channel_layout(a_ctx->channels);

                    swr = swr_alloc_set_opts(NULL,
                                             AV_CH_LAYOUT_STEREO, AV_SAMPLE_FMT_S16, alsa_rate,
                                             in_ch_layout, a_ctx->sample_fmt, a_ctx->sample_rate,
                                             0, NULL);
                    if (swr) swr_init(swr);
                    syslog(LOG_INFO, "Audio initialized: %s -> ALSA %dHz stereo", a_codec->name, alsa_rate);
                } else {
                    syslog(LOG_WARNING, "Failed to open ALSA PCM: %s", snd_strerror(err));
                }
            }
        }
    }

    /* 3. Initialize Display Black Canvas */
    if (g_drm_map) {
        for (uint32_t y = 0; y < g_drm_h; y++) {
            memset(g_drm_map + (y * g_drm_pitch), 0, g_drm_w * 4);
        }
        if (g_commit_fn) g_commit_fn();
    }

    AVPacket *pkt = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    AVFrame *aframe = av_frame_alloc();
    struct SwsContext *sws_ctx = NULL;

    int last_src_w = 0, last_src_h = 0, last_src_fmt = -1;
    int dst_x = 0, dst_y = 0, dst_w = 0, dst_h = 0;

    double play_start_mono = 0.0;
    double first_v_pts_sec = -1.0;

    /* Max resampled audio buffer: 48000 samples/sec * 0.25s = 12000 samples */
    int16_t *audio_out_buf = (int16_t *)malloc(12000 * alsa_channels * sizeof(int16_t));

    while (!g_stop_requested) {
        int ret = av_read_frame(fmt_ctx, pkt);
        if (ret < 0) {
            if (ret == AVERROR_EOF || ret == AVERROR(EIO)) {
                if (loop && !g_stop_requested) {
                    av_seek_frame(fmt_ctx, -1, 0, AVSEEK_FLAG_BACKWARD);
                    avcodec_flush_buffers(v_ctx);
                    if (a_ctx) avcodec_flush_buffers(a_ctx);
                    play_start_mono = 0.0;
                    first_v_pts_sec = -1.0;
                    continue;
                }
            }
            break; /* EOF or unrecoverable error */
        }

        if (pkt->stream_index == v_stream_idx) {
            if (avcodec_send_packet(v_ctx, pkt) == 0) {
                while (avcodec_receive_frame(v_ctx, frame) == 0) {
                    if (g_stop_requested) break;

                    /* Dynamically configure geometry (and SwsContext fallback) on dimension/format change */
                    if (frame->width != last_src_w || frame->height != last_src_h || frame->format != last_src_fmt) {
                        if (sws_ctx) {
                            sws_freeContext(sws_ctx);
                            sws_ctx = NULL;
                        }

                        last_src_w = frame->width;
                        last_src_h = frame->height;
                        last_src_fmt = frame->format;

                        /* Calculate letterbox keeping aspect ratio */
                        float scale_w = (float)g_drm_w / (float)last_src_w;
                        float scale_h = (float)g_drm_h / (float)last_src_h;
                        float scale = (scale_w < scale_h) ? scale_w : scale_h;

                        dst_w = ((int)(last_src_w * scale)) & ~1;
                        dst_h = ((int)(last_src_h * scale)) & ~1;
                        if (dst_w > (int)g_drm_w) dst_w = g_drm_w;
                        if (dst_h > (int)g_drm_h) dst_h = g_drm_h;

                        dst_x = (g_drm_w - dst_w) / 2;
                        dst_y = (g_drm_h - dst_h) / 2;

                        /* Re-clear canvas for new aspect geometry */
                        for (uint32_t y = 0; y < g_drm_h; y++) {
                            memset(g_drm_map + (y * g_drm_pitch), 0, g_drm_w * 4);
                        }

                        if (!(rga_ok && frame->format == RK_PIX_FMT_DRM_PRIME)) {
                            sws_ctx = sws_getContext(last_src_w, last_src_h, (enum AVPixelFormat)last_src_fmt,
                                                     dst_w, dst_h, AV_PIX_FMT_BGRA,
                                                     SWS_FAST_BILINEAR, NULL, NULL, NULL);
                        }
                    }

                    /* Scale & color convert directly into the target DRM pitch-aligned address */
                    if (g_drm_map) {
                        int scaled = 0;
                        if (rga_ok && frame->format == RK_PIX_FMT_DRM_PRIME) {
                            if (rga_blit_drm_prime_to_drm(frame, dst_x, dst_y, dst_w, dst_h) == 0) {
                                scaled = 1;
                            } else if (!sws_ctx && frame->data[0]) {
                                sws_ctx = sws_getContext(last_src_w, last_src_h, (enum AVPixelFormat)last_src_fmt,
                                                         dst_w, dst_h, AV_PIX_FMT_BGRA,
                                                         SWS_FAST_BILINEAR, NULL, NULL, NULL);
                            }
                        }
                        if (!scaled && sws_ctx) {
                            uint8_t *dst_data[4] = { g_drm_map + (dst_y * g_drm_pitch) + (dst_x * 4), NULL, NULL, NULL };
                            int dst_linesize[4] = { (int)g_drm_pitch, 0, 0, 0 };

                            sws_scale(sws_ctx, (const uint8_t * const *)frame->data, frame->linesize,
                                      0, frame->height, dst_data, dst_linesize);
                            scaled = 1;
                        }
                        if (!scaled) continue;

                        /* Synchronization */
                        double pts_sec = 0.0;
                        if (frame->best_effort_timestamp != AV_NOPTS_VALUE) {
                            pts_sec = (double)frame->best_effort_timestamp * av_q2d(v_stream->time_base);
                        }

                        double now = get_monotonic_sec();
                        if (play_start_mono == 0.0) {
                            play_start_mono = now;
                            first_v_pts_sec = pts_sec;
                        } else {
                            double target_time = play_start_mono + (pts_sec - first_v_pts_sec);
                            if (target_time > now) {
                                double diff = target_time - now;
                                if (diff > 0.001 && diff < 0.200) {
                                    usleep((useconds_t)(diff * 1e6));
                                }
                            }
                        }

                        if (g_commit_fn) g_commit_fn();
                    }
                }
            }
        } else if (pkt->stream_index == a_stream_idx && a_ctx && pcm) {
            if (avcodec_send_packet(a_ctx, pkt) == 0) {
                while (avcodec_receive_frame(a_ctx, aframe) == 0) {
                    if (g_stop_requested) break;

                    if (!swr) {
                        uint64_t in_ch_layout = aframe->channel_layout ? aframe->channel_layout :
                                                av_get_default_channel_layout(a_ctx->channels);
                        swr = swr_alloc_set_opts(NULL,
                                                 AV_CH_LAYOUT_STEREO, AV_SAMPLE_FMT_S16, alsa_rate,
                                                 in_ch_layout, aframe->format, a_ctx->sample_rate,
                                                 0, NULL);
                        if (swr) swr_init(swr);
                    }
                    if (!swr) continue;

                    int max_out = (int)av_rescale_rnd(swr_get_delay(swr, a_ctx->sample_rate) +
                                                      aframe->nb_samples, alsa_rate, a_ctx->sample_rate, AV_ROUND_UP);
                    if (max_out > 11000) max_out = 11000;

                    uint8_t *out_planes[1] = { (uint8_t *)audio_out_buf };
                    int converted = swr_convert(swr, out_planes, max_out,
                                                (const uint8_t **)aframe->data, aframe->nb_samples);

                    if (converted > 0) {
                        snd_pcm_sframes_t written = snd_pcm_writei(pcm, audio_out_buf, converted);
                        if (written < 0) {
                            snd_pcm_recover(pcm, (int)written, 0);
                        }
                    }
                }
            }
        }
        av_packet_unref(pkt);
    }

    /* Cleanup Resources */
    if (audio_out_buf) free(audio_out_buf);
    if (pkt) av_packet_free(&pkt);
    if (frame) av_frame_free(&frame);
    if (aframe) av_frame_free(&aframe);
    if (sws_ctx) sws_freeContext(sws_ctx);

    if (v_ctx) {
        avcodec_free_context(&v_ctx);
    }
    if (a_ctx) {
        avcodec_free_context(&a_ctx);
    }
    if (swr) {
        swr_free(&swr);
    }
    if (pcm) {
        snd_pcm_drain(pcm);
        snd_pcm_close(pcm);
    }
    if (fmt_ctx) {
        avformat_close_input(&fmt_ctx);
    }

    syslog(LOG_INFO, "Player stopped: '%s'", path);

    int was_interrupted = g_stop_requested;
    g_is_playing = 0;
    g_stop_requested = 0;

    if (!was_interrupted && g_complete_cb) {
        g_complete_cb();
    }

    return NULL;
}

int player_start(const char *filepath, int loop, player_complete_fn on_complete) {
    if (!filepath || !filepath[0]) return -EINVAL;

    player_stop();

    pthread_mutex_lock(&g_play_mutex);
    strncpy(g_current_path, filepath, sizeof(g_current_path) - 1);
    g_current_path[sizeof(g_current_path) - 1] = '\0';
    g_loop_flag = loop;
    g_complete_cb = on_complete;
    g_stop_requested = 0;
    g_is_playing = 1;

    int ret = pthread_create(&g_play_thread, NULL, playback_thread_main, NULL);
    if (ret != 0) {
        syslog(LOG_ERR, "Failed to create playback thread: %s", strerror(ret));
        g_is_playing = 0;
        pthread_mutex_unlock(&g_play_mutex);
        return -ret;
    }

    pthread_mutex_unlock(&g_play_mutex);
    return 0;
}

void player_stop(void) {
    pthread_mutex_lock(&g_play_mutex);
    if (!g_is_playing) {
        pthread_mutex_unlock(&g_play_mutex);
        return;
    }
    g_stop_requested = 1;
    pthread_mutex_unlock(&g_play_mutex);

    pthread_join(g_play_thread, NULL);
    g_is_playing = 0;
    g_stop_requested = 0;
}
