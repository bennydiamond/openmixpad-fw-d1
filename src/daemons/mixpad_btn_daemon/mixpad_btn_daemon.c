/*
 * mixpad_btn_daemon.c - the 30-second hold: reboot the device, whatever state it is in.
 *
 * This is the emergency path, so it is written to depend on as little as possible:
 *
 *   - One small program reads the button's input device directly. No shell, no evtest, no pipe, no helper
 *     process is needed at the moment of the reboot.
 *   - It runs at real-time priority (SCHED_FIFO), with all its memory locked (mlockall), and at OOM score -1000,
 *     so a runaway UI can neither starve it of CPU, nor page it out, nor have it killed.
 *   - When the hold completes it asks the kernel for the reboot itself (reboot(2)). sync runs in a child
 *     process and is given three seconds: a wedged flash cannot stop the reboot.
 *   - Before it reboots it checks the key's real state with EVIOCGKEY, so a lost release event cannot cause a
 *     reboot nobody asked for.
 *
 * It does only this. The seven rapid presses (Wi-Fi recovery) stay in services/power-key.sh, and the userland
 * gestures belong to mixpad_buttond. If the kernel itself is hung, no process can help; the hardware watchdog
 * (armed and kicked by the keepalive loop in S50dropbear) resets the device after about 30 seconds.
 *
 * Usage: mixpad_btn_daemon [-d] [-t HOLD_SECONDS] [-n]
 *   -d  daemonize     -t  hold time, default 30     -n  dry run: log instead of rebooting (tests)
 */

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <sched.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/reboot.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#ifndef MIXPAD_VERSION
#define MIXPAD_VERSION "dev+unknown"
#endif

#define KEY_HOLD KEY_F2     /* the front button (gpio_keys, /dev/input/event3) */
#define MAX_DEVICES 8
#define SYNC_WAIT_MS 3000
#define RESCAN_MS 5000
#define RT_PRIORITY 50

static int kmsg_fd = -1;

static uint64_t now_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000u + (uint64_t)ts.tv_nsec / 1000000u;
}

static void say(const char *fmt, ...)
{
    char body[200], line[240];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(body, sizeof(body), fmt, ap);
    va_end(ap);
    int n = snprintf(line, sizeof(line), "mixpad_btn_daemon: %s\n", body);
    if (kmsg_fd >= 0 && n > 0) {
        if (write(kmsg_fd, line, (size_t)n) < 0) {
            /* nowhere to report it */
        }
    }
}

static void write_file(const char *path, const char *text)
{
    int fd = open(path, O_WRONLY);
    if (fd >= 0) {
        if (write(fd, text, strlen(text)) < 0) {
            /* best effort */
        }
        close(fd);
    }
}

/* The real-time, locked, unkillable setup. Each step is logged if it fails; none stops the daemon. */
static void harden(void)
{
    write_file("/proc/self/oom_score_adj", "-1000");

    struct sched_param sp = {.sched_priority = RT_PRIORITY};
    if (sched_setscheduler(0, SCHED_FIFO, &sp) < 0) {
        say("cannot set real-time priority: %s", strerror(errno));
    }
    if (mlockall(MCL_CURRENT | MCL_FUTURE) < 0) {
        say("cannot lock memory: %s", strerror(errno));
    }
}

static int key_down(unsigned long *bits, int code)
{
    return (bits[code / (8 * sizeof(long))] >> (code % (8 * sizeof(long)))) & 1;
}

/* Opens every input device that has the button and is not a touchscreen. Returns how many are open. */
static int scan_devices(int *fds)
{
    int n = 0;
    for (int i = 0; i < 32 && n < MAX_DEVICES; i++) {
        char path[48];
        snprintf(path, sizeof(path), "/dev/input/event%d", i);
        int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0) {
            continue;
        }
        unsigned long keys[KEY_MAX / (8 * sizeof(long)) + 1];
        char name[96] = "";
        memset(keys, 0, sizeof(keys));
        ioctl(fd, EVIOCGNAME(sizeof(name) - 1), name);
        if (ioctl(fd, EVIOCGBIT(EV_KEY, sizeof(keys)), keys) < 0 || !key_down(keys, KEY_HOLD) ||
            strcasestr(name, "touch") || strcasestr(name, "fts_ts")) {
            close(fd);
            continue;
        }
        say("watching %s (%s)", path, name);
        fds[n++] = fd;
    }
    return n;
}

