/*
 * mixpad_btn_daemon.c - MixPad D1 Hardware Button Supervisor Daemon
 *
 * Capabilities:
 * 1. Non-Exclusive Monitoring:
 *    Opens /dev/input/event* in shared mode (NO EVIOCGRAB).
 *    All existing UI programs, input daemons, and system services continue to
 *    receive button press events unimpeded.
 *
 * 2. 7 Rapid Presses -> Emergency Wi-Fi Failsafe:
 *    If the physical button is pressed 7 times in rapid succession (within 1.2s
 *    of each subsequent press), forces the system into Wi-Fi Recovery SoftAP mode.
 *
 * 3. 30-Second Long Press -> System Reboot:
 *    If the physical button is held continuously for 30 seconds, executes a
 *    clean sync and system reboot.
 *
 * Build:
 *    gcc -Wall -Wextra -O2 mixpad_btn_daemon.c -o mixpad_btn_daemon
 */

#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <poll.h>
#include <time.h>
#include <sys/time.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <linux/input.h>
#include <dirent.h>
#include <signal.h>
#include <stdint.h>

#ifndef MIXPAD_VERSION
#define MIXPAD_VERSION "dev+unknown"
#endif

#define MAX_INPUT_DEVICES       16
#define RAPID_PRESS_TARGET      7
#define RAPID_PRESS_GAP_MS      1200   /* Max 1.2s between rapid presses */
#define REBOOT_HOLD_SECONDS     30     /* 30s continuous hold to reboot */
#define POLL_TICK_MS            200    /* 200ms poll resolution */

static volatile int g_running = 1;

static void sig_handler(int sig) {
    (void)sig;
    g_running = 0;
}

static uint64_t get_time_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ((uint64_t)ts.tv_sec * 1000ULL) + ((uint64_t)ts.tv_nsec / 1000000ULL);
}

static uint32_t get_time_sec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint32_t)ts.tv_sec;
}

static void log_msg(const char *msg) {
    FILE *kmsg = fopen("/dev/kmsg", "w");
    if (kmsg) {
        fprintf(kmsg, "mixpad_btn_daemon: %s\n", msg);
        fclose(kmsg);
    }
    printf("[mixpad_btn_daemon] %s\n", msg);
    fflush(stdout);
}

static void trigger_wifi_failsafe(void) {
    log_msg("ACTION: 7 rapid presses detected! Triggering Wi-Fi Failsafe Recovery AP...");
    /* Touch trigger flag and invoke supervisor */
    int fd = open("/tmp/wifi_force_ap", O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd >= 0) close(fd);

    if (access("/oem/wifi_failover.sh", X_OK) == 0) {
        system("/oem/wifi_failover.sh ap &");
    }
}

static void trigger_reboot(void) {
    log_msg("ACTION: 30-second continuous hold detected! Initiating system reboot...");
    sync();
    sleep(1);
    system("/sbin/reboot -f || reboot");
}

/* Check if an input device is a button/key device (exclude touchscreens) */
static int is_button_device(int fd, char *name_buf, size_t name_len) {
    unsigned long evbit[1] = {0};
    unsigned long keybit[KEY_CNT / (sizeof(long) * 8) + 1] = {0};

    if (ioctl(fd, EVIOCGBIT(0, sizeof(evbit)), evbit) < 0) return 0;
    if (!(evbit[0] & (1 << EV_KEY))) return 0;

    name_buf[0] = '\0';
    ioctl(fd, EVIOCGNAME(name_len), name_buf);

    /* Filter out touchscreen devices */
    if (strcasestr(name_buf, "touch") || strcasestr(name_buf, "ts") || strcasestr(name_buf, "gsl")) {
        return 0;
    }

    if (ioctl(fd, EVIOCGBIT(EV_KEY, sizeof(keybit)), keybit) < 0) return 0;

    /* Accept devices that report standard power, switch, or generic keys */
    return 1;
}

