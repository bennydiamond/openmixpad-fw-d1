/*
 * mixpad_ble_improv.c - Improv Wi-Fi BLE Provisioning Daemon for Orvibo MixPad D1
 *
 * Implements the standard Improv Wi-Fi BLE GATT service (https://www.improv-wifi.com)
 * over BlueZ 5.x D-Bus API using GDBus (GLib).
 *
 * Allows zero-app onboarding via Google Chrome / Edge WebBluetooth or Home Assistant app.
 * On valid credentials write:
 *  1. Sets Improv State to PROVISIONING (0x02).
 *  2. Updates /userdata/cfg/wpa_supplicant.conf and reconnects wlan0.
 *  3. Monitors link status. If acquired, sets State to PROVISIONED (0x03),
 *     returns device IP, plays success chime, and exits recovery mode.
 *  4. If auth fails, sets Error to UNABLE_TO_CONNECT (0x03) and resets to ready (0x01).
 */

#ifndef _GNU_SOURCE
#define _GNU_SOURCE /* strcasestr */
#endif
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef MIXPAD_VERSION
#define MIXPAD_VERSION "dev+unknown"
#endif
#include <strings.h>
#include <unistd.h>
#include <dirent.h>
#include <signal.h>
#include <syslog.h>
#include <gio/gio.h>
#include <glib.h>
#include "../mixpad_network_config.h"

#define BLE_RECOVERY_LOCK       "/tmp/ble_recovery_lock"

#define BLUEZ_BUS_NAME          "org.bluez"
#define ADAPTER_PATH            "/org/bluez/hci0"
#define APP_PATH                "/org/bluez/improv"
#define SERVICE_PATH            "/org/bluez/improv/service0"
#define CHAR_STATE_PATH         "/org/bluez/improv/service0/state"
#define CHAR_ERROR_PATH         "/org/bluez/improv/service0/error"
#define CHAR_RPC_PATH           "/org/bluez/improv/service0/rpc"
#define CHAR_RESULT_PATH        "/org/bluez/improv/service0/result"
#define CHAR_CAPS_PATH          "/org/bluez/improv/service0/caps"
#define ADV_PATH                "/org/bluez/improv/adv0"

#define UUID_IMPROV_SERVICE     "00467768-6228-2272-4663-277478268000"
#define UUID_CHAR_STATE         "00467768-6228-2272-4663-277478268001"
#define UUID_CHAR_ERROR         "00467768-6228-2272-4663-277478268002"
#define UUID_CHAR_RPC           "00467768-6228-2272-4663-277478268003"
#define UUID_CHAR_RESULT        "00467768-6228-2272-4663-277478268004"
#define UUID_CHAR_CAPS          "00467768-6228-2272-4663-277478268005"

/* Improv States (matching improv-wifi/sdk-cpp/src/improv.h) */
#define STATE_STOPPED           0x00
#define STATE_AWAIT_AUTH        0x01
#define STATE_AUTHORIZED        0x02
#define STATE_PROVISIONING      0x03
#define STATE_PROVISIONED       0x04

/* Improv Errors (matching improv-wifi/sdk-cpp/src/improv.h) */
#define ERROR_NONE              0x00
#define ERROR_INVALID_RPC       0x01
#define ERROR_UNKNOWN_RPC       0x02
#define ERROR_UNABLE_TO_CONNECT 0x03
#define ERROR_NOT_AUTHORIZED    0x04
#define ERROR_BAD_HOSTNAME      0x05
#define ERROR_UNKNOWN           0xFF

/* Improv RPC Commands (matching improv-wifi/sdk-cpp/src/improv.h) */
#define CMD_UNKNOWN             0x00
#define CMD_WIFI_SETTINGS       0x01
#define CMD_IDENTIFY            0x02

/* Improv Capabilities */
#define CAPABILITY_IDENTIFY     0x01

typedef struct {
    GDBusConnection *conn;
    GMainLoop *loop;
    uint8_t current_state;
    uint8_t current_error;
    char last_ip[64];
    uint8_t last_result[160];
    size_t last_result_len;
    gboolean state_notifying;
    gboolean error_notifying;
    gboolean result_notifying;
    gboolean test_mode;
} improv_daemon_t;

static improv_daemon_t g_daemon;
static int g_syslog_opened = 0;

static void log_kmsg(const char *msg) {
    if (!g_syslog_opened) {
        openlog("mixpad_ble_improv", LOG_PID | LOG_NDELAY, LOG_DAEMON);
        g_syslog_opened = 1;
    }
    int prio = LOG_INFO;
    if (strcasestr(msg, "failed") || strcasestr(msg, "error") || strcasestr(msg, "unable")) {
        prio = LOG_ERR;
    } else if (strcasestr(msg, "warn") || strcasestr(msg, "invalid")) {
        prio = LOG_WARNING;
    } else if (strcasestr(msg, "provision") || strcasestr(msg, "registered") || strcasestr(msg, "started")) {
        prio = LOG_NOTICE;
    }
    syslog(prio, "%s", msg);
    printf("[mixpad_ble_improv] %s\n", msg);
    fflush(stdout);

    FILE *lf = fopen("/tmp/ble_improv.log", "a");
    if (lf) {
        time_t now = time(NULL);
        struct tm tm_buf;
        localtime_r(&now, &tm_buf);
        char tstr[32];
        strftime(tstr, sizeof(tstr), "%H:%M:%S", &tm_buf);
        fprintf(lf, "[%s] %s\n", tstr, msg);
        fclose(lf);
    }
}

static void play_audio_chime(void) {
    if (access("/oem/audio/improv_identify.wav", R_OK) == 0) {
        system("aplay -q -D system /oem/audio/improv_identify.wav 2>/dev/null &");
    } else if (access("/oem/config/tts/volume_control_sound.wav", R_OK) == 0) {
        system("aplay -D default /oem/config/tts/volume_control_sound.wav 2>/dev/null &");
    } else if (access("/userdata/audio/chime_up.wav", R_OK) == 0) {
        system("aplay -D default /userdata/audio/chime_up.wav 2>/dev/null &");
    }
}

static void play_success_sound(void) {
    if (access("/userdata/audio/provisioning_success.wav", R_OK) == 0) {
        system("aplay -D default /userdata/audio/provisioning_success.wav 2>/dev/null &");
    } else {
        play_audio_chime();
    }
}

