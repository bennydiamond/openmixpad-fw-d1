/*
 * boot_guard.c - Boot-loop guard, crash reports and factory reset (mixpad_updater boot|crash|factory-reset).
 *
 * At every boot, `boot begin` reads how the previous boot ended, from RAM and the RTC only:
 *   - a dmesg record in pstore: a kernel panic (failed);
 *   - the RTC restarted at its reset value: a cold start, the power was cut (not failed);
 *   - a console log ending with the kernel's restart line: a clean reboot (not failed);
 *   - a console log without it: a reset the kernel did not see coming, the hardware watchdog (failed).
 * Only a failed boot writes the flash: a crash report in /orb_data/crash and the streak file
 * /orb_data/boot_guard. A healthy device never writes either. The number of failed boots in a row
 * decides the mode: normal, Recovery Mode (5) or Safe Mode (8). `boot healthy` ends the streak.
 *
 * A factory reset is requested by writing a marker (`factory-reset --request`); the next `boot begin`
 * sees it before any daemon has opened its configuration, and system_init.sh runs `factory-reset --run`
 * and reboots.
 *
 * The rules, and the measurements they rest on, are in
 * docs/architecture/boot_loop_recovery_and_factory_reset.md (sections 3, 4 and 7).
 */
#define _GNU_SOURCE
#include "boot_guard.h"
#include "backup.h"
#include "sha256.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <syslog.h>
#include <time.h>
#include <unistd.h>
#include <zlib.h>

#ifndef MIXPAD_VERSION
#define MIXPAD_VERSION "0.1.0"
#endif

#define STREAK_PATH  "/orb_data/boot_guard"
#define CRASH_DIR    "/orb_data/crash"
#define STATE_PATH   "/tmp/mixpad_boot_guard"   /* this boot's decision (RAM) */
#define PSTORE_DIR   "/sys/fs/pstore"
#define RTC_PATH     "/sys/class/rtc/rtc0/since_epoch"
#define UPTIME_PATH  "/proc/uptime"
#define OSREL_PATH   "/proc/sys/kernel/osrelease"
#define RESET_MARKER "/orb_data/.factory_reset"
#define CFG_DIR      "/userdata/cfg"
#define HOSTS_PATH   "/userdata/cfg/hosts"     /* /etc/hosts links here */
#define HOSTNAME_PATH "/etc/hostname"
#define WATCHDOG_OFF "/oem/watchdog.off"

/* The RK809 RTC has no backup supply: after a power cut it restarts at 2017-08-04 09:00:00 UTC. */
#define RTC_RESET_EPOCH 1501837200LL
/* The PMIC starts 2 to 3 seconds before the kernel; a warm reset adds a whole previous boot. */
#define COLD_START_SLACK 10LL
/* A clock before 2020 was never set since the last power cut. */
#define CLOCK_VALID_FROM 1577836800LL

#define MAX_RECORDS 8
#define MAX_RECORD_BYTES (1024 * 1024)
#define MAX_REPORTS 64

static const char *g_root = "/";

/* ---- Small helpers ---- */

static void path_of(const char *abs_path, char *out, size_t out_sz) {
    if (strcmp(g_root, "/") == 0) {
        snprintf(out, out_sz, "%s", abs_path);
        return;
    }
    size_t len = strlen(g_root);
    while (len > 0 && g_root[len - 1] == '/') len--;
    snprintf(out, out_sz, "%.*s%s", (int)len, g_root, abs_path);
}

static void log_msg(int prio, const char *fmt, ...) {
    char msg[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(msg, sizeof(msg), fmt, ap);
    va_end(ap);
    syslog(prio, "%s", msg);
    fprintf(stderr, "boot guard: %s\n", msg);
}

/* Reads at most max bytes of a file into a NUL-terminated buffer. Returns NULL if it cannot be read. */
static char *read_file(const char *path, size_t max, size_t *len_out) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return NULL;
    size_t cap = 4096, len = 0;
    char *buf = malloc(cap + 1);
    if (!buf) {
        close(fd);
        return NULL;
    }
    for (;;) {
        if (len == cap) {
            if (cap >= max) break;
            cap = cap * 2 > max ? max : cap * 2;
            char *nb = realloc(buf, cap + 1);
            if (!nb) {
                free(buf);
                close(fd);
                return NULL;
            }
            buf = nb;
        }
        ssize_t n = read(fd, buf + len, cap - len);
        if (n < 0) {
            if (errno == EINTR) continue;
            free(buf);
            close(fd);
            return NULL;
        }
        if (n == 0) break;
        len += (size_t)n;
    }
    close(fd);
    buf[len] = '\0';
    if (len_out) *len_out = len;
    return buf;
}

static int fsync_dir(const char *dir) {
    int fd = open(dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd < 0) return -1;
    int rc = fsync(fd);
    close(fd);
    return rc;
}

static void dir_of(const char *path, char *out, size_t out_sz) {
    snprintf(out, out_sz, "%s", path);
    char *slash = strrchr(out, '/');
    if (slash && slash != out) *slash = '\0';
}

/* Writes a file so that either the old or the new content is on the flash after a power cut:
 * temporary file, fsync, rename, fsync of the directory. */
static int write_durable(const char *path, const char *text) {
    char tmp[600], dir[600];
    snprintf(tmp, sizeof(tmp), "%s.tmp", path);
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd < 0) return -1;
    size_t len = strlen(text), off = 0;
    while (off < len) {
        ssize_t n = write(fd, text + off, len - off);
        if (n < 0) {
            if (errno == EINTR) continue;
            close(fd);
            unlink(tmp);
            return -1;
        }
        off += (size_t)n;
    }
    if (fsync(fd) != 0) {
        close(fd);
        unlink(tmp);
        return -1;
    }
    close(fd);
    if (rename(tmp, path) != 0) {
        unlink(tmp);
        return -1;
    }
    dir_of(path, dir, sizeof(dir));
    fsync_dir(dir);
    return 0;
}

/* Writes a file in RAM (/tmp): no fsync. */
static int write_plain(const char *path, const char *text) {
    FILE *f = fopen(path, "we");
    if (!f) return -1;
    int rc = fputs(text, f) < 0 ? -1 : 0;
    if (fclose(f) != 0) rc = -1;
    return rc;
}

