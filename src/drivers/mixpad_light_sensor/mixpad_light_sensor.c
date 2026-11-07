/**
 * mixpad_light_sensor.c - Ambient Light Sensor Monitor for MixPad D1
 *
 * Hardware: Sensortek STK3311-X / STK3331 Optical Ambient Light & Proximity Sensor
 * Bus: I2C-2 (0xff1a0000) at 7-bit slave address 0x57
 * Chip ID: Register 0x3E = 0x5B (STK3311/STK3331)
 * Sysfs Node: /sys/class/sensor_class/light_value
 *
 * Native Sensor Behavior & Scaling:
 *  - Hardware registers 0x13 (MSB) and 0x14 (LSB) report raw 16-bit ADC integration counts.
 *  - Register 0x02 (ALSCTRL) default is 0x32:
 *      Bits [5:4] = 11b -> Gain x64
 *      Bits [3:0] = 0010b -> Integration Time
 *  - Standard Sensortek / Linux IIO scale for Gain x64 is 0.100 lux per count.
 *  - The Rockchip kernel driver exposes the RAW ADC count directly in sysfs:
 *      Raw Count: ~2500  -->  Calibrated: ~250.0 Lux (Typical Indoor Office/Living Room)
 *      Raw Count: 0      -->  Calibrated: 0.0 Lux (Pitch Dark / Covered)
 *      Raw Count: 15000+ -->  Calibrated: 1500+ Lux (Direct bright lamp / window daylight)
 */

#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <signal.h>
#include <time.h>
#include <errno.h>
#include <sys/ioctl.h>
#include <sys/time.h>
#include <linux/i2c.h>
#include <linux/i2c-dev.h>

#define DEFAULT_SYSFS_PATH      "/sys/class/sensor_class/light_value"
#define FALLBACK_SYSFS_PATH     "/sys/sensor_class/light_value"
#define DEFAULT_I2C_DEV         "/dev/i2c-2"
#define STK3331_I2C_ADDR        0x57
#define STK3331_REG_ALSCTRL     0x02
#define STK3331_REG_DATA1_ALS   0x13
#define STK3331_REG_DATA2_ALS   0x14

#define DEFAULT_SCALE_FACTOR    0.100   /* 1 count = 0.1 lux under Gain x64 */
#define DEFAULT_INTERVAL_MS     250
#define DEFAULT_BAR_WIDTH       28
#define MAX_SCALE_LUX           1000.0  /* Full scale for level meter bar (indoor range) */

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
    MODE_RAW_LUX,
    MODE_RAW_COUNT,
    MODE_JSON
} output_mode_t;

typedef enum {
    SOURCE_SYSFS = 0,
    SOURCE_I2C
} sensor_source_t;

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

static double parse_double(const char *s) {
    if (!s) return 0.0;
    while (*s == ' ' || *s == '\t' || *s == '\n' || *s == '\r') s++;
    double sign = 1.0;
    if (*s == '-') { sign = -1.0; s++; }
    else if (*s == '+') { s++; }
    double val = 0.0;
    while (*s >= '0' && *s <= '9') {
        val = val * 10.0 + (*s - '0');
        s++;
    }
    if (*s == '.') {
        s++;
        double frac = 0.1;
        while (*s >= '0' && *s <= '9') {
            val += (*s - '0') * frac;
            frac *= 0.1;
            s++;
        }
    }
    return sign * val;
}

static const char *get_light_category(double lux, const char **color_out) {
    if (lux < 2.0) {
        if (color_out) *color_out = ANSI_BLUE;
        return "Pitch Dark / Covered";
    } else if (lux < 25.0) {
        if (color_out) *color_out = ANSI_CYAN;
        return "Very Dim (Night / Twilight)";
    } else if (lux < 100.0) {
        if (color_out) *color_out = ANSI_CYAN;
        return "Dim Ambient (Living Room / Corridor)";
    } else if (lux < 400.0) {
        if (color_out) *color_out = ANSI_GREEN;
        return "Normal Indoor (Office / Work Desk)";
    } else if (lux < 1000.0) {
        if (color_out) *color_out = ANSI_YELLOW;
        return "Bright Indoor (Studio / Daylight Window)";
    } else if (lux < 5000.0) {
        if (color_out) *color_out = ANSI_MAGENTA;
        return "High Brightness (Overcast Outdoor / Spotlight)";
    } else {
        if (color_out) *color_out = ANSI_RED;
        return "Intense Light (Direct Sunlight / Torch)";
    }
}

