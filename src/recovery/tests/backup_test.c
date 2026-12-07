/*
 * backup_test.c - Tests of the settings backup and restore (mixpad_updater backup|restore, backup.c) on a
 * fixture root. Built and run natively by `scripts/test.sh c`; argv[1] is mixpad_configd's namespace table
 * (src/go/mixpad/internal/configd/daemon.go), to check that a full restore covers every settings file.
 */
#define _GNU_SOURCE
#include "../backup.h"
#include "../sha256.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

static int failures, checks;
static char root[256];
static char out_text[65536];

#define CHECK(cond, ...)                                                   \
    do {                                                                   \
        checks++;                                                          \
        if (!(cond)) {                                                     \
            failures++;                                                    \
            fprintf(stderr, "FAIL %s:%d: ", __func__, __LINE__);           \
            fprintf(stderr, __VA_ARGS__);                                  \
            fputc('\n', stderr);                                           \
        }                                                                  \
    } while (0)

/* ---- Fixture ---- */

static void pathf(char *out, size_t sz, const char *rel) {
    snprintf(out, sz, "%s%s", root, rel);
}

static void mkdirs(const char *rel) {
    char path[512];
    pathf(path, sizeof(path), rel);
    for (char *p = path + strlen(root) + 1; *p; p++) {
        if (*p == '/') {
            *p = '\0';
            mkdir(path, 0755);
            *p = '/';
        }
    }
    mkdir(path, 0755);
}

static void put(const char *rel, const char *text) {
    char path[512];
    pathf(path, sizeof(path), rel);
    char dir[512];
    snprintf(dir, sizeof(dir), "%s", rel);
    char *slash = strrchr(dir, '/');
    if (slash && slash != dir) {
        *slash = '\0';
        mkdirs(dir);
    }
    FILE *f = fopen(path, "w");
    if (!f) {
        perror(path);
        exit(2);
    }
    fputs(text, f);
    fclose(f);
}

static char *slurp(const char *rel) {
    static char buf[8192];
    char path[512];
    pathf(path, sizeof(path), rel);
    FILE *f = fopen(path, "r");
    if (!f) return NULL;
    size_t n = fread(buf, 1, sizeof(buf) - 1, f);
    fclose(f);
    buf[n] = '\0';
    return buf;
}

static int exists(const char *rel) {
    char path[512];
    pathf(path, sizeof(path), rel);
    return access(path, F_OK) == 0;
}

static int same(const char *rel, const char *text) {
    char *s = slurp(rel);
    return s && strcmp(s, text) == 0;
}

static void rm_tree(const char *path) {
    DIR *d = opendir(path);
    if (!d) {
        unlink(path);
        return;
    }
    struct dirent *e;
    while ((e = readdir(d)) != NULL) {
        if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0) continue;
        char child[600];
        snprintf(child, sizeof(child), "%s/%s", path, e->d_name);
        rm_tree(child);
    }
    closedir(d);
    rmdir(path);
}

/* Every file of every item, and files no backup may touch. */
static const char *const item_files[] = {
    "/userdata/cfg/ui.json", "/userdata/cfg/display.json", "/userdata/cfg/dimmer.json",
    "/userdata/cfg/dimmer_coordinator.json", "/userdata/cfg/button.json", "/userdata/cfg/wpa_supplicant.conf",
    "/userdata/cfg/network.json", "/userdata/cfg/system.json", "/userdata/cfg/locale.json",
    "/userdata/cfg/ha_link.json", "/userdata/cfg/homeassistant.json", "/userdata/cfg/tls.crt",
    "/userdata/cfg/tls.key", "/userdata/cfg/mqtt.json", "/userdata/cfg/syslog.json", "/userdata/cfg/energy.json",
    "/userdata/cfg/media.json", "/userdata/lib/bluetooth/00:11:22:12:34:57/settings",
    "/userdata/lib/bluetooth/00:11:22:12:34:57/cache/AA:BB:CC:DD:EE:FF", "/userdata/cfg/btproxy.key",
    "/userdata/cfg/bluetooth.json", "/userdata/lib/btproxy/bonds-001122123457.json", NULL,
};
static const char *const untouched[] = {
    "/userdata/cfg/dhcpcd.duid", "/userdata/cfg/ui.json.lock", "/userdata/cfg/hosts",
    "/userdata/audio/provisioning_success.wav", "/userdata/cfg/.wpa_supplicant.conf.bak", NULL,
};