/* Notify property change on characteristic */
static void notify_characteristic_value(const char *path, const char *char_uuid, const uint8_t *val, size_t len) {
    if (!g_daemon.conn) return;

    GVariantBuilder builder;
    g_variant_builder_init(&builder, G_VARIANT_TYPE("a{sv}"));

    GVariantBuilder val_builder;
    g_variant_builder_init(&val_builder, G_VARIANT_TYPE("ay"));
    for (size_t i = 0; i < len; i++) {
        g_variant_builder_add(&val_builder, "y", val[i]);
    }
    g_variant_builder_add(&builder, "{sv}", "Value", g_variant_builder_end(&val_builder));

    GVariantBuilder inv_builder;
    g_variant_builder_init(&inv_builder, G_VARIANT_TYPE("as"));

    g_dbus_connection_emit_signal(g_daemon.conn, NULL, path,
                                  "org.freedesktop.DBus.Properties", "PropertiesChanged",
                                  g_variant_new("(sa{sv}as)", "org.bluez.GattCharacteristic1",
                                                &builder, &inv_builder),
                                  NULL);
    (void)char_uuid;
}

static unsigned long parse_ulong(const char *s) {
    unsigned long val = 0;
    while (*s == ' ' || *s == '\t') s++;
    while (*s >= '0' && *s <= '9') {
        val = val * 10 + (unsigned long)(*s - '0');
        s++;
    }
    return val;
}

/*
 * Forcefully evict any non-core process holding AF_BLUETOOTH sockets
 * (/proc/net/hci, /proc/net/l2cap, /proc/net/rfcomm, /proc/net/sco)
 * or running competing Bluetooth tools/proxies while Recovery Mode is active.
 */
static void evict_competing_bt_processes(void) {
    static const char *bt_net_files[] = {
        "/proc/net/hci",
        "/proc/net/l2cap",
        "/proc/net/rfcomm",
        "/proc/net/sco"
    };
    unsigned long bt_inodes[128];
    int inode_count = 0;

    for (int f = 0; f < 4; f++) {
        FILE *fp = fopen(bt_net_files[f], "r");
        if (!fp) continue;
        char line[256];
        /* Skip header line */
        if (!fgets(line, sizeof(line), fp)) {
            fclose(fp);
            continue;
        }
        while (fgets(line, sizeof(line), fp) && inode_count < 128) {
            /* Inode is the 6th whitespace-separated column (index 5) */
            char *p = line;
            for (int col = 0; col < 5; col++) {
                while (*p == ' ' || *p == '\t') p++;
                while (*p && *p != ' ' && *p != '\t') p++;
            }
            unsigned long ino = parse_ulong(p);
            if (ino > 0) {
                bt_inodes[inode_count++] = ino;
            }
        }
        fclose(fp);
    }

    pid_t my_pid = getpid();
    DIR *proc_dir = opendir("/proc");
    if (!proc_dir) return;

    struct dirent *entry;
    while ((entry = readdir(proc_dir)) != NULL) {
        if (entry->d_name[0] < '1' || entry->d_name[0] > '9') continue;
        pid_t pid = (pid_t)parse_ulong(entry->d_name);
        if (pid <= 1 || pid == my_pid) continue;

        char comm_path[64];
        snprintf(comm_path, sizeof(comm_path), "/proc/%d/comm", pid);
        FILE *cf = fopen(comm_path, "r");
        if (!cf) continue;
        char comm[64] = {0};
        if (fgets(comm, sizeof(comm), cf)) {
            comm[strcspn(comm, "\r\n")] = '\0';
        }
        fclose(cf);

        /* Never kill core BlueZ daemon, UART HCI line discipline, or ourselves */
        if (strcmp(comm, "bluetoothd") == 0 ||
            strcmp(comm, "rtk_hciattach") == 0 ||
            strcmp(comm, "mixpad_ble_impr") == 0) {
            continue;
        }

        /* Immediately evict known Bluetooth CLI scanners, sniffers, or BLE proxy daemons */
        if (strcmp(comm, "hcidump") == 0 ||
            strcmp(comm, "btmon") == 0 ||
            strcmp(comm, "hcitool") == 0 ||
            strcmp(comm, "bluetoothctl") == 0 ||
            strcmp(comm, "gatttool") == 0 ||
            strcmp(comm, "btmgmt") == 0 ||
            strstr(comm, "ble_proxy") != NULL ||
            strstr(comm, "bt_proxy") != NULL) {
            char msg[128];
            snprintf(msg, sizeof(msg), "Evicting competing BT process PID %d (%s)", pid, comm);
            log_kmsg(msg);
            kill(pid, SIGKILL);
            continue;
        }

        if (inode_count == 0) continue;

        /* Check if this process holds any kernel AF_BLUETOOTH socket inode */
        char fd_dir_path[64];
        snprintf(fd_dir_path, sizeof(fd_dir_path), "/proc/%d/fd", pid);
        DIR *fd_dir = opendir(fd_dir_path);
        if (!fd_dir) continue;

        struct dirent *fd_entry;
        int holds_bt_socket = 0;
        unsigned long matched_ino = 0;
        while ((fd_entry = readdir(fd_dir)) != NULL) {
            if (fd_entry->d_name[0] == '.') continue;
            char fd_path[320];
            char link_target[128];
            snprintf(fd_path, sizeof(fd_path), "/proc/%d/fd/%s", pid, fd_entry->d_name);
            ssize_t rlen = readlink(fd_path, link_target, sizeof(link_target) - 1);
            if (rlen > 8) {
                link_target[rlen] = '\0';
                if (strncmp(link_target, "socket:[", 8) == 0) {
                    unsigned long ino = parse_ulong(link_target + 8);
                    for (int i = 0; i < inode_count; i++) {
                        if (bt_inodes[i] == ino) {
                            holds_bt_socket = 1;
                            matched_ino = ino;
                            break;
                        }
                    }
                }
            }
            if (holds_bt_socket) break;
        }
        closedir(fd_dir);

        if (holds_bt_socket) {
            char msg[160];
            snprintf(msg, sizeof(msg),
                     "Evicting process PID %d (%s) holding Bluetooth socket (inode %lu)",
                     pid, comm, matched_ino);
            log_kmsg(msg);
            kill(pid, SIGKILL);
        }
    }
    closedir(proc_dir);
}

/* The advertised name. A scan response holds 31 bytes, 2 of them for the length and the type of the name. */
#define IMPROV_NAME_MAX 29
static char g_improv_name[IMPROV_NAME_MAX + 1] = "MixPad-D1-Improv";

/* The 32 parameter bytes of LE Set Scan Response Data as hex: total length, then the Complete Local Name (type 0x09). */
static void scan_response_hex(char out[32 * 3 + 1]) {
    uint8_t data[32] = {0};
    size_t len = strlen(g_improv_name);
    data[0] = (uint8_t)(len + 2);
    data[1] = (uint8_t)(len + 1);
    data[2] = 0x09;
    memcpy(data + 3, g_improv_name, len);
    for (int i = 0; i < 32; i++) sprintf(out + i * 3, "%02x ", data[i]);
}

