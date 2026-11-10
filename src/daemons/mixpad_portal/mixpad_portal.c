/*
 * mixpad_portal.c - Ultra-Lightweight Wi-Fi Captive Portal for Orvibo MixPad D1
 *
 * Capabilities:
 * 1. Zero external dependencies: pure standard C (POSIX sockets, poll).
 * 2. Captive Portal Interception:
 *    - Redirects OS probe endpoints (/generate_204, /hotspot-detect.html,
 *      /connecttest.txt, /canonical.html, etc.) to http://10.201.126.1/
 * 3. Mobile Web Interface:
 *    - Responsive dark-mode HTML/CSS UI for smartphones/browsers.
 *    - Wi-Fi network scanner (/api/scan) and custom SSID input.
 *    - Password entry with show/hide toggle.
 * 4. Wi-Fi Provisioning (/api/connect):
 *    - Updates /userdata/cfg/wpa_supplicant.conf.
 *    - Plays feedback audio chime (Halo Reach / TTS chime).
 *    - Hands off connection to /oem/wifi_failover.sh sta.
 *
 * Build:
 *    $(CC) $(CFLAGS) -o mixpad_portal mixpad_portal.c
 */

#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <poll.h>
#include <signal.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <sys/wait.h>
#include <syslog.h>

#define PORT 80
#define BUFFER_SIZE 4096
#define MAX_SSID_LEN 64
#define MAX_PASS_LEN 128

static volatile int g_running = 1;
static int g_syslog_opened = 0;

static void sig_handler(int sig) {
    (void)sig;
    g_running = 0;
}

static void log_kmsg(const char *msg) {
    if (!g_syslog_opened) {
        openlog("mixpad_portal", LOG_PID | LOG_NDELAY, LOG_DAEMON);
        g_syslog_opened = 1;
    }
    int prio = LOG_INFO;
    if (strcasestr(msg, "failed") || strcasestr(msg, "error")) {
        prio = LOG_ERR;
    } else if (strcasestr(msg, "warn") || strcasestr(msg, "invalid")) {
        prio = LOG_WARNING;
    } else if (strcasestr(msg, "started") || strcasestr(msg, "shutting down") || strcasestr(msg, "provision")) {
        prio = LOG_NOTICE;
    }
    syslog(prio, "%s", msg);
    printf("[mixpad_portal] %s\n", msg);
}

static void play_sound(const char *path) {
    if (access(path, R_OK) != 0) return;
    pid_t pid = fork();
    if (pid == 0) {
        int devnull = open("/dev/null", O_WRONLY);
        if (devnull >= 0) {
            dup2(devnull, STDOUT_FILENO);
            dup2(devnull, STDERR_FILENO);
            close(devnull);
        }
        execl("/usr/bin/aplay", "aplay", "-D", "default", path, (char *)NULL);
        _exit(1);
    } else if (pid > 0) {
        waitpid(pid, NULL, 0);
    }
}

static void json_write_string(FILE *f, const char *value) {
    fputc('"', f);
    for (const unsigned char *p = (const unsigned char *)value; *p; p++) {
        switch (*p) {
        case '"': fputs("\\\"", f); break;
        case '\\': fputs("\\\\", f); break;
        case '\b': fputs("\\b", f); break;
        case '\f': fputs("\\f", f); break;
        case '\n': fputs("\\n", f); break;
        case '\r': fputs("\\r", f); break;
        case '\t': fputs("\\t", f); break;
        default:
            if (*p < 0x20) fprintf(f, "\\u%04x", *p);
            else fputc(*p, f);
        }
    }
    fputc('"', f);
}

static void read_json_string_field(const char *path, const char *key,
                                   char *out, size_t out_size) {
    FILE *f = fopen(path, "r");
    if (!f) return;
    char line[512];
    char target[96];
    snprintf(target, sizeof(target), "\"%s\"", key);
    while (fgets(line, sizeof(line), f)) {
        char *p = strstr(line, target);
        if (!p) continue;
        p = strchr(p + strlen(target), ':');
        if (!p) continue;
        p++;
        while (*p == ' ' || *p == '\t') p++;
        if (*p++ != '"') continue;
        size_t used = 0;
        while (*p && *p != '"' && used + 1 < out_size) {
            if (*p == '\\' && p[1]) p++;
            out[used++] = *p++;
        }
        out[used] = '\0';
        break;
    }
    fclose(f);
}

static void play_success_sound(void) {
    const char *grunt = "/userdata/audio/grunt_birthday_party.wav";
    const char *chime = "/oem/config/tts/volume_control_sound.wav";
    if (access(grunt, R_OK) == 0) {
        play_sound(grunt);
    } else if (access(chime, R_OK) == 0) {
        play_sound(chime);
    }
}

