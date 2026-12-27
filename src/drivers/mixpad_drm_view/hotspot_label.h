/* The hotspot's name on the recovery image. The image has an empty box for it, because each device has its own name. */
#ifndef HOTSPOT_LABEL_H
#define HOTSPOT_LABEL_H

#include <stddef.h>
#include <stdint.h>

#define HOTSPOT_SSID_MAX   32 /* the longest SSID 802.11 allows */
#define HOTSPOT_LINE_CHARS 23 /* what fits on one line of the box */

/* Reads ap_ssid= from the state file of wifi_failover.sh, or gives the script's own fallback name. */
void hotspot_ssid_read(const char *state_file, char out[HOTSPOT_SSID_MAX + 1]);

/* Length of the first line: all of the name when it fits, else up to the last hyphen that does. */
size_t hotspot_label_split(const char *ssid);

/* Draws the name into a 170 pixel wide image of 32-bit BGRA pixels. */
void hotspot_label_draw(uint32_t *img, const char *ssid);

#endif