static int unlink_durable(const char *path) {
    if (unlink(path) != 0) return errno == ENOENT ? 0 : -1;
    char dir[600];
    dir_of(path, dir, sizeof(dir));
    fsync_dir(dir);
    return 0;
}

/* Value of `key=` in a key=value text, or 0 if absent. */
static int kv_get(const char *text, const char *key, char *out, size_t out_sz) {
    size_t klen = strlen(key);
    const char *p = text;
    while (p && *p) {
        if (strncmp(p, key, klen) == 0 && p[klen] == '=') {
            p += klen + 1;
            size_t n = strcspn(p, "\n");
            if (n >= out_sz) n = out_sz - 1;
            memcpy(out, p, n);
            out[n] = '\0';
            return 1;
        }
        p = strchr(p, '\n');
        if (p) p++;
    }
    return 0;
}

static long long kv_ll(const char *text, const char *key, long long def) {
    char v[32];
    if (!kv_get(text, key, v, sizeof(v))) return def;
    char *end;
    errno = 0;
    long long n = strtoll(v, &end, 10);
    if (errno || end == v) return def;
    return n;
}

static int ends_with(const char *s, const char *suffix) {
    size_t a = strlen(s), b = strlen(suffix);
    return a >= b && strcmp(s + a - b, suffix) == 0;
}

static void format_date(long long epoch, char *out, size_t out_sz) {
    if (epoch < CLOCK_VALID_FROM) {
        snprintf(out, out_sz, "date unknown (the clock was not set)");
        return;
    }
    time_t t = (time_t)epoch;
    struct tm tm;
    gmtime_r(&t, &tm);
    strftime(out, out_sz, "%Y-%m-%d %H:%M:%S UTC", &tm);
}

/* ---- The streak file ---- */

typedef struct {
    int exists;
    int failed;
    long long since;
    char last_kind[16];
    char last_sum[SHA256_HEX_SIZE];
} streak_t;

static void streak_load(streak_t *s) {
    memset(s, 0, sizeof(*s));
    char path[512];
    path_of(STREAK_PATH, path, sizeof(path));
    char *text = read_file(path, 4096, NULL);
    if (!text) return;
    s->exists = 1;
    long long failed = kv_ll(text, "failed", 0);
    s->failed = failed < 0 ? 0 : failed > 1000 ? 1000 : (int)failed;
    s->since = kv_ll(text, "since", 0);
    kv_get(text, "last_kind", s->last_kind, sizeof(s->last_kind));
    kv_get(text, "last_sum", s->last_sum, sizeof(s->last_sum));
    free(text);
}

static int streak_save(const streak_t *s) {
    char path[512], text[512];
    path_of(STREAK_PATH, path, sizeof(path));
    snprintf(text, sizeof(text), "failed=%d\nsince=%lld\nlast_kind=%s\nlast_sum=%s\n",
             s->failed, s->since, s->last_kind, s->last_sum);
    return write_durable(path, text);
}

static int streak_delete(void) {
    char path[512];
    path_of(STREAK_PATH, path, sizeof(path));
    return unlink_durable(path);
}

/* ---- How the previous boot ended ---- */

typedef enum { END_NONE, END_COLD, END_CLEAN, END_PANIC, END_WATCHDOG } end_kind_t;

typedef struct {
    end_kind_t kind;
    int nrecords;
    char record_paths[MAX_RECORDS][800];
    char *record_data[MAX_RECORDS];
    size_t record_len[MAX_RECORDS];
    int ndamaged;
    char damaged_paths[MAX_RECORDS][800];
    char console_path[800];
    char *console;
    size_t console_len;
    char sum[SHA256_HEX_SIZE];
    double end_uptime;        /* last kernel timestamp of the previous boot, -1 if unknown */
    char comm[32];            /* process that was running at the panic */
} evidence_t;

static const char *kind_name(end_kind_t k) {
    switch (k) {
    case END_COLD: return "cold";
    case END_CLEAN: return "clean";
    case END_PANIC: return "panic";
    case END_WATCHDOG: return "watchdog";
    default: return "none";
    }
}

static const char *kind_text(const char *kind) {
    if (strcmp(kind, "panic") == 0) return "kernel panic";
    if (strcmp(kind, "watchdog") == 0) return "reset by the hardware watchdog";
    return kind;
}

static void evidence_free(evidence_t *ev) {
    for (int i = 0; i < ev->nrecords; i++) free(ev->record_data[i]);
    free(ev->console);
}

/* A dmesg record that pstore could read starts with "Oops#N Part1" or "Panic#N Part1". */
static int record_header_ok(const char *data) {
    return strncmp(data, "Oops#", 5) == 0 || strncmp(data, "Panic#", 6) == 0;
}

/* The kernel prints this from kernel_restart() (and its halt and power-off siblings) as its last
 * line. A panic reboot and the hardware watchdog never print it. */
static int console_ends_clean(const char *data, size_t len) {
    static const char *const lines[] = {
        "reboot: Restarting system", "reboot: Power down", "reboot: System halted",
    };
    size_t from = len > 2048 ? len - 2048 : 0;
    const char *tail = data + from;
    for (size_t i = 0; i < sizeof(lines) / sizeof(lines[0]); i++) {
        if (strstr(tail, lines[i])) return 1;
    }
    return 0;
}

/* Last "[ seconds.micro]" kernel timestamp in a log, or -1. */
static double last_timestamp(const char *data, size_t len) {
    double last = -1;
    for (size_t i = 0; i + 3 < len; i++) {
        if (data[i] != '[') continue;
        const char *p = data + i + 1;
        while (*p == ' ') p++;
        if (*p < '0' || *p > '9') continue;
        char *end;
        double v = strtod(p, &end);
        if (end != p && *end == ']') last = v;
    }
    return last;
}

/* The process that was running when the kernel failed: the "Comm:" of the first register dump after the
 * error. A dump goes on with the other CPUs' backtraces, whose processes were only running beside it. */
