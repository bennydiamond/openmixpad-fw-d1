/*
 * mixpad_updater.c - Two-Pass Streaming Updater & Recovery Orchestrator for MixPad D1
 *
 * Implements:
 *   - Pass 1: In-stream validation of v2 .tar.gz manifest + SHA-256 + byte sizes.
 *   - Recovery two-slot self-update: recovery entries -> /orb_data/recovery.next ->
 *     handoff execv -> recovery -> recovery.prev / recovery.next -> recovery promotion.
 *   - Managed userland stop/handoff using /tmp/update_active.pid + recovery LCD/Web UI,
 *     preserving failsafes (dropbear, inetd, btn_listener.sh, wifi_failover.sh,
 *     thermal_supervisor.sh) and minimizing mixpad_dimmerd interruption.
 *   - /orb_data/.update_in_progress marker + /oem rw/ro remount + Pass 2 atomic install.
 *   - Startup health gate (webd :8080 /healthz + mixpad_gui stability) with automatic
 *     fallback to Recovery Mode on any install or startup failure.
 */

#define _GNU_SOURCE
#include "pkg_stream.h"
#include "sha256.h"

#include <arpa/inet.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <libgen.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <syslog.h>
#include <time.h>
#include <unistd.h>

#ifndef MIXPAD_VERSION
#define MIXPAD_VERSION "0.1.0"
#endif

#define DEFAULT_STATUS_FILE     "/tmp/mixpad_update_status.json"
#define UPDATE_ACTIVE_PID_FILE  "/tmp/update_active.pid"
#define LCD_SOCK_PATH           "/tmp/mixpad_recovery_lcd.sock"
#define MARKER_REL_PATH         "/orb_data/.update_in_progress"
#define ERROR_LOG_REL_PATH      "/orb_data/last_update_error.log"

typedef struct {
    const char *root_dir;
    const char *package_path;
    const char *status_path;
    char recovery_dir[512];
    int recovery_handoff;
    int manage_services;
    int oem_was_ro;
    int dimmerd_stopped_for_replace;
    pid_t lcd_pid;
    pid_t web_pid;
    char version[96];
} updater_ctx_t;

/* ---- Small safe string/process/filesystem helpers ---- */

static int parse_positive_pid(const char *s, pid_t *out) {
    if (!s || *s < '0' || *s > '9') return -1;
    long v = 0;
    while (*s >= '0' && *s <= '9') {
        if (v > 10000000L) return -1;
        v = v * 10L + (*s - '0');
        s++;
    }
    if (*s != '\0' || v <= 0) return -1;
    *out = (pid_t)v;
    return 0;
}

static void join_path(const char *root_dir, const char *abs_path, char *out, size_t out_sz) {
    if (!root_dir || strcmp(root_dir, "/") == 0) {
        snprintf(out, out_sz, "%s", abs_path);
    } else {
        size_t len = strlen(root_dir);
        while (len > 0 && root_dir[len - 1] == '/') len--;
        snprintf(out, out_sz, "%.*s%s", (int)len, root_dir, abs_path);
    }
}

static int file_exists_exec(const char *path) {
    return access(path, X_OK) == 0;
}

static int write_atomic_text(const char *path, const char *text, mode_t mode) {
    char tmp[528];
    snprintf(tmp, sizeof(tmp), "%s.tmp", path);
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, mode);
    if (fd < 0) return -1;
    size_t len = strlen(text);
    size_t off = 0;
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
    fsync(fd);
    close(fd);
    if (rename(tmp, path) != 0) {
        unlink(tmp);
        return -1;
    }
    return 0;
}

static void json_escape_into(const char *src, char *dst, size_t dst_sz) {
    size_t j = 0;
    for (size_t i = 0; src && src[i] && j + 7 < dst_sz; i++) {
        unsigned char c = (unsigned char)src[i];
        if (c == '"' || c == '\\') {
            dst[j++] = '\\';
            dst[j++] = (char)c;
        } else if (c == '\n') {
            dst[j++] = '\\';
            dst[j++] = 'n';
        } else if (c == '\r') {
            dst[j++] = '\\';
            dst[j++] = 'r';
        } else if (c == '\t') {
            dst[j++] = '\\';
            dst[j++] = 't';
        } else if (c < 0x20) {
            j += (size_t)snprintf(dst + j, dst_sz - j, "\\u%04x", c);
        } else {
            dst[j++] = (char)c;
        }
    }
    dst[j] = '\0';
}

static void write_status_json(const char *status_path, const char *phase, int progress,
                              const char *step, const char *error_msg, const char *version) {
    if (!status_path || !*status_path) return;
    char e_phase[64], e_step[256], e_err[384], e_ver[128];
    json_escape_into(phase ? phase : "idle", e_phase, sizeof(e_phase));
    json_escape_into(step ? step : "", e_step, sizeof(e_step));
    json_escape_into(error_msg ? error_msg : "", e_err, sizeof(e_err));
    json_escape_into(version ? version : "", e_ver, sizeof(e_ver));

    char json[1024];
    snprintf(json, sizeof(json),
             "{\n"
             "  \"phase\": \"%s\",\n"
             "  \"progress\": %d,\n"
             "  \"step\": \"%s\",\n"
             "  \"error\": \"%s\",\n"
             "  \"version\": \"%s\",\n"
             "  \"recovery_version\": \"%s\",\n"
             "  \"updated_at\": %ld\n"
             "}\n",
             e_phase, progress, e_step, e_err, e_ver, MIXPAD_VERSION, (long)time(NULL));
    write_atomic_text(status_path, json, 0644);
}

static int rm_rf(const char *path) {
    int dfd = open(path, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC);
    if (dfd < 0) {
        if (errno == ENOENT) return 0;
        if (errno == ENOTDIR || errno == ELOOP) return unlink(path);
        return -1;
    }
    DIR *d = fdopendir(dfd);
    if (!d) {
        close(dfd);
        return -1;
    }
    struct dirent *ent;
    int rc = 0;
    while ((ent = readdir(d)) != NULL) {
        if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) continue;
        char child[512];
        snprintf(child, sizeof(child), "%s/%s", path, ent->d_name);
        if (rm_rf(child) != 0) rc = -1;
    }
    closedir(d);
    if (rmdir(path) != 0) rc = -1;
    return rc;
}

static void lcd_send_line(const char *fmt, ...) {
    char msg[320];
    va_list ap;
    va_start(ap, fmt);
    int len = vsnprintf(msg, sizeof(msg) - 1, fmt, ap);
    va_end(ap);
    if (len <= 0) return;
    if (len >= (int)sizeof(msg) - 1) len = (int)sizeof(msg) - 2;
    if (msg[len - 1] != '\n') {
        msg[len++] = '\n';
        msg[len] = '\0';
    }

    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return;

    struct timeval tv = { .tv_sec = 0, .tv_usec = 200000 };
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", LCD_SOCK_PATH);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0) {
        size_t off = 0;
        while (off < (size_t)len) {
            ssize_t nw = write(fd, msg + off, (size_t)len - off);
            if (nw <= 0) break;
            off += (size_t)nw;
        }
    }
    close(fd);
}

