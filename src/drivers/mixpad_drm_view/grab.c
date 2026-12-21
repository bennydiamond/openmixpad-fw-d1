#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <dlfcn.h>
#include <xf86drm.h>
#include <xf86drmMode.h>

#include "grab.h"

#define DRM_CARD "/dev/dri/card0"

/* Rockchip RGA C API (from librga.so.2) */
#define RK_FORMAT_RGBA_8888 0x0000
#define RK_FORMAT_RGB_888   0x0200
#define RK_FORMAT_BGRA_8888 0x0300
#define RK_FORMAT_RGB_565   0x0400

typedef struct {
    int xoffset;
    int yoffset;
    int width;
    int height;
    int wstride;
    int hstride;
    int format;
    int size;
} rga_rect_t;

typedef struct {
    int fd;
    void *virAddr;
    void *phyAddr;
    unsigned int hnd;
    int color;
    rga_rect_t rect;
    unsigned int blend;
    int bufferSize;
    int rotation;
    int color_space_mode;
    int scale_mode;
    int mmuFlag;
    uint8_t _pad[600];
} rga_info_t;

typedef int (*rga_init_fn)(void);
typedef int (*rga_blit_fn)(void *src, void *dst, void *lut);
typedef int (*zlib_compress2_fn)(uint8_t *dest, unsigned long *destLen,
                                 const uint8_t *source, unsigned long sourceLen, int level);
typedef unsigned long (*zlib_compressBound_fn)(unsigned long sourceLen);

static uint32_t crc32_update(uint32_t crc, const uint8_t *buf, size_t len) {
    crc = ~crc;
    for (size_t i = 0; i < len; i++) {
        crc ^= buf[i];
        for (int b = 0; b < 8; b++) {
            crc = (crc >> 1) ^ (0xEDB88320u & (uint32_t)(-(int32_t)(crc & 1u)));
        }
    }
    return ~crc;
}

static void put_be32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v >> 24);
    p[1] = (uint8_t)(v >> 16);
    p[2] = (uint8_t)(v >> 8);
    p[3] = (uint8_t)v;
}

static int write_png_chunk(FILE *out, const char type[4], const uint8_t *data, uint32_t len) {
    uint8_t hdr[8];
    put_be32(hdr, len);
    memcpy(hdr + 4, type, 4);
    if (fwrite(hdr, 1, 8, out) != 8) return -1;
    if (len > 0 && fwrite(data, 1, len, out) != len) return -1;
    uint32_t crc = crc32_update(0, (const uint8_t *)type, 4);
    if (len > 0) crc = crc32_update(crc, data, len);
    uint8_t crc_be[4];
    put_be32(crc_be, crc);
    if (fwrite(crc_be, 1, 4, out) != 4) return -1;
    return 0;
}

