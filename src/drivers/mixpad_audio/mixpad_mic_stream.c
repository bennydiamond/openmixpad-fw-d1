/*
 * mixpad_mic_stream.c
 *
 * Ultra-lightweight Dual-Mic Beamforming, Noise Suppression, and HTTP Audio Streamer
 * for Orvibo MixPad D1 (Rockchip RK3326 / PX30 PDM Controller).
 *
 * Audio DSP Architecture (v3.0):
 *  - Channels 2 & 3: Physical MEMS Dual Microphones on pdm_sdi1.
 *  - 2nd-Order Low-Pass Filter (4,500 Hz cutoff): Completely strips PDM sigma-delta
 *    quantization noise (the harsh background static hiss).
 *  - 2nd-Order High-Pass Filter (150 Hz cutoff): Eliminates 0 Hz DC offset and wall rumble.
 *  - Downward Expander / Soft Noise Gate:
 *      * During speech: Full dynamic AGC boost (+32 dB) for crystal-clear voice.
 *      * During pauses/silence: Smoothly silences the background noise floor (-24 dB cut).
 *      * 250 ms hold time to ensure syllables never get cut off.
 *  - Ultra-Low Latency: Zero client buffering with TCP_NODELAY and tiny kernel socket buffers.
 *
 * Endpoints:
 *  - http://<ip>:8000/mic.wav   -> Dual-Mic Beamform (Ch2 + Ch3) with Noise Gate + AGC
 *  - http://<ip>:8000/diff.wav  -> Differential Dual-Mic (Ch2 - Ch3)
 *  - http://<ip>:8000/mic1.wav  -> Solo Physical Mic 1 (Ch2)
 *  - http://<ip>:8000/mic2.wav  -> Solo Physical Mic 2 (Ch3)
 */

#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <math.h>
#include <signal.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <alsa/asoundlib.h>

#define DEFAULT_PORT       8000
#define DEFAULT_DEVICE     "hw:0,1"
#define SAMPLE_RATE        16000
#define CHANNELS_HW        4
#define PERIOD_SIZE        256
#define STDOUT_BATCH       (2 * PERIOD_SIZE) /* 32 ms; mixpad_voiced reads chunks of this size */
#define MAX_CLIENTS        8

/* Stream Modes */
typedef enum {
    MODE_BEAMFORMED = 0, /* Ch2 + Ch3 (True Dual-Mic Beamform) */
    MODE_DIFF       = 1, /* Ch2 - Ch3 (Differential) */
    MODE_MIC1       = 2, /* Ch 2 solo (Physical Mic 1) */
    MODE_MIC2       = 3, /* Ch 3 solo (Physical Mic 2) */
} stream_mode_t;

typedef struct {
    int fd;
    stream_mode_t mode;
} client_t;

/* DSP Tuning */
#define AGC_TARGET_LEVEL   26000.0f /* Target peak level */
#define AGC_MAX_GAIN       48.0f    /* Max boost (~ +33 dB) */
#define SPEECH_THRESH      12.0f    /* Voice activation threshold */
#define GATE_ATTENUATION   0.08f    /* Noise gate attenuation during silence (-22 dB) */
#define GATE_HOLD_FRAMES   16       /* ~250 ms hold time at 256 samples/16kHz */

static volatile sig_atomic_t g_running = 1;

static void sigint_handler(int sig) {
    (void)sig;
    g_running = 0;
}

static int parse_int(const char *s) {
    int res = 0;
    while (*s >= '0' && *s <= '9') {
        res = res * 10 + (*s - '0');
        s++;
    }
    return res;
}

