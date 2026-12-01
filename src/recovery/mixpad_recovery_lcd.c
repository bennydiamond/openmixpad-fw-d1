/*
 * mixpad_recovery_lcd.c - Minimal C Recovery & Update LCD Renderer for MixPad D1
 *
 * Renders update progress, verification/restart spinners, and recovery/failure
 * screens directly to /dev/dri/card0 dumb buffers (170x320, 32-bpp BGRA,
 * pitch-aware) linking only libdrm.so.2 and libc.so.6.
 *
 * Control protocol (line-based over stdin and /tmp/mixpad_recovery_lcd.sock):
 *   STATE <UPDATING|VERIFYING|RESTARTING|RECOVERY|FAILED|ERASING|RESTORING> [message]
 *   PROGRESS <0-100> [message]
 *   ERROR <message>
 *   IP <addr>
 *   QUIT
 *
 * --boot-gate: the button held during boot (docs/architecture/boot_loop_recovery_and_factory_reset.md,
 * section 8.3). Returns at once when the button is up; otherwise shows the timed screens and exits with
 * what the release meant (boot_gate.h).
 */

#define _GNU_SOURCE
#include "boot_gate.h"

#include <errno.h>
#include <linux/input.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#include <drm.h>
#include <drm_fourcc.h>
#include <xf86drm.h>
#include <xf86drmMode.h>

#ifndef MIXPAD_VERSION
#define MIXPAD_VERSION "0.1.0"
#endif

#define DRM_CARD            "/dev/dri/card0"
#define LCD_WIDTH           170
#define LCD_HEIGHT          320
#define DEFAULT_SOCK_PATH   "/tmp/mixpad_recovery_lcd.sock"
#define BACKLIGHT_POWER     "/sys/class/backlight/backlight/bl_power"
#define BACKLIGHT_BRIGHT    "/sys/class/backlight/backlight/brightness"
#define FRAME_INTERVAL_MS   83 /* ~12 fps */
#define MAX_CLIENTS         8
#define LINE_BUF_SIZE       256

/* 32-bpp 0x00RRGGBB (BGRA in little-endian memory) colors */
#define COL_BG              0x000D1117u
#define COL_HEADER_UPDATE   0x00162238u
#define COL_HEADER_RECOV    0x00162430u
#define COL_HEADER_FAIL     0x003B1219u
#define COL_CARD_BG         0x00161B22u
#define COL_CARD_BORDER     0x0028313Du
#define COL_TRACK_BG        0x001B222Cu
#define COL_TRACK_BORDER    0x0030363Du
#define COL_TEXT_PRIMARY    0x00F0F6FCu
#define COL_TEXT_MUTED      0x008B949Eu
#define COL_ACCENT_BLUE     0x00388BDFu
#define COL_ACCENT_LIGHT    0x0079C0FFu
#define COL_ACCENT_GREEN    0x002EA043u
#define COL_ACCENT_GREEN_LT 0x0056D364u
#define COL_ACCENT_AMBER    0x00D29922u
#define COL_ACCENT_RED      0x00F85149u
#define COL_ACCENT_RED_DARK 0x007D2024u

typedef enum {
    UI_STATE_UPDATING = 0,
    UI_STATE_VERIFYING,
    UI_STATE_RESTARTING,
    UI_STATE_RECOVERY,
    UI_STATE_FAILED,
    UI_STATE_ERASING,
    UI_STATE_RESTORING
} ui_state_t;

typedef struct {
    int fd;
    uint32_t conn_id;
    uint32_t crtc_id;
    drmModeModeInfo mode;
    uint32_t pitch;
    uint32_t size;
    /* Drawn into: the buffer that is NOT on screen (the only one in headless mode). */
    uint8_t *map;
    int headless;
    /* Two scan-out buffers: a frame is drawn into the hidden one, then swapped in at the vertical blank. */
    struct {
        uint32_t fb_id;
        uint32_t handle;
        uint8_t *map;
    } buf[2];
    int front;   /* index of the buffer on screen */
    int flip_ok; /* page flips with vblank events work (else the swap is a SetCrtc) */
} lcd_fb_t;

typedef struct {
    ui_state_t state;
    int progress; /* 0..100 */
    char msg[192];
    char ip[64];
    int dirty;
    int quit_requested;
    uint32_t anim_step;
} ui_model_t;

typedef struct {
    int fd;
    char buf[LINE_BUF_SIZE];
    size_t len;
} line_stream_t;

static volatile sig_atomic_t g_running = 1;

static void handle_signal(int sig) {
    (void)sig;
    g_running = 0;
}

static uint64_t monotonic_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ((uint64_t)ts.tv_sec * 1000ULL) + ((uint64_t)ts.tv_nsec / 1000000ULL);
}

/*
 * Standard 5x7 ASCII font (0x20..0x7E), 5 columns per glyph, bit 0 = top row.
 */