static int read_sysfs_raw(const char *path) {
    char buf[64];
    int fd = open(path, O_RDONLY);
    if (fd < 0) {
        return -1;
    }

    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    close(fd);

    if (n <= 0) {
        return -1;
    }

    buf[n] = '\0';
    return parse_int(buf);
}

static int read_i2c_raw(int i2c_fd) {
    /* Read 16-bit ALS data from registers 0x13 (MSB) and 0x14 (LSB) */
    uint8_t reg = STK3331_REG_DATA1_ALS;
    uint8_t data[2] = {0, 0};

    if (write(i2c_fd, &reg, 1) != 1) return -1;
    if (read(i2c_fd, &data[0], 1) != 1) return -1;

    reg = STK3331_REG_DATA2_ALS;
    if (write(i2c_fd, &reg, 1) != 1) return -1;
    if (read(i2c_fd, &data[1], 1) != 1) return -1;

    return ((int)data[0] << 8) | (int)data[1];
}

static void render_bar(char *out, size_t out_sz, double lux, double max_scale_lux, int width) {
    if (width <= 0) {
        out[0] = '\0';
        return;
    }

    int filled = (int)((lux * width) / max_scale_lux);
    if (filled > width) filled = width;
    if (filled < 0) filled = 0;

    size_t pos = 0;
    out[pos++] = '[';

    for (int i = 0; i < width && pos + 4 < out_sz; i++) {
        if (i < filled) {
            /* Unicode full block character: UTF-8 0xE2 0x96 0x88 */
            out[pos++] = 0xe2;
            out[pos++] = 0x96;
            out[pos++] = 0x88;
        } else {
            /* Unicode light shade: UTF-8 0xE2 0x96 0x91 */
            out[pos++] = 0xe2;
            out[pos++] = 0x96;
            out[pos++] = 0x91;
        }
    }

    if (pos < out_sz - 1) {
        out[pos++] = ']';
    }
    out[pos] = '\0';
}

static void print_usage(const char *prog) {
    printf("MixPad D1 Ambient Light Sensor (Sensortek STK3311/STK3331) Monitor\n");
    printf("Usage: %s [OPTIONS]\n\n", prog);
    printf("Options:\n");
    printf("  -i, --interval <ms>      Polling interval in milliseconds (default: %d ms)\n", DEFAULT_INTERVAL_MS);
    printf("  -s, --scale <factor>     Scale factor: Lux = Raw * scale (default: %.3f)\n", DEFAULT_SCALE_FACTOR);
    printf("  -c, --count <n>          Exit after n samples (default: run until Ctrl+C)\n");
    printf("  -r, --raw                Output calibrated Lux float only (e.g. '248.5')\n");
    printf("  --raw-counts             Output raw 16-bit ADC integer count only (e.g. '2485')\n");
    printf("  -j, --json               Output streaming JSON lines\n");
    printf("  -f, --file <path>        Custom sysfs path (default: %s)\n", DEFAULT_SYSFS_PATH);
    printf("  -b, --bar <width>        Visual meter bar width (default: %d)\n", DEFAULT_BAR_WIDTH);
    printf("  -h, --help               Show this help message\n\n");
}