/* 44-byte Streaming WAV Header */
static void build_wav_header(uint8_t *h, uint32_t sample_rate, uint16_t channels, uint16_t bits) {
    uint32_t byte_rate = sample_rate * channels * (bits / 8);
    uint16_t block_align = channels * (bits / 8);
    uint32_t infinite_size = 0x7FFFFF00;

    memcpy(h, "RIFF", 4);
    h[4] = (uint8_t)(infinite_size & 0xFF);
    h[5] = (uint8_t)((infinite_size >> 8) & 0xFF);
    h[6] = (uint8_t)((infinite_size >> 16) & 0xFF);
    h[7] = (uint8_t)((infinite_size >> 24) & 0xFF);
    memcpy(h + 8, "WAVEfmt ", 8);
    h[16] = 16; h[17] = 0; h[18] = 0; h[19] = 0;
    h[20] = 1;  h[21] = 0;
    h[22] = (uint8_t)(channels & 0xFF);
    h[23] = (uint8_t)((channels >> 8) & 0xFF);
    h[24] = (uint8_t)(sample_rate & 0xFF);
    h[25] = (uint8_t)((sample_rate >> 8) & 0xFF);
    h[26] = (uint8_t)((sample_rate >> 16) & 0xFF);
    h[27] = (uint8_t)((sample_rate >> 24) & 0xFF);
    h[28] = (uint8_t)(byte_rate & 0xFF);
    h[29] = (uint8_t)((byte_rate >> 8) & 0xFF);
    h[30] = (uint8_t)((byte_rate >> 16) & 0xFF);
    h[31] = (uint8_t)((byte_rate >> 24) & 0xFF);
    h[32] = (uint8_t)(block_align & 0xFF);
    h[33] = (uint8_t)((block_align >> 8) & 0xFF);
    h[34] = (uint8_t)(bits & 0xFF);
    h[35] = (uint8_t)((bits >> 8) & 0xFF);
    memcpy(h + 36, "data", 4);
    h[40] = (uint8_t)(infinite_size & 0xFF);
    h[41] = (uint8_t)((infinite_size >> 8) & 0xFF);
    h[42] = (uint8_t)((infinite_size >> 16) & 0xFF);
    h[43] = (uint8_t)((infinite_size >> 24) & 0xFF);
}

/* Soft-knee limiter */
static inline int16_t soft_limit(float sample) {
    const float threshold = 26000.0f;
    const float max_val = 32760.0f;

    if (sample > threshold) {
        float excess = sample - threshold;
        float headroom = max_val - threshold;
        sample = threshold + headroom * (excess / (headroom + excess));
    } else if (sample < -threshold) {
        float excess = -sample - threshold;
        float headroom = max_val - threshold;
        sample = -(threshold + headroom * (excess / (headroom + excess)));
    }

    if (sample > 32767.0f) sample = 32767.0f;
    if (sample < -32768.0f) sample = -32768.0f;
    return (int16_t)sample;
}

/* Open ALSA 4-channel PDM capture */
static snd_pcm_t *alsa_open_capture(const char *dev_name, snd_pcm_uframes_t frames, snd_pcm_uframes_t buffer_size) {
    snd_pcm_t *handle = NULL;
    snd_pcm_hw_params_t *params = NULL;
    unsigned int rate = SAMPLE_RATE;
    int err;

    if ((err = snd_pcm_open(&handle, dev_name, SND_PCM_STREAM_CAPTURE, 0)) < 0) {
        fprintf(stderr, "[ALSA Error] Cannot open %s: %s\n", dev_name, snd_strerror(err));
        return NULL;
    }

    snd_pcm_hw_params_alloca(&params);
    snd_pcm_hw_params_any(handle, params);

    if ((err = snd_pcm_hw_params_set_access(handle, params, SND_PCM_ACCESS_RW_INTERLEAVED)) < 0) {
        fprintf(stderr, "[ALSA Error] Set access failed: %s\n", snd_strerror(err));
        snd_pcm_close(handle);
        return NULL;
    }

    if ((err = snd_pcm_hw_params_set_format(handle, params, SND_PCM_FORMAT_S16_LE)) < 0) {
        fprintf(stderr, "[ALSA Error] Set format S16_LE failed: %s\n", snd_strerror(err));
        snd_pcm_close(handle);
        return NULL;
    }

    if ((err = snd_pcm_hw_params_set_channels(handle, params, CHANNELS_HW)) < 0) {
        fprintf(stderr, "[ALSA Error] Set %d channels failed: %s\n", CHANNELS_HW, snd_strerror(err));
        snd_pcm_close(handle);
        return NULL;
    }

    if ((err = snd_pcm_hw_params_set_rate_near(handle, params, &rate, 0)) < 0) {
        fprintf(stderr, "[ALSA Error] Set rate %u failed: %s\n", rate, snd_strerror(err));
        snd_pcm_close(handle);
        return NULL;
    }

    if ((err = snd_pcm_hw_params_set_period_size_near(handle, params, &frames, 0)) < 0) {
        fprintf(stderr, "[ALSA Error] Set period size failed: %s\n", snd_strerror(err));
    }

    if ((err = snd_pcm_hw_params_set_buffer_size_near(handle, params, &buffer_size)) < 0) {
        fprintf(stderr, "[ALSA Error] Set buffer size failed: %s\n", snd_strerror(err));
    }

    if ((err = snd_pcm_hw_params(handle, params)) < 0) {
        fprintf(stderr, "[ALSA Error] Commit hw params failed: %s\n", snd_strerror(err));
        snd_pcm_close(handle);
        return NULL;
    }

    return handle;
}

