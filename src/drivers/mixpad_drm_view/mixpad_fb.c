/*
 * mixpad_fb.c - Direct Framebuffer Display Controller for Orvibo MixPad D1
 *
 * Interacts directly with /dev/fb0 (170x320 portrait, 32bpp BGRA / 0x00RRGGBB).
 * Supports status query, screen blank/unblank, solid color fill, raw file blit,
 * and built-in orientation/color calibration test patterns.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <linux/fb.h>

#define FB_DEVICE "/dev/fb0"

typedef struct {
    int fd;
    struct fb_var_screeninfo vinfo;
    struct fb_fix_screeninfo finfo;
    uint32_t *map;
    size_t screensize;
    uint32_t width;
    uint32_t height;
    uint32_t stride_pixels;
} fb_ctx_t;

static int fb_init(fb_ctx_t *ctx) {
    memset(ctx, 0, sizeof(*ctx));
    ctx->fd = open(FB_DEVICE, O_RDWR);
    if (ctx->fd < 0) {
        perror("Failed to open " FB_DEVICE);
        return -1;
    }

    if (ioctl(ctx->fd, FBIOGET_FSCREENINFO, &ctx->finfo) < 0) {
        perror("ioctl FBIOGET_FSCREENINFO failed");
        close(ctx->fd);
        return -1;
    }

    if (ioctl(ctx->fd, FBIOGET_VSCREENINFO, &ctx->vinfo) < 0) {
        perror("ioctl FBIOGET_VSCREENINFO failed");
        close(ctx->fd);
        return -1;
    }

    ctx->width = ctx->vinfo.xres;
    ctx->height = ctx->vinfo.yres;
    ctx->stride_pixels = ctx->finfo.line_length / (ctx->vinfo.bits_per_pixel / 8);
    ctx->screensize = ctx->finfo.smem_len;

    ctx->map = (uint32_t *)mmap(NULL, ctx->screensize, PROT_READ | PROT_WRITE, MAP_SHARED, ctx->fd, 0);
    if (ctx->map == MAP_FAILED) {
        perror("mmap framebuffer failed");
        close(ctx->fd);
        return -1;
    }

    return 0;
}

static void fb_close(fb_ctx_t *ctx) {
    if (ctx->map && ctx->map != MAP_FAILED) {
        munmap(ctx->map, ctx->screensize);
    }
    if (ctx->fd >= 0) {
        close(ctx->fd);
    }
}

/* Pack 8-bit RGB into 32-bit pixel value matching framebuffer layout */
static inline uint32_t make_pixel(const fb_ctx_t *ctx, uint8_t r, uint8_t g, uint8_t b) {
    return ((uint32_t)(r >> (8 - ctx->vinfo.red.length)) << ctx->vinfo.red.offset) |
           ((uint32_t)(g >> (8 - ctx->vinfo.green.length)) << ctx->vinfo.green.offset) |
           ((uint32_t)(b >> (8 - ctx->vinfo.blue.length)) << ctx->vinfo.blue.offset);
}

static void put_pixel(fb_ctx_t *ctx, int x, int y, uint32_t color) {
    if (x >= 0 && (uint32_t)x < ctx->width && y >= 0 && (uint32_t)y < ctx->height) {
        ctx->map[y * ctx->stride_pixels + x] = color;
    }
}

static void draw_rect(fb_ctx_t *ctx, int x1, int y1, int x2, int y2, uint32_t color) {
    int x_start = x1 < 0 ? 0 : x1;
    int y_start = y1 < 0 ? 0 : y1;
    int x_end = (uint32_t)x2 >= ctx->width ? (int)ctx->width - 1 : x2;
    int y_end = (uint32_t)y2 >= ctx->height ? (int)ctx->height - 1 : y2;

    for (int y = y_start; y <= y_end; y++) {
        for (int x = x_start; x <= x_end; x++) {
            ctx->map[y * ctx->stride_pixels + x] = color;
        }
    }
}