int main(int argc, char *argv[]) {
    int interval_ms = DEFAULT_INTERVAL_MS;
    double scale_factor = DEFAULT_SCALE_FACTOR;
    int max_samples = 0;
    int bar_width = DEFAULT_BAR_WIDTH;
    output_mode_t mode = MODE_PRETTY;
    const char *sysfs_path = DEFAULT_SYSFS_PATH;
    sensor_source_t source = SOURCE_SYSFS;
    int i2c_fd = -1;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "--help") == 0) {
            print_usage(argv[0]);
            return 0;
        } else if ((strcmp(argv[i], "-i") == 0 || strcmp(argv[i], "--interval") == 0) && i + 1 < argc) {
            interval_ms = parse_int(argv[++i]);
            if (interval_ms < 10) interval_ms = 10;
        } else if ((strcmp(argv[i], "-s") == 0 || strcmp(argv[i], "--scale") == 0) && i + 1 < argc) {
            scale_factor = parse_double(argv[++i]);
            if (scale_factor <= 0.0) scale_factor = DEFAULT_SCALE_FACTOR;
        } else if ((strcmp(argv[i], "-c") == 0 || strcmp(argv[i], "--count") == 0) && i + 1 < argc) {
            max_samples = parse_int(argv[++i]);
        } else if (strcmp(argv[i], "-r") == 0 || strcmp(argv[i], "--raw") == 0) {
            mode = MODE_RAW_LUX;
        } else if (strcmp(argv[i], "--raw-counts") == 0) {
            mode = MODE_RAW_COUNT;
        } else if (strcmp(argv[i], "-j") == 0 || strcmp(argv[i], "--json") == 0) {
            mode = MODE_JSON;
        } else if ((strcmp(argv[i], "-f") == 0 || strcmp(argv[i], "--file") == 0) && i + 1 < argc) {
            sysfs_path = argv[++i];
        } else if ((strcmp(argv[i], "-b") == 0 || strcmp(argv[i], "--bar") == 0) && i + 1 < argc) {
            bar_width = parse_int(argv[++i]);
            if (bar_width < 5) bar_width = 5;
            if (bar_width > 80) bar_width = 80;
        } else {
            fprintf(stderr, "Unknown argument: %s\n", argv[i]);
            print_usage(argv[0]);
            return 1;
        }
    }

    /* Verify sysfs path; if not found, check fallback or direct I2C */
    if (access(sysfs_path, R_OK) != 0) {
        if (access(FALLBACK_SYSFS_PATH, R_OK) == 0) {
            sysfs_path = FALLBACK_SYSFS_PATH;
        } else {
            i2c_fd = open(DEFAULT_I2C_DEV, O_RDWR);
            if (i2c_fd >= 0) {
                if (ioctl(i2c_fd, I2C_SLAVE_FORCE, STK3331_I2C_ADDR) >= 0) {
                    source = SOURCE_I2C;
                } else {
                    close(i2c_fd);
                    i2c_fd = -1;
                }
            }
            if (i2c_fd < 0) {
                fprintf(stderr, "Error: Could not access sysfs node '%s' or I2C bus '%s'\n",
                        sysfs_path, DEFAULT_I2C_DEV);
                return 1;
            }
        }
    }

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = sig_handler;
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);

    int samples_count = 0;
    int min_raw = 9999999;
    int max_raw = -1;
    double min_lux = 9999999.0;
    double max_lux = -1.0;
    double sum_lux = 0.0;

    struct timeval start_tv;
    gettimeofday(&start_tv, NULL);

    if (mode == MODE_PRETTY) {
        printf(ANSI_BOLD "=========================================================================\n");
        printf(" MixPad D1 Ambient Light Sensor (Sensortek STK3311/STK3331)\n");
        printf("=========================================================================\n" ANSI_RESET);
        printf("Hardware Target : I2C-2 @ 0x57 (Claimed by kernel driver: ls_stk3x3x)\n");
        printf("Data Source     : %s\n", (source == SOURCE_SYSFS) ? sysfs_path : "Direct I2C-2 (0x57)");
        printf("Gain / Scale    : Gain x64 (Scale: %.3f lux/count -> Lux = Raw * %.3f)\n", scale_factor, scale_factor);
        printf("Polling Rate    : %d ms (%.1f Hz)\n", interval_ms, 1000.0 / interval_ms);
        printf("Control         : Press Ctrl+C to terminate and view session statistics\n");
        printf("-------------------------------------------------------------------------\n");
        fflush(stdout);
    }

    char bar_buf[256];

    while (g_running) {
        int raw = -1;
        if (source == SOURCE_SYSFS) {
            raw = read_sysfs_raw(sysfs_path);
        } else {
            raw = read_i2c_raw(i2c_fd);
        }

        if (raw < 0) {
            if (mode == MODE_PRETTY) {
                fprintf(stderr, "[Warning] Failed to read sensor value (errno: %d)\n", errno);
            }
        } else {
            double lux = raw * scale_factor;

            samples_count++;
            if (raw < min_raw) min_raw = raw;
            if (raw > max_raw) max_raw = raw;
            if (lux < min_lux) min_lux = lux;
            if (lux > max_lux) max_lux = lux;
            sum_lux += lux;

            struct timeval now_tv;
            gettimeofday(&now_tv, NULL);

            if (mode == MODE_RAW_LUX) {
                printf("%.1f\n", lux);
                fflush(stdout);
            } else if (mode == MODE_RAW_COUNT) {
                printf("%d\n", raw);
                fflush(stdout);
            } else if (mode == MODE_JSON) {
                const char *category = get_light_category(lux, NULL);
                printf("{\"time\":%ld.%03ld,\"lux\":%.1f,\"raw\":%d,\"category\":\"%s\"}\n",
                       (long)now_tv.tv_sec, (long)(now_tv.tv_usec / 1000),
                       lux, raw, category);
                fflush(stdout);
            } else {
                struct tm tm_buf;
                localtime_r(&now_tv.tv_sec, &tm_buf);
                char time_str[32];
                snprintf(time_str, sizeof(time_str), "%02d:%02d:%02d.%03ld",
                         tm_buf.tm_hour, tm_buf.tm_min, tm_buf.tm_sec,
                         (long)(now_tv.tv_usec / 1000));

                const char *color = ANSI_RESET;
                const char *category = get_light_category(lux, &color);
                render_bar(bar_buf, sizeof(bar_buf), lux, MAX_SCALE_LUX, bar_width);

                int pct = (int)((lux * 100.0) / MAX_SCALE_LUX);
                if (pct > 100) pct = 100;

                printf("[%s] Lux: " ANSI_BOLD "%6.1f lx" ANSI_RESET " (Raw: %5d) | %s %3d%% | %s%s" ANSI_RESET "\n",
                       time_str, lux, raw, bar_buf, pct, color, category);
                fflush(stdout);
            }
        }

        if (max_samples > 0 && samples_count >= max_samples) {
            break;
        }

        int remaining_ms = interval_ms;
        while (g_running && remaining_ms > 0) {
            int chunk = remaining_ms > 50 ? 50 : remaining_ms;
            usleep(chunk * 1000);
            remaining_ms -= chunk;
        }
    }

    if (i2c_fd >= 0) {
        close(i2c_fd);
    }

    if (mode == MODE_PRETTY) {
        struct timeval end_tv;
        gettimeofday(&end_tv, NULL);
        long elapsed_sec = end_tv.tv_sec - start_tv.tv_sec;
        long elapsed_min = elapsed_sec / 60;
        elapsed_sec = elapsed_sec % 60;

        printf("\n" ANSI_BOLD "=========================================================================\n");
        printf(" Session Summary:\n");
        printf("   Duration     : %02ldm %02lds\n", elapsed_min, elapsed_sec);
        printf("   Total Samples: %d\n", samples_count);
        if (samples_count > 0) {
            double avg_lux = sum_lux / samples_count;
            printf("   Min Reading  : %6.1f lx (Raw Count: %d)\n", min_lux, min_raw);
            printf("   Max Reading  : %6.1f lx (Raw Count: %d)\n", max_lux, max_raw);
            printf("   Average Lux  : %6.1f lx\n", avg_lux);
        }
        printf("=========================================================================\n" ANSI_RESET);
    }

    return 0;
}