static void original_of(const char *rel, char *out, size_t sz) {
    snprintf(out, sz, "original %s\n", rel);
}

static void setup(void) {
    if (root[0]) rm_tree(root);
    snprintf(root, sizeof(root), "/tmp/backup_test.XXXXXX");
    if (!mkdtemp(root)) {
        perror("mkdtemp");
        exit(2);
    }
    mkdirs("/orb_data");
    mkdirs("/tmp");
    put("/proc/cmdline", "storagemedia=nand androidboot.serialno=c3d9b8674f4b94f6 rootwait\n");
    put("/oem/release_stamp", "release=2026.11.30\ncommit=abc\n");
    put("/sys/class/net/wlan0/address", "00:11:22:12:34:56\n");
    char text[256];
    for (const char *const *f = item_files; *f; f++) {
        original_of(*f, text, sizeof(text));
        put(*f, text);
    }
    /* The device name comes from system.json when set. */
    put("/userdata/cfg/system.json", "{\"device_name\":\"Salle à manger\",\"timezone\":\"America/Toronto\"}\n");
    for (const char *const *f = untouched; *f; f++) put(*f, "keep\n");
    put("/userdata/cfg/ui.json.bak", "an older copy\n");
}

/* ---- Running the commands ---- */

static int run(const char *const *args) {
    char *argv[24];
    int argc = 0;
    argv[argc++] = "mixpad_updater";
    for (; *args; args++) argv[argc++] = (char *)*args;
    argv[argc++] = "--root";
    argv[argc++] = root;
    argv[argc] = NULL;
    char tmp[600];
    snprintf(tmp, sizeof(tmp), "%s/tmp/stdout", root);
    fflush(stdout);
    fflush(stderr);
    int o = dup(1), e = dup(2), fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0644), devnull = open("/dev/null", O_WRONLY);
    dup2(fd, 1);
    dup2(devnull, 2);
    int rc = backup_cli(argc, argv);
    fflush(stdout);
    fflush(stderr);
    dup2(o, 1);
    dup2(e, 2);
    close(o);
    close(e);
    close(fd);
    close(devnull);
    char *s = slurp("/tmp/stdout");
    snprintf(out_text, sizeof(out_text), "%s", s ? s : "");
    return rc;
}

static void archive_path(char *out, size_t sz) {
    snprintf(out, sz, "%s/tmp/backup.tar.gz", root);
}

static int create(const char *items) {
    char a[600];
    archive_path(a, sizeof(a));
    const char *args[] = { "backup", "--create", "--items", items, "--out", a, NULL };
    return run(args);
}

static int request(const char *items, int reset_first) {
    char a[600];
    archive_path(a, sizeof(a));
    const char *args[] = { "restore", "--request", "--archive", a, "--items", items, "--source", "recovery",
                           reset_first ? "--reset-first" : NULL, NULL };
    return run(args);
}

static int run_restore(void) {
    const char *args[] = { "restore", "--run", NULL };
    return run(args);
}

static int inspect(void) {
    char a[600];
    archive_path(a, sizeof(a));
    const char *args[] = { "restore", "--inspect", a, "--json", NULL };
    return run(args);
}

static void change_all(void) {
    for (const char *const *f = item_files; *f; f++) put(*f, "changed since the backup\n");
}

/* ---- A tar.gz written by hand, to make archives the suite must refuse ---- */

typedef struct {
    const char *name;
    char type;
    const char *data;
} entry_t;

static void tar_hdr(gzFile gz, const char *name, size_t size, char type) {
    uint8_t h[512];
    memset(h, 0, sizeof(h));
    memcpy(h, name, strlen(name) < 100 ? strlen(name) : 99);
    snprintf((char *)h + 100, 8, "%07o", 0644);
    snprintf((char *)h + 108, 8, "%07o", 0);
    snprintf((char *)h + 116, 8, "%07o", 0);
    snprintf((char *)h + 124, 12, "%011o", (unsigned)size);
    snprintf((char *)h + 136, 12, "%011o", 0);
    memset(h + 148, ' ', 8);
    h[156] = (uint8_t)type;
    memcpy(h + 257, "ustar", 6);
    memcpy(h + 263, "00", 2);
    unsigned sum = 0;
    for (int i = 0; i < 512; i++) sum += h[i];
    snprintf((char *)h + 148, 7, "%06o", sum);
    h[155] = ' ';
    gzwrite(gz, h, 512);
}

