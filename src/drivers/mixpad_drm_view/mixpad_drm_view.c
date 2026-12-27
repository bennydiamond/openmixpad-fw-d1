/*
 * mixpad_drm_view.c - Screen Orchestrator & DRM/KMS Display Controller for MixPad D1
 *
 * Capabilities:
 * 1. Persistent DRM/KMS Dumb Buffer Manager:
 *    - Owns /dev/dri/card0 (Connector: DPI-1, 170x320 @ 32bpp, Pitch=704).
 *    - Eliminates screen tearing and release flickers.
 *
 * 2. Priority-Based Display Orchestrator:
 *    - Priority 0  (DEFAULT) : Home Assistant Standby Screen (builtin:home_assistant).
 *    - Priority 1  (DIMMER)  : Dimmer state & brightness (/oem/dimmer_screen.raw), 15s timeout.
 *    - Priority 5  (VIDEO)   : Hardware-accelerated Video + Audio playback (Rockchip MPP + ALSA).
 *    - Priority 10 (RECOVERY): Wi-Fi Recovery & Setup (/oem/recovery_screen.raw), no timeout.
 *
 * 3. IPC Socket & CLI Interface (/tmp/mixpad_screen.sock):
 *    - 'daemon'           : Starts orchestrator daemon loop.
 *    - 'play <file|url>'  : Plays video with audio using Rockchip MPP and ALSA.
 *    - 'stop'             : Stops video playback and returns to standby screen.
 *    - 'set recovery'     : Engages Priority 10 Recovery screen.
 *    - 'release recovery' : Disengages recovery, reverts to Home Assistant screen.
 *    - 'set dimmer [sec]' : Engages Priority 1 Dimmer screen for N seconds (default: 15s).
 *    - 'set default'      : Forces default Home Assistant screen.
 *    - 'status'           : Prints current priority, active screen, and playback status.
 *    - 'show <image> [<image2> [<image3>]]' : Direct blit override. An image is a raw file or a built-in one
 *      (builtin:home_assistant, builtin:recovery, builtin:connecting, builtin:connected, builtin:pw_recovery, builtin:reboot); with several, SIGUSR2 shows the
 *      first, SIGUSR1 the second and SIGHUP the third without releasing the display.
 *    - 'clear [0xHEX]'    : Solid color fill.
 */

#ifndef MIXPAD_VERSION
#define MIXPAD_VERSION "dev+unknown"
#endif

#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <signal.h>
#include <poll.h>
#include <time.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <syslog.h>
#include <xf86drm.h>
#include <xf86drmMode.h>
#include <drm.h>
#include <drm_fourcc.h>

#include "embedded_images.h"
#include "player.h"
#include "grab.h"
#include "setup_names.h"

#define DRM_CARD            "/dev/dri/card0"
#define WIDTH               170
#define HEIGHT              320
#define SOCK_PATH           "/tmp/mixpad_screen.sock"

#define WIFI_STATE_FILE     "/tmp/wifi_setup_state" /* written by wifi_failover.sh */

#define PATH_DEFAULT_RAW    EMBEDDED_PREFIX "home_assistant"
#define PATH_RECOVERY_RAW   EMBEDDED_PREFIX "recovery"
#define PATH_DIMMER_RAW     "/oem/dimmer_screen.raw"

enum {
    PRIO_DEFAULT  = 0,
    PRIO_DIMMER   = 1,
    PRIO_VIDEO    = 5,
    PRIO_RECOVERY = 10
};

typedef struct {
    int fd;
    uint32_t conn_id;
    uint32_t crtc_id;
    drmModeModeInfo mode;
    uint32_t fb_id;
    uint32_t handle;
    uint32_t pitch;
    uint32_t size;
    uint8_t *map;
} app_drm_ctx_t;

typedef struct {
    int current_prio;
    char current_path[256];
    uint64_t expiry_ms;
} screen_state_t;

static volatile int g_running = 1;
static app_drm_ctx_t *g_daemon_ctx = NULL;
static screen_state_t *g_daemon_state = NULL;

static void sig_handler(int sig) {
    (void)sig;
    g_running = 0;
}

/* 'show' with several files: SIGUSR2 swaps to the first, SIGUSR1 to the second, SIGHUP to the third, without releasing
 * the display. */
static volatile sig_atomic_t g_show_request = -1;
static int g_drop_master_after_commit = 0;