static void draw_line(fb_ctx_t *ctx, int x0, int y0, int x1, int y1, uint32_t color) {
    int dx = abs(x1 - x0), sx = x0 < x1 ? 1 : -1;
    int dy = -abs(y1 - y0), sy = y0 < y1 ? 1 : -1;
    int err = dx + dy, e2;

    for (;;) {
        put_pixel(ctx, x0, y0, color);
        if (x0 == x1 && y0 == y1) break;
        e2 = 2 * err;
        if (e2 >= dy) { err += dy; x0 += sx; }
        if (e2 <= dx) { err += dx; y0 += sy; }
    }
}

/* 5x7 Basic Bitmap Font for rendering numbers/letters directly in C */
static const uint8_t font5x7[][5] = {
    [' '] = {0x00, 0x00, 0x00, 0x00, 0x00},
    ['0'] = {0x3E, 0x51, 0x49, 0x45, 0x3E},
    ['1'] = {0x00, 0x42, 0x7F, 0x40, 0x00},
    ['2'] = {0x42, 0x61, 0x51, 0x49, 0x46},
    ['3'] = {0x21, 0x41, 0x45, 0x4B, 0x31},
    ['4'] = {0x18, 0x14, 0x12, 0x7F, 0x10},
    ['5'] = {0x27, 0x45, 0x45, 0x45, 0x39},
    ['6'] = {0x3C, 0x4A, 0x49, 0x49, 0x30},
    ['7'] = {0x01, 0x71, 0x09, 0x05, 0x03},
    ['8'] = {0x36, 0x49, 0x49, 0x49, 0x36},
    ['9'] = {0x06, 0x49, 0x49, 0x29, 0x1E},
    ['A'] = {0x7E, 0x11, 0x11, 0x11, 0x7E},
    ['B'] = {0x7F, 0x49, 0x49, 0x49, 0x36},
    ['C'] = {0x3E, 0x41, 0x41, 0x41, 0x22},
    ['D'] = {0x7F, 0x41, 0x41, 0x22, 0x1C},
    ['E'] = {0x7F, 0x49, 0x49, 0x49, 0x41},
    ['F'] = {0x7F, 0x09, 0x09, 0x09, 0x01},
    ['G'] = {0x3E, 0x41, 0x49, 0x49, 0x7A},
    ['H'] = {0x7F, 0x08, 0x08, 0x08, 0x7F},
    ['I'] = {0x00, 0x41, 0x7F, 0x41, 0x00},
    ['J'] = {0x20, 0x40, 0x41, 0x3F, 0x01},
    ['K'] = {0x7F, 0x08, 0x14, 0x22, 0x41},
    ['L'] = {0x7F, 0x40, 0x40, 0x40, 0x40},
    ['M'] = {0x7F, 0x02, 0x0C, 0x02, 0x7F},
    ['N'] = {0x7F, 0x04, 0x08, 0x10, 0x7F},
    ['O'] = {0x3E, 0x41, 0x41, 0x41, 0x3E},
    ['P'] = {0x7F, 0x09, 0x09, 0x09, 0x06},
    ['Q'] = {0x3E, 0x41, 0x51, 0x21, 0x5E},
    ['R'] = {0x7F, 0x09, 0x19, 0x29, 0x46},
    ['S'] = {0x46, 0x49, 0x49, 0x49, 0x31},
    ['T'] = {0x01, 0x01, 0x7F, 0x01, 0x01},
    ['U'] = {0x3F, 0x40, 0x40, 0x40, 0x3F},
    ['V'] = {0x1F, 0x20, 0x40, 0x20, 0x1F},
    ['W'] = {0x7F, 0x20, 0x18, 0x20, 0x7F},
    ['X'] = {0x63, 0x14, 0x08, 0x14, 0x63},
    ['Y'] = {0x07, 0x08, 0x70, 0x08, 0x07},
    ['Z'] = {0x61, 0x51, 0x49, 0x45, 0x43},
    ['='] = {0x14, 0x14, 0x14, 0x14, 0x14},
    [':'] = {0x00, 0x36, 0x36, 0x00, 0x00},
    ['-'] = {0x08, 0x08, 0x08, 0x08, 0x08},
    ['+'] = {0x08, 0x08, 0x3E, 0x08, 0x08},
    ['('] = {0x00, 0x1C, 0x22, 0x41, 0x00},
    [')'] = {0x00, 0x41, 0x22, 0x1C, 0x00},
    ['['] = {0x00, 0x7F, 0x41, 0x41, 0x00},
    [']'] = {0x00, 0x41, 0x41, 0x7F, 0x00},
    ['^'] = {0x04, 0x02, 0x01, 0x02, 0x04},
    [','] = {0x00, 0x50, 0x30, 0x00, 0x00},
};