static const uint8_t FONT_5X7[95][5] = {
    {0x00, 0x00, 0x00, 0x00, 0x00}, /* ' ' */
    {0x00, 0x00, 0x5F, 0x00, 0x00}, /* '!' */
    {0x00, 0x07, 0x00, 0x07, 0x00}, /* '"' */
    {0x14, 0x7F, 0x14, 0x7F, 0x14}, /* '#' */
    {0x24, 0x2A, 0x7F, 0x2A, 0x12}, /* '$' */
    {0x23, 0x13, 0x08, 0x64, 0x62}, /* '%' */
    {0x36, 0x49, 0x55, 0x22, 0x50}, /* '&' */
    {0x00, 0x05, 0x03, 0x00, 0x00}, /* ''' */
    {0x00, 0x1C, 0x22, 0x41, 0x00}, /* '(' */
    {0x00, 0x41, 0x22, 0x1C, 0x00}, /* ')' */
    {0x14, 0x08, 0x3E, 0x08, 0x14}, /* '*' */
    {0x08, 0x08, 0x3E, 0x08, 0x08}, /* '+' */
    {0x00, 0x50, 0x30, 0x00, 0x00}, /* ',' */
    {0x08, 0x08, 0x08, 0x08, 0x08}, /* '-' */
    {0x00, 0x60, 0x60, 0x00, 0x00}, /* '.' */
    {0x20, 0x10, 0x08, 0x04, 0x02}, /* '/' */
    {0x3E, 0x51, 0x49, 0x45, 0x3E}, /* '0' */
    {0x00, 0x42, 0x7F, 0x40, 0x00}, /* '1' */
    {0x42, 0x61, 0x51, 0x49, 0x46}, /* '2' */
    {0x21, 0x41, 0x45, 0x4B, 0x31}, /* '3' */
    {0x18, 0x14, 0x12, 0x7F, 0x10}, /* '4' */
    {0x27, 0x45, 0x45, 0x45, 0x39}, /* '5' */
    {0x3C, 0x4A, 0x49, 0x49, 0x30}, /* '6' */
    {0x01, 0x71, 0x09, 0x05, 0x03}, /* '7' */
    {0x36, 0x49, 0x49, 0x49, 0x36}, /* '8' */
    {0x06, 0x49, 0x49, 0x29, 0x1E}, /* '9' */
    {0x00, 0x36, 0x36, 0x00, 0x00}, /* ':' */
    {0x00, 0x56, 0x36, 0x00, 0x00}, /* ';' */
    {0x08, 0x14, 0x22, 0x41, 0x00}, /* '<' */
    {0x14, 0x14, 0x14, 0x14, 0x14}, /* '=' */
    {0x00, 0x41, 0x22, 0x14, 0x08}, /* '>' */
    {0x02, 0x01, 0x51, 0x09, 0x06}, /* '?' */
    {0x32, 0x49, 0x79, 0x41, 0x3E}, /* '@' */
    {0x7E, 0x11, 0x11, 0x11, 0x7E}, /* 'A' */
    {0x7F, 0x49, 0x49, 0x49, 0x36}, /* 'B' */
    {0x3E, 0x41, 0x41, 0x41, 0x22}, /* 'C' */
    {0x7F, 0x41, 0x41, 0x22, 0x1C}, /* 'D' */
    {0x7F, 0x49, 0x49, 0x49, 0x41}, /* 'E' */
    {0x7F, 0x09, 0x09, 0x09, 0x01}, /* 'F' */
    {0x3E, 0x41, 0x49, 0x49, 0x7A}, /* 'G' */
    {0x7F, 0x08, 0x08, 0x08, 0x7F}, /* 'H' */
    {0x00, 0x41, 0x7F, 0x41, 0x00}, /* 'I' */
    {0x20, 0x40, 0x41, 0x3F, 0x01}, /* 'J' */
    {0x7F, 0x08, 0x14, 0x22, 0x41}, /* 'K' */
    {0x7F, 0x40, 0x40, 0x40, 0x40}, /* 'L' */
    {0x7F, 0x02, 0x0C, 0x02, 0x7F}, /* 'M' */
    {0x7F, 0x04, 0x08, 0x10, 0x7F}, /* 'N' */
    {0x3E, 0x41, 0x41, 0x41, 0x3E}, /* 'O' */
    {0x7F, 0x09, 0x09, 0x09, 0x06}, /* 'P' */
    {0x3E, 0x41, 0x51, 0x21, 0x5E}, /* 'Q' */
    {0x7F, 0x09, 0x19, 0x29, 0x46}, /* 'R' */
    {0x46, 0x49, 0x49, 0x49, 0x31}, /* 'S' */
    {0x01, 0x01, 0x7F, 0x01, 0x01}, /* 'T' */
    {0x3F, 0x40, 0x40, 0x40, 0x3F}, /* 'U' */
    {0x1F, 0x20, 0x40, 0x20, 0x1F}, /* 'V' */
    {0x3F, 0x40, 0x38, 0x40, 0x3F}, /* 'W' */
    {0x63, 0x14, 0x08, 0x14, 0x63}, /* 'X' */
    {0x07, 0x08, 0x70, 0x08, 0x07}, /* 'Y' */
    {0x61, 0x51, 0x49, 0x45, 0x43}, /* 'Z' */
    {0x00, 0x7F, 0x41, 0x41, 0x00}, /* '[' */
    {0x02, 0x04, 0x08, 0x10, 0x20}, /* '\' */
    {0x00, 0x41, 0x41, 0x7F, 0x00}, /* ']' */
    {0x04, 0x02, 0x01, 0x02, 0x04}, /* '^' */
    {0x40, 0x40, 0x40, 0x40, 0x40}, /* '_' */
    {0x00, 0x01, 0x02, 0x04, 0x00}, /* '`' */
    {0x20, 0x54, 0x54, 0x54, 0x78}, /* 'a' */
    {0x7F, 0x48, 0x44, 0x44, 0x38}, /* 'b' */
    {0x38, 0x44, 0x44, 0x44, 0x20}, /* 'c' */
    {0x38, 0x44, 0x44, 0x48, 0x7F}, /* 'd' */
    {0x38, 0x54, 0x54, 0x54, 0x18}, /* 'e' */
    {0x08, 0x7E, 0x09, 0x01, 0x02}, /* 'f' */
    {0x0C, 0x52, 0x52, 0x52, 0x3E}, /* 'g' */
    {0x7F, 0x08, 0x04, 0x04, 0x78}, /* 'h' */
    {0x00, 0x44, 0x7D, 0x40, 0x00}, /* 'i' */
    {0x20, 0x40, 0x44, 0x3D, 0x00}, /* 'j' */
    {0x7F, 0x10, 0x28, 0x44, 0x00}, /* 'k' */
    {0x00, 0x41, 0x7F, 0x40, 0x00}, /* 'l' */
    {0x7C, 0x04, 0x18, 0x04, 0x78}, /* 'm' */
    {0x7C, 0x08, 0x04, 0x04, 0x78}, /* 'n' */
    {0x38, 0x44, 0x44, 0x44, 0x38}, /* 'o' */
    {0x7C, 0x14, 0x14, 0x14, 0x08}, /* 'p' */
    {0x08, 0x14, 0x14, 0x18, 0x7C}, /* 'q' */
    {0x7C, 0x08, 0x04, 0x04, 0x08}, /* 'r' */
    {0x48, 0x54, 0x54, 0x54, 0x20}, /* 's' */
    {0x04, 0x3F, 0x44, 0x40, 0x20}, /* 't' */
    {0x3C, 0x40, 0x40, 0x20, 0x7C}, /* 'u' */
    {0x1C, 0x20, 0x40, 0x20, 0x1C}, /* 'v' */
    {0x3C, 0x40, 0x30, 0x40, 0x3C}, /* 'w' */
    {0x44, 0x28, 0x10, 0x28, 0x44}, /* 'x' */
    {0x0C, 0x50, 0x50, 0x50, 0x3C}, /* 'y' */
    {0x44, 0x64, 0x54, 0x4C, 0x44}, /* 'z' */
    {0x00, 0x08, 0x36, 0x41, 0x00}, /* '{' */
    {0x00, 0x00, 0x7F, 0x00, 0x00}, /* '|' */
    {0x00, 0x41, 0x36, 0x08, 0x00}, /* '}' */
    {0x08, 0x04, 0x08, 0x10, 0x08}  /* '~' */
};

/*
 * 24-step circle table (angle = i * 15 deg), scaled by 1024.
 * Avoids linking libm.so.6 while yielding smooth animation.
 */
static const int16_t COS24[24] = {
    1024,  989,  887,  724,  512,  265,
       0, -265, -512, -724, -887, -989,
   -1024, -989, -887, -724, -512, -265,
       0,  265,  512,  724,  887,  989
};
static const int16_t SIN24[24] = {
       0,  265,  512,  724,  887,  989,
    1024,  989,  887,  724,  512,  265,
       0, -265, -512, -724, -887, -989,
   -1024, -989, -887, -724, -512, -265
};

static uint32_t blend_color(uint32_t bg, uint32_t fg, uint8_t alpha) {
    uint32_t r = (((bg >> 16) & 0xFFu) * (255u - alpha) + ((fg >> 16) & 0xFFu) * alpha) / 255u;
    uint32_t g = (((bg >> 8) & 0xFFu) * (255u - alpha) + ((fg >> 8) & 0xFFu) * alpha) / 255u;
    uint32_t b = ((bg & 0xFFu) * (255u - alpha) + (fg & 0xFFu) * alpha) / 255u;
    return (r << 16) | (g << 8) | b;
}

static inline void put_pixel(lcd_fb_t *fb, int x, int y, uint32_t color) {
    if (x < 0 || x >= LCD_WIDTH || y < 0 || y >= LCD_HEIGHT) {
        return;
    }
    uint32_t *row = (uint32_t *)(fb->map + ((size_t)y * fb->pitch));
    row[x] = color;
}

static void fill_rect(lcd_fb_t *fb, int x, int y, int w, int h, uint32_t color) {
    if (w <= 0 || h <= 0) return;
    int x0 = x < 0 ? 0 : x;
    int y0 = y < 0 ? 0 : y;
    int x1 = (x + w) > LCD_WIDTH ? LCD_WIDTH : (x + w);
    int y1 = (y + h) > LCD_HEIGHT ? LCD_HEIGHT : (y + h);
    for (int py = y0; py < y1; py++) {
        uint32_t *row = (uint32_t *)(fb->map + ((size_t)py * fb->pitch));
        for (int px = x0; px < x1; px++) {
            row[px] = color;
        }
    }
}

static void draw_rect_outline(lcd_fb_t *fb, int x, int y, int w, int h, uint32_t color) {
    fill_rect(fb, x, y, w, 1, color);
    fill_rect(fb, x, y + h - 1, w, 1, color);
    fill_rect(fb, x, y, 1, h, color);
    fill_rect(fb, x + w - 1, y, 1, h, color);
}

