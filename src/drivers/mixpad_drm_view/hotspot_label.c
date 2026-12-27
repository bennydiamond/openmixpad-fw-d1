/* See hotspot_label.h. */
#include "hotspot_label.h"

#include <stdio.h>
#include <string.h>

#include "../../recovery/font5x7.h"

/* The box make_recovery_image.py leaves empty (SSID_BOX there). */
#define IMG_WIDTH 170
#define BOX_TOP   57
#define BOX_H     22
#define TEXT_X    16
#define GLYPH_H   7
#define CHAR_W    6
#define LINE_GAP  3
#define COLOR     0x00FFCC00u

void hotspot_ssid_read(const char *state_file, char out[HOTSPOT_SSID_MAX + 1]) {
    static const char key[] = "ap_ssid=";
    char line[256];
    snprintf(out, HOTSPOT_SSID_MAX + 1, "%s", "MixPad-D1-Recovery");

    FILE *f = fopen(state_file, "r");
    if (!f) return;
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, key, sizeof(key) - 1) != 0) continue;
        char *name = line + sizeof(key) - 1;
        name[strcspn(name, "\r\n")] = '\0';
        if (*name) snprintf(out, HOTSPOT_SSID_MAX + 1, "%.*s", HOTSPOT_SSID_MAX, name);
        break;
    }
    fclose(f);
}

size_t hotspot_label_split(const char *ssid) {
    size_t len = strlen(ssid);
    if (len <= HOTSPOT_LINE_CHARS) return len;
    for (size_t i = HOTSPOT_LINE_CHARS; i > 0; i--) {
        if (ssid[i] == '-' || ssid[i - 1] == '-') return i;
    }
    return HOTSPOT_LINE_CHARS;
}

static void draw_line(uint32_t *img, int y, const char *s, size_t len) {
    if (len > HOTSPOT_LINE_CHARS) len = HOTSPOT_LINE_CHARS;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        const uint8_t *glyph = FONT_5X7[(c < 0x20 || c > 0x7E ? '?' : c) - 0x20];
        for (int col = 0; col < 5; col++) {
            for (int row = 0; row < GLYPH_H; row++) {
                if (glyph[col] & (1u << row)) img[(y + row) * IMG_WIDTH + TEXT_X + (int)i * CHAR_W + col] = COLOR;
            }
        }
    }
}

void hotspot_label_draw(uint32_t *img, const char *ssid) {
    size_t len = strlen(ssid), first = hotspot_label_split(ssid);
    int text_h = first < len ? 2 * GLYPH_H + LINE_GAP : GLYPH_H;
    int y = BOX_TOP + (BOX_H - text_h) / 2;
    draw_line(img, y, ssid, first);
    if (first < len) draw_line(img, y + GLYPH_H + LINE_GAP, ssid + first, len - first);
}
