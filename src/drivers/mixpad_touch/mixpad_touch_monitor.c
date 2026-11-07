/**
 * mixpad_touch_monitor.c - Touchscreen Monitor & Gesture Analyzer for MixPad D1
 *
 * Hardware: FocalTech FT6336 Capacitive Touch Controller
 * Bus: I2C-1 (0xff190000) at 7-bit slave address 0x38
 * Input Device: /dev/input/event1 (fts_ts)
 * Resolution: 170 x 320 (X: 0..170, Y: 0..320)
 *
 * Features:
 *  - Real-time proactive LONG-PRESS detection (fires the moment 500ms is reached while STILL holding!)
 *  - Virtual Dimmer Slider Mode: Shows real-time 0-100% vertical brightness slider as you drag
 *  - Automatic gesture recognition: TAP, DOUBLE-TAP, LONG-PRESS, SWIPE (UP/DOWN/LEFT/RIGHT)
 *  - Edge-swipe detection: Top-Edge, Bottom-Edge, Left-Edge
 *  - Streaming RAW mode (-r) and JSON mode (-j) for automation
 *  - End-of-session statistics on Ctrl+C (SIGINT / SIGTERM)
 */

#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <stdbool.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <signal.h>
#include <time.h>
#include <errno.h>
#include <math.h>
#include <poll.h>
#include <sys/ioctl.h>
#include <sys/time.h>
#include <linux/input.h>

#define DEFAULT_DEVICE          "/dev/input/event1"
#define SCREEN_MAX_X            170
#define SCREEN_MAX_Y            320

/* Gesture Thresholds */
#define TAP_MAX_DIST            18      /* Max pixels moved to consider a tap */
#define TAP_MAX_TIME_MS         350     /* Max duration for a tap */
#define DOUBLE_TAP_MAX_GAP      300     /* Max gap between taps for double tap */
#define LONG_PRESS_TIME_MS      500     /* Min duration for long press to trigger */
#define SWIPE_MIN_DIST          35      /* Min pixels for a swipe */

/* ANSI Color codes */
#define ANSI_RESET              "\033[0m"
#define ANSI_BOLD               "\033[1m"
#define ANSI_CYAN               "\033[36m"
#define ANSI_GREEN              "\033[32m"
#define ANSI_YELLOW             "\033[33m"
#define ANSI_RED                "\033[31m"
#define ANSI_MAGENTA            "\033[35m"
#define ANSI_BLUE               "\033[34m"

typedef enum {
    MODE_PRETTY = 0,
    MODE_RAW,
    MODE_JSON
} output_mode_t;

typedef enum {
    TOUCH_STATE_IDLE = 0,
    TOUCH_STATE_DOWN,
    TOUCH_STATE_MOVE
} touch_state_t;

static volatile sig_atomic_t g_running = 1;

static void sig_handler(int sig) {
    (void)sig;
    g_running = 0;
}

static int parse_int(const char *s) {
    if (!s) return 0;
    while (*s == ' ' || *s == '\t' || *s == '\n' || *s == '\r') s++;
    int sign = 1;
    if (*s == '-') { sign = -1; s++; }
    else if (*s == '+') { s++; }
    long val = 0;
    while (*s >= '0' && *s <= '9') {
        val = val * 10 + (*s - '0');
        s++;
    }
    return (int)(sign * val);
}

static int64_t get_time_ms(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return ((int64_t)tv.tv_sec * 1000) + (tv.tv_usec / 1000);
}

static const char *get_screen_zone(int x, int y) {
    const char *v_zone;
    if (y < 100) v_zone = "Top";
    else if (y < 220) v_zone = "Center";
    else v_zone = "Bottom";

    const char *h_zone;
    if (x < 60) h_zone = "Left";
    else if (x < 110) h_zone = "Mid";
    else h_zone = "Right";

    static char buf[64];
    snprintf(buf, sizeof(buf), "%s-%s", v_zone, h_zone);
    return buf;
}

static int get_dimmer_percent(int y) {
    /* 320 at bottom = 0%, 0 at top = 100% */
    int pct = ((SCREEN_MAX_Y - y) * 100) / SCREEN_MAX_Y;
    if (pct < 0) pct = 0;
    if (pct > 100) pct = 100;
    return pct;
}