static void write_tgz(const entry_t *entries) {
    char a[600];
    archive_path(a, sizeof(a));
    gzFile gz = gzopen(a, "wb");
    static const uint8_t zeros[1024];
    for (const entry_t *e = entries; e->name; e++) {
        size_t len = e->data ? strlen(e->data) : 0;
        tar_hdr(gz, e->name, len, e->type ? e->type : '0');
        if (len) {
            gzwrite(gz, e->data, (unsigned)len);
            size_t pad = (512 - len % 512) % 512;
            if (pad) gzwrite(gz, zeros, (unsigned)pad);
        }
    }
    gzwrite(gz, zeros, sizeof(zeros));
    gzclose(gz);
}

static void sha_of(const char *s, char hex[SHA256_HEX_SIZE]) {
    sha256_ctx_t c;
    uint8_t d[SHA256_DIGEST_SIZE];
    sha256_init(&c);
    sha256_update(&c, s, strlen(s));
    sha256_final(&c, d);
    sha256_hex(d, hex);
}

/* A manifest for one item and one file. */
static const char *manifest(int format, const char *item, const char *name, const char *data, const char *sha_override) {
    static char m[2048];
    char hex[SHA256_HEX_SIZE];
    sha_of(data, hex);
    snprintf(m, sizeof(m),
             "{\"format\":%d,\"created\":1796061999,\"date_known\":true,\"device_name\":\"x\",\"device_id\":\"other\","
             "\"release\":\"r\",\"items\":{\"%s\":{\"files\":[{\"name\":\"%s\",\"size\":%zu,\"mode\":420,\"sha256\":\"%s\"}]}}}",
             format, item, name, strlen(data), sha_override ? sha_override : hex);
    return m;
}

/* ---- Tests ---- */

static void test_list(void) {
    setup();
    const char *args[] = { "backup", "--list", "--json", NULL };
    CHECK(run(args) == 0, "list");
    CHECK(strstr(out_text, "{\"id\":\"ui\",\"files\":1,") != NULL, "ui present: %s", out_text);
    CHECK(strstr(out_text, "{\"id\":\"bluetooth\",\"files\":2,") != NULL, "bluetooth files: %s", out_text);
    CHECK(strstr(out_text, "{\"id\":\"homeassistant\",\"files\":3,") != NULL, "the proxy key with the link: %s", out_text);
    CHECK(strstr(out_text, "{\"id\":\"ble_proxy\",\"files\":1,") != NULL, "proxy settings: %s", out_text);
    CHECK(strstr(out_text, "{\"id\":\"ble_proxy_pairings\",\"files\":1,") != NULL, "proxy bonds: %s", out_text);
    char path[512];
    pathf(path, sizeof(path), "/userdata/cfg/mqtt.json");
    unlink(path);
    run(args);
    CHECK(strstr(out_text, "{\"id\":\"mqtt\",\"files\":0,\"size\":0}") != NULL, "absent item: %s", out_text);
}

static void test_round_trip_of_every_item(void) {
    setup();
    char originals[32][256];
    int n = 0;
    for (const char *const *f = item_files; *f; f++) slurp(*f) ? snprintf(originals[n++], 256, "%s", slurp(*f)) : 0;
    CHECK(create("all") == 0, "create: %s", out_text);
    CHECK(strstr(out_text, "\"name\":\"mixpad-backup-Salle-manger-") != NULL, "file name from the device name: %s", out_text);
    change_all();
    put("/userdata/lib/bluetooth/11:22:33:44:55:66/settings", "a pairing made after the backup\n");
    put("/userdata/lib/btproxy/.bonds-123", "btproxy's temporary file\n");
    CHECK(request("all", 0) == 0, "request: %s", out_text);
    CHECK(exists("/orb_data/.restore") && exists("/userdata/.restore/backup.tar.gz"), "staged");
    CHECK(!exists("/orb_data/.factory_reset"), "no reset unless asked");
    CHECK(same("/userdata/cfg/ui.json", "changed since the backup\n"), "a request changes nothing by itself");
    CHECK(run_restore() == 0, "run: %s", out_text);
    n = 0;
    for (const char *const *f = item_files; *f; f++, n++) CHECK(same(*f, originals[n]), "restored: %s", *f);
    CHECK(!exists("/userdata/lib/bluetooth/11:22:33:44:55:66"), "the Bluetooth directory ends as in the archive");
    CHECK(!exists("/userdata/lib/btproxy/.bonds-123"), "the proxy's bond directory ends as in the archive");
    for (const char *const *f = untouched; *f; f++) CHECK(same(*f, "keep\n"), "untouched: %s", *f);
    CHECK(!exists("/userdata/cfg/ui.json.bak"), "the .bak of a restored file is removed");
    CHECK(!exists("/orb_data/.restore") && !exists("/userdata/.restore"), "the request is gone");
    CHECK(run_restore() == 1, "a second run without a request fails");
}

