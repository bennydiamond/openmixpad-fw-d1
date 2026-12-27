/* See setup_names.h. */
#include "setup_names.h"

#include <stdio.h>
#include <string.h>

#include "../../recovery/font5x7.h"

/* The boxes make_recovery_image.py leaves empty (SSID_BOX and IMPROV_BOX there). */
#define IMG_WIDTH    170
#define SSID_TOP     57
#define IMPROV_TOP   148
#define BOX_H        22
#define TEXT_X       16
#define GLYPH_H      7
#define CHAR_W       6
#define LINE_GAP     3
#define SSID_COLOR   0x00FFCC00u
#define IMPROV_COLOR 0x0064B4FFu

void setup_name_read(const char *state_file, const char *key, char out[SETUP_NAME_MAX + 1]) {
    size_t key_len = strlen(key);
    char line[256];
    FILE *f = fopen(state_file, "r");
    if (!f) return;
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, key, key_len) != 0 || line[key_len] != '=') continue;
        char *name = line + key_len + 1;
        name[strcspn(name, "\r\n")] = '\0';
        if (*name) snprintf(out, SETUP_NAME_MAX + 1, "%.*s", SETUP_NAME_MAX, name);
        break;
    }
    fclose(f);
}

size_t setup_name_split(const char *name) {
    size_t len = strlen(name);
    if (len <= SETUP_LINE_CHARS) return len;
    /* Not so early that the rest would not fit on the second line. */
    for (size_t i = SETUP_LINE_CHARS; i > 0 && len - i <= SETUP_LINE_CHARS; i--) {
        if (name[i] == '-' || name[i - 1] == '-' || name[i - 1] == ' ') return i;
    }
    return SETUP_LINE_CHARS;
}

static void draw_line(uint32_t *img, int y, const char *s, size_t len, uint32_t color) {
    if (len > SETUP_LINE_CHARS) len = SETUP_LINE_CHARS;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        const uint8_t *glyph = FONT_5X7[(c < 0x20 || c > 0x7E ? '?' : c) - 0x20];
        for (int col = 0; col < 5; col++) {
            for (int row = 0; row < GLYPH_H; row++) {
                if (glyph[col] & (1u << row)) img[(y + row) * IMG_WIDTH + TEXT_X + (int)i * CHAR_W + col] = color;
            }
        }
    }
}

static void draw_name(uint32_t *img, int box_top, const char *name, uint32_t color) {
    size_t len = strlen(name), first = setup_name_split(name);
    int text_h = first < len ? 2 * GLYPH_H + LINE_GAP : GLYPH_H;
    int y = box_top + (BOX_H - text_h) / 2;
    draw_line(img, y, name, first, color);
    if (first < len) draw_line(img, y + GLYPH_H + LINE_GAP, name + first, len - first, color);
}

void setup_draw_ssid(uint32_t *img, const char *name) {
    draw_name(img, SSID_TOP, name, SSID_COLOR);
}

void setup_draw_improv(uint32_t *img, const char *name) {
    draw_name(img, IMPROV_TOP, name, IMPROV_COLOR);
}
