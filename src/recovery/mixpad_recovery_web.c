/*
 * mixpad_recovery_web.c - Minimal C Recovery & Update Progress HTTP Server for MixPad D1
 *
 * Links only libz.so.1 and libc.so.6 (reusing pkg_stream.c + sha256.c).
 *
 * Ports:
 *   - Always binds :8080 (or --port).
 *   - Conditionally binds :80 (or --http-port) when free and mixpad_portal is not active.
 *   - Drops :80 immediately on SIGUSR1 (used during AP failover handoff to mixpad_portal).
 *
 * Endpoints:
 *   - GET  /                    Embedded recovery & update progress SPA
 *   - GET  /api/update/status   JSON phase, progress, step, error, recovery_version
 *   - POST /api/update/upload   Streaming 64 KB multipart/raw upload -> Pass 1 -> launch updater
 *   - POST /api/update/fetch    Download descriptor JSON or direct .tar.gz via curl -> Pass 1 -> launch updater
 *   - POST /api/system/reboot   Sync and reboot device (or report test-mode cleanly)
 *   - GET  /api/crash-reports, GET|DELETE /api/crash-reports/<id>, DELETE /api/crash-reports
 *   - GET  /api/diagnostics     One text file: boot guard, last error, versions, newest crash report
 *   - POST /api/boot/retry      One more normal start after a boot loop, then reboot
 *   - POST /api/system/factory-reset {"keep_wifi":bool}  Request the reset, then reboot
 *   - GET  /api/backup/items, POST /api/backup {"items":[...]}, GET /api/backup/<name>
 *   - POST /api/restore/inspect (the archive as the body), POST /api/restore {"items":[...],"reset_first":bool}
 *     Settings backup and restore (docs/architecture/settings_backup_and_restore.md)
 *   The boot guard, crash reports and factory reset belong to mixpad_updater (boot_guard.c): these
 *   endpoints run it, so one program writes /orb_data. See
 *   docs/architecture/boot_loop_recovery_and_factory_reset.md.
 */

#define _GNU_SOURCE
#include "pkg_stream.h"
#include "sha256.h"

#include <arpa/inet.h>
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <libgen.h>
#include <netinet/in.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <zlib.h>

#ifndef MIXPAD_VERSION
#define MIXPAD_VERSION "0.1.0"
#endif

#define DEFAULT_STATUS_FILE "/tmp/mixpad_update_status.json"
#define DEFAULT_PRIMARY_PORT 8080
#define DEFAULT_HTTP_PORT    80
#define STREAM_BUF_SIZE      65536
#define FREE_SPACE_SLACK     (8ULL * 1024ULL * 1024ULL)
#define MIN_FETCH_FREE_BYTES (16ULL * 1024ULL * 1024ULL)
#define MAX_FETCH_BYTES      (128ULL * 1024ULL * 1024ULL)

typedef struct {
    int recovery_mode;
    int no_services;
    int primary_port;
    int http_port;
    const char *root_dir;
    const char *status_path;
    char recovery_dir[512];
    int primary_fd;
    int http_fd;
} server_cfg_t;

static volatile sig_atomic_t g_running = 1;
static volatile sig_atomic_t g_drop_http80 = 0;

static void on_term(int sig) {
    (void)sig;
    g_running = 0;
}

static void on_usr1(int sig) {
    (void)sig;
    g_drop_http80 = 1;
}

/* ---- Safe integer/path/process helpers (avoiding glibc >=2.38 __isoc23_* symbols) ---- */

