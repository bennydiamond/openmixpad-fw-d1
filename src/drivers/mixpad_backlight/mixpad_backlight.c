/**
 * mixpad_backlight.c - Backlight & Display Brightness Controller for MixPad D1
 *
 * Hardware: Broadchip BCT3220 Backlight LED Controller
 * Interface: /sys/class/backlight/backlight/
 *
 * Kernel Driver Architecture (Reverse-Engineered from gpio_backlight_update_status):
 *  - Sysfs range: 0..255 (max_brightness = 255)
 *  - Physical Driver: 1-Wire Single-Wire Pulse Protocol on GPIO 16 (bl_en)
 *  - Hardware Quantization: The kernel divides brightness by 32 into 8 discrete hardware current levels:
 *      Level = min(8, (brightness / 32) + 1)
 *      Level 0: brightness = 0         -> 0 mA (Completely OFF)
 *      Level 1: brightness = 1..31     -> ~2.5 mA (Lowest non-zero hardware floor: ~12.5% current)
 *      Level 2: brightness = 32..63    -> ~5.0 mA
 *      Level 3: brightness = 64..95    -> ~7.5 mA
 *      Level 4: brightness = 96..127   -> ~10.0 mA (50%)
 *      Level 5: brightness = 128..159  -> ~12.5 mA
 *      Level 6: brightness = 160..191  -> ~15.0 mA
 *      Level 7: brightness = 192..223  -> ~17.5 mA
 *      Level 8: brightness = 224..255  -> ~20.0 mA (100% full intensity)
 *
 *  Note on 1%:
 *    Because the BCT3220 chip only has 8 discrete current steps, setting 1% (raw value 2)
 *    selects Level 1 (the lowest non-zero step = ~12.5% current). To turn the screen fully
 *    dark, set brightness to 0 or use 'off' (bl_power = 4).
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

#define BACKLIGHT_SYSFS_DIR     "/sys/class/backlight/backlight"
#define BRIGHTNESS_FILE         BACKLIGHT_SYSFS_DIR "/brightness"
#define ACTUAL_BRIGHTNESS_FILE  BACKLIGHT_SYSFS_DIR "/actual_brightness"
#define MAX_BRIGHTNESS_FILE     BACKLIGHT_SYSFS_DIR "/max_brightness"
#define BL_POWER_FILE           BACKLIGHT_SYSFS_DIR "/bl_power"
#define LIGHT_SENSOR_FILE       "/sys/class/sensor_class/light_value"

#define DEFAULT_MAX_BRIGHTNESS  255
#define NUM_HARDWARE_LEVELS     8
#define DEFAULT_FADE_DURATION_MS 350
#define DEFAULT_FADE_STEPS      20
#define DEFAULT_BAR_WIDTH       28

/* ANSI Color codes */
#define ANSI_RESET              "\033[0m"
#define ANSI_BOLD               "\033[1m"
#define ANSI_CYAN               "\033[36m"
#define ANSI_GREEN              "\033[32m"
#define ANSI_YELLOW             "\033[33m"
#define ANSI_RED                "\033[31m"
#define ANSI_MAGENTA            "\033[35m"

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

static int read_sysfs_int(const char *path) {
    char buf[64];
    int fd = open(path, O_RDONLY);
    if (fd < 0) return -1;
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return -1;
    buf[n] = '\0';
    return parse_int(buf);
}

static int write_sysfs_int(const char *path, int val) {
    char buf[64];
    int len = snprintf(buf, sizeof(buf), "%d\n", val);
    int fd = open(path, O_WRONLY);
    if (fd < 0) return -1;
    ssize_t n = write(fd, buf, len);
    close(fd);
    return (n == len) ? 0 : -1;
}

static int get_max_brightness(void) {
    int max = read_sysfs_int(MAX_BRIGHTNESS_FILE);
    return (max > 0) ? max : DEFAULT_MAX_BRIGHTNESS;
}