static void test_partial_restore(void) {
    setup();
    CHECK(create("all") == 0, "create");
    change_all();
    CHECK(request("ui,light", 0) == 0, "request: %s", out_text);
    CHECK(run_restore() == 0, "run: %s", out_text);
    CHECK(same("/userdata/cfg/ui.json", "original /userdata/cfg/ui.json\n"), "ui restored");
    CHECK(same("/userdata/cfg/dimmer.json", "original /userdata/cfg/dimmer.json\n") &&
              same("/userdata/cfg/dimmer_coordinator.json", "original /userdata/cfg/dimmer_coordinator.json\n"),
          "light restored");
    CHECK(same("/userdata/cfg/display.json", "changed since the backup\n"), "display left as it is");
    CHECK(same("/userdata/cfg/wpa_supplicant.conf", "changed since the backup\n"), "Wi-Fi left as it is");
    CHECK(exists("/userdata/lib/bluetooth/00:11:22:12:34:57/settings"), "pairings left as they are");
}

static void test_partial_backup(void) {
    setup();
    CHECK(create("wifi") == 0, "create wifi only");
    CHECK(inspect() == 0, "inspect");
    CHECK(strstr(out_text, "\"id\":\"wifi\"") && !strstr(out_text, "\"id\":\"ui\""), "only wifi: %s", out_text);
    CHECK(request("ui", 0) == 1, "an item the archive lacks is refused");
    CHECK(!exists("/orb_data/.restore"), "no request then");
    CHECK(create("ui,bogus") == 2, "an unknown item is refused");
}

static void test_reset_first(void) {
    setup();
    CHECK(create("all") == 0, "create");
    CHECK(request("all", 1) == 0, "request with a reset: %s", out_text);
    char *m = slurp("/orb_data/.factory_reset");
    CHECK(m && strstr(m, "keep_wifi=0\nsource=recovery\n"), "factory reset marker: %s", m ? m : "(none)");
    m = slurp("/orb_data/.restore");
    CHECK(m && strstr(m, "reset_first=1"), "restore marker: %s", m ? m : "(none)");
}

static void test_inspect(void) {
    setup();
    CHECK(create("all") == 0, "create");
    CHECK(inspect() == 0, "inspect: %s", out_text);
    CHECK(strstr(out_text, "\"format\":1,") && strstr(out_text, "\"same_device\":true"), "this device: %s", out_text);
    CHECK(strstr(out_text, "\"device_name\":\"Salle à manger\"") && strstr(out_text, "\"release\":\"2026.11.30\""),
          "origin: %s", out_text);
    CHECK(strstr(out_text, "{\"id\":\"bluetooth\",\"known\":true,\"files\":2,"), "items: %s", out_text);
    put("/proc/cmdline", "androidboot.serialno=ffff000011112222\n");
    inspect();
    CHECK(strstr(out_text, "\"same_device\":false"), "another device: %s", out_text);
}

static void test_unknown_item_is_ignored(void) {
    setup();
    char mf[4096];
    snprintf(mf, sizeof(mf), "%s", manifest(1, "ui", "ui.json", "{\"pages\":\"x\"}", NULL));
    /* Add an item of a later version next to ui. */
    char hex[SHA256_HEX_SIZE];
    sha_of("later", hex);
    char *items = strstr(mf, "\"items\":{") + 9;
    char extra[256];
    snprintf(extra, sizeof(extra), "\"future\":{\"files\":[{\"name\":\"f.json\",\"size\":5,\"sha256\":\"%s\"}]},", hex);
    memmove(items + strlen(extra), items, strlen(items) + 1);
    memcpy(items, extra, strlen(extra));
    entry_t e[] = { { "backup.json", '0', mf }, { "items/future/f.json", '0', "later" },
                    { "items/ui/ui.json", '0', "{\"pages\":\"x\"}" }, { NULL, 0, NULL } };
    write_tgz(e);
    CHECK(inspect() == 0, "inspect: %s", out_text);
    CHECK(strstr(out_text, "{\"id\":\"future\",\"known\":false"), "unknown item shown: %s", out_text);
    CHECK(request("future", 0) == 1, "an unknown item cannot be chosen");
    CHECK(request("ui", 0) == 0 && run_restore() == 0, "the known item restores: %s", out_text);
    CHECK(same("/userdata/cfg/ui.json", "{\"pages\":\"x\"}"), "ui written");
}