static void fill_circle(lcd_fb_t *fb, int cx, int cy, int r, uint32_t color) {
    int r2 = r * r;
    for (int dy = -r; dy <= r; dy++) {
        for (int dx = -r; dx <= r; dx++) {
            if (dx * dx + dy * dy <= r2) {
                put_pixel(fb, cx + dx, cy + dy, color);
            }
        }
    }
}

static void draw_thick_line(lcd_fb_t *fb, int x0, int y0, int x1, int y1, int radius, uint32_t color) {
    int dx = x1 - x0;
    int dy = y1 - y0;
    int steps = (dx < 0 ? -dx : dx);
    int ady = (dy < 0 ? -dy : dy);
    if (ady > steps) steps = ady;
    if (steps == 0) {
        fill_circle(fb, x0, y0, radius, color);
        return;
    }
    for (int i = 0; i <= steps; i++) {
        int px = x0 + (dx * i) / steps;
        int py = y0 + (dy * i) / steps;
        fill_circle(fb, px, py, radius, color);
    }
}

static void draw_char(lcd_fb_t *fb, int x, int y, char c, int scale, uint32_t color) {
    if (c < 0x20 || c > 0x7E) {
        c = '?';
    }
    const uint8_t *glyph = FONT_5X7[(unsigned char)c - 0x20];
    for (int col = 0; col < 5; col++) {
        uint8_t bits = glyph[col];
        for (int row = 0; row < 7; row++) {
            if (bits & (1u << row)) {
                fill_rect(fb, x + col * scale, y + row * scale, scale, scale, color);
            }
        }
    }
}

static int text_width_px(const char *s, int scale) {
    size_t n = strlen(s);
    if (n == 0) return 0;
    return (int)(n * (6 * scale) - scale);
}

static void draw_text(lcd_fb_t *fb, int x, int y, const char *s, int scale, uint32_t color) {
    int cx = x;
    while (*s) {
        draw_char(fb, cx, y, *s, scale, color);
        cx += 6 * scale;
        s++;
    }
}

static void draw_text_centered(lcd_fb_t *fb, int y, const char *s, int scale, uint32_t color) {
    int w = text_width_px(s, scale);
    int x = (LCD_WIDTH - w) / 2;
    if (x < 2) x = 2;
    draw_text(fb, x, y, s, scale, color);
}

static void draw_text_wrapped(lcd_fb_t *fb, int x, int y, int max_w, int max_lines,
                              const char *text, int scale, uint32_t color) {
    int char_adv = 6 * scale;
    int line_h = 9 * scale;
    int max_cols = max_w / char_adv;
    if (max_cols < 4) max_cols = 4;

    const char *p = text;
    int line_idx = 0;
    while (*p && line_idx < max_lines) {
        while (*p == ' ') p++;
        if (!*p) break;

        char line[64];
        int len = 0;
        int last_space = -1;
        while (p[len] && p[len] != '\n' && len < max_cols && len < (int)sizeof(line) - 1) {
            if (p[len] == ' ') last_space = len;
            line[len] = p[len];
            len++;
        }

        if (p[len] && p[len] != '\n' && last_space > 0) {
            len = last_space;
        }
        line[len] = '\0';

        if (line_idx == max_lines - 1 && p[len] != '\0' && p[len] != '\n' && len >= 3) {
            int cut = len > max_cols - 3 ? max_cols - 3 : len;
            line[cut] = '.';
            line[cut + 1] = '.';
            line[cut + 2] = '.';
            line[cut + 3] = '\0';
        }

        int w = text_width_px(line, scale);
        int lx = x + (max_w - w) / 2;
        if (lx < x) lx = x;
        draw_text(fb, lx, y + line_idx * line_h, line, scale, color);

        p += len;
        if (*p == '\n') p++;
        line_idx++;
    }
}

static int parse_int_prefix(const char *s, const char **end_out, int *val_out) {
    while (*s == ' ' || *s == '\t') s++;
    int sign = 1;
    if (*s == '-') { sign = -1; s++; }
    else if (*s == '+') { s++; }
    if (*s < '0' || *s > '9') {
        if (end_out) *end_out = s;
        return -1;
    }
    int v = 0;
    while (*s >= '0' && *s <= '9') {
        if (v < 1000000) {
            v = v * 10 + (*s - '0');
        }
        s++;
    }
    if (end_out) *end_out = s;
    if (val_out) *val_out = sign * v;
    return 0;
}

static void wake_backlight(void) {
    int fd = open(BACKLIGHT_POWER, O_WRONLY | O_CLOEXEC);
    if (fd >= 0) {
        ssize_t n = write(fd, "0\n", 2);
        (void)n;
        close(fd);
    }

    int cur = -1;
    fd = open(BACKLIGHT_BRIGHT, O_RDONLY | O_CLOEXEC);
    if (fd >= 0) {
        char buf[16];
        ssize_t n = read(fd, buf, sizeof(buf) - 1);
        if (n > 0) {
            buf[n] = '\0';
            int parsed = -1;
            if (parse_int_prefix(buf, NULL, &parsed) == 0) {
                cur = parsed;
            }
        }
        close(fd);
    }
    if (cur >= 0 && cur < 96) {
        fd = open(BACKLIGHT_BRIGHT, O_WRONLY | O_CLOEXEC);
        if (fd >= 0) {
            ssize_t n = write(fd, "192\n", 4);
            (void)n;
            close(fd);
        }
    }
}

/* One dumb buffer, added as a framebuffer and mapped. The pitch and size are those the driver gives (the same for both). */
static int lcd_buf_create(lcd_fb_t *fb, int i) {
    struct drm_mode_create_dumb creq;
    memset(&creq, 0, sizeof(creq));
    creq.width = LCD_WIDTH;
    creq.height = LCD_HEIGHT;
    creq.bpp = 32;
    if (drmIoctl(fb->fd, DRM_IOCTL_MODE_CREATE_DUMB, &creq) < 0) return -1;
    fb->buf[i].handle = creq.handle;
    fb->pitch = creq.pitch;
    fb->size = (uint32_t)creq.size;

    struct drm_mode_destroy_dumb dreq = { .handle = creq.handle };
    if (drmModeAddFB(fb->fd, LCD_WIDTH, LCD_HEIGHT, 24, 32, fb->pitch, fb->buf[i].handle, &fb->buf[i].fb_id) < 0) {
        drmIoctl(fb->fd, DRM_IOCTL_MODE_DESTROY_DUMB, &dreq);
        fb->buf[i].handle = 0;
        return -1;
    }
    struct drm_mode_map_dumb mreq;
    memset(&mreq, 0, sizeof(mreq));
    mreq.handle = fb->buf[i].handle;
    if (drmIoctl(fb->fd, DRM_IOCTL_MODE_MAP_DUMB, &mreq) < 0) goto fail;
    void *m = mmap(NULL, fb->size, PROT_READ | PROT_WRITE, MAP_SHARED, fb->fd, mreq.offset);
    if (m == MAP_FAILED) goto fail;
    fb->buf[i].map = m;
    memset(m, 0, fb->size);
    return 0;
fail:
    drmModeRmFB(fb->fd, fb->buf[i].fb_id);
    drmIoctl(fb->fd, DRM_IOCTL_MODE_DESTROY_DUMB, &dreq);
    fb->buf[i].fb_id = 0;
    fb->buf[i].handle = 0;
    return -1;
}

