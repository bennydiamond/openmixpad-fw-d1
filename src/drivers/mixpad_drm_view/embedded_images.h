/* The still images of the screen, built into the program: no files to install next to it. */
#ifndef EMBEDDED_IMAGES_H
#define EMBEDDED_IMAGES_H

#include <stddef.h>

#define EMBEDDED_PREFIX "builtin:"

/* The image called name ("home_assistant", "recovery", "connecting", "connected", "pw_recovery"): 170x320 BGRA, or NULL. */
const unsigned char *embedded_image(const char *name, size_t *len);

#endif
