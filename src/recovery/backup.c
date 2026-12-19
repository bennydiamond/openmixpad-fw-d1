/*
 * backup.c - Settings backup and restore (mixpad_updater backup|restore).
 *
 *   backup --list [--json]                       the items, and what this device holds of each
 *   backup --create --items IDS|all --out FILE   writes the archive (prints its name and size as JSON)
 *   restore --inspect FILE [--json]              checks an archive and lists what it holds
 *   restore --request --archive FILE --items IDS [--reset-first] [--source web|recovery]
 *                                                stages a restore for the next boot
 *   restore --run                                applies the staged restore (system_init.sh, at boot)
 *
 * What an item is, and where its files live, comes only from the table below: an archive carries data,
 * never a destination. Design: docs/architecture/settings_backup_and_restore.md.
 */
#define _GNU_SOURCE
#include "backup.h"
#include "boot_guard.h"
#include "pkg_stream.h"
#include "sha256.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <syslog.h>
#include <time.h>
#include <unistd.h>
#include <zlib.h>

#ifndef MIXPAD_VERSION
#define MIXPAD_VERSION "0.1.0"
#endif

#define MANIFEST_NAME    "backup.json"
#define STAGE_DIR        "/userdata/.restore"
#define STAGE_ARCHIVE    "/userdata/.restore/backup.tar.gz"
#define RESTORE_MARKER   BACKUP_RESTORE_MARKER
#define MAX_FILES        512
#define MAX_TOTAL_BYTES  (16 * 1024 * 1024)
#define MAX_MANIFEST     (256 * 1024)
#define MAX_TREE_DEPTH   8
#define CLOCK_VALID_FROM 1577836800LL

/* ---- The items (section 3 of the design) ---- */

typedef struct {
    const char *id;
    const char *files[4]; /* fixed files (absolute), or NULL */
    const char *tree;     /* or a directory whose whole content is the item */
} item_t;

static const item_t ITEMS[] = {
    { "ui",            { "/userdata/cfg/ui.json" }, NULL },
    { "display",       { "/userdata/cfg/display.json" }, NULL },
    { "light",         { "/userdata/cfg/dimmer.json", "/userdata/cfg/dimmer_coordinator.json" }, NULL },
    { "button",        { "/userdata/cfg/button.json" }, NULL },
    { "wifi",          { "/userdata/cfg/wpa_supplicant.conf", "/userdata/cfg/network.json" }, NULL },
    { "system",        { "/userdata/cfg/system.json", "/userdata/cfg/locale.json" }, NULL },
    { "homeassistant", { "/userdata/cfg/ha_link.json", "/userdata/cfg/homeassistant.json",
                         "/userdata/cfg/btproxy.key", "/userdata/cfg/voice.json" }, NULL },
    { "certificate",   { "/userdata/cfg/tls.crt", "/userdata/cfg/tls.key" }, NULL },
    { "mqtt",          { "/userdata/cfg/mqtt.json" }, NULL },
    { "logging",       { "/userdata/cfg/syslog.json" }, NULL },
    { "energy",        { "/userdata/cfg/energy.json" }, NULL },
    { "volume",        { "/userdata/cfg/media.json" }, NULL },
    { "bluetooth",     { NULL }, "/userdata/lib/bluetooth" },
    { "ble_proxy",     { "/userdata/cfg/bluetooth.json" }, NULL },
    { "ble_proxy_pairings", { NULL }, "/userdata/lib/btproxy" },
};
#define NITEMS ((int)(sizeof(ITEMS) / sizeof(ITEMS[0])))

static const item_t *find_item(const char *id) {
    for (int i = 0; i < NITEMS; i++) {
        if (strcmp(ITEMS[i].id, id) == 0) return &ITEMS[i];
    }
    return NULL;
}

static const char *base_name(const char *path) {
    const char *s = strrchr(path, '/');
    return s ? s + 1 : path;
}

/* ---- Small helpers ---- */

static const char *g_root = "/";
static char g_err[512];

static void fail(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(g_err, sizeof(g_err), fmt, ap);
    va_end(ap);
}

static void path_of(const char *abs_path, char *out, size_t out_sz) {
    if (strcmp(g_root, "/") == 0) {
        snprintf(out, out_sz, "%s", abs_path);
        return;
    }
    size_t len = strlen(g_root);
    while (len > 0 && g_root[len - 1] == '/') len--;
    snprintf(out, out_sz, "%.*s%s", (int)len, g_root, abs_path);
}

static char *read_small(const char *path, size_t max, size_t *len_out) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return NULL;
    char *buf = malloc(max + 1);
    size_t len = 0;
    while (buf && len < max) {
        ssize_t n = read(fd, buf + len, max - len);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        len += (size_t)n;
    }
    close(fd);
    if (!buf) return NULL;
    buf[len] = '\0';
    if (len_out) *len_out = len;
    return buf;
}

static void fsync_dir_of(const char *path) {
    char dir[1024];
    snprintf(dir, sizeof(dir), "%s", path);
    char *slash = strrchr(dir, '/');
    if (!slash || slash == dir) return;
    *slash = '\0';
    int fd = open(dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd >= 0) {
        fsync(fd);
        close(fd);
    }
}

static int mkdir_p(const char *path, mode_t mode) {
    char tmp[1024];
    snprintf(tmp, sizeof(tmp), "%s", path);
    for (char *p = tmp + 1; *p; p++) {
        if (*p != '/') continue;
        *p = '\0';
        if (mkdir(tmp, mode) != 0 && errno != EEXIST) return -1;
        *p = '/';
    }
    return (mkdir(tmp, mode) != 0 && errno != EEXIST) ? -1 : 0;
}

/* Writes data so that a power cut leaves the old or the new content: temporary file, fsync, rename. */
static int write_durable(const char *path, const void *data, size_t len, mode_t mode) {
    char tmp[1100];
    snprintf(tmp, sizeof(tmp), "%s.restore-tmp", path);
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, mode);
    if (fd < 0) return -1;
    size_t off = 0;
    while (off < len) {
        ssize_t n = write(fd, (const char *)data + off, len - off);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) {
            close(fd);
            unlink(tmp);
            return -1;
        }
        off += (size_t)n;
    }
    fchmod(fd, mode);
    if (fsync(fd) != 0 || close(fd) != 0 || rename(tmp, path) != 0) {
        unlink(tmp);
        return -1;
    }
    fsync_dir_of(path);
    return 0;
}