static void print_usage(const char *prog) {
    printf("MixPad D1 Touchscreen (FocalTech FT6336) Monitor\n");
    printf("Usage: %s [OPTIONS]\n\n", prog);
    printf("Options:\n");
    printf("  -d, --device <path>   Input event device path (default: %s)\n", DEFAULT_DEVICE);
    printf("  -c, --count <n>       Exit after n touch cycles (press + release)\n");
    printf("  -r, --raw             Stream raw input events (type, code, value)\n");
    printf("  -j, --json            Stream JSON events for touch and gestures\n");
    printf("  -h, --help            Show this help message\n\n");
}

int main(int argc, char *argv[]) {
    const char *dev_path = DEFAULT_DEVICE;
    output_mode_t mode = MODE_PRETTY;
    int max_touch_count = 0;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "--help") == 0) {
            print_usage(argv[0]);
            return 0;
        } else if ((strcmp(argv[i], "-d") == 0 || strcmp(argv[i], "--device") == 0) && i + 1 < argc) {
            dev_path = argv[++i];
        } else if ((strcmp(argv[i], "-c") == 0 || strcmp(argv[i], "--count") == 0) && i + 1 < argc) {
            max_touch_count = parse_int(argv[++i]);
        } else if (strcmp(argv[i], "-r") == 0 || strcmp(argv[i], "--raw") == 0) {
            mode = MODE_RAW;
        } else if (strcmp(argv[i], "-j") == 0 || strcmp(argv[i], "--json") == 0) {
            mode = MODE_JSON;
        } else {
            fprintf(stderr, "Unknown argument: %s\n", argv[i]);
            print_usage(argv[0]);
            return 1;
        }
    }

    int fd = open(dev_path, O_RDONLY | O_NONBLOCK);
    if (fd < 0) {
        fprintf(stderr, "Error opening %s: %s (errno %d)\n", dev_path, strerror(errno), errno);
        return 1;
    }

    char name[256] = "Unknown";
    ioctl(fd, EVIOCGNAME(sizeof(name)), name);

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = sig_handler;
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);

    if (mode == MODE_PRETTY) {
        printf(ANSI_BOLD "=========================================================================\n");
        printf(" MixPad D1 Touchscreen Monitor (FocalTech FT6336)\n");
        printf("=========================================================================\n" ANSI_RESET);
        printf("Device Node     : %s (\"%s\")\n", dev_path, name);
        printf("Active Range    : X: 0..%d, Y: 0..%d (Portrait 170x320)\n", SCREEN_MAX_X, SCREEN_MAX_Y);
        printf("Real-time Engine: Proactive Long-Press (at 500ms), Fader Slider, Swipes\n");
        printf("Control         : Touch screen to test. Press Ctrl+C to finish.\n");
        printf("-------------------------------------------------------------------------\n");
        fflush(stdout);
    }

    touch_state_t state = TOUCH_STATE_IDLE;
    int cur_x = 0, cur_y = 0;
    int start_x = 0, start_y = 0;
    int last_x = 0, last_y = 0;
    int cur_area = 0;
    int tracking_id = -1;
    bool btn_touch = false;
    bool long_press_fired = false;
    int64_t start_time = 0;
    int64_t last_tap_time = 0;
    int move_points = 0;

    int total_touches = 0;
    int total_taps = 0;
    int total_double_taps = 0;
    int total_long_presses = 0;
    int total_swipes = 0;
    int min_observed_x = 9999, max_observed_x = -1;
    int min_observed_y = 9999, max_observed_y = -1;
    int max_observed_area = 0;

    struct pollfd pfd;
    pfd.fd = fd;
    pfd.events = POLLIN;

    while (g_running) {
        int timeout_ms = 100;

        /* If finger is down and long press hasn't fired yet, set timeout to exact 500ms mark */
        if (state != TOUCH_STATE_IDLE && !long_press_fired) {
            int64_t elapsed = get_time_ms() - start_time;
            if (elapsed < LONG_PRESS_TIME_MS) {
                timeout_ms = (int)(LONG_PRESS_TIME_MS - elapsed);
                if (timeout_ms < 1) timeout_ms = 1;
            } else {
                timeout_ms = 0;
            }
        }

        int ret = poll(&pfd, 1, timeout_ms);
        if (ret < 0) {
            if (errno == EINTR) continue;
            break;
        }

        int64_t now = get_time_ms();

        /* Check for proactive in-flight LONG PRESS while still held down */
        if (state != TOUCH_STATE_IDLE && !long_press_fired) {
            int dx = cur_x - start_x;
            int dy = cur_y - start_y;
            int dist_sq = dx * dx + dy * dy;

            if (dist_sq <= (TAP_MAX_DIST * TAP_MAX_DIST) && (now - start_time) >= LONG_PRESS_TIME_MS) {
                long_press_fired = true;
                total_long_presses++;

                if (mode == MODE_JSON) {
                    printf("{\"event\":\"LONG_PRESS_FIRED\",\"x\":%d,\"y\":%d,\"hold_time\":%lld}\n",
                           cur_x, cur_y, (long long)(now - start_time));
                    fflush(stdout);
                } else {
                    printf(ANSI_BOLD ANSI_MAGENTA ">>> [LONG PRESS ACTIVE] <<<  " ANSI_RESET
                           "Point: (%3d, %3d) | Held: %lldms | (Finger STILL on screen!)\n",
                           cur_x, cur_y, (long long)(now - start_time));
                    fflush(stdout);
                }
            }
        }

        if (ret == 0) {
            /* Timeout: no new events, loop back to handle any timing checks */
            continue;
        }

        struct input_event ev;
        ssize_t n = read(fd, &ev, sizeof(ev));
        if (n < (ssize_t)sizeof(ev)) {
            continue;
        }

        if (mode == MODE_RAW) {
            printf("type: 0x%04x, code: 0x%04x, value: %d\n", ev.type, ev.code, ev.value);
            fflush(stdout);
            continue;
        }

        if (ev.type == EV_ABS) {
            if (ev.code == ABS_MT_POSITION_X) {
                cur_x = ev.value;
            } else if (ev.code == ABS_MT_POSITION_Y) {
                cur_y = ev.value;
            } else if (ev.code == ABS_MT_TOUCH_MAJOR) {
                cur_area = ev.value;
            } else if (ev.code == ABS_MT_TRACKING_ID) {
                tracking_id = ev.value;
            }
        } else if (ev.type == EV_KEY) {
            if (ev.code == BTN_TOUCH) {
                btn_touch = (ev.value != 0);
            }
        } else if (ev.type == EV_SYN && ev.code == SYN_REPORT) {
            now = get_time_ms();

            if (tracking_id >= 0 && btn_touch) {
                if (state == TOUCH_STATE_IDLE) {
                    /* TOUCH DOWN */
                    state = TOUCH_STATE_DOWN;
                    start_x = cur_x;
                    start_y = cur_y;
                    last_x = cur_x;
                    last_y = cur_y;
                    start_time = now;
                    move_points = 0;
                    long_press_fired = false;

                    total_touches++;
                    if (cur_x < min_observed_x) min_observed_x = cur_x;
                    if (cur_x > max_observed_x) max_observed_x = cur_x;
                    if (cur_y < min_observed_y) min_observed_y = cur_y;
                    if (cur_y > max_observed_y) max_observed_y = cur_y;
                    if (cur_area > max_observed_area) max_observed_area = cur_area;

                    if (mode == MODE_JSON) {
                        printf("{\"event\":\"DOWN\",\"x\":%d,\"y\":%d,\"fader_pct\":%d,\"area\":%d,\"time\":%lld}\n",
                               cur_x, cur_y, get_dimmer_percent(cur_y), cur_area, (long long)now);
                        fflush(stdout);
                    } else {
                        printf(ANSI_GREEN "[Touch DOWN] " ANSI_RESET "Point: (" ANSI_BOLD "%3d" ANSI_RESET ", " ANSI_BOLD "%3d" ANSI_RESET ") | Fader: " ANSI_BOLD "%3d%%" ANSI_RESET " | Area: %2d | Zone: %-12s\n",
                               cur_x, cur_y, get_dimmer_percent(cur_y), cur_area, get_screen_zone(cur_x, cur_y));
                        fflush(stdout);
                    }
                } else {
                    /* TOUCH MOVE */
                    if (cur_x != last_x || cur_y != last_y) {
                        state = TOUCH_STATE_MOVE;
                        move_points++;
                        last_x = cur_x;
                        last_y = cur_y;

                        if (cur_x < min_observed_x) min_observed_x = cur_x;
                        if (cur_x > max_observed_x) max_observed_x = cur_x;
                        if (cur_y < min_observed_y) min_observed_y = cur_y;
                        if (cur_y > max_observed_y) max_observed_y = cur_y;
                        if (cur_area > max_observed_area) max_observed_area = cur_area;

                        int dx = cur_x - start_x;
                        int dy = cur_y - start_y;
                        int elapsed = (int)(now - start_time);
                        int fader_pct = get_dimmer_percent(cur_y);

                        if (mode == MODE_JSON) {
                            printf("{\"event\":\"MOVE\",\"x\":%d,\"y\":%d,\"fader_pct\":%d,\"dx\":%d,\"dy\":%d,\"time\":%lld}\n",
                                   cur_x, cur_y, fader_pct, dx, dy, (long long)now);
                            fflush(stdout);
                        } else {
                            if (move_points % 2 == 0) {
                                printf(ANSI_CYAN "[Touch MOVE] " ANSI_RESET "Point: (%3d, %3d) | Fader: " ANSI_BOLD "%3d%%" ANSI_RESET " | Delta: (%+3d, %+3d) | Elapsed: %3dms\n",
                                       cur_x, cur_y, fader_pct, dx, dy, elapsed);
                                fflush(stdout);
                            }
                        }
                    }
                }
            } else if ((tracking_id == -1 || !btn_touch) && state != TOUCH_STATE_IDLE) {
                /* TOUCH UP */
                int dx = cur_x - start_x;
                int dy = cur_y - start_y;
                int dist_sq = dx * dx + dy * dy;
                int dist = (int)sqrt((double)dist_sq);
                int duration_ms = (int)(now - start_time);

                const char *gesture = "UNKNOWN";
                const char *color = ANSI_YELLOW;

                if (long_press_fired) {
                    gesture = "RELEASE AFTER LONG PRESS";
                    color = ANSI_MAGENTA;
                } else if (dist <= TAP_MAX_DIST) {
                    if (now - last_tap_time <= DOUBLE_TAP_MAX_GAP) {
                        gesture = "DOUBLE TAP";
                        color = ANSI_GREEN;
                        total_double_taps++;
                        last_tap_time = 0;
                    } else {
                        gesture = "TAP";
                        color = ANSI_GREEN;
                        total_taps++;
                        last_tap_time = now;
                    }
                } else if (dist >= SWIPE_MIN_DIST) {
                    total_swipes++;
                    /* Check edge swipes */
                    if (start_y <= 15 && dy > 40) {
                        gesture = "EDGE SWIPE (FROM TOP BEZEL)";
                        color = ANSI_CYAN;
                    } else if (start_y >= (SCREEN_MAX_Y - 15) && dy < -40) {
                        gesture = "EDGE SWIPE (FROM BOTTOM BEZEL)";
                        color = ANSI_CYAN;
                    } else if (abs(dx) > abs(dy)) {
                        gesture = (dx > 0) ? "SWIPE RIGHT" : "SWIPE LEFT";
                        color = ANSI_CYAN;
                    } else {
                        gesture = (dy > 0) ? "SWIPE DOWN" : "SWIPE UP";
                        color = ANSI_CYAN;
                    }
                } else {
                    gesture = "DRAG & RELEASE";
                    color = ANSI_YELLOW;
                }

                if (mode == MODE_JSON) {
                    printf("{\"event\":\"UP\",\"gesture\":\"%s\",\"x\":%d,\"y\":%d,\"fader_pct\":%d,\"dx\":%d,\"dy\":%d,\"dist\":%d,\"duration_ms\":%d}\n",
                           gesture, cur_x, cur_y, get_dimmer_percent(cur_y), dx, dy, dist, duration_ms);
                    fflush(stdout);
                } else {
                    printf(ANSI_BOLD "%s[Touch UP]   " ANSI_RESET "Gesture: %s%-30s" ANSI_RESET " | Point: (%3d, %3d) | Dist: %3dpx | Time: %3dms\n",
                           color, color, gesture, cur_x, cur_y, dist, duration_ms);
                    printf("-------------------------------------------------------------------------\n");
                    fflush(stdout);
                }

                state = TOUCH_STATE_IDLE;
                long_press_fired = false;

                if (max_touch_count > 0 && total_touches >= max_touch_count) {
                    break;
                }
            }
        }
    }

    close(fd);

    if (mode == MODE_PRETTY) {
        printf("\n" ANSI_BOLD "=========================================================================\n");
        printf(" Touchscreen Session Summary:\n");
        printf("   Total Touches  : %d\n", total_touches);
        printf("   Taps           : %d (Double Taps: %d)\n", total_taps, total_double_taps);
        printf("   Long Presses   : %d\n", total_long_presses);
        printf("   Swipes         : %d\n", total_swipes);
        if (total_touches > 0) {
            printf("   Observed X Span: %d to %d (Resolution limit: 0..%d)\n",
                   min_observed_x, max_observed_x, SCREEN_MAX_X);
            printf("   Observed Y Span: %d to %d (Resolution limit: 0..%d)\n",
                   min_observed_y, max_observed_y, SCREEN_MAX_Y);
            printf("   Max Touch Area : %d (0..255)\n", max_observed_area);
        }
        printf("=========================================================================\n" ANSI_RESET);
    }

    return 0;
}