static void find_primary_ip(char *out, size_t out_sz) {
    out[0] = '\0';
    struct ifaddrs *ifap = NULL;
    if (getifaddrs(&ifap) != 0) return;

    const char *preferred[3] = { "wlan0", "ap0", NULL };
    for (int pass = 0; pass < 3 && out[0] == '\0'; pass++) {
        for (struct ifaddrs *ifa = ifap; ifa != NULL; ifa = ifa->ifa_next) {
            if (!ifa->ifa_addr || ifa->ifa_addr->sa_family != AF_INET) continue;
            if (strcmp(ifa->ifa_name, "lo") == 0) continue;
            if (preferred[pass] && strcmp(ifa->ifa_name, preferred[pass]) != 0) continue;
            struct sockaddr_in *sin = (struct sockaddr_in *)ifa->ifa_addr;
            if (inet_ntop(AF_INET, &sin->sin_addr, out, (socklen_t)out_sz)) {
                break;
            }
        }
    }
    freeifaddrs(ifap);
}

/* ---- /proc process inspection & signal helpers ---- */

static pid_t find_pid_by_name(const char *target_name) {
    DIR *d = opendir("/proc");
    if (!d) return -1;
    pid_t self = getpid();
    struct dirent *ent;
    pid_t found = -1;

    while ((ent = readdir(d)) != NULL) {
        pid_t pid = 0;
        if (parse_positive_pid(ent->d_name, &pid) != 0 || pid == self) continue;

        char comm_path[64];
        snprintf(comm_path, sizeof(comm_path), "/proc/%d/comm", (int)pid);
        FILE *f = fopen(comm_path, "r");
        if (f) {
            char comm[64];
            if (fgets(comm, sizeof(comm), f)) {
                size_t l = strlen(comm);
                while (l > 0 && (comm[l - 1] == '\n' || comm[l - 1] == '\r')) comm[--l] = '\0';
                if (strcmp(comm, target_name) == 0) {
                    fclose(f);
                    found = pid;
                    break;
                }
            }
            fclose(f);
        }

        char cmd_path[64];
        snprintf(cmd_path, sizeof(cmd_path), "/proc/%d/cmdline", (int)pid);
        int cfd = open(cmd_path, O_RDONLY | O_CLOEXEC);
        if (cfd >= 0) {
            char cmdline[256];
            ssize_t nr = read(cfd, cmdline, sizeof(cmdline) - 1);
            close(cfd);
            if (nr > 0) {
                cmdline[nr] = '\0';
                const char *slash = strrchr(cmdline, '/');
                const char *base = slash ? slash + 1 : cmdline;
                if (strcmp(base, target_name) == 0) {
                    found = pid;
                    break;
                }
            }
        }
    }

    closedir(d);
    return found;
}

static void kill_proc_names(const char **names, size_t count, int wait_ms) {
    for (size_t i = 0; i < count; i++) {
        pid_t pid;
        while ((pid = find_pid_by_name(names[i])) > 0) {
            kill(pid, SIGTERM);
            break; /* send SIGTERM to each distinct name first */
        }
    }

    int elapsed = 0;
    while (elapsed < wait_ms) {
        int any_alive = 0;
        for (size_t i = 0; i < count; i++) {
            if (find_pid_by_name(names[i]) > 0) {
                any_alive = 1;
                break;
            }
        }
        if (!any_alive) return;
        usleep(100000);
        elapsed += 100;
    }

    for (size_t i = 0; i < count; i++) {
        DIR *d = opendir("/proc");
        if (!d) break;
        pid_t self = getpid();
        struct dirent *ent;
        while ((ent = readdir(d)) != NULL) {
            pid_t pid = 0;
            if (parse_positive_pid(ent->d_name, &pid) != 0 || pid == self) continue;
            char comm_path[64];
            snprintf(comm_path, sizeof(comm_path), "/proc/%d/comm", (int)pid);
            FILE *f = fopen(comm_path, "r");
            if (!f) continue;
            char comm[64];
            if (fgets(comm, sizeof(comm), f)) {
                size_t l = strlen(comm);
                while (l > 0 && (comm[l - 1] == '\n' || comm[l - 1] == '\r')) comm[--l] = '\0';
                if (strcmp(comm, names[i]) == 0) {
                    kill(pid, SIGKILL);
                }
            }
            fclose(f);
        }
        closedir(d);
    }
}

/* Closes every descriptor above stderr in a child about to exec. A program this updater starts must not inherit the package
 * or any other file the updater has open: a package deleted from /tmp stays in RAM for as long as one process holds it. */
static void close_inherited_fds(void) {
    for (int fd = 3; fd < 1024; fd++) close(fd);
}