/* A name inside an item's directory: relative, no empty, "." or ".." part, no control characters. */
static int safe_relative(const char *name) {
    if (!name[0] || name[0] == '/' || strlen(name) > 200) return 0;
    int depth = 0;
    const char *p = name;
    while (*p) {
        const char *slash = strchr(p, '/');
        size_t n = slash ? (size_t)(slash - p) : strlen(p);
        if (n == 0 || (n == 1 && p[0] == '.') || (n == 2 && p[0] == '.' && p[1] == '.')) return 0;
        for (size_t i = 0; i < n; i++) {
            if ((unsigned char)p[i] < 0x20 || p[i] == '\\') return 0;
        }
        if (++depth > MAX_TREE_DEPTH) return 0;
        p += n;
        if (*p == '/') p++;
    }
    return 1;
}

/* Where a file of an item goes, or -1 if the item does not allow that name. */
static int destination(const item_t *it, const char *name, char *out, size_t out_sz) {
    if (!safe_relative(name)) return -1;
    if (it->tree) {
        char rel[512];
        snprintf(rel, sizeof(rel), "%s/%s", it->tree, name);
        path_of(rel, out, out_sz);
        return 0;
    }
    for (int i = 0; i < 4 && it->files[i]; i++) {
        if (strcmp(base_name(it->files[i]), name) == 0) {
            path_of(it->files[i], out, out_sz);
            return 0;
        }
    }
    return -1;
}

static void json_str(FILE *f, const char *s) {
    fputc('"', f);
    for (; *s; s++) {
        unsigned char c = (unsigned char)*s;
        if (c == '"' || c == '\\') fprintf(f, "\\%c", c);
        else if (c < 0x20) fprintf(f, "\\u%04x", c);
        else fputc(c, f);
    }
    fputc('"', f);
}

/* ---- What this device holds of each item ---- */

typedef struct {
    char rel[256];  /* name inside the item */
    char path[1024];
    int64_t size;
    unsigned mode;
} local_file_t;

typedef struct {
    local_file_t *files;
    int n, cap;
    int64_t total;
} local_list_t;

static int local_add(local_list_t *l, const char *rel, const char *path, int64_t size, unsigned mode) {
    if (l->n >= MAX_FILES) {
        fail("more than %d files", MAX_FILES);
        return -1;
    }
    if (l->n == l->cap) {
        int cap = l->cap ? l->cap * 2 : 16;
        local_file_t *nf = realloc(l->files, (size_t)cap * sizeof(*nf));
        if (!nf) return -1;
        l->files = nf;
        l->cap = cap;
    }
    local_file_t *f = &l->files[l->n++];
    snprintf(f->rel, sizeof(f->rel), "%s", rel);
    snprintf(f->path, sizeof(f->path), "%s", path);
    f->size = size;
    f->mode = mode;
    l->total += size;
    return 0;
}

/* Regular files only, never following a link. */
static int walk_tree(local_list_t *l, const char *dir, const char *rel, int depth) {
    if (depth > MAX_TREE_DEPTH) return 0;
    DIR *d = opendir(dir);
    if (!d) return 0;
    struct dirent *e;
    int rc = 0;
    while (rc == 0 && (e = readdir(d)) != NULL) {
        if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0) continue;
        char path[1024], sub[256];
        snprintf(path, sizeof(path), "%s/%s", dir, e->d_name);
        int len = snprintf(sub, sizeof(sub), "%s%s%s", rel, rel[0] ? "/" : "", e->d_name);
        if (len < 0 || (size_t)len >= sizeof(sub)) continue; /* too long to restore: not backed up */
        struct stat st;
        if (lstat(path, &st) != 0) continue;
        if (S_ISDIR(st.st_mode)) rc = walk_tree(l, path, sub, depth + 1);
        else if (S_ISREG(st.st_mode) && safe_relative(sub)) rc = local_add(l, sub, path, st.st_size, st.st_mode & 0777);
    }
    closedir(d);
    return rc;
}

static int local_files(const item_t *it, local_list_t *l) {
    memset(l, 0, sizeof(*l));
    if (it->tree) {
        char dir[1024];
        path_of(it->tree, dir, sizeof(dir));
        return walk_tree(l, dir, "", 1);
    }
    for (int i = 0; i < 4 && it->files[i]; i++) {
        char path[1024];
        path_of(it->files[i], path, sizeof(path));
        struct stat st;
        if (lstat(path, &st) == 0 && S_ISREG(st.st_mode)) {
            if (local_add(l, base_name(it->files[i]), path, st.st_size, st.st_mode & 0777) != 0) return -1;
        }
    }
    return 0;
}

/* ---- This device: serial, name, release ---- */

static void board_serial(char *out, size_t out_sz) {
    char path[512];
    out[0] = '\0';
    path_of("/proc/cmdline", path, sizeof(path));
    char *cmd = read_small(path, 4096, NULL);
    if (!cmd) return;
    char *p = strstr(cmd, "androidboot.serialno=");
    if (p) {
        p += strlen("androidboot.serialno=");
        size_t n = strcspn(p, " \t\n");
        if (n >= out_sz) n = out_sz - 1;
        memcpy(out, p, n);
        out[n] = '\0';
    }
    free(cmd);
}

/* A string value of a flat JSON settings file, or "". */
static void settings_string(const char *abs_path, const char *key, char *out, size_t out_sz) {
    char path[512];
    out[0] = '\0';
    path_of(abs_path, path, sizeof(path));
    size_t len = 0;
    char *text = read_small(path, 65536, &len);
    if (!text) return;
    pkg_json_cursor_t c = { text, text + len };
    if (pkg_json_consume(&c, '{') == 0) {
        for (;;) {
            char k[64];
            pkg_json_skip_ws(&c);
            if (c.p < c.end && *c.p == '}') break;
            if (pkg_json_string(&c, k, sizeof(k)) != 0 || pkg_json_consume(&c, ':') != 0) break;
            pkg_json_skip_ws(&c);
            if (strcmp(k, key) == 0 && c.p < c.end && *c.p == '"') {
                if (pkg_json_string(&c, out, out_sz) != 0) out[0] = '\0';
                break;
            }
            if (pkg_json_skip_value(&c) != 0 || (pkg_json_consume(&c, ',') != 0)) break;
        }
    }
    free(text);
}