static void refused(const char *what, const entry_t *e) {
    setup();
    write_tgz(e);
    CHECK(inspect() == 1, "%s: inspect refuses (%s)", what, out_text);
    CHECK(strstr(out_text, "error=") != NULL, "%s: says why", what);
    CHECK(request("all", 0) == 1, "%s: request refuses", what);
    CHECK(!exists("/orb_data/.restore") && !exists("/userdata/.restore/backup.tar.gz"), "%s: nothing staged", what);
}

static void test_hostile_archives(void) {
    const char *data = "{\"pages\":\"x\"}";
    char m_dotdot[2048], m_abs[2048], m_outside[2048], m_ok[2048], m_bad_sha[2048], m_format[2048], m_tree[2048];
    snprintf(m_dotdot, sizeof(m_dotdot), "%s", manifest(1, "bluetooth", "../../cfg/system.json", data, NULL));
    snprintf(m_abs, sizeof(m_abs), "%s", manifest(1, "bluetooth", "/etc/passwd", data, NULL));
    snprintf(m_outside, sizeof(m_outside), "%s", manifest(1, "ui", "system.json", data, NULL));
    snprintf(m_ok, sizeof(m_ok), "%s", manifest(1, "ui", "ui.json", data, NULL));
    snprintf(m_bad_sha, sizeof(m_bad_sha), "%s",
             manifest(1, "ui", "ui.json", data, "0000000000000000000000000000000000000000000000000000000000000000"));
    snprintf(m_format, sizeof(m_format), "%s", manifest(2, "ui", "ui.json", data, NULL));
    snprintf(m_tree, sizeof(m_tree), "%s", manifest(1, "bluetooth", "a/./b", data, NULL));

    entry_t dotdot[] = { { "backup.json", '0', m_dotdot }, { "items/bluetooth/../../cfg/system.json", '0', data }, { 0 } };
    refused("a name with ..", dotdot);
    entry_t abs[] = { { "backup.json", '0', m_abs }, { "items/bluetooth//etc/passwd", '0', data }, { 0 } };
    refused("an absolute name", abs);
    entry_t outside[] = { { "backup.json", '0', m_outside }, { "items/ui/system.json", '0', data }, { 0 } };
    refused("a name the item does not hold", outside);
    entry_t dot[] = { { "backup.json", '0', m_tree }, { "items/bluetooth/a/./b", '0', data }, { 0 } };
    refused("a . part", dot);
    entry_t link[] = { { "backup.json", '0', m_ok }, { "items/ui/ui.json", '2', NULL }, { 0 } };
    refused("a link", link);
    entry_t bad_sha[] = { { "backup.json", '0', m_bad_sha }, { "items/ui/ui.json", '0', data }, { 0 } };
    refused("a wrong checksum", bad_sha);
    entry_t format[] = { { "backup.json", '0', m_format }, { "items/ui/ui.json", '0', data }, { 0 } };
    refused("an unknown format", format);
    entry_t unlisted[] = { { "backup.json", '0', m_ok }, { "items/ui/ui.json", '0', data },
                           { "items/ui/extra.json", '0', data }, { 0 } };
    refused("a file the manifest does not list", unlisted);
    entry_t missing[] = { { "backup.json", '0', m_ok }, { 0 } };
    refused("a listed file missing", missing);
    entry_t late[] = { { "items/ui/ui.json", '0', data }, { "backup.json", '0', m_ok }, { 0 } };
    refused("the manifest not first", late);
    entry_t twice[] = { { "backup.json", '0', m_ok }, { "items/ui/ui.json", '0', data }, { "items/ui/ui.json", '0', data }, { 0 } };
    refused("a file twice", twice);
    entry_t notjson[] = { { "backup.json", '0', "not json" }, { 0 } };
    refused("a broken manifest", notjson);
    setup();
    put("/tmp/backup.tar.gz", "not even gzip");
    CHECK(inspect() == 1, "not an archive");
    CHECK(same("/userdata/cfg/system.json", "{\"device_name\":\"Salle à manger\",\"timezone\":\"America/Toronto\"}\n"),
          "nothing written by any of them");
}