static int get_brightness(void) {
    int cur = read_sysfs_int(ACTUAL_BRIGHTNESS_FILE);
    if (cur < 0) cur = read_sysfs_int(BRIGHTNESS_FILE);
    return cur;
}

static int get_power_state(void) {
    return read_sysfs_int(BL_POWER_FILE);
}

static int set_power_state(int power_val) {
    return write_sysfs_int(BL_POWER_FILE, power_val);
}

static int calc_hw_level(int raw_val) {
    if (raw_val <= 0) return 0;
    int lvl = (raw_val / 32) + 1;
    if (lvl > NUM_HARDWARE_LEVELS) lvl = NUM_HARDWARE_LEVELS;
    return lvl;
}

static int set_brightness(int val) {
    int max = get_max_brightness();
    if (val < 0) val = 0;
    if (val > max) val = max;

    if (val > 0 && get_power_state() != 0) {
        set_power_state(0);
    }

    return write_sysfs_int(BRIGHTNESS_FILE, val);
}

static void render_bar(char *out, size_t out_sz, int val, int max_val, int width) {
    if (width <= 0) { out[0] = '\0'; return; }
    int filled = (val * width) / max_val;
    if (filled > width) filled = width;
    if (filled < 0) filled = 0;

    size_t pos = 0;
    out[pos++] = '[';
    for (int i = 0; i < width && pos + 4 < out_sz; i++) {
        if (i < filled) {
            out[pos++] = 0xe2; out[pos++] = 0x96; out[pos++] = 0x88;
        } else {
            out[pos++] = 0xe2; out[pos++] = 0x96; out[pos++] = 0x91;
        }
    }
    if (pos < out_sz - 1) out[pos++] = ']';
    out[pos] = '\0';
}

static void print_status(bool json_mode) {
    int cur = get_brightness();
    int max = get_max_brightness();
    int pwr = get_power_state();
    bool is_on = (pwr == 0 && cur > 0);
    int pct = (cur * 100) / max;
    int hw_level = is_on ? calc_hw_level(cur) : 0;

    if (json_mode) {
        printf("{\"power\":\"%s\",\"brightness\":%d,\"max_brightness\":%d,\"percent\":%d,\"hw_level\":%d}\n",
               is_on ? "ON" : "OFF", cur, max, pct, hw_level);
        return;
    }

    char bar_buf[128];
    render_bar(bar_buf, sizeof(bar_buf), cur, max, DEFAULT_BAR_WIDTH);

    printf(ANSI_BOLD "=========================================================================\n");
    printf(" MixPad D1 Backlight & Display Status\n");
    printf("=========================================================================\n" ANSI_RESET);
    printf("Power State : %s%s" ANSI_RESET " (bl_power = %d)\n",
           is_on ? ANSI_GREEN "POWER ON" : ANSI_RED "POWER OFF / BLANKED", is_on ? "" : "", pwr);
    printf("Brightness  : " ANSI_BOLD "%3d" ANSI_RESET " / %d (" ANSI_BOLD "%3d%%" ANSI_RESET ")\n",
           cur, max, pct);
    printf("HW Level    : " ANSI_BOLD "Step %d of %d" ANSI_RESET " (Broadchip BCT3220 1-Wire pulse step)\n",
           hw_level, NUM_HARDWARE_LEVELS);
    printf("Visual Meter: %s\n", bar_buf);
    printf("-------------------------------------------------------------------------\n");
    printf("Hardware Note: The BCT3220 driver divides brightness into 8 discrete steps.\n");
    printf("               Step 1 (brightness 1..31) is ~12.5%% current (floor).\n");
    printf("               To turn the screen completely dark, use 'off' or set to 0.\n");
    printf("=========================================================================\n");
}