static void device_name(char *out, size_t out_sz) {
    settings_string("/userdata/cfg/system.json", "device_name", out, out_sz);
    if (out[0]) return;
    /* What the device calls itself while no name is set (devname.Default in the Go code). */
    char path[512], hex[16] = "";
    path_of("/sys/class/net/wlan0/address", path, sizeof(path));
    char *mac = read_small(path, 64, NULL);
    size_t n = 0;
    for (char *p = mac; p && *p && n + 1 < sizeof(hex); p++) {
        if (*p != ':' && *p != '\n') hex[n++] = (char)(*p >= 'a' && *p <= 'f' ? *p - 32 : *p);
    }
    hex[n] = '\0';
    free(mac);
    if (n >= 6) snprintf(out, out_sz, "OpenMixPad-%s", hex + n - 6);
    else snprintf(out, out_sz, "OpenMixPad");
}

static void release_name(char *out, size_t out_sz) {
    char path[512];
    snprintf(out, out_sz, "unknown");
    path_of("/oem/release_stamp", path, sizeof(path));
    char *s = read_small(path, 1024, NULL);
    char *p = s ? strstr(s, "release=") : NULL;
    if (p) {
        p += 8;
        size_t n = strcspn(p, "\n");
        if (n >= out_sz) n = out_sz - 1;
        memcpy(out, p, n);
        out[n] = '\0';
    }
    free(s);
}

/* ---- Writing an archive ---- */

static int tar_header(gzFile gz, const char *name, int64_t size, unsigned mode, long long mtime) {
    uint8_t h[512];
    memset(h, 0, sizeof(h));
    size_t len = strlen(name);
    if (len <= 100) {
        memcpy(h, name, len);
    } else {
        /* ustar: split at a slash into a prefix (155) and a name (100). */
        const char *split = NULL;
        for (const char *p = name + len - 1; p > name; p--) {
            if (*p == '/' && (size_t)(p - name) <= 155 && strlen(p + 1) <= 100) {
                split = p;
                break;
            }
        }
        if (!split) {
            fail("name too long for the archive: %s", name);
            return -1;
        }
        memcpy(h, split + 1, strlen(split + 1));
        memcpy(h + 345, name, (size_t)(split - name));
    }
    snprintf((char *)h + 100, 8, "%07o", mode & 0777);
    snprintf((char *)h + 108, 8, "%07o", 0);
    snprintf((char *)h + 116, 8, "%07o", 0);
    /* A file is at most MAX_TOTAL_BYTES, and the time fits 32 bits until 2106. */
    snprintf((char *)h + 124, 12, "%011o", (unsigned)size);
    snprintf((char *)h + 136, 12, "%011o", (unsigned)(mtime > 0 ? mtime : 0));
    memset(h + 148, ' ', 8);
    h[156] = '0';
    memcpy(h + 257, "ustar", 6);
    memcpy(h + 263, "00", 2);
    unsigned sum = 0;
    for (int i = 0; i < 512; i++) sum += h[i];
    snprintf((char *)h + 148, 7, "%06o", sum);
    h[155] = ' ';
    return gzwrite(gz, h, 512) == 512 ? 0 : -1;
}

static int tar_data(gzFile gz, const void *data, size_t len) {
    static const uint8_t zeros[512];
    if (len && gzwrite(gz, data, (unsigned)len) != (int)len) return -1;
    size_t pad = (512 - len % 512) % 512;
    return (pad && gzwrite(gz, zeros, (unsigned)pad) != (int)pad) ? -1 : 0;
}

typedef struct {
    char *data;
    size_t len, cap;
} buf_t;

static void buf_add(buf_t *b, const char *fmt, ...) {
    char tmp[2048];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(tmp, sizeof(tmp), fmt, ap);
    va_end(ap);
    if (n <= 0) return;
    if ((size_t)n >= sizeof(tmp)) n = (int)sizeof(tmp) - 1;
    if (b->len + (size_t)n + 1 > b->cap) {
        size_t cap = b->cap ? b->cap * 2 : 4096;
        while (b->len + (size_t)n + 1 > cap) cap *= 2;
        char *nd = realloc(b->data, cap);
        if (!nd) return;
        b->data = nd;
        b->cap = cap;
    }
    memcpy(b->data + b->len, tmp, (size_t)n);
    b->len += (size_t)n;
    b->data[b->len] = '\0';
}

static void buf_json_str(buf_t *b, const char *s) {
    buf_add(b, "\"");
    for (; *s; s++) {
        unsigned char c = (unsigned char)*s;
        if (c == '"' || c == '\\') buf_add(b, "\\%c", c);
        else if (c < 0x20) buf_add(b, "\\u%04x", c);
        else buf_add(b, "%c", c);
    }
    buf_add(b, "\"");
}

static int selected(const char *csv, const char *id) {
    if (strcmp(csv, "all") == 0) return 1;
    size_t n = strlen(id);
    for (const char *p = csv; *p;) {
        const char *comma = strchr(p, ',');
        size_t len = comma ? (size_t)(comma - p) : strlen(p);
        if (len == n && strncmp(p, id, n) == 0) return 1;
        p += len;
        if (*p == ',') p++;
    }
    return 0;
}

/* Every id of a list must be known: a typo must not silently leave an item out. */
static int check_ids(const char *csv) {
    if (!csv || !*csv) {
        fail("no item chosen");
        return -1;
    }
    if (strcmp(csv, "all") == 0) return 0;
    for (const char *p = csv; *p;) {
        const char *comma = strchr(p, ',');
        size_t len = comma ? (size_t)(comma - p) : strlen(p);
        char id[32];
        if (len == 0 || len >= sizeof(id)) {
            fail("invalid item list");
            return -1;
        }
        memcpy(id, p, len);
        id[len] = '\0';
        if (!find_item(id)) {
            fail("unknown item %s", id);
            return -1;
        }
        p += len;
        if (*p == ',') p++;
    }
    return 0;
}