static pid_t spawn_detached(char *const argv[], char *const env_pairs[], const char *log_path) {
    pid_t pid = fork();
    if (pid < 0) return -1;
    if (pid > 0) return pid;

    setsid();
    int null_fd = open("/dev/null", O_RDWR);
    if (null_fd >= 0) {
        dup2(null_fd, STDIN_FILENO);
        close(null_fd);
    }

    if (log_path && *log_path) {
        int lfd = open(log_path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
        if (lfd >= 0) {
            dup2(lfd, STDOUT_FILENO);
            dup2(lfd, STDERR_FILENO);
            if (lfd > STDERR_FILENO) close(lfd);
        }
    } else {
        int out_fd = open("/dev/null", O_WRONLY);
        if (out_fd >= 0) {
            dup2(out_fd, STDOUT_FILENO);
            dup2(out_fd, STDERR_FILENO);
            if (out_fd > STDERR_FILENO) close(out_fd);
        }
    }

    if (env_pairs) {
        for (int i = 0; env_pairs[i]; i++) {
            putenv(env_pairs[i]);
        }
    }
    close_inherited_fds();
    execv(argv[0], argv);
    _exit(127);
}

static int run_command_wait(char *const argv[]) {
    pid_t pid = fork();
    if (pid < 0) return -1;
    if (pid == 0) {
        close_inherited_fds();
        execv(argv[0], argv);
        _exit(127);
    }
    int status = 0;
    if (waitpid(pid, &status, 0) < 0) return -1;
    return (WIFEXITED(status) && WEXITSTATUS(status) == 0) ? 0 : -1;
}

static void stop_child_cleanly(pid_t *pid_ptr) {
    if (*pid_ptr <= 0) return;
    pid_t p = *pid_ptr;
    *pid_ptr = -1;
    kill(p, SIGTERM);
    for (int i = 0; i < 20; i++) {
        int st = 0;
        pid_t w = waitpid(p, &st, WNOHANG);
        if (w == p || (w < 0 && errno == ECHILD)) return;
        usleep(100000);
    }
    kill(p, SIGKILL);
    waitpid(p, NULL, 0);
}

/* ---- Mount & system service control ---- */

static int oem_is_ro(void) {
    FILE *f = fopen("/proc/mounts", "r");
    if (!f) return 0;
    char line[512];
    int is_ro = 0;
    while (fgets(line, sizeof(line), f)) {
        char *save = NULL;
        char *dev = strtok_r(line, " \t", &save);
        char *mnt = dev ? strtok_r(NULL, " \t", &save) : NULL;
        char *fs = mnt ? strtok_r(NULL, " \t", &save) : NULL;
        char *opts = fs ? strtok_r(NULL, " \t", &save) : NULL;
        if (mnt && opts && strcmp(mnt, "/oem") == 0) {
            if (strcmp(opts, "ro") == 0 || strncmp(opts, "ro,", 3) == 0 ||
                strstr(opts, ",ro,") != NULL ||
                (strlen(opts) >= 3 && strcmp(opts + strlen(opts) - 3, ",ro") == 0)) {
                is_ro = 1;
            }
            break;
        }
    }
    fclose(f);
    return is_ro;
}

static int remount_oem(int rw) {
    const char *mode_opt = rw ? "remount,rw" : "remount,ro";
    char *const argv[] = { "/bin/mount", "-o", (char *)mode_opt, "/oem", NULL };
    return run_command_wait(argv);
}

/* An update replaces files by renaming new ones over the old. A process that is already running keeps the old file: a shell
 * script holds it open as a descriptor, a program runs from it. The old file is then deleted but alive, and the kernel
 * refuses to remount /oem read-only while any deleted file is in use on it. The failsafes (Wi-Fi recovery, the thermal
 * watchdog, the button listener) are left running through an update on purpose, so afterwards this restarts the ones that
 * still run a replaced file, as one group each, and then /oem can go back to read-only. */
typedef struct {
    const char *name;
    const char *files[4];  /* a deleted copy of any of these in use marks the group stale */
    const char *stop[4];   /* base names of the processes to stop, in order (SIGTERM lets a supervisor stop its own child) */
    const char *start;     /* program or script started again, once, detached */
    const char *arg;       /* its one argument, or NULL */
    int nice_val;          /* 0: not started through nice (the program sets its own priority) */
} failsafe_group_t;

/* A new failsafe that an update can replace while it runs belongs in this table, with the command system_init.sh starts it by. */
static const failsafe_group_t FAILSAFE_GROUPS[] = {
    { "Wi-Fi failover", { "/oem/wifi_failover.sh", NULL }, { "wifi_failover.sh", NULL }, "/oem/wifi_failover.sh", NULL, -5 },
    { "thermal watchdog", { "/oem/mixpad_thermald", "/oem/thermal_supervisor.sh", NULL },
      { "thermal_supervisor.sh", "mixpad_thermald", NULL }, "/oem/thermal_supervisor.sh", NULL, -10 },
    { "button listener", { "/oem/btn_listener.sh", NULL }, { "btn_listener.sh", "evtest", NULL }, "/oem/btn_listener.sh", NULL, -10 },
    { "30-second hold failsafe", { "/oem/mixpad_btn_daemon", NULL }, { "mixpad_btn_daemon", NULL }, "/oem/mixpad_btn_daemon", "-d", 0 },
};
#define N_FAILSAFE_GROUPS (sizeof(FAILSAFE_GROUPS) / sizeof(FAILSAFE_GROUPS[0]))

/* Is `pid` using a deleted copy of `path`: as its executable, or as an open file? */
static int pid_uses_deleted(pid_t pid, const char *path) {
    char want[320], link_path[384], target[320];
    snprintf(want, sizeof(want), "%s (deleted)", path);

    snprintf(link_path, sizeof(link_path), "/proc/%d/exe", (int)pid);
    ssize_t len = readlink(link_path, target, sizeof(target) - 1);
    if (len > 0) {
        target[len] = '\0';
        if (strcmp(target, want) == 0) return 1;
    }

    char fd_dir[64];
    snprintf(fd_dir, sizeof(fd_dir), "/proc/%d/fd", (int)pid);
    DIR *fds = opendir(fd_dir);
    if (!fds) return 0;
    struct dirent *fe;
    int found = 0;
    while (!found && (fe = readdir(fds)) != NULL) {
        if (fe->d_name[0] == '.') continue;
        snprintf(link_path, sizeof(link_path), "%s/%s", fd_dir, fe->d_name);
        len = readlink(link_path, target, sizeof(target) - 1);
        if (len <= 0) continue;
        target[len] = '\0';
        found = strcmp(target, want) == 0;
    }
    closedir(fds);
    return found;
}

/* Does any process other than this one use a deleted copy of one of the group's files? */
static int group_is_stale(const failsafe_group_t *g) {
    DIR *d = opendir("/proc");
    if (!d) return 0;
    pid_t self = getpid();
    struct dirent *ent;
    int stale = 0;
    while (!stale && (ent = readdir(d)) != NULL) {
        pid_t pid = 0;
        if (parse_positive_pid(ent->d_name, &pid) != 0 || pid == self) continue;
        for (int i = 0; g->files[i] && !stale; i++) stale = pid_uses_deleted(pid, g->files[i]);
    }
    closedir(d);
    return stale;
}

/* The PIDs of the processes with an argument whose base name is `name` (a program is its own argv[0], a shell script is
 * the shell's argv[1]). Returns how many were stored, at most `max`. */
static int pids_named(const char *name, pid_t *pids, int max) {
    DIR *d = opendir("/proc");
    if (!d) return 0;
    pid_t self = getpid();
    struct dirent *ent;
    int n = 0;
    while (n < max && (ent = readdir(d)) != NULL) {
        pid_t pid = 0;
        if (parse_positive_pid(ent->d_name, &pid) != 0 || pid == self) continue;
        char path[64], buf[512];
        snprintf(path, sizeof(path), "/proc/%d/cmdline", (int)pid);
        int fd = open(path, O_RDONLY | O_CLOEXEC);
        if (fd < 0) continue;
        ssize_t nr = read(fd, buf, sizeof(buf) - 1);
        close(fd);
        if (nr <= 0) continue;
        buf[nr] = '\0';
        for (ssize_t off = 0; off < nr; off += (ssize_t)strlen(buf + off) + 1) {
            const char *arg = buf + off;
            const char *slash = strrchr(arg, '/');
            if (strcmp(slash ? slash + 1 : arg, name) == 0) {
                pids[n++] = pid;
                break;
            }
        }
    }
    closedir(d);
    return n;
}

static void stop_named(const char *name) {
    pid_t pids[32];
    int n = pids_named(name, pids, 32);
    for (int i = 0; i < n; i++) kill(pids[i], SIGTERM);
    for (int wait = 0; wait < 20 && pids_named(name, pids, 32) > 0; wait++) usleep(100000);
    n = pids_named(name, pids, 32);
    for (int i = 0; i < n; i++) kill(pids[i], SIGKILL);
}

static void start_script_niced(const char *script, const char *arg, int nice_val) {
    char nice_arg[16];
    snprintf(nice_arg, sizeof(nice_arg), "%d", nice_val);
    if (nice_val != 0 && file_exists_exec("/usr/bin/nice")) {
        char *const argv[] = { "/usr/bin/nice", "-n", nice_arg, (char *)script, (char *)arg, NULL };
        spawn_detached(argv, NULL, "/dev/null");
    } else {
        char *const argv[] = { (char *)script, (char *)arg, NULL };
        spawn_detached(argv, NULL, "/dev/null");
    }
}

static int count_stale_failsafe_groups(void) {
    int n = 0;
    for (size_t i = 0; i < N_FAILSAFE_GROUPS; i++) n += group_is_stale(&FAILSAFE_GROUPS[i]);
    return n;
}

static void restart_stale_failsafe_groups(void) {
    for (size_t i = 0; i < N_FAILSAFE_GROUPS; i++) {
        const failsafe_group_t *g = &FAILSAFE_GROUPS[i];
        if (!group_is_stale(g) || !file_exists_exec(g->start)) continue;
        syslog(LOG_INFO, "restarting the %s: it is still running a file this update replaced", g->name);
        for (int k = 0; g->stop[k]; k++) stop_named(g->stop[k]);
        start_script_niced(g->start, g->arg, g->nice_val);
    }
}

/* /oem is read-only in normal operation. After an update that managed the services, put it back whatever happened to the
 * remounts before: restart whatever runs a replaced file, then try again for a few seconds. */
static void restore_oem_ro(updater_ctx_t *ctx) {
    if (!ctx->manage_services || oem_is_ro()) return;
    if (count_stale_failsafe_groups() > 0) {
        restart_stale_failsafe_groups();
        usleep(500000);
    }
    for (int attempt = 0; attempt < 15; attempt++) {
        if (remount_oem(0) == 0) {
            syslog(LOG_INFO, "/oem is read-only again");
            return;
        }
        usleep(300000);
    }
    syslog(LOG_WARNING, "/oem is still read-write after the update (something holds a deleted file on it); it returns to read-only at the next boot");
}

static void resolve_recovery_dir(updater_ctx_t *ctx) {
    if (ctx->recovery_handoff) {
        char candidate[512];
        join_path(ctx->root_dir, "/orb_data/recovery.next", candidate, sizeof(candidate));
        char lcd_bin[560];
        snprintf(lcd_bin, sizeof(lcd_bin), "%s/mixpad_recovery_lcd", candidate);
        if (file_exists_exec(lcd_bin)) {
            snprintf(ctx->recovery_dir, sizeof(ctx->recovery_dir), "%s", candidate);
            return;
        }
    }

    char self_exe[512];
    ssize_t n = readlink("/proc/self/exe", self_exe, sizeof(self_exe) - 1);
    if (n > 0) {
        self_exe[n] = '\0';
        char copy[512];
        snprintf(copy, sizeof(copy), "%s", self_exe);
        const char *dir = dirname(copy);
        char lcd_bin[560];
        snprintf(lcd_bin, sizeof(lcd_bin), "%s/mixpad_recovery_lcd", dir);
        if (file_exists_exec(lcd_bin)) {
            snprintf(ctx->recovery_dir, sizeof(ctx->recovery_dir), "%s", dir);
            return;
        }
    }

    join_path(ctx->root_dir, "/orb_data/recovery", ctx->recovery_dir, sizeof(ctx->recovery_dir));
}

static void launch_recovery_lcd(updater_ctx_t *ctx, const char *state, int progress,
                                const char *msg, const char *ip) {
    if (ctx->lcd_pid > 0 || find_pid_by_name("mixpad_recovery_lcd") > 0) {
        if (ip && *ip) lcd_send_line("IP %s", ip);
        if (strcmp(state, "FAILED") == 0) {
            lcd_send_line("ERROR %s", msg ? msg : "Update failed");
        } else if (strcmp(state, "UPDATING") == 0) {
            lcd_send_line("PROGRESS %d %s", progress, msg ? msg : "");
        } else {
            lcd_send_line("STATE %s %s", state, msg ? msg : "");
        }
        return;
    }

    char lcd_bin[560];
    snprintf(lcd_bin, sizeof(lcd_bin), "%s/mixpad_recovery_lcd", ctx->recovery_dir);
    if (!file_exists_exec(lcd_bin)) return;

    char prog_str[16];
    snprintf(prog_str, sizeof(prog_str), "%d", progress);

    char *argv[12];
    int argc = 0;
    argv[argc++] = lcd_bin;
    argv[argc++] = "--no-stdin";
    argv[argc++] = "--state";
    argv[argc++] = (char *)state;
    argv[argc++] = "--progress";
    argv[argc++] = prog_str;
    if (msg && *msg) {
        argv[argc++] = "--msg";
        argv[argc++] = (char *)msg;
    }
    if (ip && *ip) {
        argv[argc++] = "--ip";
        argv[argc++] = (char *)ip;
    }
    argv[argc] = NULL;

    ctx->lcd_pid = spawn_detached(argv, NULL, "/tmp/mixpad_recovery_lcd.log");
}

static void launch_recovery_web(updater_ctx_t *ctx, int recovery_mode) {
    if (ctx->web_pid > 0 || find_pid_by_name("mixpad_recovery_web") > 0) {
        return;
    }
    char web_bin[560];
    snprintf(web_bin, sizeof(web_bin), "%s/mixpad_recovery_web", ctx->recovery_dir);
    if (!file_exists_exec(web_bin)) return;

    char *argv[8];
    int argc = 0;
    argv[argc++] = web_bin;
    argv[argc++] = recovery_mode ? "--recovery" : "--updating";
    argv[argc++] = "--status-file";
    argv[argc++] = (char *)ctx->status_path;
    argv[argc] = NULL;

    ctx->web_pid = spawn_detached(argv, NULL, "/tmp/mixpad_recovery_web.log");
}

static void spawn_go_daemon(const char *path, int nice_val, const char *memlimit, const char *log_path) {
    if (!file_exists_exec(path)) return;
    char nice_str[16];
    snprintf(nice_str, sizeof(nice_str), "%d", nice_val);
    char env_mem[64];
    snprintf(env_mem, sizeof(env_mem), "GOMEMLIMIT=%s", memlimit);
    static char env_gc[] = "GOGC=50";
    char *env_pairs[] = { env_mem, env_gc, NULL };

    if (file_exists_exec("/usr/bin/nice")) {
        char *argv[] = { "/usr/bin/nice", "-n", nice_str, (char *)path, NULL };
        spawn_detached(argv, env_pairs, log_path);
    } else {
        char *argv[] = { (char *)path, NULL };
        spawn_detached(argv, env_pairs, log_path);
    }
}

static void enter_recovery_fallback(updater_ctx_t *ctx, const char *err_msg) {
    syslog(LOG_ERR, "update failed, entering recovery fallback: %s", err_msg);
    write_status_json(ctx->status_path, "failed", 0, "Recovery mode active", err_msg, ctx->version);

    if (ctx->manage_services) {
        char err_log[512];
        join_path(ctx->root_dir, ERROR_LOG_REL_PATH, err_log, sizeof(err_log));
        char buf[512];
        snprintf(buf, sizeof(buf), "timestamp=%ld\nversion=%s\nerror=%s\n",
                 (long)time(NULL), ctx->version[0] ? ctx->version : "unknown", err_msg);
        write_atomic_text(err_log, buf, 0644);

        const char *ui_procs[] = { "mixpad_gui", "mixpad_webd" };
        kill_proc_names(ui_procs, 2, 1500);
        usleep(200000);

        char ip[64];
        find_primary_ip(ip, sizeof(ip));
        launch_recovery_lcd(ctx, "FAILED", 0, err_msg, ip);
        launch_recovery_web(ctx, 1);
    }
    unlink(UPDATE_ACTIVE_PID_FILE);
}

/* ---- Interrupted-update leftovers & stale-file cleanup ---- */

typedef struct {
    FILE *out;
    int count;
} leftover_ctx_t;

static void note_leftover(leftover_ctx_t *lc, const char *fmt, ...) {
    char line[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line, sizeof(line), fmt, ap);
    va_end(ap);
    lc->count++;
    if (lc->out) fprintf(lc->out, "leftover: %s\n", line);
    syslog(LOG_WARNING, "leftover from interrupted update: %s", line);
}

static void report_stage_temp(const char *path, void *raw) {
    note_leftover((leftover_ctx_t *)raw, "staged temp file %s", path);
}

/* Detect artefacts of a previous update that did not finish. When `clean` is set, safe artefacts
 * (staged temp files, recovery.next, a dead updater's pid file) are removed. The marker is never
 * removed here: it means system state is uncertain and is cleared only by a verified update.
 * `m` supplies the file list for temp-file scanning (new package, or installed state for the CLI).
 * Returns the number of leftovers found; *marker_present is set if the marker exists. */
static int detect_leftovers(const char *root_dir, int in_handoff, const pkg_manifest_t *m,
                            int clean, FILE *out, int *marker_present) {
    leftover_ctx_t lc = { out, 0 };
    char path[512];

    join_path(root_dir, MARKER_REL_PATH, path, sizeof(path));
    FILE *mf = fopen(path, "r");
    if (marker_present) *marker_present = mf != NULL;
    if (mf) {
        char body[160] = "";
        size_t n = fread(body, 1, sizeof(body) - 1, mf);
        body[n] = '\0';
        for (char *p = body; *p; p++) if (*p == '\n') *p = ' ';
        fclose(mf);
        note_leftover(&lc, "update marker %s present (%s)", path, body);
    }

    if (!in_handoff) { /* during a recovery handoff recovery.next is intentionally present */
        join_path(root_dir, "/orb_data/recovery.next", path, sizeof(path));
        if (pkg_path_kind(path) != PKG_PATH_MISSING) {
            note_leftover(&lc, "staged recovery slot %s", path);
            if (clean) rm_rf(path);
        }
    }

    if (strcmp(root_dir, "/") == 0) {
        FILE *pf = fopen(UPDATE_ACTIVE_PID_FILE, "r");
        if (pf) {
            char pid_buf[32] = "";
            pid_t pid = 0;
            int ok = fgets(pid_buf, sizeof(pid_buf), pf) != NULL;
            fclose(pf);
            if (ok) {
                size_t l = strlen(pid_buf);
                while (l > 0 && (pid_buf[l - 1] == '\n' || pid_buf[l - 1] == '\r')) pid_buf[--l] = '\0';
                ok = parse_positive_pid(pid_buf, &pid) == 0;
            }
            if (!ok || (kill(pid, 0) != 0 && errno == ESRCH)) {
                note_leftover(&lc, "stale %s (updater pid %d is gone)", UPDATE_ACTIVE_PID_FILE, (int)pid);
                if (clean) unlink(UPDATE_ACTIVE_PID_FILE);
            }
        }
    }

    pkg_scan_stage_temps(root_dir, m, clean, report_stage_temp, &lc);
    return lc.count;
}

/* After a `complete` package passed the health gate, delete files from older releases that are no
 * longer shipped. Best-effort: never fails the update, and is retried by the next full update. */
static void run_stale_gc(updater_ctx_t *ctx, const pkg_manifest_t *manifest) {
    if (!manifest->complete) return;

    int remounted = 0;
    if (ctx->manage_services && oem_is_ro()) {
        for (int attempt = 0; attempt < 5 && !remounted; attempt++) {
            if (remount_oem(1) == 0) remounted = 1;
            else usleep(200000);
        }
        if (!remounted) {
            syslog(LOG_WARNING, "stale-file cleanup skipped: could not remount /oem read-write");
            return;
        }
    }

    char err[256] = "";
    size_t removed = 0;
    int rc = pkg_gc_stale_files(ctx->root_dir, manifest, &removed, err, sizeof(err));
    sync();
    if (removed > 0) {
        syslog(LOG_INFO, "removed %zu stale file(s) no longer part of the release", removed);
    }
    if (rc != 0) {
        syslog(LOG_WARNING, "stale-file cleanup: %s", err);
    }

    if (remounted) {
        for (int attempt = 0; attempt < 5; attempt++) {
            if (remount_oem(0) == 0) break;
            usleep(200000);
        }
    }
}

/* ---- Pass 2 hooks: progress reporting + minimal dimmerd replacement window ---- */

static int on_pass1_progress(size_t index, size_t total, const pkg_file_entry_t *entry, void *raw_ctx) {
    updater_ctx_t *ctx = (updater_ctx_t *)raw_ctx;
    int pct = total > 0 ? (int)(((index + 1) * 100) / total) : 100;
    char step[320];
    snprintf(step, sizeof(step), "Verifying %s", entry->component[0] ? entry->component : entry->path);
    write_status_json(ctx->status_path, "verifying", pct, step, NULL, ctx->version);
    lcd_send_line("STATE VERIFYING %s", step);
    return 0;
}

static int on_pass2_pre_file(size_t index, size_t total, const pkg_file_entry_t *entry, void *raw_ctx) {
    updater_ctx_t *ctx = (updater_ctx_t *)raw_ctx;
    int pct = total > 0 ? (int)((index * 100) / total) : 0;
    char step[320];
    snprintf(step, sizeof(step), "Installing %s", entry->component[0] ? entry->component : entry->path);
    write_status_json(ctx->status_path, "installing", pct, step, NULL, ctx->version);
    lcd_send_line("PROGRESS %d %s", pct, step);

    /* Stop mixpad_dimmerd only right before its binary is overwritten (GPIO 104 stays high). */
    if (ctx->manage_services && strcmp(entry->path, "/oem/mixpad_dimmerd") == 0) {
        const char *dimmer_proc[] = { "mixpad_dimmerd" };
        kill_proc_names(dimmer_proc, 1, 1500);
        ctx->dimmerd_stopped_for_replace = 1;
    }
    return 0;
}

static int on_pass2_post_file(size_t index, size_t total, const pkg_file_entry_t *entry, void *raw_ctx) {
    updater_ctx_t *ctx = (updater_ctx_t *)raw_ctx;
    int pct = total > 0 ? (int)(((index + 1) * 100) / total) : 100;
    char step[320];
    snprintf(step, sizeof(step), "Installed %s", entry->component[0] ? entry->component : entry->path);
    write_status_json(ctx->status_path, "installing", pct, step, NULL, ctx->version);
    lcd_send_line("PROGRESS %d %s", pct, step);

    if (ctx->manage_services && ctx->dimmerd_stopped_for_replace &&
        strcmp(entry->path, "/oem/mixpad_dimmerd") == 0) {
        spawn_go_daemon("/oem/mixpad_dimmerd", -10, "24MiB", "/dev/null");
        ctx->dimmerd_stopped_for_replace = 0;
    }
    return 0;
}

/* ---- Two-slot recovery promotion ---- */

static int promote_recovery_slots(const char *root_dir, char *err, size_t err_sz) {
    char next_dir[512], cur_dir[512], prev_dir[512];
    join_path(root_dir, "/orb_data/recovery.next", next_dir, sizeof(next_dir));
    join_path(root_dir, "/orb_data/recovery", cur_dir, sizeof(cur_dir));
    join_path(root_dir, "/orb_data/recovery.prev", prev_dir, sizeof(prev_dir));

    int next_dfd = open(next_dir, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC);
    if (next_dfd < 0) {
        return 0; /* Nothing staged */
    }
    close(next_dfd);

    if (rm_rf(prev_dir) != 0) {
        snprintf(err, err_sz, "remove old recovery.prev: %s", strerror(errno));
        return -1;
    }

    int had_cur = 0;
    if (rename(cur_dir, prev_dir) == 0) {
        had_cur = 1;
    } else if (errno != ENOENT) {
        snprintf(err, err_sz, "rotate recovery -> recovery.prev: %s", strerror(errno));
        return -1;
    }

    if (rename(next_dir, cur_dir) != 0) {
        if (had_cur) rename(prev_dir, cur_dir);
        snprintf(err, err_sz, "promote recovery.next -> recovery: %s", strerror(errno));
        return -1;
    }

    char orb_dir[512];
    join_path(root_dir, "/orb_data", orb_dir, sizeof(orb_dir));
    int dfd = open(orb_dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (dfd >= 0) {
        fsync(dfd);
        close(dfd);
    }
    return 0;
}

/* ---- Startup health gate ---- */

static int probe_http_health(uint16_t port) {
    int fd = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return -1;

    struct timeval tv = { .tv_sec = 1, .tv_usec = 0 };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return -1;
    }

    const char *req = "GET /healthz HTTP/1.0\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n";
    size_t req_len = strlen(req);
    if (write(fd, req, req_len) != (ssize_t)req_len) {
        close(fd);
        return -1;
    }

    char resp[256];
    ssize_t n = read(fd, resp, sizeof(resp) - 1);
    close(fd);
    if (n <= 0) return -1;
    resp[n] = '\0';

    if (strstr(resp, " 200 ") != NULL) {
        return 0;
    }
    return -1;
}

static int run_health_gate(char *err, size_t err_sz) {
    int require_gui = file_exists_exec("/userdata/flutter_gui/mixpad_gui");

    int web_ready = 0;
    int gui_ready = !require_gui;

    /* Wait up to 15s for webd HTTP 200 + mixpad_gui process presence */
    for (int i = 0; i < 30; i++) {
        if (!web_ready && probe_http_health(8080) == 0) {
            web_ready = 1;
        }
        if (!gui_ready && find_pid_by_name("mixpad_gui") > 0) {
            gui_ready = 1;
        }
        if (web_ready && gui_ready) break;
        usleep(500000);
    }

    if (!web_ready) {
        snprintf(err, err_sz, "mixpad_webd failed health check on :8080/healthz");
        return -1;
    }
    if (!gui_ready) {
        snprintf(err, err_sz, "mixpad_gui did not start");
        return -1;
    }

    /* 5-second stability window to catch immediate crash loops */
    for (int i = 0; i < 10; i++) {
        usleep(500000);
        if (probe_http_health(8080) != 0) {
            snprintf(err, err_sz, "mixpad_webd stopped answering /healthz during stability check");
            return -1;
        }
        if (require_gui && find_pid_by_name("mixpad_gui") <= 0) {
            snprintf(err, err_sz, "mixpad_gui exited unexpectedly during stability check");
            return -1;
        }
    }
    return 0;
}

/* ---- Main update orchestration ---- */

static int cmd_verify_package(const char *package_path) {
    pkg_manifest_t m;
    char err[256];
    if (pkg_inspect_archive(package_path, &m, NULL, NULL, err, sizeof(err)) != 0) {
        fprintf(stderr, "Package verification failed: %s\n", err);
        return 1;
    }
    printf("Verified v%d %s package '%s' (recovery=%zu, files=%zu)\n",
           m.format_version, m.type, m.version, m.recovery_count, m.file_count);
    pkg_manifest_free(&m);
    return 0;
}

static int cmd_install_url(const char *url, const char *expected_sha256, const char *root_dir,
                           const char *status_path, int manage_services) {
    if (strncmp(url, "http://", 7) != 0 && strncmp(url, "https://", 8) != 0) {
        fprintf(stderr, "Unsupported URL scheme (want http:// or https://): %s\n", url);
        return 1;
    }
    const char *curl_bin = file_exists_exec("/rom/usr/bin/curl") ? "/rom/usr/bin/curl" : "/usr/bin/curl";
    const char *dl_path = "/tmp/update.tar.gz";
    write_status_json(status_path, "downloading", 0, "Downloading update package", NULL, "");

    char *const argv[] = {
        (char *)curl_bin, "--fail", "--location", "--silent", "--show-error",
        "--output", (char *)dl_path, (char *)url, NULL
    };
    if (run_command_wait(argv) != 0) {
        fprintf(stderr, "Download failed from %s\n", url);
        write_status_json(status_path, "failed", 0, "Download failed", "curl download failed", "");
        return 1;
    }

    if (expected_sha256 && *expected_sha256) {
        char actual[SHA256_HEX_SIZE];
        if (sha256_file(dl_path, actual, NULL) != 0 || strcmp(actual, expected_sha256) != 0) {
            fprintf(stderr, "Downloaded archive SHA-256 mismatch\n");
            unlink(dl_path);
            write_status_json(status_path, "failed", 0, "Checksum mismatch", "Downloaded archive SHA-256 mismatch", "");
            return 1;
        }
    }

    char self_exe[512];
    ssize_t n = readlink("/proc/self/exe", self_exe, sizeof(self_exe) - 1);
    if (n <= 0) return 1;
    self_exe[n] = '\0';

    char *apply_argv[10];
    int argc = 0;
    apply_argv[argc++] = self_exe;
    apply_argv[argc++] = "apply";
    apply_argv[argc++] = "--package";
    apply_argv[argc++] = (char *)dl_path;
    apply_argv[argc++] = "--root";
    apply_argv[argc++] = (char *)root_dir;
    apply_argv[argc++] = "--status-file";
    apply_argv[argc++] = (char *)status_path;
    if (!manage_services) apply_argv[argc++] = "--no-services";
    apply_argv[argc] = NULL;
    execv(self_exe, apply_argv);
    return 1;
}

static int cmd_apply(updater_ctx_t *ctx) {
    openlog("mixpad_updater", LOG_PID | LOG_NDELAY, LOG_DAEMON);
    resolve_recovery_dir(ctx);

    if (!ctx->recovery_handoff && find_pid_by_name("mixpad_updater") > 0) {
        fprintf(stderr, "Another mixpad_updater is already running; refusing to start a second update\n");
        syslog(LOG_ERR, "refusing to start: another mixpad_updater is running");
        return 1;
    }

    char err[256];
    pkg_manifest_t manifest;
    pkg_manifest_init(&manifest);

    /* Pass 1: validate entire archive before stopping anything */
    write_status_json(ctx->status_path, "verifying", 0, "Validating package integrity", NULL, "");
    if (pkg_inspect_archive(ctx->package_path, &manifest, on_pass1_progress, ctx, err, sizeof(err)) != 0) {
        syslog(LOG_ERR, "Pass 1 verification failed: %s", err);
        fprintf(stderr, "Verification failed: %s\n", err);
        write_status_json(ctx->status_path, "failed", 0, "Validation failed", err, "");
        return 1;
    }
    snprintf(ctx->version, sizeof(ctx->version), "%s", manifest.version);
    syslog(LOG_INFO, "Validated %s update '%s' (recovery=%zu, files=%zu)",
           manifest.type, manifest.version, manifest.recovery_count, manifest.file_count);

    {
        int marker = 0;
        int found = detect_leftovers(ctx->root_dir, ctx->recovery_handoff, &manifest, 1, stderr, &marker);
        if (marker) {
            syslog(LOG_WARNING, "previous update was interrupted; re-applying package '%s' to restore a consistent state",
                   manifest.version);
        } else if (found > 0) {
            syslog(LOG_INFO, "cleaned %d leftover artefact(s) from an earlier attempt", found);
        }
    }

    /* Recovery two-slot self-update before tearing down main userland */
    if (manifest.recovery_count > 0 && !ctx->recovery_handoff) {
        char next_dir[512];
        join_path(ctx->root_dir, "/orb_data/recovery.next", next_dir, sizeof(next_dir));
        rm_rf(next_dir);

        if (pkg_extract_archive(ctx->package_path, ctx->root_dir, &manifest,
                                PKG_EXTRACT_RECOVERY, NULL, NULL, NULL, err, sizeof(err)) != 0) {
            syslog(LOG_ERR, "Stage recovery.next failed: %s", err);
            fprintf(stderr, "Stage recovery.next failed: %s\n", err);
            write_status_json(ctx->status_path, "failed", 0, "Recovery staging failed", err, ctx->version);
            pkg_manifest_free(&manifest);
            return 1;
        }

        char next_updater[560];
        snprintf(next_updater, sizeof(next_updater), "%s/mixpad_updater", next_dir);
        if (file_exists_exec(next_updater)) {
            char pid_str[32];
            snprintf(pid_str, sizeof(pid_str), "%d\n", (int)getpid());
            if (ctx->manage_services) {
                write_atomic_text(UPDATE_ACTIVE_PID_FILE, pid_str, 0644);
            }
            char *handoff_argv[12];
            int h = 0;
            handoff_argv[h++] = next_updater;
            handoff_argv[h++] = "apply";
            handoff_argv[h++] = "--package";
            handoff_argv[h++] = (char *)ctx->package_path;
            handoff_argv[h++] = "--root";
            handoff_argv[h++] = (char *)ctx->root_dir;
            handoff_argv[h++] = "--status-file";
            handoff_argv[h++] = (char *)ctx->status_path;
            handoff_argv[h++] = "--recovery-handoff";
            if (!ctx->manage_services) handoff_argv[h++] = "--no-services";
            handoff_argv[h] = NULL;

            syslog(LOG_INFO, "Handing off update execution to %s", next_updater);
            pkg_manifest_free(&manifest);
            execv(next_updater, handoff_argv);
            /* If execv fails, clear marker and abort cleanly before touching userland */
            unlink(UPDATE_ACTIVE_PID_FILE);
            fprintf(stderr, "Failed to exec %s: %s\n", next_updater, strerror(errno));
            return 1;
        }
    }

    int is_full = (strcmp(manifest.type, "full") == 0);
    char ip[64];
    find_primary_ip(ip, sizeof(ip));

    /* Take over LCD & recovery HTTP UI while keeping hardware failsafes untouched */
    if (ctx->manage_services) {
        char pid_str[32];
        snprintf(pid_str, sizeof(pid_str), "%d\n", (int)getpid());
        write_atomic_text(UPDATE_ACTIVE_PID_FILE, pid_str, 0644);

        write_status_json(ctx->status_path, "preparing", 0, "Stopping userland services", NULL, ctx->version);

        if (is_full) {
            const char *stop_full[] = {
                "mixpad_gui", "mixpad_webd", "mixpad_uid", "mixpad_energyd",
                "mixpad_buttond", "mixpad_dimmer_coordinator", "mixpad_configd",
                "mixpad_thermald"
            };
            kill_proc_names(stop_full, sizeof(stop_full) / sizeof(stop_full[0]), 2500);
        } else {
            const char *stop_ui[] = { "mixpad_gui", "mixpad_webd" };
            kill_proc_names(stop_ui, 2, 2500);
        }

        usleep(200000);
        launch_recovery_lcd(ctx, "UPDATING", 0, "Preparing update...", ip);
        launch_recovery_web(ctx, 0);

        /* Once mixpad_recovery_web is alive (or handoff finished), drop PID guard so wifi_failover relies on process presence. */
        usleep(200000);
        unlink(UPDATE_ACTIVE_PID_FILE);

        /* Write fsync'd crash/power-loss marker before modifying flash partitions */
        char marker_path[512];
        join_path(ctx->root_dir, MARKER_REL_PATH, marker_path, sizeof(marker_path));
        char marker_body[256];
        snprintf(marker_body, sizeof(marker_body), "version=%s\ntype=%s\nstarted=%ld\n",
                 manifest.version, manifest.type, (long)time(NULL));
        if (write_atomic_text(marker_path, marker_body, 0644) != 0) {
            snprintf(err, sizeof(err), "create .update_in_progress: %s", strerror(errno));
            enter_recovery_fallback(ctx, err);
            pkg_manifest_free(&manifest);
            return 1;
        }

        if (oem_is_ro()) {
            if (remount_oem(1) != 0) {
                snprintf(err, sizeof(err), "failed to remount /oem read-write");
                enter_recovery_fallback(ctx, err);
                pkg_manifest_free(&manifest);
                return 1;
            }
            ctx->oem_was_ro = 1;
        }
    }

    /* Pass 2: stream payloads directly into destination paths */
    if (pkg_extract_archive(ctx->package_path, ctx->root_dir, &manifest, PKG_EXTRACT_FILES,
                            on_pass2_pre_file, on_pass2_post_file, ctx, err, sizeof(err)) != 0) {
        if (ctx->oem_was_ro) remount_oem(0);
        enter_recovery_fallback(ctx, err);
        pkg_manifest_free(&manifest);
        return 1;
    }

    if (pkg_update_installed_state(ctx->root_dir, &manifest, err, sizeof(err)) != 0) {
        if (ctx->oem_was_ro) remount_oem(0);
        enter_recovery_fallback(ctx, err);
        pkg_manifest_free(&manifest);
        return 1;
    }

    if (promote_recovery_slots(ctx->root_dir, err, sizeof(err)) != 0) {
        if (ctx->oem_was_ro) remount_oem(0);
        enter_recovery_fallback(ctx, err);
        pkg_manifest_free(&manifest);
        return 1;
    }
    /* Recovery slot is now canonical at <root>/orb_data/recovery */
    join_path(ctx->root_dir, "/orb_data/recovery", ctx->recovery_dir, sizeof(ctx->recovery_dir));

    sync();

    if (ctx->manage_services && ctx->oem_was_ro && count_stale_failsafe_groups() > 0) {
        syslog(LOG_INFO, "/oem stays writable for now: a running script holds a replaced file (restored at the end of the update)");
    } else if (ctx->manage_services && ctx->oem_was_ro) {
        int ro_ok = 0;
        for (int attempt = 0; attempt < 5; attempt++) {
            if (remount_oem(0) == 0) {
                ro_ok = 1;
                break;
            }
            usleep(200000);
        }
        if (!ro_ok) {
            syslog(LOG_WARNING, "could not immediately restore /oem to read-only (continuing)");
        }
    }

    if (!ctx->manage_services) {
        run_stale_gc(ctx, &manifest);
        write_status_json(ctx->status_path, "complete", 100, "Update applied", NULL, ctx->version);
        pkg_manifest_free(&manifest);
        return 0;
    }

    /* Release recovery LCD/Web ports and start normal stack */
    write_status_json(ctx->status_path, "restarting", 100, "Restarting services", NULL, ctx->version);
    lcd_send_line("STATE RESTARTING Starting services...");
    usleep(300000);

    stop_child_cleanly(&ctx->lcd_pid);
    if (ctx->lcd_pid <= 0 && find_pid_by_name("mixpad_recovery_lcd") > 0) {
        const char *p[] = { "mixpad_recovery_lcd" };
        kill_proc_names(p, 1, 1500);
    }

    char restart_pid_str[32];
    snprintf(restart_pid_str, sizeof(restart_pid_str), "%d\n", (int)getpid());
    write_atomic_text(UPDATE_ACTIVE_PID_FILE, restart_pid_str, 0644);
    stop_child_cleanly(&ctx->web_pid);
    if (ctx->web_pid <= 0 && find_pid_by_name("mixpad_recovery_web") > 0) {
        const char *p[] = { "mixpad_recovery_web" };
        kill_proc_names(p, 1, 1500);
    }
    unlink(UPDATE_ACTIVE_PID_FILE);

    if (is_full) {
        spawn_go_daemon("/oem/mixpad_configd", -5, "16MiB", "/dev/null");
        usleep(400000);
        if (find_pid_by_name("mixpad_dimmerd") <= 0) {
            spawn_go_daemon("/oem/mixpad_dimmerd", -10, "24MiB", "/dev/null");
        }
        pid_t sup[2];
        if (file_exists_exec("/oem/thermal_supervisor.sh") && pids_named("thermal_supervisor.sh", sup, 2) == 0) {
            start_script_niced("/oem/thermal_supervisor.sh", NULL, -10);
        }
    }
    if (file_exists_exec("/oem/user_services.sh")) {
        char *const argv[] = { "/oem/user_services.sh", "start", NULL };
        run_command_wait(argv);
    } else {
        spawn_go_daemon("/oem/mixpad_webd", 0, "16MiB", "/dev/null");
    }

    /* Startup health gate */
    if (run_health_gate(err, sizeof(err)) != 0) {
        enter_recovery_fallback(ctx, err);
        pkg_manifest_free(&manifest);
        return 1;
    }

    char marker_path[512];
    join_path(ctx->root_dir, MARKER_REL_PATH, marker_path, sizeof(marker_path));
    unlink(marker_path);

    if (strcmp(ctx->package_path, "/tmp/update.tar.gz") == 0) {
        unlink(ctx->package_path);
    }

    /* System is proven healthy and the marker is gone: only now drop files this release no longer
     * ships. Anything failing here leaves extra files behind, never a missing one. */
    run_stale_gc(ctx, &manifest);
    restore_oem_ro(ctx);

    write_status_json(ctx->status_path, "complete", 100, "Update complete", NULL, ctx->version);
    syslog(LOG_INFO, "Update %s (%s) completed and passed health gate", manifest.version, manifest.type);
    pkg_manifest_free(&manifest);
    return 0;
}

static void print_usage(const char *prog) {
    fprintf(stderr,
            "Usage:\n"
            "  %s --version\n"
            "  %s verify-package --package PATH\n"
            "  %s verify-installed [--components a,b] [--root DIR]\n"
            "  %s version --component NAME [--root DIR]\n"
            "  %s check-leftovers [--root DIR] [--clean]\n"
            "  %s apply --package PATH [--root DIR] [--status-file PATH] [--no-services] [--recovery-handoff]\n"
            "  %s install --url URL [--sha256 HEX] [--root DIR] [--status-file PATH] [--no-services]\n",
            prog, prog, prog, prog, prog, prog, prog);
}

int main(int argc, char **argv) {
    if (argc < 2) {
        print_usage(argv[0]);
        return 2;
    }
    if (strcmp(argv[1], "--version") == 0) {
        printf("mixpad_updater %s\n", MIXPAD_VERSION);
        return 0;
    }
    if (strcmp(argv[1], "--help") == 0 || strcmp(argv[1], "-h") == 0) {
        print_usage(argv[0]);
        return 0;
    }

    signal(SIGPIPE, SIG_IGN);

    if (strcmp(argv[1], "verify-package") == 0) {
        const char *pkg_path = NULL;
        for (int i = 2; i < argc; i++) {
            if (strcmp(argv[i], "--package") == 0 && i + 1 < argc) pkg_path = argv[++i];
            else {
                fprintf(stderr, "Unknown option: %s\n", argv[i]);
                return 2;
            }
        }
        if (!pkg_path) {
            fprintf(stderr, "Missing --package\n");
            return 2;
        }
        return cmd_verify_package(pkg_path);
    }

    if (strcmp(argv[1], "check-leftovers") == 0) {
        const char *root_dir = "/";
        int clean = 0;
        for (int i = 2; i < argc; i++) {
            if (strcmp(argv[i], "--root") == 0 && i + 1 < argc) root_dir = argv[++i];
            else if (strcmp(argv[i], "--clean") == 0) clean = 1;
            else {
                fprintf(stderr, "Unknown option: %s\n", argv[i]);
                return 2;
            }
        }
        openlog("mixpad_updater", LOG_PID | LOG_NDELAY, LOG_DAEMON);
        pkg_manifest_t installed;
        pkg_manifest_init(&installed);
        char err[128];
        int have_state = pkg_load_installed_state(root_dir, &installed, err, sizeof(err)) == 0;
        int marker = 0;
        int found = detect_leftovers(root_dir, 0, have_state ? &installed : NULL, clean, stdout, &marker);
        pkg_manifest_free(&installed);
        if (found == 0) printf("No leftovers from interrupted updates.\n");
        else if (clean) printf("Cleaned safe leftovers; the update marker (if any) is kept until an update completes.\n");
        /* Exit status reflects what still needs attention. */
        return (clean ? marker : found) ? 1 : 0;
    }

    if (strcmp(argv[1], "verify-installed") == 0) {
        const char *components = NULL;
        const char *root_dir = "/";
        for (int i = 2; i < argc; i++) {
            if (strcmp(argv[i], "--components") == 0 && i + 1 < argc) components = argv[++i];
            else if (strcmp(argv[i], "--root") == 0 && i + 1 < argc) root_dir = argv[++i];
            else {
                fprintf(stderr, "Unknown option: %s\n", argv[i]);
                return 2;
            }
        }
        char err[256];
        size_t count = 0;
        if (pkg_verify_installed(root_dir, components, &count, err, sizeof(err)) != 0) {
            fprintf(stderr, "Installed verification failed: %s\n", err);
            return 1;
        }
        printf("Verified %zu installed file(s).\n", count);
        return 0;
    }

    if (strcmp(argv[1], "version") == 0) {
        const char *component = NULL;
        const char *root_dir = "/";
        for (int i = 2; i < argc; i++) {
            if (strcmp(argv[i], "--component") == 0 && i + 1 < argc) component = argv[++i];
            else if (strcmp(argv[i], "--root") == 0 && i + 1 < argc) root_dir = argv[++i];
            else {
                fprintf(stderr, "Unknown option: %s\n", argv[i]);
                return 2;
            }
        }
        if (!component) {
            fprintf(stderr, "Missing --component\n");
            return 2;
        }
        char err[256], version[96];
        if (pkg_installed_component_version(root_dir, component, version, sizeof(version), err, sizeof(err)) != 0) {
            fprintf(stderr, "%s\n", err);
            return 1;
        }
        printf("%s\n", version);
        return 0;
    }

    if (strcmp(argv[1], "apply") == 0) {
        updater_ctx_t ctx;
        memset(&ctx, 0, sizeof(ctx));
        ctx.root_dir = "/";
        ctx.status_path = DEFAULT_STATUS_FILE;
        ctx.manage_services = 1;
        ctx.lcd_pid = -1;
        ctx.web_pid = -1;

        for (int i = 2; i < argc; i++) {
            if (strcmp(argv[i], "--package") == 0 && i + 1 < argc) ctx.package_path = argv[++i];
            else if (strcmp(argv[i], "--root") == 0 && i + 1 < argc) ctx.root_dir = argv[++i];
            else if (strcmp(argv[i], "--status-file") == 0 && i + 1 < argc) ctx.status_path = argv[++i];
            else if (strcmp(argv[i], "--recovery-handoff") == 0) ctx.recovery_handoff = 1;
            else if (strcmp(argv[i], "--no-services") == 0) ctx.manage_services = 0;
            else {
                fprintf(stderr, "Unknown option: %s\n", argv[i]);
                return 2;
            }
        }
        if (!ctx.package_path) {
            fprintf(stderr, "Missing --package\n");
            return 2;
        }
        return cmd_apply(&ctx);
    }

    if (strcmp(argv[1], "install") == 0) {
        const char *url = NULL;
        const char *sha = NULL;
        const char *root_dir = "/";
        const char *status_path = DEFAULT_STATUS_FILE;
        int manage_services = 1;

        for (int i = 2; i < argc; i++) {
            if (strcmp(argv[i], "--url") == 0 && i + 1 < argc) url = argv[++i];
            else if (strcmp(argv[i], "--sha256") == 0 && i + 1 < argc) sha = argv[++i];
            else if (strcmp(argv[i], "--root") == 0 && i + 1 < argc) root_dir = argv[++i];
            else if (strcmp(argv[i], "--status-file") == 0 && i + 1 < argc) status_path = argv[++i];
            else if (strcmp(argv[i], "--no-services") == 0) manage_services = 0;
            else {
                fprintf(stderr, "Unknown option: %s\n", argv[i]);
                return 2;
            }
        }
        if (!url) {
            fprintf(stderr, "Missing --url\n");
            return 2;
        }
        return cmd_install_url(url, sha, root_dir, status_path, manage_services);
    }

    print_usage(argv[0]);
    return 2;
}