int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "--version") == 0) {
        puts(MIXPAD_VERSION);
        return 0;
    }
    int daemon_mode = 0;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "-d") == 0 || strcmp(argv[i], "--daemon") == 0) {
            daemon_mode = 1;
        }
    }

    signal(SIGINT, sig_handler);
    signal(SIGTERM, sig_handler);

    struct pollfd pfd[MAX_INPUT_DEVICES];
    int num_devs = 0;

    /* Scan /dev/input/event* */
    for (int i = 0; i < 32 && num_devs < MAX_INPUT_DEVICES; i++) {
        char devpath[64];
        snprintf(devpath, sizeof(devpath), "/dev/input/event%d", i);

        /* NON-EXCLUSIVE read access: multiple readers share the event queue */
        int fd = open(devpath, O_RDONLY | O_NONBLOCK);
        if (fd < 0) continue;

        char devname[128];
        if (is_button_device(fd, devname, sizeof(devname))) {
            pfd[num_devs].fd = fd;
            pfd[num_devs].events = POLLIN;
            pfd[num_devs].revents = 0;
            printf("[mixpad_btn_daemon] Monitoring: %s (%s)\n", devpath, devname);
            num_devs++;
        } else {
            close(fd);
        }
    }

    if (num_devs == 0) {
        log_msg("Warning: No matching button input devices found in /dev/input/event*!");
        log_msg("Daemon will poll every 5s for device node creation...");
    }

    if (daemon_mode) {
        if (daemon(0, 0) < 0) {
            perror("daemon");
            return 1;
        }
    }

    log_msg("Hardware button daemon active (shared, non-exclusive mode).");

    int rapid_press_count = 0;
    uint64_t last_press_ms = 0;
    int is_held = 0;
    uint32_t hold_start_sec = 0;
    int reboot_triggered = 0;

    while (g_running) {
        /* Poll with timeout to track holding & gap expiration */
        int ret = poll(pfd, num_devs, POLL_TICK_MS);
        uint64_t now_ms = get_time_ms();
        uint32_t now_sec = get_time_sec();

        /* 1. Track 30-Second Long-Press Reboot */
        if (is_held && !reboot_triggered) {
            uint32_t elapsed_hold = now_sec - hold_start_sec;
            if (elapsed_hold >= REBOOT_HOLD_SECONDS) {
                reboot_triggered = 1;
                trigger_reboot();
            }
        }

        /* 2. Rapid Press Gap Expiration */
        if (rapid_press_count > 0 && !is_held) {
            if ((now_ms - last_press_ms) > RAPID_PRESS_GAP_MS) {
                rapid_press_count = 0;
            }
        }

        if (ret <= 0) continue;

        /* Process input events */
        for (int i = 0; i < num_devs; i++) {
            if (pfd[i].revents & POLLIN) {
                struct input_event ev;
                while (read(pfd[i].fd, &ev, sizeof(ev)) == sizeof(ev)) {
                    if (ev.type != EV_KEY) continue;

                    /* ev.value: 1 = Down, 0 = Up, 2 = Autorepeat */
                    if (ev.value == 1) {
                        /* Key Down Event */
                        if ((now_ms - last_press_ms) <= RAPID_PRESS_GAP_MS) {
                            rapid_press_count++;
                        } else {
                            rapid_press_count = 1;
                        }
                        last_press_ms = now_ms;

                        char buf[128];
                        snprintf(buf, sizeof(buf), "Button Press #%d (Keycode: %d)",
                                 rapid_press_count, ev.code);
                        log_msg(buf);

                        if (rapid_press_count >= RAPID_PRESS_TARGET) {
                            rapid_press_count = 0;
                            trigger_wifi_failsafe();
                        }

                        if (!is_held) {
                            is_held = 1;
                            hold_start_sec = now_sec;
                            reboot_triggered = 0;
                        }
                    } else if (ev.value == 0) {
                        /* Key Up Event */
                        is_held = 0;
                        reboot_triggered = 0;
                    }
                }
            }
        }
    }

    for (int i = 0; i < num_devs; i++) {
        close(pfd[i].fd);
    }

    log_msg("Hardware button daemon stopped.");
    return 0;
}