static void file_name_part(const char *in, char *out, size_t out_sz) {
    size_t n = 0;
    for (const char *p = in; *p && n + 1 < out_sz; p++) {
        char c = *p;
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-') out[n++] = c;
        else if (n > 0 && out[n - 1] != '-') out[n++] = '-';
    }
    while (n > 0 && out[n - 1] == '-') n--;
    out[n] = '\0';
    if (!out[0]) snprintf(out, out_sz, "device");
}

static int cmd_create(const char *items, const char *out_path) {
    if (check_ids(items) != 0) return 2;
    if (!out_path) {
        fail("missing --out");
        return 2;
    }
    long long now = (long long)time(NULL);
    char name[128], serial[64], release[96];
    device_name(name, sizeof(name));
    board_serial(serial, sizeof(serial));
    release_name(release, sizeof(release));

    local_list_t lists[NITEMS];
    memset(lists, 0, sizeof(lists));
    int64_t total = 0;
    int nfiles = 0, rc = 1;
    buf_t m = { 0 };
    gzFile gz = NULL;
    char tmp[1100];
    snprintf(tmp, sizeof(tmp), "%s.tmp", out_path);

    for (int i = 0; i < NITEMS; i++) {
        if (!selected(items, ITEMS[i].id)) continue;
        if (local_files(&ITEMS[i], &lists[i]) != 0) goto out;
        total += lists[i].total;
        nfiles += lists[i].n;
    }
    if (total > MAX_TOTAL_BYTES || nfiles > MAX_FILES) {
        fail("the chosen items are too large for a backup");
        goto out;
    }

    /* The manifest needs every checksum, so the files are read first (they are small). */
    char **contents = calloc((size_t)(nfiles ? nfiles : 1), sizeof(char *));
    if (!contents) goto out;
    int k = 0;
    buf_add(&m, "{\n  \"format\": %d,\n  \"created\": %lld,\n  \"date_known\": %s,\n  \"device_name\": ", BACKUP_FORMAT,
            now, now >= CLOCK_VALID_FROM ? "true" : "false");
    buf_json_str(&m, name);
    buf_add(&m, ",\n  \"device_id\": ");
    buf_json_str(&m, serial);
    buf_add(&m, ",\n  \"release\": ");
    buf_json_str(&m, release);
    buf_add(&m, ",\n  \"recovery_suite\": ");
    buf_json_str(&m, MIXPAD_VERSION);
    buf_add(&m, ",\n  \"items\": {");
    int first_item = 1;
    for (int i = 0; i < NITEMS; i++) {
        if (!selected(items, ITEMS[i].id) || lists[i].n == 0) continue;
        buf_add(&m, "%s\n    \"%s\": { \"files\": [", first_item ? "" : ",", ITEMS[i].id);
        first_item = 0;
        for (int j = 0; j < lists[i].n; j++, k++) {
            local_file_t *f = &lists[i].files[j];
            size_t len = 0;
            contents[k] = read_small(f->path, (size_t)f->size, &len);
            if (!contents[k] || (int64_t)len != f->size) {
                fail("cannot read %s", f->path);
                goto free_contents;
            }
            sha256_ctx_t ctx;
            uint8_t digest[SHA256_DIGEST_SIZE];
            char hex[SHA256_HEX_SIZE];
            sha256_init(&ctx);
            sha256_update(&ctx, contents[k], len);
            sha256_final(&ctx, digest);
            sha256_hex(digest, hex);
            buf_add(&m, "%s\n      { \"name\": ", j ? "," : "");
            buf_json_str(&m, f->rel);
            buf_add(&m, ", \"size\": %lld, \"mode\": %u, \"sha256\": \"%s\" }", (long long)f->size, f->mode, hex);
        }
        buf_add(&m, "\n    ] }");
    }
    buf_add(&m, "\n  }\n}\n");
    if (!m.data) goto free_contents;

    gz = gzopen(tmp, "wb9");
    if (!gz) {
        fail("cannot write %s: %s", tmp, strerror(errno));
        goto free_contents;
    }
    if (tar_header(gz, MANIFEST_NAME, (int64_t)m.len, 0644, now) != 0 || tar_data(gz, m.data, m.len) != 0) goto write_failed;
    k = 0;
    for (int i = 0; i < NITEMS; i++) {
        if (!selected(items, ITEMS[i].id)) continue;
        for (int j = 0; j < lists[i].n; j++, k++) {
            local_file_t *f = &lists[i].files[j];
            char entry[512];
            snprintf(entry, sizeof(entry), "items/%s/%s", ITEMS[i].id, f->rel);
            if (tar_header(gz, entry, f->size, f->mode, now) != 0 || tar_data(gz, contents[k], (size_t)f->size) != 0) {
                goto write_failed;
            }
        }
    }
    static const uint8_t end[1024];
    if (gzwrite(gz, end, sizeof(end)) != (int)sizeof(end)) goto write_failed;
    int zrc = gzclose(gz);
    gz = NULL;
    if (zrc != Z_OK || rename(tmp, out_path) != 0) {
        fail("cannot write %s", out_path);
        unlink(tmp);
        goto free_contents;
    }

    struct stat st;
    long long size = stat(out_path, &st) == 0 ? (long long)st.st_size : 0;
    char stamp[32] = "", safe[96];
    time_t t = (time_t)now;
    struct tm tm;
    if (now >= CLOCK_VALID_FROM && gmtime_r(&t, &tm)) strftime(stamp, sizeof(stamp), "-%Y%m%d-%H%M", &tm);
    file_name_part(name, safe, sizeof(safe));
    printf("{\"file\":");
    json_str(stdout, out_path);
    printf(",\"name\":\"mixpad-backup-%s%s.tar.gz\",\"size\":%lld,\"files\":%d}\n", safe, stamp, size, nfiles);
    syslog(LOG_INFO, "backup written to %s (%d files)", out_path, nfiles);
    rc = 0;
    goto free_contents;

write_failed:
    if (!g_err[0]) fail("cannot write the archive");
    if (gz) gzclose(gz);
    gz = NULL;
    unlink(tmp);
free_contents:
    for (int i = 0; i < nfiles; i++) free(contents[i]);
    free(contents);
out:
    for (int i = 0; i < NITEMS; i++) free(lists[i].files);
    free(m.data);
    return rc;
}