static void lcd_buf_destroy_all(lcd_fb_t *fb) {
    for (int i = 0; i < 2; i++) {
        if (fb->buf[i].map) {
            munmap(fb->buf[i].map, fb->size);
            fb->buf[i].map = NULL;
        }
        if (fb->buf[i].fb_id) {
            drmModeRmFB(fb->fd, fb->buf[i].fb_id);
            fb->buf[i].fb_id = 0;
        }
        if (fb->buf[i].handle) {
            struct drm_mode_destroy_dumb dreq = { .handle = fb->buf[i].handle };
            drmIoctl(fb->fd, DRM_IOCTL_MODE_DESTROY_DUMB, &dreq);
            fb->buf[i].handle = 0;
        }
    }
}

static int lcd_fb_init(lcd_fb_t *fb, int headless) {
    memset(fb, 0, sizeof(*fb));
    fb->fd = -1;
    fb->headless = headless;

    if (headless) {
        fb->pitch = LCD_WIDTH * 4;
        fb->size = fb->pitch * LCD_HEIGHT;
        fb->map = calloc(1, fb->size);
        return fb->map ? 0 : -1;
    }

    for (int attempt = 0; attempt < 20; attempt++) {
        fb->fd = open(DRM_CARD, O_RDWR | O_CLOEXEC);
        if (fb->fd >= 0) {
            drmModeRes *res = drmModeGetResources(fb->fd);
            if (!res) {
                close(fb->fd);
                fb->fd = -1;
                return -1;
            }

            drmModeConnector *conn = NULL;
            for (int i = 0; i < res->count_connectors; i++) {
                conn = drmModeGetConnector(fb->fd, res->connectors[i]);
                if (conn && conn->connection == DRM_MODE_CONNECTED && conn->count_modes > 0) {
                    fb->conn_id = conn->connector_id;
                    fb->mode = conn->modes[0];
                    break;
                }
                if (conn) {
                    drmModeFreeConnector(conn);
                    conn = NULL;
                }
            }
            if (!conn) {
                drmModeFreeResources(res);
                close(fb->fd);
                fb->fd = -1;
                return -1;
            }

            drmModeEncoder *enc = conn->encoder_id ? drmModeGetEncoder(fb->fd, conn->encoder_id) : NULL;
            if (enc && enc->crtc_id) {
                fb->crtc_id = enc->crtc_id;
            } else if (res->count_crtcs > 0) {
                fb->crtc_id = res->crtcs[0];
            }
            if (enc) drmModeFreeEncoder(enc);
            drmModeFreeConnector(conn);
            drmModeFreeResources(res);

            int made = 0;
            for (int i = 0; i < 2; i++) {
                if (lcd_buf_create(fb, i) != 0) break;
                made++;
            }
            if (made < 2) {
                lcd_buf_destroy_all(fb);
                close(fb->fd);
                fb->fd = -1;
                return -1;
            }
            fb->front = 0;
            fb->map = fb->buf[1].map;
            fb->flip_ok = 1;

            /* Acquire CRTC master (retry briefly if previous display daemon is exiting). */
            if (drmModeSetCrtc(fb->fd, fb->crtc_id, fb->buf[0].fb_id, 0, 0, &fb->conn_id, 1, &fb->mode) == 0) {
                return 0;
            }
            if (errno != EACCES && errno != EBUSY) {
                perror("drmModeSetCrtc failed");
                return 0;
            }

            lcd_buf_destroy_all(fb);
            fb->map = NULL;
            close(fb->fd);
            fb->fd = -1;
        }
        usleep(100000);
    }

    perror("Failed to initialize DRM display");
    return -1;
}

static void flip_done(int fd, unsigned int seq, unsigned int sec, unsigned int usec, void *data) {
    (void)fd; (void)seq; (void)sec; (void)usec;
    *(int *)data = 0;
}

/* Shows the frame just drawn: the hidden buffer replaces the one on screen at the vertical blank (so the panel never scans
 * out a half-drawn frame), and the old one becomes the next to draw into. Where a page flip does not work, SetCrtc switches
 * the buffer instead (no half-drawn frame either, but no wait for the blank). */
static void lcd_fb_commit(lcd_fb_t *fb) {
    if (fb->headless || fb->fd < 0) return;
    int back = 1 - fb->front;
    int shown = 0;
    if (fb->flip_ok) {
        int pending = 1;
        if (drmModePageFlip(fb->fd, fb->crtc_id, fb->buf[back].fb_id, DRM_MODE_PAGE_FLIP_EVENT, &pending) == 0) {
            drmEventContext ev;
            memset(&ev, 0, sizeof(ev));
            ev.version = 2;
            ev.page_flip_handler = flip_done;
            uint64_t deadline = monotonic_ms() + 200;
            while (pending && monotonic_ms() < deadline) {
                struct pollfd pfd = { .fd = fb->fd, .events = POLLIN };
                if (poll(&pfd, 1, 50) > 0) drmHandleEvent(fb->fd, &ev);
            }
            if (pending) {
                fprintf(stderr, "recovery_lcd: no page-flip event, using SetCrtc\n");
                fb->flip_ok = 0;
            }
            shown = 1;
        } else {
            fprintf(stderr, "recovery_lcd: page flip failed (%s), using SetCrtc\n", strerror(errno));
            fb->flip_ok = 0;
        }
    }
    if (!shown && drmModeSetCrtc(fb->fd, fb->crtc_id, fb->buf[back].fb_id, 0, 0, &fb->conn_id, 1, &fb->mode) < 0) {
        return; /* still showing the old frame: draw the next one into the same buffer */
    }
    fb->front = back;
    fb->map = fb->buf[1 - back].map;
}

static void lcd_fb_cleanup(lcd_fb_t *fb) {
    if (fb->headless) {
        free(fb->map);
        fb->map = NULL;
        return;
    }
    fb->map = NULL;
    if (fb->fd >= 0) {
        lcd_buf_destroy_all(fb);
        close(fb->fd);
        fb->fd = -1;
    }
}

static void render_spinner(lcd_fb_t *fb, int cx, int cy, int radius, uint32_t step, uint32_t accent) {
    const int dots = 12;
    for (int i = 0; i < dots; i++) {
        uint32_t idx = ((step + (uint32_t)i * 2u) % 24u);
        int px = cx + (radius * COS24[idx]) / 1024;
        int py = cy + (radius * SIN24[idx]) / 1024;
        uint8_t alpha = (uint8_t)(30 + (i * 225) / (dots - 1));
        int dot_r = (i >= dots - 3) ? 3 : 2;
        fill_circle(fb, px, py, dot_r, blend_color(COL_BG, accent, alpha));
    }
}

static void render_failure_badge(lcd_fb_t *fb, int cx, int cy) {
    fill_circle(fb, cx, cy, 26, COL_ACCENT_RED_DARK);
    for (int a = 0; a < 24; a++) {
        int px = cx + (26 * COS24[a]) / 1024;
        int py = cy + (26 * SIN24[a]) / 1024;
        fill_circle(fb, px, py, 1, COL_ACCENT_RED);
    }
    draw_thick_line(fb, cx - 10, cy - 10, cx + 10, cy + 10, 2, COL_TEXT_PRIMARY);
    draw_thick_line(fb, cx - 10, cy + 10, cx + 10, cy - 10, 2, COL_TEXT_PRIMARY);
}

static void render_recovery_badge(lcd_fb_t *fb, int cx, int cy, uint32_t step) {
    uint8_t pulse = (uint8_t)(120 + ((step % 12u < 6u) ? (step % 6u) * 22u : (5u - (step % 6u)) * 22u));
    uint32_t ring = blend_color(COL_BG, COL_ACCENT_LIGHT, pulse);
    for (int a = 0; a < 24; a++) {
        int px = cx + (26 * COS24[a]) / 1024;
        int py = cy + (26 * SIN24[a]) / 1024;
        fill_circle(fb, px, py, 2, ring);
    }
    draw_text_centered(fb, cy - 7, "REC", 2, COL_TEXT_PRIMARY);
}