int drm_grab_png_stdout(void) {
    int drm_fd = open(DRM_CARD, O_RDONLY | O_CLOEXEC);
    if (drm_fd < 0) {
        perror("open drm");
        return 1;
    }

    drmModeRes *res = drmModeGetResources(drm_fd);
    if (!res) {
        fprintf(stderr, "drmModeGetResources failed\n");
        close(drm_fd);
        return 1;
    }

    drmModeCrtc *active_crtc = NULL;
    for (int i = 0; i < res->count_crtcs; i++) {
        drmModeCrtc *c = drmModeGetCrtc(drm_fd, res->crtcs[i]);
        if (c && c->mode_valid && c->buffer_id != 0) {
            active_crtc = c;
            break;
        }
        if (c) drmModeFreeCrtc(c);
    }
    drmModeFreeResources(res);

    if (!active_crtc) {
        fprintf(stderr, "no active CRTC with framebuffer\n");
        close(drm_fd);
        return 1;
    }

    drmModeFB *fb = drmModeGetFB(drm_fd, active_crtc->buffer_id);
    drmModeFreeCrtc(active_crtc);
    if (!fb || !fb->handle || fb->width == 0 || fb->height == 0 || fb->bpp < 16) {
        fprintf(stderr, "drmModeGetFB failed\n");
        if (fb) drmModeFreeFB(fb);
        close(drm_fd);
        return 1;
    }

    int dma_fd = -1;
    if (drmPrimeHandleToFD(drm_fd, fb->handle, DRM_CLOEXEC, &dma_fd) != 0 || dma_fd < 0) {
        perror("drmPrimeHandleToFD");
        drmModeFreeFB(fb);
        close(drm_fd);
        return 1;
    }

    uint32_t w = fb->width;
    uint32_t h = fb->height;
    uint32_t pitch = fb->pitch;
    uint32_t bpp = fb->bpp;
    drmModeFreeFB(fb);
    close(drm_fd);

    void *rga_lib = dlopen("librga.so.2", RTLD_LAZY);
    void *z_lib = dlopen("libz.so.1", RTLD_LAZY);
    if (!rga_lib || !z_lib) {
        fprintf(stderr, "dlopen failed: rga=%p z=%p (%s)\n", rga_lib, z_lib, dlerror());
        if (rga_lib) dlclose(rga_lib);
        if (z_lib) dlclose(z_lib);
        close(dma_fd);
        return 1;
    }

    rga_init_fn rga_init = (rga_init_fn)dlsym(rga_lib, "c_RkRgaInit");
    rga_blit_fn rga_blit = (rga_blit_fn)dlsym(rga_lib, "c_RkRgaBlit");
    zlib_compress2_fn z_compress2 = (zlib_compress2_fn)dlsym(z_lib, "compress2");
    zlib_compressBound_fn z_compressBound = (zlib_compressBound_fn)dlsym(z_lib, "compressBound");
    if (!rga_init || !rga_blit || !z_compress2 || !z_compressBound) {
        fprintf(stderr, "dlsym failed\n");
        dlclose(rga_lib);
        dlclose(z_lib);
        close(dma_fd);
        return 1;
    }

    /* librga prints a version banner to stdout on init/blit; redirect stdout to
     * stderr around RGA calls so stdout remains pure PNG bytes. */
    int saved_stdout = dup(STDOUT_FILENO);
    if (saved_stdout >= 0) {
        fflush(stdout);
        dup2(STDERR_FILENO, STDOUT_FILENO);
    }

    if (rga_init() != 0) {
        if (saved_stdout >= 0) {
            fflush(stdout);
            dup2(saved_stdout, STDOUT_FILENO);
            close(saved_stdout);
        }
        fprintf(stderr, "c_RkRgaInit failed\n");
        dlclose(rga_lib);
        dlclose(z_lib);
        close(dma_fd);
        return 1;
    }

    /* Allocate RGA destination (RGBA8888, 16-pixel aligned stride) and PNG scanlines (RGB24). */
    uint32_t dst_wstride = (w + 15u) & ~15u;
    size_t row_bytes = (size_t)w * 3;
    size_t raw_len = (size_t)h * (1 + row_bytes);
    uint8_t *raw = malloc(raw_len);
    uint8_t *rgba = malloc((size_t)dst_wstride * h * 4);
    if (!raw || !rgba) {
        if (saved_stdout >= 0) {
            fflush(stdout);
            dup2(saved_stdout, STDOUT_FILENO);
            close(saved_stdout);
        }
        free(raw);
        free(rgba);
        dlclose(rga_lib);
        dlclose(z_lib);
        close(dma_fd);
        return 1;
    }

    rga_info_t src, dst;
    memset(&src, 0, sizeof(src));
    memset(&dst, 0, sizeof(dst));

    src.fd = dma_fd;
    src.mmuFlag = 1;
    src.rect.width = (int)w;
    src.rect.height = (int)h;
    src.rect.wstride = (int)(pitch / (bpp / 8));
    src.rect.hstride = (int)h;
    src.rect.format = (bpp == 16) ? RK_FORMAT_RGB_565 : RK_FORMAT_BGRA_8888;

    dst.fd = -1;
    dst.virAddr = rgba;
    dst.mmuFlag = 1;
    dst.rect.width = (int)w;
    dst.rect.height = (int)h;
    dst.rect.wstride = (int)dst_wstride;
    dst.rect.hstride = (int)h;
    dst.rect.format = RK_FORMAT_RGBA_8888;

    int blit_rc = rga_blit(&src, &dst, NULL);
    close(dma_fd);
    if (saved_stdout >= 0) {
        fflush(stdout);
        dup2(saved_stdout, STDOUT_FILENO);
        close(saved_stdout);
    }

    if (blit_rc != 0) {
        fprintf(stderr, "c_RkRgaBlit failed: %d\n", blit_rc);
        free(raw);
        free(rgba);
        return 1;
    }

    for (uint32_t y = 0; y < h; y++) {
        uint8_t *dst_row = raw + (size_t)y * (1 + row_bytes);
        const uint8_t *src_row = rgba + (size_t)y * dst_wstride * 4;
        dst_row[0] = 0; /* PNG filter: None */
        for (uint32_t x = 0; x < w; x++) {
            dst_row[1 + x * 3 + 0] = src_row[x * 4 + 0];
            dst_row[1 + x * 3 + 1] = src_row[x * 4 + 1];
            dst_row[1 + x * 3 + 2] = src_row[x * 4 + 2];
        }
    }
    free(rgba);

    unsigned long zlen = z_compressBound((unsigned long)raw_len);
    uint8_t *zbuf = malloc(zlen);
    if (!zbuf) {
        free(raw);
        return 1;
    }
    int zrc = z_compress2(zbuf, &zlen, raw, (unsigned long)raw_len, 1);
    free(raw);
    if (zrc != 0) {
        fprintf(stderr, "compress2 failed: %d\n", zrc);
        free(zbuf);
        return 1;
    }

    static const uint8_t png_sig[8] = {0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A};
    if (fwrite(png_sig, 1, 8, stdout) != 8) {
        free(zbuf);
        return 1;
    }

    uint8_t ihdr[13];
    put_be32(ihdr, w);
    put_be32(ihdr + 4, h);
    ihdr[8] = 8;  /* bit depth */
    ihdr[9] = 2;  /* color type: RGB */
    ihdr[10] = 0; /* compression */
    ihdr[11] = 0; /* filter */
    ihdr[12] = 0; /* interlace */

    int ok = (write_png_chunk(stdout, "IHDR", ihdr, 13) == 0 &&
              write_png_chunk(stdout, "IDAT", zbuf, (uint32_t)zlen) == 0 &&
              write_png_chunk(stdout, "IEND", NULL, 0) == 0 &&
              fflush(stdout) == 0);
    free(zbuf);
    return ok ? 0 : 1;
}