static int cmd_list(int json) {
    if (json) printf("{\"items\":[");
    for (int i = 0; i < NITEMS; i++) {
        local_list_t l;
        local_files(&ITEMS[i], &l);
        if (json) printf("%s{\"id\":\"%s\",\"files\":%d,\"size\":%lld}", i ? "," : "", ITEMS[i].id, l.n, (long long)l.total);
        else printf("%-14s %3d file(s) %8lld bytes\n", ITEMS[i].id, l.n, (long long)l.total);
        free(l.files);
    }
    if (json) printf("]}\n");
    return 0;
}

/* ---- Reading an archive ---- */

typedef struct {
    char name[256];
    int64_t size;
    unsigned mode;
    char sha256[SHA256_HEX_SIZE];
    int seen;
} afile_t;

typedef struct {
    char id[32];
    const item_t *known;
    afile_t *files;
    int n;
    int64_t total;
} aitem_t;

typedef struct {
    int64_t format, created;
    int date_known;
    char device_name[128], device_id[64], release[96], suite[96];
    aitem_t items[32];
    int nitems, nfiles;
    int64_t total;
} amanifest_t;

static void amanifest_free(amanifest_t *m) {
    for (int i = 0; i < m->nitems; i++) free(m->items[i].files);
    m->nitems = 0;
}

static int j_bool(pkg_json_cursor_t *c, int *out) {
    pkg_json_skip_ws(c);
    if (c->end - c->p >= 4 && memcmp(c->p, "true", 4) == 0) {
        c->p += 4;
        *out = 1;
        return 0;
    }
    if (c->end - c->p >= 5 && memcmp(c->p, "false", 5) == 0) {
        c->p += 5;
        *out = 0;
        return 0;
    }
    return -1;
}

/* Iterates the members of an object: returns 1 with the key, 0 at its end, -1 on a syntax error. */
static int j_member(pkg_json_cursor_t *c, int *first, char *key, size_t key_sz) {
    pkg_json_skip_ws(c);
    if (c->p < c->end && *c->p == '}') {
        c->p++;
        return 0;
    }
    if (!*first && pkg_json_consume(c, ',') != 0) return -1;
    *first = 0;
    if (pkg_json_string(c, key, key_sz) != 0 || pkg_json_consume(c, ':') != 0) return -1;
    return 1;
}

static int parse_file(pkg_json_cursor_t *c, afile_t *f) {
    memset(f, 0, sizeof(*f));
    f->size = -1;
    f->mode = 0600;
    if (pkg_json_consume(c, '{') != 0) return -1;
    int first = 1, r;
    char key[32];
    while ((r = j_member(c, &first, key, sizeof(key))) == 1) {
        int64_t v;
        if (strcmp(key, "name") == 0) {
            if (pkg_json_string(c, f->name, sizeof(f->name)) != 0) return -1;
        } else if (strcmp(key, "size") == 0) {
            if (pkg_json_int64(c, &f->size) != 0) return -1;
        } else if (strcmp(key, "mode") == 0) {
            if (pkg_json_int64(c, &v) != 0) return -1;
            f->mode = (unsigned)v & 0777;
        } else if (strcmp(key, "sha256") == 0) {
            if (pkg_json_string(c, f->sha256, sizeof(f->sha256)) != 0) return -1;
        } else if (pkg_json_skip_value(c) != 0) {
            return -1;
        }
    }
    if (r < 0 || !f->name[0] || f->size < 0 || strlen(f->sha256) != 64) return -1;
    return 0;
}

static int parse_item(pkg_json_cursor_t *c, aitem_t *it, amanifest_t *m) {
    if (pkg_json_consume(c, '{') != 0) return -1;
    int first = 1, r;
    char key[32];
    while ((r = j_member(c, &first, key, sizeof(key))) == 1) {
        if (strcmp(key, "files") != 0) {
            if (pkg_json_skip_value(c) != 0) return -1;
            continue;
        }
        if (pkg_json_consume(c, '[') != 0) return -1;
        pkg_json_skip_ws(c);
        if (c->p < c->end && *c->p == ']') {
            c->p++;
            continue;
        }
        for (;;) {
            if (m->nfiles >= MAX_FILES) return -1;
            afile_t *nf = realloc(it->files, (size_t)(it->n + 1) * sizeof(*nf));
            if (!nf) return -1;
            it->files = nf;
            if (parse_file(c, &it->files[it->n]) != 0) return -1;
            it->total += it->files[it->n].size;
            m->total += it->files[it->n].size;
            it->n++;
            m->nfiles++;
            pkg_json_skip_ws(c);
            if (c->p < c->end && *c->p == ',') {
                c->p++;
                continue;
            }
            if (pkg_json_consume(c, ']') != 0) return -1;
            break;
        }
    }
    return r < 0 ? -1 : 0;
}

static int parse_manifest(const char *text, size_t len, amanifest_t *m) {
    memset(m, 0, sizeof(*m));
    m->format = -1;
    pkg_json_cursor_t c = { text, text + len };
    if (pkg_json_consume(&c, '{') != 0) return -1;
    int first = 1, r;
    char key[32];
    while ((r = j_member(&c, &first, key, sizeof(key))) == 1) {
        if (strcmp(key, "format") == 0) r = pkg_json_int64(&c, &m->format);
        else if (strcmp(key, "created") == 0) r = pkg_json_int64(&c, &m->created);
        else if (strcmp(key, "date_known") == 0) r = j_bool(&c, &m->date_known);
        else if (strcmp(key, "device_name") == 0) r = pkg_json_string(&c, m->device_name, sizeof(m->device_name));
        else if (strcmp(key, "device_id") == 0) r = pkg_json_string(&c, m->device_id, sizeof(m->device_id));
        else if (strcmp(key, "release") == 0) r = pkg_json_string(&c, m->release, sizeof(m->release));
        else if (strcmp(key, "recovery_suite") == 0) r = pkg_json_string(&c, m->suite, sizeof(m->suite));
        else if (strcmp(key, "items") == 0) {
            if (pkg_json_consume(&c, '{') != 0) return -1;
            int ifirst = 1, ir;
            char id[32];
            while ((ir = j_member(&c, &ifirst, id, sizeof(id))) == 1) {
                if (m->nitems >= 32) return -1;
                for (int i = 0; i < m->nitems; i++) {
                    if (strcmp(m->items[i].id, id) == 0) return -1; /* the same item twice */
                }
                aitem_t *it = &m->items[m->nitems++];
                memset(it, 0, sizeof(*it));
                snprintf(it->id, sizeof(it->id), "%s", id);
                it->known = find_item(id);
                if (parse_item(&c, it, m) != 0) return -1;
            }
            if (ir < 0) return -1;
            r = 0;
        } else {
            r = pkg_json_skip_value(&c);
        }
        if (r != 0) return -1;
    }
    return r < 0 ? -1 : 0;
}