static void render_ui(lcd_fb_t *fb, const ui_model_t *m) {
    /* Clear background */
    for (uint32_t y = 0; y < LCD_HEIGHT; y++) {
        uint32_t *row = (uint32_t *)(fb->map + ((size_t)y * fb->pitch));
        for (uint32_t x = 0; x < LCD_WIDTH; x++) {
            row[x] = COL_BG;
        }
    }

    uint32_t header_bg = COL_HEADER_UPDATE;
    uint32_t accent = COL_ACCENT_BLUE;
    const char *title = "SYSTEM UPDATE";

    switch (m->state) {
        case UI_STATE_UPDATING:
            header_bg = COL_HEADER_UPDATE;
            accent = COL_ACCENT_LIGHT;
            title = "SYSTEM UPDATE";
            break;
        case UI_STATE_VERIFYING:
            header_bg = COL_HEADER_UPDATE;
            accent = COL_ACCENT_GREEN_LT;
            title = "VERIFYING";
            break;
        case UI_STATE_RESTARTING:
            header_bg = COL_HEADER_UPDATE;
            accent = COL_ACCENT_GREEN_LT;
            title = "RESTARTING";
            break;
        case UI_STATE_RECOVERY:
            header_bg = COL_HEADER_RECOV;
            accent = COL_ACCENT_LIGHT;
            title = "RECOVERY MODE";
            break;
        case UI_STATE_FAILED:
            header_bg = COL_HEADER_FAIL;
            accent = COL_ACCENT_RED;
            title = "UPDATE FAILED";
            break;
        case UI_STATE_ERASING:
            header_bg = COL_HEADER_FAIL;
            accent = COL_ACCENT_RED;
            title = "FACTORY RESET";
            break;
        case UI_STATE_RESTORING:
            header_bg = COL_HEADER_UPDATE;
            accent = COL_ACCENT_LIGHT;
            title = "SETTINGS RESTORE";
            break;
    }

    /* Header banner */
    fill_rect(fb, 0, 0, LCD_WIDTH, 42, header_bg);
    fill_rect(fb, 0, 40, LCD_WIDTH, 2, accent);
    draw_text_centered(fb, 6, "MIXPAD D1", 1, COL_TEXT_MUTED);
    draw_text_centered(fb, 20, title, 1, COL_TEXT_PRIMARY);

    /* Center visual (y = 56..136) */
    const int cx = LCD_WIDTH / 2;
    const int cy = 94;
    if (m->state == UI_STATE_FAILED) {
        render_failure_badge(fb, cx, cy);
    } else if (m->state == UI_STATE_RECOVERY) {
        render_recovery_badge(fb, cx, cy, m->anim_step);
    } else {
        render_spinner(fb, cx, cy, 26, m->anim_step, accent);
        if (m->state == UI_STATE_UPDATING) {
            char pct[16];
            snprintf(pct, sizeof(pct), "%d%%", m->progress);
            draw_text_centered(fb, cy - 3, pct, 1, COL_TEXT_PRIMARY);
        }
    }

    /* Progress bar (y = 142..158) */
    const int bar_x = 14;
    const int bar_y = 142;
    const int bar_w = LCD_WIDTH - 28;
    const int bar_h = 14;
    if (m->state == UI_STATE_UPDATING || m->state == UI_STATE_VERIFYING || m->state == UI_STATE_RESTARTING ||
        m->state == UI_STATE_ERASING || m->state == UI_STATE_RESTORING) {
        fill_rect(fb, bar_x, bar_y, bar_w, bar_h, COL_TRACK_BG);
        draw_rect_outline(fb, bar_x, bar_y, bar_w, bar_h, COL_TRACK_BORDER);
        if (m->state == UI_STATE_UPDATING) {
            int p = m->progress;
            if (p < 0) p = 0;
            if (p > 100) p = 100;
            int fill_w = ((bar_w - 4) * p) / 100;
            if (fill_w > 0) {
                fill_rect(fb, bar_x + 2, bar_y + 2, fill_w, bar_h - 4, COL_ACCENT_BLUE);
            }
        } else {
            int seg_w = 38;
            int travel = (bar_w - 4) - seg_w;
            int phase = (int)(m->anim_step % 24u);
            int pos = phase <= 12 ? (travel * phase) / 12 : (travel * (24 - phase)) / 12;
            fill_rect(fb, bar_x + 2 + pos, bar_y + 2, seg_w, bar_h - 4,
                      m->state == UI_STATE_ERASING ? COL_ACCENT_RED
                      : m->state == UI_STATE_RESTORING ? COL_ACCENT_BLUE : COL_ACCENT_GREEN);
        }
    } else if (m->state == UI_STATE_FAILED) {
        fill_rect(fb, bar_x, bar_y + 4, bar_w, 4, COL_ACCENT_RED);
    } else {
        fill_rect(fb, bar_x, bar_y + 4, bar_w, 4, COL_ACCENT_BLUE);
    }

    /* Status / error card (y = 170..252) */
    fill_rect(fb, 8, 170, LCD_WIDTH - 16, 82, COL_CARD_BG);
    draw_rect_outline(fb, 8, 170, LCD_WIDTH - 16, 82,
                      m->state == UI_STATE_FAILED ? COL_ACCENT_RED_DARK : COL_CARD_BORDER);

    const char *fallback_msg = "Installing firmware...";
    if (m->state == UI_STATE_VERIFYING) fallback_msg = "Verifying package...";
    else if (m->state == UI_STATE_RESTARTING) fallback_msg = "Restarting services...";
    else if (m->state == UI_STATE_RECOVERY) fallback_msg = "Open web recovery UI to upload firmware.";
    else if (m->state == UI_STATE_FAILED) fallback_msg = "Update aborted. Upload package to recover.";
    else if (m->state == UI_STATE_ERASING) fallback_msg = "Erasing the settings. The device restarts when done.";
    else if (m->state == UI_STATE_RESTORING) fallback_msg = "Restoring the settings. The device restarts when done.";

    const char *msg_to_draw = m->msg[0] ? m->msg : fallback_msg;
    draw_text_wrapped(fb, 14, 178, LCD_WIDTH - 28, 7, msg_to_draw, 1, COL_TEXT_PRIMARY);

    /* Footer: IP / URL and hardware failsafe hint. While something is being written, power must not be cut. */
    const int busy = m->state != UI_STATE_RECOVERY && m->state != UI_STATE_FAILED;
    if (m->ip[0]) {
        char url[96];
        if (strncmp(m->ip, "http://", 7) == 0 || strncmp(m->ip, "https://", 8) == 0) {
            snprintf(url, sizeof(url), "%s", m->ip);
        } else if (strchr(m->ip, ':') != NULL) {
            snprintf(url, sizeof(url), "http://%s", m->ip);
        } else {
            snprintf(url, sizeof(url), "http://%s:8080", m->ip);
        }
        if (busy) {
            draw_text_centered(fb, 260, "DO NOT CUT POWER", 1, COL_ACCENT_AMBER);
        } else {
            draw_text_centered(fb, 260, "WEB RECOVERY UI", 1, COL_TEXT_MUTED);
        }
        draw_text_centered(fb, 272, url, 1, COL_ACCENT_LIGHT);
        if (strcmp(m->ip, "10.201.126.1") == 0) {
            draw_text_centered(fb, 284, "SETUP HOTSPOT", 1, COL_TEXT_MUTED);
        }
    } else if (m->state == UI_STATE_RECOVERY || m->state == UI_STATE_FAILED) {
        draw_text_centered(fb, 264, "HTTP PORT 8080", 1, COL_ACCENT_LIGHT);
        draw_text_centered(fb, 276, "UPLOAD PACKAGE VIA WEB", 1, COL_TEXT_MUTED);
    } else {
        draw_text_centered(fb, 268, "DO NOT CUT POWER", 1, COL_ACCENT_AMBER);
    }

    /* The 30-second hold daemon is not running yet while the settings are erased or restored. */
    if (m->state != UI_STATE_ERASING && m->state != UI_STATE_RESTORING) draw_text_centered(fb, 304, "HOLD BTN 30S: REBOOT", 1, COL_TEXT_MUTED);
}