static void show_swap_handler(int sig) {
    g_show_request = (sig == SIGUSR1) ? 1 : (sig == SIGHUP) ? 2 : 0;
}

static uint64_t get_time_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ((uint64_t)ts.tv_sec * 1000ULL) + ((uint64_t)ts.tv_nsec / 1000000ULL);
}

static int drm_init_device(app_drm_ctx_t *ctx) {
    memset(ctx, 0, sizeof(*ctx));
    ctx->fd = open(DRM_CARD, O_RDWR | O_CLOEXEC);
    if (ctx->fd < 0) {
        perror("Failed to open " DRM_CARD);
        return -1;
    }

    drmModeRes *res = drmModeGetResources(ctx->fd);
    if (!res) {
        perror("drmModeGetResources failed");
        close(ctx->fd);
        return -1;
    }

    drmModeConnector *conn = NULL;
    for (int i = 0; i < res->count_connectors; i++) {
        conn = drmModeGetConnector(ctx->fd, res->connectors[i]);
        if (conn && conn->connection == DRM_MODE_CONNECTED && conn->count_modes > 0) {
            ctx->conn_id = conn->connector_id;
            ctx->mode = conn->modes[0];
            break;
        }
        if (conn) {
            drmModeFreeConnector(conn);
            conn = NULL;
        }
    }

    if (!conn) {
        fprintf(stderr, "No connected DRM connector found!\n");
        drmModeFreeResources(res);
        close(ctx->fd);
        return -1;
    }

    drmModeEncoder *enc = NULL;
    if (conn->encoder_id) {
        enc = drmModeGetEncoder(ctx->fd, conn->encoder_id);
        if (enc && enc->crtc_id) {
            ctx->crtc_id = enc->crtc_id;
        }
    }
    if (!ctx->crtc_id && res->count_crtcs > 0) {
        ctx->crtc_id = res->crtcs[0];
    }

    if (enc) drmModeFreeEncoder(enc);
    drmModeFreeConnector(conn);
    drmModeFreeResources(res);

    /* Allocate DRM Dumb Buffer */
    struct drm_mode_create_dumb creq;
    memset(&creq, 0, sizeof(creq));
    creq.width = WIDTH;
    creq.height = HEIGHT;
    creq.bpp = 32;

    if (drmIoctl(ctx->fd, DRM_IOCTL_MODE_CREATE_DUMB, &creq) < 0) {
        perror("DRM_IOCTL_MODE_CREATE_DUMB failed");
        close(ctx->fd);
        return -1;
    }

    ctx->handle = creq.handle;
    ctx->pitch = creq.pitch;
    ctx->size = creq.size;

    if (drmModeAddFB(ctx->fd, WIDTH, HEIGHT, 24, 32, ctx->pitch, ctx->handle, &ctx->fb_id) < 0) {
        perror("drmModeAddFB failed");
        close(ctx->fd);
        return -1;
    }

    struct drm_mode_map_dumb mreq;
    memset(&mreq, 0, sizeof(mreq));
    mreq.handle = ctx->handle;
    if (drmIoctl(ctx->fd, DRM_IOCTL_MODE_MAP_DUMB, &mreq) < 0) {
        perror("DRM_IOCTL_MODE_MAP_DUMB failed");
        close(ctx->fd);
        return -1;
    }

    ctx->map = mmap(NULL, ctx->size, PROT_READ | PROT_WRITE, MAP_SHARED, ctx->fd, mreq.offset);
    if (ctx->map == MAP_FAILED) {
        perror("mmap dumb buffer failed");
        close(ctx->fd);
        return -1;
    }

    return 0;
}

static void drm_commit(app_drm_ctx_t *ctx) {
    if (g_drop_master_after_commit) {
        drmSetMaster(ctx->fd);
    }
    if (drmModeSetCrtc(ctx->fd, ctx->crtc_id, ctx->fb_id, 0, 0, &ctx->conn_id, 1, &ctx->mode) < 0) {
        perror("drmModeSetCrtc failed");
    }
    if (g_drop_master_after_commit) {
        drmDropMaster(ctx->fd);
    }
}

static void player_commit_callback(void) {
    if (g_daemon_ctx) {
        drm_commit(g_daemon_ctx);
    }
}

/* Pitch-aware blit of one frame. The image is copied over the whole frame, so that the screen never shows a cleared
 * frame in between: a swap of one image for another does not flicker. with_names writes the names of the setup hotspot and of
 * BLE Improv into it (the recovery image). */