static aitem_t *archive_item(amanifest_t *m, const char *id) {
    for (int i = 0; i < m->nitems; i++) {
        if (strcmp(m->items[i].id, id) == 0) return &m->items[i];
    }
    return NULL;
}

/* What to do with each file while reading: NULL to only check it. */
typedef int (*extract_fn)(const aitem_t *it, const afile_t *f, pkg_tar_reader_t *r, void *ctx);

/* Reads the whole archive and checks it (section 4 of the design). With extract, files of the
 * chosen items are handed to it as they come; their checksums were already checked by a first call. */
static int read_archive(const char *path, amanifest_t *m, extract_fn extract, void *ctx) {
    char err[256] = "";
    pkg_tar_reader_t *r = pkg_tar_open(path, err, sizeof(err));
    if (!r) {
        fail("cannot open the archive: %s", err);
        return -1;
    }
    char name[300], type, sha[SHA256_HEX_SIZE];
    int64_t size;
    int rc = -1, nr;
    char *text = NULL;
    memset(m, 0, sizeof(*m));

    if (pkg_tar_next(r, name, sizeof(name), &type, &size, err, sizeof(err)) != 0 ||
        strcmp(name, MANIFEST_NAME) != 0 || type != '0' || size <= 0 || size > MAX_MANIFEST) {
        fail("not a MixPad backup (%s must come first)", MANIFEST_NAME);
        goto out;
    }
    text = malloc((size_t)size + 1);
    if (!text || pkg_tar_payload(r, size, -1, text, (size_t)size, sha, err, sizeof(err)) != 0) {
        fail("cannot read the manifest: %s", err);
        goto out;
    }
    text[size] = '\0';
    if (parse_manifest(text, (size_t)size, m) != 0) {
        fail("the manifest is not valid");
        goto out;
    }
    if (m->format != BACKUP_FORMAT) {
        fail("archive format %lld is not known to this version (it reads format %d)", (long long)m->format,
             BACKUP_FORMAT);
        goto out;
    }
    if (m->nfiles > MAX_FILES || m->total > MAX_TOTAL_BYTES) {
        fail("the archive is larger than a backup can be");
        goto out;
    }
    for (int i = 0; i < m->nitems; i++) {
        aitem_t *it = &m->items[i];
        for (int j = 0; j < it->n; j++) {
            char dest[1024];
            if (!safe_relative(it->files[j].name) ||
                (it->known && destination(it->known, it->files[j].name, dest, sizeof(dest)) != 0)) {
                fail("the archive names a file the item %s does not hold: %s", it->id, it->files[j].name);
                goto out;
            }
            for (int k = 0; k < j; k++) {
                if (strcmp(it->files[k].name, it->files[j].name) == 0) {
                    fail("the archive lists %s/%s twice", it->id, it->files[j].name);
                    goto out;
                }
            }
        }
    }

    while ((nr = pkg_tar_next(r, name, sizeof(name), &type, &size, err, sizeof(err))) == 0) {
        if (type == '5') { /* a directory: nothing to read, nothing to write */
            if (pkg_tar_payload(r, size, -1, NULL, 0, sha, err, sizeof(err)) != 0) break;
            continue;
        }
        if (type != '0') {
            fail("the archive holds something other than a file: %s", name);
            goto out;
        }
        char id[32] = "";
        const char *rest = NULL;
        if (strncmp(name, "items/", 6) == 0) {
            const char *slash = strchr(name + 6, '/');
            if (slash && (size_t)(slash - name - 6) < sizeof(id)) {
                memcpy(id, name + 6, (size_t)(slash - name - 6));
                id[slash - name - 6] = '\0';
                rest = slash + 1;
            }
        }
        aitem_t *it = rest ? archive_item(m, id) : NULL;
        afile_t *f = NULL;
        for (int j = 0; it && j < it->n; j++) {
            if (strcmp(it->files[j].name, rest) == 0) f = &it->files[j];
        }
        if (!f || f->seen) {
            fail("the archive holds a file its manifest does not list: %s", name);
            goto out;
        }
        if (size != f->size) {
            fail("size of %s differs from the manifest", name);
            goto out;
        }
        f->seen = 1;
        if (extract && it->known) {
            if (extract(it, f, r, ctx) != 0) goto out;
        } else if (pkg_tar_payload(r, size, -1, NULL, 0, sha, err, sizeof(err)) != 0) {
            break;
        } else if (strcmp(sha, f->sha256) != 0) {
            fail("checksum of %s differs from the manifest", name);
            goto out;
        }
    }
    if (nr < 0) {
        fail("the archive is damaged: %s", err);
        goto out;
    }
    for (int i = 0; i < m->nitems; i++) {
        for (int j = 0; j < m->items[i].n; j++) {
            if (!m->items[i].files[j].seen) {
                fail("the archive lacks %s/%s", m->items[i].id, m->items[i].files[j].name);
                goto out;
            }
        }
    }
    rc = 0;
out:
    free(text);
    pkg_tar_close(r);
    if (rc != 0) amanifest_free(m);
    return rc;
}