static void find_comm(const char *data, char *out, size_t out_sz) {
    static const char *const errors[] = { "Internal error:", "Unable to handle kernel", "Kernel panic", "BUG:" };
    const char *from = NULL;
    for (size_t i = 0; i < sizeof(errors) / sizeof(errors[0]); i++) {
        const char *e = strstr(data, errors[i]);
        if (e && (!from || e < from)) from = e;
    }
    const char *found = from ? strstr(from, "Comm: ") : NULL;
    if (!found) found = strstr(data, "Comm: ");
    out[0] = '\0';
    if (!found) return;
    found += 6;
    size_t n = strcspn(found, " \n\t");
    if (n >= out_sz) n = out_sz - 1;
    memcpy(out, found, n);
    out[n] = '\0';
}

static int read_ll_file(const char *abs_path, long long *out) {
    char path[512];
    path_of(abs_path, path, sizeof(path));
    char *text = read_file(path, 128, NULL);
    if (!text) return -1;
    char *end;
    errno = 0;
    double v = strtod(text, &end);
    int ok = !errno && end != text;
    free(text);
    if (!ok) return -1;
    *out = (long long)v;
    return 0;
}

/* A power cut restarts the RTC at its reset value, which then reads about the time since power-on.
 * After a warm reset it holds a real date, or is ahead by at least the length of the previous boot. */
static int rtc_says_cold_start(void) {
    long long rtc, uptime;
    if (read_ll_file(RTC_PATH, &rtc) != 0 || read_ll_file(UPTIME_PATH, &uptime) != 0) return 0;
    long long ahead = rtc - (RTC_RESET_EPOCH + uptime);
    return ahead >= -2 && ahead <= COLD_START_SLACK;
}

static int cmp_str(const void *a, const void *b) {
    return strcmp(*(const char *const *)a, *(const char *const *)b);
}

static void classify(evidence_t *ev) {
    memset(ev, 0, sizeof(*ev));
    ev->end_uptime = -1;

    char dir[512];
    path_of(PSTORE_DIR, dir, sizeof(dir));
    char *names[64];
    int nnames = 0;
    DIR *d = opendir(dir);
    if (d) {
        struct dirent *ent;
        while ((ent = readdir(d)) != NULL && nnames < 64) {
            if (ent->d_name[0] == '.') continue;
            names[nnames++] = strdup(ent->d_name);
        }
        closedir(d);
    }
    qsort(names, (size_t)nnames, sizeof(names[0]), cmp_str);

    for (int i = 0; i < nnames; i++) {
        char path[800];
        snprintf(path, sizeof(path), "%s/%s", dir, names[i]);
        if (strncmp(names[i], "dmesg-", 6) == 0) {
            size_t len = 0;
            char *data = ends_with(names[i], ".enc.z") ? NULL : read_file(path, MAX_RECORD_BYTES, &len);
            if (data && record_header_ok(data) && ev->nrecords < MAX_RECORDS) {
                snprintf(ev->record_paths[ev->nrecords], sizeof(ev->record_paths[0]), "%s", path);
                ev->record_data[ev->nrecords] = data;
                ev->record_len[ev->nrecords] = len;
                ev->nrecords++;
            } else {
                /* Damaged by a power cut (pstore could not read its header): not evidence. */
                free(data);
                if (ev->ndamaged < MAX_RECORDS) {
                    snprintf(ev->damaged_paths[ev->ndamaged++], sizeof(ev->damaged_paths[0]), "%s", path);
                }
            }
        } else if (strncmp(names[i], "console-", 8) == 0 && !ev->console) {
            snprintf(ev->console_path, sizeof(ev->console_path), "%s", path);
            ev->console = read_file(path, MAX_RECORD_BYTES, &ev->console_len);
        }
        free(names[i]);
    }

    sha256_ctx_t sha;
    sha256_init(&sha);
    if (ev->nrecords > 0) {
        /* One panic can leave two records (Oops#1, then Panic#2): together they are one failure. */
        ev->kind = END_PANIC;
        for (int i = 0; i < ev->nrecords; i++) {
            sha256_update(&sha, ev->record_data[i], ev->record_len[i]);
            double t = last_timestamp(ev->record_data[i], ev->record_len[i]);
            if (t > ev->end_uptime) ev->end_uptime = t;
        }
        /* The first record is the original dump (Oops#1); a later one (Panic#2) repeats it. */
        for (int i = 0; i < ev->nrecords && !ev->comm[0]; i++) find_comm(ev->record_data[i], ev->comm, sizeof(ev->comm));
    } else if (rtc_says_cold_start()) {
        ev->kind = END_COLD;
    } else if (ev->console) {
        ev->kind = console_ends_clean(ev->console, ev->console_len) ? END_CLEAN : END_WATCHDOG;
        if (ev->kind == END_WATCHDOG) {
            sha256_update(&sha, ev->console, ev->console_len);
            ev->end_uptime = last_timestamp(ev->console, ev->console_len);
        }
    } else {
        ev->kind = END_COLD; /* nothing survived: the RAM lost everything */
    }
    if (ev->kind == END_PANIC || ev->kind == END_WATCHDOG) {
        uint8_t digest[SHA256_DIGEST_SIZE];
        sha256_final(&sha, digest);
        sha256_hex(digest, ev->sum);
    }
}

/* ---- Crash reports ---- */

typedef struct {
    char id[64];
    unsigned seq;
    char kind[16];
    long long found;
    double end_uptime;
    char sum[SHA256_HEX_SIZE];
    long long resolved;
    int resolved_after;
    long long size;
} report_t;

static int cmp_report_seq(const void *a, const void *b) {
    const report_t *x = a, *y = b;
    return x->seq < y->seq ? -1 : x->seq > y->seq;
}

static int valid_id(const char *id) {
    if (!id || !*id || strlen(id) >= 64) return 0;
    for (const char *p = id; *p; p++) {
        if (!((*p >= '0' && *p <= '9') || (*p >= 'a' && *p <= 'z') || *p == '-')) return 0;
    }
    return 1;
}

static void report_paths(const char *id, char *gz, size_t gz_sz, char *meta, size_t meta_sz) {
    char dir[512];
    path_of(CRASH_DIR, dir, sizeof(dir));
    if (gz) snprintf(gz, gz_sz, "%s/%s.txt.gz", dir, id);
    if (meta) snprintf(meta, meta_sz, "%s/%s.meta", dir, id);
}

/* Lists the reports, oldest first. Also deletes what a power cut can leave behind: temporary files,
 * and a report whose .meta was never written. Returns the count. */