static int parse_u64_dec(const char *s, uint64_t *out) {
    if (!s) return -1;
    while (*s == ' ' || *s == '\t') s++;
    if (*s < '0' || *s > '9') return -1;
    uint64_t v = 0;
    while (*s >= '0' && *s <= '9') {
        uint64_t d = (uint64_t)(*s - '0');
        if (v > (UINT64_MAX - d) / 10ULL) return -1;
        v = v * 10ULL + d;
        s++;
    }
    *out = v;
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

static void resolve_recovery_dir(server_cfg_t *cfg) {
    char self_exe[512];
    ssize_t n = readlink("/proc/self/exe", self_exe, sizeof(self_exe) - 1);
    if (n > 0) {
        self_exe[n] = '\0';
        char copy[512];
        snprintf(copy, sizeof(copy), "%s", self_exe);
        const char *dir = dirname(copy);
        char upd[560];
        snprintf(upd, sizeof(upd), "%s/mixpad_updater", dir);
        if (access(upd, X_OK) == 0) {
            snprintf(cfg->recovery_dir, sizeof(cfg->recovery_dir), "%s", dir);
            return;
        }
    }
    join_path(cfg->root_dir, "/orb_data/recovery", cfg->recovery_dir, sizeof(cfg->recovery_dir));
}

static int proc_is_running(const char *target_name) {
    DIR *d = opendir("/proc");
    if (!d) return 0;
    struct dirent *ent;
    int found = 0;
    pid_t self = getpid();

    while ((ent = readdir(d)) != NULL) {
        uint64_t pid = 0;
        const char *p = ent->d_name;
        int is_num = (*p >= '1' && *p <= '9');
        for (const char *q = p; *q && is_num; q++) {
            if (*q < '0' || *q > '9') is_num = 0;
        }
        if (!is_num || parse_u64_dec(p, &pid) != 0 || (pid_t)pid == self) continue;

        char comm_path[300];
        snprintf(comm_path, sizeof(comm_path), "/proc/%s/comm", ent->d_name);
        FILE *f = fopen(comm_path, "r");
        if (!f) continue;
        char comm[64];
        if (fgets(comm, sizeof(comm), f)) {
            size_t l = strlen(comm);
            while (l > 0 && (comm[l - 1] == '\n' || comm[l - 1] == '\r')) comm[--l] = '\0';
            if (strcmp(comm, target_name) == 0) {
                /* Skip zombie/dead tasks whose parent hasn't reaped them yet. */
                char stat_path[300];
                snprintf(stat_path, sizeof(stat_path), "/proc/%s/stat", ent->d_name);
                FILE *sf = fopen(stat_path, "r");
                int is_zombie = 0;
                if (sf) {
                    char sline[256];
                    if (fgets(sline, sizeof(sline), sf)) {
                        char *rp = strrchr(sline, ')');
                        if (rp && rp[1] == ' ' && (rp[2] == 'Z' || rp[2] == 'X')) {
                            is_zombie = 1;
                        }
                    }
                    fclose(sf);
                }
                if (!is_zombie) {
                    found = 1;
                    fclose(f);
                    break;
                }
            }
        }
        fclose(f);
    }
    closedir(d);
    return found;
}

static void json_escape(const char *src, char *dst, size_t dst_sz) {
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

static int read_small_file(const char *path, char *buf, size_t buf_sz) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    ssize_t n = read(fd, buf, buf_sz - 1);
    close(fd);
    if (n < 0) return -1;
    buf[n] = '\0';
    return (int)n;
}

static int send_all(int fd, const void *data, size_t len) {
    const uint8_t *p = (const uint8_t *)data;
    size_t off = 0;
    while (off < len) {
        ssize_t n = write(fd, p + off, len - off);
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        off += (size_t)n;
    }
    return 0;
}

static void send_http_response(int fd, int status, const char *reason,
                               const char *content_type, const char *body, size_t body_len) {
    char hdr[512];
    int hlen = snprintf(hdr, sizeof(hdr),
                        "HTTP/1.1 %d %s\r\n"
                        "Content-Type: %s\r\n"
                        "Content-Length: %zu\r\n"
                        "Cache-Control: no-store\r\n"
                        "Connection: close\r\n"
                        "\r\n",
                        status, reason, content_type, body_len);
    if (hlen > 0) {
        if (send_all(fd, hdr, (size_t)hlen) == 0 && body_len > 0) {
            send_all(fd, body, body_len);
        }
    }
}

/* A response with one extra header line (without its CRLF), for downloads. */
static void send_http_download(int fd, const char *content_type, const char *filename,
                               const char *body, size_t body_len) {
    char hdr[640];
    int hlen = snprintf(hdr, sizeof(hdr),
                        "HTTP/1.1 200 OK\r\n"
                        "Content-Type: %s\r\n"
                        "Content-Length: %zu\r\n"
                        "Content-Disposition: attachment; filename=\"%s\"\r\n"
                        "Cache-Control: no-store\r\n"
                        "Connection: close\r\n"
                        "\r\n",
                        content_type, body_len, filename);
    if (hlen > 0 && send_all(fd, hdr, (size_t)hlen) == 0 && body_len > 0) {
        send_all(fd, body, body_len);
    }
}

static void send_json_error(int fd, int status, const char *reason, const char *msg) {
    char esc[384], body[512];
    json_escape(msg ? msg : reason, esc, sizeof(esc));
    int len = snprintf(body, sizeof(body), "{\"ok\":false,\"error\":\"%s\"}\n", esc);
    if (len > 0) {
        send_http_response(fd, status, reason, "application/json", body, (size_t)len);
    }
}

/* ---- Embedded single-page recovery & progress web UI ---- */

static const char RECOVERY_HTML[] =
"<!doctype html>\n"
"<html lang=\"en\">\n"
"<head>\n"
"<meta charset=\"utf-8\">\n"
"<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">\n"
"<title>MixPad D1 Recovery &amp; Update</title>\n"
"<style>\n"
"*{box-sizing:border-box}\n"
"body{margin:0;background:#0d1117;color:#e6edf3;font-family:-apple-system,BlinkMacSystemFont,Segoe UI,Roboto,sans-serif;padding:24px 16px}\n"
".wrap{max-width:680px;margin:0 auto}\n"
".hdr{display:flex;justify-content:space-between;align-items:center;border-bottom:1px solid #30363d;padding-bottom:14px;margin-bottom:20px}\n"
".hdr h1{font-size:20px;margin:0}\n"
".badge{font-size:12px;font-weight:600;padding:4px 10px;border-radius:999px;background:#1f6feb33;color:#79c0ff;border:1px solid #388bdf66}\n"
".badge.fail{background:#f8514926;color:#ff7b72;border-color:#f8514966}\n"
".badge.ok{background:#2ea04326;color:#56d364;border-color:#2ea04366}\n"
".card{background:#161b22;border:1px solid #30363d;border-radius:10px;padding:18px;margin-bottom:16px}\n"
".card h2{font-size:15px;margin:0 0 10px;color:#f0f6fc}\n"
".card.danger{border-color:#f8514966}\n"
".muted{color:#8b949e;font-size:13px}\n"
".bar-bg{height:14px;background:#0d1117;border:1px solid #30363d;border-radius:7px;overflow:hidden;margin:10px 0}\n"
".bar-fill{height:100%;width:0%;background:linear-gradient(90deg,#1f6feb,#58a6ff);transition:width .25s ease}\n"
".bar-fill.live{background:linear-gradient(90deg,#1f6feb,#58a6ff,#1f6feb);background-size:200% 100%;animation:slide 1.4s linear infinite}\n"
"@keyframes slide{to{background-position:-200% 0}}\n"
".dot{display:inline-block;width:8px;height:8px;border-radius:50%;background:#8b949e;margin-right:8px;vertical-align:middle}\n"
".dot.live{background:#58a6ff;animation:pulse 1s ease-in-out infinite}\n"
".dot.idle{background:#58a6ff}\n"
".dot.dead{background:#f85149}\n"
".steps{margin-top:10px;font-size:13px;line-height:1.7}\n"
".steps .done{color:#56d364}\n"
".steps .cur{color:#f0f6fc;font-weight:600}\n"
".steps .pend{color:#8b949e}\n"
"@keyframes pulse{50%{opacity:.25}}\n"
".powerwarn{background:#3d2e00;border:1px solid #d29922;color:#f2cc60;padding:8px 12px;border-radius:8px;font-size:13px;margin-top:10px;display:none}\n"
".err-box{background:#3b1219;border:1px solid #f85149;color:#ffdcd7;padding:10px 12px;border-radius:8px;font-size:13px;white-space:pre-wrap;margin-top:10px;display:none}\n"
".reason{font-size:14px;white-space:pre-wrap;overflow-wrap:anywhere}\n"
".row{display:flex;gap:8px;flex-wrap:wrap;margin-top:10px}\n"
"input[type=text],input[type=file]{flex:1;min-width:200px;background:#0d1117;color:#e6edf3;border:1px solid #30363d;border-radius:6px;padding:8px 10px;font-size:13px}\n"
"button,.btn{background:#238636;color:#fff;border:0;border-radius:6px;padding:9px 14px;font-size:13px;font-weight:600;cursor:pointer;text-decoration:none;display:inline-block}\n"
"button:hover{background:#2ea043}\n"
"button:disabled{opacity:.5;cursor:not-allowed}\n"
"button.sec,.btn.sec{background:#21262d;border:1px solid #30363d}\n"
"button.sec:hover,.btn.sec:hover{background:#30363d}\n"
"button.warn{background:#da3633}\n"
"button.warn:hover{background:#f85149}\n"
".msg{margin-top:10px;font-size:13px}\n"
".rep{display:flex;justify-content:space-between;align-items:center;gap:8px;flex-wrap:wrap;padding:10px 0;border-top:1px solid #21262d}\n"
".rep:first-child{border-top:0}\n"
".rep .what{font-size:13px}\n"
".rep .acts{display:flex;gap:6px}\n"
".rep .acts button,.rep .acts .btn{padding:6px 10px;font-size:12px}\n"
".tag{font-size:11px;padding:1px 7px;border-radius:999px;margin-left:6px;border:1px solid #30363d;color:#8b949e}\n"
".tag.open{color:#ff7b72;border-color:#f8514966}\n"
".modal{position:fixed;inset:0;background:#000a;display:none;align-items:center;justify-content:center;padding:16px}\n"
".modal.show{display:flex}\n"
".modal .box{background:#161b22;border:1px solid #f8514966;border-radius:10px;padding:18px;max-width:440px;width:100%}\n"
".modal h3{margin:0 0 10px;font-size:16px}\n"
".modal p{font-size:13px;color:#c9d1d9;margin:0 0 12px}\n"
".modal label{display:flex;gap:8px;align-items:flex-start;font-size:13px;margin-bottom:14px}\n"
".modal .row{justify-content:flex-end}\n"
".items{display:grid;grid-template-columns:repeat(auto-fill,minmax(220px,1fr));gap:6px 14px;margin-top:8px}\n"
".item{display:flex;gap:8px;align-items:flex-start;font-size:13px;cursor:pointer}\n"
".item input{margin-top:3px}\n"
".item.absent{opacity:.5;cursor:default}\n"
".flag{font-size:11px;padding:0 6px;border-radius:999px;margin-left:4px;border:1px solid #30363d;color:#d29922}\n"
".part{margin-top:14px;padding-top:12px;border-top:1px solid #21262d}\n"
".part h3{font-size:14px;margin:0 0 6px;display:flex;justify-content:space-between;align-items:center;gap:8px;flex-wrap:wrap}\n"
".quick button{padding:4px 10px;font-size:12px}\n"
".warn-line{color:#d29922;font-size:13px;margin-top:8px}\n"
"</style>\n"
"</head>\n"
"<body>\n"
"<div class=\"wrap\">\n"
"  <div class=\"hdr\">\n"
"    <div>\n"
"      <h1>MixPad D1 Recovery &amp; Updater</h1>\n"
"      <div class=\"muted\" id=\"verLine\">Recovery runtime</div>\n"
"    </div>\n"
"    <span class=\"badge\" id=\"modeBadge\">RECOVERY</span>\n"
"  </div>\n"
"\n"
"  <div class=\"card\" id=\"reasonCard\" style=\"display:none\">\n"
"    <h2>Why the device is in Recovery Mode</h2>\n"
"    <div class=\"reason\" id=\"reasonText\"></div>\n"
"    <div class=\"msg muted\" id=\"streakLine\"></div>\n"
"    <div class=\"row\" id=\"retryRow\" style=\"display:none\">\n"
"      <button type=\"button\" id=\"retryBtn\">Try a normal start</button>\n"
"    </div>\n"
"    <div class=\"msg muted\" id=\"retryMsg\"></div>\n"
"  </div>\n"
"\n"
"  <div class=\"card\">\n"
"    <h2>Update Status</h2>\n"
"    <div><span class=\"dot\" id=\"liveDot\"></span><span id=\"stepLine\">Idle — ready for update package.</span></div>\n"
"    <div class=\"bar-bg\"><div class=\"bar-fill\" id=\"barFill\"></div></div>\n"
"    <div class=\"muted\" id=\"pctLine\">0%</div>\n"
"    <div class=\"steps\" id=\"steps\" style=\"display:none\"></div>\n"
"    <div class=\"powerwarn\" id=\"powerWarn\"><b>Do not power off the device.</b> It restarts by itself when the update is done.</div>\n"
"    <div class=\"err-box\" id=\"errBox\"></div>\n"
"  </div>\n"
"\n"
"  <div id=\"formsWrap\">\n"
"    <div class=\"card\">\n"
"      <h2>Upload Update Package (.tar.gz)</h2>\n"
"      <div class=\"muted\">Streams directly to /tmp and validates SHA-256 checksums before touching flash.</div>\n"
"      <form id=\"uploadForm\" class=\"row\">\n"
"        <input type=\"file\" id=\"pkgFile\" name=\"package\" accept=\".tar.gz,.tgz,application/gzip\" required>\n"
"        <button type=\"submit\" id=\"uploadBtn\">Upload &amp; Install</button>\n"
"      </form>\n"
"      <div class=\"msg muted\" id=\"uploadMsg\"></div>\n"
"    </div>\n"
"\n"
"    <div class=\"card\">\n"
"      <h2>Install from URL</h2>\n"
"      <div class=\"muted\">Accepts a release descriptor (<code>mixpad-update.json</code>) or direct <code>.tar.gz</code> URL.</div>\n"
"      <form id=\"fetchForm\" class=\"row\">\n"
"        <input type=\"text\" id=\"urlInput\" name=\"url\" placeholder=\"https://example.com/mixpad-update.json\" required>\n"
"        <button type=\"submit\" id=\"fetchBtn\">Fetch &amp; Install</button>\n"
"      </form>\n"
"      <div class=\"msg muted\" id=\"fetchMsg\"></div>\n"
"    </div>\n"
"\n"
"    <div class=\"card\">\n"
"      <h2>Crash reports</h2>\n"
"      <div class=\"muted\">What the kernel left when a start ended in a panic or a reset by the hardware watchdog. The 10 newest are kept.</div>\n"
"      <div id=\"crashList\" class=\"msg muted\">Loading...</div>\n"
"      <div class=\"row\">\n"
"        <a class=\"btn sec\" href=\"/api/diagnostics\" download>Download diagnostics</a>\n"
"        <button type=\"button\" class=\"sec\" id=\"deleteAllBtn\" style=\"display:none\">Delete all</button>\n"
"      </div>\n"
"      <div class=\"msg muted\" id=\"crashMsg\"></div>\n"
"    </div>\n"
"\n"
"    <div class=\"card\" id=\"backupCard\">\n"
"      <h2>Backup and restore</h2>\n"
"      <div class=\"muted\">Save chosen settings to a file, or put them back from one. A restore restarts the device.</div>\n"
"      <div class=\"part\">\n"
"        <h3>Make a backup <span class=\"quick\"><button type=\"button\" class=\"sec\" data-ticks=\"backupItems\" data-on=\"1\">Select all</button> <button type=\"button\" class=\"sec\" data-ticks=\"backupItems\" data-on=\"0\">Select none</button></span></h3>\n"
"        <div class=\"items\" id=\"backupItems\"></div>\n"
"        <div class=\"warn-line\" id=\"backupSecretWarn\" style=\"display:none\">This backup holds passwords and keys, and is not encrypted: keep it like a password.</div>\n"
"        <div class=\"row\"><button type=\"button\" id=\"backupBtn\">Download backup</button></div>\n"
"        <div class=\"msg muted\" id=\"backupMsg\"></div>\n"
"      </div>\n"
"      <div class=\"part\">\n"
"        <h3>Restore</h3>\n"
"        <div class=\"row\"><input type=\"file\" id=\"restoreFile\" accept=\".tar.gz,.tgz,application/gzip\"></div>\n"
"        <div id=\"restoreChoice\" style=\"display:none\">\n"
"          <div class=\"msg muted\" id=\"restoreOrigin\"></div>\n"
"          <div class=\"warn-line\" id=\"restoreOther\" style=\"display:none\">This backup comes from another device. Its Home Assistant link, certificate and Bluetooth pairings are not ticked: restore them only on a unit that replaces that device, never while it still runs.</div>\n"
"          <h3 style=\"margin-top:10px\">Restore these settings <span class=\"quick\"><button type=\"button\" class=\"sec\" data-ticks=\"restoreItems\" data-on=\"1\">Select all</button> <button type=\"button\" class=\"sec\" data-ticks=\"restoreItems\" data-on=\"0\">Select none</button></span></h3>\n"
"          <div class=\"items\" id=\"restoreItems\"></div>\n"
"          <label class=\"item\" style=\"margin-top:10px\"><input type=\"checkbox\" id=\"restoreResetFirst\"> <span>Erase the settings that are not restored <span class=\"muted\">(a factory reset first, in the same restart)</span></span></label>\n"
"          <div class=\"warn-line\" id=\"restoreHotspot\" style=\"display:none\">Without Wi-Fi among the restored settings, the device opens its setup hotspot after the restart.</div>\n"
"          <div class=\"row\"><button type=\"button\" class=\"warn\" id=\"restoreBtn\">Restore and restart</button></div>\n"
"        </div>\n"
"        <div class=\"msg muted\" id=\"restoreMsg\"></div>\n"
"      </div>\n"
"    </div>\n"
"\n"
"    <div class=\"card row\" style=\"justify-content:space-between;align-items:center\">\n"
"      <span class=\"muted\" id=\"rebootNote\">Physical safety note: holding the wall button 30s also forces a hardware reboot.</span>\n"
"      <button type=\"button\" class=\"sec\" id=\"rebootBtn\">Reboot Device</button>\n"
"    </div>\n"
"\n"
"    <div class=\"card danger\">\n"
"      <h2>Factory reset</h2>\n"
"      <div class=\"muted\">Erases all settings, tiles and widgets, the Home Assistant link, MQTT, the web password and Bluetooth pairings. The installed software, the SSH keys and the network address reservation are kept.</div>\n"
"      <div class=\"row\"><button type=\"button\" class=\"warn\" id=\"resetBtn\">Factory reset...</button></div>\n"
"      <div class=\"msg muted\" id=\"resetMsg\"></div>\n"
"    </div>\n"
"  </div>\n"
"</div>\n"
"\n"
"<div class=\"modal\" id=\"resetModal\" role=\"dialog\" aria-modal=\"true\" aria-labelledby=\"resetTitle\">\n"
"  <div class=\"box\">\n"
"    <h3 id=\"resetTitle\">Erase this MixPad?</h3>\n"
"    <p>All settings, tiles and widgets, the Home Assistant link, MQTT, the web password and Bluetooth pairings will be erased. The installed software, the SSH keys and the device's network address reservation are kept. The device restarts twice (about two minutes).</p>\n"
"    <label><input type=\"checkbox\" id=\"keepWifi\" checked> <span>Keep the Wi-Fi connection <span class=\"muted\">(uncheck: the device opens its setup hotspot, as when new)</span></span></label>\n"
"    <div class=\"row\">\n"
"      <button type=\"button\" class=\"sec\" id=\"resetCancel\">Cancel</button>\n"
"      <button type=\"button\" class=\"warn\" id=\"resetConfirm\">Erase and restart</button>\n"
"    </div>\n"
"  </div>\n"
"</div>\n"
"<script>\n"
"const qs = id => document.getElementById(id);\n"
"let sawUpdate = false;\n"
"let lastOk = 0, activeNow = false, updAlive = false, lastAct = -1, lastMove = 0, sawDownload = false, lastPhase = '';\n"
"const STEPS = [['downloading','Download the package'],['verifying','Check the package'],['preparing','Stop the services'],['installing','Install the files'],['restarting','Restart']];\n"
"function stepIndex(phase) { return phase === 'rebooting' ? 4 : STEPS.findIndex(x => x[0] === phase); }\n"
"function renderSteps(phase) {\n"
"  const box = qs('steps');\n"
"  if (!activeNow) { box.style.display = 'none'; return; }\n"
"  if (phase === 'downloading') sawDownload = true;\n"
"  const cur = stepIndex(phase);\n"
"  box.innerHTML = '';\n"
"  STEPS.forEach((st, i) => {\n"
"    if (i === 0 && !sawDownload) return;\n"
"    const row = document.createElement('div');\n"
"    row.className = i < cur ? 'done' : (i === cur ? 'cur' : 'pend');\n"
"    row.textContent = (i < cur ? '\\u2713 ' : (i === cur ? '\\u25CF ' : '\\u25CB ')) + st[1];\n"
"    box.appendChild(row);\n"
"  });\n"
"  box.style.display = 'block';\n"
"}\n"
"// The dot and the shimmer follow the updater process itself: they pulse only while it is running and doing work (CPU or\n"
"// I/O moving), sit steady while it is running but quiet, turn red when it is gone, and stop when the device stops answering.\n"
"function tick() {\n"
"  const now = Date.now();\n"
"  const fresh = now - lastOk < 3500;\n"
"  const handoff = lastPhase === 'restarting' || lastPhase === 'rebooting';\n"
"  const dead = activeNow && fresh && !updAlive && !handoff;\n"
"  const live = activeNow && fresh && updAlive && now - lastMove < 4000;\n"
"  qs('barFill').classList.toggle('live', live);\n"
"  qs('liveDot').className = 'dot' + (dead ? ' dead' : (live ? ' live' : (activeNow && fresh && updAlive ? ' idle' : '')));\n"
"  if (dead) qs('stepLine').textContent = 'The updater is not running.';\n"
"  else if (activeNow && !fresh && lastOk) qs('stepLine').textContent = 'Waiting for the device... it may be restarting.';\n"
"}\n"
"setInterval(tick, 500);\n"
"function setBusy(busy) {\n"
"  qs('uploadBtn').disabled = busy;\n"
"  qs('fetchBtn').disabled = busy;\n"
"}\n"
"const KINDS = {panic: 'Kernel panic', watchdog: 'Reset by the hardware watchdog'};\n"
"function when(epoch, known) {\n"
"  return known ? new Date(epoch * 1000).toLocaleString() : 'Date unknown';\n"
"}\n"
"function postJson(url, body) {\n"
"  return fetch(url, {method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(body || {})});\n"
"}\n"
"async function pollStatus() {\n"
"  try {\n"
"    const r = await fetch('/api/update/status', {cache: 'no-store'});\n"
"    if (!r.ok) throw new Error('HTTP ' + r.status);\n"
"    const s = await r.json();\n"
"    const active = ['verifying','preparing','installing','restarting','rebooting','downloading'].includes(s.phase);\n"
"    if (active) sawUpdate = true;\n"
"    lastOk = Date.now();\n"
"    activeNow = active;\n"
"    lastPhase = s.phase || '';\n"
"    updAlive = s.updater_alive === true;\n"
"    if (s.updater_activity !== lastAct) { lastAct = s.updater_activity; lastMove = Date.now(); }\n"
"    qs('powerWarn').style.display = active ? 'block' : 'none';\n"
"    renderSteps(s.phase);\n"
"    tick();\n"
"    qs('verLine').textContent = 'Recovery ' + (s.recovery_version || '') + (s.version ? ' • Target ' + s.version : '');\n"
"    const badge = qs('modeBadge');\n"
"    badge.className = 'badge' + (s.phase === 'failed' ? ' fail' : (s.phase === 'complete' ? ' ok' : ''));\n"
"    badge.textContent = (s.phase || s.mode || 'recovery').toUpperCase();\n"
"    qs('stepLine').textContent = s.step || (active ? 'Updating...' : 'Ready for recovery package.');\n"
"    const pct = Math.max(0, Math.min(100, Number(s.progress || 0)));\n"
"    qs('barFill').style.width = pct + '%';\n"
"    qs('pctLine').textContent = pct + '% (' + (s.phase || 'idle') + ')';\n"
"    if (s.error) { qs('errBox').style.display = 'block'; qs('errBox').textContent = s.error; }\n"
"    else { qs('errBox').style.display = 'none'; }\n"
"    if (s.last_error_log) { qs('reasonCard').style.display = 'block'; qs('reasonText').textContent = s.last_error_log.trim(); }\n"
"    qs('formsWrap').style.display = active ? 'none' : 'block';\n"
"    tick();\n"
"    if (s.phase === 'complete' && sawUpdate) {\n"
"      setTimeout(() => location.replace('/'), 1500);\n"
"    }\n"
"  } catch (e) {\n"
"    if (sawUpdate) {\n"
"      qs('stepLine').textContent = 'Handing off to main MixPad web console...';\n"
"      fetch('/healthz', {cache:'no-store'}).then(hr => { if (hr.ok) location.replace('/'); }).catch(() => {});\n"
"    }\n"
"  }\n"
"}\n"
"async function loadCrashReports() {\n"
"  const list = qs('crashList');\n"
"  let j;\n"
"  try {\n"
"    const r = await fetch('/api/crash-reports', {cache: 'no-store'});\n"
"    if (!r.ok) throw new Error('HTTP ' + r.status);\n"
"    j = await r.json();\n"
"  } catch (e) { list.textContent = 'Could not load the crash reports.'; return; }\n"
"  const st = j.streak;\n"
"  if (st && st.failed > 0) {\n"
"    qs('reasonCard').style.display = 'block';\n"
"    qs('streakLine').textContent = 'Failed starts in a row: ' + st.failed + ' (since ' + when(st.since, st.date_known) +\n"
"      '; last: ' + (KINDS[st.last_kind] || st.last_kind) + ').';\n"
"    qs('retryRow').style.display = 'flex';\n"
"  } else {\n"
"    qs('streakLine').textContent = '';\n"
"    qs('retryRow').style.display = 'none';\n"
"  }\n"
"  const inLoop = st && st.failed >= 5;\n"
"  qs('rebootBtn').textContent = inLoop ? 'Restart in Recovery Mode' : 'Reboot Device';\n"
"  qs('rebootNote').textContent = inLoop\n"
"    ? 'A restart comes back to Recovery Mode. Use Try a normal start to leave it.'\n"
"    : 'Physical safety note: holding the wall button 30s also forces a hardware reboot.';\n"
"  const reports = j.reports || [];\n"
"  qs('deleteAllBtn').style.display = reports.length ? 'inline-block' : 'none';\n"
"  list.textContent = '';\n"
"  if (!reports.length) { list.textContent = 'No crash reports.'; return; }\n"
"  list.className = 'msg';\n"
"  for (const rep of reports) {\n"
"    const row = document.createElement('div');\n"
"    row.className = 'rep';\n"
"    const what = document.createElement('div');\n"
"    what.className = 'what';\n"
"    what.textContent = (KINDS[rep.kind] || rep.kind) + ' — ' + when(rep.found, rep.date_known);\n"
"    const tag = document.createElement('span');\n"
"    tag.className = 'tag' + (rep.resolved ? '' : ' open');\n"
"    tag.textContent = rep.resolved ? 'resolved' : 'open';\n"
"    what.appendChild(tag);\n"
"    const size = document.createElement('div');\n"
"    size.className = 'muted';\n"
"    size.textContent = rep.id + ' • ' + Math.max(1, Math.round(rep.size / 1024)) + ' KB' +\n"
"      (rep.end_uptime !== undefined ? ' • ended at ' + rep.end_uptime + ' s' : '');\n"
"    what.appendChild(size);\n"
"    const acts = document.createElement('div');\n"
"    acts.className = 'acts';\n"
"    const dl = document.createElement('a');\n"
"    dl.className = 'btn sec';\n"
"    dl.href = '/api/crash-reports/' + encodeURIComponent(rep.id);\n"
"    dl.setAttribute('download', '');\n"
"    dl.textContent = 'Download';\n"
"    const del = document.createElement('button');\n"
"    del.className = 'sec';\n"
"    del.type = 'button';\n"
"    del.textContent = 'Delete';\n"
"    del.addEventListener('click', () => deleteReports(rep.id));\n"
"    acts.append(dl, del);\n"
"    row.append(what, acts);\n"
"    list.appendChild(row);\n"
"  }\n"
"}\n"
"async function deleteReports(id) {\n"
"  const q = id ? 'Delete this crash report? It cannot be recovered.' : 'Delete all crash reports? They cannot be recovered.';\n"
"  if (!confirm(q)) return;\n"
"  try {\n"
"    const r = await fetch('/api/crash-reports' + (id ? '/' + encodeURIComponent(id) : ''), {method: 'DELETE'});\n"
"    const j = await r.json().catch(() => ({}));\n"
"    qs('crashMsg').textContent = r.ok ? '' : 'Error: ' + (j.error || ('HTTP ' + r.status));\n"
"  } catch (e) { qs('crashMsg').textContent = 'Request failed: ' + e; }\n"
"  loadCrashReports();\n"
"}\n"
"qs('deleteAllBtn').addEventListener('click', () => deleteReports(null));\n"
"qs('retryBtn').addEventListener('click', async () => {\n"
"  if (!confirm('Try a normal start? If it fails again, the device comes back to Recovery Mode.')) return;\n"
"  qs('retryBtn').disabled = true;\n"
"  try {\n"
"    const r = await postJson('/api/boot/retry');\n"
"    const j = await r.json().catch(() => ({}));\n"
"    if (r.ok) qs('retryMsg').textContent = 'Restarting normally... The web console returns in about two minutes.';\n"
"    else { qs('retryMsg').textContent = 'Error: ' + (j.error || ('HTTP ' + r.status)); qs('retryBtn').disabled = false; }\n"
"  } catch (e) { qs('retryMsg').textContent = 'Request failed: ' + e; qs('retryBtn').disabled = false; }\n"
"});\n"
"qs('resetBtn').addEventListener('click', () => { qs('keepWifi').checked = true; qs('resetModal').classList.add('show'); });\n"
"qs('resetCancel').addEventListener('click', () => qs('resetModal').classList.remove('show'));\n"
"qs('resetConfirm').addEventListener('click', async () => {\n"
"  const keep = qs('keepWifi').checked;\n"
"  qs('resetModal').classList.remove('show');\n"
"  qs('resetBtn').disabled = true;\n"
"  try {\n"
"    const r = await postJson('/api/system/factory-reset', {keep_wifi: keep});\n"
"    const j = await r.json().catch(() => ({}));\n"
"    if (r.ok) {\n"
"      qs('resetMsg').textContent = keep\n"
"        ? 'Erasing and restarting. The web console returns at this address in about two minutes.'\n"
"        : 'Erasing and restarting. Then connect to the Wi-Fi whose name ends in -Recovery to set the device up again.';\n"
"    } else { qs('resetMsg').textContent = 'Error: ' + (j.error || ('HTTP ' + r.status)); qs('resetBtn').disabled = false; }\n"
"  } catch (e) { qs('resetMsg').textContent = 'Request failed: ' + e; qs('resetBtn').disabled = false; }\n"
"});\n"
"// ---- Settings backup and restore (mixpad_updater backup|restore) ----\n"
"const ITEMS = {\n"
"  ui: ['Screen pages and widgets', 'The LCD layout, main page and colour presets'],\n"
"  display: ['Display', 'Brightness, night mode, return to the main page'],\n"
"  light: ['Light (dimmer)', 'Name, icon, curve, fades, limits, power-on behaviour, last level'],\n"
"  button: ['Button timing', 'Click, hold and repeat timings'],\n"
"  wifi: ['Wi-Fi and IP settings', 'Network and password, static IP or DHCP'],\n"
"  system: ['Name, time and language', 'Device name, time zone, clock servers, languages, web console password'],\n"
"  homeassistant: ['Home Assistant link', 'The token Home Assistant gave this device, the Bluetooth proxy key, update intervals'],\n"
"  certificate: ['HTTPS certificate', 'The key and certificate Home Assistant trusts'],\n"
"  mqtt: ['MQTT', 'Broker, user name, topic prefix'],\n"
"  logging: ['Logging', 'Remote syslog, local log size'],\n"
"  energy: ['Energy totals', 'The energy counters'],\n"
"  volume: ['Volume', 'Volume and mute'],\n"
"  bluetooth: ['Bluetooth pairings', 'Paired Bluetooth devices: useful only on this unit'],\n"
"  ble_proxy: ['Bluetooth proxy', 'Proxy on or off, connection slots, scanning, advertisement filter'],\n"
"  ble_proxy_pairings: ['Bluetooth proxy pairings', 'Devices paired through the proxy: useful only on this unit'],\n"
"};\n"
"const SECRET = ['wifi', 'system', 'homeassistant', 'certificate'];\n"
"const IDENTITY = ['homeassistant', 'certificate', 'bluetooth', 'ble_proxy_pairings'];\n"
"function itemRow(list, id, enabled, ticked, note) {\n"
"  const [label, desc] = ITEMS[id] || [id, ''];\n"
"  const row = document.createElement('label');\n"
"  row.className = 'item' + (enabled ? '' : ' absent');\n"
"  const box = document.createElement('input');\n"
"  box.type = 'checkbox';\n"
"  box.value = id;\n"
"  box.disabled = !enabled;\n"
"  box.checked = ticked;\n"
"  box.addEventListener('change', updateBackupWarnings);\n"
"  const text = document.createElement('span');\n"
"  text.textContent = label;\n"
"  for (const [cond, word] of [[SECRET.includes(id), 'secret'], [IDENTITY.includes(id), 'this device']]) {\n"
"    if (!cond) continue;\n"
"    const f = document.createElement('span');\n"
"    f.className = 'flag';\n"
"    f.textContent = word;\n"
"    text.appendChild(f);\n"
"  }\n"
"  const sub = document.createElement('div');\n"
"  sub.className = 'muted';\n"
"  sub.textContent = note || desc;\n"
"  text.appendChild(sub);\n"
"  row.append(box, text);\n"
"  qs(list).appendChild(row);\n"
"}\n"
"function ticked(list) {\n"
"  return Array.from(qs(list).querySelectorAll('input:checked')).map(b => b.value);\n"
"}\n"
"function updateBackupWarnings() {\n"
"  qs('backupSecretWarn').style.display = ticked('backupItems').some(id => SECRET.includes(id)) ? 'block' : 'none';\n"
"  qs('restoreHotspot').style.display = qs('restoreResetFirst').checked && !ticked('restoreItems').includes('wifi') ? 'block' : 'none';\n"
"}\n"
"document.querySelectorAll('[data-ticks]').forEach(b => b.addEventListener('click', () => {\n"
"  qs(b.dataset.ticks).querySelectorAll('input').forEach(c => { if (!c.disabled) c.checked = b.dataset.on === '1'; });\n"
"  updateBackupWarnings();\n"
"}));\n"
"qs('restoreResetFirst').addEventListener('change', updateBackupWarnings);\n"
"async function loadBackupItems() {\n"
"  try {\n"
"    const r = await fetch('/api/backup/items', {cache: 'no-store'});\n"
"    const j = await r.json();\n"
"    if (!r.ok) throw new Error(j.error || ('HTTP ' + r.status));\n"
"    qs('backupItems').textContent = '';\n"
"    for (const it of j.items || []) itemRow('backupItems', it.id, it.files > 0, it.files > 0, it.files > 0 ? '' : 'Nothing to save on this device');\n"
"    updateBackupWarnings();\n"
"  } catch (e) { qs('backupCard').style.display = 'none'; }\n"
"}\n"
"qs('backupBtn').addEventListener('click', async () => {\n"
"  const items = ticked('backupItems');\n"
"  if (!items.length) { qs('backupMsg').textContent = 'Choose at least one item to back up.'; return; }\n"
"  qs('backupBtn').disabled = true;\n"
"  try {\n"
"    const r = await postJson('/api/backup', {items});\n"
"    const j = await r.json().catch(() => ({}));\n"
"    if (!r.ok) throw new Error(j.error || ('HTTP ' + r.status));\n"
"    const a = document.createElement('a');\n"
"    a.href = j.download;\n"
"    a.download = j.name;\n"
"    document.body.appendChild(a);\n"
"    a.click();\n"
"    a.remove();\n"
"    qs('backupMsg').textContent = 'Backup downloaded.';\n"
"  } catch (e) { qs('backupMsg').textContent = 'Error: ' + e.message; }\n"
"  qs('backupBtn').disabled = false;\n"
"});\n"
"qs('restoreFile').addEventListener('change', async () => {\n"
"  const file = qs('restoreFile').files[0];\n"
"  qs('restoreChoice').style.display = 'none';\n"
"  qs('restoreMsg').textContent = '';\n"
"  if (!file) return;\n"
"  let j;\n"
"  try {\n"
"    const r = await fetch('/api/restore/inspect', {method: 'POST', headers: {'Content-Type': 'application/gzip'}, body: file});\n"
"    j = await r.json().catch(() => ({}));\n"
"    if (!r.ok) throw new Error(j.error || ('HTTP ' + r.status));\n"
"  } catch (e) { qs('restoreMsg').textContent = 'Error: ' + e.message; return; }\n"
"  qs('restoreOrigin').textContent = 'Backup of ' + j.device_name + ', ' + when(j.created, j.date_known) + ', release ' + j.release;\n"
"  qs('restoreOther').style.display = j.same_device ? 'none' : 'block';\n"
"  qs('restoreItems').textContent = '';\n"
"  for (const it of j.items || []) {\n"
"    itemRow('restoreItems', it.id, it.known, it.known && (j.same_device || !IDENTITY.includes(it.id)), it.known ? '' : 'Not known to this version');\n"
"  }\n"
"  qs('restoreResetFirst').checked = false;\n"
"  updateBackupWarnings();\n"
"  qs('restoreChoice').style.display = 'block';\n"
"});\n"
"qs('restoreBtn').addEventListener('click', async () => {\n"
"  const items = ticked('restoreItems');\n"
"  if (!items.length) { qs('restoreMsg').textContent = 'Choose at least one item to restore.'; return; }\n"
"  if (!confirm('Replace these settings and restart the device? This cannot be undone.')) return;\n"
"  qs('restoreBtn').disabled = true;\n"
"  try {\n"
"    const r = await postJson('/api/restore', {items, reset_first: qs('restoreResetFirst').checked});\n"
"    const j = await r.json().catch(() => ({}));\n"
"    if (!r.ok) throw new Error(j.error || ('HTTP ' + r.status));\n"
"    qs('restoreMsg').textContent = 'Restoring and restarting. The web console returns in about two minutes.';\n"
"  } catch (e) { qs('restoreMsg').textContent = 'Error: ' + e.message; qs('restoreBtn').disabled = false; }\n"
"});\n"
"qs('uploadForm').addEventListener('submit', e => {\n"
"  e.preventDefault();\n"
"  const file = qs('pkgFile').files[0];\n"
"  if (!file) return;\n"
"  setBusy(true);\n"
"  qs('uploadMsg').textContent = 'Uploading... 0%';\n"
"  const fd = new FormData();\n"
"  fd.append('package', file);\n"
"  const xhr = new XMLHttpRequest();\n"
"  xhr.open('POST', '/api/update/upload');\n"
"  xhr.upload.onprogress = ev => {\n"
"    if (ev.lengthComputable) {\n"
"      qs('uploadMsg').textContent = 'Uploading... ' + Math.round((ev.loaded / ev.total) * 100) + '%';\n"
"    }\n"
"  };\n"
"  xhr.onload = () => {\n"
"    setBusy(false);\n"
"    try {\n"
"      const j = JSON.parse(xhr.responseText || '{}');\n"
"      if (xhr.status >= 200 && xhr.status < 300) {\n"
"        sawUpdate = true;\n"
"        qs('uploadMsg').textContent = 'Verified! Applying update...';\n"
"        pollStatus();\n"
"      } else {\n"
"        qs('uploadMsg').textContent = 'Error: ' + (j.error || ('HTTP ' + xhr.status));\n"
"      }\n"
"    } catch (_) { qs('uploadMsg').textContent = 'Upload failed (HTTP ' + xhr.status + ')'; }\n"
"  };\n"
"  xhr.onerror = () => { setBusy(false); qs('uploadMsg').textContent = 'Network error during upload.'; };\n"
"  xhr.send(fd);\n"
"});\n"
"qs('fetchForm').addEventListener('submit', async e => {\n"
"  e.preventDefault();\n"
"  setBusy(true);\n"
"  qs('fetchMsg').textContent = 'Downloading & verifying...';\n"
"  try {\n"
"    const r = await postJson('/api/update/fetch', {url: qs('urlInput').value.trim()});\n"
"    const j = await r.json();\n"
"    if (r.ok) { sawUpdate = true; qs('fetchMsg').textContent = 'Verified! Applying update...'; pollStatus(); }\n"
"    else { qs('fetchMsg').textContent = 'Error: ' + (j.error || ('HTTP ' + r.status)); }\n"
"  } catch (err) { qs('fetchMsg').textContent = 'Request failed: ' + err; }\n"
"  setBusy(false);\n"
"});\n"
"qs('rebootBtn').addEventListener('click', async () => {\n"
"  qs('rebootBtn').disabled = true;\n"
"  await fetch('/api/system/reboot', {method: 'POST'}).catch(() => {});\n"
"  qs('stepLine').textContent = 'Rebooting device...';\n"
"});\n"
"pollStatus();\n"
"loadCrashReports();\n"
"loadBackupItems();\n"
"setInterval(pollStatus, 800);\n"
"</script>\n"
"</body>\n"
"</html>\n";

/* ---- Update triggering & space checks ---- */

static int check_tmp_free_space(const char *tmp_dir, uint64_t required_bytes, char *err, size_t err_sz) {
    struct statvfs sv;
    if (statvfs(tmp_dir, &sv) != 0) {
        snprintf(err, err_sz, "statvfs %s: %s", tmp_dir, strerror(errno));
        return -1;
    }
    uint64_t avail = (uint64_t)sv.f_bavail * (uint64_t)sv.f_frsize;
    if (avail < required_bytes) {
        snprintf(err, err_sz, "insufficient /tmp space (have %llu MiB, need %llu MiB)",
                 (unsigned long long)(avail >> 20), (unsigned long long)(required_bytes >> 20));
        return -1;
    }
    return 0;
}

static int launch_updater_apply(const server_cfg_t *cfg, const char *pkg_path,
                                char *err, size_t err_sz) {
    char updater_bin[560];
    snprintf(updater_bin, sizeof(updater_bin), "%s/mixpad_updater", cfg->recovery_dir);
    if (access(updater_bin, X_OK) != 0) {
        snprintf(err, err_sz, "updater missing or not executable");
        return -1;
    }

    pid_t pid = fork();
    if (pid < 0) {
        snprintf(err, err_sz, "fork updater: %s", strerror(errno));
        return -1;
    }
    if (pid == 0) {
        setsid();
        /* Double-fork so mixpad_updater reparents to init (no SIGCHLD_IGN needed). */
        pid_t gpid = fork();
        if (gpid != 0) _exit(gpid < 0 ? 1 : 0);

        int nfd = open("/dev/null", O_RDWR);
        if (nfd >= 0) {
            dup2(nfd, STDIN_FILENO);
            close(nfd);
        }
        int lfd = open("/tmp/mixpad_updater.log", O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
        if (lfd >= 0) {
            dup2(lfd, STDOUT_FILENO);
            dup2(lfd, STDERR_FILENO);
            if (lfd > STDERR_FILENO) close(lfd);
        }
        char *argv[10];
        int argc = 0;
        argv[argc++] = updater_bin;
        argv[argc++] = "apply";
        argv[argc++] = "--package";
        argv[argc++] = (char *)pkg_path;
        argv[argc++] = "--root";
        argv[argc++] = (char *)cfg->root_dir;
        argv[argc++] = "--status-file";
        argv[argc++] = (char *)cfg->status_path;
        if (cfg->no_services) argv[argc++] = "--no-services";
        argv[argc] = NULL;
        execv(updater_bin, argv);
        _exit(127);
    }
    int st = 0;
    while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
    return 0;
}

/* ---- Request parsing helpers ---- */

typedef struct {
    char method[16];
    char path[256];
    uint64_t content_length;
    int has_content_length;
    char content_type[256];
} http_req_hdr_t;

static const char *find_header_value(const char *hdrs, const char *name) {
    size_t nlen = strlen(name);
    const char *line = hdrs;
    while (*line) {
        const char *eol = strstr(line, "\r\n");
        if (!eol) break;
        if (eol == line) break;
        if ((size_t)(eol - line) > nlen && strncasecmp(line, name, nlen) == 0 && line[nlen] == ':') {
            const char *val = line + nlen + 1;
            while (*val == ' ' || *val == '\t') val++;
            return val;
        }
        line = eol + 2;
    }
    return NULL;
}

static void copy_header_line(const char *val, char *out, size_t out_sz) {
    if (!val) { out[0] = '\0'; return; }
    size_t i = 0;
    while (val[i] && val[i] != '\r' && val[i] != '\n' && i + 1 < out_sz) {
        out[i] = val[i];
        i++;
    }
    out[i] = '\0';
}

/* Buffered socket reader so leftover bytes after \r\n\r\n are fed straight into streaming body parsers. */
typedef struct {
    int fd;
    uint8_t buf[STREAM_BUF_SIZE];
    size_t pos;
    size_t len;
} sock_stream_t;

static ssize_t ss_read_chunk(sock_stream_t *ss, uint8_t *dst, size_t max_bytes) {
    if (ss->pos < ss->len) {
        size_t avail = ss->len - ss->pos;
        size_t take = avail < max_bytes ? avail : max_bytes;
        memcpy(dst, ss->buf + ss->pos, take);
        ss->pos += take;
        return (ssize_t)take;
    }
    for (;;) {
        ssize_t n = read(ss->fd, dst, max_bytes);
        if (n < 0 && errno == EINTR) continue;
        return n;
    }
}

static int read_http_headers(sock_stream_t *ss, http_req_hdr_t *req) {
    memset(req, 0, sizeof(*req));
    size_t hdr_end = 0;
    while (ss->len < sizeof(ss->buf) - 1) {
        ss->buf[ss->len] = '\0';
        char *found = strstr((char *)ss->buf, "\r\n\r\n");
        if (found) {
            hdr_end = (size_t)((uint8_t *)found - ss->buf) + 4;
            ss->pos = hdr_end;
            break;
        }
        ssize_t n = read(ss->fd, ss->buf + ss->len, sizeof(ss->buf) - 1 - ss->len);
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (n == 0) return -1;
        ss->len += (size_t)n;
        if (ss->len >= 16384) return -1; /* disallow oversized headers */
    }
    if (hdr_end == 0) return -1;

    char hdr_copy[16385];
    size_t copy_len = hdr_end < sizeof(hdr_copy) - 1 ? hdr_end : sizeof(hdr_copy) - 1;
    memcpy(hdr_copy, ss->buf, copy_len);
    hdr_copy[copy_len] = '\0';

    char *eol = strstr(hdr_copy, "\r\n");
    if (!eol) return -1;
    *eol = '\0';

    /* Request line: METHOD SP PATH SP HTTP/1.x */
    char *sp1 = strchr(hdr_copy, ' ');
    if (!sp1) return -1;
    *sp1 = '\0';
    char *sp2 = strchr(sp1 + 1, ' ');
    if (!sp2) return -1;
    *sp2 = '\0';

    if (strlen(hdr_copy) >= sizeof(req->method)) return -1;
    snprintf(req->method, sizeof(req->method), "%.15s", hdr_copy);
    char *q = strchr(sp1 + 1, '?');
    if (q) *q = '\0';
    if (strlen(sp1 + 1) >= sizeof(req->path)) return -1;
    snprintf(req->path, sizeof(req->path), "%.255s", sp1 + 1);

    const char *rest = eol + 2;
    const char *cl = find_header_value(rest, "Content-Length");
    if (cl) {
        char cl_buf[32];
        copy_header_line(cl, cl_buf, sizeof(cl_buf));
        if (parse_u64_dec(cl_buf, &req->content_length) != 0) return -1;
        req->has_content_length = 1;
    }
    copy_header_line(find_header_value(rest, "Content-Type"), req->content_type, sizeof(req->content_type));
    return 0;
}

/* ---- Streaming 64 KB multipart/raw package uploader ---- */

static int extract_boundary(const char *ct, char *out, size_t out_sz) {
    const char *b = strcasestr(ct, "boundary=");
    if (!b) return -1;
    b += 9;
    if (*b == '"') {
        b++;
        const char *end = strchr(b, '"');
        if (!end || (size_t)(end - b) >= out_sz) return -1;
        memcpy(out, b, (size_t)(end - b));
        out[end - b] = '\0';
    } else {
        size_t i = 0;
        while (b[i] && b[i] != ';' && b[i] != ' ' && b[i] != '\t' && i + 1 < out_sz) {
            out[i] = b[i];
            i++;
        }
        out[i] = '\0';
    }
    return out[0] ? 0 : -1;
}

static int write_exact_fd(int fd, const uint8_t *buf, size_t len) {
    size_t off = 0;
    while (off < len) {
        ssize_t nw = write(fd, buf + off, len - off);
        if (nw < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        off += (size_t)nw;
    }
    return 0;
}

static int stream_multipart_to_file(sock_stream_t *ss, uint64_t content_len,
                                    const char *boundary, const char *dest_path,
                                    char *err, size_t err_sz) {
    char start_delim[140];
    char mid_delim[144];
    int start_len = snprintf(start_delim, sizeof(start_delim), "--%s", boundary);
    int mid_len = snprintf(mid_delim, sizeof(mid_delim), "\r\n--%s", boundary);
    if (start_len <= 2 || mid_len <= 4) {
        snprintf(err, err_sz, "invalid multipart boundary");
        return -1;
    }

    int out_fd = open(dest_path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (out_fd < 0) {
        snprintf(err, err_sz, "create package file: %s", strerror(errno));
        return -1;
    }

    enum { ST_PREAMBLE = 0, ST_PART_HDR, ST_PART_BODY, ST_DRAIN } state = ST_PREAMBLE;
    uint8_t work[STREAM_BUF_SIZE + 512];
    size_t wlen = 0;
    uint64_t remaining = content_len;
    uint64_t file_bytes = 0;
    int got_file = 0;

    while (remaining > 0 || wlen > 0) {
        if (remaining > 0 && wlen < STREAM_BUF_SIZE) {
            size_t space = sizeof(work) - wlen - 1;
            size_t want = remaining < space ? (size_t)remaining : space;
            ssize_t nr = ss_read_chunk(ss, work + wlen, want);
            if (nr <= 0) {
                close(out_fd);
                unlink(dest_path);
                snprintf(err, err_sz, "unexpected EOF while reading upload");
                return -1;
            }
            wlen += (size_t)nr;
            remaining -= (uint64_t)nr;
        }

        if (state == ST_PREAMBLE) {
            work[wlen] = '\0';
            char *pos = strstr((char *)work, start_delim);
            if (!pos) {
                if (remaining == 0) break;
                size_t keep = (size_t)start_len;
                if (wlen > keep) {
                    memmove(work, work + wlen - keep, keep);
                    wlen = keep;
                }
                continue;
            }
            size_t skip = (size_t)((uint8_t *)pos - work) + (size_t)start_len;
            if (wlen < skip + 2) {
                if (remaining == 0) break;
                continue;
            }
            if (work[skip] == '-' && work[skip + 1] == '-') {
                state = ST_DRAIN;
                wlen = 0;
                continue;
            }
            if (work[skip] == '\r' && work[skip + 1] == '\n') skip += 2;
            else if (work[skip] == '\n') skip += 1;
            memmove(work, work + skip, wlen - skip);
            wlen -= skip;
            state = ST_PART_HDR;
        }

        if (state == ST_PART_HDR) {
            work[wlen] = '\0';
            char *hend = strstr((char *)work, "\r\n\r\n");
            if (!hend) {
                if (remaining == 0 || wlen > 8192) {
                    close(out_fd);
                    unlink(dest_path);
                    snprintf(err, err_sz, "malformed multipart headers");
                    return -1;
                }
                continue;
            }
            size_t hdr_bytes = (size_t)((uint8_t *)hend - work) + 4;
            int is_target_file = (!got_file &&
                                  (strcasestr((char *)work, "filename=") != NULL ||
                                   strcasestr((char *)work, "name=\"package\"") != NULL));
            memmove(work, work + hdr_bytes, wlen - hdr_bytes);
            wlen -= hdr_bytes;
            if (is_target_file) {
                got_file = 1;
                state = ST_PART_BODY;
            } else {
                state = ST_PREAMBLE;
            }
        }

        if (state == ST_PART_BODY) {
            /* Scan work[0..wlen] for mid_delim using memmem so NUL bytes inside tar.gz are preserved. */
            uint8_t *match = memmem(work, wlen, mid_delim, (size_t)mid_len);
            if (match) {
                size_t chunk_len = (size_t)(match - work);
                if (chunk_len > 0) {
                    if (write_exact_fd(out_fd, work, chunk_len) != 0) {
                        close(out_fd);
                        unlink(dest_path);
                        snprintf(err, err_sz, "write package file: %s", strerror(errno));
                        return -1;
                    }
                    file_bytes += (uint64_t)chunk_len;
                }
                size_t after = chunk_len + (size_t)mid_len;
                memmove(work, work + after, wlen - after);
                wlen -= after;
                state = ST_DRAIN;
                continue;
            }

            if (remaining == 0) {
                close(out_fd);
                unlink(dest_path);
                snprintf(err, err_sz, "missing closing multipart boundary");
                return -1;
            }

            size_t tail_keep = (size_t)mid_len - 1;
            if (wlen > tail_keep) {
                size_t flush_len = wlen - tail_keep;
                if (write_exact_fd(out_fd, work, flush_len) != 0) {
                    close(out_fd);
                    unlink(dest_path);
                    snprintf(err, err_sz, "write package file: %s", strerror(errno));
                    return -1;
                }
                file_bytes += (uint64_t)flush_len;
                memmove(work, work + flush_len, tail_keep);
                wlen = tail_keep;
            }
        }

        if (state == ST_DRAIN) {
            wlen = 0;
            if (remaining > 0) {
                size_t want = remaining < sizeof(work) ? (size_t)remaining : sizeof(work);
                ssize_t nr = ss_read_chunk(ss, work, want);
                if (nr <= 0) break;
                remaining -= (uint64_t)nr;
            }
        }
    }

    fsync(out_fd);
    close(out_fd);
    if (!got_file || file_bytes == 0) {
        unlink(dest_path);
        snprintf(err, err_sz, "uploaded form contains no package file");
        return -1;
    }
    return 0;
}

static int stream_raw_body_to_file(sock_stream_t *ss, uint64_t content_len,
                                   const char *dest_path, char *err, size_t err_sz) {
    int out_fd = open(dest_path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (out_fd < 0) {
        snprintf(err, err_sz, "create package file: %s", strerror(errno));
        return -1;
    }
    uint8_t buf[STREAM_BUF_SIZE];
    uint64_t rem = content_len;
    while (rem > 0) {
        size_t want = rem < sizeof(buf) ? (size_t)rem : sizeof(buf);
        ssize_t nr = ss_read_chunk(ss, buf, want);
        if (nr <= 0) {
            close(out_fd);
            unlink(dest_path);
            snprintf(err, err_sz, "truncated upload body");
            return -1;
        }
        if (write_exact_fd(out_fd, buf, (size_t)nr) != 0) {
            close(out_fd);
            unlink(dest_path);
            snprintf(err, err_sz, "write package file: %s", strerror(errno));
            return -1;
        }
        rem -= (uint64_t)nr;
    }
    fsync(out_fd);
    close(out_fd);
    return 0;
}

/* ---- URL fetch helper via immutable /rom/usr/bin/curl ---- */

static int validate_http_url(const char *url) {
    if (!url || (strncmp(url, "http://", 7) != 0 && strncmp(url, "https://", 8) != 0)) {
        return -1;
    }
    size_t len = strlen(url);
    if (len < 10 || len > 512) return -1;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)url[i];
        if (c <= 0x20 || c >= 0x7f) return -1;
    }
    return 0;
}

static int json_extract_string_field(const char *json, const char *key, char *out, size_t out_sz) {
    char pat[64];
    snprintf(pat, sizeof(pat), "\"%s\"", key);
    const char *p = strstr(json, pat);
    if (!p) return -1;
    p += strlen(pat);
    while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
    if (*p != ':') return -1;
    p++;
    while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
    if (*p != '"') return -1;
    p++;

    size_t j = 0;
    while (*p && *p != '"' && j + 1 < out_sz) {
        if (*p == '\\' && p[1]) {
            p++;
        }
        out[j++] = *p++;
    }
    if (*p != '"') return -1;
    out[j] = '\0';
    return 0;
}

static void url_decode_inplace(char *s) {
    char *dst = s;
    for (const char *src = s; *src; src++) {
        if (*src == '+') {
            *dst++ = ' ';
        } else if (*src == '%' && isxdigit((unsigned char)src[1]) && isxdigit((unsigned char)src[2])) {
            char hex[3] = { src[1], src[2], '\0' };
            unsigned int val = 0;
            for (int k = 0; k < 2; k++) {
                char c = hex[k];
                val <<= 4;
                if (c >= '0' && c <= '9') val |= (unsigned int)(c - '0');
                else if (c >= 'a' && c <= 'f') val |= (unsigned int)(c - 'a' + 10);
                else val |= (unsigned int)(c - 'A' + 10);
            }
            *dst++ = (char)val;
            src += 2;
        } else {
            *dst++ = *src;
        }
    }
    *dst = '\0';
}

static int resolve_relative_url(const char *base_url, const char *rel, char *out, size_t out_sz) {
    if (strncmp(rel, "http://", 7) == 0 || strncmp(rel, "https://", 8) == 0) {
        return snprintf(out, out_sz, "%s", rel) < (int)out_sz ? 0 : -1;
    }
    const char *scheme_end = strstr(base_url, "://");
    if (!scheme_end) return -1;
    const char *host_start = scheme_end + 3;
    const char *path_start = strchr(host_start, '/');

    if (rel[0] == '/') {
        if (path_start) {
            return snprintf(out, out_sz, "%.*s%s", (int)(path_start - base_url), base_url, rel) < (int)out_sz ? 0 : -1;
        }
        return snprintf(out, out_sz, "%s%s", base_url, rel) < (int)out_sz ? 0 : -1;
    }

    const char *last_slash = strrchr(base_url, '/');
    if (!last_slash || last_slash < host_start) {
        return snprintf(out, out_sz, "%s/%s", base_url, rel) < (int)out_sz ? 0 : -1;
    }
    return snprintf(out, out_sz, "%.*s%s", (int)(last_slash + 1 - base_url), base_url, rel) < (int)out_sz ? 0 : -1;
}

static int run_curl_download(const char *url, const char *dest_path, char *err, size_t err_sz) {
    const char *curl_bin = access("/rom/usr/bin/curl", X_OK) == 0 ? "/rom/usr/bin/curl" : "/usr/bin/curl";
    if (access(curl_bin, X_OK) != 0) {
        snprintf(err, err_sz, "curl binary not found");
        return -1;
    }

    char max_sz_str[32];
    snprintf(max_sz_str, sizeof(max_sz_str), "%llu", (unsigned long long)MAX_FETCH_BYTES);

    pid_t pid = fork();
    if (pid < 0) {
        snprintf(err, err_sz, "fork curl: %s", strerror(errno));
        return -1;
    }
    if (pid == 0) {
        int err_fd = open("/tmp/mixpad_curl.err", O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
        if (err_fd >= 0) {
            dup2(err_fd, STDERR_FILENO);
            if (err_fd > STDERR_FILENO) close(err_fd);
        }
        char *argv[16] = {
            (char *)curl_bin, "--fail", "--location", "--silent", "--show-error",
            "--connect-timeout", "10", "--max-filesize", max_sz_str,
            "--output", (char *)dest_path, (char *)url,
        };
        if (access(PKG_CA_BUNDLE, R_OK) == 0) {
            argv[12] = "--cacert";
            argv[13] = PKG_CA_BUNDLE;
        }
        execv(curl_bin, argv);
        _exit(127);
    }

    int st = 0;
    if (waitpid(pid, &st, 0) < 0 || !WIFEXITED(st) || WEXITSTATUS(st) != 0) {
        char curl_err[256];
        if (read_small_file("/tmp/mixpad_curl.err", curl_err, sizeof(curl_err)) > 0) {
            size_t l = strlen(curl_err);
            while (l > 0 && (curl_err[l - 1] == '\n' || curl_err[l - 1] == '\r')) curl_err[--l] = '\0';
            snprintf(err, err_sz, "curl failed: %s", curl_err);
        } else {
            snprintf(err, err_sz, "curl download failed");
        }
        unlink(dest_path);
        return -1;
    }
    return 0;
}

/* ---- HTTP handlers ---- */

/* Is an updater process running, and how much work has it done? The page shows a pulse only while this number moves, so
 * the pulse is the updater's own, not the page's. The activity is the updater's CPU time plus the bytes it has read and
 * written (the latter only where the kernel keeps them). Several updaters (a boot check next to an install) are summed. */
static void probe_updater(int *alive, unsigned long long *activity) {
    *alive = 0;
    *activity = 0;
    DIR *d = opendir("/proc");
    if (!d) return;
    struct dirent *de;
    while ((de = readdir(d)) != NULL) {
        if (de->d_name[0] < '0' || de->d_name[0] > '9') continue;
        char path[320], comm[64] = "";
        snprintf(path, sizeof(path), "/proc/%s/comm", de->d_name);
        if (read_small_file(path, comm, sizeof(comm)) < 0) continue;
        comm[strcspn(comm, "\n")] = '\0';
        if (strcmp(comm, "mixpad_updater") != 0) continue;
        *alive = 1;
        char stat_line[512] = "";
        snprintf(path, sizeof(path), "/proc/%s/stat", de->d_name);
        if (read_small_file(path, stat_line, sizeof(stat_line)) >= 0) {
            const char *rp = strrchr(stat_line, ')'); /* fields after the command name: state is field 3 */
            unsigned long long ut = 0, st = 0;
            if (rp && sscanf(rp + 1, " %*c %*d %*d %*d %*d %*d %*u %*u %*u %*u %*u %llu %llu", &ut, &st) == 2) {
                *activity += ut + st;
            }
        }
        char io[256] = "";
        snprintf(path, sizeof(path), "/proc/%s/io", de->d_name);
        if (read_small_file(path, io, sizeof(io)) >= 0) {
            unsigned long long rch = 0, wch = 0;
            const char *a = strstr(io, "rchar:");
            const char *b = strstr(io, "wchar:");
            if (a) rch = strtoull(a + 6, NULL, 10);
            if (b) wch = strtoull(b + 6, NULL, 10);
            *activity += rch + wch;
        }
    }
    closedir(d);
}

static void handle_get_status(int cfd, const server_cfg_t *cfg) {
    char status_raw[1024];
    int has_status = (read_small_file(cfg->status_path, status_raw, sizeof(status_raw)) > 0);

    char phase[64] = "idle";
    char step[256] = "";
    char error[384] = "";
    char version[96] = "";
    uint64_t progress = 0;

    if (has_status) {
        json_extract_string_field(status_raw, "phase", phase, sizeof(phase));
        json_extract_string_field(status_raw, "step", step, sizeof(step));
        json_extract_string_field(status_raw, "error", error, sizeof(error));
        json_extract_string_field(status_raw, "version", version, sizeof(version));
        const char *pp = strstr(status_raw, "\"progress\"");
        if (pp) {
            pp = strchr(pp, ':');
            if (pp) parse_u64_dec(pp + 1, &progress);
        }
    }

    char last_err_path[512];
    join_path(cfg->root_dir, "/orb_data/last_update_error.log", last_err_path, sizeof(last_err_path));
    char last_err_raw[384] = "";
    read_small_file(last_err_path, last_err_raw, sizeof(last_err_raw));

    char e_phase[96], e_step[320], e_err[448], e_last[448], e_ver[128];
    json_escape(phase, e_phase, sizeof(e_phase));
    json_escape(step, e_step, sizeof(e_step));
    json_escape(error, e_err, sizeof(e_err));
    json_escape(last_err_raw, e_last, sizeof(e_last));
    json_escape(version, e_ver, sizeof(e_ver));

    int up_alive = 0;
    unsigned long long up_activity = 0;
    probe_updater(&up_alive, &up_activity);

    char body[2048];
    int blen = snprintf(body, sizeof(body),
                        "{\n"
                        "  \"mode\": \"%s\",\n"
                        "  \"phase\": \"%s\",\n"
                        "  \"progress\": %llu,\n"
                        "  \"step\": \"%s\",\n"
                        "  \"error\": \"%s\",\n"
                        "  \"last_error_log\": \"%s\",\n"
                        "  \"version\": \"%s\",\n"
                        "  \"recovery_version\": \"%s\",\n"
                        "  \"updater_alive\": %s,\n"
                        "  \"updater_activity\": %llu,\n"
                        "  \"port_80_active\": %s\n"
                        "}\n",
                        cfg->recovery_mode ? "recovery" : "updating",
                        e_phase, (unsigned long long)progress, e_step, e_err, e_last,
                        e_ver, MIXPAD_VERSION, up_alive ? "true" : "false", up_activity,
                        (cfg->http_fd >= 0 ? "true" : "false"));
    if (blen > 0) {
        send_http_response(cfd, 200, "OK", "application/json", body, (size_t)blen);
    }
}

static void handle_post_upload(int cfd, sock_stream_t *ss, const http_req_hdr_t *req,
                               const server_cfg_t *cfg) {
    char err[256];
    if (proc_is_running("mixpad_updater")) {
        send_json_error(cfd, 409, "Conflict", "An update is already in progress.");
        return;
    }
    if (!req->has_content_length || req->content_length == 0) {
        send_json_error(cfd, 400, "Bad Request", "Missing or empty Content-Length.");
        return;
    }

    char tmp_dir[512];
    join_path(cfg->root_dir, "/tmp", tmp_dir, sizeof(tmp_dir));
    if (strcmp(cfg->root_dir, "/") != 0) {
        mkdir(tmp_dir, 0777);
    }
    if (check_tmp_free_space(tmp_dir, req->content_length + FREE_SPACE_SLACK, err, sizeof(err)) != 0) {
        send_json_error(cfd, 507, "Insufficient Storage", err);
        return;
    }

    char pkg_path[560];
    snprintf(pkg_path, sizeof(pkg_path), "%s/update.tar.gz", tmp_dir);

    char boundary[128];
    int rc;
    if (extract_boundary(req->content_type, boundary, sizeof(boundary)) == 0) {
        rc = stream_multipart_to_file(ss, req->content_length, boundary, pkg_path, err, sizeof(err));
    } else {
        rc = stream_raw_body_to_file(ss, req->content_length, pkg_path, err, sizeof(err));
    }
    if (rc != 0) {
        send_json_error(cfd, 400, "Bad Request", err);
        return;
    }

    pkg_manifest_t m;
    if (pkg_inspect_archive(pkg_path, &m, NULL, NULL, err, sizeof(err)) != 0) {
        unlink(pkg_path);
        send_json_error(cfd, 400, "Bad Request", err);
        return;
    }

    if (launch_updater_apply(cfg, pkg_path, err, sizeof(err)) != 0) {
        pkg_manifest_free(&m);
        send_json_error(cfd, 500, "Internal Server Error", err);
        return;
    }

    char e_ver[128], resp[320];
    json_escape(m.version, e_ver, sizeof(e_ver));
    int rlen = snprintf(resp, sizeof(resp),
                        "{\"ok\":true,\"phase\":\"verifying\",\"type\":\"%s\",\"version\":\"%s\"}\n",
                        m.type, e_ver);
    pkg_manifest_free(&m);
    if (rlen > 0) {
        send_http_response(cfd, 202, "Accepted", "application/json", resp, (size_t)rlen);
    }
}

static void handle_post_fetch(int cfd, sock_stream_t *ss, const http_req_hdr_t *req,
                              const server_cfg_t *cfg) {
    char err[256];
    if (proc_is_running("mixpad_updater")) {
        send_json_error(cfd, 409, "Conflict", "An update is already in progress.");
        return;
    }
    if (!req->has_content_length || req->content_length == 0 || req->content_length > 4096) {
        send_json_error(cfd, 400, "Bad Request", "Expected JSON or form body <= 4 KiB.");
        return;
    }

    char body[4097];
    size_t got = 0;
    while (got < req->content_length) {
        ssize_t n = ss_read_chunk(ss, (uint8_t *)body + got, req->content_length - got);
        if (n <= 0) {
            send_json_error(cfd, 400, "Bad Request", "Truncated request body.");
            return;
        }
        got += (size_t)n;
    }
    body[got] = '\0';

    char url[512] = "";
    if (json_extract_string_field(body, "url", url, sizeof(url)) != 0) {
        char *u = strstr(body, "url=");
        if (u) {
            u += 4;
            char *amp = strchr(u, '&');
            if (amp) *amp = '\0';
            snprintf(url, sizeof(url), "%s", u);
            url_decode_inplace(url);
        }
    }
    if (validate_http_url(url) != 0) {
        send_json_error(cfd, 400, "Bad Request", "Invalid http:// or https:// URL.");
        return;
    }

    char tmp_dir[512];
    join_path(cfg->root_dir, "/tmp", tmp_dir, sizeof(tmp_dir));
    if (strcmp(cfg->root_dir, "/") != 0) mkdir(tmp_dir, 0777);
    if (check_tmp_free_space(tmp_dir, MIN_FETCH_FREE_BYTES, err, sizeof(err)) != 0) {
        send_json_error(cfd, 507, "Insufficient Storage", err);
        return;
    }

    char probe_path[560], pkg_path[560];
    snprintf(probe_path, sizeof(probe_path), "%s/fetch_probe.tmp", tmp_dir);
    snprintf(pkg_path, sizeof(pkg_path), "%s/update.tar.gz", tmp_dir);

    if (run_curl_download(url, probe_path, err, sizeof(err)) != 0) {
        send_json_error(cfd, 502, "Bad Gateway", err);
        return;
    }

    uint8_t magic[2] = {0, 0};
    int pfd = open(probe_path, O_RDONLY | O_CLOEXEC);
    if (pfd < 0 || read(pfd, magic, 2) != 2) {
        if (pfd >= 0) close(pfd);
        unlink(probe_path);
        send_json_error(cfd, 400, "Bad Request", "Downloaded file is empty.");
        return;
    }
    close(pfd);

    if (magic[0] == 0x1fu && magic[1] == 0x8bu) {
        /* Direct .tar.gz archive */
        if (rename(probe_path, pkg_path) != 0) {
            unlink(probe_path);
            send_json_error(cfd, 500, "Internal Server Error", "Failed to stage downloaded package.");
            return;
        }
    } else {
        /* Treat as mixpad-update.json release descriptor */
        char desc[4096];
        if (read_small_file(probe_path, desc, sizeof(desc)) <= 0) {
            unlink(probe_path);
            send_json_error(cfd, 400, "Bad Request", "Invalid release descriptor.");
            return;
        }
        unlink(probe_path);

        char pkg_rel[512] = "";
        char exp_sha[80] = "";
        if (json_extract_string_field(desc, "package_url", pkg_rel, sizeof(pkg_rel)) != 0) {
            send_json_error(cfd, 400, "Bad Request", "Descriptor missing package_url.");
            return;
        }
        json_extract_string_field(desc, "package_sha256", exp_sha, sizeof(exp_sha));

        char resolved_url[600];
        if (resolve_relative_url(url, pkg_rel, resolved_url, sizeof(resolved_url)) != 0 ||
            validate_http_url(resolved_url) != 0) {
            send_json_error(cfd, 400, "Bad Request", "Invalid package_url in descriptor.");
            return;
        }
        if (run_curl_download(resolved_url, pkg_path, err, sizeof(err)) != 0) {
            send_json_error(cfd, 502, "Bad Gateway", err);
            return;
        }
        if (exp_sha[0]) {
            char actual_sha[SHA256_HEX_SIZE];
            if (sha256_file(pkg_path, actual_sha, NULL) != 0 || strcmp(actual_sha, exp_sha) != 0) {
                unlink(pkg_path);
                send_json_error(cfd, 400, "Bad Request", "Downloaded package SHA-256 does not match descriptor.");
                return;
            }
        }
    }

    pkg_manifest_t m;
    if (pkg_inspect_archive(pkg_path, &m, NULL, NULL, err, sizeof(err)) != 0) {
        unlink(pkg_path);
        send_json_error(cfd, 400, "Bad Request", err);
        return;
    }

    if (launch_updater_apply(cfg, pkg_path, err, sizeof(err)) != 0) {
        pkg_manifest_free(&m);
        send_json_error(cfd, 500, "Internal Server Error", err);
        return;
    }

    char e_ver[128], resp[320];
    json_escape(m.version, e_ver, sizeof(e_ver));
    int rlen = snprintf(resp, sizeof(resp),
                        "{\"ok\":true,\"phase\":\"verifying\",\"type\":\"%s\",\"version\":\"%s\"}\n",
                        m.type, e_ver);
    pkg_manifest_free(&m);
    if (rlen > 0) {
        send_http_response(cfd, 202, "Accepted", "application/json", resp, (size_t)rlen);
    }
}

/* ---- Boot guard, crash reports, factory reset (run through mixpad_updater) ---- */

/* Runs mixpad_updater with the given arguments and --root, capturing its standard output. Returns its
 * exit status, or -1 if it could not run. */
static int run_updater(const server_cfg_t *cfg, const char *const *args, char *out, size_t out_sz) {
    char updater_bin[560];
    snprintf(updater_bin, sizeof(updater_bin), "%s/mixpad_updater", cfg->recovery_dir);
    if (out && out_sz) out[0] = '\0';
    if (access(updater_bin, X_OK) != 0) return -1;
    int pipefd[2];
    if (pipe2(pipefd, O_CLOEXEC) != 0) return -1;
    pid_t pid = fork();
    if (pid < 0) {
        close(pipefd[0]);
        close(pipefd[1]);
        return -1;
    }
    if (pid == 0) {
        dup2(pipefd[1], STDOUT_FILENO);
        int nfd = open("/dev/null", O_RDWR);
        if (nfd >= 0) {
            dup2(nfd, STDIN_FILENO);
            dup2(nfd, STDERR_FILENO);
        }
        const char *argv[16];
        int argc = 0;
        argv[argc++] = updater_bin;
        for (int i = 0; args[i] && argc < 12; i++) argv[argc++] = args[i];
        argv[argc++] = "--root";
        argv[argc++] = cfg->root_dir;
        argv[argc] = NULL;
        execv(updater_bin, (char *const *)argv);
        _exit(127);
    }
    close(pipefd[1]);
    size_t len = 0;
    for (;;) {
        char tmp[4096];
        ssize_t n = read(pipefd[0], tmp, sizeof(tmp));
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        if (out && len + 1 < out_sz) {
            size_t take = (size_t)n < out_sz - 1 - len ? (size_t)n : out_sz - 1 - len;
            memcpy(out + len, tmp, take);
            len += take;
        }
    }
    close(pipefd[0]);
    if (out && out_sz) out[len] = '\0';
    int st = 0;
    while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
    return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}

static void schedule_reboot(const server_cfg_t *cfg) {
    if (cfg->no_services) return;
    pid_t p = fork();
    if (p == 0) {
        setsid();
        pid_t gp = fork();
        if (gp != 0) _exit(0);
        usleep(300000);
        sync();
        char *const argv[] = { "/sbin/reboot", NULL };
        execv("/sbin/reboot", argv);
        _exit(0);
    }
    if (p > 0) {
        int st = 0;
        while (waitpid(p, &st, 0) < 0 && errno == EINTR) {}
    }
}

/* Destructive requests must be JSON: a page on another site cannot send that cross-origin without a
 * CORS preflight, which this server never answers. */
static int require_json(int cfd, const http_req_hdr_t *req) {
    if (strncasecmp(req->content_type, "application/json", 16) == 0) return 0;
    send_json_error(cfd, 415, "Unsupported Media Type", "Send this request as application/json.");
    return -1;
}

static int read_small_body(int cfd, sock_stream_t *ss, const http_req_hdr_t *req, char *body, size_t body_sz) {
    body[0] = '\0';
    if (!req->has_content_length || req->content_length == 0) return 0;
    if (req->content_length >= body_sz) {
        send_json_error(cfd, 413, "Payload Too Large", "Request body too large.");
        return -1;
    }
    size_t got = 0;
    while (got < req->content_length) {
        ssize_t n = ss_read_chunk(ss, (uint8_t *)body + got, req->content_length - got);
        if (n <= 0) {
            send_json_error(cfd, 400, "Bad Request", "Truncated request body.");
            return -1;
        }
        got += (size_t)n;
    }
    body[got] = '\0';
    return 0;
}

/* `"key": true` in a small JSON object. */
static int json_bool_true(const char *json, const char *key) {
    char pat[64];
    snprintf(pat, sizeof(pat), "\"%s\"", key);
    const char *p = strstr(json, pat);
    if (!p) return 0;
    p += strlen(pat);
    while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
    if (*p != ':') return 0;
    p++;
    while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
    return strncmp(p, "true", 4) == 0;
}

static int valid_report_id(const char *id) {
    if (!id || !*id || strlen(id) >= 64) return 0;
    for (const char *p = id; *p; p++) {
        if (!((*p >= '0' && *p <= '9') || (*p >= 'a' && *p <= 'z') || *p == '-')) return 0;
    }
    return 1;
}

static void handle_crash_list(int cfd, const server_cfg_t *cfg) {
    static char out[32768];
    const char *args[] = { "crash", "list", "--json", NULL };
    if (run_updater(cfg, args, out, sizeof(out)) != 0 || out[0] != '{') {
        send_json_error(cfd, 500, "Internal Server Error", "Could not list the crash reports.");
        return;
    }
    send_http_response(cfd, 200, "OK", "application/json", out, strlen(out));
}

static void handle_crash_get(int cfd, const server_cfg_t *cfg, const char *id) {
    if (!valid_report_id(id)) {
        send_json_error(cfd, 400, "Bad Request", "Invalid report id.");
        return;
    }
    char rel[128], path[640];
    snprintf(rel, sizeof(rel), "/orb_data/crash/%s.txt.gz", id);
    join_path(cfg->root_dir, rel, path, sizeof(path));
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    struct stat st;
    if (fd < 0 || fstat(fd, &st) != 0 || st.st_size <= 0 || st.st_size > 4 * 1024 * 1024) {
        if (fd >= 0) close(fd);
        send_json_error(cfd, 404, "Not Found", "No such crash report.");
        return;
    }
    char *buf = malloc((size_t)st.st_size);
    size_t got = 0;
    while (buf && got < (size_t)st.st_size) {
        ssize_t n = read(fd, buf + got, (size_t)st.st_size - got);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        got += (size_t)n;
    }
    close(fd);
    if (!buf || got != (size_t)st.st_size) {
        free(buf);
        send_json_error(cfd, 500, "Internal Server Error", "Could not read the crash report.");
        return;
    }
    char filename[96];
    snprintf(filename, sizeof(filename), "mixpad-crash-%s.txt.gz", id);
    send_http_download(cfd, "application/gzip", filename, buf, got);
    free(buf);
}

static void handle_crash_delete(int cfd, const server_cfg_t *cfg, const char *id) {
    const char *args_all[] = { "crash", "delete", "--all", NULL };
    const char *args_one[] = { "crash", "delete", id, NULL };
    if (id && !valid_report_id(id)) {
        send_json_error(cfd, 400, "Bad Request", "Invalid report id.");
        return;
    }
    int rc = run_updater(cfg, id ? args_one : args_all, NULL, 0);
    if (rc == 1 && id) {
        send_json_error(cfd, 404, "Not Found", "No such crash report.");
    } else if (rc != 0) {
        send_json_error(cfd, 500, "Internal Server Error", "Could not delete the crash report.");
    } else {
        send_http_response(cfd, 200, "OK", "application/json", "{\"ok\":true}\n", 12);
    }
}

typedef struct {
    char *data;
    size_t len, cap;
} textbuf_t;

static void tb_add(textbuf_t *tb, const char *s, size_t n) {
    if (tb->len + n + 1 > tb->cap) {
        size_t cap = tb->cap ? tb->cap : 65536;
        while (tb->len + n + 1 > cap) cap *= 2;
        char *nd = realloc(tb->data, cap);
        if (!nd) return;
        tb->data = nd;
        tb->cap = cap;
    }
    memcpy(tb->data + tb->len, s, n);
    tb->len += n;
    tb->data[tb->len] = '\0';
}

static void tb_printf(textbuf_t *tb, const char *fmt, ...) {
    char line[1024];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(line, sizeof(line), fmt, ap);
    va_end(ap);
    if (n > 0) tb_add(tb, line, strlen(line));
}

static void tb_file(textbuf_t *tb, const char *root_dir, const char *abs_path, const char *missing) {
    char path[512], buf[4096];
    join_path(root_dir, abs_path, path, sizeof(path));
    int n = read_small_file(path, buf, sizeof(buf));
    if (n > 0) {
        tb_add(tb, buf, (size_t)n);
        if (buf[n - 1] != '\n') tb_add(tb, "\n", 1);
    } else {
        tb_printf(tb, "%s\n", missing);
    }
}

/* The guard's state, the last error, the versions and the newest crash report, as one text file. */
static void handle_diagnostics(int cfd, const server_cfg_t *cfg) {
    textbuf_t tb = { 0 };
    static char out[32768];
    time_t now = time(NULL);
    struct tm tm;
    gmtime_r(&now, &tm);
    char date[40];
    strftime(date, sizeof(date), "%Y-%m-%d %H:%M:%S UTC", &tm);
    tb_printf(&tb, "MixPad D1 diagnostics, %s\nRecovery suite: %s\n", date, MIXPAD_VERSION);

    char manifest_path[512];
    join_path(cfg->root_dir, "/userdata/update-manifest.json", manifest_path, sizeof(manifest_path));
    char manifest[8192], release[96] = "unknown";
    if (read_small_file(manifest_path, manifest, sizeof(manifest)) > 0) {
        json_extract_string_field(manifest, "version", release, sizeof(release));
    }
    tb_printf(&tb, "Installed release: %s\n", release);

    const char *status_args[] = { "boot", "status", NULL };
    run_updater(cfg, status_args, out, sizeof(out));
    tb_printf(&tb, "\n== Boot guard ==\n");
    tb_add(&tb, out, strlen(out));

    tb_printf(&tb, "\n== Last recovery reason or update error (/orb_data/last_update_error.log) ==\n");
    tb_file(&tb, cfg->root_dir, "/orb_data/last_update_error.log", "(none)");

    const char *list_args[] = { "crash", "list", "--json", NULL };
    run_updater(cfg, list_args, out, sizeof(out));
    char newest[64] = "";
    const char *p = strstr(out, "\"reports\":[{\"id\":\"");
    if (p) {
        p += strlen("\"reports\":[{\"id\":\"");
        size_t n = strcspn(p, "\"");
        if (n < sizeof(newest)) {
            memcpy(newest, p, n);
            newest[n] = '\0';
        }
    }
    if (valid_report_id(newest)) {
        tb_printf(&tb, "\n== Newest crash report (%s) ==\n", newest);
        char rel[128], path[640];
        snprintf(rel, sizeof(rel), "/orb_data/crash/%s.txt.gz", newest);
        join_path(cfg->root_dir, rel, path, sizeof(path));
        gzFile gz = gzopen(path, "rb");
        if (gz) {
            char buf[16384];
            int n;
            size_t total = 0;
            while ((n = gzread(gz, buf, sizeof(buf))) > 0 && total < 2u * 1024u * 1024u) {
                tb_add(&tb, buf, (size_t)n);
                total += (size_t)n;
            }
            gzclose(gz);
        } else {
            tb_printf(&tb, "(could not be read)\n");
        }
    } else {
        tb_printf(&tb, "\n== Crash reports ==\n(none)\n");
    }

    if (!tb.data) {
        send_json_error(cfd, 500, "Internal Server Error", "Out of memory.");
        return;
    }
    send_http_download(cfd, "text/plain; charset=utf-8", "mixpad-diagnostics.txt", tb.data, tb.len);
    free(tb.data);
}

static void handle_boot_retry(int cfd, const http_req_hdr_t *req, const server_cfg_t *cfg) {
    if (require_json(cfd, req) != 0) return;
    const char *args[] = { "boot", "retry", NULL };
    if (run_updater(cfg, args, NULL, 0) != 0) {
        send_json_error(cfd, 500, "Internal Server Error", "Could not prepare the normal start.");
        return;
    }
    send_http_response(cfd, 200, "OK", "application/json", "{\"ok\":true}\n", 12);
    schedule_reboot(cfg);
}

static void handle_factory_reset(int cfd, sock_stream_t *ss, const http_req_hdr_t *req, const server_cfg_t *cfg) {
    if (require_json(cfd, req) != 0) return;
    if (proc_is_running("mixpad_updater")) {
        send_json_error(cfd, 409, "Conflict", "An update is in progress.");
        return;
    }
    char body[1024];
    if (read_small_body(cfd, ss, req, body, sizeof(body)) != 0) return;
    int keep_wifi = json_bool_true(body, "keep_wifi");
    const char *args_keep[] = { "factory-reset", "--request", "--source", "recovery", "--keep-wifi", NULL };
    const char *args_erase[] = { "factory-reset", "--request", "--source", "recovery", NULL };
    if (run_updater(cfg, keep_wifi ? args_keep : args_erase, NULL, 0) != 0) {
        send_json_error(cfd, 500, "Internal Server Error", "Could not record the factory reset.");
        return;
    }
    const char *resp = keep_wifi ? "{\"ok\":true,\"keep_wifi\":true}\n" : "{\"ok\":true,\"keep_wifi\":false}\n";
    send_http_response(cfd, 202, "Accepted", "application/json", resp, strlen(resp));
    schedule_reboot(cfg);
}

/* ---- Settings backup and restore (mixpad_updater backup|restore, backup.c) ---- */

#define BACKUP_KEEP_SEC     600            /* a backup nobody downloads goes: /tmp is RAM */
#define RESTORE_KEEP_SEC    1800
#define RESTORE_UPLOAD_MAX  (32ULL << 20)  /* compressed; it unpacks to 16 MB at most */

/* One backup and one uploaded restore at a time. */
static struct {
    char file[600], name[160];
    time_t made;
    char upload[600];
    time_t uploaded;
} g_backup;

static void drop_stale_backups(void) {
    time_t now = time(NULL);
    if (g_backup.file[0] && now - g_backup.made > BACKUP_KEEP_SEC) {
        unlink(g_backup.file);
        g_backup.file[0] = g_backup.name[0] = '\0';
    }
    if (g_backup.upload[0] && now - g_backup.uploaded > RESTORE_KEEP_SEC) {
        unlink(g_backup.upload);
        g_backup.upload[0] = '\0';
    }
}

/* The reason a failed mixpad_updater command printed ("error=..."), or the fallback. */
static void updater_error(const char *out, const char *fallback, char *dst, size_t dst_sz) {
    const char *p = strstr(out, "error=");
    if (p && (p == out || p[-1] == '\n')) {
        p += 6;
        size_t n = strcspn(p, "\n");
        if (n >= dst_sz) n = dst_sz - 1;
        memcpy(dst, p, n);
        dst[n] = '\0';
        if (n) return;
    }
    snprintf(dst, dst_sz, "%s", fallback);
}

/* {"items": ["ui", ...], "reset_first": bool} into "ui,..." (ids checked: a-z and _). */
static int parse_items_body(const char *body, char *csv, size_t csv_sz, int *reset_first) {
    pkg_json_cursor_t c = { body, body + strlen(body) };
    csv[0] = '\0';
    if (reset_first) *reset_first = 0;
    if (pkg_json_consume(&c, '{') != 0) return -1;
    int first = 1;
    for (;;) {
        pkg_json_skip_ws(&c);
        if (c.p < c.end && *c.p == '}') break;
        if (!first && pkg_json_consume(&c, ',') != 0) return -1;
        first = 0;
        char key[32];
        if (pkg_json_string(&c, key, sizeof(key)) != 0 || pkg_json_consume(&c, ':') != 0) return -1;
        if (strcmp(key, "items") == 0) {
            if (pkg_json_consume(&c, '[') != 0) return -1;
            pkg_json_skip_ws(&c);
            if (c.p < c.end && *c.p == ']') {
                c.p++;
                continue;
            }
            for (;;) {
                char id[32];
                if (pkg_json_string(&c, id, sizeof(id)) != 0 || !id[0]) return -1;
                for (const char *q = id; *q; q++) {
                    if (!((*q >= 'a' && *q <= 'z') || *q == '_')) return -1;
                }
                size_t len = strlen(csv);
                if (len + strlen(id) + 2 >= csv_sz) return -1;
                snprintf(csv + len, csv_sz - len, "%s%s", len ? "," : "", id);
                pkg_json_skip_ws(&c);
                if (c.p < c.end && *c.p == ',') {
                    c.p++;
                    continue;
                }
                if (pkg_json_consume(&c, ']') != 0) return -1;
                break;
            }
        } else if (strcmp(key, "reset_first") == 0) {
            pkg_json_skip_ws(&c);
            if (c.end - c.p >= 4 && memcmp(c.p, "true", 4) == 0) {
                c.p += 4;
                if (reset_first) *reset_first = 1;
            } else if (c.end - c.p >= 5 && memcmp(c.p, "false", 5) == 0) {
                c.p += 5;
            } else {
                return -1;
            }
        } else if (pkg_json_skip_value(&c) != 0) {
            return -1;
        }
    }
    return csv[0] ? 0 : -1;
}

static void handle_backup_items(int cfd, const server_cfg_t *cfg) {
    static char out[8192];
    const char *args[] = { "backup", "--list", "--json", NULL };
    if (run_updater(cfg, args, out, sizeof(out)) != 0 || out[0] != '{') {
        send_json_error(cfd, 503, "Service Unavailable", "The backup items cannot be listed.");
        return;
    }
    send_http_response(cfd, 200, "OK", "application/json", out, strlen(out));
}

static void handle_backup_create(int cfd, sock_stream_t *ss, const http_req_hdr_t *req, const server_cfg_t *cfg) {
    if (require_json(cfd, req) != 0) return;
    char body[4096], items[512];
    if (read_small_body(cfd, ss, req, body, sizeof(body)) != 0) return;
    if (parse_items_body(body, items, sizeof(items), NULL) != 0) {
        send_json_error(cfd, 400, "Bad Request", "Choose at least one item.");
        return;
    }
    drop_stale_backups();
    if (g_backup.file[0]) unlink(g_backup.file);
    g_backup.file[0] = g_backup.name[0] = '\0';
    char dir[512], file[600];
    join_path(cfg->root_dir, "/tmp/mixpad-backup", dir, sizeof(dir));
    mkdir(dir, 0700);
    snprintf(file, sizeof(file), "%s/backup.tar.gz", dir);
    static char out[4096];
    const char *args[] = { "backup", "--create", "--items", items, "--out", file, NULL };
    int rc = run_updater(cfg, args, out, sizeof(out));
    char name[160] = "", err[256];
    const char *p = strstr(out, "\"name\":\"");
    if (p) {
        p += 8;
        size_t n = strcspn(p, "\"");
        if (n < sizeof(name)) {
            memcpy(name, p, n);
            name[n] = '\0';
        }
    }
    int name_ok = strncmp(name, "mixpad-backup-", 14) == 0 && strlen(name) > 21;
    for (const char *q = name; *q; q++) {
        if (!((*q >= 'a' && *q <= 'z') || (*q >= 'A' && *q <= 'Z') || (*q >= '0' && *q <= '9') || *q == '-' || *q == '.')) {
            name_ok = 0;
        }
    }
    if (rc != 0 || !name_ok) {
        unlink(file);
        updater_error(out, "The backup could not be made.", err, sizeof(err));
        send_json_error(cfd, rc > 0 ? 400 : 503, rc > 0 ? "Bad Request" : "Service Unavailable", err);
        return;
    }
    snprintf(g_backup.file, sizeof(g_backup.file), "%s", file);
    snprintf(g_backup.name, sizeof(g_backup.name), "%s", name);
    g_backup.made = time(NULL);
    char resp[512];
    int len = snprintf(resp, sizeof(resp), "{\"ok\":true,\"name\":\"%s\",\"download\":\"/api/backup/%s\"}\n", name, name);
    send_http_response(cfd, 200, "OK", "application/json", resp, (size_t)len);
}

static void handle_backup_download(int cfd, const char *name) {
    drop_stale_backups();
    if (!g_backup.file[0] || strcmp(name, g_backup.name) != 0) {
        send_json_error(cfd, 404, "Not Found", "No such backup: make it again.");
        return;
    }
    int fd = open(g_backup.file, O_RDONLY | O_CLOEXEC);
    struct stat st;
    char *buf = NULL;
    size_t got = 0;
    if (fd >= 0 && fstat(fd, &st) == 0 && st.st_size > 0 && st.st_size <= (off_t)RESTORE_UPLOAD_MAX &&
        (buf = malloc((size_t)st.st_size)) != NULL) {
        while (got < (size_t)st.st_size) {
            ssize_t n = read(fd, buf + got, (size_t)st.st_size - got);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) break;
            got += (size_t)n;
        }
    }
    if (fd >= 0) close(fd);
    /* Once: the archive holds secrets, and /tmp is RAM. */
    unlink(g_backup.file);
    char filename[160];
    snprintf(filename, sizeof(filename), "%s", g_backup.name);
    g_backup.file[0] = g_backup.name[0] = '\0';
    if (!buf || got == 0) {
        free(buf);
        send_json_error(cfd, 404, "Not Found", "No such backup: make it again.");
        return;
    }
    send_http_download(cfd, "application/gzip", filename, buf, got);
    free(buf);
}

static void handle_restore_inspect(int cfd, sock_stream_t *ss, const http_req_hdr_t *req, const server_cfg_t *cfg) {
    char err[256];
    if (!req->has_content_length || req->content_length == 0) {
        send_json_error(cfd, 400, "Bad Request", "No backup file received.");
        return;
    }
    if (req->content_length > RESTORE_UPLOAD_MAX) {
        send_json_error(cfd, 413, "Payload Too Large", "This file is too large to be a backup.");
        return;
    }
    char tmp_dir[512];
    join_path(cfg->root_dir, "/tmp", tmp_dir, sizeof(tmp_dir));
    if (check_tmp_free_space(tmp_dir, req->content_length + FREE_SPACE_SLACK, err, sizeof(err)) != 0) {
        send_json_error(cfd, 507, "Insufficient Storage", err);
        return;
    }
    drop_stale_backups();
    if (g_backup.upload[0]) unlink(g_backup.upload);
    g_backup.upload[0] = '\0';
    char dir[512], file[600];
    join_path(cfg->root_dir, "/tmp/mixpad-restore", dir, sizeof(dir));
    mkdir(dir, 0700);
    snprintf(file, sizeof(file), "%s/upload.tar.gz", dir);
    if (stream_raw_body_to_file(ss, req->content_length, file, err, sizeof(err)) != 0) {
        send_json_error(cfd, 400, "Bad Request", err);
        return;
    }
    static char out[16384];
    const char *args[] = { "restore", "--inspect", file, "--json", NULL };
    int rc = run_updater(cfg, args, out, sizeof(out));
    if (rc != 0 || out[0] != '{') {
        unlink(file);
        updater_error(out, "This is not a MixPad backup.", err, sizeof(err));
        send_json_error(cfd, rc > 0 ? 400 : 503, rc > 0 ? "Bad Request" : "Service Unavailable", err);
        return;
    }
    snprintf(g_backup.upload, sizeof(g_backup.upload), "%s", file);
    g_backup.uploaded = time(NULL);
    send_http_response(cfd, 200, "OK", "application/json", out, strlen(out));
}

static void handle_restore(int cfd, sock_stream_t *ss, const http_req_hdr_t *req, const server_cfg_t *cfg) {
    if (require_json(cfd, req) != 0) return;
    if (proc_is_running("mixpad_updater")) {
        send_json_error(cfd, 409, "Conflict", "An update is in progress.");
        return;
    }
    char body[4096], items[512];
    int reset_first = 0;
    if (read_small_body(cfd, ss, req, body, sizeof(body)) != 0) return;
    if (parse_items_body(body, items, sizeof(items), &reset_first) != 0) {
        send_json_error(cfd, 400, "Bad Request", "Choose at least one item.");
        return;
    }
    drop_stale_backups();
    if (!g_backup.upload[0]) {
        send_json_error(cfd, 409, "Conflict", "Upload the backup file first.");
        return;
    }
    static char out[4096];
    const char *with_reset[] = { "restore", "--request", "--archive", g_backup.upload, "--items", items,
                                 "--source", "recovery", "--reset-first", NULL };
    const char *without[] = { "restore", "--request", "--archive", g_backup.upload, "--items", items,
                              "--source", "recovery", NULL };
    int rc = run_updater(cfg, reset_first ? with_reset : without, out, sizeof(out));
    if (rc != 0) {
        char err[256];
        updater_error(out, "The restore could not be prepared.", err, sizeof(err));
        send_json_error(cfd, rc > 0 ? 400 : 503, rc > 0 ? "Bad Request" : "Service Unavailable", err);
        return;
    }
    unlink(g_backup.upload); /* staged in /userdata now */
    g_backup.upload[0] = '\0';
    const char *resp = "{\"ok\":true,\"rebooting\":true}\n";
    send_http_response(cfd, 202, "Accepted", "application/json", resp, strlen(resp));
    schedule_reboot(cfg);
}

static void handle_client(int cfd, server_cfg_t *cfg) {
    struct timeval tv = { .tv_sec = 30, .tv_usec = 0 };
    setsockopt(cfd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(cfd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    sock_stream_t ss;
    memset(&ss, 0, sizeof(ss));
    ss.fd = cfd;

    http_req_hdr_t req;
    if (read_http_headers(&ss, &req) != 0) {
        return;
    }

    if (strcmp(req.method, "GET") == 0 && (strcmp(req.path, "/") == 0 || strcmp(req.path, "/index.html") == 0)) {
        send_http_response(cfd, 200, "OK", "text/html; charset=utf-8",
                           RECOVERY_HTML, sizeof(RECOVERY_HTML) - 1);
    } else if (strcmp(req.method, "GET") == 0 && strcmp(req.path, "/api/update/status") == 0) {
        handle_get_status(cfd, cfg);
    } else if (strcmp(req.method, "GET") == 0 &&
               (strcmp(req.path, "/healthz") == 0 || strcmp(req.path, "/api/health") == 0)) {
        /* Distinguish recovery UI from normal mixpad_webd (recovery returns 503 on health probes). */
        send_http_response(cfd, 503, "Service Unavailable", "application/json",
                           "{\"status\":\"recovery\"}\n", 22);
    } else if (strcmp(req.method, "POST") == 0 && strcmp(req.path, "/api/update/upload") == 0) {
        handle_post_upload(cfd, &ss, &req, cfg);
    } else if (strcmp(req.method, "POST") == 0 &&
               (strcmp(req.path, "/api/update/fetch") == 0 || strcmp(req.path, "/api/update/url") == 0)) {
        handle_post_fetch(cfd, &ss, &req, cfg);
    } else if (strcmp(req.method, "POST") == 0 && strcmp(req.path, "/api/system/reboot") == 0) {
        send_http_response(cfd, 200, "OK", "application/json", "{\"ok\":true}\n", 12);
        schedule_reboot(cfg);
    } else if (strcmp(req.method, "GET") == 0 && strcmp(req.path, "/api/crash-reports") == 0) {
        handle_crash_list(cfd, cfg);
    } else if (strcmp(req.method, "GET") == 0 && strncmp(req.path, "/api/crash-reports/", 19) == 0) {
        handle_crash_get(cfd, cfg, req.path + 19);
    } else if (strcmp(req.method, "DELETE") == 0 && strcmp(req.path, "/api/crash-reports") == 0) {
        handle_crash_delete(cfd, cfg, NULL);
    } else if (strcmp(req.method, "DELETE") == 0 && strncmp(req.path, "/api/crash-reports/", 19) == 0) {
        handle_crash_delete(cfd, cfg, req.path + 19);
    } else if (strcmp(req.method, "GET") == 0 && strcmp(req.path, "/api/diagnostics") == 0) {
        handle_diagnostics(cfd, cfg);
    } else if (strcmp(req.method, "POST") == 0 && strcmp(req.path, "/api/boot/retry") == 0) {
        handle_boot_retry(cfd, &req, cfg);
    } else if (strcmp(req.method, "POST") == 0 && strcmp(req.path, "/api/system/factory-reset") == 0) {
        handle_factory_reset(cfd, &ss, &req, cfg);
    } else if (strcmp(req.method, "GET") == 0 && strcmp(req.path, "/api/backup/items") == 0) {
        handle_backup_items(cfd, cfg);
    } else if (strcmp(req.method, "POST") == 0 && strcmp(req.path, "/api/backup") == 0) {
        handle_backup_create(cfd, &ss, &req, cfg);
    } else if (strcmp(req.method, "GET") == 0 && strncmp(req.path, "/api/backup/", 12) == 0) {
        handle_backup_download(cfd, req.path + 12);
    } else if (strcmp(req.method, "POST") == 0 && strcmp(req.path, "/api/restore/inspect") == 0) {
        handle_restore_inspect(cfd, &ss, &req, cfg);
    } else if (strcmp(req.method, "POST") == 0 && strcmp(req.path, "/api/restore") == 0) {
        handle_restore(cfd, &ss, &req, cfg);
    } else {
        send_json_error(cfd, 404, "Not Found", "Endpoint not found.");
    }
}

/* ---- Socket setup ---- */

static int bind_listen_port(int port) {
    if (port <= 0 || port > 65535) return -1;
    int fd = socket(AF_INET, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    if (fd < 0) return -1;

    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    addr.sin_addr.s_addr = htonl(INADDR_ANY);

    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0 || listen(fd, 16) != 0) {
        close(fd);
        return -1;
    }
    return fd;
}

static void print_usage(const char *prog) {
    fprintf(stderr,
            "Usage: %s [options]\n"
            "  --version               Print version and exit\n"
            "  --recovery              Run in Recovery Mode (default)\n"
            "  --updating              Run in active Updating monitor mode\n"
            "  --status-file PATH      Status JSON path (default %s)\n"
            "  --port N                Primary recovery HTTP port (default %d)\n"
            "  --http-port N           Secondary HTTP port when free (default %d; 0 disables)\n"
            "  --root DIR              Filesystem root override (default /)\n"
            "  --no-services           Skip device reboot/service actions (for testing)\n",
            prog, DEFAULT_STATUS_FILE, DEFAULT_PRIMARY_PORT, DEFAULT_HTTP_PORT);
}

int main(int argc, char **argv) {
    server_cfg_t cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.recovery_mode = 1;
    cfg.primary_port = DEFAULT_PRIMARY_PORT;
    cfg.http_port = DEFAULT_HTTP_PORT;
    cfg.root_dir = "/";
    cfg.status_path = DEFAULT_STATUS_FILE;
    cfg.primary_fd = -1;
    cfg.http_fd = -1;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--version") == 0) {
            printf("mixpad_recovery_web %s\n", MIXPAD_VERSION);
            return 0;
        } else if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            print_usage(argv[0]);
            return 0;
        } else if (strcmp(argv[i], "--recovery") == 0) {
            cfg.recovery_mode = 1;
        } else if (strcmp(argv[i], "--updating") == 0) {
            cfg.recovery_mode = 0;
        } else if (strcmp(argv[i], "--no-services") == 0) {
            cfg.no_services = 1;
        } else if (strcmp(argv[i], "--status-file") == 0 && i + 1 < argc) {
            cfg.status_path = argv[++i];
        } else if (strcmp(argv[i], "--root") == 0 && i + 1 < argc) {
            cfg.root_dir = argv[++i];
        } else if (strcmp(argv[i], "--port") == 0 && i + 1 < argc) {
            uint64_t v = 0;
            if (parse_u64_dec(argv[++i], &v) != 0 || v > 65535) return 2;
            cfg.primary_port = (int)v;
        } else if (strcmp(argv[i], "--http-port") == 0 && i + 1 < argc) {
            uint64_t v = 0;
            if (parse_u64_dec(argv[++i], &v) != 0 || v > 65535) return 2;
            cfg.http_port = (int)v;
        } else {
            fprintf(stderr, "Unknown option: %s\n", argv[i]);
            print_usage(argv[0]);
            return 2;
        }
    }

    resolve_recovery_dir(&cfg);

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_term;
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);
    sa.sa_handler = on_usr1;
    sigaction(SIGUSR1, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    cfg.primary_fd = bind_listen_port(cfg.primary_port);
    if (cfg.primary_fd < 0) {
        fprintf(stderr, "Failed to bind primary recovery port %d: %s\n",
                cfg.primary_port, strerror(errno));
        return 1;
    }

    if (cfg.http_port > 0 && !proc_is_running("mixpad_portal")) {
        cfg.http_fd = bind_listen_port(cfg.http_port);
        /* Failing to bind :80 is non-fatal (:8080 remains bound). */
    }

    while (g_running) {
        if (g_drop_http80 && cfg.http_fd >= 0) {
            close(cfg.http_fd);
            cfg.http_fd = -1;
            g_drop_http80 = 0;
        }

        struct pollfd pfds[2];
        nfds_t nfds = 0;
        pfds[nfds].fd = cfg.primary_fd;
        pfds[nfds].events = POLLIN;
        nfds++;
        if (cfg.http_fd >= 0) {
            pfds[nfds].fd = cfg.http_fd;
            pfds[nfds].events = POLLIN;
            nfds++;
        }

        int pr = poll(pfds, nfds, 500);
        if (pr <= 0) {
            /* Also yield :80 automatically if mixpad_portal starts in AP failover mode */
            if (cfg.http_fd >= 0 && proc_is_running("mixpad_portal")) {
                close(cfg.http_fd);
                cfg.http_fd = -1;
            }
            continue;
        }

        for (nfds_t i = 0; i < nfds; i++) {
            if (!(pfds[i].revents & POLLIN)) continue;
            for (;;) {
                int cfd = accept(pfds[i].fd, NULL, NULL);
                if (cfd < 0) {
                    if (errno == EAGAIN || errno == EWOULDBLOCK) break;
                    if (errno == EINTR) continue;
                    break;
                }
                int fl = fcntl(cfd, F_GETFL, 0);
                if (fl >= 0) fcntl(cfd, F_SETFL, fl & ~O_NONBLOCK);
                handle_client(cfd, &cfg);
                close(cfd);
            }
        }
    }

    if (cfg.http_fd >= 0) close(cfg.http_fd);
    if (cfg.primary_fd >= 0) close(cfg.primary_fd);
    return 0;
}
