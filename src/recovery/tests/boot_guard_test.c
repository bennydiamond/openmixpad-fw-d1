/*
 * boot_guard_test.c - Tests of the boot guard (mixpad_updater boot|crash) on a fixture root.
 *
 * Each test builds what the guard reads at a boot (pstore records, the RTC, the uptime) under a
 * temporary root, runs the guard there with --root, and checks its decision and what it wrote.
 * Built and run natively by `scripts/test.sh c`.
 */
#define _GNU_SOURCE
#include "../boot_guard.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

#define RTC_RESET_EPOCH 1501837200LL
#define REAL_DATE       1796061999LL /* 2026-11-30 */

static int failures, checks;
static char root[256];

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

/* ---- Fixture helpers ---- */

static void pathf(char *out, size_t sz, const char *fmt, ...) {
    char rel[256];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(rel, sizeof(rel), fmt, ap);
    va_end(ap);
    snprintf(out, sz, "%s%s", root, rel);
}

static void mkdirs(const char *rel) {
    char path[512], *p;
    pathf(path, sizeof(path), "%s", rel);
    for (p = path + strlen(root) + 1; *p; p++) {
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
    pathf(path, sizeof(path), "%s", rel);
    FILE *f = fopen(path, "w");
    if (!f) {
        perror(path);
        exit(2);
    }
    fputs(text, f);
    fclose(f);
}

static int exists(const char *rel) {
    char path[512];
    pathf(path, sizeof(path), "%s", rel);
    return access(path, F_OK) == 0;
}

static char *slurp(const char *rel) {
    static char buf[8192];
    char path[512];
    pathf(path, sizeof(path), "%s", rel);
    FILE *f = fopen(path, "r");
    if (!f) return NULL;
    size_t n = fread(buf, 1, sizeof(buf) - 1, f);
    fclose(f);
    buf[n] = '\0';
    return buf;
}

static int count_dir(const char *rel, const char *suffix) {
    char path[512];
    pathf(path, sizeof(path), "%s", rel);
    DIR *d = opendir(path);
    if (!d) return 0;
    int n = 0;
    struct dirent *e;
    while ((e = readdir(d)) != NULL) {
        size_t a = strlen(e->d_name), b = strlen(suffix);
        if (e->d_name[0] != '.' && a >= b && strcmp(e->d_name + a - b, suffix) == 0) n++;
    }
    closedir(d);
    return n;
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

static int failed_count(void) {
    char *s = slurp("/orb_data/boot_guard");
    if (!s) return 0;
    char *p = strstr(s, "failed=");
    return p ? atoi(p + 7) : -1;
}

static int run(const char *group, const char *cmd, const char *arg) {
    char *argv[8];
    int argc = 0;
    argv[argc++] = "mixpad_updater";
    argv[argc++] = (char *)group;
    argv[argc++] = (char *)cmd;
    if (arg) argv[argc++] = (char *)arg;
    argv[argc++] = "--root";
    argv[argc++] = root;
    argv[argc] = NULL;
    /* The guard's output and log lines are not what is checked here. */
    fflush(stdout);
    fflush(stderr);
    int out = dup(1), err = dup(2), devnull = open("/dev/null", O_WRONLY);
    dup2(devnull, 1);
    dup2(devnull, 2);
    int rc = boot_guard_cli(argc, argv);
    fflush(stdout);
    fflush(stderr);
    dup2(out, 1);
    dup2(err, 2);
    close(out);
    close(err);
    close(devnull);
    return rc;
}

/* A new boot: this boot's state (RAM) is gone, pstore holds what the previous boot left. */
typedef enum { CLOCK_WARM, CLOCK_COLD, CLOCK_WARM_UNSET } clock_t_kind;

static void new_boot(clock_t_kind clock) {
    char path[512];
    pathf(path, sizeof(path), "/tmp/mixpad_boot_guard");
    unlink(path);
    pathf(path, sizeof(path), "/sys/fs/pstore");
    rm_tree(path);
    mkdirs("/sys/fs/pstore");
    put("/proc/uptime", "12.34 40.00\n");
    char rtc[32];
    long long v = clock == CLOCK_WARM ? REAL_DATE
                : clock == CLOCK_COLD ? RTC_RESET_EPOCH + 12 + 2
                                      : RTC_RESET_EPOCH + 12 + 180; /* RTC never set, previous boot ran 3 min */
    snprintf(rtc, sizeof(rtc), "%lld\n", v);
    put("/sys/class/rtc/rtc0/since_epoch", rtc);
}

static void console_clean(void) {
    put("/sys/fs/pstore/console-ramoops-0",
        "[    0.000000] Booting Linux\n[  812.100000] mixpad: stopping\n[  812.368318] reboot: Restarting system\n");
}

static void console_no_restart(int n) {
    char text[256];
    snprintf(text, sizeof(text), "[    0.000000] Booting Linux\n[ %d.193102] RTW: cfg80211_rtw_get_txpower(wlan0)\n",
             100 + n);
    put("/sys/fs/pstore/console-ramoops-0", text);
}

static void panic_records(int n) {
    char text[512];
    snprintf(text, sizeof(text),
             "Oops#1 Part1\n<6>[    0.000000] Booting Linux\n<0>[   21.688561] Internal error: Oops: 96000006 [#1] SMP\n"
             "<4>[   21.688622] CPU: 0 PID: %d Comm: ffmpeg Tainted: G O 4.4.194 #14\n",
             2000 + n);
    put("/sys/fs/pstore/dmesg-ramoops-0", text);
    snprintf(text, sizeof(text),
             "Panic#2 Part1\n<6>[    0.000000] Booting Linux\n<4>[   21.688622] CPU: 0 PID: %d Comm: ffmpeg\n"
             "<0>[   21.832000] Kernel panic - not syncing: Fatal exception\n",
             2000 + n);
    put("/sys/fs/pstore/dmesg-ramoops-1", text);
    console_no_restart(n);
}

static void setup(void) {
    if (root[0]) rm_tree(root);
    snprintf(root, sizeof(root), "/tmp/boot_guard_test.XXXXXX");
    if (!mkdtemp(root)) {
        perror("mkdtemp");
        exit(2);
    }
    mkdirs("/orb_data");
    mkdirs("/tmp");
    mkdirs("/proc/sys/kernel");
    mkdirs("/sys/class/rtc/rtc0");
    put("/proc/sys/kernel/osrelease", "4.4.194\n");
}

static int orb_data_untouched(void) {
    return count_dir("/orb_data", "") == 0;
}

/* ---- Tests ---- */

static void test_clean_reboot_writes_nothing(void) {
    setup();
    new_boot(CLOCK_WARM);
    console_clean();
    CHECK(run("boot", "begin", NULL) == BOOT_MODE_NORMAL, "clean reboot: normal mode");
    CHECK(orb_data_untouched(), "clean reboot: /orb_data untouched");
    CHECK(exists("/sys/fs/pstore/console-ramoops-0"), "console log left alone");
}

static void test_cold_start_writes_nothing(void) {
    setup();
    /* A flicker or a short cut: the decayed console log has no restart line, the RTC restarted. */
    new_boot(CLOCK_COLD);
    console_no_restart(1);
    CHECK(run("boot", "begin", NULL) == BOOT_MODE_NORMAL, "cold start: normal");
    CHECK(orb_data_untouched(), "cold start: /orb_data untouched");
    /* A long outage: nothing survived. */
    new_boot(CLOCK_COLD);
    CHECK(run("boot", "begin", NULL) == BOOT_MODE_NORMAL, "empty pstore: normal");
    CHECK(orb_data_untouched(), "empty pstore: /orb_data untouched");
}

static void test_watchdog_reset_counts(void) {
    setup();
    new_boot(CLOCK_WARM);
    console_no_restart(1);
    CHECK(run("boot", "begin", NULL) == BOOT_MODE_NORMAL, "one failure: still normal");
    CHECK(failed_count() == 1, "watchdog reset counted: %d", failed_count());
    CHECK(count_dir("/orb_data/crash", ".meta") == 1, "one report");
    char *s = slurp("/orb_data/boot_guard");
    CHECK(s && strstr(s, "last_kind=watchdog"), "streak kind watchdog");
}

static void test_watchdog_with_unset_rtc_counts(void) {
    /* After a power-on the RTC holds its 2017 value until ntpd sets it; a warm reset still reads warm. */
    setup();
    new_boot(CLOCK_WARM_UNSET);
    console_no_restart(1);
    run("boot", "begin", NULL);
    CHECK(failed_count() == 1, "watchdog reset with unset RTC counted: %d", failed_count());
}

static void test_panic_pair_is_one_failure(void) {
    setup();
    new_boot(CLOCK_WARM);
    panic_records(1);
    run("boot", "begin", NULL);
    CHECK(failed_count() == 1, "Oops+Panic records count once: %d", failed_count());
    CHECK(count_dir("/orb_data/crash", ".meta") == 1, "one report for both records");
    CHECK(!exists("/sys/fs/pstore/dmesg-ramoops-0") && !exists("/sys/fs/pstore/dmesg-ramoops-1"),
          "records deleted once saved");
    char *st = slurp("/tmp/mixpad_boot_guard");
    CHECK(st && strstr(st, "previous=panic"), "state says panic");
}

static void test_panic_names_the_faulting_process(void) {
    setup();
    /* As on 2026-11-30: a warning earlier in the log, the oops in sh, then other CPUs' backtraces. */
    for (int i = 0; i < 5; i++) {
        new_boot(CLOCK_WARM);
        char rec[600];
        snprintf(rec, sizeof(rec),
                 "Oops#1 Part1\n<4>[    9.100000] CPU: 1 PID: 300 Comm: mixpad_dimmerd Not tainted\n"
                 "<6>[   20.739958] sysrq: SysRq : Trigger a crash\n<0>[   20.740129] Internal error: Oops: 96000046 [#1] SMP\n"
                 "<4>[   20.740191] CPU: 2 PID: %d Comm: sh Tainted: G O 4.4.194 #14\n"
                 "<4>[   20.749600] CPU: 0 PID: 1984 Comm: mixpad_webd Tainted: G O 4.4.194 #14\n", 2574 + i);
        put("/sys/fs/pstore/dmesg-ramoops-0", rec);
        run("boot", "begin", NULL);
    }
    char *st = slurp("/tmp/mixpad_boot_guard");
    CHECK(st && strstr(st, "kernel panic in sh)"), "the faulting process, not another CPU's: %s", st ? st : "");
}

static void test_panic_wins_over_cold_start(void) {
    setup();
    new_boot(CLOCK_COLD);
    panic_records(1);
    run("boot", "begin", NULL);
    CHECK(failed_count() == 1, "a panic record counts even after a power cut");
}

static void test_damaged_records_are_dropped(void) {
    setup();
    new_boot(CLOCK_COLD);
    put("/sys/fs/pstore/dmesg-ramoops-0", "Oo#s#1 Pa+t1\n<6>[  0.0] Lknux\n");
    put("/sys/fs/pstore/dmesg-ramoops-1.enc.z", "\x1f\x8b garbage");
    CHECK(run("boot", "begin", NULL) == BOOT_MODE_NORMAL, "damaged records: normal");
    CHECK(!exists("/sys/fs/pstore/dmesg-ramoops-0") && !exists("/sys/fs/pstore/dmesg-ramoops-1.enc.z"),
          "damaged records deleted");
    CHECK(orb_data_untouched(), "damaged records: no report, no count");
}

static void test_loop_reaches_recovery_then_safe(void) {
    setup();
    int rc = 0;
    for (int i = 1; i <= 8; i++) {
        new_boot(CLOCK_WARM);
        panic_records(i);
        rc = run("boot", "begin", NULL);
        int want = i >= 8 ? BOOT_MODE_SAFE : i >= 5 ? BOOT_MODE_RECOVERY : BOOT_MODE_NORMAL;
        CHECK(rc == want, "after %d failed boots: mode %d, want %d", i, rc, want);
    }
    char *st = slurp("/tmp/mixpad_boot_guard");
    CHECK(st && strstr(st, "reason=the last 8 starts") && strstr(st, "kernel panic in ffmpeg"), "reason: %s",
          st ? st : "(none)");
}

static void test_clean_reboot_keeps_the_count(void) {
    setup();
    for (int i = 1; i <= 5; i++) {
        new_boot(CLOCK_WARM);
        panic_records(i);
        run("boot", "begin", NULL);
    }
    /* "Restart in recovery": a clean reboot, back in Recovery Mode, no escalation. */
    new_boot(CLOCK_WARM);
    console_clean();
    CHECK(run("boot", "begin", NULL) == BOOT_MODE_RECOVERY, "clean reboot stays in recovery");
    CHECK(failed_count() == 5, "count unchanged: %d", failed_count());
    /* A power cut neither. */
    new_boot(CLOCK_COLD);
    console_no_restart(99);
    CHECK(run("boot", "begin", NULL) == BOOT_MODE_RECOVERY, "cold start stays in recovery");
    CHECK(failed_count() == 5, "count unchanged after a cold start: %d", failed_count());
}

static void test_begin_decides_once_per_boot(void) {
    setup();
    new_boot(CLOCK_WARM);
    panic_records(1);
    run("boot", "begin", NULL);
    panic_records(2); /* even if pstore changed, the same boot keeps its decision */
    run("boot", "begin", NULL);
    CHECK(failed_count() == 1, "second begin in the same boot does nothing: %d", failed_count());
}

static void test_power_cut_during_begin_does_not_count_twice(void) {
    setup();
    new_boot(CLOCK_WARM);
    panic_records(1);
    run("boot", "begin", NULL);
    /* As if the power was cut before the records were deleted: the same records again. */
    new_boot(CLOCK_WARM);
    panic_records(1);
    run("boot", "begin", NULL);
    CHECK(failed_count() == 1, "same records counted once: %d", failed_count());
    CHECK(count_dir("/orb_data/crash", ".meta") == 1, "same records reported once");
    /* As if the power was cut after the report but before the streak file. */
    char path[512];
    pathf(path, sizeof(path), "/orb_data/boot_guard");
    unlink(path);
    new_boot(CLOCK_WARM);
    panic_records(1);
    run("boot", "begin", NULL);
    CHECK(failed_count() == 1, "counted once the streak file is written: %d", failed_count());
    CHECK(count_dir("/orb_data/crash", ".meta") == 1, "no second report");
}

static void test_healthy_ends_the_streak(void) {
    setup();
    new_boot(CLOCK_WARM);
    console_clean();
    run("boot", "begin", NULL);
    CHECK(run("boot", "healthy", NULL) == 0 && orb_data_untouched(), "healthy without a streak writes nothing");

    new_boot(CLOCK_WARM);
    panic_records(1);
    run("boot", "begin", NULL);
    new_boot(CLOCK_WARM);
    console_no_restart(2);
    run("boot", "begin", NULL);
    CHECK(failed_count() == 2, "two failures: %d", failed_count());
    CHECK(run("boot", "healthy", NULL) == 0, "healthy ok");
    CHECK(!exists("/orb_data/boot_guard"), "streak file deleted");
    char meta[512];
    pathf(meta, sizeof(meta), "/orb_data/crash");
    DIR *d = opendir(meta);
    int resolved = 0;
    struct dirent *e;
    while (d && (e = readdir(d)) != NULL) {
        size_t n = strlen(e->d_name);
        if (n > 5 && strcmp(e->d_name + n - 5, ".meta") == 0) {
            char rel[300];
            snprintf(rel, sizeof(rel), "/orb_data/crash/%s", e->d_name);
            char *s = slurp(rel);
            if (s && strstr(s, "resolved_after=2")) resolved++;
        }
    }
    if (d) closedir(d);
    CHECK(resolved == 2, "both reports resolved after 2: %d", resolved);
}

static void test_healthy_in_recovery_clamps(void) {
    setup();
    for (int i = 1; i <= 7; i++) {
        new_boot(CLOCK_WARM);
        panic_records(i);
        run("boot", "begin", NULL);
    }
    CHECK(failed_count() == 7, "seven failures");
    run("boot", "healthy", NULL);
    CHECK(failed_count() == 5, "a recovery boot that stays up sets the count back to 5: %d", failed_count());
    run("boot", "healthy", NULL);
    CHECK(failed_count() == 5, "and never ends the streak: %d", failed_count());
}

static void test_retry_gives_one_more_chance(void) {
    setup();
    for (int i = 1; i <= 5; i++) {
        new_boot(CLOCK_WARM);
        panic_records(i);
        run("boot", "begin", NULL);
    }
    CHECK(run("boot", "retry", NULL) == 0 && failed_count() == 4, "retry sets 4");
    new_boot(CLOCK_WARM);
    console_clean();
    CHECK(run("boot", "begin", NULL) == BOOT_MODE_NORMAL, "the next boot is normal");
    new_boot(CLOCK_WARM);
    panic_records(6);
    CHECK(run("boot", "begin", NULL) == BOOT_MODE_RECOVERY, "one more failure: back to recovery");

    CHECK(run("boot", "reset", NULL) == 0 && !exists("/orb_data/boot_guard"), "reset deletes the streak");
    CHECK(run("boot", "retry", NULL) == 0 && !exists("/orb_data/boot_guard"), "retry without a streak writes nothing");
}

static void test_keeps_ten_reports(void) {
    setup();
    for (int i = 1; i <= 12; i++) {
        new_boot(CLOCK_WARM);
        panic_records(i);
        run("boot", "begin", NULL);
        run("boot", "healthy", NULL); /* keeps the streak short; reports stay */
        new_boot(CLOCK_WARM);
        console_clean();
        run("boot", "begin", NULL);
        run("boot", "healthy", NULL);
    }
    CHECK(count_dir("/orb_data/crash", ".meta") == 10, "10 reports kept: %d", count_dir("/orb_data/crash", ".meta"));
    CHECK(count_dir("/orb_data/crash", ".txt.gz") == 10, "10 report files kept");
    char path[512];
    pathf(path, sizeof(path), "/orb_data/crash");
    DIR *d = opendir(path);
    struct dirent *e;
    int oldest = 1;
    while (d && (e = readdir(d)) != NULL) {
        if (strncmp(e->d_name, "0001-", 5) == 0 || strncmp(e->d_name, "0002-", 5) == 0) oldest = 0;
    }
    if (d) closedir(d);
    CHECK(oldest, "the two oldest were deleted");
}

static void test_report_content(void) {
    setup();
    new_boot(CLOCK_WARM);
    panic_records(1);
    run("boot", "begin", NULL);
    char dir[512];
    pathf(dir, sizeof(dir), "/orb_data/crash");
    DIR *d = opendir(dir);
    struct dirent *e;
    char gz[700] = "";
    while (d && (e = readdir(d)) != NULL) {
        size_t n = strlen(e->d_name);
        if (n > 7 && strcmp(e->d_name + n - 7, ".txt.gz") == 0) snprintf(gz, sizeof(gz), "%s/%s", dir, e->d_name);
    }
    if (d) closedir(d);
    CHECK(strstr(gz, "/0001-") != NULL, "id starts with the sequence: %s", gz);
    gzFile f = gzopen(gz, "rb");
    static char text[16384];
    int n = f ? gzread(f, text, sizeof(text) - 1) : -1;
    if (f) gzclose(f);
    text[n > 0 ? n : 0] = '\0';
    CHECK(strstr(text, "Kind: kernel panic in ffmpeg"), "kind line");
    CHECK(strstr(text, "Previous boot ended at uptime: 21.8 s"), "uptime line");
    CHECK(strstr(text, "Kernel: 4.4.194"), "kernel line");
    CHECK(strstr(text, "===== dmesg-ramoops-0 =====") && strstr(text, "===== dmesg-ramoops-1 ====="), "both records");
    CHECK(strstr(text, "Kernel panic - not syncing"), "record text");
    CHECK(strstr(text, "previous boot's console"), "console log included");
}

static void test_crash_delete(void) {
    setup();
    for (int i = 1; i <= 3; i++) {
        new_boot(CLOCK_WARM);
        panic_records(i);
        run("boot", "begin", NULL);
    }
    char dir[512];
    pathf(dir, sizeof(dir), "/orb_data/crash");
    DIR *d = opendir(dir);
    struct dirent *e;
    char id[64] = "";
    while (d && (e = readdir(d)) != NULL) {
        if (strncmp(e->d_name, "0002-", 5) == 0 && strstr(e->d_name, ".meta")) {
            snprintf(id, sizeof(id), "%.*s", (int)(strlen(e->d_name) - 5), e->d_name);
        }
    }
    if (d) closedir(d);
    CHECK(run("crash", "delete", id) == 0, "delete %s", id);
    CHECK(count_dir("/orb_data/crash", ".meta") == 2 && count_dir("/orb_data/crash", ".txt.gz") == 2, "one deleted");
    CHECK(run("crash", "delete", id) == 1, "deleting it again fails");
    CHECK(run("crash", "delete", "../boot_guard") == 2, "a path is not an id");
    CHECK(exists("/orb_data/boot_guard"), "the streak is not touched");
    CHECK(run("crash", "delete", "--all") == 0 && count_dir("/orb_data/crash", "") == 0, "delete all");
    CHECK(failed_count() == 3, "deleting reports keeps the streak");
}

static void test_crash_list_json(void) {
    setup();
    new_boot(CLOCK_WARM);
    console_no_restart(1);
    run("boot", "begin", NULL);
    char out[512];
    pathf(out, sizeof(out), "/list.json");
    fflush(stdout);
    int saved = dup(1), fd = open(out, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    dup2(fd, 1);
    char *argv[] = { "mixpad_updater", "crash", "list", "--json", "--root", root, NULL };
    int rc = boot_guard_cli(6, argv);
    fflush(stdout);
    dup2(saved, 1);
    close(saved);
    close(fd);
    char *s = slurp("/list.json");
    CHECK(rc == 0 && s, "list ok");
    CHECK(s && strstr(s, "{\"streak\":{\"failed\":1,"), "streak in json: %s", s ? s : "");
    CHECK(s && strstr(s, "\"kind\":\"watchdog\"") && strstr(s, "\"date_known\":true"), "report in json: %s", s ? s : "");
}

static void test_end_streak_after_update(void) {
    setup();
    new_boot(CLOCK_WARM);
    panic_records(1);
    run("boot", "begin", NULL);
    boot_guard_end_streak(root, "test");
    CHECK(!exists("/orb_data/boot_guard"), "update ends the streak");
    CHECK(count_dir("/orb_data/crash", ".meta") == 1, "reports stay");
}

/* ---- Factory reset ---- */

/* /userdata as on a real device (2026-11-30), plus a settings file added later, a file the owner put
 * elsewhere in /userdata, and links out of /userdata/cfg that must not be followed. */
static const char *const cfg_settings[] = {
    "button.json", "button.json.bak", "button.json.lock", "dimmer.json", "dimmer.json.bak", "dimmer.json.lock",
    "dimmer_coordinator.json", "display.json", "energy.json", "energy.json.lock", "ha_link.json",
    "homeassistant.json", "locale.json", "media.json", "mqtt.json", "network.json", "syslog.json",
    "system.json", "system.json.bak", "tls.crt", "tls.key", "ui.json", "ui.json.bak", "ui.json.lock",
    "bluetooth.json", "btproxy.key", "future_namespace.json", NULL,
};
static const char *const kept_files[] = {
    "/userdata/cfg/dhcpcd.duid", "/userdata/cfg/.wpa_supplicant.conf.bak", "/userdata/wifi_chip",
    "/userdata/bt_pcba_test", "/userdata/bin/tool", "/userdata/recovery/last_log",
    "/userdata/config/speech/model", "/userdata/audio/chime.wav", "/userdata/flutter_gui/mixpad_gui",
    "/userdata/update-manifest.json", "/userdata/owner_tool", "/outside_target", NULL,
};

static void fixture_userdata(void) {
    mkdirs("/userdata/cfg");
    mkdirs("/userdata/lib/bluetooth/00:11:22:12:34:57");
    mkdirs("/userdata/lib/btproxy");
    mkdirs("/userdata/mixpad_ui/flutter_engine");
    mkdirs("/userdata/bin");
    mkdirs("/userdata/recovery");
    mkdirs("/userdata/config/speech");
    mkdirs("/userdata/audio");
    mkdirs("/userdata/flutter_gui");
    mkdirs("/oem");
    mkdirs("/etc");
    for (const char *const *f = cfg_settings; *f; f++) {
        char rel[128];
        snprintf(rel, sizeof(rel), "/userdata/cfg/%s", *f);
        put(rel, "{}\n");
    }
    put("/userdata/cfg/hosts", "127.0.0.1\tlocalhost\n127.0.1.1\trk3326_64\n192.168.0.22 host-pc\n");
    put("/userdata/cfg/wpa_supplicant.conf", "network={ssid=\"home\"}\n");
    put("/userdata/cfg/wpa_supplicant.conf.lock", "");
    put("/userdata/lib/bluetooth/00:11:22:12:34:57/settings", "pairing\n");
    put("/userdata/lib/btproxy/bonds-001122123457.json", "{}\n");
    put("/userdata/mixpad_ui/flutter_engine/state", "x\n");
    for (const char *const *f = kept_files; *f; f++) put(*f, "keep\n");
    put("/oem/watchdog.off", "");
    put("/etc/hostname", "rk3326_64\n");
    /* Links in /userdata/cfg: removed as links, what they point to is kept. */
    char link[512], target[512];
    pathf(link, sizeof(link), "/userdata/cfg/link_to_file");
    pathf(target, sizeof(target), "/outside_target");
    if (symlink(target, link) != 0) perror("symlink");
    pathf(link, sizeof(link), "/userdata/cfg/link_to_dir");
    pathf(target, sizeof(target), "/userdata/audio");
    if (symlink(target, link) != 0) perror("symlink");
}

static int run_reset(const char *what, const char *source, int keep_wifi) {
    char *argv[10];
    int argc = 0;
    argv[argc++] = "mixpad_updater";
    argv[argc++] = "factory-reset";
    argv[argc++] = (char *)what;
    if (source) {
        argv[argc++] = "--source";
        argv[argc++] = (char *)source;
    }
    if (keep_wifi) argv[argc++] = "--keep-wifi";
    argv[argc++] = "--root";
    argv[argc++] = root;
    argv[argc] = NULL;
    fflush(stdout);
    fflush(stderr);
    int out = dup(1), err = dup(2), devnull = open("/dev/null", O_WRONLY);
    dup2(devnull, 1);
    dup2(devnull, 2);
    int rc = boot_guard_cli(argc, argv);
    fflush(stdout);
    fflush(stderr);
    dup2(out, 1);
    dup2(err, 2);
    close(out);
    close(err);
    close(devnull);
    return rc;
}

static void check_erased_and_kept(int wifi_kept) {
    for (const char *const *f = cfg_settings; *f; f++) {
        char rel[128];
        snprintf(rel, sizeof(rel), "/userdata/cfg/%s", *f);
        CHECK(!exists(rel), "erased: %s", rel);
    }
    for (const char *const *f = kept_files; *f; f++) CHECK(exists(*f), "kept: %s", *f);
    CHECK(!exists("/userdata/cfg/link_to_file") && !exists("/userdata/cfg/link_to_dir"), "links in cfg removed");
    CHECK(exists("/userdata/lib/bluetooth") && count_dir("/userdata/lib/bluetooth", "") == 0, "pairings erased, directory kept");
    CHECK(exists("/userdata/lib/btproxy") && count_dir("/userdata/lib/btproxy", "") == 0, "proxy bonds erased, directory kept");
    CHECK(exists("/userdata/mixpad_ui") && count_dir("/userdata/mixpad_ui", "") == 0, "UI state erased");
    CHECK(!exists("/oem/watchdog.off"), "watchdog.off removed");
    char *hosts = slurp("/userdata/cfg/hosts");
    CHECK(hosts && strcmp(hosts, "127.0.0.1\tlocalhost\n127.0.1.1\trk3326_64\n") == 0, "hosts as stock: %s",
          hosts ? hosts : "(none)");
    CHECK(exists("/userdata/cfg/wpa_supplicant.conf") == wifi_kept, "Wi-Fi %s", wifi_kept ? "kept" : "erased");
    CHECK(exists("/userdata/cfg/wpa_supplicant.conf.lock") == wifi_kept, "Wi-Fi lock %s", wifi_kept ? "kept" : "erased");
    CHECK(!exists("/orb_data/.factory_reset"), "marker deleted");
    CHECK(!exists("/orb_data/boot_guard"), "streak ended");
}

static void test_reset_runs_only_when_requested(void) {
    setup();
    fixture_userdata();
    CHECK(run_reset("--run", NULL, 0) == 1, "--run without a request fails");
    CHECK(exists("/userdata/cfg/ui.json") && exists("/userdata/cfg/wpa_supplicant.conf"), "nothing erased");
    CHECK(run_reset("--request", "elsewhere", 0) == 2, "unknown source refused");
    CHECK(run_reset("--request", NULL, 0) == 2, "missing source refused");
    CHECK(!exists("/orb_data/.factory_reset"), "no marker written");
}

static void test_reset_from_the_web_keeps_wifi(void) {
    setup();
    fixture_userdata();
    for (int i = 1; i <= 2; i++) { /* a streak to end */
        new_boot(CLOCK_WARM);
        panic_records(i);
        run("boot", "begin", NULL);
    }
    CHECK(run_reset("--request", "web", 1) == 0, "request");
    char *m = slurp("/orb_data/.factory_reset");
    CHECK(m && strstr(m, "keep_wifi=1\nsource=web\n"), "marker: %s", m ? m : "(none)");
    CHECK(exists("/userdata/cfg/ui.json"), "a request erases nothing by itself");
    new_boot(CLOCK_WARM);
    console_clean();
    CHECK(run("boot", "begin", NULL) == BOOT_MODE_RESET, "the next boot sees the request");
    CHECK(run_reset("--run", NULL, 0) == 0, "the reset runs");
    check_erased_and_kept(1);
    CHECK(count_dir("/orb_data/crash", ".meta") == 2, "crash reports kept");
}

static void test_reset_without_wifi(void) {
    setup();
    fixture_userdata();
    run_reset("--request", "recovery", 0);
    CHECK(run_reset("--run", NULL, 0) == 0, "the reset runs");
    check_erased_and_kept(0);
}

static void test_button_reset_always_erases_wifi(void) {
    setup();
    fixture_userdata();
    run_reset("--request", "button", 1);
    char *m = slurp("/orb_data/.factory_reset");
    CHECK(m && strstr(m, "keep_wifi=0\nsource=button\n"), "button marker: %s", m ? m : "(none)");
    run_reset("--run", NULL, 0);
    check_erased_and_kept(0);
}

static void test_reset_repeats_after_a_power_cut(void) {
    setup();
    fixture_userdata();
    run_reset("--request", "web", 0);
    /* As if the power was cut half-way: some files already gone, the marker still there. */
    char path[512];
    pathf(path, sizeof(path), "/userdata/cfg/ui.json");
    unlink(path);
    pathf(path, sizeof(path), "/userdata/cfg/hosts");
    unlink(path);
    CHECK(run_reset("--run", NULL, 0) == 0, "the reset completes");
    check_erased_and_kept(0);
}

static void test_reset_that_fails_does_not_trap(void) {
    setup();
    fixture_userdata();
    /* Something the reset cannot handle: a file where a directory should be. */
    char path[512];
    pathf(path, sizeof(path), "/userdata/mixpad_ui");
    rm_tree(path);
    put("/userdata/mixpad_ui", "not a directory\n");
    run_reset("--request", "web", 0);
    CHECK(run_reset("--run", NULL, 0) == 1, "the failure is reported");
    CHECK(!exists("/orb_data/.factory_reset"), "the marker is gone: no cycle of reboots");
    CHECK(!exists("/userdata/cfg/ui.json"), "the rest was erased");
}

static void test_pending_restore(void) {
    setup();
    new_boot(CLOCK_WARM);
    console_clean();
    put("/orb_data/.restore", "archive=/userdata/.restore/backup.tar.gz\nitems=ui\nreset_first=0\nsource=recovery\n");
    CHECK(run("boot", "begin", NULL) == BOOT_MODE_RESET, "a staged restore is maintenance");
    char *st = slurp("/tmp/mixpad_boot_guard");
    CHECK(st && strstr(st, "pending=restore\n") && strstr(st, "reason=settings restore requested (recovery)"),
          "state: %s", st ? st : "");
    new_boot(CLOCK_WARM);
    console_clean();
    put("/orb_data/.factory_reset", "keep_wifi=0\nsource=recovery\n");
    run("boot", "begin", NULL);
    st = slurp("/tmp/mixpad_boot_guard");
    CHECK(st && strstr(st, "pending=reset,restore\n") &&
              strstr(st, "reason=factory reset and settings restore requested (recovery)"),
          "both: %s", st ? st : "");
    CHECK(run("boot", "begin", NULL) == BOOT_MODE_RESET, "the same boot keeps its decision");
}

static void test_recovery_requested_with_the_button(void) {
    setup();
    new_boot(CLOCK_WARM);
    console_clean();
    CHECK(run("boot", "begin", "--recovery-requested") == BOOT_MODE_RECOVERY, "the button asks for Recovery Mode");
    char *st = slurp("/tmp/mixpad_boot_guard");
    CHECK(st && strstr(st, "reason=Recovery Mode was requested with the button"), "reason: %s", st ? st : "");
    CHECK(orb_data_untouched(), "nothing written");
    /* A streak is kept through a requested recovery boot. */
    new_boot(CLOCK_WARM);
    panic_records(1);
    run("boot", "begin", "--recovery-requested");
    run("boot", "healthy", NULL);
    CHECK(failed_count() == 1, "the backstop of a recovery boot does not end the streak: %d", failed_count());
    /* Safe Mode and a requested reset win over the button. */
    for (int i = 2; i <= 8; i++) {
        new_boot(CLOCK_WARM);
        panic_records(i);
        run("boot", "begin", NULL);
    }
    new_boot(CLOCK_WARM);
    console_clean();
    CHECK(run("boot", "begin", "--recovery-requested") == BOOT_MODE_SAFE, "safe mode stays safe");
    CHECK(run("boot", "healthy", "--recovery-requested") == 2, "the flag belongs to begin only");
}

int main(void) {
    test_clean_reboot_writes_nothing();
    test_cold_start_writes_nothing();
    test_watchdog_reset_counts();
    test_watchdog_with_unset_rtc_counts();
    test_panic_pair_is_one_failure();
    test_panic_wins_over_cold_start();
    test_panic_names_the_faulting_process();
    test_damaged_records_are_dropped();
    test_loop_reaches_recovery_then_safe();
    test_clean_reboot_keeps_the_count();
    test_begin_decides_once_per_boot();
    test_power_cut_during_begin_does_not_count_twice();
    test_healthy_ends_the_streak();
    test_healthy_in_recovery_clamps();
    test_retry_gives_one_more_chance();
    test_keeps_ten_reports();
    test_report_content();
    test_crash_delete();
    test_crash_list_json();
    test_end_streak_after_update();
    test_recovery_requested_with_the_button();
    test_pending_restore();
    test_reset_runs_only_when_requested();
    test_reset_from_the_web_keeps_wifi();
    test_reset_without_wifi();
    test_button_reset_always_erases_wifi();
    test_reset_repeats_after_a_power_cut();
    test_reset_that_fails_does_not_trap();
    if (root[0]) rm_tree(root);
    printf("boot guard: %d checks, %d failed\n", checks, failures);
    return failures ? 1 : 0;
}