static int reports_list(report_t *out, int max) {
    char dir[512];
    path_of(CRASH_DIR, dir, sizeof(dir));
    DIR *d = opendir(dir);
    if (!d) return 0;
    int n = 0;
    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
        const char *name = ent->d_name;
        char path[800];
        snprintf(path, sizeof(path), "%s/%s", dir, name);
        if (ends_with(name, ".tmp")) {
            unlink(path);
            continue;
        }
        if (ends_with(name, ".txt.gz")) {
            char meta[800];
            snprintf(meta, sizeof(meta), "%.*s.meta", (int)(strlen(path) - 7), path);
            if (access(meta, F_OK) != 0) unlink(path);
            continue;
        }
        if (!ends_with(name, ".meta") || n >= max) continue;
        report_t *r = &out[n];
        memset(r, 0, sizeof(*r));
        snprintf(r->id, sizeof(r->id), "%.*s", (int)(strlen(name) - 5), name);
        if (!valid_id(r->id)) continue;
        r->seq = (unsigned)strtoul(r->id, NULL, 10);
        char *text = read_file(path, 4096, NULL);
        if (!text) continue;
        kv_get(text, "kind", r->kind, sizeof(r->kind));
        kv_get(text, "sum", r->sum, sizeof(r->sum));
        r->found = kv_ll(text, "found", 0);
        r->resolved = kv_ll(text, "resolved", 0);
        r->resolved_after = (int)kv_ll(text, "resolved_after", 0);
        char up[32];
        r->end_uptime = kv_get(text, "end_uptime", up, sizeof(up)) ? strtod(up, NULL) : -1;
        free(text);
        char gz[600];
        report_paths(r->id, gz, sizeof(gz), NULL, 0);
        struct stat st;
        r->size = stat(gz, &st) == 0 ? (long long)st.st_size : 0;
        n++;
    }
    closedir(d);
    qsort(out, (size_t)n, sizeof(out[0]), cmp_report_seq);
    return n;
}

static int report_delete(const char *id) {
    char gz[600], meta[600];
    report_paths(id, gz, sizeof(gz), meta, sizeof(meta));
    int existed = access(meta, F_OK) == 0 || access(gz, F_OK) == 0;
    /* The .meta first: a .txt.gz without it is removed by the next listing. */
    unlink(meta);
    unlink(gz);
    char dir[512];
    path_of(CRASH_DIR, dir, sizeof(dir));
    fsync_dir(dir);
    return existed ? 0 : -1;
}

static int report_write_meta(const char *id, const report_t *r) {
    char meta[600], text[512];
    report_paths(id, NULL, 0, meta, sizeof(meta));
    int len = snprintf(text, sizeof(text), "kind=%s\nfound=%lld\nend_uptime=%.3f\nsum=%s\n",
                       r->kind, r->found, r->end_uptime, r->sum);
    if (r->resolved > 0 && len > 0 && (size_t)len < sizeof(text)) {
        snprintf(text + len, sizeof(text) - (size_t)len, "resolved=%lld\nresolved_after=%d\n",
                 r->resolved, r->resolved_after);
    }
    return write_durable(meta, text);
}

static int gz_put(gzFile gz, const char *data, size_t len) {
    while (len > 0) {
        unsigned chunk = len > 65536 ? 65536 : (unsigned)len;
        int n = gzwrite(gz, data, chunk);
        if (n <= 0) return -1;
        data += n;
        len -= (size_t)n;
    }
    return 0;
}

static int gz_printf_text(gzFile gz, const char *fmt, ...) {
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    if (n < 0) return -1;
    return gz_put(gz, buf, strlen(buf));
}

static const char *base_name(const char *path) {
    const char *s = strrchr(path, '/');
    return s ? s + 1 : path;
}

/* Saves the evidence of a failed boot as a report. Skips it when the newest report holds the same
 * records (a power cut between the report and the end of `boot begin`). */
static int report_save(const evidence_t *ev, long long now, int failed_after) {
    report_t reports[MAX_REPORTS];
    int n = reports_list(reports, MAX_REPORTS);
    if (n > 0 && strcmp(reports[n - 1].sum, ev->sum) == 0) return 0;

    char dir[512];
    path_of(CRASH_DIR, dir, sizeof(dir));
    if (mkdir(dir, 0755) != 0 && errno != EEXIST) return -1;

    unsigned seq = n > 0 ? reports[n - 1].seq + 1 : 1;
    char id[64];
    if (now >= CLOCK_VALID_FROM) {
        time_t t = (time_t)now;
        struct tm tm;
        gmtime_r(&t, &tm);
        char stamp[32];
        strftime(stamp, sizeof(stamp), "%Y%m%d-%H%M%S", &tm);
        snprintf(id, sizeof(id), "%04u-%s", seq % 10000, stamp);
    } else {
        snprintf(id, sizeof(id), "%04u-nodate", seq % 10000);
    }

    char gz_path[600], tmp[620];
    report_paths(id, gz_path, sizeof(gz_path), NULL, 0);
    snprintf(tmp, sizeof(tmp), "%s.tmp", gz_path);
    gzFile gz = gzopen(tmp, "wb9");
    if (!gz) return -1;

    char date[64], osrel_path[512];
    format_date(now, date, sizeof(date));
    path_of(OSREL_PATH, osrel_path, sizeof(osrel_path));
    char *osrel = read_file(osrel_path, 128, NULL);
    if (osrel) osrel[strcspn(osrel, "\n")] = '\0';

    int rc = 0;
    rc |= gz_printf_text(gz, "MixPad crash report %s\n", id);
    rc |= gz_printf_text(gz, "Kind: %s%s%s\n", kind_text(kind_name(ev->kind)), ev->comm[0] ? " in " : "", ev->comm);
    rc |= gz_printf_text(gz, "Found: %s, at the next boot\n", date);
    if (ev->end_uptime >= 0) rc |= gz_printf_text(gz, "Previous boot ended at uptime: %.1f s\n", ev->end_uptime);
    rc |= gz_printf_text(gz, "Failed boots in a row: %d\n", failed_after);
    rc |= gz_printf_text(gz, "Kernel: %s\nRecovery suite: %s\nRecords checksum: %s\n",
                         osrel ? osrel : "unknown", MIXPAD_VERSION, ev->sum);
    free(osrel);
    for (int i = 0; i < ev->nrecords; i++) {
        rc |= gz_printf_text(gz, "\n===== %s =====\n", base_name(ev->record_paths[i]));
        rc |= gz_put(gz, ev->record_data[i], ev->record_len[i]);
    }
    if (ev->console) {
        rc |= gz_printf_text(gz, "\n===== %s (the previous boot's console) =====\n", base_name(ev->console_path));
        rc |= gz_put(gz, ev->console, ev->console_len);
    }
    if (gzclose(gz) != Z_OK) rc = -1;
    int fd = rc == 0 ? open(tmp, O_RDONLY | O_CLOEXEC) : -1;
    if (fd < 0 || fsync(fd) != 0 || rename(tmp, gz_path) != 0) {
        if (fd >= 0) close(fd);
        unlink(tmp);
        return -1;
    }
    close(fd);
    fsync_dir(dir);

    report_t meta;
    memset(&meta, 0, sizeof(meta));
    snprintf(meta.kind, sizeof(meta.kind), "%s", kind_name(ev->kind));
    meta.found = now;
    meta.end_uptime = ev->end_uptime;
    snprintf(meta.sum, sizeof(meta.sum), "%s", ev->sum);
    if (report_write_meta(id, &meta) != 0) {
        unlink(gz_path);
        return -1;
    }
    log_msg(LOG_WARNING, "saved crash report %s (%s)", id, kind_text(meta.kind));

    /* Keep the newest ones. */
    n = reports_list(reports, MAX_REPORTS);
    for (int i = 0; i + BOOT_GUARD_KEEP_REPORTS < n; i++) report_delete(reports[i].id);
    return 0;
}