static void test_damaged_staged_archive(void) {
    setup();
    CHECK(create("all") == 0 && request("all", 0) == 0, "staged");
    change_all();
    /* Damaged after the request (a flash error): the run refuses, and drops the request. */
    char staged[512];
    pathf(staged, sizeof(staged), "/userdata/.restore/backup.tar.gz");
    FILE *f = fopen(staged, "r+b");
    fseek(f, 40, SEEK_SET);
    fputs("garbage garbage garbage", f);
    fclose(f);
    CHECK(run_restore() == 1, "run refuses");
    CHECK(strstr(out_text, "error=") != NULL, "says why: %s", out_text);
    CHECK(!exists("/orb_data/.restore") && !exists("/userdata/.restore"), "request dropped: no cycle of restarts");
    CHECK(same("/userdata/cfg/ui.json", "changed since the backup\n"), "nothing written");
}

static void test_repeat_after_a_power_cut(void) {
    setup();
    CHECK(create("all") == 0 && request("all", 0) == 0, "staged");
    change_all();
    /* As if the power was cut in the middle: one file already back, a temporary file left behind. */
    put("/userdata/cfg/ui.json", "original /userdata/cfg/ui.json\n");
    put("/userdata/cfg/display.json.restore-tmp", "half written");
    CHECK(run_restore() == 0, "the restore runs again from the start: %s", out_text);
    CHECK(same("/userdata/cfg/display.json", "original /userdata/cfg/display.json\n"), "display restored");
    CHECK(!exists("/userdata/cfg/display.json.restore-tmp"), "the temporary file is replaced");
}

/* Every settings file mixpad_configd owns is in some item: a full restore brings each back. */
static void test_every_configd_file_is_covered(const char *daemon_go) {
    FILE *f = daemon_go ? fopen(daemon_go, "r") : NULL;
    CHECK(f != NULL, "configd's namespace table readable (%s)", daemon_go ? daemon_go : "no path given");
    if (!f) return;
    char names[32][64];
    int n = 0;
    char line[512];
    while (fgets(line, sizeof(line), f) && n < 32) {
        char *p = strstr(line, "File:");
        if (!p || !(p = strchr(p, '"'))) continue;
        char *q = strchr(p + 1, '"');
        if (q && q - p - 1 < 64) {
            memcpy(names[n], p + 1, (size_t)(q - p - 1));
            names[n][q - p - 1] = '\0';
            n++;
        }
    }
    fclose(f);
    CHECK(n >= 12, "found configd's files: %d", n);
    setup();
    for (int i = 0; i < n; i++) {
        char rel[128];
        snprintf(rel, sizeof(rel), "/userdata/cfg/%s", names[i]);
        put(rel, "configd's own\n");
    }
    CHECK(create("all") == 0, "create");
    for (int i = 0; i < n; i++) {
        char rel[128];
        snprintf(rel, sizeof(rel), "/userdata/cfg/%s", names[i]);
        put(rel, "lost\n");
    }
    CHECK(request("all", 0) == 0 && run_restore() == 0, "full restore: %s", out_text);
    for (int i = 0; i < n; i++) {
        char rel[128];
        snprintf(rel, sizeof(rel), "/userdata/cfg/%s", names[i]);
        CHECK(same(rel, "configd's own\n"), "%s is in an item", names[i]);
    }
}

int main(int argc, char **argv) {
    test_list();
    test_round_trip_of_every_item();
    test_partial_restore();
    test_partial_backup();
    test_reset_first();
    test_inspect();
    test_unknown_item_is_ignored();
    test_hostile_archives();
    test_damaged_staged_archive();
    test_repeat_after_a_power_cut();
    test_every_configd_file_is_covered(argc > 1 ? argv[1] : NULL);
    if (root[0]) rm_tree(root);
    printf("backup: %d checks, %d failed\n", checks, failures);
    return failures ? 1 : 0;
}
