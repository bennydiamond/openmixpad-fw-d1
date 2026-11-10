#ifndef MIXPAD_NETWORK_CONFIG_H
#define MIXPAD_NETWORK_CONFIG_H

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define MIXPAD_NETWORK_JSON "/userdata/cfg/network.json"
#define MIXPAD_CONFIG_BUS "org.mixpad.Config"

static const char *mixpad_find_gdbus(void) {
    if (access("/usr/bin/gdbus", X_OK) == 0) return "/usr/bin/gdbus";
    if (access("/rom/usr/bin/gdbus", X_OK) == 0) return "/rom/usr/bin/gdbus";
    return "gdbus";
}

static int mixpad_run_gdbus(char *const argv[], char *output, size_t output_size) {
    int pipefd[2] = {-1, -1};
    if (output && pipe(pipefd) != 0) return -1;

    pid_t pid = fork();
    if (pid < 0) {
        if (output) {
            close(pipefd[0]);
            close(pipefd[1]);
        }
        return -1;
    }
    if (pid == 0) {
        if (output) {
            close(pipefd[0]);
            dup2(pipefd[1], STDOUT_FILENO);
            close(pipefd[1]);
        } else {
            int nullfd = open("/dev/null", O_WRONLY);
            if (nullfd >= 0) {
                dup2(nullfd, STDOUT_FILENO);
                close(nullfd);
            }
        }
        const char *bin = mixpad_find_gdbus();
        execv(bin, argv);
        execvp("gdbus", argv);
        _exit(127);
    }

    if (output) {
        close(pipefd[1]);
        size_t used = 0;
        while (used + 1 < output_size) {
            ssize_t n = read(pipefd[0], output + used, output_size - used - 1);
            if (n <= 0) break;
            used += (size_t)n;
        }
        output[used] = '\0';
        close(pipefd[0]);
    }
    int status;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) return -1;
    }
    return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

static int mixpad_configd_available(void) {
    char *argv[] = {
        "gdbus", "call", "--system", "--timeout", "1", "--dest", "org.freedesktop.DBus",
        "--object-path", "/org/freedesktop/DBus", "--method",
        "org.freedesktop.DBus.NameHasOwner", MIXPAD_CONFIG_BUS, NULL
    };
    char output[32];
    return mixpad_run_gdbus(argv, output, sizeof(output)) == 0 &&
           strncmp(output, "(true", 5) == 0;
}

static int mixpad_append_gvariant_string(char *out, size_t capacity, size_t *used,
                                         const char *value) {
    if (*used + 1 >= capacity) return -1;
    out[(*used)++] = '"';
    for (const unsigned char *p = (const unsigned char *)value; *p; p++) {
        const char *escape = NULL;
        switch (*p) {
        case '"': escape = "\\\""; break;
        case '\\': escape = "\\\\"; break;
        case '\b': escape = "\\b"; break;
        case '\f': escape = "\\f"; break;
        case '\n': escape = "\\n"; break;
        case '\r': escape = "\\r"; break;
        case '\t': escape = "\\t"; break;
        default: break;
        }
        if (escape) {
            size_t n = strlen(escape);
            if (*used + n >= capacity) return -1;
            memcpy(out + *used, escape, n);
            *used += n;
        } else if (*p < 0x20) {
            int n = snprintf(out + *used, capacity - *used, "\\u%04x", *p);
            if (n < 0 || (size_t)n >= capacity - *used) return -1;
            *used += (size_t)n;
        } else {
            if (*used + 1 >= capacity) return -1;
            out[(*used)++] = (char)*p;
        }
    }
    if (*used + 1 >= capacity) return -1;
    out[(*used)++] = '"';
    out[*used] = '\0';
    return 0;
}

static int mixpad_append_network_entry(char *dict, size_t capacity, size_t *used,
                                       const char *key, const char *value) {
    int n = snprintf(dict + *used, capacity - *used, "%s'%s': ",
                     *used == 1 ? "" : ", ", key);
    if (n < 0 || (size_t)n >= capacity - *used) return -1;
    *used += (size_t)n;
    return mixpad_append_gvariant_string(dict, capacity, used, value);
}

static int mixpad_acquire_file_lock(const char *path) {
    size_t lock_size = strlen(path) + sizeof(".lock");
    char *lock_path = malloc(lock_size);
    if (!lock_path) return -1;
    snprintf(lock_path, lock_size, "%s.lock", path);
    int fd = open(lock_path, O_CREAT | O_RDWR, 0644);
    free(lock_path);
    if (fd < 0) return -1;

    struct timespec pause = {.tv_sec = 0, .tv_nsec = 10000000};
    for (int elapsed = 0; elapsed <= 500; elapsed += 10) {
        if (flock(fd, LOCK_EX | LOCK_NB) == 0) return fd;
        if (errno != EWOULDBLOCK && errno != EAGAIN) break;
        if (elapsed < 500) nanosleep(&pause, NULL);
    }
    close(fd);
    return -1;
}