/* ---- The button held during boot ---- */

static void clear_screen(lcd_fb_t *fb) {
    for (uint32_t y = 0; y < LCD_HEIGHT; y++) {
        uint32_t *row = (uint32_t *)(fb->map + ((size_t)y * fb->pitch));
        for (uint32_t x = 0; x < LCD_WIDTH; x++) row[x] = COL_BG;
    }
}

/* One screen of the gate. final_msg, when set, replaces the instructions (the result, shown briefly). */
static void render_gate(lcd_fb_t *fb, uint64_t held_ms, uint32_t step, const char *final_msg) {
    gate_phase_t phase = gate_phase(held_ms);
    int reset_side = phase != GATE_PHASE_RECOVERY;
    clear_screen(fb);

    fill_rect(fb, 0, 0, LCD_WIDTH, 42, reset_side ? COL_HEADER_FAIL : COL_HEADER_RECOV);
    fill_rect(fb, 0, 40, LCD_WIDTH, 2, reset_side ? COL_ACCENT_RED : COL_ACCENT_LIGHT);
    draw_text_centered(fb, 6, "MIXPAD D1", 1, COL_TEXT_MUTED);
    draw_text_centered(fb, 20, reset_side ? "FACTORY RESET" : "BUTTON HELD", 1, COL_TEXT_PRIMARY);

    const int cx = LCD_WIDTH / 2, cy = 94;
    const int bar_x = 14, bar_y = 142, bar_w = LCD_WIDTH - 28, bar_h = 14;
    char text[160];
    switch (phase) {
    case GATE_PHASE_RECOVERY: {
        render_recovery_badge(fb, cx, cy, step);
        int fill = (int)(((uint64_t)(bar_w - 4) * held_ms) / GATE_RECOVERY_UNTIL_MS);
        fill_rect(fb, bar_x, bar_y, bar_w, bar_h, COL_TRACK_BG);
        draw_rect_outline(fb, bar_x, bar_y, bar_w, bar_h, COL_TRACK_BORDER);
        fill_rect(fb, bar_x + 2, bar_y + 2, fill, bar_h - 4, COL_ACCENT_BLUE);
        snprintf(text, sizeof(text), "Release now to start in Recovery Mode.\nKeep holding to erase this device.");
        break;
    }
    case GATE_PHASE_COUNTDOWN: {
        unsigned left = gate_countdown_s(held_ms);
        for (int a = 0; a < 24; a++) {
            fill_circle(fb, cx + (30 * COS24[a]) / 1024, cy + (30 * SIN24[a]) / 1024, 2, COL_ACCENT_RED);
        }
        char num[8];
        snprintf(num, sizeof(num), "%u", left);
        draw_text_centered(fb, cy - 14, num, 4, COL_TEXT_PRIMARY);
        uint64_t into = held_ms - GATE_RECOVERY_UNTIL_MS;
        int fill = (int)(((uint64_t)(bar_w - 4) * into) / (GATE_ARMED_FROM_MS - GATE_RECOVERY_UNTIL_MS));
        fill_rect(fb, bar_x, bar_y, bar_w, bar_h, COL_TRACK_BG);
        draw_rect_outline(fb, bar_x, bar_y, bar_w, bar_h, COL_ACCENT_RED_DARK);
        fill_rect(fb, bar_x + 2, bar_y + 2, fill, bar_h - 4, COL_ACCENT_RED);
        snprintf(text, sizeof(text), "Factory reset in %u s.\nRelease the button to cancel.", left);
        break;
    }
    case GATE_PHASE_ARMED:
        fill_circle(fb, cx, cy, 36, COL_ACCENT_RED_DARK);
        draw_text_centered(fb, cy - 7, "ERASE", 2, COL_TEXT_PRIMARY);
        fill_rect(fb, bar_x, bar_y + 4, bar_w, 4, COL_ACCENT_RED);
        snprintf(text, sizeof(text), "Release the button to erase this device: settings, pairings and Wi-Fi.");
        break;
    case GATE_PHASE_STUCK:
    default:
        render_failure_badge(fb, cx, cy);
        snprintf(text, sizeof(text), "Button stuck? Factory reset cancelled. Starting normally.");
        break;
    }

    fill_rect(fb, 8, 170, LCD_WIDTH - 16, 82, COL_CARD_BG);
    draw_rect_outline(fb, 8, 170, LCD_WIDTH - 16, 82, reset_side ? COL_ACCENT_RED_DARK : COL_CARD_BORDER);
    draw_text_wrapped(fb, 14, 178, LCD_WIDTH - 28, 7, final_msg ? final_msg : text, 1, COL_TEXT_PRIMARY);

    /* Holding the button 5 s toggles the microphone privacy latch in hardware; no software can stop it. */
    if (reset_side) {
        draw_text_centered(fb, 262, "THE RED LIGHT MAY HAVE", 1, COL_TEXT_MUTED);
        draw_text_centered(fb, 274, "CHANGED: HOLD THE BUTTON", 1, COL_TEXT_MUTED);
        draw_text_centered(fb, 286, "5 S AFTER START-UP", 1, COL_TEXT_MUTED);
    }
}

static int key_bit(const unsigned long *bits, int code) {
    return (int)((bits[code / (8 * sizeof(long))] >> (code % (8 * sizeof(long)))) & 1);
}

/* Opens the input devices that have the front button (KEY_F2 on gpio_keys), not the touchscreen. */
static int open_buttons(int *fds, int max) {
    int n = 0;
    for (int i = 0; i < 32 && n < max; i++) {
        char path[48];
        snprintf(path, sizeof(path), "/dev/input/event%d", i);
        int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0) continue;
        unsigned long keys[KEY_MAX / (8 * sizeof(long)) + 1];
        char name[96] = "";
        memset(keys, 0, sizeof(keys));
        ioctl(fd, EVIOCGNAME(sizeof(name) - 1), name);
        if (ioctl(fd, EVIOCGBIT(EV_KEY, sizeof(keys)), keys) < 0 || !key_bit(keys, KEY_F2) ||
            strcasestr(name, "touch") || strcasestr(name, "fts_ts")) {
            close(fd);
            continue;
        }
        fds[n++] = fd;
    }
    return n;
}

/* 1 if the button is down, 0 if up, -1 if its state cannot be read. */
static int button_down(const int *fds, int n) {
    int known = 0;
    for (int i = 0; i < n; i++) {
        unsigned long state[KEY_MAX / (8 * sizeof(long)) + 1];
        memset(state, 0, sizeof(state));
        if (ioctl(fds[i], EVIOCGKEY(sizeof(state)), state) < 0) continue;
        known = 1;
        if (key_bit(state, KEY_F2)) return 1;
    }
    return known ? 0 : -1;
}

/* The key state is polled, not read from events: a lost event cannot confirm a reset. A state that
 * cannot be read counts as still held, which can only end in "stuck, cancelled". */
