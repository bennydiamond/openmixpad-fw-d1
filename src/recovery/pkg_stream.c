/*
 * pkg_stream.c - Two-pass streaming .tar.gz validator and extractor for MixPad v2 packages.
 *
 * Uses libz (gzip) + POSIX ustar reader + standalone SHA-256 without staging full
 * payload trees into /tmp.
 */

#define _GNU_SOURCE
#include "pkg_stream.h"

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <libgen.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>
#include <zlib.h>

#define STREAM_CHUNK_SIZE 65536
#define TAR_BLOCK_SIZE    512

static void set_err(char *err, size_t err_sz, const char *fmt, ...) {
    if (!err || err_sz == 0) return;
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(err, err_sz, fmt, ap);
    va_end(ap);
}

void pkg_manifest_init(pkg_manifest_t *m) {
    memset(m, 0, sizeof(*m));
}

void pkg_manifest_free(pkg_manifest_t *m) {
    free(m->recovery);
    free(m->files);
    memset(m, 0, sizeof(*m));
}

/* ---- Minimal strict JSON parser tailored to manifest.json / update-manifest.json ---- */

typedef pkg_json_cursor_t json_cursor_t;

static void j_skip_ws(json_cursor_t *c) {
    while (c->p < c->end) {
        unsigned char ch = (unsigned char)*c->p;
        if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') {
            c->p++;
        } else {
            break;
        }
    }
}

static int j_consume(json_cursor_t *c, char expected) {
    j_skip_ws(c);
    if (c->p < c->end && *c->p == expected) {
        c->p++;
        return 0;
    }
    return -1;
}

static int j_parse_string(json_cursor_t *c, char *out, size_t out_sz) {
    j_skip_ws(c);
    if (c->p >= c->end || *c->p != '"') return -1;
    c->p++;

    size_t len = 0;
    while (c->p < c->end) {
        char ch = *c->p++;
        if (ch == '"') {
            if (out && out_sz > 0) {
                if (len >= out_sz) return -1;
                out[len] = '\0';
            }
            return 0;
        }
        if ((unsigned char)ch < 0x20) return -1;
        if (ch == '\\') {
            if (c->p >= c->end) return -1;
            char esc = *c->p++;
            switch (esc) {
                case '"':  ch = '"'; break;
                case '\\': ch = '\\'; break;
                case '/':  ch = '/'; break;
                case 'b':  ch = '\b'; break;
                case 'f':  ch = '\f'; break;
                case 'n':  ch = '\n'; break;
                case 'r':  ch = '\r'; break;
                case 't':  ch = '\t'; break;
                case 'u': {
                    if (c->end - c->p < 4) return -1;
                    unsigned int code = 0;
                    for (int k = 0; k < 4; k++) {
                        char h = c->p[k];
                        code <<= 4;
                        if (h >= '0' && h <= '9') code |= (unsigned int)(h - '0');
                        else if (h >= 'a' && h <= 'f') code |= (unsigned int)(h - 'a' + 10);
                        else if (h >= 'A' && h <= 'F') code |= (unsigned int)(h - 'A' + 10);
                        else return -1;
                    }
                    c->p += 4;
                    if (code > 0x7Fu) return -1; /* only ASCII escapes needed in paths/versions */
                    ch = (char)code;
                    break;
                }
                default:
                    return -1;
            }
        }
        if (out && out_sz > 0) {
            if (len + 1 >= out_sz) return -1;
            out[len++] = ch;
        }
    }
    return -1;
}

static int j_parse_int64(json_cursor_t *c, int64_t *out) {
    j_skip_ws(c);
    if (c->p >= c->end) return -1;
    int sign = 1;
    if (*c->p == '-') {
        sign = -1;
        c->p++;
    }
    if (c->p >= c->end || *c->p < '0' || *c->p > '9') return -1;
    uint64_t val = 0;
    while (c->p < c->end && *c->p >= '0' && *c->p <= '9') {
        uint64_t digit = (uint64_t)(*c->p - '0');
        if (val > (UINT64_MAX - digit) / 10ULL) return -1;
        val = val * 10ULL + digit;
        c->p++;
    }
    if (c->p < c->end && (*c->p == '.' || *c->p == 'e' || *c->p == 'E')) return -1;
    if (sign < 0) {
        if (val > 9223372036854775807ULL) return -1;
        *out = -(int64_t)val;
    } else {
        if (val > 9223372036854775807ULL) return -1;
        *out = (int64_t)val;
    }
    return 0;
}

static int j_skip_value(json_cursor_t *c);

static int j_skip_array(json_cursor_t *c) {
    if (j_consume(c, '[') != 0) return -1;
    j_skip_ws(c);
    if (c->p < c->end && *c->p == ']') {
        c->p++;
        return 0;
    }
    for (;;) {
        if (j_skip_value(c) != 0) return -1;
        j_skip_ws(c);
        if (c->p >= c->end) return -1;
        if (*c->p == ']') {
            c->p++;
            return 0;
        }
        if (*c->p != ',') return -1;
        c->p++;
    }
}

static int j_skip_object(json_cursor_t *c) {
    if (j_consume(c, '{') != 0) return -1;
    j_skip_ws(c);
    if (c->p < c->end && *c->p == '}') {
        c->p++;
        return 0;
    }
    for (;;) {
        if (j_parse_string(c, NULL, 0) != 0) return -1;
        if (j_consume(c, ':') != 0) return -1;
        if (j_skip_value(c) != 0) return -1;
        j_skip_ws(c);
        if (c->p >= c->end) return -1;
        if (*c->p == '}') {
            c->p++;
            return 0;
        }
        if (*c->p != ',') return -1;
        c->p++;
    }
}

static int j_skip_value(json_cursor_t *c) {
    j_skip_ws(c);
    if (c->p >= c->end) return -1;
    char ch = *c->p;
    if (ch == '"') return j_parse_string(c, NULL, 0);
    if (ch == '{') return j_skip_object(c);
    if (ch == '[') return j_skip_array(c);
    if (c->end - c->p >= 4 && memcmp(c->p, "true", 4) == 0) { c->p += 4; return 0; }
    if (c->end - c->p >= 5 && memcmp(c->p, "false", 5) == 0) { c->p += 5; return 0; }
    if (c->end - c->p >= 4 && memcmp(c->p, "null", 4) == 0) { c->p += 4; return 0; }
    if (ch == '-' || (ch >= '0' && ch <= '9')) {
        if (*c->p == '-') c->p++;
        if (c->p >= c->end || *c->p < '0' || *c->p > '9') return -1;
        while (c->p < c->end && ((*c->p >= '0' && *c->p <= '9') || *c->p == '.' ||
               *c->p == 'e' || *c->p == 'E' || *c->p == '+' || *c->p == '-')) {
            c->p++;
        }
        return 0;
    }
    return -1;
}

static int j_parse_file_entry(json_cursor_t *c, pkg_file_entry_t *e) {
    memset(e, 0, sizeof(*e));
    e->size = -1;
    if (j_consume(c, '{') != 0) return -1;
    j_skip_ws(c);
    if (c->p < c->end && *c->p == '}') {
        c->p++;
        return 0;
    }

    unsigned seen = 0;
    for (;;) {
        char key[32];
        if (j_parse_string(c, key, sizeof(key)) != 0) return -1;
        if (j_consume(c, ':') != 0) return -1;

        /* Unknown keys are skipped (forward compatibility); duplicate known keys are ambiguous
         * between parsers and are rejected. */
        static const char *const known[] = { "path", "mode", "size", "sha256", "component", "version" };
        for (unsigned k = 0; k < sizeof(known) / sizeof(known[0]); k++) {
            if (strcmp(key, known[k]) == 0) {
                if (seen & (1u << k)) return -1;
                seen |= 1u << k;
            }
        }

        if (strcmp(key, "path") == 0) {
            if (j_parse_string(c, e->path, sizeof(e->path)) != 0) return -1;
        } else if (strcmp(key, "mode") == 0) {
            int64_t v = 0;
            if (j_parse_int64(c, &v) != 0 || v < 0 || v > 07777) return -1;
            e->mode = (uint32_t)v;
        } else if (strcmp(key, "size") == 0) {
            int64_t v = 0;
            if (j_parse_int64(c, &v) != 0 || v < 0) return -1;
            e->size = v;
        } else if (strcmp(key, "sha256") == 0) {
            if (j_parse_string(c, e->sha256, sizeof(e->sha256)) != 0) return -1;
        } else if (strcmp(key, "component") == 0) {
            if (j_parse_string(c, e->component, sizeof(e->component)) != 0) return -1;
        } else if (strcmp(key, "version") == 0) {
            if (j_parse_string(c, e->version, sizeof(e->version)) != 0) return -1;
        } else {
            if (j_skip_value(c) != 0) return -1;
        }

        j_skip_ws(c);
        if (c->p >= c->end) return -1;
        if (*c->p == '}') {
            c->p++;
            return 0;
        }
        if (*c->p != ',') return -1;
        c->p++;
    }
}

