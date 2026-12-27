#ifndef MIXPAD_WIFI_CREDENTIALS_H
#define MIXPAD_WIFI_CREDENTIALS_H

/* Checks on the Wi-Fi name and password received during setup, from anyone in radio range. */

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#define MIXPAD_WIFI_SSID_SIZE 33 /* 32 bytes, the Wi-Fi limit, and the NUL */
#define MIXPAD_WIFI_PASS_SIZE 65 /* 64 bytes, a raw key in hexadecimal, and the NUL */

/* A control character is refused: a line break would add settings of the sender's choice to wpa_supplicant.conf, which
 * is read as root. */
static inline int mixpad_wifi_text_ok(const char *text, size_t len) {
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)text[i];
        if (c < 0x20 || c == 0x7f) return 0;
    }
    return 1;
}

/* Copies a field whose first byte is its length. Returns the bytes used, or 0 when it is refused. */
static inline size_t mixpad_wifi_take_field(const uint8_t *data, size_t len, char *out, size_t out_size) {
    if (len < 1) return 0;
    size_t n = data[0];
    if (n > len - 1 || n >= out_size || !mixpad_wifi_text_ok((const char *)data + 1, n)) return 0;
    memcpy(out, data + 1, n);
    out[n] = '\0';
    return n + 1;
}

/* Reads the Improv "send Wi-Fi settings" command: [0x01, data_len, ssid_len, ssid, pass_len, pass, (checksum)].
 * Returns 0, or -1 when it is malformed. A missing password field is an open network. */
static inline int mixpad_parse_improv_wifi(const uint8_t *data, size_t len, char ssid[MIXPAD_WIFI_SSID_SIZE],
                                           char pass[MIXPAD_WIFI_PASS_SIZE]) {
    ssid[0] = pass[0] = '\0';
    if (len < 3) return -1;
    size_t used = mixpad_wifi_take_field(data + 2, len - 2, ssid, MIXPAD_WIFI_SSID_SIZE);
    if (used < 2) return -1; /* refused, or an empty name */
    size_t at = 2 + used;
    if (at < len && mixpad_wifi_take_field(data + at, len - at, pass, MIXPAD_WIFI_PASS_SIZE) == 0) return -1;
    return 0;
}

#endif