static int run_boot_gate(void) {
    int fds[4];
    int n = open_buttons(fds, 4);
    if (n == 0 || button_down(fds, n) != 1) {
        for (int i = 0; i < n; i++) close(fds[i]);
        return GATE_EXIT_NORMAL;
    }

    lcd_fb_t fb;
    if (lcd_fb_init(&fb, 0) != 0) {
        /* No screen: the owner could not see what a release means, so nothing happens. */
        for (int i = 0; i < n; i++) close(fds[i]);
        return GATE_EXIT_NORMAL;
    }
    wake_backlight();

    gate_result_t result = GATE_NORMAL;
    uint64_t start = monotonic_ms(), held = 0, last_frame = 0;
    uint32_t step = 0;
    int first = 1;
    while (g_running) {
        held = monotonic_ms() - start;
        int down = button_down(fds, n);
        if (down == 0) {
            result = gate_on_release(held);
            break;
        }
        result = gate_on_hold(held);
        if (result != GATE_WAIT) break;
        if (first || held - last_frame >= FRAME_INTERVAL_MS) {
            render_gate(&fb, held, step++, NULL);
            lcd_fb_commit(&fb);
            last_frame = held;
            first = 0;
        }
        usleep(30000);
    }
    if (!g_running || result == GATE_WAIT) result = GATE_NORMAL;

    const char *final_msg = result == GATE_RECOVERY ? "Starting in Recovery Mode..."
                          : result == GATE_RESET    ? "Factory reset confirmed. Erasing..."
                          : gate_phase(held) == GATE_PHASE_STUCK ? NULL
                                                    : "Cancelled. Starting normally...";
    render_gate(&fb, held, step, final_msg);
    lcd_fb_commit(&fb);
    sleep(1);

    lcd_fb_cleanup(&fb);
    for (int i = 0; i < n; i++) close(fds[i]);
    return result == GATE_NORMAL ? GATE_EXIT_CANCELLED : gate_exit_code(result);
}

static void trim_crlf(char *s) {
    size_t n = strlen(s);
    while (n > 0 && (s[n - 1] == '\n' || s[n - 1] == '\r' || s[n - 1] == ' ' || s[n - 1] == '\t')) {
        s[--n] = '\0';
    }
}

static void set_msg(ui_model_t *m, const char *msg) {
    if (!msg) return;
    while (*msg == ' ' || *msg == '\t') msg++;
    snprintf(m->msg, sizeof(m->msg), "%s", msg);
}

static int parse_state_name(const char *name, ui_state_t *out) {
    if (strcasecmp(name, "UPDATING") == 0) { *out = UI_STATE_UPDATING; return 0; }
    if (strcasecmp(name, "VERIFYING") == 0) { *out = UI_STATE_VERIFYING; return 0; }
    if (strcasecmp(name, "RESTARTING") == 0) { *out = UI_STATE_RESTARTING; return 0; }
    if (strcasecmp(name, "RECOVERY") == 0) { *out = UI_STATE_RECOVERY; return 0; }
    if (strcasecmp(name, "FAILED") == 0) { *out = UI_STATE_FAILED; return 0; }
    if (strcasecmp(name, "ERASING") == 0) { *out = UI_STATE_ERASING; return 0; }
    if (strcasecmp(name, "RESTORING") == 0) { *out = UI_STATE_RESTORING; return 0; }
    return -1;
}

static void process_command_line(ui_model_t *m, char *line) {
    trim_crlf(line);
    char *p = line;
    while (*p == ' ' || *p == '\t') p++;
    if (*p == '\0' || *p == '#') {
        return;
    }

    if (strcasecmp(p, "QUIT") == 0) {
        m->quit_requested = 1;
        return;
    }

    if (strncasecmp(p, "STATE ", 6) == 0 || strcasecmp(p, "STATE") == 0) {
        char *arg = p + 5;
        while (*arg == ' ' || *arg == '\t') arg++;
        char *space = strpbrk(arg, " \t");
        char state_tok[32];
        if (space) {
            size_t len = (size_t)(space - arg);
            if (len >= sizeof(state_tok)) len = sizeof(state_tok) - 1;
            memcpy(state_tok, arg, len);
            state_tok[len] = '\0';
        } else {
            snprintf(state_tok, sizeof(state_tok), "%s", arg);
        }
        ui_state_t next;
        if (parse_state_name(state_tok, &next) == 0) {
            m->state = next;
            if (space) {
                set_msg(m, space + 1);
            }
            m->dirty = 1;
        }
        return;
    }

    if (strncasecmp(p, "PROGRESS ", 9) == 0) {
        char *arg = p + 9;
        const char *end = NULL;
        int pct = 0;
        if (parse_int_prefix(arg, &end, &pct) == 0) {
            if (pct < 0) pct = 0;
            if (pct > 100) pct = 100;
            m->state = UI_STATE_UPDATING;
            m->progress = pct;
            if (*end) {
                set_msg(m, end);
            }
            m->dirty = 1;
        }
        return;
    }

    if (strncasecmp(p, "ERROR ", 6) == 0 || strcasecmp(p, "ERROR") == 0) {
        m->state = UI_STATE_FAILED;
        set_msg(m, p + 5);
        m->dirty = 1;
        return;
    }

    if (strncasecmp(p, "IP ", 3) == 0 || strcasecmp(p, "IP") == 0) {
        char *arg = p + 2;
        while (*arg == ' ' || *arg == '\t') arg++;
        if (strcasecmp(arg, "none") == 0 || strcmp(arg, "-") == 0) {
            m->ip[0] = '\0';
        } else {
            snprintf(m->ip, sizeof(m->ip), "%s", arg);
        }
        m->dirty = 1;
        return;
    }
}

static int setup_unix_socket(const char *sock_path) {
    if (!sock_path || !*sock_path) return -1;
    unlink(sock_path);

    int sfd = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    if (sfd < 0) {
        perror("socket");
        return -1;
    }

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    if (strlen(sock_path) >= sizeof(addr.sun_path)) {
        close(sfd);
        return -1;
    }
    snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", sock_path);

    if (bind(sfd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        perror("bind");
        close(sfd);
        return -1;
    }
    chmod(sock_path, 0666);

    if (listen(sfd, 8) < 0) {
        perror("listen");
        close(sfd);
        unlink(sock_path);
        return -1;
    }
    return sfd;
}

/* Reads available bytes from a line stream and dispatches complete lines.
 * Returns 0 if still open, -1 on EOF or fatal read error. */
static int pump_line_stream(line_stream_t *ls, ui_model_t *m) {
    char tmp[LINE_BUF_SIZE];
    for (;;) {
        ssize_t n = read(ls->fd, tmp, sizeof(tmp));
        if (n < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                return 0;
            }
            if (errno == EINTR) continue;
            return -1;
        }
        if (n == 0) {
            if (ls->len > 0) {
                ls->buf[ls->len] = '\0';
                process_command_line(m, ls->buf);
                ls->len = 0;
            }
            return -1;
        }
        for (ssize_t i = 0; i < n; i++) {
            char ch = tmp[i];
            if (ch == '\n') {
                ls->buf[ls->len] = '\0';
                process_command_line(m, ls->buf);
                ls->len = 0;
            } else if (ls->len < sizeof(ls->buf) - 1) {
                ls->buf[ls->len++] = ch;
            }
        }
    }
}

static int write_ppm(const char *path, const lcd_fb_t *fb) {
    FILE *f = fopen(path, "wb");
    if (!f) return -1;
    fprintf(f, "P6\n%d %d\n255\n", LCD_WIDTH, LCD_HEIGHT);
    for (int y = 0; y < LCD_HEIGHT; y++) {
        const uint32_t *row = (const uint32_t *)(fb->map + ((size_t)y * fb->pitch));
        for (int x = 0; x < LCD_WIDTH; x++) {
            uint32_t px = row[x];
            uint8_t rgb[3] = {
                (uint8_t)((px >> 16) & 0xFFu),
                (uint8_t)((px >> 8) & 0xFFu),
                (uint8_t)(px & 0xFFu)
            };
            if (fwrite(rgb, 1, 3, f) != 3) {
                fclose(f);
                return -1;
            }
        }
    }
    fclose(f);
    return 0;
}

