/* What the Wi-Fi setup accepts from the air: mixpad_wifi_credentials.h. */
#include "../mixpad_wifi_credentials.h"

#include <stdio.h>
#include <stdlib.h>

static int failures;

#define CHECK(cond, name) do { \
    if (cond) printf("ok   %s\n", name); \
    else { printf("FAIL %s\n", name); failures++; } \
} while (0)

/* Builds the command in a heap block of its exact size, so that a sanitizer sees any read past its end. */
static int parse(const char *ssid, size_t ssid_len, const char *pass, size_t pass_len, size_t cut,
                 char *out_ssid, char *out_pass) {
    size_t len = 4 + ssid_len + pass_len - cut;
    uint8_t whole[600] = {0x01, (uint8_t)(2 + ssid_len + pass_len), (uint8_t)ssid_len};
    memcpy(whole + 3, ssid, ssid_len);
    whole[3 + ssid_len] = (uint8_t)pass_len;
    memcpy(whole + 4 + ssid_len, pass, pass_len);
    uint8_t *data = malloc(len);
    if (!data) exit(1);
    memcpy(data, whole, len);
    int rc = mixpad_parse_improv_wifi(data, len, out_ssid, out_pass);
    free(data);
    return rc;
}

int main(void) {
    char ssid[MIXPAD_WIFI_SSID_SIZE], pass[MIXPAD_WIFI_PASS_SIZE], filler[255];
    memset(filler, 'a', sizeof(filler));

    CHECK(parse("Home", 4, "secret 1", 8, 0, ssid, pass) == 0 && !strcmp(ssid, "Home") && !strcmp(pass, "secret 1"),
          "a normal network");
    CHECK(parse("Caf\xc3\xa9", 5, "p\"a\\ss", 6, 0, ssid, pass) == 0 && !strcmp(pass, "p\"a\\ss"), "accents, quotes");
    CHECK(parse("Open", 4, "", 0, 0, ssid, pass) == 0 && pass[0] == '\0', "an open network");
    CHECK(parse("Open", 4, "", 0, 1, ssid, pass) == 0 && pass[0] == '\0', "no password field");
    CHECK(parse(filler, 32, filler, 64, 0, ssid, pass) == 0 && strlen(ssid) == 32 && strlen(pass) == 64, "the longest");
    CHECK(parse(filler, 33, "", 0, 0, ssid, pass) != 0, "a name that is too long");
    CHECK(parse(filler, 255, "", 0, 0, ssid, pass) != 0, "a name longer than any buffer");
    CHECK(parse("Home", 4, filler, 65, 0, ssid, pass) != 0, "a password that is too long");
    CHECK(parse("Home", 4, filler, 255, 0, ssid, pass) != 0, "a password longer than any buffer");
    CHECK(parse("Home", 4, "secret 1", 8, 3, ssid, pass) != 0, "a password that is cut short");
    CHECK(parse("Home", 4, "", 0, 3, ssid, pass) != 0, "a name that is cut short");
    CHECK(parse("", 0, "secret 1", 8, 0, ssid, pass) != 0, "an empty name");
    CHECK(parse("Home\n}", 6, "secret 1", 8, 0, ssid, pass) != 0, "a line break in the name");
    CHECK(parse("Home", 4, "x\"\nkey=1", 8, 0, ssid, pass) != 0, "a line break in the password");
    CHECK(parse("Home", 4, "secret\r1", 8, 0, ssid, pass) != 0, "a carriage return in the password");
    CHECK(parse("Ho\0me", 5, "", 0, 0, ssid, pass) != 0, "a NUL in the name");
    return failures != 0;
}