static void reports_mark_resolved(long long now, int after) {
    report_t reports[MAX_REPORTS];
    int n = reports_list(reports, MAX_REPORTS);
    for (int i = 0; i < n; i++) {
        if (reports[i].resolved > 0) continue;
        reports[i].resolved = now > 0 ? now : 1;
        reports[i].resolved_after = after;
        report_write_meta(reports[i].id, &reports[i]);
    }
}

/* ---- This boot's decision (kept in RAM so that `begin` decides once per boot) ---- */

static int mode_code(const char *mode) {
    if (strcmp(mode, "recovery") == 0) return BOOT_MODE_RECOVERY;
    if (strcmp(mode, "safe") == 0) return BOOT_MODE_SAFE;
    if (strcmp(mode, "reset") == 0) return BOOT_MODE_RESET;
    return BOOT_MODE_NORMAL;
}

static int state_load(char *mode, size_t mode_sz, char *reason, size_t reason_sz) {
    char path[512];
    path_of(STATE_PATH, path, sizeof(path));
    char *text = read_file(path, 2048, NULL);
    if (!text) return -1;
    if (!kv_get(text, "mode", mode, mode_sz)) snprintf(mode, mode_sz, "normal");
    if (!kv_get(text, "reason", reason, reason_sz)) reason[0] = '\0';
    free(text);
    return 0;
}

/* What `begin` prints: the mode, why, and what maintenance is pending (reset, restore or both). */
static void print_decision(const char *mode, const char *reason, const char *pending) {
    printf("mode=%s\nreason=%s\npending=%s\n", mode, reason, pending);
}

/* ---- Commands ---- */

/* recovery_requested: the button asked for Recovery Mode (mixpad_recovery_lcd --boot-gate). */
static int cmd_begin(int recovery_requested) {
    char mode[16], reason[256];
    if (state_load(mode, sizeof(mode), reason, sizeof(reason)) == 0) {
        char path[512], pending[32] = "";
        path_of(STATE_PATH, path, sizeof(path));
        char *text = read_file(path, 2048, NULL);
        if (text) kv_get(text, "pending", pending, sizeof(pending));
        free(text);
        print_decision(mode, reason, pending);
        return mode_code(mode);
    }

    long long now = (long long)time(NULL);
    evidence_t ev;
    classify(&ev);
    streak_t s;
    streak_load(&s);

    if (ev.kind == END_PANIC || ev.kind == END_WATCHDOG) {
        if (s.exists && strcmp(s.last_sum, ev.sum) == 0) {
            log_msg(LOG_INFO, "previous boot's %s is already counted", kind_text(kind_name(ev.kind)));
        } else {
            int failed_after = s.failed + 1;
            if (report_save(&ev, now, failed_after) != 0) log_msg(LOG_ERR, "could not save the crash report");
            if (!s.exists || s.since <= 0) s.since = now;
            s.failed = failed_after;
            snprintf(s.last_kind, sizeof(s.last_kind), "%s", kind_name(ev.kind));
            snprintf(s.last_sum, sizeof(s.last_sum), "%s", ev.sum);
            s.exists = 1;
            if (streak_save(&s) != 0) log_msg(LOG_ERR, "could not write the streak file");
        }
        /* Saved and counted: free the slots for the next panic. The console log cannot be cleared
         * without losing this boot's own log, and is replaced at the next boot anyway. */
        for (int i = 0; i < ev.nrecords; i++) unlink(ev.record_paths[i]);
    }
    for (int i = 0; i < ev.ndamaged; i++) unlink(ev.damaged_paths[i]);

    snprintf(mode, sizeof(mode), "normal");
    reason[0] = '\0';
    if (s.failed >= BOOT_GUARD_RECOVERY_AT) {
        char last[128];
        snprintf(last, sizeof(last), "%s%s%s", kind_text(s.last_kind[0] ? s.last_kind : "unknown"),
                 ev.comm[0] ? " in " : "", ev.comm);
        snprintf(mode, sizeof(mode), "%s", s.failed >= BOOT_GUARD_SAFE_AT ? "safe" : "recovery");
        snprintf(reason, sizeof(reason), "the last %d starts did not reach a healthy state (last: %s)",
                 s.failed, last);
    }
    if (recovery_requested && strcmp(mode, "normal") == 0) {
        snprintf(mode, sizeof(mode), "recovery");
        snprintf(reason, sizeof(reason), "Recovery Mode was requested with the button");
    }
    /* Requested maintenance comes first: a factory reset (which also ends any streak), a settings restore
     * (docs/architecture/settings_backup_and_restore.md), or both, the reset first. */
    char marker_path[512], restore_path[512], pending[32] = "", source[32] = "unknown";
    path_of(RESET_MARKER, marker_path, sizeof(marker_path));
    path_of(BACKUP_RESTORE_MARKER, restore_path, sizeof(restore_path));
    char *marker = read_file(marker_path, 1024, NULL);
    char *restore = read_file(restore_path, 2048, NULL);
    if (marker || restore) {
        kv_get(restore ? restore : marker, "source", source, sizeof(source));
        snprintf(pending, sizeof(pending), "%s%s%s", marker ? "reset" : "", marker && restore ? "," : "",
                 restore ? "restore" : "");
        snprintf(mode, sizeof(mode), "reset");
        snprintf(reason, sizeof(reason), "%s requested (%s)",
                 marker && restore ? "factory reset and settings restore" : marker ? "factory reset" : "settings restore",
                 source);
    }
    free(marker);
    free(restore);
    log_msg(s.failed > 0 ? LOG_WARNING : LOG_INFO, "previous boot ended: %s; failed boots in a row: %d; mode: %s",
            kind_name(ev.kind), s.failed, mode);

    char path[512], text[512];
    path_of(STATE_PATH, path, sizeof(path));
    snprintf(text, sizeof(text), "mode=%s\nprevious=%s\nfailed=%d\nreason=%s\npending=%s\n", mode,
             kind_name(ev.kind), s.failed, reason, pending);
    if (write_plain(path, text) != 0) log_msg(LOG_WARNING, "could not write %s", path);

    evidence_free(&ev);
    print_decision(mode, reason, pending);
    return mode_code(mode);
}