static int cmd_inspect(const char *path, int json) {
    amanifest_t m;
    if (!path) {
        fail("missing the archive");
        return 2;
    }
    if (read_archive(path, &m, NULL, NULL) != 0) return 1;
    char serial[64];
    board_serial(serial, sizeof(serial));
    int same = m.device_id[0] && strcmp(m.device_id, serial) == 0;
    if (json) {
        printf("{\"format\":%lld,\"created\":%lld,\"date_known\":%s,\"device_name\":", (long long)m.format,
               (long long)m.created, m.date_known ? "true" : "false");
        json_str(stdout, m.device_name);
        printf(",\"device_id\":");
        json_str(stdout, m.device_id);
        printf(",\"release\":");
        json_str(stdout, m.release);
        printf(",\"recovery_suite\":");
        json_str(stdout, m.suite);
        printf(",\"same_device\":%s,\"items\":[", same ? "true" : "false");
        for (int i = 0; i < m.nitems; i++) {
            printf("%s{\"id\":", i ? "," : "");
            json_str(stdout, m.items[i].id);
            printf(",\"known\":%s,\"files\":%d,\"size\":%lld}", m.items[i].known ? "true" : "false", m.items[i].n,
                   (long long)m.items[i].total);
        }
        printf("]}\n");
    } else {
        printf("Backup of %s (%s), release %s%s\n", m.device_name, m.device_id, m.release,
               same ? ", this device" : ", another device");
        for (int i = 0; i < m.nitems; i++) {
            printf("  %-14s %3d file(s)%s\n", m.items[i].id, m.items[i].n, m.items[i].known ? "" : "  (not known to this version)");
        }
    }
    amanifest_free(&m);
    return 0;
}

/* The chosen items must all be known and in the archive. */
static int check_chosen(amanifest_t *m, const char *items) {
    if (check_ids(items) != 0) return -1;
    if (strcmp(items, "all") == 0) return 0;
    for (int i = 0; i < NITEMS; i++) {
        if (selected(items, ITEMS[i].id) && !archive_item(m, ITEMS[i].id)) {
            fail("the archive does not hold the item %s", ITEMS[i].id);
            return -1;
        }
    }
    return 0;
}

static int copy_durable(const char *from, const char *to) {
    int in = open(from, O_RDONLY | O_CLOEXEC);
    if (in < 0) return -1;
    char tmp[1100];
    snprintf(tmp, sizeof(tmp), "%s.tmp", to);
    int out = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
    if (out < 0) {
        close(in);
        return -1;
    }
    char buf[65536];
    ssize_t n;
    int rc = 0;
    while ((n = read(in, buf, sizeof(buf))) > 0) {
        if (write(out, buf, (size_t)n) != n) {
            rc = -1;
            break;
        }
    }
    if (n < 0) rc = -1;
    close(in);
    if (fsync(out) != 0) rc = -1;
    close(out);
    if (rc == 0 && rename(tmp, to) != 0) rc = -1;
    if (rc != 0) unlink(tmp);
    else fsync_dir_of(to);
    return rc;
}

static int cmd_request(const char *archive, const char *items, int reset_first, const char *source) {
    amanifest_t m;
    if (!archive) {
        fail("missing --archive");
        return 2;
    }
    if (!source) source = "web";
    if (strcmp(source, "web") != 0 && strcmp(source, "recovery") != 0) {
        fail("--source must be web or recovery");
        return 2;
    }
    if (read_archive(archive, &m, NULL, NULL) != 0) return 1;
    int bad = check_chosen(&m, items);
    amanifest_free(&m);
    if (bad) return 1;

    char dir[512], staged[512], marker[512];
    path_of(STAGE_DIR, dir, sizeof(dir));
    path_of(STAGE_ARCHIVE, staged, sizeof(staged));
    path_of(RESTORE_MARKER, marker, sizeof(marker));
    if (mkdir_p(dir, 0700) != 0 || (strcmp(archive, staged) != 0 && copy_durable(archive, staged) != 0)) {
        fail("cannot stage the archive: %s", strerror(errno));
        return 1;
    }
    /* Written after the archive: a marker always names a complete archive. */
    char text[512];
    snprintf(text, sizeof(text), "archive=%s\nitems=%s\nreset_first=%d\nsource=%s\nrequested=%lld\n", STAGE_ARCHIVE,
             items, reset_first ? 1 : 0, source, (long long)time(NULL));
    if (write_durable(marker, text, strlen(text), 0644) != 0) {
        fail("cannot write %s: %s", RESTORE_MARKER, strerror(errno));
        return 1;
    }
    /* "Erase the settings that are not restored": the factory reset runs first, in the same boot. The
     * Wi-Fi goes too unless it is restored; the page warns about the setup hotspot. */
    if (reset_first && boot_guard_request_reset(g_root, source, 0) != 0) {
        fail("cannot record the factory reset");
        return 1;
    }
    syslog(LOG_WARNING, "settings restore requested (%s, items %s%s): it runs at the next boot", source, items,
           reset_first ? ", after a factory reset" : "");
    printf("requested\n");
    return 0;
}

/* ---- Applying a staged restore at boot ---- */

typedef struct {
    const char *items;
} apply_ctx_t;

static int apply_file(const aitem_t *it, const afile_t *f, pkg_tar_reader_t *r, void *vctx) {
    apply_ctx_t *ctx = vctx;
    char err[256] = "", sha[SHA256_HEX_SIZE];
    if (!selected(ctx->items, it->id)) {
        if (pkg_tar_payload(r, f->size, -1, NULL, 0, sha, err, sizeof(err)) != 0) {
            fail("the archive is damaged: %s", err);
            return -1;
        }
        return 0;
    }
    char dest[1024], tmp[1100];
    if (destination(it->known, f->name, dest, sizeof(dest)) != 0) return -1;
    char parent[1024];
    snprintf(parent, sizeof(parent), "%s", dest);
    char *slash = strrchr(parent, '/');
    if (slash) *slash = '\0';
    if (mkdir_p(parent, 0700) != 0) {
        fail("cannot create %s: %s", parent, strerror(errno));
        return -1;
    }
    snprintf(tmp, sizeof(tmp), "%s.restore-tmp", dest);
    unlink(tmp);
    unsigned mode = (f->mode & 0644) | 0600;
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, mode);
    if (fd < 0) {
        fail("cannot write %s: %s", dest, strerror(errno));
        return -1;
    }
    int rc = pkg_tar_payload(r, f->size, fd, NULL, 0, sha, err, sizeof(err));
    fchmod(fd, mode);
    if (rc != 0 || strcmp(sha, f->sha256) != 0 || fsync(fd) != 0) {
        close(fd);
        unlink(tmp);
        fail("cannot write %s: %s", dest, rc != 0 ? err : "checksum differs");
        return -1;
    }
    close(fd);
    if (rename(tmp, dest) != 0) {
        unlink(tmp);
        fail("cannot write %s: %s", dest, strerror(errno));
        return -1;
    }
    fsync_dir_of(dest);
    /* An older copy must never take over from the restored file. */
    char bak[1100];
    snprintf(bak, sizeof(bak), "%s.bak", dest);
    unlink(bak);
    return 0;
}

