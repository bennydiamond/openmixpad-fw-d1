#ifndef MIXPAD_RECOVERY_PKG_STREAM_H
#define MIXPAD_RECOVERY_PKG_STREAM_H

#include "sha256.h"

#include <stddef.h>
#include <stdint.h>

#define PKG_FORMAT_VERSION      2
#define PKG_MAX_ENTRIES         256
#define PKG_MAX_MANIFEST_BYTES  (1024 * 1024)
#define PKG_RECOVERY_PREFIX     "/orb_data/recovery/"
#define PKG_RECOVERY_NEXT_DIR   "/orb_data/recovery.next/"
#define PKG_RELEASE_STAMP_PATH  "/oem/release_stamp" /* present => complete release snapshot */
/* For curl: the device's /etc/ssl/certs is empty, and this bundle from the stock firmware is what it can verify with. */
#define PKG_CA_BUNDLE           "/oem/config/cacert.pem"

typedef struct {
    char path[256];
    uint32_t mode;
    int64_t size;
    char sha256[SHA256_HEX_SIZE];
    char component[64];
    char version[96];
} pkg_file_entry_t;

typedef struct {
    int format_version;
    char type[16];     /* "full" or "ui" */
    char version[96];
    int complete;      /* derived: ships PKG_RELEASE_STAMP_PATH; absent files are stale (pkg_gc_stale_files) */
    size_t recovery_count;
    pkg_file_entry_t *recovery;
    size_t file_count;
    pkg_file_entry_t *files;
} pkg_manifest_t;

typedef enum {
    PKG_EXTRACT_RECOVERY = 1 << 0, /* stages recovery entries into recovery.next */
    PKG_EXTRACT_FILES    = 1 << 1  /* installs payload entries into target root */
} pkg_extract_flags_t;

typedef int (*pkg_entry_hook_t)(size_t index, size_t total, const pkg_file_entry_t *entry, void *ctx);

void pkg_manifest_init(pkg_manifest_t *m);
void pkg_manifest_free(pkg_manifest_t *m);

/* Parse canonical manifest JSON text and validate v2 schema + path/mode/hash rules. */
int pkg_parse_manifest_json(const char *json, size_t len, pkg_manifest_t *out, char *err, size_t err_sz);

/* Pass 1: validate archive structure, manifest.json, and all entry SHA-256 + sizes in-stream. */
int pkg_inspect_archive(const char *archive_path, pkg_manifest_t *out_manifest,
                        pkg_entry_hook_t on_progress, void *ctx,
                        char *err, size_t err_sz);

/* Pass 2: stream-extract recovery and/or target files directly into destination under root_dir. */
int pkg_extract_archive(const char *archive_path, const char *root_dir,
                        const pkg_manifest_t *manifest, unsigned int flags,
                        pkg_entry_hook_t pre_file, pkg_entry_hook_t post_file, void *ctx,
                        char *err, size_t err_sz);

/* Merge installed manifest entries into <root_dir>/userdata/update-manifest.json cleanly. */
int pkg_update_installed_state(const char *root_dir, const pkg_manifest_t *manifest,
                               char *err, size_t err_sz);

/* Load <root_dir>/userdata/update-manifest.json (installed state written by pkg_update_installed_state). */
int pkg_load_installed_state(const char *root_dir, pkg_manifest_t *out, char *err, size_t err_sz);

/* Re-hash installed files tracked in the installed state and compare with recorded SHA-256.
 * components_csv: comma-separated component filter, or NULL/"" for all tracked files.
 * On success returns 0 and sets *verified_count. */
int pkg_verify_installed(const char *root_dir, const char *components_csv,
                         size_t *verified_count, char *err, size_t err_sz);

/* Recorded version of an installed component (error if untracked or versions conflict). */
int pkg_installed_component_version(const char *root_dir, const char *component,
                                    char *out, size_t out_sz, char *err, size_t err_sz);

/* True for paths the updater must never delete (boot/recovery chain, updater state). */
int pkg_is_protected_path(const char *path);

/* Post-health-gate cleanup for `complete` packages: delete installed files that are tracked in
 * the installed state but absent from `manifest->files`, then drop them from the state.
 * Refuses (returns -1, deletes nothing) unless the recovery tools are present and executable
 * under <root>/orb_data/recovery. Missing files count as already removed. */
int pkg_gc_stale_files(const char *root_dir, const pkg_manifest_t *manifest,
                       size_t *removed_count, char *err, size_t err_sz);

/* Find (and optionally delete) interrupted-install temp files: "<path>.mixpad-new" for every
 * entry in `m` (may be NULL) and <root>/userdata/update-manifest.json.new.
 * report() is called for each one found. Returns the number found. */
int pkg_scan_stage_temps(const char *root_dir, const pkg_manifest_t *m, int do_clean,
                         void (*report)(const char *path, void *ctx), void *ctx);

/* stat()-free path classification (the device's glibc 2.29 does not export stat/lstat for linking):
 * returns PKG_PATH_MISSING, PKG_PATH_FILE (plain non-directory, not a symlink) or PKG_PATH_OTHER
 * (symlink, directory, or unreadable). Never follows symlinks. */
#define PKG_PATH_MISSING 0
#define PKG_PATH_FILE    1
#define PKG_PATH_OTHER   2
int pkg_path_kind(const char *path);

/* ---- Generic pieces of the reader, for the recovery suite's other archives (backup.c) ---- */

/* A strict JSON reader over a buffer: whitespace, one expected character, a string (ASCII escapes only),
 * an integer, and skipping any value. Each returns 0 on success, -1 on a syntax error. */
typedef struct {
    const char *p;
    const char *end;
} pkg_json_cursor_t;
void pkg_json_skip_ws(pkg_json_cursor_t *c);
int pkg_json_consume(pkg_json_cursor_t *c, char expected);
int pkg_json_string(pkg_json_cursor_t *c, char *out, size_t out_sz);
int pkg_json_int64(pkg_json_cursor_t *c, int64_t *out);
int pkg_json_skip_value(pkg_json_cursor_t *c);

/* A streaming .tar.gz reader (POSIX ustar, header checksums, the gzip trailer checked at the end). */
typedef struct pkg_tar_reader pkg_tar_reader_t;
pkg_tar_reader_t *pkg_tar_open(const char *path, char *err, size_t err_sz);
/* The next entry: 0, or 1 at the end of the archive, or -1 on error. name gets the full name (prefix
 * joined), typeflag the ustar type ('0' for a regular file). */
int pkg_tar_next(pkg_tar_reader_t *r, char *name, size_t name_sz, char *typeflag, int64_t *size,
                 char *err, size_t err_sz);
/* Reads the payload of the current entry (size bytes) and its padding, computing its SHA-256 into
 * hex_out. It goes to out_fd when >= 0, and into mem when mem_sz >= size (mem may be NULL). */
int pkg_tar_payload(pkg_tar_reader_t *r, int64_t size, int out_fd, void *mem, size_t mem_sz,
                    char hex_out[SHA256_HEX_SIZE], char *err, size_t err_sz);
void pkg_tar_close(pkg_tar_reader_t *r);

#endif