static void draw_char(fb_ctx_t *ctx, int x, int y, char c, uint32_t fg, int scale) {
    if ((unsigned char)c > 127) return;
    const uint8_t *glyph = font5x7[(unsigned char)c];
    for (int col = 0; col < 5; col++) {
        uint8_t bits = glyph[col];
        for (int row = 0; row < 7; row++) {
            if (bits & (1 << row)) {
                if (scale == 1) {
                    put_pixel(ctx, x + col, y + row, fg);
                } else {
                    draw_rect(ctx, x + col * scale, y + row * scale,
                              x + (col + 1) * scale - 1, y + (row + 1) * scale - 1, fg);
                }
            }
        }
    }
}

static void draw_string(fb_ctx_t *ctx, int x, int y, const char *str, uint32_t fg, int scale) {
    int cur_x = x;
    while (*str) {
        draw_char(ctx, cur_x, y, *str, fg, scale);
        cur_x += 6 * scale;
        str++;
    }
}

static void cmd_info(fb_ctx_t *ctx) {
    printf("=========================================================================\n");
    printf(" MixPad D1 Linux Framebuffer Info (%s)\n", FB_DEVICE);
    printf("=========================================================================\n");
    printf("Resolution       : %u x %u\n", ctx->width, ctx->height);
    printf("Virtual Res      : %u x %u\n", ctx->vinfo.xres_virtual, ctx->vinfo.yres_virtual);
    printf("Bits Per Pixel   : %u bpp\n", ctx->vinfo.bits_per_pixel);
    printf("Line Stride      : %u bytes (%u pixels)\n", ctx->finfo.line_length, ctx->stride_pixels);
    printf("Total Buffer Size: %zu bytes (%zu KB)\n", ctx->screensize, ctx->screensize / 1024);
    printf("Color Offsets    : R: %u (len %u), G: %u (len %u), B: %u (len %u)\n",
           ctx->vinfo.red.offset, ctx->vinfo.red.length,
           ctx->vinfo.green.offset, ctx->vinfo.green.length,
           ctx->vinfo.blue.offset, ctx->vinfo.blue.length);
    printf("Physical Size    : %u mm x %u mm\n", ctx->vinfo.width, ctx->vinfo.height);
    printf("=========================================================================\n");
}

static void cmd_clear(fb_ctx_t *ctx, uint32_t color) {
    for (uint32_t y = 0; y < ctx->height; y++) {
        for (uint32_t x = 0; x < ctx->width; x++) {
            ctx->map[y * ctx->stride_pixels + x] = color;
        }
    }
}

static void cmd_show_raw(fb_ctx_t *ctx, const char *filename) {
    FILE *f = fopen(filename, "rb");
    if (!f) {
        perror("Failed to open raw image file");
        return;
    }

    size_t expected_bytes = ctx->width * ctx->height * 4;
    uint8_t *buf = malloc(expected_bytes);
    if (!buf) {
        fprintf(stderr, "Out of memory\n");
        fclose(f);
        return;
    }

    size_t n = fread(buf, 1, expected_bytes, f);
    fclose(f);

    if (n < expected_bytes) {
        fprintf(stderr, "Warning: File size (%zu) smaller than screen (%zu bytes)\n", n, expected_bytes);
    }

    uint32_t *src32 = (uint32_t *)buf;
    for (uint32_t y = 0; y < ctx->height; y++) {
        for (uint32_t x = 0; x < ctx->width; x++) {
            if ((y * ctx->width + x) * 4 < n) {
                ctx->map[y * ctx->stride_pixels + x] = src32[y * ctx->width + x];
            }
        }
    }

    free(buf);
    printf("Rendered %s to framebuffer (%u x %u)\n", filename, ctx->width, ctx->height);
}

