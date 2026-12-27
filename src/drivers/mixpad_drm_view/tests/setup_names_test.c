/* Tests of setup_names.c. Run by `scripts/test.sh c`. */
#include "../setup_names.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define W 170
#define H 320

static int fails;

static void check(const char *what, int ok) {
    if (!ok) {
        fails++;
        printf("FAIL: %s\n", what);
    }
}

static void check_read(const char *what, const char *content, const char *want) {
    char path[] = "/tmp/setup_names_XXXXXX", got[SETUP_NAME_MAX + 1] = "fallback";
    int fd = mkstemp(path);
    if (fd < 0 || write(fd, content, strlen(content)) != (ssize_t)strlen(content)) exit(1);
    close(fd);
    setup_name_read(path, "ap_ssid", got);
    unlink(path);
    check(what, strcmp(got, want) == 0);
}

/* Every pixel drawn is inside the box of the image, (14,box)-(155,box + 21), with a margin. */
static void check_draw(void (*draw)(uint32_t *, const char *), int box, const char *name, int two_lines) {
    static uint32_t img[W * H];
    int top = H, bottom = -1, right = -1, outside = 0;
    memset(img, 0, sizeof(img));
    draw(img, name);
    for (int y = 0; y < H; y++) {
        for (int x = 0; x < W; x++) {
            if (!img[y * W + x]) continue;
            if (y < top) top = y;
            if (y > bottom) bottom = y;
            if (x > right) right = x;
            if (x < 15 || x > 154 || y < box + 1 || y > box + 20) outside++;
        }
    }
    check(name, right > 0 && outside == 0 && (bottom - top > 8) == two_lines);
}

int main(void) {
    char got[SETUP_NAME_MAX + 1] = "fallback";

    check_read("name from the state file", "mode=full_ap\nap_ssid=Kitchen-Recovery\nap_ip=10.201.126.1\n", "Kitchen-Recovery");
    check_read("empty name", "ap_ssid=\n", "fallback");
    check_read("no name", "mode=sta\nap_ssid_x=1\n", "fallback");
    check_read("too long a name is cut", "ap_ssid=0123456789012345678901234567890123456789\n", "01234567890123456789012345678901");
    setup_name_read("/nonexistent/state", "ap_ssid", got);
    check("no state file", strcmp(got, "fallback") == 0);

    check("a short name is one line", setup_name_split("Kitchen-Recovery") == 16);
    check("a long one breaks after a hyphen", setup_name_split("OpenMixPad-123456-Recovery") == 18);
    check("23 characters, then the suffix", setup_name_split("abcdefghijklmnopqrstuvw-Recovery") == 23);
    check("or after a space", setup_name_split("Hall & MixPad kitchen setup 12") == 22);
    check("not so early that the end is lost", setup_name_split("A-bcdefghijklmnopqrstuvwxyz12345") == 23);
    check("no hyphen", setup_name_split("abcdefghijklmnopqrstuvwxyzabcdef") == 23);

    check_draw(setup_draw_ssid, 57, "Kitchen-Recovery", 0);
    check_draw(setup_draw_ssid, 57, "OpenMixPad-123456-Recovery", 1);
    check_draw(setup_draw_ssid, 57, "WWWWWWWWWWWWWWWWWWWWWWW-Recovery", 1);
    check_draw(setup_draw_ssid, 57, "ggggggggggggggggggggggggggggggg\xff", 1);

    check_draw(setup_draw_improv, 148, "Kitchen", 0);
    check_draw(setup_draw_improv, 148, "abcdefghijklmnopqrstuvwxyzabc", 1);

    printf("setup_names: %s\n", fails ? "FAILED" : "ok");
    return fails != 0;
}