static void print_usage(const char *prog) {
    fprintf(stderr,
            "Usage: %s [options]\n"
            "  --version               Print version and exit\n"
            "  --state STATE           Initial state (UPDATING|VERIFYING|RESTARTING|RECOVERY|FAILED|ERASING|RESTORING)\n"
            "  --progress N            Initial progress (0..100)\n"
            "  --msg TEXT              Initial status or error message\n"
            "  --ip ADDR               Initial recovery IP or URL\n"
            "  --sock PATH             Unix control socket path (default %s; empty disables)\n"
            "  --no-stdin              Do not read commands from stdin\n"
            "  --headless              Render into RAM instead of opening %s\n"
            "  --dump-ppm PATH         Render initial frame (plus stdin if enabled) and write PPM then exit\n"
            "  --boot-gate             The button held during boot: exit 0 (not held), 10 (Recovery Mode), 11\n"
            "                          (factory reset) or 12 (held, then cancelled); returns at once when it is up\n"
            "  --gate-preview MS       With --dump-ppm: render the gate's screen after MS of holding\n",
            prog, DEFAULT_SOCK_PATH, DRM_CARD);
}

int main(int argc, char **argv) {
    ui_model_t model;
    memset(&model, 0, sizeof(model));
    model.state = UI_STATE_UPDATING;
    model.progress = 0;
    model.dirty = 1;

    const char *sock_path = DEFAULT_SOCK_PATH;
    const char *dump_ppm = NULL;
    int use_stdin = 1;
    int headless = 0;
    int boot_gate = 0;
    long gate_preview = -1;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--version") == 0) {
            printf("mixpad_recovery_lcd %s\n", MIXPAD_VERSION);
            return 0;
        } else if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            print_usage(argv[0]);
            return 0;
        } else if (strcmp(argv[i], "--state") == 0 && i + 1 < argc) {
            if (parse_state_name(argv[++i], &model.state) != 0) {
                fprintf(stderr, "Invalid state: %s\n", argv[i]);
                return 2;
            }
        } else if (strcmp(argv[i], "--progress") == 0 && i + 1 < argc) {
            int p = 0;
            if (parse_int_prefix(argv[++i], NULL, &p) != 0) {
                fprintf(stderr, "Invalid progress: %s\n", argv[i]);
                return 2;
            }
            if (p < 0) p = 0;
            if (p > 100) p = 100;
            model.progress = p;
        } else if (strcmp(argv[i], "--msg") == 0 && i + 1 < argc) {
            set_msg(&model, argv[++i]);
        } else if (strcmp(argv[i], "--ip") == 0 && i + 1 < argc) {
            snprintf(model.ip, sizeof(model.ip), "%s", argv[++i]);
        } else if (strcmp(argv[i], "--sock") == 0 && i + 1 < argc) {
            sock_path = argv[++i];
        } else if (strcmp(argv[i], "--no-stdin") == 0) {
            use_stdin = 0;
        } else if (strcmp(argv[i], "--headless") == 0) {
            headless = 1;
        } else if (strcmp(argv[i], "--dump-ppm") == 0 && i + 1 < argc) {
            dump_ppm = argv[++i];
            headless = 1;
        } else if (strcmp(argv[i], "--boot-gate") == 0) {
            boot_gate = 1;
        } else if (strcmp(argv[i], "--gate-preview") == 0 && i + 1 < argc) {
            gate_preview = strtol(argv[++i], NULL, 10);
        } else {
            fprintf(stderr, "Unknown argument: %s\n", argv[i]);
            print_usage(argv[0]);
            return 2;
        }
    }

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = handle_signal;
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    if (boot_gate) {
        return run_boot_gate();
    }

    lcd_fb_t fb;
    if (lcd_fb_init(&fb, headless) != 0) {
        return 1;
    }
    if (!headless) {
        wake_backlight();
    }

    if (dump_ppm) {
        if (use_stdin) {
            char line[LINE_BUF_SIZE];
            while (fgets(line, sizeof(line), stdin) != NULL) {
                process_command_line(&model, line);
                if (model.quit_requested) break;
            }
        }
        if (gate_preview >= 0) {
            render_gate(&fb, (uint64_t)gate_preview, 3, model.msg[0] ? model.msg : NULL);
        } else {
            render_ui(&fb, &model);
        }
        int rc = write_ppm(dump_ppm, &fb);
        lcd_fb_cleanup(&fb);
        return rc == 0 ? 0 : 1;
    }

    int listen_fd = setup_unix_socket(sock_path);

    line_stream_t stdin_stream;
    memset(&stdin_stream, 0, sizeof(stdin_stream));
    stdin_stream.fd = -1;
    if (use_stdin) {
        int flags = fcntl(STDIN_FILENO, F_GETFL, 0);
        if (flags >= 0 && fcntl(STDIN_FILENO, F_SETFL, flags | O_NONBLOCK) == 0) {
            stdin_stream.fd = STDIN_FILENO;
        }
    }

    line_stream_t clients[MAX_CLIENTS];
    for (int i = 0; i < MAX_CLIENTS; i++) {
        memset(&clients[i], 0, sizeof(clients[i]));
        clients[i].fd = -1;
    }

    uint64_t next_frame_ms = monotonic_ms();

    while (g_running && !model.quit_requested) {
        uint64_t now = monotonic_ms();
        if (now >= next_frame_ms || model.dirty) {
            render_ui(&fb, &model);
            lcd_fb_commit(&fb);
            model.dirty = 0;
            if (now >= next_frame_ms) {
                model.anim_step++;
                next_frame_ms = now + FRAME_INTERVAL_MS;
            }
        }

        int timeout_ms = 50;
        if (next_frame_ms > now) {
            uint64_t rem = next_frame_ms - now;
            timeout_ms = rem > 50 ? 50 : (int)rem;
        } else {
            timeout_ms = 0;
        }

        struct pollfd pfds[2 + MAX_CLIENTS];
        int pfd_client_idx[2 + MAX_CLIENTS];
        nfds_t nfds = 0;

        if (stdin_stream.fd >= 0) {
            pfds[nfds].fd = stdin_stream.fd;
            pfds[nfds].events = POLLIN;
            pfd_client_idx[nfds] = -2;
            nfds++;
        }
        if (listen_fd >= 0) {
            pfds[nfds].fd = listen_fd;
            pfds[nfds].events = POLLIN;
            pfd_client_idx[nfds] = -1;
            nfds++;
        }
        for (int i = 0; i < MAX_CLIENTS; i++) {
            if (clients[i].fd >= 0) {
                pfds[nfds].fd = clients[i].fd;
                pfds[nfds].events = POLLIN;
                pfd_client_idx[nfds] = i;
                nfds++;
            }
        }

        if (nfds == 0) {
            usleep((useconds_t)timeout_ms * 1000u);
            continue;
        }

        int pr = poll(pfds, nfds, timeout_ms);
        if (pr <= 0) {
            continue;
        }

        for (nfds_t i = 0; i < nfds; i++) {
            if (!(pfds[i].revents & (POLLIN | POLLHUP | POLLERR))) {
                continue;
            }
            int tag = pfd_client_idx[i];
            if (tag == -2) {
                if (pump_line_stream(&stdin_stream, &model) < 0) {
                    /* Keep running on the socket if stdin hit EOF (e.g. /dev/null). */
                    stdin_stream.fd = -1;
                }
            } else if (tag == -1) {
                for (;;) {
                    int cfd = accept4(listen_fd, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);
                    if (cfd < 0) {
                        break;
                    }
                    int slot = -1;
                    for (int c = 0; c < MAX_CLIENTS; c++) {
                        if (clients[c].fd < 0) {
                            slot = c;
                            break;
                        }
                    }
                    if (slot >= 0) {
                        clients[slot].fd = cfd;
                        clients[slot].len = 0;
                    } else {
                        close(cfd);
                    }
                }
            } else {
                if (pump_line_stream(&clients[tag], &model) < 0) {
                    close(clients[tag].fd);
                    clients[tag].fd = -1;
                    clients[tag].len = 0;
                }
            }
        }
    }

    for (int i = 0; i < MAX_CLIENTS; i++) {
        if (clients[i].fd >= 0) close(clients[i].fd);
    }
    if (listen_fd >= 0) close(listen_fd);
    if (sock_path && *sock_path) unlink(sock_path);
    lcd_fb_cleanup(&fb);
    return 0;
}