static void apply_hci_ble_advertising(uint8_t state) {
    char cmd[1024], scan_rsp[32 * 3 + 1];
    scan_response_hex(scan_rsp);
    /*
     * Program the RTL8723DS BLE controller directly via HCI so that:
     * 0. Disable any competing BLE scan (0x08|0x000c = LE Set Scan Enable -> 0x00)
     * 1. Disable advertising briefly (required by BT spec before changing adv params)
     * 2. Advertising Interval: 100ms (0x00A0) Connectable Undirected (ADV_IND)
     * 3. Advertising Data (exact 31 bytes):
     *    - Flags (3B): 02 01 06 (LE General Discoverable, BR/EDR Not Supported)
     *    - Service Data 0x4677 (10B): 09 16 77 46 <state> 01 00 00 00 00
     *    - 128-bit Improv UUID (18B): 11 07 00 80 26 78 74 27 63 46 72 22 28 62 68 77 46 00
     * 4. Scan Response Data: Complete Local Name (g_improv_name)
     * 5. Re-enable LE Advertising (0x01)
     */
    snprintf(cmd, sizeof(cmd),
             "/usr/bin/hcitool -i hci0 cmd 0x08 0x000c 00 00 >/dev/null 2>&1; "
             "/usr/bin/hcitool -i hci0 cmd 0x08 0x000a 00 >/dev/null 2>&1; "
             "/usr/bin/hcitool -i hci0 cmd 0x08 0x0006 "
             "a0 00 a0 00 00 00 00 00 00 00 00 00 00 07 00 >/dev/null 2>&1; "
             "/usr/bin/hcitool -i hci0 cmd 0x08 0x0008 "
             "1f 02 01 06 "
             "09 16 77 46 %02x 01 00 00 00 00 "
             "11 07 00 80 26 78 74 27 63 46 72 22 28 62 68 77 46 00 >/dev/null 2>&1; "
             "/usr/bin/hcitool -i hci0 cmd 0x08 0x0009 %s>/dev/null 2>&1; "
             "/usr/bin/hcitool -i hci0 cmd 0x08 0x000a 01 >/dev/null 2>&1",
             state, scan_rsp);
    system(cmd);
}

static int has_active_le_connection(void) {
    FILE *fp = popen("/usr/bin/hcitool con 2>/dev/null", "r");
    if (!fp) return 0;
    char line[128];
    int connected = 0;
    while (fgets(line, sizeof(line), fp)) {
        if (strstr(line, "LE ") || strstr(line, "ACL ")) {
            connected = 1;
            break;
        }
    }
    pclose(fp);
    return connected;
}

static gboolean apply_hci_adv_oneshot(gpointer user_data) {
    (void)user_data;
    if (!has_active_le_connection()) {
        apply_hci_ble_advertising(g_daemon.current_state);
    }
    return G_SOURCE_REMOVE;
}

static gboolean ensure_hci_adv_periodic(gpointer user_data) {
    (void)user_data;
    /* Continuously evict any process that tries to grab Bluetooth while in recovery mode */
    evict_competing_bt_processes();
    if (!has_active_le_connection()) {
        apply_hci_ble_advertising(g_daemon.current_state);
    }
    return G_SOURCE_CONTINUE;
}

static void set_state(uint8_t new_state) {
    g_daemon.current_state = new_state;
    notify_characteristic_value(CHAR_STATE_PATH, UUID_CHAR_STATE, &new_state, 1);
    char buf[64];
    snprintf(buf, sizeof(buf), "State -> 0x%02X", new_state);
    log_kmsg(buf);
}

static void set_error(uint8_t new_error) {
    g_daemon.current_error = new_error;
    notify_characteristic_value(CHAR_ERROR_PATH, UUID_CHAR_ERROR, &new_error, 1);
    char buf[64];
    snprintf(buf, sizeof(buf), "Error -> 0x%02X", new_error);
    log_kmsg(buf);
}

static void send_rpc_result_url(const char *url) {
    uint8_t res[160];
    uint8_t url_len = (uint8_t)strlen(url);
    res[0] = CMD_WIFI_SETTINGS; /* 0x01 */
    res[1] = url_len + 1;       /* payload length: 1 byte len + string */
    res[2] = url_len;
    memcpy(&res[3], url, url_len);

    /* Trailing checksum: sum of all preceding bytes & 0xFF */
    uint32_t csum = 0;
    for (size_t i = 0; i < (size_t)(url_len + 3); i++) {
        csum += res[i];
    }
    res[url_len + 3] = (uint8_t)(csum & 0xFF);

    /* Cache for direct ReadValue calls */
    memcpy(g_daemon.last_result, res, url_len + 4);
    g_daemon.last_result_len = url_len + 4;

    notify_characteristic_value(CHAR_RESULT_PATH, UUID_CHAR_RESULT, res, url_len + 4);
}

static gboolean trigger_failover_sta_delayed(gpointer user_data) {
    (void)user_data;
    unlink("/tmp/ble_provisioning_active");
    system("/oem/wifi_failover.sh sta &");
    return G_SOURCE_REMOVE;
}

static gboolean check_wifi_connection(gpointer user_data);

static int g_wifi_attempts = 0;

static gboolean start_wifi_connect_async(gpointer user_data) {
    (void)user_data;
    g_wifi_attempts = 0;
    log_kmsg("[STA] Starting Wi-Fi station connection handoff from BLE Improv...");

    /* Switch wlan0 from SoftAP (hostapd) to Station (wpa_supplicant + dhcpcd) while keeping BLE up */
    int rc = system("killall -9 hostapd dnsmasq wpa_supplicant dhcpcd 2>/dev/null; "
                    "rm -f /var/run/wpa_supplicant/wlan0 /var/run/wpa_supplicant/wlan0.lock; "
                    "ifconfig p2p0 down 2>/dev/null; ifconfig wlan0 down 2>/dev/null; sleep 1; "
                    "ifconfig wlan0 0.0.0.0 up 2>/dev/null; sleep 1; "
                    "/usr/sbin/wpa_supplicant -B -i wlan0 -c /userdata/cfg/wpa_supplicant.conf >/tmp/wpa_start.log 2>&1; "
                    "sleep 1; "
                    "if [ -x /oem/apply_network.sh ]; then /oem/apply_network.sh >/tmp/apply_net.log 2>&1 & else /sbin/dhcpcd wlan0 -AL -t 30 2>/dev/null & fi");

    char logbuf[128];
    snprintf(logbuf, sizeof(logbuf), "[STA] Interface switch command finished with return code %d", rc);
    log_kmsg(logbuf);

    /* Start connection check loop (every 1 second) */
    g_timeout_add_seconds(1, check_wifi_connection, NULL);
    return G_SOURCE_REMOVE;
}