static int j_parse_entry_array(json_cursor_t *c, pkg_file_entry_t **arr_out, size_t *count_out) {
    if (j_consume(c, '[') != 0) return -1;
    j_skip_ws(c);
    if (c->p < c->end && *c->p == ']') {
        c->p++;
        return 0;
    }

    size_t cap = 16;
    size_t count = 0;
    pkg_file_entry_t *arr = calloc(cap, sizeof(*arr));
    if (!arr) return -1;

    for (;;) {
        if (count >= PKG_MAX_ENTRIES) {
            free(arr);
            return -1;
        }
        if (count == cap) {
            cap *= 2;
            if (cap > PKG_MAX_ENTRIES) cap = PKG_MAX_ENTRIES;
            pkg_file_entry_t *next = realloc(arr, cap * sizeof(*arr));
            if (!next) {
                free(arr);
                return -1;
            }
            arr = next;
        }
        if (j_parse_file_entry(c, &arr[count]) != 0) {
            free(arr);
            return -1;
        }
        count++;

        j_skip_ws(c);
        if (c->p >= c->end) {
            free(arr);
            return -1;
        }
        if (*c->p == ']') {
            c->p++;
            *arr_out = arr;
            *count_out = count;
            return 0;
        }
        if (*c->p != ',') {
            free(arr);
            return -1;
        }
        c->p++;
    }
}