static int fade_to(int target_val, int duration_ms) {
    int current_val = get_brightness();
    int max = get_max_brightness();
    if (target_val < 0) target_val = 0;
    if (target_val > max) target_val = max;

    if (duration_ms <= 0) {
        return set_brightness(target_val);
    }

    int steps = DEFAULT_FADE_STEPS;
    int step_delay_us = (duration_ms * 1000) / steps;
    if (step_delay_us < 5000) step_delay_us = 5000;

    if (target_val > 0 && get_power_state() != 0) {
        set_power_state(0);
    }

    for (int i = 1; i <= steps && g_running; i++) {
        double progress = (double)i / steps;
        double factor = 0.5 * (1.0 - cos(progress * M_PI));
        int val = (int)(current_val + (target_val - current_val) * factor);
        write_sysfs_int(BRIGHTNESS_FILE, val);
        usleep(step_delay_us);
    }

    int res = set_brightness(target_val);
    if (target_val == 0) {
        set_power_state(4);
    }
    return res;
}

static void run_auto_brightness(void) {
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = sig_handler;
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);

    int max_b = get_max_brightness();

    printf(ANSI_BOLD "=========================================================================\n");
    printf(" MixPad D1 Auto-Brightness Daemon (Light Sensor -> Screen Backlight)\n");
    printf("=========================================================================\n" ANSI_RESET);
    printf("Sensor Source: %s\n", LIGHT_SENSOR_FILE);
    printf("Mapping      : 8 Hardware Discrete Levels with Hysteresis & Smoothing\n");
    printf("Press Ctrl+C to terminate auto-brightness daemon.\n");
    printf("-------------------------------------------------------------------------\n");
    fflush(stdout);

    int last_hw_level = -1;

    while (g_running) {
        int raw_lux_count = read_sysfs_int(LIGHT_SENSOR_FILE);
        if (raw_lux_count >= 0) {
            double lux = raw_lux_count * 0.100;

            int target_level;
            if (lux < 5.0)       target_level = 1;  /* Pitch dark: Step 1 (12.5% minimum non-zero) */
            else if (lux < 25.0) target_level = 2;  /* Very dim */
            else if (lux < 80.0) target_level = 3;  /* Dim room */
            else if (lux < 200.0) target_level = 4; /* Ambient indoor */
            else if (lux < 400.0) target_level = 5; /* Office desk */
            else if (lux < 700.0) target_level = 6; /* Bright office */
            else if (lux < 1200.0) target_level = 7;/* Studio */
            else target_level = 8;                  /* Full sun / direct light */

            if (target_level != last_hw_level) {
                last_hw_level = target_level;
                /* Map level to nominal brightness center: (level * 32) - 16 */
                int b_val = (target_level == 8) ? max_b : (target_level * 32 - 16);
                set_brightness(b_val);
                printf("[Auto-BL] Ambient: %5.1f lx -> Step %d of 8 (Brightness: %3d / %d)\n",
                       lux, target_level, b_val, max_b);
                fflush(stdout);
            }
        }

        usleep(300000);
    }

    printf("\nAuto-brightness stopped.\n");
}

static void print_usage(const char *prog) {
    printf("MixPad D1 Backlight & Brightness Control Utility\n");
    printf("Usage: %s <COMMAND> [OPTIONS]\n\n", prog);
    printf("Commands:\n");
    printf("  status                    Display current backlight status and visual meter (default)\n");
    printf("  on                        Turn backlight ON\n");
    printf("  off                       Turn backlight OFF (blanks screen completely, 0 mA)\n");
    printf("  toggle                    Toggle between ON and OFF\n");
    printf("  set <value>               Set brightness: 0..255 or percentage 0%%..100%%\n");
    printf("                            Examples: '%s set 180' or '%s set 75%%'\n", prog, prog);
    printf("  level <1..8>              Set physical hardware current step (1 = 12.5%% floor, 8 = 100%%)\n");
    printf("  fade <value> [ms]         Smoothly ramp brightness over duration (default: 350ms)\n");
    printf("                            Examples: '%s fade 100%%' or '%s fade 0%% 500'\n", prog, prog);
    printf("  auto                      Run automatic ambient light-tracking brightness daemon\n");
    printf("  --json                    Output status in JSON format\n");
    printf("  -h, --help                Show this help message\n\n");
}