static int blit_buffer(app_drm_ctx_t *ctx, const unsigned char *data, size_t len, int with_names) {
    uint32_t row_bytes = WIDTH * 4;
    uint8_t *img = calloc(HEIGHT, row_bytes);
    if (!img) return -1;
    memcpy(img, data, len < (size_t)HEIGHT * row_bytes ? len : (size_t)HEIGHT * row_bytes);
    if (with_names) {
        char ssid[SETUP_NAME_MAX + 1] = "MixPad-D1-Recovery", improv[SETUP_NAME_MAX + 1] = "MixPad-D1-Improv";
        setup_name_read(WIFI_STATE_FILE, "ap_ssid", ssid);
        setup_name_read(WIFI_STATE_FILE, "improv_name", improv);
        setup_draw_ssid((uint32_t *)(void *)img, ssid);
        setup_draw_improv((uint32_t *)(void *)img, improv);
    }

    for (uint32_t y = 0; y < HEIGHT; y++) {
        memcpy((uint8_t *)ctx->map + (y * ctx->pitch), img + (size_t)y * row_bytes, row_bytes);
    }
    free(img);

    drm_commit(ctx);
    return 0;
}

/* "builtin:NAME" is an image built into this program, anything else a raw file. */
static int blit_raw_file(app_drm_ctx_t *ctx, const char *filepath) {
    if (strncmp(filepath, EMBEDDED_PREFIX, strlen(EMBEDDED_PREFIX)) == 0) {
        size_t len = 0;
        const unsigned char *img = embedded_image(filepath + strlen(EMBEDDED_PREFIX), &len);
        if (!img) {
            fprintf(stderr, "No built-in image called %s\n", filepath);
            return -1;
        }
        return blit_buffer(ctx, img, len, strcmp(filepath, PATH_RECOVERY_RAW) == 0);
    }

    FILE *f = fopen(filepath, "rb");
    if (!f) {
        fprintf(stderr, "Failed to open image file: %s\n", filepath);
        return -1;
    }
    size_t want = (size_t)HEIGHT * WIDTH * 4;
    unsigned char *buf = calloc(1, want);
    if (!buf) {
        fclose(f);
        return -1;
    }
    size_t got = fread(buf, 1, want, f);
    fclose(f);
    int r = blit_buffer(ctx, buf, got, 0);
    free(buf);
    return r;
}

static void clear_screen(app_drm_ctx_t *ctx, uint32_t color) {
    for (uint32_t y = 0; y < HEIGHT; y++) {
        uint32_t *row_pixels = (uint32_t *)((uint8_t *)ctx->map + (y * ctx->pitch));
        for (uint32_t x = 0; x < WIDTH; x++) {
            row_pixels[x] = color;
        }
    }
    drm_commit(ctx);
}

static void orchestrator_revert_default(app_drm_ctx_t *ctx, screen_state_t *state);

static void on_player_playback_complete(void) {
    if (g_daemon_ctx && g_daemon_state) {
        if (g_daemon_state->current_prio == PRIO_VIDEO) {
            syslog(LOG_INFO, "Video ended; reverting to default screen");
            orchestrator_revert_default(g_daemon_ctx, g_daemon_state);
        }
    }
}

/* Show screen respecting priority levels */
static int orchestrator_show(app_drm_ctx_t *ctx, screen_state_t *state, int prio, const char *path, uint32_t duration_sec) {
    if (prio < state->current_prio) {
        syslog(LOG_WARNING, "Denied screen request: Prio %d < Current %d", prio, state->current_prio);
        printf("[Orchestrator] Denied request: Prio %d < Current %d\n", prio, state->current_prio);
        return -1;
    }

    /* Stop any active video if transitioning to a higher or equal priority screen */
    if (player_is_playing() && prio != PRIO_VIDEO) {
        player_stop();
    }

    if (blit_raw_file(ctx, path) == 0) {
        state->current_prio = prio;
        strncpy(state->current_path, path, sizeof(state->current_path) - 1);
        if (duration_sec > 0) {
            state->expiry_ms = get_time_ms() + ((uint64_t)duration_sec * 1000ULL);
        } else {
            state->expiry_ms = 0; /* Infinite */
        }
        syslog(LOG_INFO, "Active screen: '%s' (Prio %d, Timeout %us)", path, prio, duration_sec);
        printf("[Orchestrator] Active: '%s' (Prio %d, Timeout %us)\n", path, prio, duration_sec);
        fflush(stdout);
        return 0;
    }
    syslog(LOG_ERR, "Failed to blit screen: '%s'", path);
    return -1;
}