static int cmd_healthy(void) {
    streak_t s;
    streak_load(&s);
    if (!s.exists) return 0; /* the usual case: nothing to write */

    char mode[16], reason[256];
    if (state_load(mode, sizeof(mode), reason, sizeof(reason)) != 0) {
        snprintf(mode, sizeof(mode), "%s", s.failed >= BOOT_GUARD_RECOVERY_AT ? "recovery" : "normal");
    }
    if (strcmp(mode, "normal") != 0) {
        /* Recovery and Safe Mode never end the streak. A recovery boot that stays up brings the
         * count back to the Recovery Mode threshold, so restarting it never escalates. */
        if (s.failed > BOOT_GUARD_RECOVERY_AT) {
            s.failed = BOOT_GUARD_RECOVERY_AT;
            if (streak_save(&s) != 0) return 1;
            log_msg(LOG_INFO, "recovery boot stayed up: failed boots set back to %d", s.failed);
        }
        return 0;
    }
    reports_mark_resolved((long long)time(NULL), s.failed);
    if (streak_delete() != 0) return 1;
    log_msg(LOG_INFO, "boot is healthy: the streak of %d failed boot(s) is resolved", s.failed);
    return 0;
}

static int cmd_reset(void) {
    streak_t s;
    streak_load(&s);
    if (!s.exists) return 0;
    if (streak_delete() != 0) return 1;
    log_msg(LOG_INFO, "streak of %d failed boot(s) cleared by request", s.failed);
    return 0;
}

static int cmd_retry(void) {
    streak_t s;
    streak_load(&s);
    if (!s.exists) return 0; /* no streak: the next boot is normal anyway */
    s.failed = BOOT_GUARD_RETRY_COUNT;
    if (streak_save(&s) != 0) return 1;
    log_msg(LOG_INFO, "next boot tries a normal start (failed boots set to %d)", s.failed);
    return 0;
}

static int cmd_status(void) {
    streak_t s;
    streak_load(&s);
    char mode[16], reason[256], date[64];
    if (state_load(mode, sizeof(mode), reason, sizeof(reason)) == 0) {
        printf("This boot: %s%s%s\n", mode, reason[0] ? ": " : "", reason);
    } else {
        printf("This boot: the guard did not run\n");
    }
    if (s.exists) {
        format_date(s.since, date, sizeof(date));
        printf("Failed boots in a row: %d (since %s, last: %s)\n", s.failed, date, kind_text(s.last_kind));
    } else {
        printf("Failed boots in a row: 0\n");
    }
    report_t reports[MAX_REPORTS];
    int n = reports_list(reports, MAX_REPORTS);
    printf("Crash reports: %d\n", n);
    for (int i = n - 1; i >= 0; i--) {
        format_date(reports[i].found, date, sizeof(date));
        printf("  %s  %s, found %s%s\n", reports[i].id, kind_text(reports[i].kind), date,
               reports[i].resolved > 0 ? ", resolved" : "");
    }
    return 0;
}

static void json_str(const char *s) {
    putchar('"');
    for (; *s; s++) {
        unsigned char c = (unsigned char)*s;
        if (c == '"' || c == '\\') printf("\\%c", c);
        else if (c < 0x20) printf("\\u%04x", c);
        else putchar(c);
    }
    putchar('"');
}

static int cmd_crash_list(int json) {
    report_t reports[MAX_REPORTS];
    int n = reports_list(reports, MAX_REPORTS);
    if (!json) {
        for (int i = n - 1; i >= 0; i--) {
            char date[64];
            format_date(reports[i].found, date, sizeof(date));
            printf("%s\t%s\t%s\t%lld\t%s\n", reports[i].id, reports[i].kind, date, reports[i].size,
                   reports[i].resolved > 0 ? "resolved" : "open");
        }
        return 0;
    }
    streak_t s;
    streak_load(&s);
    printf("{\"streak\":");
    if (s.exists) {
        printf("{\"failed\":%d,\"since\":%lld,\"date_known\":%s,\"last_kind\":", s.failed, s.since,
               s.since >= CLOCK_VALID_FROM ? "true" : "false");
        json_str(s.last_kind);
        printf("}");
    } else {
        printf("null");
    }
    printf(",\"reports\":[");
    for (int i = n - 1; i >= 0; i--) {
        const report_t *r = &reports[i];
        printf("%s{\"id\":", i == n - 1 ? "" : ",");
        json_str(r->id);
        printf(",\"kind\":");
        json_str(r->kind);
        printf(",\"found\":%lld,\"date_known\":%s,\"size\":%lld", r->found,
               r->found >= CLOCK_VALID_FROM ? "true" : "false", r->size);
        if (r->end_uptime >= 0) printf(",\"end_uptime\":%.1f", r->end_uptime);
        if (r->resolved > 0) printf(",\"resolved\":%lld,\"resolved_after\":%d", r->resolved, r->resolved_after);
        printf("}");
    }
    printf("]}\n");
    return 0;
}