int main(int argc, char *argv[]) {
    if (argc < 2) {
        print_status(false);
        return 0;
    }

    const char *cmd = argv[1];

    if (strcmp(cmd, "-h") == 0 || strcmp(cmd, "--help") == 0 || strcmp(cmd, "help") == 0) {
        print_usage(argv[0]);
        return 0;
    } else if (strcmp(cmd, "status") == 0) {
        bool json = (argc > 2 && strcmp(argv[2], "--json") == 0);
        print_status(json);
        return 0;
    } else if (strcmp(cmd, "--json") == 0) {
        print_status(true);
        return 0;
    } else if (strcmp(cmd, "on") == 0) {
        int cur = get_brightness();
        set_power_state(0);
        if (cur <= 0) {
            set_brightness(180);
        }
        printf("Backlight turned ON (Brightness: %d / %d)\n", get_brightness(), get_max_brightness());
        return 0;
    } else if (strcmp(cmd, "off") == 0) {
        set_power_state(4);
        printf("Backlight turned OFF (Screen blanked, 0 mA)\n");
        return 0;
    } else if (strcmp(cmd, "toggle") == 0) {
        int pwr = get_power_state();
        int cur = get_brightness();
        if (pwr == 0 && cur > 0) {
            set_power_state(4);
            printf("Backlight toggled OFF\n");
        } else {
            set_power_state(0);
            if (cur <= 0) set_brightness(180);
            printf("Backlight toggled ON (Brightness: %d / %d)\n", get_brightness(), get_max_brightness());
        }
        return 0;
    } else if (strcmp(cmd, "level") == 0 && argc > 2) {
        int lvl = parse_int(argv[2]);
        if (lvl < 1) lvl = 1;
        if (lvl > 8) lvl = 8;
        int max = get_max_brightness();
        int val = (lvl == 8) ? max : (lvl * 32 - 16);
        set_brightness(val);
        printf("Backlight set to Hardware Step %d of 8 (Raw brightness: %d / %d)\n", lvl, val, max);
        return 0;
    } else if (strcmp(cmd, "set") == 0 || (cmd[0] >= '0' && cmd[0] <= '9')) {
        const char *val_str = (strcmp(cmd, "set") == 0 && argc > 2) ? argv[2] : cmd;
        int max = get_max_brightness();
        int target = 0;

        if (strchr(val_str, '%')) {
            int pct = parse_int(val_str);
            if (pct < 0) pct = 0;
            if (pct > 100) pct = 100;
            target = (pct * max) / 100;
        } else {
            target = parse_int(val_str);
            if (target < 0) target = 0;
            if (target > max) target = max;
        }

        set_brightness(target);
        int lvl = calc_hw_level(target);
        printf("Backlight set to %d / %d (%d%% -> Hardware Step %d of 8)\n",
               target, max, (target * 100) / max, lvl);
        return 0;
    } else if (strcmp(cmd, "fade") == 0 && argc > 2) {
        const char *val_str = argv[2];
        int duration = (argc > 3) ? parse_int(argv[3]) : DEFAULT_FADE_DURATION_MS;
        if (duration < 50) duration = 50;

        int max = get_max_brightness();
        int target = 0;

        if (strchr(val_str, '%')) {
            int pct = parse_int(val_str);
            if (pct < 0) pct = 0;
            if (pct > 100) pct = 100;
            target = (pct * max) / 100;
        } else {
            target = parse_int(val_str);
            if (target < 0) target = 0;
            if (target > max) target = max;
        }

        printf("Fading backlight to %d (%d%%) over %dms...\n", target, (target * 100) / max, duration);
        fade_to(target, duration);
        printf("Done. Current brightness: %d / %d (Hardware Step %d)\n",
               get_brightness(), max, calc_hw_level(get_brightness()));
        return 0;
    } else if (strcmp(cmd, "auto") == 0) {
        run_auto_brightness();
        return 0;
    } else {
        fprintf(stderr, "Unknown command: %s\n\n", cmd);
        print_usage(argv[0]);
        return 1;
    }
}