static int is_valid_sha256_hex(const char *s) {
    if (strlen(s) != 64) return 0;
    for (int i = 0; i < 64; i++) {
        char ch = s[i];
        if (!((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f'))) {
            return 0;
        }
    }
    return 1;
}

static int is_clean_abs_path(const char *p) {
    if (!p || p[0] != '/') return 0;
    size_t len = strlen(p);
    if (len < 2 || p[len - 1] == '/') return 0;
    if (strstr(p, "//") != NULL) return 0;

    const char *seg = p + 1;
    while (*seg) {
        const char *slash = strchr(seg, '/');
        size_t slen = slash ? (size_t)(slash - seg) : strlen(seg);
        if (slen == 0) return 0;
        if ((slen == 1 && seg[0] == '.') || (slen == 2 && seg[0] == '.' && seg[1] == '.')) {
            return 0;
        }
        if (!slash) break;
        seg = slash + 1;
    }
    return 1;
}

static int validate_entry(const pkg_file_entry_t *e, int is_recovery, char *err, size_t err_sz) {
    if (!is_clean_abs_path(e->path)) {
        set_err(err, err_sz, "invalid manifest path: %s", e->path);
        return -1;
    }
    if (is_recovery) {
        if (strncmp(e->path, PKG_RECOVERY_PREFIX, strlen(PKG_RECOVERY_PREFIX)) != 0) {
            set_err(err, err_sz, "recovery entry must reside under %s: %s", PKG_RECOVERY_PREFIX, e->path);
            return -1;
        }
    } else {
        if (strncmp(e->path, "/oem/", 5) != 0 && strncmp(e->path, "/userdata/", 10) != 0) {
            set_err(err, err_sz, "payload path must reside under /oem/ or /userdata/: %s", e->path);
            return -1;
        }
    }
    if (e->size < 0) {
        set_err(err, err_sz, "missing or negative size for %s", e->path);
        return -1;
    }
    if (!is_valid_sha256_hex(e->sha256)) {
        set_err(err, err_sz, "invalid sha256 for %s", e->path);
        return -1;
    }
    return 0;
}

static int validate_manifest(const pkg_manifest_t *m, int require_v2, char *err, size_t err_sz) {
    if (require_v2) {
        if (m->format_version != PKG_FORMAT_VERSION) {
            set_err(err, err_sz, "unsupported manifest format_version %d (want %d)",
                    m->format_version, PKG_FORMAT_VERSION);
            return -1;
        }
        if (strcmp(m->type, "full") != 0 && strcmp(m->type, "ui") != 0) {
            set_err(err, err_sz, "unsupported package type '%s' (want 'full' or 'ui')", m->type);
            return -1;
        }
    }
    if (!m->version[0]) {
        set_err(err, err_sz, "manifest missing version");
        return -1;
    }
    if (require_v2) {
        for (size_t i = 0; i < m->file_count; i++) {
            if (strcmp(m->files[i].path, PKG_RELEASE_STAMP_PATH) == 0 && strcmp(m->type, "full") != 0) {
                set_err(err, err_sz, "%s is only valid in full packages", PKG_RELEASE_STAMP_PATH);
                return -1;
            }
        }
    }
    if (m->complete && require_v2) {
        /* A `complete` package declares itself the full snapshot, which authorises deleting
         * everything else the updater tracked. Only accept it if it carries the whole
         * boot + emergency-recovery chain, so a bad build can never strand the device. */
        static const char *const need_files[] = {
            "/oem/system_init.sh", "/oem/user_services.sh", "/oem/wifi_failover.sh", NULL
        };
        static const char *const need_recovery[] = {
            PKG_RECOVERY_PREFIX "mixpad_updater", PKG_RECOVERY_PREFIX "mixpad_recovery_web",
            PKG_RECOVERY_PREFIX "mixpad_recovery_lcd", NULL
        };
        if (strcmp(m->type, "full") != 0) {
            set_err(err, err_sz, "'complete' is only valid for full packages");
            return -1;
        }
        for (int k = 0; need_files[k]; k++) {
            int found = 0;
            for (size_t i = 0; i < m->file_count && !found; i++) found = strcmp(m->files[i].path, need_files[k]) == 0;
            if (!found) {
                set_err(err, err_sz, "complete package is missing required %s", need_files[k]);
                return -1;
            }
        }
        for (int k = 0; need_recovery[k]; k++) {
            int found = 0;
            for (size_t i = 0; i < m->recovery_count && !found; i++) found = strcmp(m->recovery[i].path, need_recovery[k]) == 0;
            if (!found) {
                set_err(err, err_sz, "complete package is missing required recovery tool %s", need_recovery[k]);
                return -1;
            }
        }
    }
    if (m->file_count == 0) {
        set_err(err, err_sz, "manifest contains no files");
        return -1;
    }

    for (size_t i = 0; i < m->recovery_count; i++) {
        if (validate_entry(&m->recovery[i], 1, err, err_sz) != 0) return -1;
        for (size_t j = 0; j < i; j++) {
            if (strcmp(m->recovery[i].path, m->recovery[j].path) == 0) {
                set_err(err, err_sz, "duplicate recovery path: %s", m->recovery[i].path);
                return -1;
            }
        }
    }

    for (size_t i = 0; i < m->file_count; i++) {
        if (validate_entry(&m->files[i], 0, err, err_sz) != 0) return -1;
        for (size_t j = 0; j < i; j++) {
            if (strcmp(m->files[i].path, m->files[j].path) == 0) {
                set_err(err, err_sz, "duplicate file path: %s", m->files[i].path);
                return -1;
            }
        }
    }
    return 0;
}

static int parse_manifest_json_internal(const char *json, size_t len, int require_v2,
                                        pkg_manifest_t *out, char *err, size_t err_sz) {
    pkg_manifest_free(out);
    json_cursor_t c = { .p = json, .end = json + len };
    if (j_consume(&c, '{') != 0) {
        set_err(err, err_sz, "manifest JSON must be an object");
        return -1;
    }
    j_skip_ws(&c);
    if (c.p < c.end && *c.p == '}') {
        set_err(err, err_sz, "empty manifest JSON");
        return -1;
    }

    unsigned seen_keys = 0;
    for (;;) {
        char key[32];
        if (j_parse_string(&c, key, sizeof(key)) != 0) {
            set_err(err, err_sz, "invalid JSON key in manifest");
            pkg_manifest_free(out);
            return -1;
        }
        if (j_consume(&c, ':') != 0) {
            set_err(err, err_sz, "expected ':' in manifest JSON");
            pkg_manifest_free(out);
            return -1;
        }

        /* Unknown keys are ignored so newer packages stay readable; duplicate known keys are not. */
        static const char *const known_keys[] = { "format_version", "type", "version", "recovery", "files" };
        for (unsigned k = 0; k < sizeof(known_keys) / sizeof(known_keys[0]); k++) {
            if (strcmp(key, known_keys[k]) == 0) {
                if (seen_keys & (1u << k)) {
                    set_err(err, err_sz, "duplicate key '%s' in manifest", key);
                    pkg_manifest_free(out);
                    return -1;
                }
                seen_keys |= 1u << k;
            }
        }

        if (strcmp(key, "format_version") == 0) {
            int64_t v = 0;
            if (j_parse_int64(&c, &v) != 0) {
                set_err(err, err_sz, "invalid format_version");
                pkg_manifest_free(out);
                return -1;
            }
            out->format_version = (int)v;
        } else if (strcmp(key, "type") == 0) {
            if (j_parse_string(&c, out->type, sizeof(out->type)) != 0) {
                set_err(err, err_sz, "invalid type in manifest");
                pkg_manifest_free(out);
                return -1;
            }
        } else if (strcmp(key, "version") == 0) {
            if (j_parse_string(&c, out->version, sizeof(out->version)) != 0) {
                set_err(err, err_sz, "invalid version in manifest");
                pkg_manifest_free(out);
                return -1;
            }
        } else if (strcmp(key, "recovery") == 0) {
            if (j_parse_entry_array(&c, &out->recovery, &out->recovery_count) != 0) {
                set_err(err, err_sz, "invalid recovery array in manifest");
                pkg_manifest_free(out);
                return -1;
            }
        } else if (strcmp(key, "files") == 0) {
            if (j_parse_entry_array(&c, &out->files, &out->file_count) != 0) {
                set_err(err, err_sz, "invalid files array in manifest");
                pkg_manifest_free(out);
                return -1;
            }
        } else {
            if (j_skip_value(&c) != 0) {
                set_err(err, err_sz, "invalid JSON value for key '%s'", key);
                pkg_manifest_free(out);
                return -1;
            }
        }

        j_skip_ws(&c);
        if (c.p >= c.end) {
            set_err(err, err_sz, "unexpected EOF in manifest JSON");
            pkg_manifest_free(out);
            return -1;
        }
        if (*c.p == '}') {
            c.p++;
            break;
        }
        if (*c.p != ',') {
            set_err(err, err_sz, "expected ',' or '}' in manifest JSON");
            pkg_manifest_free(out);
            return -1;
        }
        c.p++;
    }

    j_skip_ws(&c);
    if (c.p != c.end) {
        set_err(err, err_sz, "trailing data after manifest JSON");
        pkg_manifest_free(out);
        return -1;
    }

    /* A package is a complete release snapshot iff it ships the release stamp (a normal payload
     * entry, so manifest.json needs no extra field and older parsers still accept it). */
    out->complete = 0;
    if (strcmp(out->type, "full") == 0) {
        for (size_t i = 0; i < out->file_count; i++) {
            if (strcmp(out->files[i].path, PKG_RELEASE_STAMP_PATH) == 0) out->complete = 1;
        }
    }

    if (validate_manifest(out, require_v2, err, err_sz) != 0) {
        pkg_manifest_free(out);
        return -1;
    }
    return 0;
}

int pkg_parse_manifest_json(const char *json, size_t len, pkg_manifest_t *out, char *err, size_t err_sz) {
    return parse_manifest_json_internal(json, len, 1, out, err, err_sz);
}

/* ---- Streaming gzip + POSIX ustar reader ---- */

typedef struct {
    FILE *fp;
    z_stream zs;
    uint8_t in_buf[STREAM_CHUNK_SIZE];
    uint8_t out_buf[STREAM_CHUNK_SIZE];
    size_t out_pos;
    size_t out_len;
    int z_eof;
} gz_reader_t;

static int gz_reader_open(gz_reader_t *gr, const char *path, char *err, size_t err_sz) {
    memset(gr, 0, sizeof(*gr));
    gr->fp = fopen(path, "rbe"); /* "e": close-on-exec, so a daemon started later does not inherit the package */
    if (!gr->fp) {
        set_err(err, err_sz, "open archive %s: %s", path, strerror(errno));
        return -1;
    }
    if (inflateInit2(&gr->zs, 16 + MAX_WBITS) != Z_OK) {
        fclose(gr->fp);
        gr->fp = NULL;
        set_err(err, err_sz, "zlib inflateInit2 failed");
        return -1;
    }
    return 0;
}

static void gz_reader_close(gz_reader_t *gr) {
    inflateEnd(&gr->zs);
    if (gr->fp) {
        fclose(gr->fp);
        gr->fp = NULL;
    }
}

/* Reads exact `want` decompressed bytes. Returns 0 on success, 1 on clean EOF (0 bytes left), -1 on error. */
static int gz_read_exact(gz_reader_t *gr, uint8_t *dst, size_t want, int allow_clean_eof, char *err, size_t err_sz) {
    size_t got = 0;
    while (got < want) {
        if (gr->out_pos < gr->out_len) {
            size_t avail = gr->out_len - gr->out_pos;
            size_t take = (want - got) < avail ? (want - got) : avail;
            if (dst) {
                memcpy(dst + got, gr->out_buf + gr->out_pos, take);
            }
            gr->out_pos += take;
            got += take;
            continue;
        }

        if (gr->z_eof) {
            if (got == 0 && allow_clean_eof) {
                return 1;
            }
            set_err(err, err_sz, "unexpected end of compressed archive");
            return -1;
        }

        if (gr->zs.avail_in == 0) {
            size_t nr = fread(gr->in_buf, 1, sizeof(gr->in_buf), gr->fp);
            if (nr == 0) {
                if (ferror(gr->fp)) {
                    set_err(err, err_sz, "read archive failed: %s", strerror(errno));
                } else {
                    set_err(err, err_sz, "truncated gzip stream");
                }
                return -1;
            }
            gr->zs.next_in = gr->in_buf;
            gr->zs.avail_in = (uInt)nr;
        }

        gr->zs.next_out = gr->out_buf;
        gr->zs.avail_out = sizeof(gr->out_buf);
        int zrc = inflate(&gr->zs, Z_NO_FLUSH);
        if (zrc != Z_OK && zrc != Z_STREAM_END) {
            set_err(err, err_sz, "corrupt gzip data (zlib err %d)", zrc);
            return -1;
        }
        gr->out_pos = 0;
        gr->out_len = sizeof(gr->out_buf) - gr->zs.avail_out;
        if (zrc == Z_STREAM_END) {
            gr->z_eof = 1;
        }
    }
    return 0;
}

typedef struct {
    char name[260];
    char typeflag;
    int64_t size;
} tar_header_t;

static int parse_tar_octal(const uint8_t *buf, size_t len, int64_t *out) {
    /* GNU base-256 extension (top bit set) for huge sizes if ever encountered */
    if (len > 0 && (buf[0] & 0x80u) != 0) {
        if ((buf[0] & 0x40u) != 0) return -1; /* negative */
        uint64_t val = (uint64_t)(buf[0] & 0x3Fu);
        for (size_t i = 1; i < len; i++) {
            if (val > (UINT64_MAX >> 8)) return -1;
            val = (val << 8) | buf[i];
        }
        if (val > 9223372036854775807ULL) return -1;
        *out = (int64_t)val;
        return 0;
    }

    size_t i = 0;
    while (i < len && (buf[i] == ' ' || buf[i] == '\0')) i++;
    if (i == len) {
        *out = 0;
        return 0;
    }
    uint64_t val = 0;
    for (; i < len; i++) {
        if (buf[i] == '\0' || buf[i] == ' ') break;
        if (buf[i] < '0' || buf[i] > '7') return -1;
        if (val > (UINT64_MAX >> 3)) return -1;
        val = (val << 3) | (uint64_t)(buf[i] - '0');
    }
    if (val > 9223372036854775807ULL) return -1;
    *out = (int64_t)val;
    return 0;
}

static int verify_tar_checksum(const uint8_t blk[TAR_BLOCK_SIZE]) {
    int64_t expected = 0;
    if (parse_tar_octal(blk + 148, 8, &expected) != 0) return -1;
    uint32_t sum = 0;
    for (int i = 0; i < TAR_BLOCK_SIZE; i++) {
        sum += (i >= 148 && i < 156) ? (uint32_t)' ' : (uint32_t)blk[i];
    }
    return ((int64_t)sum == expected) ? 0 : -1;
}

static int is_zero_block(const uint8_t blk[TAR_BLOCK_SIZE]) {
    for (int i = 0; i < TAR_BLOCK_SIZE; i++) {
        if (blk[i] != 0) return 0;
    }
    return 1;
}

/* Reads next tar entry header. Returns 0 on entry, 1 on tar EOF, -1 on error. */
static int tar_next_header(gz_reader_t *gr, tar_header_t *hdr, char *err, size_t err_sz) {
    uint8_t blk[TAR_BLOCK_SIZE];
    int rc = gz_read_exact(gr, blk, TAR_BLOCK_SIZE, 1, err, err_sz);
    if (rc != 0) return rc;

    if (is_zero_block(blk)) {
        /* Drain remaining zero blocks to reach Z_STREAM_END so gzip trailer CRC is verified. */
        while (!gr->z_eof || gr->out_pos < gr->out_len) {
            rc = gz_read_exact(gr, blk, TAR_BLOCK_SIZE, 1, err, err_sz);
            if (rc == 1) break;
            if (rc < 0) return -1;
            if (!is_zero_block(blk)) {
                set_err(err, err_sz, "unexpected tar data after EOF marker");
                return -1;
            }
        }
        if (!gr->z_eof) {
            set_err(err, err_sz, "missing gzip stream end");
            return -1;
        }
        return 1;
    }

    if (verify_tar_checksum(blk) != 0) {
        set_err(err, err_sz, "invalid tar header checksum");
        return -1;
    }

    char name[101];
    char prefix[156];
    memcpy(name, blk, 100);
    name[100] = '\0';
    memcpy(prefix, blk + 345, 155);
    prefix[155] = '\0';

    if (prefix[0]) {
        snprintf(hdr->name, sizeof(hdr->name), "%s/%s", prefix, name);
    } else {
        snprintf(hdr->name, sizeof(hdr->name), "%s", name);
    }
    hdr->typeflag = (char)blk[156];
    if (hdr->typeflag == '\0') hdr->typeflag = '0';

    if (parse_tar_octal(blk + 124, 12, &hdr->size) != 0 || hdr->size < 0) {
        set_err(err, err_sz, "invalid tar entry size for %s", hdr->name);
        return -1;
    }
    return 0;
}

static int tar_skip_padding(gz_reader_t *gr, int64_t size, char *err, size_t err_sz) {
    size_t rem = (size_t)(size % TAR_BLOCK_SIZE);
    if (rem == 0) return 0;
    size_t pad = TAR_BLOCK_SIZE - rem;
    uint8_t sink[TAR_BLOCK_SIZE];
    return gz_read_exact(gr, sink, pad, 0, err, err_sz);
}

static int tar_stream_payload(gz_reader_t *gr, int64_t size, int out_fd,
                              const pkg_file_entry_t *expected, char *err, size_t err_sz) {
    if (expected && size != expected->size) {
        set_err(err, err_sz, "size mismatch for %s (archive=%lld manifest=%lld)",
                expected->path, (long long)size, (long long)expected->size);
        return -1;
    }

    sha256_ctx_t ctx;
    sha256_init(&ctx);

    uint8_t buf[STREAM_CHUNK_SIZE];
    int64_t remaining = size;
    while (remaining > 0) {
        size_t want = (remaining > (int64_t)sizeof(buf)) ? sizeof(buf) : (size_t)remaining;
        if (gz_read_exact(gr, buf, want, 0, err, err_sz) != 0) {
            return -1;
        }
        sha256_update(&ctx, buf, want);
        if (out_fd >= 0) {
            size_t off = 0;
            while (off < want) {
                ssize_t nw = write(out_fd, buf + off, want - off);
                if (nw < 0) {
                    if (errno == EINTR) continue;
                    set_err(err, err_sz, "write %s: %s",
                            expected ? expected->path : "payload", strerror(errno));
                    return -1;
                }
                off += (size_t)nw;
            }
        }
        remaining -= (int64_t)want;
    }

    if (tar_skip_padding(gr, size, err, err_sz) != 0) {
        return -1;
    }

    if (expected) {
        uint8_t digest[SHA256_DIGEST_SIZE];
        char hex[SHA256_HEX_SIZE];
        sha256_final(&ctx, digest);
        sha256_hex(digest, hex);
        if (strcmp(hex, expected->sha256) != 0) {
            set_err(err, err_sz, "SHA-256 mismatch for %s", expected->path);
            return -1;
        }
    }
    return 0;
}

/* ---- Generic reader API (pkg_stream.h): the same JSON and tar code, for other archive formats ---- */

void pkg_json_skip_ws(pkg_json_cursor_t *c) { j_skip_ws(c); }
int pkg_json_consume(pkg_json_cursor_t *c, char expected) { return j_consume(c, expected); }
int pkg_json_string(pkg_json_cursor_t *c, char *out, size_t out_sz) { return j_parse_string(c, out, out_sz); }
int pkg_json_int64(pkg_json_cursor_t *c, int64_t *out) { return j_parse_int64(c, out); }
int pkg_json_skip_value(pkg_json_cursor_t *c) { return j_skip_value(c); }

struct pkg_tar_reader {
    gz_reader_t gr;
};

pkg_tar_reader_t *pkg_tar_open(const char *path, char *err, size_t err_sz) {
    pkg_tar_reader_t *r = malloc(sizeof(*r));
    if (!r) {
        set_err(err, err_sz, "out of memory");
        return NULL;
    }
    if (gz_reader_open(&r->gr, path, err, err_sz) != 0) {
        free(r);
        return NULL;
    }
    return r;
}

int pkg_tar_next(pkg_tar_reader_t *r, char *name, size_t name_sz, char *typeflag, int64_t *size,
                 char *err, size_t err_sz) {
    tar_header_t hdr;
    int rc = tar_next_header(&r->gr, &hdr, err, err_sz);
    if (rc != 0) return rc;
    snprintf(name, name_sz, "%s", hdr.name);
    *typeflag = hdr.typeflag;
    *size = hdr.size;
    return 0;
}

int pkg_tar_payload(pkg_tar_reader_t *r, int64_t size, int out_fd, void *mem, size_t mem_sz,
                    char hex_out[SHA256_HEX_SIZE], char *err, size_t err_sz) {
    sha256_ctx_t ctx;
    sha256_init(&ctx);
    uint8_t buf[STREAM_CHUNK_SIZE];
    int to_mem = mem && size >= 0 && (uint64_t)size <= mem_sz;
    int64_t done = 0;
    while (done < size) {
        size_t want = (size - done > (int64_t)sizeof(buf)) ? sizeof(buf) : (size_t)(size - done);
        if (gz_read_exact(&r->gr, buf, want, 0, err, err_sz) != 0) return -1;
        sha256_update(&ctx, buf, want);
        if (to_mem) memcpy((uint8_t *)mem + done, buf, want);
        size_t off = 0;
        while (out_fd >= 0 && off < want) {
            ssize_t nw = write(out_fd, buf + off, want - off);
            if (nw < 0) {
                if (errno == EINTR) continue;
                set_err(err, err_sz, "write: %s", strerror(errno));
                return -1;
            }
            off += (size_t)nw;
        }
        done += (int64_t)want;
    }
    if (tar_skip_padding(&r->gr, size, err, err_sz) != 0) return -1;
    uint8_t digest[SHA256_DIGEST_SIZE];
    sha256_final(&ctx, digest);
    sha256_hex(digest, hex_out);
    return 0;
}

void pkg_tar_close(pkg_tar_reader_t *r) {
    if (!r) return;
    gz_reader_close(&r->gr);
    free(r);
}

int pkg_inspect_archive(const char *archive_path, pkg_manifest_t *out_manifest,
                        pkg_entry_hook_t on_progress, void *ctx,
                        char *err, size_t err_sz) {
    pkg_manifest_init(out_manifest);

    gz_reader_t gr;
    if (gz_reader_open(&gr, archive_path, err, err_sz) != 0) {
        return -1;
    }

    tar_header_t hdr;
    int rc = tar_next_header(&gr, &hdr, err, err_sz);
    if (rc != 0) {
        if (rc > 0) set_err(err, err_sz, "archive is empty");
        gz_reader_close(&gr);
        return -1;
    }
    if (hdr.typeflag != '0' || strcmp(hdr.name, "manifest.json") != 0) {
        set_err(err, err_sz, "first archive entry must be manifest.json (got '%s')", hdr.name);
        gz_reader_close(&gr);
        return -1;
    }
    if (hdr.size <= 0 || hdr.size > PKG_MAX_MANIFEST_BYTES) {
        set_err(err, err_sz, "invalid manifest.json size: %lld", (long long)hdr.size);
        gz_reader_close(&gr);
        return -1;
    }

    char *manifest_buf = malloc((size_t)hdr.size + 1);
    if (!manifest_buf) {
        set_err(err, err_sz, "out of memory reading manifest");
        gz_reader_close(&gr);
        return -1;
    }
    if (gz_read_exact(&gr, (uint8_t *)manifest_buf, (size_t)hdr.size, 0, err, err_sz) != 0 ||
        tar_skip_padding(&gr, hdr.size, err, err_sz) != 0) {
        free(manifest_buf);
        gz_reader_close(&gr);
        return -1;
    }
    manifest_buf[hdr.size] = '\0';

    if (pkg_parse_manifest_json(manifest_buf, (size_t)hdr.size, out_manifest, err, err_sz) != 0) {
        free(manifest_buf);
        gz_reader_close(&gr);
        return -1;
    }
    free(manifest_buf);

    size_t total = out_manifest->recovery_count + out_manifest->file_count;

    for (size_t i = 0; i < out_manifest->recovery_count; i++) {
        char expected_name[64];
        snprintf(expected_name, sizeof(expected_name), "recovery/%04zu", i);
        rc = tar_next_header(&gr, &hdr, err, err_sz);
        if (rc != 0) {
            if (rc > 0) set_err(err, err_sz, "unexpected archive EOF before %s", expected_name);
            pkg_manifest_free(out_manifest);
            gz_reader_close(&gr);
            return -1;
        }
        if (hdr.typeflag != '0' || strcmp(hdr.name, expected_name) != 0) {
            set_err(err, err_sz, "expected %s (got '%s')", expected_name, hdr.name);
            pkg_manifest_free(out_manifest);
            gz_reader_close(&gr);
            return -1;
        }
        if (tar_stream_payload(&gr, hdr.size, -1, &out_manifest->recovery[i], err, err_sz) != 0) {
            pkg_manifest_free(out_manifest);
            gz_reader_close(&gr);
            return -1;
        }
        if (on_progress && on_progress(i, total, &out_manifest->recovery[i], ctx) != 0) {
            set_err(err, err_sz, "validation cancelled");
            pkg_manifest_free(out_manifest);
            gz_reader_close(&gr);
            return -1;
        }
    }

    for (size_t i = 0; i < out_manifest->file_count; i++) {
        char expected_name[64];
        snprintf(expected_name, sizeof(expected_name), "payload/%04zu", i);
        rc = tar_next_header(&gr, &hdr, err, err_sz);
        if (rc != 0) {
            if (rc > 0) set_err(err, err_sz, "unexpected archive EOF before %s", expected_name);
            pkg_manifest_free(out_manifest);
            gz_reader_close(&gr);
            return -1;
        }
        if (hdr.typeflag != '0' || strcmp(hdr.name, expected_name) != 0) {
            set_err(err, err_sz, "expected %s (got '%s')", expected_name, hdr.name);
            pkg_manifest_free(out_manifest);
            gz_reader_close(&gr);
            return -1;
        }
        if (tar_stream_payload(&gr, hdr.size, -1, &out_manifest->files[i], err, err_sz) != 0) {
            pkg_manifest_free(out_manifest);
            gz_reader_close(&gr);
            return -1;
        }
        if (on_progress &&
            on_progress(out_manifest->recovery_count + i, total, &out_manifest->files[i], ctx) != 0) {
            set_err(err, err_sz, "validation cancelled");
            pkg_manifest_free(out_manifest);
            gz_reader_close(&gr);
            return -1;
        }
    }

    rc = tar_next_header(&gr, &hdr, err, err_sz);
    gz_reader_close(&gr);
    if (rc == 0) {
        set_err(err, err_sz, "unexpected extra archive entry: %s", hdr.name);
        pkg_manifest_free(out_manifest);
        return -1;
    }
    if (rc < 0) {
        pkg_manifest_free(out_manifest);
        return -1;
    }
    return 0;
}

/* ---- Pass 2 streaming filesystem installation ---- */

static int mkdir_p(const char *path, mode_t mode) {
    char tmp[512];
    snprintf(tmp, sizeof(tmp), "%s", path);
    size_t len = strlen(tmp);
    while (len > 1 && tmp[len - 1] == '/') {
        tmp[--len] = '\0';
    }
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/') {
            *p = '\0';
            if (mkdir(tmp, mode) != 0 && errno != EEXIST) return -1;
            *p = '/';
        }
    }
    if (mkdir(tmp, mode) != 0 && errno != EEXIST) return -1;
    return 0;
}