/* Background thread / timeout to connect to Wi-Fi */
static gboolean check_wifi_connection(gpointer user_data) {
    (void)user_data;
    g_wifi_attempts++;

    /* Check if wpa_state is COMPLETED and we have a valid IPv4 */
    FILE *fp = popen("wpa_cli -i wlan0 status 2>&1 | grep '^wpa_state=' | cut -d= -f2", "r");
    char state[32] = {0};
    if (fp) {
        if (fgets(state, sizeof(state), fp)) {
            state[strcspn(state, "\r\n")] = '\0';
        }
        pclose(fp);
    }

    FILE *ip_fp = popen("ifconfig wlan0 2>/dev/null | grep 'inet addr:' | awk '{print $2}' | cut -d: -f2", "r");
    char ip[64] = {0};
    if (ip_fp) {
        if (fgets(ip, sizeof(ip), ip_fp)) {
            ip[strcspn(ip, "\r\n")] = '\0';
        }
        pclose(ip_fp);
    }

    char logbuf[160];
    snprintf(logbuf, sizeof(logbuf), "[STA poll %d/35] wpa_state='%s', ip='%s'",
             g_wifi_attempts, state[0] ? state : "(none)", ip[0] ? ip : "(none)");
    log_kmsg(logbuf);

    if (strcmp(state, "COMPLETED") == 0) {
        if (strlen(ip) > 6 && strncmp(ip, "10.201", 6) != 0) {
            /* Connected successfully! */
            strncpy(g_daemon.last_ip, ip, sizeof(g_daemon.last_ip) - 1);
            set_state(STATE_PROVISIONED);
            set_error(ERROR_NONE);

            char url[128];
            snprintf(url, sizeof(url), "http://%s", ip);
            send_rpc_result_url(url);

            snprintf(logbuf, sizeof(logbuf), "SUCCESS! Provisioned on Wi-Fi with IP %s", ip);
            log_kmsg(logbuf);

            /* Audio notification */
            play_success_sound();

            /* Give BLE GATT notifications 2 seconds to flush to phone before shutting down BLE */
            g_timeout_add_seconds(2, trigger_failover_sta_delayed, NULL);

            g_wifi_attempts = 0;
            return G_SOURCE_REMOVE;
        }
    }

    if (g_wifi_attempts >= 35) { /* 35 seconds timeout */
        log_kmsg("Failed to connect to Wi-Fi (timeout: 35s reached without acquired station IP)");
        set_error(ERROR_UNABLE_TO_CONNECT);
        set_state(STATE_AUTHORIZED);
        /* Restore SoftAP without killing mixpad_ble_improv so connected BLE client keeps valid GATT handles */
        system("killall -9 wpa_supplicant dhcpcd 2>/dev/null; "
               "ifconfig wlan0 down 2>/dev/null; "
               "/usr/sbin/hostapd -B -e /dev/urandom /tmp/wifi_ap/hostapd.conf 2>/dev/null; sleep 1; "
               "ifconfig wlan0 10.201.126.1 netmask 255.255.255.0 up 2>/dev/null; "
               "/usr/sbin/dnsmasq -C /tmp/dnsmasq.conf 2>/dev/null");
        unlink("/tmp/ble_provisioning_active");
        g_wifi_attempts = 0;
        return G_SOURCE_REMOVE;
    }

    return G_SOURCE_CONTINUE; /* Keep polling */
}