static void cmd_test_pattern(fb_ctx_t *ctx) {
    uint32_t bg = make_pixel(ctx, 18, 24, 32);
    uint32_t white = make_pixel(ctx, 255, 255, 255);
    uint32_t yellow = make_pixel(ctx, 255, 255, 0);
    uint32_t cyan = make_pixel(ctx, 0, 220, 255);
    uint32_t orange = make_pixel(ctx, 255, 160, 0);

    /* 1. Background */
    cmd_clear(ctx, bg);

    /* 2. Outer 2px white border */
    draw_rect(ctx, 0, 0, ctx->width - 1, 1, white);
    draw_rect(ctx, 0, ctx->height - 2, ctx->width - 1, ctx->height - 1, white);
    draw_rect(ctx, 0, 0, 1, ctx->height - 1, white);
    draw_rect(ctx, ctx->width - 2, 0, ctx->width - 1, ctx->height - 1, white);

    /* 3. Four Colored Corners (32x32) */
    /* Top-Left: RED */
    draw_rect(ctx, 2, 2, 34, 34, make_pixel(ctx, 240, 40, 40));
    /* Top-Right: GREEN */
    draw_rect(ctx, ctx->width - 35, 2, ctx->width - 3, 34, make_pixel(ctx, 40, 220, 40));
    /* Bottom-Left: BLUE */
    draw_rect(ctx, 2, ctx->height - 35, 34, ctx->height - 3, make_pixel(ctx, 40, 100, 240));
    /* Bottom-Right: YELLOW */
    draw_rect(ctx, ctx->width - 35, ctx->height - 35, ctx->width - 3, ctx->height - 3, yellow);

    /* Corner Labels */
    draw_string(ctx, 8, 12, "TL", white, 2);
    draw_string(ctx, ctx->width - 30, 12, "TR", make_pixel(ctx, 0, 0, 0), 2);
    draw_string(ctx, 8, ctx->height - 28, "BL", white, 2);
    draw_string(ctx, ctx->width - 30, ctx->height - 28, "BR", make_pixel(ctx, 0, 0, 0), 2);

    /* 4. TOP Orientation Label & Arrow */
    draw_string(ctx, 62, 10, "TOP", white, 2);
    draw_string(ctx, 64, 28, "Y=0", orange, 1);

    /* Large Arrow pointing UP */
    int cx = ctx->width / 2;
    for (int y = 50; y < 90; y++) {
        int half_w = (y - 50);
        if (half_w > 30) half_w = 30;
        draw_line(ctx, cx - half_w, y, cx + half_w, y, cyan);
    }
    draw_rect(ctx, cx - 12, 90, cx + 12, 135, cyan);
    draw_string(ctx, cx - 11, 100, "UP", make_pixel(ctx, 0, 0, 0), 2);

    /* 5. Center Crosshair */
    int cy = ctx->height / 2;
    draw_line(ctx, cx - 30, cy, cx + 30, cy, yellow);
    draw_line(ctx, cx, cy - 30, cx, cy + 30, yellow);
    draw_rect(ctx, cx - 4, cy - 4, cx + 4, cy + 4, yellow);
    draw_string(ctx, cx - 25, cy + 12, "CENTER", yellow, 1);

    /* 6. Side Labels */
    draw_string(ctx, 4, cy - 8, "L", orange, 2);
    draw_string(ctx, ctx->width - 16, cy - 8, "R", orange, 2);

    /* 7. RGB Color Bars across bottom */
    int bar_y = 210;
    int bar_h = 20;
    int bar_w = 32;
    draw_rect(ctx, 16 + 0 * 36, bar_y, 16 + 0 * 36 + bar_w, bar_y + bar_h, make_pixel(ctx, 255, 0, 0));
    draw_rect(ctx, 16 + 1 * 36, bar_y, 16 + 1 * 36 + bar_w, bar_y + bar_h, make_pixel(ctx, 0, 255, 0));
    draw_rect(ctx, 16 + 2 * 36, bar_y, 16 + 2 * 36 + bar_w, bar_y + bar_h, make_pixel(ctx, 0, 0, 255));
    draw_rect(ctx, 16 + 3 * 36, bar_y, 16 + 3 * 36 + bar_w, bar_y + bar_h, white);

    draw_string(ctx, 20, bar_y + 24, "R", white, 1);
    draw_string(ctx, 56, bar_y + 24, "G", white, 1);
    draw_string(ctx, 92, bar_y + 24, "B", white, 1);
    draw_string(ctx, 128, bar_y + 24, "W", white, 1);

    /* 8. BOTTOM Label */
    draw_string(ctx, 48, ctx->height - 34, "BOTTOM", white, 2);
    draw_string(ctx, 60, ctx->height - 18, "Y=319", orange, 1);

    printf("Orientation calibration pattern drawn to %s (%u x %u)\n", FB_DEVICE, ctx->width, ctx->height);
}