static void orchestrator_revert_default(app_drm_ctx_t *ctx, screen_state_t *state) {
    if (player_is_playing()) {
        player_stop();
    }
    const char *def_path = PATH_DEFAULT_RAW;
    blit_raw_file(ctx, def_path);
    state->current_prio = PRIO_DEFAULT;
    strncpy(state->current_path, def_path, sizeof(state->current_path) - 1);
    state->expiry_ms = 0;
    syslog(LOG_INFO, "Reverted to default screen: '%s'", def_path);
    printf("[Orchestrator] Reverted to default screen: '%s'\n", def_path);
    fflush(stdout);
}

/* Daemon main loop */
static int run_daemon(app_drm_ctx_t *ctx) {
    openlog("mixpad_drm_view", LOG_PID | LOG_NDELAY, LOG_DAEMON);

    g_daemon_ctx = ctx;

    int sfd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (sfd < 0) {
        perror("socket");
        return 1;
    }

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, SOCK_PATH, sizeof(addr.sun_path) - 1);
    unlink(SOCK_PATH);

    if (bind(sfd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        perror("bind");
        close(sfd);
        return 1;
    }
    chmod(SOCK_PATH, 0666);

    if (listen(sfd, 5) < 0) {
        perror("listen");
        close(sfd);
        return 1;
    }

    screen_state_t state;
    memset(&state, 0, sizeof(state));
    g_daemon_state = &state;

    /* Initialize Player Subsystem */
    player_init(ctx->map, WIDTH, HEIGHT, ctx->pitch, player_commit_callback);

    /* Initialize to default Home Assistant screen */
    orchestrator_revert_default(ctx, &state);

    syslog(LOG_NOTICE, "Daemon active on %s with integrated MPP/ALSA player. Displaying Home Assistant standby.", SOCK_PATH);
    printf("[Orchestrator] Daemon active on %s with integrated MPP/ALSA player. Displaying Home Assistant standby.\n", SOCK_PATH);
    fflush(stdout);

    struct pollfd pfd;
    pfd.fd = sfd;
    pfd.events = POLLIN;

    while (g_running) {
        int ret = poll(&pfd, 1, 500); /* 500ms tick */
        if (ret < 0 && errno != EINTR) break;

        /* Check for screen timeout (only for non-video timed screens like dimmer) */
        if (state.expiry_ms > 0 && get_time_ms() >= state.expiry_ms) {
            printf("[Orchestrator] Screen timed out after expiry\n");
            orchestrator_revert_default(ctx, &state);
        }

        /* Check for IPC client connection */
        if (ret > 0 && (pfd.revents & POLLIN)) {
            int cfd = accept(sfd, NULL, NULL);
            if (cfd >= 0) {
                char buf[576] = {0};
                ssize_t n = read(cfd, buf, sizeof(buf) - 1);
                if (n > 0) {
                    buf[n] = '\0';
                    char *nl = strchr(buf, '\n');
                    if (nl) *nl = '\0';

                    if (strncmp(buf, "PLAY ", 5) == 0) {
                        char path[512] = {0};
                        int loop = 0;
                        const char *p = buf + 5;
                        while (*p == ' ') p++;
                        size_t pi = 0;
                        while (*p && *p != ' ' && *p != '\n' && pi < sizeof(path) - 1) {
                            path[pi++] = *p++;
                        }
                        path[pi] = '\0';
                        while (*p == ' ') p++;
                        if (*p >= '0' && *p <= '9') {
                            loop = (*p - '0');
                        }
                        if (pi > 0) {
                            if (state.current_prio <= PRIO_VIDEO) {
                                state.current_prio = PRIO_VIDEO;
                                state.expiry_ms = 0;
                                snprintf(state.current_path, sizeof(state.current_path), "%s", path);
                                if (player_start(path, loop, on_player_playback_complete) == 0) {
                                    (void)write(cfd, "OK: PLAYING\n", 12);
                                } else {
                                    orchestrator_revert_default(ctx, &state);
                                    (void)write(cfd, "ERR: PLAY_FAILED\n", 17);
                                }
                            } else {
                                (void)write(cfd, "ERR: BUSY\n", 10);
                            }
                        } else {
                            (void)write(cfd, "ERR: BAD_ARGS\n", 14);
                        }
                    } else if (strncmp(buf, "STOP", 4) == 0) {
                        if (player_is_playing()) {
                            player_stop();
                        }
                        if (state.current_prio == PRIO_VIDEO) {
                            orchestrator_revert_default(ctx, &state);
                        }
                        (void)write(cfd, "OK: STOPPED\n", 12);
                    } else if (strncmp(buf, "RECOVERY", 8) == 0) {
                        orchestrator_show(ctx, &state, PRIO_RECOVERY, PATH_RECOVERY_RAW, 0);
                        (void)write(cfd, "OK: RECOVERY\n", 13);
                    } else if (strncmp(buf, "RELEASE_RECOVERY", 16) == 0) {
                        if (state.current_prio <= PRIO_RECOVERY) {
                            orchestrator_revert_default(ctx, &state);
                        }
                        (void)write(cfd, "OK: RELEASED\n", 13);
                    } else if (strncmp(buf, "DIMMER", 6) == 0) {
                        uint32_t sec = 0;
                        char *p = buf + 6;
                        while (*p == ' ') p++;
                        while (*p >= '0' && *p <= '9') {
                            sec = sec * 10 + (*p - '0');
                            p++;
                        }
                        if (sec == 0) sec = 15;

                        if (orchestrator_show(ctx, &state, PRIO_DIMMER, PATH_DIMMER_RAW, sec) == 0) {
                            (void)write(cfd, "OK: DIMMER\n", 11);
                        } else {
                            (void)write(cfd, "ERR: BUSY\n", 10);
                        }
                    } else if (strncmp(buf, "DEFAULT", 7) == 0) {
                        orchestrator_revert_default(ctx, &state);
                        (void)write(cfd, "OK: DEFAULT\n", 12);
                    } else if (strncmp(buf, "STATUS", 6) == 0) {
                        char resp[512];
                        int rem = state.expiry_ms > 0 ? (int)((state.expiry_ms - get_time_ms()) / 1000) : 0;
                        const char *vfile = player_get_current_path();
                        snprintf(resp, sizeof(resp), "PRIO=%d PATH=%s REMAINING=%ds PLAYING=%s\n",
                                 state.current_prio, state.current_path, rem, vfile ? vfile : "none");
                        (void)write(cfd, resp, strlen(resp));
                    } else {
                        (void)write(cfd, "ERR: UNKNOWN\n", 13);
                    }
                }
                close(cfd);
            }
        }
    }

    syslog(LOG_NOTICE, "Daemon shutting down.");
    printf("[Orchestrator] Daemon shutting down.\n");
    player_cleanup();
    unlink(SOCK_PATH);
    close(sfd);
    g_daemon_ctx = NULL;
    g_daemon_state = NULL;
    return 0;
}