static void handle_rpc_command(const uint8_t *data, size_t len) {
    if (len < 1) {
        set_error(ERROR_INVALID_RPC);
        return;
    }

    uint8_t cmd = data[0];
    if (cmd == CMD_IDENTIFY) {
        log_kmsg("RPC: Identify requested (5s)!");
        gboolean ui_handled = FALSE;
        if (g_daemon.conn) {
            GError *err = NULL;
            GVariant *res = g_dbus_connection_call_sync(
                g_daemon.conn,
                "org.mixpad.UI",
                "/org/mixpad/UI",
                "org.mixpad.UI",
                "BLEImprovIdentify",
                g_variant_new("(u)", (guint32)5000),
                G_VARIANT_TYPE("(b)"),
                G_DBUS_CALL_FLAGS_NONE,
                1000,
                NULL,
                &err);
            if (res) {
                g_variant_get(res, "(b)", &ui_handled);
                g_variant_unref(res);
            } else if (err) {
                g_error_free(err);
            }
        }
        if (!ui_handled) {
            play_audio_chime();
        }
        return;
    }

    if (cmd != CMD_WIFI_SETTINGS) {
        log_kmsg("RPC: Unknown command");
        set_error(ERROR_UNKNOWN_RPC);
        return;
    }

    /* Format: [0x01, data_len, ssid_len, ...ssid, pass_len, ...pass, (optional checksum)] */
    if (len < 3) {
        set_error(ERROR_INVALID_RPC);
        return;
    }

    uint8_t ssid_len = data[2];
    if (3 + (size_t)ssid_len > len) {
        set_error(ERROR_INVALID_RPC);
        return;
    }

    char ssid[65] = {0};
    memcpy(ssid, &data[3], ssid_len);

    size_t pass_idx = 3 + ssid_len;
    char pass[65] = {0};
    if (pass_idx < len) {
        uint8_t pass_len = data[pass_idx];
        if (pass_idx + 1 + pass_len <= len) {
            memcpy(pass, &data[pass_idx + 1], pass_len);
        }
    }

    char logbuf[160];
    snprintf(logbuf, sizeof(logbuf), "Received Wi-Fi credentials for SSID: '%s' (password length: %zu)", ssid, strlen(pass));
    log_kmsg(logbuf);

    if (g_daemon.test_mode) {
        log_kmsg("[TEST MODE] Dry-run active. Current Wi-Fi connection NOT changed.");
        /* Read current IP */
        FILE *ip_fp = popen("ifconfig wlan0 2>/dev/null | grep 'inet addr:' | awk '{print $2}' | cut -d: -f2", "r");
        char ip[64] = "192.168.1.231";
        if (ip_fp) {
            char line[64] = {0};
            if (fgets(line, sizeof(line), ip_fp)) {
                line[strcspn(line, "\r\n")] = '\0';
                if (strlen(line) > 6) strncpy(ip, line, sizeof(ip) - 1);
            }
            pclose(ip_fp);
        }

        set_state(STATE_PROVISIONED);
        set_error(ERROR_NONE);

        char url[128];
        snprintf(url, sizeof(url), "http://%s", ip);
        send_rpc_result_url(url);

        log_kmsg("[TEST MODE] Reported PROVISIONED with current IP to client.");
        play_success_sound();
        return;
    }

    set_state(STATE_PROVISIONING);
    set_error(ERROR_NONE);

    /* Tell wifi_failover.sh not to overwrite wlan0 with 10.201.126.1 while BLE is connecting */
    FILE *lockf = fopen("/tmp/ble_provisioning_active", "w");
    if (lockf) {
        fprintf(lockf, "1\n");
        fclose(lockf);
    }

    /* Write to /userdata/cfg/wpa_supplicant.conf */
    const char *wpa_path = "/userdata/cfg/wpa_supplicant.conf";
    int config_lock = mixpad_acquire_file_lock(wpa_path);
    FILE *f = config_lock >= 0 ? fopen("/userdata/cfg/wpa_supplicant.conf.tmp", "w") : NULL;
    if (!f) {
        if (config_lock >= 0) mixpad_release_file_lock(config_lock);
        log_kmsg("Failed to lock or open Wi-Fi credentials file");
        set_error(ERROR_UNABLE_TO_CONNECT);
        set_state(STATE_AUTHORIZED);
        unlink("/tmp/ble_provisioning_active");
        return;
    } else {
        fprintf(f, "ctrl_interface=/var/run/wpa_supplicant\n");
        fprintf(f, "update_config=1\n");
        fprintf(f, "bgscan=\"\"\n\n");
        fprintf(f, "network={\n");
        fprintf(f, "    ssid=\"%s\"\n", ssid);
        fprintf(f, "    scan_ssid=1\n");
        if (strlen(pass) > 0) {
            fprintf(f, "    psk=\"%s\"\n", pass);
            fprintf(f, "    key_mgmt=WPA-PSK\n");
        } else {
            fprintf(f, "    key_mgmt=NONE\n");
        }
        fprintf(f, "    priority=10\n");
        fprintf(f, "}\n");
        int saved = !ferror(f) && fflush(f) == 0 && fsync(fileno(f)) == 0;
        if (fclose(f) != 0) saved = 0;
        if (!saved || rename("/userdata/cfg/wpa_supplicant.conf.tmp", wpa_path) != 0) {
            unlink("/userdata/cfg/wpa_supplicant.conf.tmp");
            mixpad_release_file_lock(config_lock);
            log_kmsg("Failed to save Wi-Fi credentials");
            set_error(ERROR_UNABLE_TO_CONNECT);
            set_state(STATE_AUTHORIZED);
            unlink("/tmp/ble_provisioning_active");
            return;
        }
        mixpad_release_file_lock(config_lock);
        sync();

        /* BLE Improv always resets addressing to DHCP. */
        log_kmsg("Resetting network.json to DHCP via mixpad_update_network...");
        if (mixpad_update_network(ssid, 0, "", "", "", "") != 0) {
            log_kmsg("Failed to update network config; provisioning cancelled");
            set_error(ERROR_UNABLE_TO_CONNECT);
            set_state(STATE_AUTHORIZED);
            unlink("/tmp/ble_provisioning_active");
            return;
        }
        log_kmsg("Credentials & network.json saved successfully. Scheduling station connection...");
    }

    /* Schedule station connection asynchronously so D-Bus WriteValue returns immediately */
    g_timeout_add(100, start_wifi_connect_async, NULL);
}

/* -------------------------------------------------------------------------- */
/* D-Bus Method & Property Handlers                                           */
/* -------------------------------------------------------------------------- */

static void handle_char_method_call(GDBusConnection *conn, const gchar *sender,
                                    const gchar *object_path, const gchar *interface_name,
                                    const gchar *method_name, GVariant *parameters,
                                    GDBusMethodInvocation *invocation, gpointer user_data) {
    (void)conn; (void)sender; (void)interface_name; (void)user_data;

    if (strcmp(method_name, "ReadValue") == 0) {
        GVariantBuilder val_builder;
        g_variant_builder_init(&val_builder, G_VARIANT_TYPE("ay"));

        if (strcmp(object_path, CHAR_STATE_PATH) == 0) {
            g_variant_builder_add(&val_builder, "y", g_daemon.current_state);
        } else if (strcmp(object_path, CHAR_ERROR_PATH) == 0) {
            g_variant_builder_add(&val_builder, "y", g_daemon.current_error);
        } else if (strcmp(object_path, CHAR_CAPS_PATH) == 0) {
            g_variant_builder_add(&val_builder, "y", 0x01); /* Supports Identify */
        } else if (strcmp(object_path, CHAR_RESULT_PATH) == 0) {
            for (size_t i = 0; i < g_daemon.last_result_len; i++) {
                g_variant_builder_add(&val_builder, "y", g_daemon.last_result[i]);
            }
        }

        g_dbus_method_invocation_return_value(invocation, g_variant_new("(ay)", &val_builder));

    } else if (strcmp(method_name, "WriteValue") == 0) {
        GVariant *ay_var = g_variant_get_child_value(parameters, 0);
        gsize n_bytes = 0;
        const uint8_t *bytes = (const uint8_t *)g_variant_get_fixed_array(ay_var, &n_bytes, sizeof(uint8_t));

        if (strcmp(object_path, CHAR_RPC_PATH) == 0 && bytes && n_bytes > 0) {
            handle_rpc_command(bytes, n_bytes);
        }
        g_variant_unref(ay_var);
        g_dbus_method_invocation_return_value(invocation, NULL);

    } else if (strcmp(method_name, "StartNotify") == 0) {
        if (strcmp(object_path, CHAR_STATE_PATH) == 0) g_daemon.state_notifying = TRUE;
        if (strcmp(object_path, CHAR_ERROR_PATH) == 0) g_daemon.error_notifying = TRUE;
        if (strcmp(object_path, CHAR_RESULT_PATH) == 0) g_daemon.result_notifying = TRUE;
        g_dbus_method_invocation_return_value(invocation, NULL);

    } else if (strcmp(method_name, "StopNotify") == 0) {
        if (strcmp(object_path, CHAR_STATE_PATH) == 0) g_daemon.state_notifying = FALSE;
        if (strcmp(object_path, CHAR_ERROR_PATH) == 0) g_daemon.error_notifying = FALSE;
        if (strcmp(object_path, CHAR_RESULT_PATH) == 0) g_daemon.result_notifying = FALSE;
        g_dbus_method_invocation_return_value(invocation, NULL);
    }
}

