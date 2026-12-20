/* The images come from the .raw files in assets/screens (made by the make_*_image.py scripts here), included at build time
 * by the assembler: SCREENS_DIR is that directory, set by src/Makefile. */
#include <string.h>

#include "embedded_images.h"

#define EMBED(name, file)                                                          \
    __asm__(".section .rodata\n"                                                   \
            ".balign 4\n"                                                          \
            ".global " #name "_start\n" #name "_start:\n"                          \
            ".incbin \"" SCREENS_DIR "/" file "\"\n"                               \
            ".global " #name "_end\n" #name "_end:\n"                              \
            ".previous\n");                                                        \
    extern const unsigned char name##_start[], name##_end[];

EMBED(img_home_assistant, "home_assistant_screen.raw")
EMBED(img_recovery, "recovery_screen.raw")
EMBED(img_connecting, "connecting_screen.raw")
EMBED(img_connected, "connected_screen.raw")
EMBED(img_pw_recovery, "pw_recovery_screen.raw")
EMBED(img_reboot, "reboot_screen.raw")

static const struct {
    const char *name;
    const unsigned char *start, *end;
} images[] = {
    {"home_assistant", img_home_assistant_start, img_home_assistant_end},
    {"recovery", img_recovery_start, img_recovery_end},
    {"connecting", img_connecting_start, img_connecting_end},
    {"connected", img_connected_start, img_connected_end},
    {"pw_recovery", img_pw_recovery_start, img_pw_recovery_end},
    {"reboot", img_reboot_start, img_reboot_end},
};

const unsigned char *embedded_image(const char *name, size_t *len) {
    for (size_t i = 0; i < sizeof(images) / sizeof(images[0]); i++) {
        if (strcmp(name, images[i].name) == 0) {
            *len = (size_t)(images[i].end - images[i].start);
            return images[i].start;
        }
    }
    return NULL;
}
