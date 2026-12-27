/* The names on the recovery image: the hotspot's and the Bluetooth one. The image has empty boxes for them, because each
 * device has its own. */
#ifndef SETUP_NAMES_H
#define SETUP_NAMES_H

#include <stddef.h>
#include <stdint.h>

#define SETUP_NAME_MAX   32 /* the longest SSID 802.11 allows; a Bluetooth name is shorter */
#define SETUP_LINE_CHARS 23 /* what fits on one line of a box */

/* Reads "key=" from the state file of wifi_failover.sh; out is left as it is when there is none. */
void setup_name_read(const char *state_file, const char *key, char out[SETUP_NAME_MAX + 1]);

/* Length of the first line: all of the name when it fits, else up to the last hyphen or space that does. */
size_t setup_name_split(const char *name);

/* Draw a name into a 170 pixel wide image of 32-bit BGRA pixels. */
void setup_draw_ssid(uint32_t *img, const char *name);
void setup_draw_improv(uint32_t *img, const char *name);

#endif