static GVariant *handle_char_get_property(GDBusConnection *conn, const gchar *sender,
                                         const gchar *object_path, const gchar *interface_name,
                                         const gchar *property_name, GError **error,
                                         gpointer user_data) {
    (void)conn; (void)sender; (void)interface_name; (void)error; (void)user_data;

    if (strcmp(property_name, "UUID") == 0) {
        if (strcmp(object_path, CHAR_STATE_PATH) == 0) return g_variant_new_string(UUID_CHAR_STATE);
        if (strcmp(object_path, CHAR_ERROR_PATH) == 0) return g_variant_new_string(UUID_CHAR_ERROR);
        if (strcmp(object_path, CHAR_RPC_PATH) == 0) return g_variant_new_string(UUID_CHAR_RPC);
        if (strcmp(object_path, CHAR_RESULT_PATH) == 0) return g_variant_new_string(UUID_CHAR_RESULT);
        if (strcmp(object_path, CHAR_CAPS_PATH) == 0) return g_variant_new_string(UUID_CHAR_CAPS);
    } else if (strcmp(property_name, "Service") == 0) {
        return g_variant_new_object_path(SERVICE_PATH);
    } else if (strcmp(property_name, "Flags") == 0) {
        GVariantBuilder b;
        g_variant_builder_init(&b, G_VARIANT_TYPE("as"));
        if (strcmp(object_path, CHAR_RPC_PATH) == 0) {
            g_variant_builder_add(&b, "s", "write");
            g_variant_builder_add(&b, "s", "write-without-response");
        } else if (strcmp(object_path, CHAR_CAPS_PATH) == 0) {
            g_variant_builder_add(&b, "s", "read");
        } else {
            g_variant_builder_add(&b, "s", "read");
            g_variant_builder_add(&b, "s", "notify");
        }
        return g_variant_builder_end(&b);
    }
    return NULL;
}

/* ObjectManager.GetManagedObjects callback */
static void handle_root_method_call(GDBusConnection *conn, const gchar *sender,
                                    const gchar *object_path, const gchar *interface_name,
                                    const gchar *method_name, GVariant *parameters,
                                    GDBusMethodInvocation *invocation, gpointer user_data) {
    (void)conn; (void)sender; (void)object_path; (void)interface_name; (void)parameters; (void)user_data;

    if (strcmp(method_name, "GetManagedObjects") == 0) {
        GVariantBuilder root_b;
        g_variant_builder_init(&root_b, G_VARIANT_TYPE("a{oa{sa{sv}}}"));

        /* 1. Service Object */
        g_variant_builder_open(&root_b, G_VARIANT_TYPE("{oa{sa{sv}}}"));
        g_variant_builder_add(&root_b, "o", SERVICE_PATH);
        g_variant_builder_open(&root_b, G_VARIANT_TYPE("a{sa{sv}}"));
        g_variant_builder_open(&root_b, G_VARIANT_TYPE("{sa{sv}}"));
        g_variant_builder_add(&root_b, "s", "org.bluez.GattService1");
        g_variant_builder_open(&root_b, G_VARIANT_TYPE("a{sv}"));
        g_variant_builder_add(&root_b, "{sv}", "UUID", g_variant_new_string(UUID_IMPROV_SERVICE));
        g_variant_builder_add(&root_b, "{sv}", "Primary", g_variant_new_boolean(TRUE));
        g_variant_builder_close(&root_b); /* a{sv} */
        g_variant_builder_close(&root_b); /* {sa{sv}} */
        g_variant_builder_close(&root_b); /* a{sa{sv}} */
        g_variant_builder_close(&root_b); /* {oa{sa{sv}}} */

        /* Helper to add characteristic to GetManagedObjects */
        const char *chars[] = { CHAR_STATE_PATH, CHAR_ERROR_PATH, CHAR_RPC_PATH, CHAR_RESULT_PATH, CHAR_CAPS_PATH };
        const char *uuids[] = { UUID_CHAR_STATE, UUID_CHAR_ERROR, UUID_CHAR_RPC, UUID_CHAR_RESULT, UUID_CHAR_CAPS };

        for (int i = 0; i < 5; i++) {
            g_variant_builder_open(&root_b, G_VARIANT_TYPE("{oa{sa{sv}}}"));
            g_variant_builder_add(&root_b, "o", chars[i]);
            g_variant_builder_open(&root_b, G_VARIANT_TYPE("a{sa{sv}}"));
            g_variant_builder_open(&root_b, G_VARIANT_TYPE("{sa{sv}}"));
            g_variant_builder_add(&root_b, "s", "org.bluez.GattCharacteristic1");
            g_variant_builder_open(&root_b, G_VARIANT_TYPE("a{sv}"));
            g_variant_builder_add(&root_b, "{sv}", "UUID", g_variant_new_string(uuids[i]));
            g_variant_builder_add(&root_b, "{sv}", "Service", g_variant_new_object_path(SERVICE_PATH));

            GVariantBuilder flags_b;
            g_variant_builder_init(&flags_b, G_VARIANT_TYPE("as"));
            if (strcmp(chars[i], CHAR_RPC_PATH) == 0) {
                g_variant_builder_add(&flags_b, "s", "write");
                g_variant_builder_add(&flags_b, "s", "write-without-response");
            } else if (strcmp(chars[i], CHAR_CAPS_PATH) == 0) {
                g_variant_builder_add(&flags_b, "s", "read");
            } else {
                g_variant_builder_add(&flags_b, "s", "read");
                g_variant_builder_add(&flags_b, "s", "notify");
            }
            g_variant_builder_add(&root_b, "{sv}", "Flags", g_variant_builder_end(&flags_b));

            g_variant_builder_close(&root_b); /* a{sv} */
            g_variant_builder_close(&root_b); /* {sa{sv}} */
            g_variant_builder_close(&root_b); /* a{sa{sv}} */
            g_variant_builder_close(&root_b); /* {oa{sa{sv}}} */
        }

        g_dbus_method_invocation_return_value(invocation, g_variant_new("(a{oa{sa{sv}}})", &root_b));
    }
}

