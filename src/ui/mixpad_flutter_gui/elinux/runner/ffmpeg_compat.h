/*
 * ffmpeg_compat.h - one source for the two FFmpeg versions the players run on.
 *
 * Stock system: Rockchip's FFmpeg 4.1. It has no headers, so the code is compiled with those of 4.4 and reads the
 * structures that differ by their offset in the device's libraries.
 * Our base image (base_image/): jellyfin-ffmpeg 7.1, compiled with its own headers.
 */
#ifndef MIXPAD_FFMPEG_COMPAT_H
#define MIXPAD_FFMPEG_COMPAT_H

#include <stdint.h>
#include <string.h>

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/channel_layout.h>
#include <libavutil/opt.h>
#include <libswresample/swresample.h>

/* What librga reads of its rga_info_t. The fields we set are at the same place in every version, but the structure has
 * grown, so ours are padded to more than the largest. */
#define MIXPAD_RGA_INFO_SIZE 2048

typedef struct {
    int fd;
    int stride;     /* bytes per line */
    int uv_offset;  /* of the second plane, 0 when unknown */
} mixpad_drm_plane_t;

#if LIBAVCODEC_VERSION_MAJOR >= 59

#include <libavutil/hwcontext_drm.h>

typedef const AVCodec *mixpad_codec_t;
#define MIXPAD_PIX_FMT_DRM_PRIME AV_PIX_FMT_DRM_PRIME
#define MIXPAD_RTSP_TIMEOUT "timeout"

static inline AVCodecParameters *mixpad_codecpar(AVStream *stream) { return stream->codecpar; }
static inline uint32_t mixpad_codec_id(const AVCodecParameters *par) { return (uint32_t)par->codec_id; }

static inline enum AVPixelFormat mixpad_get_drm_prime(AVCodecContext *ctx, const enum AVPixelFormat *formats) {
    for (const enum AVPixelFormat *f = formats; *f != AV_PIX_FMT_NONE; f++) {
        if (*f == AV_PIX_FMT_DRM_PRIME) return *f;
    }
    return avcodec_default_get_format(ctx, formats);
}

/* Ask the rkmpp decoder for DMA-BUF frames. Its default is to copy them to memory. */
static inline void mixpad_request_drm_prime(AVCodecContext *ctx) {
    ctx->pix_fmt = AV_PIX_FMT_DRM_PRIME;
    ctx->get_format = mixpad_get_drm_prime;
}

static inline int mixpad_drm_plane(const AVFrame *frame, mixpad_drm_plane_t *out) {
    const AVDRMFrameDescriptor *desc = (const AVDRMFrameDescriptor *)frame->data[0];
    if (!desc || desc->nb_objects < 1 || desc->nb_layers < 1) return -1;
    const AVDRMLayerDescriptor *layer = &desc->layers[0];
    out->fd = desc->objects[0].fd;
    out->stride = (int)layer->planes[0].pitch;
    out->uv_offset = layer->nb_planes > 1 ? (int)layer->planes[1].offset : 0;
    return (out->fd >= 0 && out->stride > 0) ? 0 : -1;
}

/* Converter from what FRAME holds to interleaved 16-bit stereo. */
static inline SwrContext *mixpad_swr_stereo(const AVFrame *frame, const AVCodecContext *ctx, int out_rate) {
    AVChannelLayout stereo = AV_CHANNEL_LAYOUT_STEREO, in;
    SwrContext *swr = NULL;
    memset(&in, 0, sizeof(in));
    if (frame->ch_layout.order == AV_CHANNEL_ORDER_UNSPEC) {
        av_channel_layout_default(&in, frame->ch_layout.nb_channels);
    } else if (av_channel_layout_copy(&in, &frame->ch_layout) < 0) {
        return NULL;
    }
    int rc = swr_alloc_set_opts2(&swr, &stereo, AV_SAMPLE_FMT_S16, out_rate, &in,
                                 (enum AVSampleFormat)frame->format, ctx->sample_rate, 0, NULL);
    av_channel_layout_uninit(&in);
    if (rc < 0 || swr_init(swr) < 0) swr_free(&swr);
    return swr;
}

#else /* Rockchip's FFmpeg 4.1 */

typedef AVCodec *mixpad_codec_t;
#define MIXPAD_PIX_FMT_DRM_PRIME 181 /* AV_PIX_FMT_DRM_PRIME in 4.1 */
#define MIXPAD_RTSP_TIMEOUT "stimeout"

static inline AVCodecParameters *mixpad_codecpar(AVStream *stream) {
    return *(AVCodecParameters **)(((uint8_t *)stream) + 216);
}
static inline uint32_t mixpad_codec_id(const AVCodecParameters *par) { return ((const uint32_t *)par)[1]; }

static inline void mixpad_request_drm_prime(AVCodecContext *ctx) {
    *(int *)(((uint8_t *)ctx) + 136) = MIXPAD_PIX_FMT_DRM_PRIME; /* pix_fmt */
}

/* AVDRMFrameDescriptor offsets verified from libavcodec.so 0x569e50..0x569ed8 */
static inline int mixpad_drm_plane(const AVFrame *frame, mixpad_drm_plane_t *out) {
    const uint8_t *desc = frame->data[0];
    if (!desc) return -1;
    out->fd = *(const int *)(desc + 8);
    out->stride = (int)*(const int64_t *)(desc + 168);
    out->uv_offset = (int)*(const int64_t *)(desc + 184);
    return (out->fd >= 0 && out->stride > 0) ? 0 : -1;
}

static inline SwrContext *mixpad_swr_stereo(const AVFrame *frame, const AVCodecContext *ctx, int out_rate) {
    int64_t in = frame->channel_layout ? (int64_t)frame->channel_layout : av_get_default_channel_layout(ctx->channels);
    SwrContext *swr = swr_alloc_set_opts(NULL, AV_CH_LAYOUT_STEREO, AV_SAMPLE_FMT_S16, out_rate, in,
                                         (enum AVSampleFormat)frame->format, ctx->sample_rate, 0, NULL);
    if (swr) swr_init(swr);
    return swr;
}

#endif

#endif /* MIXPAD_FFMPEG_COMPAT_H */