static void mixpad_release_file_lock(int fd) {
    flock(fd, LOCK_UN);
    close(fd);
}

static int mixpad_request_network_update(const char *ssid, int is_static,
                                        const char *ip, const char *netmask,
                                        const char *gateway, const char *dns) {
    char dict[4096] = "{";
    size_t used = 1;
    const char *entries[][2] = {
        {"wifi_ssid", ssid},
        {"dhcp", is_static ? "false" : "true"},
        {"ip_address", is_static ? ip : ""},
        {"netmask", is_static ? netmask : ""},
        {"gateway", is_static ? gateway : ""},
        {"dns", is_static ? dns : ""}
    };
    for (size_t i = 0; i < sizeof(entries) / sizeof(entries[0]); i++) {
        if (mixpad_append_network_entry(dict, sizeof(dict), &used,
                                        entries[i][0], entries[i][1]) != 0) return -1;
    }
    if (used + 2 >= sizeof(dict)) return -1;
    dict[used++] = '}';
    dict[used] = '\0';

    char *argv[] = {
        "gdbus", "call", "--system", "--timeout", "1", "--dest", MIXPAD_CONFIG_BUS,
        "--object-path", "/org/mixpad/Config", "--method",
        "org.mixpad.Config.Set", "network", dict, NULL
    };
    return mixpad_run_gdbus(argv, NULL, 0);
}

static void mixpad_write_json_string(FILE *f, const char *value) {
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

static void mixpad_read_hostname(char *hostname, size_t size) {
    FILE *f = fopen(MIXPAD_NETWORK_JSON, "r");
    if (!f) return;
    char line[512];
    while (fgets(line, sizeof(line), f)) {
        char *key = strstr(line, "\"hostname\"");
        if (!key) continue;
        char *p = strchr(key + strlen("\"hostname\""), ':');
        if (!p) continue;
        p++;
        while (*p == ' ' || *p == '\t') p++;
        if (*p != '"') continue;
        p++;
        size_t n = 0;
        while (*p && *p != '"' && n + 1 < size) {
            if (*p == '\\' && p[1]) p++;
            hostname[n++] = *p++;
        }
        hostname[n] = '\0';
        break;
    }
    fclose(f);
}

static int mixpad_fallback_network_update(const char *ssid, int is_static,
                                          const char *ip, const char *netmask,
                                          const char *gateway, const char *dns) {
    int lock_fd = mixpad_acquire_file_lock(MIXPAD_NETWORK_JSON);
    if (lock_fd < 0) return -1;

    char hostname[64] = "mixpad-d1";
    mixpad_read_hostname(hostname, sizeof(hostname));
    const char *tmp_path = MIXPAD_NETWORK_JSON ".tmp";
    FILE *f = fopen(tmp_path, "w");
    int ok = f != NULL;
    if (ok) {
        fprintf(f, "{\n  \"format\": \"org.mixpad.config\",\n  \"schema_version\": 1,\n"
                   "  \"owner\": \"mixpad_configd\",\n  \"namespace\": \"network\",\n  \"data\": {\n"
                   "    \"hostname\": ");
        mixpad_write_json_string(f, hostname);
        fprintf(f, ",\n    \"wifi_ssid\": ");
        mixpad_write_json_string(f, ssid);
        fprintf(f, ",\n    \"dhcp\": \"%s\",\n    \"ip_address\": ",
                is_static ? "false" : "true");
        mixpad_write_json_string(f, is_static ? ip : "");
        fprintf(f, ",\n    \"netmask\": ");
        mixpad_write_json_string(f, is_static ? netmask : "");
        fprintf(f, ",\n    \"gateway\": ");
        mixpad_write_json_string(f, is_static ? gateway : "");
        fprintf(f, ",\n    \"dns\": ");
        mixpad_write_json_string(f, is_static ? dns : "");
        fprintf(f, "\n  }\n}\n");
        ok = !ferror(f) && fflush(f) == 0 && fsync(fileno(f)) == 0;
        if (fclose(f) != 0) ok = 0;
        if (ok) {
            if (rename(tmp_path, MIXPAD_NETWORK_JSON) != 0) {
                ok = 0;
                unlink(tmp_path);
            } else {
                int dir_fd = open("/userdata/cfg", O_RDONLY);
                if (dir_fd >= 0) {
                    (void)fsync(dir_fd);
                    close(dir_fd);
                }
            }
        } else {
            unlink(tmp_path);
        }
    }
    mixpad_release_file_lock(lock_fd);
    return ok ? 0 : -1;
}

static int mixpad_update_network(const char *ssid, int is_static, const char *ip,
                                 const char *netmask, const char *gateway, const char *dns) {
    if (mixpad_configd_available()) {
        return mixpad_request_network_update(ssid, is_static, ip, netmask, gateway, dns);
    }
    return mixpad_fallback_network_update(ssid, is_static, ip, netmask, gateway, dns);
}

#endif