/* LE Advertisement Property Handler */
static GVariant *handle_adv_get_property(GDBusConnection *conn, const gchar *sender,
                                        const gchar *object_path, const gchar *interface_name,
                                        const gchar *property_name, GError **error,
                                        gpointer user_data) {
    (void)conn; (void)sender; (void)object_path; (void)interface_name; (void)error; (void)user_data;

    if (strcmp(property_name, "Type") == 0) {
        return g_variant_new_string("peripheral");
    } else if (strcmp(property_name, "ServiceUUIDs") == 0) {
        GVariantBuilder b;
        g_variant_builder_init(&b, G_VARIANT_TYPE("as"));
        g_variant_builder_add(&b, "s", UUID_IMPROV_SERVICE);
        return g_variant_builder_end(&b);
    } else if (strcmp(property_name, "ServiceData") == 0) {
        GVariantBuilder b;
        g_variant_builder_init(&b, G_VARIANT_TYPE("a{sv}"));

        GVariantBuilder data_b;
        g_variant_builder_init(&data_b, G_VARIANT_TYPE("ay"));
        g_variant_builder_add(&data_b, "y", g_daemon.current_state); /* 0x02 = AUTHORIZED */
        g_variant_builder_add(&data_b, "y", CAPABILITY_IDENTIFY);    /* 0x01 */
        g_variant_builder_add(&data_b, "y", 0x00);
        g_variant_builder_add(&data_b, "y", 0x00);
        g_variant_builder_add(&data_b, "y", 0x00);
        g_variant_builder_add(&data_b, "y", 0x00);

        g_variant_builder_add(&b, "{sv}", "00004677-0000-1000-8000-00805f9b34fb", g_variant_builder_end(&data_b));
        return g_variant_builder_end(&b);
    }
    return NULL;
}

static const GDBusInterfaceVTable root_vtable = {
    .method_call = handle_root_method_call,
};

static const GDBusInterfaceVTable char_vtable = {
    .method_call = handle_char_method_call,
    .get_property = handle_char_get_property,
};

static const GDBusInterfaceVTable adv_vtable = {
    .get_property = handle_adv_get_property,
};

static void on_adv_registered(GObject *source_object, GAsyncResult *res, gpointer user_data);

static gboolean retry_register_adv(gpointer user_data) {
    (void)user_data;
    if (!g_daemon.conn) return G_SOURCE_REMOVE;
    GVariantBuilder adv_opt_b;
    g_variant_builder_init(&adv_opt_b, G_VARIANT_TYPE("a{sv}"));
    g_dbus_connection_call(g_daemon.conn, BLUEZ_BUS_NAME, ADAPTER_PATH,
                           "org.bluez.LEAdvertisingManager1", "RegisterAdvertisement",
                           g_variant_new("(oa{sv})", ADV_PATH, &adv_opt_b),
                           NULL, G_DBUS_CALL_FLAGS_NONE, -1, NULL,
                           on_adv_registered, GINT_TO_POINTER(1));
    return G_SOURCE_REMOVE;
}

/* Asynchronous callback when LE Advertisement registration finishes */
static void on_adv_registered(GObject *source_object, GAsyncResult *res, gpointer user_data) {
    (void)source_object;
    GError *err = NULL;
    GVariant *result = g_dbus_connection_call_finish(g_daemon.conn, res, &err);
    if (!result) {
        log_kmsg("Warning: LEAdvertisingManager1.RegisterAdvertisement error");
        if (err) {
            char b[128]; snprintf(b, sizeof(b), "  %s", err->message); log_kmsg(b);
            g_error_free(err);
        }
        if (user_data == NULL) {
            g_timeout_add(1000, retry_register_adv, NULL);
        }
    } else {
        char b[128];
        snprintf(b, sizeof(b), "BLE Advertisement '%s' active (Improv UUID: ...-8000).", g_improv_name);
        log_kmsg(b);
        g_variant_unref(result);
    }

    /* Apply exact 31-byte Improv Advertising PDU + Scan Response + 100ms interval */
    apply_hci_ble_advertising(g_daemon.current_state);
    g_timeout_add(600, apply_hci_adv_oneshot, NULL);
    g_timeout_add(1500, apply_hci_adv_oneshot, NULL);
    if (user_data == NULL) {
        g_timeout_add_seconds(4, ensure_hci_adv_periodic, NULL);
    }
}

/* Asynchronous callback when GATT Application registration finishes */
static void on_app_registered(GObject *source_object, GAsyncResult *res, gpointer user_data) {
    (void)source_object; (void)user_data;
    GError *err = NULL;
    GVariant *result = g_dbus_connection_call_finish(g_daemon.conn, res, &err);
    if (!result) {
        log_kmsg("Warning: GattManager1.RegisterApplication error");
        if (err) {
            char b[128]; snprintf(b, sizeof(b), "  %s", err->message); log_kmsg(b);
            g_error_free(err);
        }
    } else {
        log_kmsg("Improv GATT Service registered successfully with BlueZ.");
        g_variant_unref(result);
    }

    /* 2. Register LE Advertisement asynchronously */
    GVariantBuilder adv_opt_b;
    g_variant_builder_init(&adv_opt_b, G_VARIANT_TYPE("a{sv}"));

    g_dbus_connection_call(g_daemon.conn, BLUEZ_BUS_NAME, ADAPTER_PATH,
                           "org.bluez.LEAdvertisingManager1", "RegisterAdvertisement",
                           g_variant_new("(oa{sv})", ADV_PATH, &adv_opt_b),
                           NULL, G_DBUS_CALL_FLAGS_NONE, -1, NULL,
                           on_adv_registered, NULL);
}

static void set_adapter_property(const char *prop_name, GVariant *value) {
    if (!g_daemon.conn) return;
    g_dbus_connection_call(g_daemon.conn,
                           BLUEZ_BUS_NAME,
                           ADAPTER_PATH,
                           "org.freedesktop.DBus.Properties",
                           "Set",
                           g_variant_new("(ssv)", "org.bluez.Adapter1", prop_name, value),
                           NULL,
                           G_DBUS_CALL_FLAGS_NONE,
                           -1,
                           NULL,
                           NULL,
                           NULL);
}

/* Register GATT application asynchronously (non-blocking) */
static gboolean register_with_bluez_idle(gpointer user_data) {
    (void)user_data;

    GVariantBuilder opt_b;
    g_variant_builder_init(&opt_b, G_VARIANT_TYPE("a{sv}"));

    g_dbus_connection_call(g_daemon.conn, BLUEZ_BUS_NAME, ADAPTER_PATH,
                           "org.bluez.GattManager1", "RegisterApplication",
                           g_variant_new("(oa{sv})", APP_PATH, &opt_b),
                           NULL, G_DBUS_CALL_FLAGS_NONE, -1, NULL,
                           on_app_registered, NULL);

    return G_SOURCE_REMOVE;
}