static uint32_t parse_hex(const char *s) {
    if (s[0] == '0' && (s[1] == 'x' || s[1] == 'X')) s += 2;
    uint32_t val = 0;
    while (*s) {
        char c = *s++;
        val <<= 4;
        if (c >= '0' && c <= '9') val |= (c - '0');
        else if (c >= 'a' && c <= 'f') val |= (c - 'a' + 10);
        else if (c >= 'A' && c <= 'F') val |= (c - 'A' + 10);
        else break;
    }
    return val;
}

static void print_usage(const char *prog) {
    printf("MixPad D1 Framebuffer Display Utility\n");
    printf("Usage: %s <COMMAND> [OPTIONS]\n\n", prog);
    printf("Commands:\n");
    printf("  info                      Display framebuffer geometry, bpp, format, and memory info\n");
    printf("  test                      Render built-in orientation & color calibration test pattern\n");
    printf("  show <raw_file>           Blit raw 32bpp BGRA image file (170x320) to framebuffer\n");
    printf("  clear [0xRRGGBB]          Fill entire screen with solid color (default: black)\n");
    printf("  blank                     Put display into sleep / low power (FBIOBLANK)\n");
    printf("  unblank                   Wake display (FBIOBLANK)\n");
    printf("  -h, --help                Show this help message\n");
}

int main(int argc, char *argv[]) {
    if (argc < 2 || strcmp(argv[1], "-h") == 0 || strcmp(argv[1], "--help") == 0) {
        print_usage(argv[0]);
        return 0;
    }

    fb_ctx_t ctx;
    if (fb_init(&ctx) < 0) {
        return 1;
    }

    const char *cmd = argv[1];

    if (strcmp(cmd, "info") == 0) {
        cmd_info(&ctx);
    } else if (strcmp(cmd, "test") == 0) {
        cmd_test_pattern(&ctx);
    } else if (strcmp(cmd, "show") == 0) {
        if (argc < 3) {
            fprintf(stderr, "Error: 'show' requires a file path argument\n");
            fb_close(&ctx);
            return 1;
        }
        cmd_show_raw(&ctx, argv[2]);
    } else if (strcmp(cmd, "clear") == 0) {
        uint32_t color = 0;
        if (argc >= 3) {
            uint32_t hex = parse_hex(argv[2]);
            uint8_t r = (hex >> 16) & 0xFF;
            uint8_t g = (hex >> 8) & 0xFF;
            uint8_t b = hex & 0xFF;
            color = make_pixel(&ctx, r, g, b);
        }
        cmd_clear(&ctx, color);
        printf("Screen cleared with color 0x%08X\n", color);
    } else if (strcmp(cmd, "blank") == 0) {
        if (ioctl(ctx.fd, FBIOBLANK, FB_BLANK_POWERDOWN) < 0) {
            perror("ioctl FBIOBLANK failed");
        } else {
            printf("Display blanked (FBIOBLANK)\n");
        }
    } else if (strcmp(cmd, "unblank") == 0) {
        if (ioctl(ctx.fd, FBIOBLANK, FB_BLANK_UNBLANK) < 0) {
            perror("ioctl FBIOBLANK failed");
        } else {
            printf("Display unblanked (FBIOBLANK)\n");
        }
    } else {
        fprintf(stderr, "Unknown command: %s\n", cmd);
        print_usage(argv[0]);
        fb_close(&ctx);
        return 1;
    }

    fb_close(&ctx);
    return 0;
}