static int set_nonblocking(int fd) {
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags < 0) return -1;
    return fcntl(fd, F_SETFL, flags | O_NONBLOCK);
}

int main(int argc, char **argv) {
    int port = DEFAULT_PORT;
    const char *device = DEFAULT_DEVICE;
    int stdout_mode = 0;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--stdout") == 0) {
            stdout_mode = 1;
            argv[i] = (char *)"-s";
        }
    }

    int opt;
    while ((opt = getopt(argc, argv, "p:d:sh")) != -1) {
        switch (opt) {
            case 'p': port = parse_int(optarg); break;
            case 'd': device = optarg; break;
            case 's': stdout_mode = 1; break;
            case 'h':
            default:
                printf("Usage: %s [-p port] [-d alsa_dev] [-s|--stdout]\n", argv[0]);
                printf("  -p <port>        HTTP Streaming Port (default: %d)\n", DEFAULT_PORT);
                printf("  -d <alsa_dev>    ALSA Capture Device (default: %s)\n", DEFAULT_DEVICE);
                printf("  -s, --stdout     Write raw 16 kHz mono S16_LE PCM to stdout\n");
                return 0;
        }
    }

    signal(SIGINT, sigint_handler);
    signal(SIGTERM, sigint_handler);
    if (!stdout_mode) {
        signal(SIGPIPE, SIG_IGN);
    }

    int server_fd = -1;
    if (!stdout_mode) {
        server_fd = socket(AF_INET, SOCK_STREAM, 0);
        if (server_fd < 0) {
            perror("socket");
            return 1;
        }
        int reuse = 1;
        setsockopt(server_fd, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse));
        set_nonblocking(server_fd);

        struct sockaddr_in serv_addr;
        memset(&serv_addr, 0, sizeof(serv_addr));
        serv_addr.sin_family = AF_INET;
        serv_addr.sin_addr.s_addr = INADDR_ANY;
        serv_addr.sin_port = htons((uint16_t)port);

        if (bind(server_fd, (struct sockaddr *)&serv_addr, sizeof(serv_addr)) < 0) {
            perror("bind");
            close(server_fd);
            return 1;
        }
        if (listen(server_fd, 5) < 0) {
            perror("listen");
            close(server_fd);
            return 1;
        }
        printf("============================================================\n");
        printf("   MixPad D1 Dual-Mic Beamforming & Audio Streamer (v3.0)   \n");
        printf("============================================================\n");
        printf("ALSA Hardware Target: %s (Rockchip PDM)\n", device);
        printf("Dual-Mic Baseline   : Channels 2 & 3 (25mm hardware spacing)\n");
        printf("Filters Active      : 150 Hz High-pass + 4,500 Hz Anti-Hiss Low-pass\n");
        printf("Noise Gate          : Adaptive Downward Expander (Zero pause hiss)\n");
        printf("HTTP Stream URLs:\n");
        printf("  -> http://<mixpad_ip>:%d/mic.wav   [Dual-Mic Coherent Beam: Ch2 + Ch3]\n", port);
        printf("  -> http://<mixpad_ip>:%d/diff.wav  [Dual-Mic Differential: Ch2 - Ch3]\n", port);
        printf("  -> http://<mixpad_ip>:%d/mic1.wav  [Solo Mic 1 (Ch2)]\n", port);
        printf("  -> http://<mixpad_ip>:%d/mic2.wav  [Solo Mic 2 (Ch3)]\n", port);
        printf("============================================================\n");
    }
    if (!stdout_mode) {
        printf("[Ready] Waiting for incoming stream connections...\n\n");
    }

    client_t clients[MAX_CLIENTS];
    for (int i = 0; i < MAX_CLIENTS; i++) {
        clients[i].fd = -1;
        clients[i].mode = MODE_BEAMFORMED;
    }
    int num_clients = 0;

    snd_pcm_t *pcm = NULL;
    if (stdout_mode) {
        pcm = alsa_open_capture(device, STDOUT_BATCH, 4 * STDOUT_BATCH);
        if (!pcm) return 1;
    }
    int16_t raw_4ch[PERIOD_SIZE * CHANNELS_HW];

    int16_t out_beam[PERIOD_SIZE];
    int16_t batch[STDOUT_BATCH + PERIOD_SIZE];
    size_t batched = 0;
    int16_t out_diff[PERIOD_SIZE];
    int16_t out_m1[PERIOD_SIZE];
    int16_t out_m2[PERIOD_SIZE];

    /* High-pass Filter (~150 Hz): Cuts rumble & DC offset */
    float hp_in_b = 0.0f, hp_out_b = 0.0f;
    float hp_in_d = 0.0f, hp_out_d = 0.0f;
    float hp_in_1 = 0.0f, hp_out_1 = 0.0f;
    float hp_in_2 = 0.0f, hp_out_2 = 0.0f;
    const float hp_r = 0.945f;

    /* 2-Pole Low-Pass Filter (~4,500 Hz): Eliminates PDM sigma-delta static hiss */
    float lp1_b = 0.0f, lp2_b = 0.0f;
    float lp1_d = 0.0f, lp2_d = 0.0f;
    float lp1_1 = 0.0f, lp2_1 = 0.0f;
    float lp1_2 = 0.0f, lp2_2 = 0.0f;
    const float lp_alpha = 0.55f;

    /* Dynamic Gain & Noise Gate */
    float current_gain = 25.0f;
    float gate_gain = 0.1f;
    int hold_timer = 0;

    uint8_t wav_header[44];
    build_wav_header(wav_header, SAMPLE_RATE, 1, 16);

    const char *http_resp =
        "HTTP/1.1 200 OK\r\n"
        "Content-Type: audio/x-wav\r\n"
        "Access-Control-Allow-Origin: *\r\n"
        "Connection: close\r\n"
        "Cache-Control: no-cache, no-store\r\n\r\n";

    uint32_t telemetry_counter = 0;

    while (g_running) {
        /* Accept client connections */
        if (!stdout_mode) {
            struct sockaddr_in cli_addr;
            socklen_t cli_len = sizeof(cli_addr);
            int new_fd = accept(server_fd, (struct sockaddr *)&cli_addr, &cli_len);

            if (new_fd >= 0) {
            set_nonblocking(new_fd);

            int nodelay = 1;
            setsockopt(new_fd, IPPROTO_TCP, TCP_NODELAY, &nodelay, sizeof(nodelay));
            int sndbuf = 2048; /* Tiny 2KB buffer (~64 ms) */
            setsockopt(new_fd, SOL_SOCKET, SO_SNDBUF, &sndbuf, sizeof(sndbuf));

            char req_buf[512];
            int n = recv(new_fd, req_buf, sizeof(req_buf) - 1, 0);
            if (n > 0) req_buf[n] = '\0';
            else req_buf[0] = '\0';

            stream_mode_t requested_mode = MODE_BEAMFORMED;
            if (strstr(req_buf, "/diff")) requested_mode = MODE_DIFF;
            else if (strstr(req_buf, "/mic1") || strstr(req_buf, "/ch2")) requested_mode = MODE_MIC1;
            else if (strstr(req_buf, "/mic2") || strstr(req_buf, "/ch3")) requested_mode = MODE_MIC2;

            char client_ip[INET_ADDRSTRLEN];
            inet_ntop(AF_INET, &cli_addr.sin_addr, client_ip, sizeof(client_ip));

            int slot = -1;
            for (int i = 0; i < MAX_CLIENTS; i++) {
                if (clients[i].fd == -1) { slot = i; break; }
            }

            if (slot >= 0) {
                send(new_fd, http_resp, strlen(http_resp), 0);
                send(new_fd, wav_header, sizeof(wav_header), 0);

                clients[slot].fd = new_fd;
                clients[slot].mode = requested_mode;
                num_clients++;

                const char *mode_str = "Dual-Mic Beamform (Ch2 + Ch3)";
                if (requested_mode == MODE_DIFF) mode_str = "Differential Dual-Mic (Ch2 - Ch3)";
                else if (requested_mode == MODE_MIC1) mode_str = "Solo Mic 1 (Ch2)";
                else if (requested_mode == MODE_MIC2) mode_str = "Solo Mic 2 (Ch3)";

                printf("[Client Connected] %s | Mode: %s (Active: %d)\n", client_ip, mode_str, num_clients);

                if (pcm == NULL) {
                    printf("[Audio Engine] Activating hardware PDM capture on %s...\n", device);
                    pcm = alsa_open_capture(device, PERIOD_SIZE, 1024); /* 64 ms ring buffer for low latency */
                }
            } else {
                close(new_fd);
            }
            }
        }

        if (!stdout_mode && num_clients == 0) {
            if (pcm != NULL) {
                printf("[Audio Engine] Idle. Pausing hardware capture (Power save).\n");
                snd_pcm_close(pcm);
                pcm = NULL;
            }
            usleep(50000);
            continue;
        }

        snd_pcm_sframes_t frames_read = snd_pcm_readi(pcm, raw_4ch, PERIOD_SIZE);

        if (frames_read < 0) {
            frames_read = snd_pcm_recover(pcm, (int)frames_read, 0);
            if (frames_read < 0) {
                usleep(5000);
                continue;
            }
        }

        if (frames_read == 0) continue;

        int16_t max_m1 = 0, max_m2 = 0;
        float beam_chunk_peak = 0.0f;

        /* Step 1: Filter & Beamform */
        for (int i = 0; i < frames_read; i++) {
            /* Real physical microphones are Channel 2 and Channel 3 */
            int16_t m1_raw = raw_4ch[i * CHANNELS_HW + 2];
            int16_t m2_raw = raw_4ch[i * CHANNELS_HW + 3];

            if (abs(m1_raw) > max_m1) max_m1 = abs(m1_raw);
            if (abs(m2_raw) > max_m2) max_m2 = abs(m2_raw);

            /* Coherent sum (Broadside Beam) and Differential */
            float b_sum  = ((float)m1_raw + (float)m2_raw) * 0.5f;

            /* 150 Hz High-Pass DC & Rumble Filter */
            float hp_b = b_sum - hp_in_b + hp_r * hp_out_b;
            hp_in_b = b_sum; hp_out_b = hp_b;

            /* 2-Pole 4.5 kHz Low-Pass Filter (wipes out PDM digital hiss) */
            lp1_b += (hp_b - lp1_b) * lp_alpha;
            lp2_b += (lp1_b - lp2_b) * lp_alpha;

            float abs_b = fabsf(lp2_b);
            if (abs_b > beam_chunk_peak) beam_chunk_peak = abs_b;

            /* Save filtered intermediate samples */
            out_beam[i] = (int16_t)lp2_b;

            /* Only HTTP clients can ask for the other three signals. */
            if (stdout_mode) continue;

            float b_diff = ((float)m1_raw - (float)m2_raw) * 0.5f;
            float hp_d = b_diff - hp_in_d + hp_r * hp_out_d;
            hp_in_d = b_diff; hp_out_d = hp_d;

            float hp_1 = (float)m1_raw - hp_in_1 + hp_r * hp_out_1;
            hp_in_1 = (float)m1_raw; hp_out_1 = hp_1;

            float hp_2 = (float)m2_raw - hp_in_2 + hp_r * hp_out_2;
            hp_in_2 = (float)m2_raw; hp_out_2 = hp_2;

            lp1_d += (hp_d - lp1_d) * lp_alpha;
            lp2_d += (lp1_d - lp2_d) * lp_alpha;

            lp1_1 += (hp_1 - lp1_1) * lp_alpha;
            lp2_1 += (lp1_1 - lp2_1) * lp_alpha;

            lp1_2 += (hp_2 - lp1_2) * lp_alpha;
            lp2_2 += (lp1_2 - lp2_2) * lp_alpha;

            out_diff[i] = (int16_t)lp2_d;
            out_m1[i]   = (int16_t)lp2_1;
            out_m2[i]   = (int16_t)lp2_2;
        }

        /* Step 2: Adaptive Downward Expander / Noise Gate */
        if (beam_chunk_peak > SPEECH_THRESH) {
            /* Active speech detected: open gate fully with fast attack */
            gate_gain = gate_gain * 0.7f + 1.0f * 0.3f;
            hold_timer = GATE_HOLD_FRAMES; /* Reset hold timer */

            /* Calculate speech AGC */
            float desired_gain = AGC_TARGET_LEVEL / beam_chunk_peak;
            if (desired_gain > AGC_MAX_GAIN) desired_gain = AGC_MAX_GAIN;
            if (desired_gain < 1.0f) desired_gain = 1.0f;

            if (desired_gain < current_gain) {
                current_gain = current_gain * (1.0f - 0.15f) + desired_gain * 0.15f;
            } else {
                current_gain = current_gain * (1.0f - 0.003f) + desired_gain * 0.003f;
            }
        } else {
            /* Silence: hold gate open briefly, then smoothly close gate */
            if (hold_timer > 0) {
                hold_timer--;
            } else {
                /* Smoothly fade out the background noise floor to silence */
                gate_gain = gate_gain * 0.92f + GATE_ATTENUATION * 0.08f;
            }
        }

        float effective_gain = current_gain * gate_gain;

        /* Step 3: Apply Effective Gain + Soft Limiting */
        for (int i = 0; i < frames_read; i++) {
            out_beam[i] = soft_limit((float)out_beam[i] * effective_gain);
            if (stdout_mode) continue;
            out_diff[i] = soft_limit((float)out_diff[i] * effective_gain);
            out_m1[i]   = soft_limit((float)out_m1[i]   * effective_gain);
            out_m2[i]   = soft_limit((float)out_m2[i]   * effective_gain);
        }

        /* Live Terminal Telemetry */
        telemetry_counter++;
        if (!stdout_mode && telemetry_counter % 31 == 0) {
            const char *gate_state = (gate_gain > 0.5f) ? "[TALKING]" : "[SILENCE]";
            printf("\r[Telemetry] Mic1(L): %4d | Mic2(R): %4d | Voice: %4.0f | AGC: %4.1fx | Gate: %s ",
                   max_m1, max_m2, beam_chunk_peak, current_gain, gate_state);
            fflush(stdout);
        }

        /* Broadcast frames to stdout or connected HTTP clients */
        int bytes_to_send = (int)frames_read * sizeof(int16_t);
        if (stdout_mode) {
            memcpy(batch + batched, out_beam, (size_t)bytes_to_send);
            batched += (size_t)frames_read;
            if (batched >= STDOUT_BATCH) {
                if (write(STDOUT_FILENO, batch, STDOUT_BATCH * sizeof(int16_t)) < 0) {
                    break;
                }
                batched -= STDOUT_BATCH;
                memmove(batch, batch + STDOUT_BATCH, batched * sizeof(int16_t));
            }
            continue;
        }

        for (int i = 0; i < MAX_CLIENTS; i++) {
            if (clients[i].fd < 0) continue;

            int16_t *src_buf = out_beam;
            switch (clients[i].mode) {
                case MODE_DIFF: src_buf = out_diff; break;
                case MODE_MIC1: src_buf = out_m1; break;
                case MODE_MIC2: src_buf = out_m2; break;
                default:        src_buf = out_beam; break;
            }

            int sent = send(clients[i].fd, src_buf, bytes_to_send, MSG_NOSIGNAL);
            if (sent < 0) {
                if (errno == EAGAIN || errno == EWOULDBLOCK) continue;
                close(clients[i].fd);
                clients[i].fd = -1;
                num_clients--;
                printf("\n[Client Disconnected] (Active: %d)\n", num_clients);
            }
        }
    }

    if (!stdout_mode) printf("\n[Shutdown] Cleaning up...\n");
    for (int i = 0; i < MAX_CLIENTS; i++) {
        if (clients[i].fd >= 0) close(clients[i].fd);
    }
    if (server_fd >= 0) close(server_fd);
    if (pcm) snd_pcm_close(pcm);

    return 0;
}