static gboolean power_on_and_register(gpointer user_data) {
    (void)user_data;

    /* Power on hci0 and enable discoverability ONLY while daemon runs */
    system("hciconfig hci0 up 2>/dev/null; hciconfig hci0 piscan 2>/dev/null");
    set_adapter_property("Powered", g_variant_new_boolean(TRUE));
    set_adapter_property("Alias", g_variant_new_string(g_improv_name));
    set_adapter_property("DiscoverableTimeout", g_variant_new_uint32(0));
    set_adapter_property("Discoverable", g_variant_new_boolean(TRUE));

    /* Give BlueZ 500ms to finish adapter power-up before registering GATT & LE Advertisement */
    g_timeout_add(500, register_with_bluez_idle, g_daemon.conn);
    return G_SOURCE_REMOVE;
}

static void on_signal(int sig) {
    (void)sig;
    if (g_daemon.loop) {
        g_main_loop_quit(g_daemon.loop);
    }
}

int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "--version") == 0) {
        puts(MIXPAD_VERSION);
        return 0;
    }
    memset(&g_daemon, 0, sizeof(g_daemon));
    const char *name = getenv("IMPROV_NAME"); /* set by wifi_failover.sh */
    if (name && *name) snprintf(g_improv_name, sizeof(g_improv_name), "%.*s", IMPROV_NAME_MAX, name);
    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--test") == 0 || strcmp(argv[i], "--dry-run") == 0) {
            g_daemon.test_mode = TRUE;
        }
    }

    if (g_daemon.test_mode) {
        log_kmsg("Starting MixPad D1 Improv Wi-Fi BLE Daemon [TEST MODE - Dry Run Active]...");
    } else {
        log_kmsg("Starting MixPad D1 Improv Wi-Fi BLE Provisioning Daemon...");
    }

    /* 1. Acquire Bluetooth recovery exclusivity lock */
    FILE *lockf = fopen(BLE_RECOVERY_LOCK, "w");
    if (lockf) {
        fprintf(lockf, "%d\n", (int)getpid());
        fclose(lockf);
    }

    /* 2. Forcefully evict any process currently holding AF_BLUETOOTH sockets or BLE proxies */
    evict_competing_bt_processes();

    /* 3. Ensure rtk_hciattach and bluetoothd are alive (and flush any stale D-Bus BLE proxy state) */
    system("if ! pidof rtk_hciattach >/dev/null 2>&1; then /oem/bt_server_init.sh >/dev/null 2>&1; fi; "
           "if ! pidof bluetoothd >/dev/null 2>&1; then /usr/libexec/bluetooth/bluetoothd -C -n -d -E >/dev/null 2>&1 & sleep 1; fi; "
           "hciconfig hci0 down 2>/dev/null");
    /* Ensure ALSA speaker routing is unmuted */
    system("amixer sset 'Playback Path' 'SPK_HP' 2>/dev/null");
    g_daemon.current_state = STATE_AUTHORIZED; /* Ready to receive Wi-Fi settings */
    g_daemon.current_error = ERROR_NONE;

    GError *err = NULL;
    g_daemon.conn = g_bus_get_sync(G_BUS_TYPE_SYSTEM, NULL, &err);
    if (!g_daemon.conn) {
        fprintf(stderr, "Failed to connect to D-Bus system bus: %s\n", err ? err->message : "unknown");
        return 1;
    }

    /* Introspection XMLs */
    static const char *objmgr_xml =
        "<node>"
        "  <interface name='org.freedesktop.DBus.ObjectManager'>"
        "    <method name='GetManagedObjects'>"
        "      <arg type='a{oa{sa{sv}}}' name='object_paths_interfaces_and_properties' direction='out'/>"
        "    </method>"
        "  </interface>"
        "</node>";

    static const char *char_xml =
        "<node>"
        "  <interface name='org.bluez.GattCharacteristic1'>"
        "    <method name='ReadValue'>"
        "      <arg type='a{sv}' name='options' direction='in'/>"
        "      <arg type='ay' name='value' direction='out'/>"
        "    </method>"
        "    <method name='WriteValue'>"
        "      <arg type='ay' name='value' direction='in'/>"
        "      <arg type='a{sv}' name='options' direction='in'/>"
        "    </method>"
        "    <method name='StartNotify'/>"
        "    <method name='StopNotify'/>"
        "    <property type='s' name='UUID' access='read'/>"
        "    <property type='o' name='Service' access='read'/>"
        "    <property type='as' name='Flags' access='read'/>"
        "  </interface>"
        "</node>";

    static const char *adv_xml =
        "<node>"
        "  <interface name='org.bluez.LEAdvertisement1'>"
        "    <property type='s' name='Type' access='read'/>"
        "    <property type='as' name='ServiceUUIDs' access='read'/>"
        "    <property type='a{sv}' name='ServiceData' access='read'/>"
        "  </interface>"
        "</node>";

    GDBusNodeInfo *objmgr_node = g_dbus_node_info_new_for_xml(objmgr_xml, NULL);
    GDBusNodeInfo *char_node = g_dbus_node_info_new_for_xml(char_xml, NULL);
    GDBusNodeInfo *adv_node = g_dbus_node_info_new_for_xml(adv_xml, NULL);

    /* Register ObjectManager on APP_PATH */
    g_dbus_connection_register_object(g_daemon.conn, APP_PATH,
                                     objmgr_node->interfaces[0],
                                     &root_vtable, NULL, NULL, NULL);

    /* Register Characteristics */
    const char *chars[] = { CHAR_STATE_PATH, CHAR_ERROR_PATH, CHAR_RPC_PATH, CHAR_RESULT_PATH, CHAR_CAPS_PATH };
    for (int i = 0; i < 5; i++) {
        g_dbus_connection_register_object(g_daemon.conn, chars[i],
                                         char_node->interfaces[0],
                                         &char_vtable, NULL, NULL, NULL);
    }

    /* Register Advertisement Object */
    g_dbus_connection_register_object(g_daemon.conn, ADV_PATH,
                                     adv_node->interfaces[0],
                                     &adv_vtable, NULL, NULL, NULL);

    g_daemon.loop = g_main_loop_new(NULL, FALSE);

    /* Schedule adapter power-up and BlueZ registration on first idle tick of main loop */
    g_idle_add(power_on_and_register, g_daemon.conn);

    log_kmsg("Event loop running. Ready for incoming BLE provisioning connections.");
    g_main_loop_run(g_daemon.loop);

    /* Turn off discoverability, LE advertising, and scan when stopping, and release lock */
    system("/usr/bin/hcitool -i hci0 cmd 0x08 0x000a 00 >/dev/null 2>&1; hciconfig hci0 noscan 2>/dev/null");
    set_adapter_property("Discoverable", g_variant_new_boolean(FALSE));
    unlink(BLE_RECOVERY_LOCK);
    log_kmsg("Daemon stopped. Discoverable disabled.");

    return 0;
}
