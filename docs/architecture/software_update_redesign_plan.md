# MixPad D1 Software Update & Recovery Redesign — Implementation Plan

> **Purpose**: Living implementation roadmap and checkpoint tracker for redesigning the MixPad D1 software update and recovery system. Update checkboxes (`[x]`) as milestones complete so work can resume seamlessly across sessions.

---

## 1. Agreed Architectural Decisions

1. **Permanent Recovery Partition (`/orb_data`)**:
   - Recovery binaries live permanently in `/orb_data/recovery/` (`updater`, `recovery_web`, `recovery_lcd` — or combined `recovery_web` + `updater`), surviving reboots and broken `/oem` or `/userdata` updates.
   - Two-slot safety for recovery self-updates: new recovery tools from a package are extracted and verified into `/orb_data/recovery.next/`, executed from there, and promoted to `/orb_data/recovery/` (keeping `/orb_data/recovery.prev/`) only after validation.
2. **No `/orb_data` Payload Rollback**:
   - Remove the 37 MiB critical-file backup/rollback mechanism in `/orb_data`.
   - Failed updates or startup crashes remain in **Recovery Mode** (LCD status + Recovery Web UI for re-uploading a valid package).
3. **No `/userdata` Package Persistence & Low-RAM Streaming**:
   - Uploaded packages stay in `/tmp` (`tmpfs`) only during the update session. Losing a transient package on crash/power loss is safe because `/orb_data/recovery/` is always available on reboot.
   - **Two-pass streaming extraction**:
     - *Pass 1 (Pre-stop)*: Verify `manifest.json` and every `payload/NNNN` SHA-256 in-stream (`io.Discard` / memory hash) without unpacking extra files into `/tmp`.
     - *Pass 2 (Post-stop)*: Stop userland services (`mixpad_gui`, `mixpad_webd`, etc.), then stream-extract one payload file at a time directly to its destination on `/oem` or `/userdata` (atomic write-temp + `fsync` + `rename`, falling back to remove-then-write only if `/oem` free space is smaller than that single file).
   - Stream HTTP multipart uploads directly to `/tmp/update.tar.gz` in fixed 64 KB chunks (zero full-package RAM buffering), checking `statvfs("/tmp")` free space so large packages (tens of MB) cannot exhaust `tmpfs`.
   - Note on live device capacities (`df`): `/tmp` has ~235 MiB (`~227 MiB` free), `/oem` has ~102 MiB (`~26.8 MiB` free), `/userdata` has ~182 MiB (`~163 MiB` free), and `/orb_data` has ~41.8 MiB (`~38.5 MiB` free).
4. **Simplified Package Profiles (`full` and `ui`)**:
   - Drop arbitrary 15-component partial updates.
   - Support two profiles:
     - `full`: complete coherent system release (`/oem/*` binaries/scripts + `libapp.so` + optional `recovery/*`).
     - `ui`: LCD UI (`libapp.so`) and/or Web UI (`mixpad_webd` binary replaced outright—no `/oem/www` asset duplication) + optional `recovery/*`.
   - Simplified `manifest.json` (package type, release version + git provenance, optional recovery runner descriptors, file list).