static int remove_tree_contents(const char *dir) {
    DIR *d = opendir(dir);
    if (!d) return errno == ENOENT ? 0 : -1;
    struct dirent *e;
    int rc = 0;
    while ((e = readdir(d)) != NULL) {
        if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0) continue;
        char path[1024];
        snprintf(path, sizeof(path), "%s/%s", dir, e->d_name);
        struct stat st;
        if (lstat(path, &st) != 0) continue;
        if (S_ISDIR(st.st_mode)) {
            if (remove_tree_contents(path) != 0 || rmdir(path) != 0) rc = -1;
        } else if (unlink(path) != 0) {
            rc = -1;
        }
    }
    closedir(d);
    return rc;
}

static void drop_request(void) {
    char marker[512], staged[512], dir[512];
    path_of(RESTORE_MARKER, marker, sizeof(marker));
    path_of(STAGE_ARCHIVE, staged, sizeof(staged));
    path_of(STAGE_DIR, dir, sizeof(dir));
    unlink(marker);
    fsync_dir_of(marker);
    unlink(staged);
    rmdir(dir);
}

static int cmd_run(void) {
    char marker[512];
    path_of(RESTORE_MARKER, marker, sizeof(marker));
    char *text = read_small(marker, 2048, NULL);
    if (!text) {
        fail("no restore requested");
        return 1;
    }
    char items[512] = "";
    char *p = strstr(text, "items=");
    if (p) {
        p += 6;
        size_t n = strcspn(p, "\n");
        if (n < sizeof(items)) {
            memcpy(items, p, n);
            items[n] = '\0';
        }
    }
    free(text);
    char staged[512];
    path_of(STAGE_ARCHIVE, staged, sizeof(staged));

    /* Pass 1: the whole archive again, before anything is written. */
    amanifest_t m;
    if (read_archive(staged, &m, NULL, NULL) != 0 || check_chosen(&m, items) != 0) {
        if (m.nitems) amanifest_free(&m);
        drop_request();
        return 1;
    }
    /* A directory item ends as in the archive: what it held before goes first. */
    for (int i = 0; i < NITEMS; i++) {
        if (ITEMS[i].tree && selected(items, ITEMS[i].id) && archive_item(&m, ITEMS[i].id)) {
            char dir[1024];
            path_of(ITEMS[i].tree, dir, sizeof(dir));
            if (remove_tree_contents(dir) != 0) {
                fail("cannot empty %s", ITEMS[i].tree);
                amanifest_free(&m);
                drop_request();
                return 1;
            }
        }
    }
    amanifest_free(&m);

    /* Pass 2: write the chosen items. */
    apply_ctx_t ctx = { items };
    if (read_archive(staged, &m, apply_file, &ctx) != 0) {
        drop_request();
        return 1;
    }
    amanifest_free(&m);
    sync();
    drop_request();
    sync();
    syslog(LOG_WARNING, "settings restored (items %s)", items);
    printf("done\n");
    return 0;
}

/* ---- Command line ---- */

static void usage(void) {
    fprintf(stderr,
            "Usage:\n"
            "  mixpad_updater backup --list [--json] [--root DIR]\n"
            "  mixpad_updater backup --create --items IDS|all --out FILE [--root DIR]\n"
            "  mixpad_updater restore --inspect FILE [--json] [--root DIR]\n"
            "  mixpad_updater restore --request --archive FILE --items IDS|all [--reset-first] [--source web|recovery] [--root DIR]\n"
            "  mixpad_updater restore --run [--root DIR]\n");
}

int backup_cli(int argc, char **argv) {
    if (argc < 3) {
        usage();
        return 2;
    }
    const char *group = argv[1], *cmd = argv[2];
    const char *items = NULL, *out = NULL, *archive = NULL, *source = NULL, *file = NULL;
    int json = 0, reset_first = 0;
    for (int i = 3; i < argc; i++) {
        if (strcmp(argv[i], "--root") == 0 && i + 1 < argc) g_root = argv[++i];
        else if (strcmp(argv[i], "--items") == 0 && i + 1 < argc) items = argv[++i];
        else if (strcmp(argv[i], "--out") == 0 && i + 1 < argc) out = argv[++i];
        else if (strcmp(argv[i], "--archive") == 0 && i + 1 < argc) archive = argv[++i];
        else if (strcmp(argv[i], "--source") == 0 && i + 1 < argc) source = argv[++i];
        else if (strcmp(argv[i], "--json") == 0) json = 1;
        else if (strcmp(argv[i], "--reset-first") == 0) reset_first = 1;
        else if (argv[i][0] != '-' && !file) file = argv[i];
        else {
            fprintf(stderr, "Unknown option: %s\n", argv[i]);
            return 2;
        }
    }
    openlog("mixpad_updater", LOG_PID | LOG_NDELAY, LOG_DAEMON);
    g_err[0] = '\0';
    int rc = 2;
    if (strcmp(group, "backup") == 0 && strcmp(cmd, "--list") == 0) rc = cmd_list(json);
    else if (strcmp(group, "backup") == 0 && strcmp(cmd, "--create") == 0) rc = cmd_create(items, out);
    else if (strcmp(group, "restore") == 0 && strcmp(cmd, "--inspect") == 0) rc = cmd_inspect(file, json);
    else if (strcmp(group, "restore") == 0 && strcmp(cmd, "--request") == 0) rc = cmd_request(archive, items, reset_first, source);
    else if (strcmp(group, "restore") == 0 && strcmp(cmd, "--run") == 0) rc = cmd_run();
    else {
        usage();
        return 2;
    }
    if (rc != 0 && g_err[0]) {
        fprintf(stderr, "%s\n", g_err);
        printf("error=%s\n", g_err);
        syslog(LOG_ERR, "%s %s: %s", group, cmd, g_err);
    }
    return rc;
}