static int read_exact(FILE *in, uint8_t *buf, size_t n) {
    size_t got = 0;
    while (got < n) {
        size_t r = fread(buf + got, 1, n - got, in);
        if (r == 0) return -1;
        got += r;
    }
    return 0;
}

int drm_scale_rgba_stdio(int src_w, int src_h, int dst_w, int dst_h) {
    if (src_w <= 0 || src_h <= 0 || dst_w <= 0 || dst_h <= 0 ||
        src_w > 4096 || src_h > 4096 || dst_w > 4096 || dst_h > 4096 ||
        src_w > dst_w * 16 || src_h > dst_h * 16 ||
        dst_w > src_w * 16 || dst_h > src_h * 16) {
        return 1;
    }

    uint32_t src_wstride = ((uint32_t)src_w + 15u) & ~15u;
    uint32_t dst_wstride = ((uint32_t)dst_w + 15u) & ~15u;
    size_t src_row = (size_t)src_w * 4;
    size_t dst_row = (size_t)dst_w * 4;

    uint8_t *src_buf = calloc((size_t)src_wstride * (size_t)src_h, 4);
    uint8_t *dst_buf = malloc((size_t)dst_wstride * (size_t)dst_h * 4);
    if (!src_buf || !dst_buf) {
        free(src_buf);
        free(dst_buf);
        return 1;
    }

    if (src_wstride == (uint32_t)src_w) {
        if (read_exact(stdin, src_buf, src_row * (size_t)src_h) != 0) {
            free(src_buf);
            free(dst_buf);
            return 1;
        }
    } else {
        for (int y = 0; y < src_h; y++) {
            if (read_exact(stdin, src_buf + (size_t)y * src_wstride * 4, src_row) != 0) {
                free(src_buf);
                free(dst_buf);
                return 1;
            }
        }
    }

    void *rga_lib = dlopen("librga.so.2", RTLD_LAZY);
    if (!rga_lib) {
        free(src_buf);
        free(dst_buf);
        return 1;
    }
    rga_init_fn rga_init = (rga_init_fn)dlsym(rga_lib, "c_RkRgaInit");
    rga_blit_fn rga_blit = (rga_blit_fn)dlsym(rga_lib, "c_RkRgaBlit");
    if (!rga_init || !rga_blit) {
        free(src_buf);
        free(dst_buf);
        return 1;
    }

    int saved_stdout = dup(STDOUT_FILENO);
    if (saved_stdout >= 0) {
        fflush(stdout);
        dup2(STDERR_FILENO, STDOUT_FILENO);
    }

    int rc = rga_init();
    if (rc == 0) {
        rga_info_t src, dst;
        memset(&src, 0, sizeof(src));
        memset(&dst, 0, sizeof(dst));

        src.fd = -1;
        src.virAddr = src_buf;
        src.mmuFlag = 1;
        src.rect.width = src_w;
        src.rect.height = src_h;
        src.rect.wstride = (int)src_wstride;
        src.rect.hstride = src_h;
        src.rect.format = RK_FORMAT_RGBA_8888;

        dst.fd = -1;
        dst.virAddr = dst_buf;
        dst.mmuFlag = 1;
        dst.rect.width = dst_w;
        dst.rect.height = dst_h;
        dst.rect.wstride = (int)dst_wstride;
        dst.rect.hstride = dst_h;
        dst.rect.format = RK_FORMAT_RGBA_8888;

        rc = rga_blit(&src, &dst, NULL);
    }

    if (saved_stdout >= 0) {
        fflush(stdout);
        dup2(saved_stdout, STDOUT_FILENO);
        close(saved_stdout);
    }
    free(src_buf);

    if (rc != 0) {
        free(dst_buf);
        return 1;
    }

    int write_ok = 1;
    if (dst_wstride == (uint32_t)dst_w) {
        if (fwrite(dst_buf, 1, dst_row * (size_t)dst_h, stdout) != dst_row * (size_t)dst_h) {
            write_ok = 0;
        }
    } else {
        for (int y = 0; y < dst_h; y++) {
            if (fwrite(dst_buf + (size_t)y * dst_wstride * 4, 1, dst_row, stdout) != dst_row) {
                write_ok = 0;
                break;
            }
        }
    }
    if (fflush(stdout) != 0) write_ok = 0;
    free(dst_buf);
    return write_ok ? 0 : 1;
}