static int cmd_crash_delete(const char *id, int all) {
    if (all) {
        report_t reports[MAX_REPORTS];
        int n = reports_list(reports, MAX_REPORTS);
        for (int i = 0; i < n; i++) report_delete(reports[i].id);
        log_msg(LOG_INFO, "deleted %d crash report(s)", n);
        return 0;
    }
    if (!valid_id(id)) {
        fprintf(stderr, "invalid report id\n");
        return 2;
    }
    if (report_delete(id) != 0) {
        fprintf(stderr, "no such report: %s\n", id);
        return 1;
    }
    log_msg(LOG_INFO, "deleted crash report %s", id);
    return 0;
}

/* ---- Factory reset (docs/architecture/boot_loop_recovery_and_factory_reset.md, section 7) ---- */

/* What survives in /userdata/cfg: everything else there is erased, so a settings file added later is
 * reset without changing this list. */
static const char *const cfg_keep[] = { "dhcpcd.duid", ".wpa_supplicant.conf.bak", NULL };
static const char *const cfg_keep_wifi[] = { "wpa_supplicant.conf", "wpa_supplicant.conf.lock", NULL };
/* Directories whose contents are erased (the directories stay: /var/lib/bluetooth links to the first).
 * /userdata/lib/btproxy holds the Bluetooth proxy's bonds. */
static const char *const emptied_dirs[] = { "/userdata/lib/bluetooth", "/userdata/lib/btproxy", "/userdata/mixpad_ui",
                                            NULL };

static int in_list(const char *name, const char *const *list) {
    for (; *list; list++) {
        if (strcmp(name, *list) == 0) return 1;
    }
    return 0;
}

static char reset_error[256];

static void reset_fail(const char *what, const char *path) {
    log_msg(LOG_ERR, "factory reset: %s %s: %s", what, path, strerror(errno));
    if (!reset_error[0]) snprintf(reset_error, sizeof(reset_error), "%s %s: %s", what, path, strerror(errno));
}

/* Removes an entry of an open directory, recursively, never following a symbolic link: a link is
 * removed, what it points to is not touched. */
static int remove_at(int parent, const char *name) {
    struct stat st;
    if (fstatat(parent, name, &st, AT_SYMLINK_NOFOLLOW) != 0) return errno == ENOENT ? 0 : -1;
    if (S_ISDIR(st.st_mode)) {
        int fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) return -1;
        DIR *d = fdopendir(fd);
        if (!d) {
            close(fd);
            return -1;
        }
        int rc = 0;
        struct dirent *e;
        while ((e = readdir(d)) != NULL) {
            if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0) continue;
            if (remove_at(dirfd(d), e->d_name) != 0) rc = -1;
        }
        closedir(d);
        if (rc == 0 && unlinkat(parent, name, AT_REMOVEDIR) != 0) rc = -1;
        return rc;
    }
    return unlinkat(parent, name, 0) == 0 || errno == ENOENT ? 0 : -1;
}

/* Erases the entries of a directory, except those in keep (NULL-terminated lists, either may be NULL). */
static void empty_dir(const char *abs_dir, const char *const *keep, const char *const *keep2) {
    char dir[512];
    path_of(abs_dir, dir, sizeof(dir));
    int fd = open(dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        if (errno != ENOENT) reset_fail("cannot open", abs_dir);
        return;
    }
    DIR *d = fdopendir(fd);
    if (!d) {
        close(fd);
        reset_fail("cannot read", abs_dir);
        return;
    }
    struct dirent *e;
    while ((e = readdir(d)) != NULL) {
        if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0) continue;
        if ((keep && in_list(e->d_name, keep)) || (keep2 && in_list(e->d_name, keep2))) continue;
        if (remove_at(dirfd(d), e->d_name) != 0) {
            char shown[600];
            snprintf(shown, sizeof(shown), "%s/%s", abs_dir, e->d_name);
            reset_fail("cannot erase", shown);
        }
    }
    fsync(dirfd(d));
    closedir(d);
}

/* hosts as the stock system has it: localhost and the stock host name. Lines the owner added go. */
static void rewrite_hosts(void) {
    char path[512], text[256];
    path_of(HOSTNAME_PATH, path, sizeof(path));
    char *name = read_file(path, 128, NULL);
    if (name) name[strcspn(name, " \t\r\n")] = '\0';
    if (name && name[0]) snprintf(text, sizeof(text), "127.0.0.1\tlocalhost\n127.0.1.1\t%s\n", name);
    else snprintf(text, sizeof(text), "127.0.0.1\tlocalhost\n");
    free(name);
    path_of(HOSTS_PATH, path, sizeof(path));
    if (write_durable(path, text) != 0) reset_fail("cannot write", HOSTS_PATH);
}

/* The watchdog's maintenance switch goes: the reset leaves the safety defaults on. /oem is read-only;
 * it is made writable only for this, and only on the device (not under a test root). */
static void remove_watchdog_off(void) {
    char path[512];
    path_of(WATCHDOG_OFF, path, sizeof(path));
    if (unlink(path) == 0 || errno == ENOENT) return;
    if (errno != EROFS || strcmp(g_root, "/") != 0) {
        reset_fail("cannot remove", WATCHDOG_OFF);
        return;
    }
    if (mount(NULL, "/oem", NULL, MS_REMOUNT, NULL) != 0) {
        reset_fail("cannot make writable", "/oem");
        return;
    }
    if (unlink(path) != 0 && errno != ENOENT) reset_fail("cannot remove", WATCHDOG_OFF);
    sync();
    if (mount(NULL, "/oem", NULL, MS_REMOUNT | MS_RDONLY, NULL) != 0) {
        log_msg(LOG_WARNING, "factory reset: /oem stays writable until the next boot: %s", strerror(errno));
    }
}