static int fsync_parent_dir(const char *file_path) {
    char copy[512];
    snprintf(copy, sizeof(copy), "%s", file_path);
    const char *dir = dirname(copy);
    int dfd = open(dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (dfd < 0) return -1;
    int rc = fsync(dfd);
    close(dfd);
    return rc;
}

static void join_root_path(const char *root_dir, const char *abs_path, char *out, size_t out_sz) {
    if (!root_dir || strcmp(root_dir, "/") == 0) {
        snprintf(out, out_sz, "%s", abs_path);
    } else {
        size_t rlen = strlen(root_dir);
        while (rlen > 0 && root_dir[rlen - 1] == '/') rlen--;
        snprintf(out, out_sz, "%.*s%s", (int)rlen, root_dir, abs_path);
    }
}

static void map_destination_path(const char *root_dir, const pkg_file_entry_t *entry,
                                 int is_recovery, char *out, size_t out_sz) {
    if (is_recovery) {
        const char *rel = entry->path + strlen(PKG_RECOVERY_PREFIX);
        char mapped[320];
        snprintf(mapped, sizeof(mapped), "%s%s", PKG_RECOVERY_NEXT_DIR, rel);
        join_root_path(root_dir, mapped, out, out_sz);
    } else {
        join_root_path(root_dir, entry->path, out, out_sz);
    }
}

static int install_one_streamed_entry(gz_reader_t *gr, int64_t tar_size,
                                      const char *root_dir, const pkg_file_entry_t *entry,
                                      int is_recovery, char *err, size_t err_sz) {
    char target[512];
    map_destination_path(root_dir, entry, is_recovery, target, sizeof(target));

    char parent_buf[512];
    snprintf(parent_buf, sizeof(parent_buf), "%s", target);
    if (mkdir_p(dirname(parent_buf), 0755) != 0) {
        set_err(err, err_sz, "mkdir %s: %s", target, strerror(errno));
        return -1;
    }

    char link_probe[2];
    if (readlink(target, link_probe, sizeof(link_probe)) >= 0) {
        set_err(err, err_sz, "destination %s is not a regular file", target);
        return -1;
    }
    int dfd = open(target, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (dfd >= 0) {
        close(dfd);
        set_err(err, err_sz, "destination %s is a directory", target);
        return -1;
    }
    /* Delete existing file first so tight /oem partitions do not hold old+new simultaneously. */
    if (unlink(target) != 0 && errno != ENOENT) {
        set_err(err, err_sz, "remove existing %s: %s", target, strerror(errno));
        return -1;
    }

    char tmp_path[528];
    snprintf(tmp_path, sizeof(tmp_path), "%s.mixpad-new", target);
    unlink(tmp_path);

    int out_fd = open(tmp_path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (out_fd < 0) {
        set_err(err, err_sz, "create staged %s: %s", tmp_path, strerror(errno));
        return -1;
    }

    if (tar_stream_payload(gr, tar_size, out_fd, entry, err, err_sz) != 0) {
        close(out_fd);
        unlink(tmp_path);
        return -1;
    }

    if (fchmod(out_fd, (mode_t)entry->mode) != 0) {
        set_err(err, err_sz, "chmod %s: %s", tmp_path, strerror(errno));
        close(out_fd);
        unlink(tmp_path);
        return -1;
    }
    if (fsync(out_fd) != 0) {
        set_err(err, err_sz, "fsync %s: %s", tmp_path, strerror(errno));
        close(out_fd);
        unlink(tmp_path);
        return -1;
    }
    if (close(out_fd) != 0) {
        set_err(err, err_sz, "close %s: %s", tmp_path, strerror(errno));
        unlink(tmp_path);
        return -1;
    }

    if (rename(tmp_path, target) != 0) {
        set_err(err, err_sz, "rename %s -> %s: %s", tmp_path, target, strerror(errno));
        unlink(tmp_path);
        return -1;
    }
    fsync_parent_dir(target);
    return 0;
}

int pkg_extract_archive(const char *archive_path, const char *root_dir,
                        const pkg_manifest_t *manifest, unsigned int flags,
                        pkg_entry_hook_t pre_file, pkg_entry_hook_t post_file, void *ctx,
                        char *err, size_t err_sz) {
    gz_reader_t gr;
    if (gz_reader_open(&gr, archive_path, err, err_sz) != 0) {
        return -1;
    }

    tar_header_t hdr;
    int rc = tar_next_header(&gr, &hdr, err, err_sz);
    if (rc != 0 || hdr.typeflag != '0' || strcmp(hdr.name, "manifest.json") != 0) {
        if (rc == 0) set_err(err, err_sz, "unexpected first entry '%s'", hdr.name);
        gz_reader_close(&gr);
        return -1;
    }
    if (tar_stream_payload(&gr, hdr.size, -1, NULL, err, err_sz) != 0) {
        gz_reader_close(&gr);
        return -1;
    }

    size_t total_selected =
        ((flags & PKG_EXTRACT_RECOVERY) ? manifest->recovery_count : 0) +
        ((flags & PKG_EXTRACT_FILES) ? manifest->file_count : 0);
    size_t step_idx = 0;

    for (size_t i = 0; i < manifest->recovery_count; i++) {
        char expected_name[64];
        snprintf(expected_name, sizeof(expected_name), "recovery/%04zu", i);
        rc = tar_next_header(&gr, &hdr, err, err_sz);
        if (rc != 0 || hdr.typeflag != '0' || strcmp(hdr.name, expected_name) != 0) {
            if (rc == 0) set_err(err, err_sz, "expected %s (got '%s')", expected_name, hdr.name);
            gz_reader_close(&gr);
            return -1;
        }
        if (flags & PKG_EXTRACT_RECOVERY) {
            if (pre_file && pre_file(step_idx, total_selected, &manifest->recovery[i], ctx) != 0) {
                set_err(err, err_sz, "install aborted before %s", manifest->recovery[i].path);
                gz_reader_close(&gr);
                return -1;
            }
            if (install_one_streamed_entry(&gr, hdr.size, root_dir, &manifest->recovery[i], 1, err, err_sz) != 0) {
                gz_reader_close(&gr);
                return -1;
            }
            if (post_file && post_file(step_idx, total_selected, &manifest->recovery[i], ctx) != 0) {
                set_err(err, err_sz, "post-install hook failed for %s", manifest->recovery[i].path);
                gz_reader_close(&gr);
                return -1;
            }
            step_idx++;
        } else {
            if (tar_stream_payload(&gr, hdr.size, -1, &manifest->recovery[i], err, err_sz) != 0) {
                gz_reader_close(&gr);
                return -1;
            }
        }
    }

    /* Fast path: if only extracting recovery entries, skip decompressing remaining payloads. */
    if ((flags & PKG_EXTRACT_FILES) == 0) {
        gz_reader_close(&gr);
        return 0;
    }

    for (size_t i = 0; i < manifest->file_count; i++) {
        char expected_name[64];
        snprintf(expected_name, sizeof(expected_name), "payload/%04zu", i);
        rc = tar_next_header(&gr, &hdr, err, err_sz);
        if (rc != 0 || hdr.typeflag != '0' || strcmp(hdr.name, expected_name) != 0) {
            if (rc == 0) set_err(err, err_sz, "expected %s (got '%s')", expected_name, hdr.name);
            gz_reader_close(&gr);
            return -1;
        }
        if (pre_file && pre_file(step_idx, total_selected, &manifest->files[i], ctx) != 0) {
            set_err(err, err_sz, "install aborted before %s", manifest->files[i].path);
            gz_reader_close(&gr);
            return -1;
        }
        if (install_one_streamed_entry(&gr, hdr.size, root_dir, &manifest->files[i], 0, err, err_sz) != 0) {
            gz_reader_close(&gr);
            return -1;
        }
        if (post_file && post_file(step_idx, total_selected, &manifest->files[i], ctx) != 0) {
            set_err(err, err_sz, "post-install hook failed for %s", manifest->files[i].path);
            gz_reader_close(&gr);
            return -1;
        }
        step_idx++;
    }

    rc = tar_next_header(&gr, &hdr, err, err_sz);
    gz_reader_close(&gr);
    if (rc == 0) {
        set_err(err, err_sz, "unexpected extra entry: %s", hdr.name);
        return -1;
    }
    return rc < 0 ? -1 : 0;
}

/* ---- /userdata/update-manifest.json persistence (Go updatepkg compatible) ---- */

static void write_json_escaped(FILE *f, const char *s) {
    fputc('"', f);
    for (; *s; s++) {
        unsigned char c = (unsigned char)*s;
        switch (c) {
            case '"':  fputs("\\\"", f); break;
            case '\\': fputs("\\\\", f); break;
            case '\b': fputs("\\b", f); break;
            case '\f': fputs("\\f", f); break;
            case '\n': fputs("\\n", f); break;
            case '\r': fputs("\\r", f); break;
            case '\t': fputs("\\t", f); break;
            default:
                if (c < 0x20) fprintf(f, "\\u%04x", c);
                else fputc(c, f);
                break;
        }
    }
    fputc('"', f);
}

static int write_state_file(const char *state_path, const char *type, const char *version,
                            const pkg_file_entry_t *files, size_t count, char *err, size_t err_sz) {
    char tmp_path[528];
    snprintf(tmp_path, sizeof(tmp_path), "%s.new", state_path);
    int fd = open(tmp_path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd < 0) {
        set_err(err, err_sz, "write %s: %s", tmp_path, strerror(errno));
        return -1;
    }
    FILE *wf = fdopen(fd, "wb");
    if (!wf) {
        close(fd);
        unlink(tmp_path);
        set_err(err, err_sz, "fdopen %s: %s", tmp_path, strerror(errno));
        return -1;
    }

    fputs("{\n", wf);
    fprintf(wf, "  \"format_version\": %d,\n", PKG_FORMAT_VERSION);
    fputs("  \"type\": ", wf); write_json_escaped(wf, type); fputs(",\n", wf);
    fputs("  \"version\": ", wf); write_json_escaped(wf, version); fputs(",\n", wf);
    fputs("  \"files\": [\n", wf);
    for (size_t i = 0; i < count; i++) {
        const pkg_file_entry_t *e = &files[i];
        fputs("    {\n", wf);
        fputs("      \"path\": ", wf); write_json_escaped(wf, e->path); fputs(",\n", wf);
        fprintf(wf, "      \"mode\": %u,\n", e->mode);
        fprintf(wf, "      \"size\": %lld,\n", (long long)e->size);
        fputs("      \"sha256\": ", wf); write_json_escaped(wf, e->sha256);
        if (e->component[0]) {
            fputs(",\n      \"component\": ", wf); write_json_escaped(wf, e->component);
        }
        if (e->version[0]) {
            fputs(",\n      \"version\": ", wf); write_json_escaped(wf, e->version);
        }
        fputs("\n    }", wf);
        if (i + 1 < count) fputc(',', wf);
        fputc('\n', wf);
    }
    fputs("  ]\n}\n", wf);

    fflush(wf);
    int ferr = ferror(wf);
    int sync_rc = fsync(fileno(wf));
    if (fclose(wf) != 0 || ferr != 0 || sync_rc != 0) {
        unlink(tmp_path);
        set_err(err, err_sz, "flush %s failed", tmp_path);
        return -1;
    }

    if (rename(tmp_path, state_path) != 0) {
        unlink(tmp_path);
        set_err(err, err_sz, "rename %s -> %s: %s", tmp_path, state_path, strerror(errno));
        return -1;
    }
    fsync_parent_dir(state_path);
    return 0;
}

int pkg_update_installed_state(const char *root_dir, const pkg_manifest_t *manifest,
                               char *err, size_t err_sz) {
    char state_path[512];
    join_root_path(root_dir, "/userdata/update-manifest.json", state_path, sizeof(state_path));

    char parent_buf[512];
    snprintf(parent_buf, sizeof(parent_buf), "%s", state_path);
    if (mkdir_p(dirname(parent_buf), 0755) != 0) {
        set_err(err, err_sz, "mkdir /userdata: %s", strerror(errno));
        return -1;
    }

    pkg_manifest_t merged;
    pkg_manifest_init(&merged);
    merged.format_version = PKG_FORMAT_VERSION;
    snprintf(merged.type, sizeof(merged.type), "%s", manifest->type);
    snprintf(merged.version, sizeof(merged.version), "%s", manifest->version);

    pkg_file_entry_t *out_files = calloc(PKG_MAX_ENTRIES, sizeof(*out_files));
    if (!out_files) {
        set_err(err, err_sz, "out of memory");
        return -1;
    }
    size_t out_count = 0;

    /* Load previous update-manifest.json if present and keep untouched paths */
    FILE *rf = fopen(state_path, "rb");
    if (rf) {
        fseek(rf, 0, SEEK_END);
        long sz = ftell(rf);
        fseek(rf, 0, SEEK_SET);
        if (sz > 0 && sz <= PKG_MAX_MANIFEST_BYTES) {
            char *buf = malloc((size_t)sz + 1);
            if (buf && fread(buf, 1, (size_t)sz, rf) == (size_t)sz) {
                buf[sz] = '\0';
                pkg_manifest_t prev;
                pkg_manifest_init(&prev);
                char ignored[128];
                if (parse_manifest_json_internal(buf, (size_t)sz, 0, &prev, ignored, sizeof(ignored)) == 0) {
                    for (size_t i = 0; i < prev.file_count && out_count < PKG_MAX_ENTRIES; i++) {
                        int replaced = 0;
                        for (size_t j = 0; j < manifest->file_count; j++) {
                            if (strcmp(prev.files[i].path, manifest->files[j].path) == 0) {
                                replaced = 1;
                                break;
                            }
                        }
                        if (!replaced) {
                            out_files[out_count++] = prev.files[i];
                        }
                    }
                    pkg_manifest_free(&prev);
                }
            }
            free(buf);
        }
        fclose(rf);
    }

    for (size_t i = 0; i < manifest->file_count && out_count < PKG_MAX_ENTRIES; i++) {
        out_files[out_count++] = manifest->files[i];
    }

    int rc = write_state_file(state_path, merged.type, merged.version, out_files, out_count, err, err_sz);
    free(out_files);
    return rc;
}

/* ---- Installed-state queries (verify-installed / version) ---- */

int pkg_load_installed_state(const char *root_dir, pkg_manifest_t *out, char *err, size_t err_sz) {
    char state_path[512];
    join_root_path(root_dir, "/userdata/update-manifest.json", state_path, sizeof(state_path));

    FILE *f = fopen(state_path, "rb");
    if (!f) {
        set_err(err, err_sz, "open %s: %s", state_path, strerror(errno));
        return -1;
    }
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz <= 0 || sz > PKG_MAX_MANIFEST_BYTES) {
        fclose(f);
        set_err(err, err_sz, "installed state %s has invalid size", state_path);
        return -1;
    }
    char *buf = malloc((size_t)sz + 1);
    if (!buf) {
        fclose(f);
        set_err(err, err_sz, "out of memory");
        return -1;
    }
    if (fread(buf, 1, (size_t)sz, f) != (size_t)sz) {
        fclose(f);
        free(buf);
        set_err(err, err_sz, "read %s failed", state_path);
        return -1;
    }
    fclose(f);
    buf[sz] = '\0';
    int rc = parse_manifest_json_internal(buf, (size_t)sz, 0, out, err, err_sz);
    free(buf);
    return rc;
}

static int component_selected(const char *csv, const char *component, char *tmp, size_t tmp_sz) {
    if (!csv || !*csv) return 1;
    snprintf(tmp, tmp_sz, "%s", csv);
    for (char *save = NULL, *tok = strtok_r(tmp, ",", &save); tok; tok = strtok_r(NULL, ",", &save)) {
        while (*tok == ' ') tok++;
        if (strcmp(tok, component) == 0) return 1;
    }
    return 0;
}

int pkg_verify_installed(const char *root_dir, const char *components_csv,
                         size_t *verified_count, char *err, size_t err_sz) {
    pkg_manifest_t m;
    pkg_manifest_init(&m);
    if (pkg_load_installed_state(root_dir, &m, err, err_sz) != 0) return -1;

    /* Every requested component must be tracked. */
    if (components_csv && *components_csv) {
        char list[512];
        snprintf(list, sizeof(list), "%s", components_csv);
        for (char *save = NULL, *tok = strtok_r(list, ",", &save); tok; tok = strtok_r(NULL, ",", &save)) {
            while (*tok == ' ') tok++;
            if (!*tok) {
                set_err(err, err_sz, "component selection contains an empty name");
                pkg_manifest_free(&m);
                return -1;
            }
            int tracked = 0;
            for (size_t i = 0; i < m.file_count; i++) {
                if (strcmp(m.files[i].component, tok) == 0) { tracked = 1; break; }
            }
            if (!tracked) {
                set_err(err, err_sz, "component \"%s\" is not tracked in installed update state", tok);
                pkg_manifest_free(&m);
                return -1;
            }
        }
    }

    size_t count = 0;
    char tmp[512];
    for (size_t i = 0; i < m.file_count; i++) {
        const pkg_file_entry_t *e = &m.files[i];
        if (!component_selected(components_csv, e->component, tmp, sizeof(tmp))) continue;

        char path[512];
        join_root_path(root_dir, e->path, path, sizeof(path));
        int kind = pkg_path_kind(path);
        if (kind == PKG_PATH_MISSING) {
            set_err(err, err_sz, "verify \"%s\": No such file or directory", e->path);
            pkg_manifest_free(&m);
            return -1;
        }
        if (kind != PKG_PATH_FILE) {
            set_err(err, err_sz, "verify \"%s\": not a regular file", e->path);
            pkg_manifest_free(&m);
            return -1;
        }
        char hex[SHA256_HEX_SIZE];
        uint64_t size = 0;
        if (sha256_file(path, hex, &size) != 0) {
            set_err(err, err_sz, "verify \"%s\": read failed", e->path);
            pkg_manifest_free(&m);
            return -1;
        }
        if (strcmp(hex, e->sha256) != 0) {
            set_err(err, err_sz, "verify \"%s\": SHA-256 mismatch (got %s, expected %s)",
                    e->path, hex, e->sha256);
            pkg_manifest_free(&m);
            return -1;
        }
        count++;
    }
    pkg_manifest_free(&m);
    if (count == 0) {
        set_err(err, err_sz, "no installed component files to verify");
        return -1;
    }
    *verified_count = count;
    return 0;
}

int pkg_installed_component_version(const char *root_dir, const char *component,
                                    char *out, size_t out_sz, char *err, size_t err_sz) {
    pkg_manifest_t m;
    pkg_manifest_init(&m);
    if (pkg_load_installed_state(root_dir, &m, err, err_sz) != 0) return -1;

    const char *version = NULL;
    for (size_t i = 0; i < m.file_count; i++) {
        if (strcmp(m.files[i].component, component) != 0) continue;
        if (version && strcmp(version, m.files[i].version) != 0) {
            set_err(err, err_sz, "installed component \"%s\" has conflicting versions", component);
            pkg_manifest_free(&m);
            return -1;
        }
        version = m.files[i].version;
    }
    if (!version || !*version) {
        set_err(err, err_sz, "installed component \"%s\" has no recorded version", component);
        pkg_manifest_free(&m);
        return -1;
    }
    snprintf(out, out_sz, "%s", version);
    pkg_manifest_free(&m);
    return 0;
}

int pkg_path_kind(const char *path) {
    char buf[8];
    if (readlink(path, buf, sizeof(buf)) >= 0) return PKG_PATH_OTHER; /* symlink */
    if (errno == ENOENT) return PKG_PATH_MISSING;
    if (errno != EINVAL) return PKG_PATH_OTHER;
    DIR *d = opendir(path);
    if (d) {
        closedir(d);
        return PKG_PATH_OTHER;
    }
    return errno == ENOTDIR ? PKG_PATH_FILE : PKG_PATH_OTHER;
}

/* ---- Stale-file cleanup for `complete` packages & interrupted-install leftovers ---- */

int pkg_is_protected_path(const char *path) {
    static const char *const protected_paths[] = {
        "/oem/system_init.sh", "/oem/user_services.sh", "/oem/wifi_failover.sh",
        "/userdata/update-manifest.json", NULL
    };
    if (!path) return 1;
    if (strncmp(path, "/orb_data/", 10) == 0) return 1;
    for (int i = 0; protected_paths[i]; i++) {
        if (strcmp(path, protected_paths[i]) == 0) return 1;
    }
    return 0;
}

static int recovery_tools_present(const char *root_dir) {
    static const char *const tools[] = {
        "/orb_data/recovery/mixpad_updater", "/orb_data/recovery/mixpad_recovery_web",
        "/orb_data/recovery/mixpad_recovery_lcd", NULL
    };
    for (int i = 0; tools[i]; i++) {
        char path[512];
        join_root_path(root_dir, tools[i], path, sizeof(path));
        if (pkg_path_kind(path) != PKG_PATH_FILE || access(path, X_OK) != 0) return 0;
    }
    return 1;
}

int pkg_gc_stale_files(const char *root_dir, const pkg_manifest_t *manifest,
                       size_t *removed_count, char *err, size_t err_sz) {
    *removed_count = 0;
    if (!manifest->complete) return 0;

    /* Never shrink the system unless the emergency recovery chain is demonstrably in place. */
    if (!recovery_tools_present(root_dir)) {
        set_err(err, err_sz, "recovery tools missing or not executable; refusing stale-file cleanup");
        return -1;
    }

    pkg_manifest_t installed;
    pkg_manifest_init(&installed);
    if (pkg_load_installed_state(root_dir, &installed, err, err_sz) != 0) return -1;

    pkg_file_entry_t *keep = calloc(installed.file_count ? installed.file_count : 1, sizeof(*keep));
    if (!keep) {
        pkg_manifest_free(&installed);
        set_err(err, err_sz, "out of memory");
        return -1;
    }
    size_t keep_count = 0, removed = 0;
    int first_errno = 0;
    char first_path[256] = "";

    for (size_t i = 0; i < installed.file_count; i++) {
        const pkg_file_entry_t *e = &installed.files[i];
        int in_package = 0;
        for (size_t j = 0; j < manifest->file_count && !in_package; j++) {
            in_package = strcmp(e->path, manifest->files[j].path) == 0;
        }
        if (in_package || pkg_is_protected_path(e->path)) {
            keep[keep_count++] = *e;
            continue;
        }

        char path[512];
        join_root_path(root_dir, e->path, path, sizeof(path));
        int kind = pkg_path_kind(path);
        if (kind == PKG_PATH_MISSING) { removed++; continue; } /* already gone: drop the entry */
        if (kind != PKG_PATH_FILE) { /* never follow or remove anything but a plain file */
            keep[keep_count++] = *e;
            continue;
        }
        if (unlink(path) != 0 && errno != ENOENT) {
            keep[keep_count++] = *e;
            if (!first_errno) { first_errno = errno; snprintf(first_path, sizeof(first_path), "%s", e->path); }
            continue;
        }
        removed++;
    }

    int rc = 0;
    if (removed > 0) {
        char state_path[512];
        join_root_path(root_dir, "/userdata/update-manifest.json", state_path, sizeof(state_path));
        rc = write_state_file(state_path, installed.type, installed.version, keep, keep_count, err, err_sz);
    }
    *removed_count = removed;
    if (rc == 0 && first_errno) {
        set_err(err, err_sz, "could not remove %s: %s (will retry on next full update)",
                first_path, strerror(first_errno));
        rc = -1;
    }
    free(keep);
    pkg_manifest_free(&installed);
    return rc;
}

int pkg_scan_stage_temps(const char *root_dir, const pkg_manifest_t *m, int do_clean,
                         void (*report)(const char *path, void *ctx), void *ctx) {
    int found = 0;
    char path[640];

    for (size_t i = 0; m && i < m->file_count; i++) {
        char target[512];
        join_root_path(root_dir, m->files[i].path, target, sizeof(target));
        snprintf(path, sizeof(path), "%s.mixpad-new", target);
        if (pkg_path_kind(path) != PKG_PATH_MISSING) {
            found++;
            if (report) report(path, ctx);
            if (do_clean) unlink(path);
        }
    }

    char state_tmp[640];
    join_root_path(root_dir, "/userdata/update-manifest.json.new", state_tmp, sizeof(state_tmp));
    if (pkg_path_kind(state_tmp) != PKG_PATH_MISSING) {
        found++;
        if (report) report(state_tmp, ctx);
        if (do_clean) unlink(state_tmp);
    }
    return found;
}