/* CLI client: send command to daemon socket */
static int send_ipc_cmd(const char *cmd) {
    int sfd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (sfd < 0) return -1;

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, SOCK_PATH, sizeof(addr.sun_path) - 1);

    int connected = 0;
    for (int retry = 0; retry < 5; retry++) {
        if (connect(sfd, (struct sockaddr *)&addr, sizeof(addr)) == 0) {
            connected = 1;
            break;
        }
        usleep(50000); /* 50ms */
    }
    if (!connected) {
        close(sfd);
        return -1;
    }

    (void)write(sfd, cmd, strlen(cmd));
    (void)write(sfd, "\n", 1);

    char resp[128] = {0};
    ssize_t n = read(sfd, resp, sizeof(resp) - 1);
    if (n > 0) {
        printf("%s", resp);
    }
    close(sfd);
    return 0;
}

int main(int argc, char *argv[]) {
    /* Before anything touches the display: the web console runs this to list the installed versions. */
    if (argc == 2 && strcmp(argv[1], "--version") == 0) {
        puts(MIXPAD_VERSION);
        return 0;
    }
    if (argc == 2 && strcmp(argv[1], "grab") == 0) {
        return drm_grab_png_stdout();
    }
    if (argc == 6 && strcmp(argv[1], "scale") == 0) {
        return drm_scale_rgba_stdio(atoi(argv[2]), atoi(argv[3]), atoi(argv[4]), atoi(argv[5]));
    }
    signal(SIGINT, sig_handler);
    signal(SIGTERM, sig_handler);
    signal(SIGPIPE, SIG_IGN);

    /* 1. IPC Client Commands */
    if (argc >= 2) {
        if (strcmp(argv[1], "play") == 0 && argc >= 3) {
            char cmd[576];
            int loop = (argc >= 4 && (strcmp(argv[3], "loop") == 0 || strcmp(argv[3], "1") == 0)) ? 1 : 0;
            snprintf(cmd, sizeof(cmd), "PLAY %s %d", argv[2], loop);
            return (send_ipc_cmd(cmd) == 0 ? 0 : 1);
        } else if (strcmp(argv[1], "stop") == 0) {
            return (send_ipc_cmd("STOP") == 0 ? 0 : 1);
        } else if (strcmp(argv[1], "set") == 0 && argc >= 3) {
            if (strcmp(argv[2], "recovery") == 0) {
                return (send_ipc_cmd("RECOVERY") == 0 ? 0 : 1);
            } else if (strcmp(argv[2], "dimmer") == 0) {
                char cmd[64];
                snprintf(cmd, sizeof(cmd), "DIMMER %s", argc >= 4 ? argv[3] : "15");
                return (send_ipc_cmd(cmd) == 0 ? 0 : 1);
            } else if (strcmp(argv[2], "default") == 0) {
                return (send_ipc_cmd("DEFAULT") == 0 ? 0 : 1);
            }
        } else if (strcmp(argv[1], "release") == 0 && argc >= 3) {
            if (strcmp(argv[2], "recovery") == 0) {
                return (send_ipc_cmd("RELEASE_RECOVERY") == 0 ? 0 : 1);
            }
        } else if (strcmp(argv[1], "status") == 0) {
            if (send_ipc_cmd("STATUS") == 0) return 0;
            fprintf(stderr, "Orchestrator daemon is not running.\n");
            return 1;
        }
    }

    /* 2. Direct Hardware Operations (Daemon or Standalone) */
    app_drm_ctx_t ctx;
    if (drm_init_device(&ctx) < 0) {
        return 1;
    }

    if (argc >= 2 && (strcmp(argv[1], "daemon") == 0 || strcmp(argv[1], "-d") == 0)) {
        int r = run_daemon(&ctx);
        if (ctx.map && ctx.map != MAP_FAILED) munmap(ctx.map, ctx.size);
        if (ctx.fb_id) drmModeRmFB(ctx.fd, ctx.fb_id);
        if (ctx.fd >= 0) close(ctx.fd);
        return r;
    }

    if (argc >= 2 && strcmp(argv[1], "clear") == 0) {
        uint32_t color = 0;
        if (argc >= 3) {
            unsigned int hex = 0;
            const char *s = argv[2];
            if (s[0] == '0' && (s[1] == 'x' || s[1] == 'X')) s += 2;
            while (*s) {
                char c = *s++;
                hex <<= 4;
                if (c >= '0' && c <= '9') hex |= (c - '0');
                else if (c >= 'a' && c <= 'f') hex |= (c - 'a' + 10);
                else if (c >= 'A' && c <= 'F') hex |= (c - 'A' + 10);
                else break;
            }
            color = hex;
        }
        clear_screen(&ctx, color);
        printf("Screen cleared with color 0x%08X (pitch %u)\n", color, ctx.pitch);
    } else if (argc >= 2 && strcmp(argv[1], "show") == 0) {
        if (argc < 3) {
            fprintf(stderr, "Usage: %s show <image> [<second_image> [<third_image>]]  (a raw file or builtin:NAME)\n", argv[0]);
            return 1;
        }
        g_drop_master_after_commit = 1;
        blit_raw_file(&ctx, argv[2]);
        if (argc >= 4) {
            signal(SIGUSR1, show_swap_handler);
            signal(SIGUSR2, show_swap_handler);
            signal(SIGHUP, show_swap_handler);
        }
    } else {
        /* Default: display Home Assistant standby screen */
        const char *def_path = PATH_DEFAULT_RAW;
        blit_raw_file(&ctx, def_path);
    }

    printf("Image committed to display. Holding DRM buffer...\n");
    fflush(stdout);

    while (g_running) {
        sleep(1);
        int req = g_show_request;
        if (req >= 0) {
            g_show_request = -1;
            if (argc >= 4 && strcmp(argv[1], "show") == 0 && 2 + req < argc) {
                blit_raw_file(&ctx, argv[2 + req]);
            }
        }
    }

    if (ctx.map && ctx.map != MAP_FAILED) munmap(ctx.map, ctx.size);
    if (ctx.fb_id) drmModeRmFB(ctx.fd, ctx.fb_id);
    if (ctx.fd >= 0) close(ctx.fd);

    return 0;
}