static int cmd_reset_request(const char *source, int keep_wifi) {
    if (!source || (strcmp(source, "web") != 0 && strcmp(source, "recovery") != 0 && strcmp(source, "button") != 0)) {
        fprintf(stderr, "factory-reset --request needs --source web|recovery|button\n");
        return 2;
    }
    /* The button is the last resort: it always erases the Wi-Fi, and the hotspot provisions again. */
    if (strcmp(source, "button") == 0) keep_wifi = 0;
    char path[512], text[128];
    path_of(RESET_MARKER, path, sizeof(path));
    snprintf(text, sizeof(text), "keep_wifi=%d\nsource=%s\nrequested=%lld\n", keep_wifi, source,
             (long long)time(NULL));
    if (write_durable(path, text) != 0) {
        fprintf(stderr, "cannot write %s: %s\n", RESET_MARKER, strerror(errno));
        return 1;
    }
    log_msg(LOG_WARNING, "factory reset requested (%s, Wi-Fi %s): it runs at the next boot", source,
            keep_wifi ? "kept" : "erased");
    return 0;
}

/* Erases what section 7.2 lists, run by system_init.sh at the boot after the request, before any
 * daemon has opened its configuration. Every step can be repeated: a power cut leaves the marker,
 * and the next boot runs it again. On failure the marker is deleted all the same, so that a reset that
 * cannot complete never traps the device in a cycle of reboots; the caller then starts Recovery Mode. */
static int cmd_reset_run(void) {
    char marker_path[512];
    path_of(RESET_MARKER, marker_path, sizeof(marker_path));
    char *marker = read_file(marker_path, 1024, NULL);
    if (!marker) {
        fprintf(stderr, "no factory reset requested (%s missing)\n", RESET_MARKER);
        printf("error=no factory reset requested\n");
        return 1;
    }
    char source[32] = "unknown";
    kv_get(marker, "source", source, sizeof(source));
    int keep_wifi = kv_ll(marker, "keep_wifi", 0) == 1 && strcmp(source, "button") != 0;
    free(marker);
    log_msg(LOG_WARNING, "factory reset (%s): erasing the settings%s", source, keep_wifi ? ", Wi-Fi kept" : "");

    reset_error[0] = '\0';
    empty_dir(CFG_DIR, cfg_keep, keep_wifi ? cfg_keep_wifi : NULL);
    rewrite_hosts();
    for (const char *const *d = emptied_dirs; *d; d++) empty_dir(*d, NULL, NULL);
    remove_watchdog_off();
    sync();

    streak_delete();
    if (unlink_durable(marker_path) != 0) reset_fail("cannot remove", RESET_MARKER);
    sync();
    if (reset_error[0]) {
        printf("error=%s\n", reset_error);
        return 1;
    }
    log_msg(LOG_WARNING, "factory reset (%s) done", source);
    printf("done\n");
    return 0;
}

int boot_guard_request_reset(const char *root_dir, const char *source, int keep_wifi) {
    const char *saved = g_root;
    g_root = root_dir ? root_dir : "/";
    int rc = cmd_reset_request(source, keep_wifi);
    g_root = saved;
    return rc;
}

void boot_guard_end_streak(const char *root_dir, const char *why) {
    const char *saved = g_root;
    g_root = root_dir ? root_dir : "/";
    streak_t s;
    streak_load(&s);
    if (s.exists && streak_delete() == 0) {
        log_msg(LOG_INFO, "streak of %d failed boot(s) ended: %s", s.failed, why);
    }
    g_root = saved;
}

static void usage(void) {
    fprintf(stderr,
            "Usage:\n"
            "  mixpad_updater boot begin [--recovery-requested] [--root DIR]\n"
            "  mixpad_updater boot healthy|status|reset|retry [--root DIR]\n"
            "  mixpad_updater crash list [--json] [--root DIR]\n"
            "  mixpad_updater crash delete ID|--all [--root DIR]\n"
            "  mixpad_updater factory-reset --request --source web|recovery|button [--keep-wifi] [--root DIR]\n"
            "  mixpad_updater factory-reset --run [--root DIR]\n");
}

int boot_guard_cli(int argc, char **argv) {
    if (argc < 3) {
        usage();
        return 2;
    }
    const char *group = argv[1], *cmd = argv[2], *id = NULL, *source = NULL;
    int json = 0, all = 0, keep_wifi = 0, recovery_requested = 0;
    for (int i = 3; i < argc; i++) {
        if (strcmp(argv[i], "--root") == 0 && i + 1 < argc) g_root = argv[++i];
        else if (strcmp(argv[i], "--source") == 0 && i + 1 < argc) source = argv[++i];
        else if (strcmp(argv[i], "--keep-wifi") == 0) keep_wifi = 1;
        else if (strcmp(argv[i], "--recovery-requested") == 0) recovery_requested = 1;
        else if (strcmp(argv[i], "--json") == 0) json = 1;
        else if (strcmp(argv[i], "--all") == 0) all = 1;
        else if (argv[i][0] != '-' && !id) id = argv[i];
        else {
            fprintf(stderr, "Unknown option: %s\n", argv[i]);
            return 2;
        }
    }
    openlog("mixpad_updater", LOG_PID | LOG_NDELAY, LOG_DAEMON);

    if (strcmp(group, "factory-reset") == 0 && !id && !json && !all) {
        if (strcmp(cmd, "--request") == 0) {
            int rc = cmd_reset_request(source, keep_wifi);
            if (rc == 0) printf("requested\n");
            return rc;
        }
        if (strcmp(cmd, "--run") == 0 && !source && !keep_wifi) return cmd_reset_run();
    } else if (strcmp(group, "boot") == 0 && !id && !json && !all && !source && !keep_wifi) {
        if (strcmp(cmd, "begin") == 0) return cmd_begin(recovery_requested);
        if (recovery_requested) {
            usage();
            return 2;
        }
        if (strcmp(cmd, "healthy") == 0) return cmd_healthy();
        if (strcmp(cmd, "status") == 0) return cmd_status();
        if (strcmp(cmd, "reset") == 0) return cmd_reset();
        if (strcmp(cmd, "retry") == 0) return cmd_retry();
    } else if (strcmp(group, "crash") == 0) {
        if (strcmp(cmd, "list") == 0 && !id && !all) return cmd_crash_list(json);
        if (strcmp(cmd, "delete") == 0 && !json && (id != NULL) != all) return cmd_crash_delete(id, all);
    }
    usage();
    return 2;
}