/* True if any watched device reports the button as currently down. If the state cannot be read, assume down. */
static int button_still_down(const int *fds, int n)
{
    int unknown = 1;
    for (int i = 0; i < n; i++) {
        unsigned long state[KEY_MAX / (8 * sizeof(long)) + 1];
        memset(state, 0, sizeof(state));
        if (ioctl(fds[i], EVIOCGKEY(sizeof(state)), state) < 0) {
            continue;
        }
        unknown = 0;
        if (key_down(state, KEY_HOLD)) {
            return 1;
        }
    }
    return unknown;
}

static void reboot_now(void)
{
    say("hold reached: syncing for at most %d ms, then rebooting", SYNC_WAIT_MS);
    pid_t child = fork();
    if (child == 0) {
        sync();
        _exit(0);
    }
    if (child > 0) {
        for (int waited = 0; waited < SYNC_WAIT_MS; waited += 100) {
            if (waitpid(child, NULL, WNOHANG) != 0) {
                break;
            }
            usleep(100 * 1000);
        }
    }
    say("rebooting");
    reboot(RB_AUTOBOOT);
    /* reboot(2) should not return. If it did, the sysrq trigger is the other way into the kernel. */
    write_file("/proc/sys/kernel/sysrq", "1");
    write_file("/proc/sysrq-trigger", "b");
    for (;;) {
        pause();
    }
}

int main(int argc, char **argv)
{
    int hold_s = 30, dry_run = 0, daemonize = 0;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--version") == 0) {
            puts(MIXPAD_VERSION);
            return 0;
        } else if (strcmp(argv[i], "-d") == 0) {
            daemonize = 1;
        } else if (strcmp(argv[i], "-n") == 0) {
            dry_run = 1;
        } else if (strcmp(argv[i], "-t") == 0 && i + 1 < argc) {
            hold_s = atoi(argv[++i]);
        } else {
            fprintf(stderr, "usage: %s [-d] [-t hold_seconds] [-n]\n", argv[0]);
            return 2;
        }
    }
    if (hold_s < 1) {
        hold_s = 30;
    }
    if (daemonize && daemon(0, 0) < 0) {
        return 1;
    }

    kmsg_fd = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
    harden();
    say("%s active: %d s hold%s", MIXPAD_VERSION, hold_s, dry_run ? " (dry run)" : "");

    int fds[MAX_DEVICES], n = 0;
    int held = 0;
    uint64_t deadline = 0, next_scan = 0;

    for (;;) {
        uint64_t now = now_ms();
        if (n == 0 && now >= next_scan) {
            n = scan_devices(fds);
            next_scan = now + RESCAN_MS;
        }

        int timeout = n == 0 ? RESCAN_MS : -1;
        if (held) {
            timeout = deadline > now ? (int)(deadline - now) : 0;
        }

        struct pollfd pfd[MAX_DEVICES];
        for (int i = 0; i < n; i++) {
            pfd[i] = (struct pollfd){.fd = fds[i], .events = POLLIN};
        }
        int r = n > 0 ? poll(pfd, (nfds_t)n, timeout) : (usleep((useconds_t)timeout * 1000), 0);

        now = now_ms();
        if (held && now >= deadline) {
            if (button_still_down(fds, n)) {
                if (dry_run) {
                    say("dry run: would reboot now");
                    held = 0;
                } else {
                    reboot_now();
                }
            } else {
                say("no release event, but the button is up: cancelled");
                held = 0;
            }
        }
        if (r <= 0) {
            continue;
        }

        for (int i = 0; i < n; i++) {
            if (pfd[i].revents & (POLLERR | POLLHUP | POLLNVAL)) {
                /* The device went away: drop all, and look again. A held button on a vanished device is not a hold. */
                for (int j = 0; j < n; j++) {
                    close(fds[j]);
                }
                n = 0;
                held = 0;
                next_scan = 0;
                break;
            }
            if (!(pfd[i].revents & POLLIN)) {
                continue;
            }
            struct input_event ev;
            while (read(fds[i], &ev, sizeof(ev)) == (ssize_t)sizeof(ev)) {
                if (ev.type != EV_KEY || ev.code != KEY_HOLD) {
                    continue;
                }
                if (ev.value == 1 && !held) {
                    held = 1;
                    deadline = now_ms() + (uint64_t)hold_s * 1000u;
                } else if (ev.value == 0) {
                    held = 0;
                }
            }
        }
    }
}