5. **Cold-Boot & Crash-Loop Recovery Marker (`/orb_data/.update_in_progress`)**:
   - Update marker lives at `/orb_data/.update_in_progress` (`fsync`'d on create and remove), keeping `/userdata` strictly for user config/UI/data and isolating marker writes from payload extraction.
   - On boot (or runtime crash), if `/orb_data/.update_in_progress` exists **or** `mixpad_webd` / `mixpad_gui` fail health checks / crash-loop repeatedly, automatically enter `/orb_data/recovery/`.
6. **Hardware Failsafes & `wifi_failover.sh` Coexistence**:
   - Never gate or disable the 30s physical button hard reset (`btn_listener.sh` / `power-key.sh`), `wifi_failover.sh`, `dropbear`/`inetd`, `mixpad_dimmerd`, or `thermal_supervisor.sh`.
   - Do not reset PL7211 GPIO 104 during updates so room lighting state is preserved.
   - Use `/tmp/update_active.pid` (containing the updater's PID) only during the brief handoff between killing `mixpad_webd` and starting `recovery_web`. `wifi_failover.sh` checks **PID liveness** (`kill -0`) on `/tmp/update_active.pid` and `pidof` on the recovery web process so a crashed updater can never leave a stale lock that blocks Wi-Fi failover.
   - Port allocation: `recovery_web` binds `:8080` always (and `:80` when `mixpad_portal` is not active), so even if Wi-Fi drops into AP failover (`MixPad-D1-Recovery` / `mixpad_portal` on `:80`), recovery upload remains reachable on `http://10.201.126.1:8080`.
7. **Minimal C Binaries for Recovery**:
   - **LCD Recovery/Progress UI (`mixpad_recovery_lcd`)**: Standalone C binary using DRM dumb buffers (`libdrm.so.2` + `libc.so.6`, no FFmpeg/Flutter/LVGL), ~40–60 KB, <2 MB RAM. Draws status header, progress bar (`0–100%`), animated spinner, IP address, and error banner via a simple stdin/UNIX-socket line protocol.
   - **Recovery Web UI & Updater (`mixpad_recovery_web` / `mixpad_updater`)**: Implement in C (targeting ~100–250 KB total vs. 7–8 MB Go binaries), linking `libz.so.1` (`/rom/usr/lib`) for gzip + SHA-256 integrity validation only (no Ed25519 signing/verification—anyone in the community can build valid packages), with streaming multipart upload. *(Host-side `mixpad-update` packager tool in Go remains for building packages.)*

---

## 2. Target Files & Directory Layout

### On Device
```text
/orb_data/
├── .update_in_progress          # fsync'd marker during apply + startup verification
├── last_update_error.log        # optional persisted error reason for Recovery Web/LCD
├── recovery/                    # active permanent recovery suite
│   ├── mixpad_updater           # C: two-pass stream verifier/installer + orchestrator
│   ├── mixpad_recovery_web      # C: lightweight HTTP progress/SSE + upload recovery server
│   └── mixpad_recovery_lcd      # C: DRM dumb-buffer progress bar + spinner + error UI
├── recovery.next/               # staged & verified newer recovery tools before promotion
└── recovery.prev/               # previous known-good recovery tools
```

### In Repository
- **New C Recovery Suite**: `src/recovery/`
  - `src/recovery/mixpad_recovery_lcd.c` (DRM/KMS dumb buffer renderer + 8×16 / 5×7 bitmap font + spinner/progress bar + socket/stdin control)
  - `src/recovery/mixpad_recovery_web.c` (HTTP server on `:8080` + optional `:80`, SSE/JSON status, streaming multipart `.tar.gz` upload to `/tmp`, triggers `mixpad_updater`)
  - `src/recovery/mixpad_updater.c` (two-pass `.tar.gz` streaming verify & apply, `/oem` rw/ro remount, `/orb_data/.update_in_progress` lifecycle, health-checked restart)
  - `src/recovery/sha256.c` / `sha256.h` (compact C SHA-256 helper, or link `/rom/usr/lib/libcrypto.so.1.0.0`)
- **Updated Packager & Webd Handoff**:
  - `deploy/package.json` & `src/Makefile` (`full` / `ui` profiles + building `src/recovery/`)
  - `src/go/mixpad/internal/updatepkg/` (host packager/release metadata updated for simplified manifest + `recovery/` entries; legacy device-side `/orb_data` rollback removed)
  - `src/go/mixpad/internal/webd/update.go` & `static/index.html` (streaming upload via `MultipartReader()`, `202 Accepted` handoff to `/orb_data/recovery/mixpad_updater`, inline progress monitor auto-reconnecting to recovery web and reloading once `mixpad_webd` is healthy)
- **Updated Init & Supervision Scripts**:
  - `services/system_init.sh`
  - `services/user_services.sh`
  - `services/wifi_failover.sh`
  - `deploy/bootstrap.sh`, `deploy/push.sh`, `deploy/update-device.sh`
  - `docs/architecture/software_updates.md` & `deploy/README.md`

---

## 3. Phased Implementation Plan & Checkpoints

### Phase 1: Specification & Simplified Package Format
- [x] Define final `manifest.json` v2 schema (`format_version: 2`, `type: "full" | "ui"`, `version`, `recovery` entries, `files` entries) and document it in `docs/architecture/software_updates.md`.
- [x] Update host packager in `src/go/mixpad/internal/updatepkg/` and `deploy/package.json` + `src/Makefile` to build `full` and `ui` packages (recovery entries supported in schema/packager; `recovery/*` C binaries to be wired in Phases 2–4) and emit `mixpad-update.json` release metadata.
- [x] Add unit tests in `src/go/mixpad/internal/updatepkg/` for v2 manifest generation, `full`/`ui` profile filtering, and recovery entry inclusion. (Ed25519 signing/verification also removed across Go code, web UI, Makefile, and deploy scripts.)

### Phase 2: C Recovery LCD Renderer (`mixpad_recovery_lcd`)
- [x] Implement `src/recovery/mixpad_recovery_lcd.c` using `/dev/dri/card0` dumb buffers (170×320, 32-bpp BGRA, pitch-aware like `mixpad_drm_view.c`), linking only `libdrm.so.2` and `libc.so.6`.
- [x] Implement clean UI states:
  - **Updating**: title, step label, `0–100%` progress bar, animated rotating spinner (~12 fps).
  - **Verifying / Restarting**: indeterminate spinner + status message.
  - **Recovery / Failed**: red accent banner, short failure reason, device IP / URL (`http://<ip>` and `:8080` note if AP mode), 30s-hold reboot hint.
- [x] Support line-based control over stdin and/or `/tmp/mixpad_recovery_lcd.sock` (`STATE`, `PROGRESS <0-100> <msg>`, `ERROR <msg>`, `IP <addr>`, `QUIT`).
- [x] Add build target in `src/Makefile` and verify binary size (67 KB stripped ARM64) + headless PPM & socket IPC tests; [x] tested live DRM rendering on MixPad D1 hardware (2026-12-08: the progress bar and spinner showed correctly during a full package install).

### Phase 3: C Two-Pass Streaming Updater (`mixpad_updater`)
- [x] Add compact standalone C SHA-256 helper (`src/recovery/sha256.{c,h}`) in `src/recovery/` and verify against standard SHA-256 test vectors (no Ed25519 signing).
- [x] Implement streaming `.tar.gz` parser (`src/recovery/pkg_stream.{c,h}`) in C using `libz.so.1` (gzip) + ustar reader:
  - Pass 1: validate canonical `manifest.json`, path safety (`/oem/`, `/userdata/`, or `/orb_data/recovery/`), and every `recovery/NNNN` & `payload/NNNN` SHA-256 without staging payloads to `/tmp`.
  - Pass 2: stream-extract one payload at a time directly to target path (re-verifying SHA-256 while writing, `chmod`, `fsync`, atomic rename).
- [x] Implement recovery two-slot self-update: stage `recovery/*` into `/orb_data/recovery.next/`, validate, hand off execution (`--recovery-handoff` `execv`), and promote `recovery` $\rightarrow$ `recovery.prev` / `recovery.next` $\rightarrow$ `recovery`.
- [x] Implement update lifecycle orchestration (`src/recovery/mixpad_updater.c`, `67 KB` stripped ARM64 linking `libz.so.1` + `libc.so.6`):
  - Write `/tmp/update_active.pid`.
  - Stop managed userland services (`mixpad_gui`, `mixpad_webd`, `mixpad_uid`, `mixpad_energyd`, `mixpad_buttond`, `mixpad_dimmer_coordinator`, `mixpad_configd`, `mixpad_thermald`) while keeping `dropbear`, `inetd`, `btn_listener.sh`, `wifi_failover.sh`, `thermal_supervisor.sh`, and only briefly stopping `mixpad_dimmerd` right before replacing `/oem/mixpad_dimmerd` (without resetting GPIO 104).
  - Launch `mixpad_recovery_lcd` + `mixpad_recovery_web`, then clear `/tmp/update_active.pid`.
  - Create `/orb_data/.update_in_progress` (fsync'd), remount `/oem` `rw`, run Pass 2, write `/userdata/update-manifest.json`, `sync`, remount `/oem` `ro`.
  - Release LCD/web ports, start normal services, and run **health gate** (`:8080/healthz` + `mixpad_gui` stability window).
  - On health pass: remove `/orb_data/.update_in_progress` and exit cleanly.
  - On any failure: persist error to `/orb_data/last_update_error.log`, re-takeover LCD + `recovery_web` in failed/recovery state for user re-upload. (Live device orchestration tested in Phase 6; host `--root` apply, two-slot handoff, and corrupt/traversal rejection tests passed.)

### Phase 4: C Recovery Web UI (`mixpad_recovery_web`)
- [x] Implement lightweight C HTTP server (`src/recovery/mixpad_recovery_web.c`) binding `:8080` and conditionally `:80` (yielding `:80` if `mixpad_portal` is running in AP failover mode or on `SIGUSR1`).
- [x] Endpoints & UI:
  - `GET /`: embedded minimal single-page HTML/CSS/JS UI showing live update progress/logs (during active update) or error details + package upload & URL fetch forms (in Recovery Mode).
  - `GET /api/update/status`: current phase, percentage, active file/step, last error, recovery version, and `:80` bind state.
  - `POST /api/update/upload`: streaming multipart & raw parser writing 64 KB chunks directly to `/tmp/update.tar.gz` (with `statvfs` free-space guard for multi-tens-of-MB packages), validating Pass 1, and triggering `mixpad_updater`.
  - `POST /api/update/fetch` (and `/api/update/url` alias): validates `http://`/`https://` URL and spawns immutable `/rom/usr/bin/curl` to stream either a `mixpad-update.json` descriptor + package or a direct `.tar.gz` URL to `/tmp/update.tar.gz`, then runs Pass 1 and triggers `mixpad_updater`.
  - `POST /api/system/reboot`: reboots device from Recovery Mode.
- [x] Add build target in `src/Makefile` and verify streaming upload, URL fetch, `SIGUSR1` `:80` yield, and updater integration on host (67 KB stripped ARM64 ELF; device-level verification moves to Phase 6).

### Phase 5: Integration with `mixpad_webd`, Init Scripts & `wifi_failover.sh`
- [x] Update `src/go/mixpad/internal/webd/update.go` & `server.go`:
  - Stream uploads via `r.MultipartReader()` with `statvfs` guard directly to `/tmp/update.tar.gz`.
  - On `/api/update/install`, validate package or hand off to `/orb_data/recovery/mixpad_updater` detached (`Setsid: true`) and immediately return `202 Accepted`.
  - Register `/api/health` alongside `/healthz` (and `/api/health` 503 alias in `mixpad_recovery_web.c`) for updater & watchdog health probes.
- [x] Update `src/go/mixpad/internal/webd/static/index.html`:
  - On `202 Accepted`, transition into inline progress monitor polling `/api/update/status` (surviving the 1–2s handoff to `mixpad_recovery_web` on the same port) and auto-reload once `/api/health` is healthy again.
- [x] Update `services/wifi_failover.sh`:
  - In `start_station_mode()`, skip launching `mixpad_webd` or UI services when `pidof mixpad_recovery_web` is active **or** `/tmp/update_active.pid` holds a live PID (`kill -0`); in `start_recovery_ap_mode()`, send `SIGUSR1` to `mixpad_recovery_web` to yield `:80` to `mixpad_portal` while keeping `:8080` open.
- [x] Update `services/system_init.sh` & `services/user_services.sh`:
  - Check `/orb_data/.update_in_progress` at boot (when `mixpad_updater` is not running): skip normal UI/web launch and start `/orb_data/recovery/` in Recovery Mode immediately.
  - Add bounded startup health check & crash-loop supervisor (`3` failures $\rightarrow$ tear down UI/web and launch `/orb_data/recovery/` in Recovery Mode) while yielding during active updates and `mixpad_portal` AP failover.
- [x] Update `deploy/package.json`, `src/Makefile`, `deploy/bootstrap.sh`, `deploy/push.sh`, and `deploy/update-device.sh` to include the C recovery suite & init scripts in `full` packages, clean stock Orvibo content on `/orb_data`, provision `/orb_data/recovery/`, and invoke `/orb_data/recovery/mixpad_updater`.

### Phase 6: End-to-End Hardware Verification & Docs
- [x] Test normal `full` update via Web UI (Web UI live progress, auto-handoff, zero `EBUSY` failures; `/oem` mounts `ro` on cold boot and cleanly handles busy `mixpad_dimmerd` without aborting).
- [x] Test `ui` update via Web UI (`libapp.so` + `mixpad_webd`; verified background daemons stay up and 17-entry manifest merges cleanly).
- [x] Test **fault injection** (automated hardware tests on `192.168.1.231`):
  - [x] Corrupt/invalid package upload $\rightarrow$ rejected (`400 Bad Request`) before stopping services.
  - [x] Simulated broken `mixpad_webd` binary $\rightarrow$ health gate triggers automatic fallback to `/orb_data/recovery/` (`UPDATE FAILED` LCD + `:8080` Web upload recovery).
  - [x] Power-cut during update (`/orb_data/.update_in_progress` left on disk) $\rightarrow$ cold boot lands directly in Recovery Mode (`mixpad_recovery_lcd` + `mixpad_recovery_web` + failsafes active).
  - [x] Trigger Wi-Fi AP failover via `/tmp/wifi_force_ap` while in Recovery Mode $\rightarrow$ `mixpad_portal` works on `:80` and `mixpad_recovery_web` remains accessible on `:8080`.
  - [x] Hold physical button 30s during update $\rightarrow$ clean forced reboot works without interference (lands cleanly in cold-boot Recovery Mode).
- [x] Update `docs/architecture/software_updates.md` and `deploy/README.md` to match the implemented system.

---

## 4. Resolved Decisions
- **Integrity vs. Signatures**: SHA-256 integrity validation only; drop Ed25519 signature verification (`manifest.sig` / `update-ed25519.pub`) so any community member can build update packages freely.
- **Recovery Web UI Upload & URL Fetch**: Support both streaming multipart upload (64 KB chunks to `/tmp/update.tar.gz` with `statvfs` space check) and URL fetch via immutable `/usr/bin/curl` on `/rom`.
- **`/orb_data` Cleanup**: Clean stock Orvibo content on `/orb_data` (preserving `lost+found`) during `deploy/bootstrap.sh` (~38.5 MiB available on `/orb_data`).