static int hex2int(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static int parse_int(const char *s) {
    int res = 0;
    int sign = 1;
    while (*s == ' ' || *s == '\t') s++;
    if (*s == '-') { sign = -1; s++; }
    else if (*s == '+') { s++; }
    while (*s >= '0' && *s <= '9') {
        res = res * 10 + (*s - '0');
        s++;
    }
    return res * sign;
}

/* Parse URL-encoded string in-place */
static void urldecode(char *dst, const char *src, size_t dst_size) {
    size_t d = 0;
    while (*src && d + 1 < dst_size) {
        if (*src == '%' && src[1] && src[2]) {
            int h1 = hex2int(src[1]);
            int h2 = hex2int(src[2]);
            if (h1 >= 0 && h2 >= 0) {
                dst[d++] = (char)((h1 << 4) | h2);
                src += 3;
                continue;
            }
        } else if (*src == '+') {
            dst[d++] = ' ';
            src++;
            continue;
        }
        dst[d++] = *src++;
    }
    dst[d] = '\0';
}

/* Extract and decode a key from a URL-encoded query or form body */
static int get_url_param(const char *body, const char *key, char *dst, size_t dst_size) {
    if (!body || !key || !dst || dst_size == 0) return 0;
    dst[0] = '\0';
    size_t klen = strlen(key);
    const char *p = body;
    while ((p = strstr(p, key)) != NULL) {
        if (p == body || *(p - 1) == '&') {
            if (*(p + klen) == '=') {
                const char *val = p + klen + 1;
                const char *end = strchr(val, '&');
                size_t raw_len = end ? (size_t)(end - val) : strlen(val);
                char raw[256];
                if (raw_len >= sizeof(raw)) raw_len = sizeof(raw) - 1;
                memcpy(raw, val, raw_len);
                raw[raw_len] = '\0';
                urldecode(dst, raw, dst_size);
                return 1;
            }
        }
        p += klen;
    }
    return 0;
}

typedef struct {
    char ssid[MAX_SSID_LEN];
    int rssi;
} wifi_net_t;

/* Unescape \xHH sequences emitted by `iw` for UTF-8 SSIDs */
static void unescape_iw_ssid(char *dst, const char *src, size_t dst_size) {
    size_t d = 0;
    while (*src && d + 1 < dst_size) {
        if (src[0] == '\\' && src[1] == 'x' && src[2] && src[3]) {
            int h1 = hex2int(src[2]);
            int h2 = hex2int(src[3]);
            if (h1 >= 0 && h2 >= 0) {
                unsigned char byte = (unsigned char)((h1 << 4) | h2);
                if (byte >= 0x20) {
                    dst[d++] = (char)byte;
                }
                src += 4;
                continue;
            }
        }
        dst[d++] = *src++;
    }
    dst[d] = '\0';
}

/* Scan for Wi-Fi networks using cached scan + live iw scan (with ap-force fallback) */
static int scan_wifi_networks(char *json_out, size_t max_len, int force_refresh) {
    int has_cache = 0;
    if (!force_refresh) {
        FILE *cf = fopen("/tmp/wifi_scan_cache.txt", "r");
        if (cf) {
            if (fgetc(cf) != EOF) has_cache = 1;
            fclose(cf);
        }
    }
    if (force_refresh || !has_cache) {
        system("/usr/sbin/iw dev wlan0 scan trigger ap-force 2>/dev/null; sleep 2; "
               "/usr/sbin/iw dev wlan0 scan dump 2>/dev/null | grep -E 'SSID:|signal:' > /tmp/wifi_scan_cache.new 2>/dev/null; "
               "if [ -s /tmp/wifi_scan_cache.new ]; then mv -f /tmp/wifi_scan_cache.new /tmp/wifi_scan_cache.txt; else rm -f /tmp/wifi_scan_cache.new; fi");
    }

    FILE *fp = popen("(/usr/sbin/iw dev wlan0 scan dump 2>/dev/null | grep -E 'SSID:|signal:'; cat /tmp/wifi_scan_cache.txt 2>/dev/null)", "r");
    if (!fp) {
        snprintf(json_out, max_len, "[]");
        return 0;
    }

    wifi_net_t nets[64];
    int net_count = 0;
    char line[256];
    int current_rssi = -100;

    while (fgets(line, sizeof(line), fp)) {
        char *p;
        if ((p = strstr(line, "signal:"))) {
            p += 7;
            while (*p == ' ' || *p == '\t') p++;
            current_rssi = parse_int(p);
        } else if ((p = strstr(line, "SSID:"))) {
            p += 5;
            while (*p == ' ' || *p == '\t') p++;
            char *end = p + strlen(p) - 1;
            while (end >= p && (*end == '\n' || *end == '\r' || *end == ' ')) {
                *end = '\0';
                end--;
            }
            /* Skip empty, hidden (\x00), or our own recovery SSID */
            if (strlen(p) > 0 && strlen(p) < MAX_SSID_LEN &&
                strstr(p, "\\x00") == NULL &&
                strcmp(p, "MixPad-D1-Recovery") != 0) {

                char clean_ssid[MAX_SSID_LEN] = {0};
                unescape_iw_ssid(clean_ssid, p, sizeof(clean_ssid));

                if (strlen(clean_ssid) > 0) {
                    /* Deduplicate: keep strongest RSSI per SSID */
                    int found = -1;
                    for (int i = 0; i < net_count; i++) {
                        if (strcmp(nets[i].ssid, clean_ssid) == 0) {
                            found = i;
                            break;
                        }
                    }
                    if (found >= 0) {
                        if (current_rssi > nets[found].rssi) {
                            nets[found].rssi = current_rssi;
                        }
                    } else if (net_count < 64) {
                        snprintf(nets[net_count].ssid, MAX_SSID_LEN, "%s", clean_ssid);
                        nets[net_count].rssi = current_rssi;
                        net_count++;
                    }
                }
            }
            current_rssi = -100;
        }
    }
    pclose(fp);

    /* Sort networks by RSSI descending (strongest signal first) */
    for (int i = 0; i < net_count - 1; i++) {
        for (int j = i + 1; j < net_count; j++) {
            if (nets[j].rssi > nets[i].rssi) {
                wifi_net_t tmp = nets[i];
                nets[i] = nets[j];
                nets[j] = tmp;
            }
        }
    }

    size_t offset = snprintf(json_out, max_len, "[");
    for (int i = 0; i < net_count; i++) {
        if (offset + 160 >= max_len) break;
        if (i > 0) {
            offset += snprintf(json_out + offset, max_len - offset, ",");
        }
        char escaped_ssid[128] = {0};
        size_t j = 0;
        for (size_t k = 0; k < strlen(nets[i].ssid) && j + 2 < sizeof(escaped_ssid); k++) {
            unsigned char c = (unsigned char)nets[i].ssid[k];
            if (c < 0x20) continue;
            if (c == '"' || c == '\\') {
                escaped_ssid[j++] = '\\';
            }
            escaped_ssid[j++] = (char)c;
        }
        offset += snprintf(json_out + offset, max_len - offset,
                           "{\"ssid\":\"%s\",\"rssi\":%d}", escaped_ssid, nets[i].rssi);
    }

    if (offset + 2 < max_len) {
        snprintf(json_out + offset, max_len - offset, "]");
    } else {
        snprintf(json_out, max_len, "[]");
    }
    return net_count;
}

/* Save credentials to wpa_supplicant.conf and configure network.json */
static int save_wifi_credentials(const char *ssid, const char *pass,
                                int is_static, const char *ip,
                                const char *netmask, const char *gw,
                                const char *dns) {
    char clean_ssid[MAX_SSID_LEN] = {0};
    char clean_pass[MAX_PASS_LEN] = {0};

    /* Escape double quotes and backslashes for wpa_supplicant format */
    size_t si = 0;
    for (size_t i = 0; i < strlen(ssid) && si + 2 < sizeof(clean_ssid); i++) {
        if (ssid[i] == '"' || ssid[i] == '\\') clean_ssid[si++] = '\\';
        clean_ssid[si++] = ssid[i];
    }

    size_t pi = 0;
    for (size_t i = 0; i < strlen(pass) && pi + 2 < sizeof(clean_pass); i++) {
        if (pass[i] == '"' || pass[i] == '\\') clean_pass[pi++] = '\\';
        clean_pass[pi++] = pass[i];
    }

    FILE *f = fopen("/userdata/cfg/wpa_supplicant.conf", "w");
    if (!f) return -1;

    fprintf(f, "ctrl_interface=/var/run/wpa_supplicant\n");
    fprintf(f, "update_config=1\n");
    fprintf(f, "bgscan=\"\"\n\n");
    fprintf(f, "network={\n");
    fprintf(f, "    ssid=\"%s\"\n", clean_ssid);
    fprintf(f, "    scan_ssid=1\n");
    if (strlen(clean_pass) > 0) {
        fprintf(f, "    psk=\"%s\"\n", clean_pass);
        fprintf(f, "    key_mgmt=WPA-PSK\n");
    } else {
        fprintf(f, "    key_mgmt=NONE\n");
    }
    fprintf(f, "    priority=10\n");
    fprintf(f, "}\n");
    fclose(f);
    sync();

    /* Preserve the current hostname while updating network addressing. */
    char hostname[64] = "mixpad-d1";
    read_json_string_field("/userdata/cfg/network.json", "hostname", hostname, sizeof(hostname));
    FILE *wf = fopen("/userdata/cfg/network.json.portal.tmp", "w");
    if (!wf) return -1;
    fprintf(wf, "{\n  \"format\": \"org.mixpad.config\",\n  \"schema_version\": 1,\n"
                "  \"owner\": \"mixpad_configd\",\n  \"namespace\": \"network\",\n  \"data\": {\n"
                "    \"hostname\": ");
    json_write_string(wf, hostname);
    fprintf(wf, ",\n    \"wifi_ssid\": ");
    json_write_string(wf, ssid);
    if (is_static && ip && strlen(ip) > 0) {
        fprintf(wf, ",\n    \"dhcp\": \"false\",\n    \"ip_address\": ");
        json_write_string(wf, ip);
        fprintf(wf, ",\n    \"netmask\": ");
        json_write_string(wf, (netmask && strlen(netmask) > 0) ? netmask : "255.255.255.0");
        fprintf(wf, ",\n    \"gateway\": ");
        json_write_string(wf, gw ? gw : "");
        fprintf(wf, ",\n    \"dns\": ");
        json_write_string(wf, dns ? dns : "");
    } else {
        fprintf(wf, ",\n    \"dhcp\": \"true\",\n    \"ip_address\": \"\",\n"
                    "    \"netmask\": \"\",\n    \"gateway\": \"\",\n    \"dns\": \"\"");
    }
    fprintf(wf, "\n  }\n}\n");
    int saved = !ferror(wf) && fflush(wf) == 0 && fsync(fileno(wf)) == 0;
    if (fclose(wf) != 0) saved = 0;
    if (!saved || rename("/userdata/cfg/network.json.portal.tmp", "/userdata/cfg/network.json") != 0) {
        unlink("/userdata/cfg/network.json.portal.tmp");
        return -1;
    }
    sync();

    return 0;
}

/* Trigger station reconnection in background */
static void trigger_sta_reconnect(void) {
    pid_t pid = fork();
    if (pid == 0) {
        /* Child process */
        sleep(1);
        if (access("/oem/wifi_failover.sh", X_OK) == 0) {
            execl("/oem/wifi_failover.sh", "wifi_failover.sh", "sta", (char *)NULL);
        }
        _exit(0);
    }
}

/* Responsive dark-mode HTML Portal */
static const char *PORTAL_HTML =
"<!DOCTYPE html>\n"
"<html lang=\"en\">\n"
"<head>\n"
"<meta charset=\"UTF-8\">\n"
"<meta name=\"viewport\" content=\"width=device-width,initial-scale=1.0,maximum-scale=1.0,user-scalable=no\">\n"
"<title>MixPad D1 Recovery</title>\n"
"<style>\n"
"* { box-sizing: border-box; margin: 0; padding: 0; font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif; }\n"
"body { background: #121316; color: #e1e3e6; display: flex; justify-content: center; align-items: center; min-height: 100vh; padding: 16px; }\n"
".card { background: #1c1d22; border: 1px solid #2d3039; border-radius: 16px; width: 100%; max-width: 420px; padding: 28px 24px; box-shadow: 0 10px 30px rgba(0,0,0,0.5); }\n"
".badge { display: inline-block; background: #ff9800; color: #121316; font-size: 11px; font-weight: 700; text-transform: uppercase; padding: 3px 8px; border-radius: 6px; margin-bottom: 12px; letter-spacing: 0.5px; }\n"
"h1 { font-size: 24px; font-weight: 700; color: #ffffff; margin-bottom: 6px; }\n"
"p.sub { font-size: 13px; color: #9aa0a6; margin-bottom: 24px; line-height: 1.4; }\n"
".form-group { margin-bottom: 18px; }\n"
"label { display: block; font-size: 12px; font-weight: 600; color: #bdc1c6; margin-bottom: 8px; text-transform: uppercase; letter-spacing: 0.4px; }\n"
"select, input[type=\"text\"], input[type=\"password\"] {\n"
"  width: 100%; background: #262830; border: 1px solid #3c404b; border-radius: 10px; color: #fff;\n"
"  font-size: 15px; padding: 12px 14px; outline: none; transition: border-color 0.2s;\n"
"}\n"
"select:focus, input:focus { border-color: #4da3ff; }\n"
".pw-wrapper { position: relative; }\n"
".pw-toggle { position: absolute; right: 12px; top: 50%; transform: translateY(-50%); background: none; border: none; color: #9aa0a6; font-size: 13px; cursor: pointer; padding: 4px; }\n"
"button.btn-primary {\n"
"  width: 100%; background: #0070f3; color: #fff; border: none; border-radius: 10px; font-size: 15px;\n"
"  font-weight: 600; padding: 14px; cursor: pointer; transition: background 0.2s; margin-top: 8px;\n"
"}\n"
"button.btn-primary:hover { background: #0059c2; }\n"
"button.btn-primary:disabled { background: #444; color: #888; cursor: not-allowed; }\n"
".status-box { margin-top: 20px; padding: 12px; border-radius: 8px; font-size: 13px; line-height: 1.4; text-align: center; display: none; }\n"
".status-box.info { background: #1a2a3a; color: #58a6ff; border: 1px solid #234266; display: block; }\n"
".status-box.success { background: #173322; color: #3fb950; border: 1px solid #236838; display: block; }\n"
".status-box.error { background: #381c1e; color: #f85149; border: 1px solid #6b2629; display: block; }\n"
".footer { margin-top: 24px; pt: 16px; border-top: 1px solid #282a32; font-size: 11px; color: #70757d; text-align: center; line-height: 1.5; }\n"
"</style>\n"
"</head>\n"
"<body>\n"
"<div class=\"card\">\n"
"  <span class=\"badge\">Failsafe Mode</span>\n"
"  <h1>MixPad D1 Wi-Fi Setup</h1>\n"
"  <p class=\"sub\">Connect this device to your 2.4 GHz home network to restore regular operation.</p>\n"
"  \n"
"  <div class=\"form-group\">\n"
"    <div style=\"display:flex;justify-content:space-between;align-items:center;margin-bottom:8px;\">\n"
"      <label for=\"ssid-select\" style=\"margin-bottom:0;\">Available Wi-Fi Networks</label>\n"
"      <button type=\"button\" onclick=\"loadScan(true)\" style=\"background:none;border:none;color:#4da3ff;font-size:12px;font-weight:600;cursor:pointer;\">&#x21bb; Rescan</button>\n"
"    </div>\n"
"    <select id=\"ssid-select\" onchange=\"onSelectChange()\">\n"
"      <option value=\"\">-- Scanning for networks... --</option>\n"
"    </select>\n"
"  </div>\n"
"\n"
"  <div class=\"form-group\" id=\"manual-ssid-group\" style=\"display:none;\">\n"
"    <label for=\"ssid-manual\">Network Name (SSID)</label>\n"
"    <input type=\"text\" id=\"ssid-manual\" placeholder=\"Enter Wi-Fi SSID\" autocomplete=\"off\">\n"
"  </div>\n"
"\n"
"  <div class=\"form-group\">\n"
"    <label for=\"pass-input\">Wi-Fi Password</label>\n"
"    <div class=\"pw-wrapper\">\n"
"      <input type=\"password\" id=\"pass-input\" placeholder=\"Password (blank for open)\" autocomplete=\"current-password\">\n"
"      <button type=\"button\" class=\"pw-toggle\" onclick=\"togglePw()\" id=\"pw-toggle-btn\">Show</button>\n"
"    </div>\n"
"  </div>\n"
"\n"
"  <div class=\"form-group\">\n"
"    <label for=\"ip-mode\">IPv4 Addressing</label>\n"
"    <select id=\"ip-mode\" onchange=\"onIPModeChange()\">\n"
"      <option value=\"dhcp\" selected>Automatic (DHCP)</option>\n"
"      <option value=\"static\">Static IP</option>\n"
"    </select>\n"
"  </div>\n"
"\n"
"  <div id=\"static-fields\" style=\"display:none;\">\n"
"    <div class=\"form-group\">\n"
"      <label for=\"static-ip\">IP Address</label>\n"
"      <input type=\"text\" id=\"static-ip\" placeholder=\"e.g. 192.168.1.100\" autocomplete=\"off\">\n"
"    </div>\n"
"    <div class=\"form-group\">\n"
"      <label for=\"static-mask\">Subnet Mask</label>\n"
"      <input type=\"text\" id=\"static-mask\" placeholder=\"255.255.255.0\" value=\"255.255.255.0\" autocomplete=\"off\">\n"
"    </div>\n"
"    <div class=\"form-group\">\n"
"      <label for=\"static-gw\">Default Gateway</label>\n"
"      <input type=\"text\" id=\"static-gw\" placeholder=\"e.g. 192.168.1.1\" autocomplete=\"off\">\n"
"    </div>\n"
"    <div class=\"form-group\">\n"
"      <label for=\"static-dns\">DNS Server</label>\n"
"      <input type=\"text\" id=\"static-dns\" placeholder=\"e.g. 192.168.1.1 or 1.1.1.1\" autocomplete=\"off\">\n"
"    </div>\n"
"  </div>\n"
"\n"
"  <button type=\"button\" class=\"btn-primary\" id=\"btn-submit\" onclick=\"submitConfig()\">Save &amp; Connect</button>\n"
"  \n"
"  <div id=\"status\" class=\"status-box\"></div>\n"
"\n"
"  <div class=\"footer\">\n"
"    BLE Provisioning: <b>MixPad-D1-Improv</b><br>\n"
"    Emergency SSH: <code>ssh root@10.201.126.1</code>\n"
"  </div>\n"
"</div>\n"
"\n"
"<script>\n"
"function togglePw() {\n"
"  const inp = document.getElementById('pass-input');\n"
"  const btn = document.getElementById('pw-toggle-btn');\n"
"  if (inp.type === 'password') {\n"
"    inp.type = 'text';\n"
"    btn.textContent = 'Hide';\n"
"  } else {\n"
"    inp.type = 'password';\n"
"    btn.textContent = 'Show';\n"
"  }\n"
"}\n"
"\n"
"function onSelectChange() {\n"
"  const sel = document.getElementById('ssid-select');\n"
"  const manual = document.getElementById('manual-ssid-group');\n"
"  if (sel.value === '__manual__') {\n"
"    manual.style.display = 'block';\n"
"    document.getElementById('ssid-manual').focus();\n"
"  } else {\n"
"    manual.style.display = 'none';\n"
"  }\n"
"}\n"
"\n"
"function onIPModeChange() {\n"
"  const mode = document.getElementById('ip-mode').value;\n"
"  document.getElementById('static-fields').style.display = (mode === 'static') ? 'block' : 'none';\n"
"}\n"
"\n"
"async function loadScan(refresh) {\n"
"  const sel = document.getElementById('ssid-select');\n"
"  if (refresh) {\n"
"    sel.innerHTML = '<option value=\"\">-- Rescanning networks... --</option>';\n"
"  }\n"
"  try {\n"
"    const res = await fetch(refresh ? '/api/scan?refresh=1' : '/api/scan');\n"
"    const list = await res.json();\n"
"    sel.innerHTML = '';\n"
"    if (list && list.length > 0) {\n"
"      const def = document.createElement('option');\n"
"      def.value = '';\n"
"      def.textContent = '-- Choose a Network --';\n"
"      sel.appendChild(def);\n"
"      \n"
"      list.forEach(net => {\n"
"        const opt = document.createElement('option');\n"
"        opt.value = net.ssid;\n"
"        opt.textContent = `${net.ssid} (${net.rssi} dBm)`;\n"
"        sel.appendChild(opt);\n"
"      });\n"
"    } else {\n"
"      const empty = document.createElement('option');\n"
"      empty.value = '';\n"
"      empty.textContent = '-- No SSIDs found (use manual) --';\n"
"      sel.appendChild(empty);\n"
"    }\n"
"  } catch(e) {\n"
"    sel.innerHTML = '<option value=\"\">-- Scan failed (use manual) --</option>';\n"
"  }\n"
"  const man = document.createElement('option');\n"
"  man.value = '__manual__';\n"
"  man.textContent = '+ Enter Hidden or Other Network...';\n"
"  sel.appendChild(man);\n"
"}\n"
"\n"
"async function submitConfig() {\n"
"  const sel = document.getElementById('ssid-select');\n"
"  const manual = document.getElementById('ssid-manual');\n"
"  const pass = document.getElementById('pass-input').value;\n"
"  const ipMode = document.getElementById('ip-mode').value;\n"
"  const isStatic = (ipMode === 'static');\n"
"  const ip = document.getElementById('static-ip').value.trim();\n"
"  const mask = document.getElementById('static-mask').value.trim() || '255.255.255.0';\n"
"  const gw = document.getElementById('static-gw').value.trim();\n"
"  const dns = document.getElementById('static-dns').value.trim();\n"
"  const btn = document.getElementById('btn-submit');\n"
"  const status = document.getElementById('status');\n"
"  \n"
"  let ssid = sel.value;\n"
"  if (ssid === '__manual__' || !ssid) {\n"
"    ssid = manual.value.trim();\n"
"  }\n"
"  \n"
"  if (!ssid) {\n"
"    status.className = 'status-box error';\n"
"    status.textContent = 'Please choose or type an SSID.';\n"
"    return;\n"
"  }\n"
"  \n"
"  if (isStatic && !ip) {\n"
"    status.className = 'status-box error';\n"
"    status.textContent = 'Please enter a valid Static IP address.';\n"
"    return;\n"
"  }\n"
"  \n"
"  btn.disabled = true;\n"
"  status.className = 'status-box info';\n"
"  status.textContent = 'Saving Wi-Fi settings & connecting...';\n"
"  \n"
"  let body = `ssid=${encodeURIComponent(ssid)}&password=${encodeURIComponent(pass)}`;\n"
"  if (isStatic) {\n"
"    body += `&dhcp=false&ip=${encodeURIComponent(ip)}&netmask=${encodeURIComponent(mask)}&gw=${encodeURIComponent(gw)}&dns=${encodeURIComponent(dns)}`;\n"
"  } else {\n"
"    body += `&dhcp=true`;\n"
"  }\n"
"  \n"
"  try {\n"
"    const res = await fetch('/api/connect', {\n"
"      method: 'POST',\n"
"      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },\n"
"      body: body\n"
"    });\n"
"    const data = await res.json();\n"
"    if (data.status === 'ok') {\n"
"      status.className = 'status-box success';\n"
"      status.innerHTML = '<b>Credentials saved!</b><br>Device is now connecting to ' + ssid + '. This recovery hotspot will turn off.';\n"
"    } else {\n"
"      status.className = 'status-box error';\n"
"      status.textContent = data.message || 'Error saving settings.';\n"
"      btn.disabled = false;\n"
"    }\n"
"  } catch(e) {\n"
"    status.className = 'status-box success';\n"
"    status.innerHTML = '<b>Credentials submitted!</b><br>Reconnecting to station mode...';\n"
"  }\n"
"}\n"
"\n"
"window.onload = () => loadScan(false);\n"
"</script>\n"
"</body>\n"
"</html>\n";

/* Send HTTP 302 Redirect to Portal */
static void send_redirect(int client_fd, const char *target_url) {
    char resp[512];
    snprintf(resp, sizeof(resp),
             "HTTP/1.1 302 Found\r\n"
             "Location: %s\r\n"
             "Connection: close\r\n"
             "Content-Length: 0\r\n"
             "\r\n", target_url);
    (void)write(client_fd, resp, strlen(resp));
}

/* Send HTTP 200 with HTML */
static void send_html(int client_fd, const char *html) {
    char header[256];
    size_t len = strlen(html);
    snprintf(header, sizeof(header),
             "HTTP/1.1 200 OK\r\n"
             "Content-Type: text/html; charset=UTF-8\r\n"
             "Content-Length: %zu\r\n"
             "Connection: close\r\n"
             "\r\n", len);
    (void)write(client_fd, header, strlen(header));
    (void)write(client_fd, html, len);
}

/* Send HTTP 200 with JSON */
static void send_json(int client_fd, const char *json) {
    char header[256];
    size_t len = strlen(json);
    snprintf(header, sizeof(header),
             "HTTP/1.1 200 OK\r\n"
             "Content-Type: application/json\r\n"
             "Content-Length: %zu\r\n"
             "Connection: close\r\n"
             "\r\n", len);
    (void)write(client_fd, header, strlen(header));
    (void)write(client_fd, json, len);
}

/* Process incoming HTTP client connection */
static void handle_client(int client_fd) {
    char buffer[BUFFER_SIZE];
    ssize_t bytes_read = read(client_fd, buffer, sizeof(buffer) - 1);
    if (bytes_read <= 0) {
        close(client_fd);
        return;
    }
    buffer[bytes_read] = '\0';

    char method[16] = {0};
    char path[256] = {0};
    char *sp1 = strchr(buffer, ' ');
    if (!sp1 || (size_t)(sp1 - buffer) >= sizeof(method)) {
        close(client_fd);
        return;
    }
    memcpy(method, buffer, sp1 - buffer);
    method[sp1 - buffer] = '\0';

    while (*sp1 == ' ') sp1++;
    char *sp2 = strpbrk(sp1, " \r\n");
    if (!sp2 || (size_t)(sp2 - sp1) >= sizeof(path)) {
        close(client_fd);
        return;
    }
    memcpy(path, sp1, sp2 - sp1);
    path[sp2 - sp1] = '\0';

    /* 1. Captive Portal Probes -> 302 Redirect to Portal Root */
    if (strcmp(path, "/generate_204") == 0 ||
        strcmp(path, "/gen_204") == 0 ||
        strcmp(path, "/hotspot-detect.html") == 0 ||
        strcmp(path, "/canonical.html") == 0 ||
        strcmp(path, "/connecttest.txt") == 0 ||
        strcmp(path, "/ncsi.txt") == 0 ||
        strcmp(path, "/success.txt") == 0 ||
        strstr(path, "/mobile/status.php")) {
        send_redirect(client_fd, "http://10.201.126.1/");
        close(client_fd);
        return;
    }

    /* 2. Web Root */
    if (strcmp(path, "/") == 0 || strcmp(path, "/index.html") == 0) {
        send_html(client_fd, PORTAL_HTML);
        close(client_fd);
        return;
    }

    /* 3. API: Scan Wi-Fi */
    if (strncmp(path, "/api/scan", 9) == 0 && strcmp(method, "GET") == 0) {
        char json_buf[4096];
        int force_refresh = (strstr(path, "refresh=1") != NULL);
        scan_wifi_networks(json_buf, sizeof(json_buf), force_refresh);
        send_json(client_fd, json_buf);
        close(client_fd);
        return;
    }

    /* 4. API: Connect Wi-Fi */
    if (strcmp(path, "/api/connect") == 0 && strcmp(method, "POST") == 0) {
        char *body = strstr(buffer, "\r\n\r\n");
        if (body) {
            body += 4;
            char decoded_ssid[MAX_SSID_LEN] = {0};
            char decoded_pass[MAX_PASS_LEN] = {0};
            char dhcp_val[16] = {0};
            char ip_val[64] = {0};
            char mask_val[64] = {0};
            char gw_val[64] = {0};
            char dns_val[64] = {0};

            get_url_param(body, "ssid", decoded_ssid, sizeof(decoded_ssid));
            get_url_param(body, "password", decoded_pass, sizeof(decoded_pass));
            get_url_param(body, "dhcp", dhcp_val, sizeof(dhcp_val));
            get_url_param(body, "ip", ip_val, sizeof(ip_val));
            get_url_param(body, "netmask", mask_val, sizeof(mask_val));
            get_url_param(body, "gw", gw_val, sizeof(gw_val));
            get_url_param(body, "dns", dns_val, sizeof(dns_val));

            int is_static = (strcmp(dhcp_val, "false") == 0 && strlen(ip_val) > 0);

            if (strlen(decoded_ssid) > 0) {
                char msg[256];
                if (is_static) {
                    snprintf(msg, sizeof(msg), "Received Wi-Fi credentials for SSID: '%s' (Static IP: %s)", decoded_ssid, ip_val);
                } else {
                    snprintf(msg, sizeof(msg), "Received Wi-Fi credentials for SSID: '%s' (DHCP)", decoded_ssid);
                }
                log_kmsg(msg);

                if (save_wifi_credentials(decoded_ssid, decoded_pass, is_static, ip_val, mask_val, gw_val, dns_val) == 0) {
                    send_json(client_fd, "{\"status\":\"ok\",\"message\":\"Connecting to Wi-Fi...\"}");
                    close(client_fd);
                    play_success_sound();
                    trigger_sta_reconnect();
                    return;
                } else {
                    send_json(client_fd, "{\"status\":\"error\",\"message\":\"Failed to write configuration.\"}");
                    close(client_fd);
                    return;
                }
            }
        }
        send_json(client_fd, "{\"status\":\"error\",\"message\":\"Missing SSID in request.\"}");
        close(client_fd);
        return;
    }

    /* Fallback: any other path redirects to root */
    send_redirect(client_fd, "http://10.201.126.1/");
    close(client_fd);
}

int main(int argc, char **argv) {
    (void)argc;
    (void)argv;

    signal(SIGINT, sig_handler);
    signal(SIGTERM, sig_handler);
    signal(SIGPIPE, SIG_IGN);

    int server_fd = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (server_fd < 0) {
        perror("socket");
        return 1;
    }

    int opt = 1;
    setsockopt(server_fd, SOL_SOCKET, SO_REUSEADDR, &opt, sizeof(opt));

    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = INADDR_ANY;
    address.sin_port = htons(PORT);

    if (bind(server_fd, (struct sockaddr *)&address, sizeof(address)) < 0) {
        perror("bind");
        close(server_fd);
        return 1;
    }

    if (listen(server_fd, 10) < 0) {
        perror("listen");
        close(server_fd);
        return 1;
    }

    log_kmsg("Captive portal HTTP server started on port 80.");

    struct pollfd pfd;
    pfd.fd = server_fd;
    pfd.events = POLLIN;

    while (g_running) {
        int ret = poll(&pfd, 1, 1000);
        if (ret < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (ret == 0) continue;

        if (pfd.revents & POLLIN) {
            struct sockaddr_in client_addr;
            socklen_t client_len = sizeof(client_addr);
            int client_fd = accept(server_fd, (struct sockaddr *)&client_addr, &client_len);
            if (client_fd >= 0) {
                fcntl(client_fd, F_SETFD, FD_CLOEXEC);
                handle_client(client_fd);
            }
        }
    }

    log_kmsg("Captive portal shutting down.");
    close(server_fd);
    return 0;
}
