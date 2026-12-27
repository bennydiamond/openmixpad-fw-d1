# MixPad Software Update Architecture

This document describes the MixPad D1 software update format, C recovery suite,
resilience mechanisms, and developer/operator workflows. For build, bootstrap,
and push commands, see [`deploy/README.md`](../../deploy/README.md).

## Components

- **Permanent C Recovery Suite (`/orb_data/recovery/`)**:
  - `src/recovery/mixpad_updater.c` (`/orb_data/recovery/mixpad_updater`, ~67 KB):
    Two-pass streaming gzip/tar updater + JSON v2 manifest parser (`pkg_stream.c`,
    `sha256.c`). Supports `verify-package`, `apply`, `install --url`,
    `verify-installed` and `version` (check the files on the device against
    `/userdata/update-manifest.json`, replacing the retired Go `/oem/mixpad_update`),
    and `check-leftovers` (see Interrupted Updates), two-slot self-update (`/orb_data/recovery.next` -> `--recovery-handoff` ->
    `/orb_data/recovery.prev`), `/oem` rw/ro remount handling, startup health
    gating, and automatic Recovery Mode fallback. `boot begin|healthy|status|reset|retry`,
    `crash list|delete` and `factory-reset --request|--run` (`boot_guard.c`) are the boot-loop
    guard, its crash reports and the factory reset, owned by
    [`boot_loop_recovery_and_factory_reset.md`](boot_loop_recovery_and_factory_reset.md); a
    successful update ends a streak of failed boots. `backup --list|--create` and
    `restore --inspect|--request|--run` (`backup.c`) are the settings backup and restore, owned by
    [`settings_backup_and_restore.md`](settings_backup_and_restore.md).
  - `src/recovery/mixpad_recovery_web.c` (`/orb_data/recovery/mixpad_recovery_web`, ~67 KB):
    Minimal C HTTP server listening on `:8080` and conditionally `:80` (yielding
    `:80` immediately on `SIGUSR1` or when `mixpad_portal` runs in Wi-Fi AP
    failover mode). Serves an embedded single-page progress/recovery UI,
    `GET /api/update/status`, `GET /healthz` & `GET /api/health` (`503`),
    streaming `POST /api/update/upload` (64 KB chunks with `statvfs` space
    guard), `POST /api/update/fetch` (via `/rom/usr/bin/curl` for release
    descriptors or direct `.tar.gz`), and `POST /api/system/reboot`. The boot guard's endpoints
    (`/api/crash-reports`, `/api/diagnostics`, `POST /api/boot/retry`, `POST /api/system/factory-reset`)
    run `mixpad_updater` and are owned by
    [`boot_loop_recovery_and_factory_reset.md`](boot_loop_recovery_and_factory_reset.md) (section 8.2);
    the settings backup and restore (`/api/backup*`, `/api/restore*`) by
    [`settings_backup_and_restore.md`](settings_backup_and_restore.md) (section 5.3).
  - `src/recovery/mixpad_recovery_lcd.c` (`/orb_data/recovery/mixpad_recovery_lcd`, ~67 KB):
    Lightweight C DRM/dumb-buffer UI (`170x320` BGRA on `/dev/dri/card0`) with
    pixel font + 24-step spinner + progress bar controlled via `/tmp/mixpad_recovery_lcd.sock`
    for `UPDATING`, `VERIFYING`, `RESTARTING`, `RECOVERY`, `FAILED` and `ERASING` (the factory reset)
    states. `--boot-gate` is the button held during boot (`boot_gate.c`), owned by
    [`boot_loop_recovery_and_factory_reset.md`](boot_loop_recovery_and_factory_reset.md).
- **Package Tool & Normal Web Console (Go)**:
  - `src/go/mixpad/cmd/mixpad_update`: host/CLI package builder
    (`--profile full|ui`) and local verifier. It is no longer installed on the
    device; `mixpad_updater` does the on-device work.
  - `src/go/mixpad/internal/updatepkg`: v2 package spec/archive builder,
    SHA-256 + byte-size verification, two-pass streaming installer, and
    `/userdata/update-manifest.json` state tracking.
  - `src/go/mixpad/internal/webd` (`update.go`, `server.go`, `static/index.html`):
    streams multipart uploads via `r.MultipartReader()` directly to
    `/tmp/update.tar.gz`, hands off confirmed updates detached (`setsid`) to
    `/orb_data/recovery/mixpad_updater`, immediately returns `202 Accepted`, and
    polls `/api/update/status` cleanly across the HTTP server handoff until
    `/api/health` (`200 OK`) recovers. The Software Update tab uses a two-step
    flow for both sources: **Upload & Verify** (or **Check for Update**) first,
    then **Install** or **Delete & Cancel Update** (**Cancel Update** for a URL)
    only once a package is staged or a newer release is found. The pending state
    lives on the device: `GET /api/update/status` reports
    `pending_upload_available`/`pending_upload_version` and
    `pending_check_available`/`pending_check_version`, so a page reload restores
    it, and `DELETE /api/update/upload` and `DELETE /api/update/check` discard it
    (409 while an update is running). The same status carries `update_check`, and `found_version`/`found_url` for the
    release the device found itself (see *Releases and Update Channels*).
- **Boot, Watchdog & Failover Integration**:
  - `services/system_init.sh`: keeps Priority 0–2 failsafes (`dropbear` SSH,
    `mixpad_configd`, `mixpad_dimmerd`, `btn_listener.sh` 30s reset,
    `wifi_failover.sh`, `thermal_supervisor.sh`) active during updates and
    recovery, and checks `/orb_data/.update_in_progress` on cold boot to enter
    Recovery Mode immediately if a previous update was interrupted.
  - `services/user_services.sh`: exposes `start|stop|restart|recovery` and runs
    a bounded crash-loop supervisor (`3` rapid failures of `mixpad_gui` or
    `mixpad_webd` `/api/health` switch the device to Recovery Mode, yielding
    automatically during active updates and `mixpad_portal` AP failover).
  - `services/wifi_failover.sh`: skips starting `mixpad_webd` in station mode
    while `mixpad_recovery_web` or a live `/tmp/update_active.pid` is present,
    and sends `SIGUSR1` to `mixpad_recovery_web` when entering SoftAP failover so
    `mixpad_portal` takes `:80` while recovery stays reachable on `:8080`.

No payload backups or `.tar.gz` archives are retained on `/orb_data`. Keeping one package there for Recovery Mode
is considered, with its space budget, in
[`boot_loop_recovery_and_factory_reset.md`](boot_loop_recovery_and_factory_reset.md) (section 10).

Entering Recovery Mode after repeated failed boots, the crash reports kept in `/orb_data/crash/`, and the
factory reset that the recovery page will offer, are designed (not yet built) in
[`boot_loop_recovery_and_factory_reset.md`](boot_loop_recovery_and_factory_reset.md). To limit flash
wear, the boot guard writes only after a boot that ended in a panic or a watchdog reset, so a loop of
clean reboots (requested ones) is not detected: an accepted limitation, explained there in section 3.4.

## Releases and Update Channels

Releases are published on [GitHub](https://github.com/bennydiamond/openmixpad-fw-d1/releases); how to publish one is in
[`docker/README.md`](../../docker/README.md) (*Releases*). Nothing is installed until you ask.

### Devices blocked from the internet

**A MixPad that cannot reach the internet can still be updated through Home Assistant**: the integration downloads the
package itself, checks its SHA-256, uploads it to the device over your network and installs it (integration 0.5.0 or
later). Uploading a package in the web console works too.

### Settings

Both are in the web console, **Software Update**, per device, and are part of the settings backup.

| Setting | Default | What it does |
|---|---|---|
| **Periodically check for updates from this device** (`system.update_check`) | Off | The device itself looks for a newer release: 30 seconds after it starts, every 3 hours, and when one of these two settings changes. |
| **Enable beta update channel** (`system.update_beta`) | Off | The device and Home Assistant also offer pre-releases (`2026.12.3-beta.1`, `2026.12.3-rc.1`). |

The official channel offers the latest stable release, the beta channel the highest published version. One release is
ordered beta, release candidate, stable, so a device that follows betas is offered the stable release when it comes out.
**Turning the beta channel off does not revert the firmware.** A device running a beta stays on it, and is offered the
next stable release newer than that. To go back earlier, install the official release by upload or URL.

A package built outside the release workflow is versioned with its build time (`2026.12.27-020603`, UTC): a release
counts as newer when it was published after that time.

**Check Now**, beside the first setting, looks once on the chosen channel, also with the setting off (`POST /api/update/latest`). With
the setting off, what it finds shows in the web console only, not on the touch screen, and until the web service restarts.

### Where a new release shows

- **Home Assistant**: the firmware update entity of each device follows that device's channel, whether or not the device
  checks by itself. It checks every 3 hours, at once when the channel changes, and on `homeassistant.update_entity`
  ([integration README](https://github.com/bennydiamond/openmixpad-ha#firmware-updates), *Firmware updates*).
- **The device**, with **Periodically check for updates from this device** on: a pill in the web console's header reads **Update: X** or
  **Beta update: X** and opens **Software Update**, which offers **Download & Install**. The touch screen's notification
  drawer lists **Update available** with the version, last and silent (no popup or sound). Dismissing it hides that
  version until the device restarts or the check is turned off; a newer one shows again. Turning the check off, or a
  channel change that leaves nothing newer, removes it. Nothing is installed from the screen; its message names
  Home Assistant only while it is connected.

### Installing from the web console

- **Upload an update package** is always available.
- **Check an update URL** takes the address of a release descriptor (`openmixpad-<version>-full.json`), then **Check for
  Update** and **Download & Install**. It is greyed out while the device checks GitHub by itself. It is not filtered by
  the channel: any version that differs from the installed one is offered, older ones included.

The only connection the device makes to the internet with its default settings is time synchronisation
(`pool.ntp.org`).

## Package Format & Integrity (v2)

Packages are gzip-compressed POSIX ustar archives with strictly ordered entries:

1. `manifest.json`: JSON containing (unknown keys are ignored so a newer package
   stays readable; a duplicated key is rejected, because parsers resolve it
   differently; `format_version` is the explicit gate for incompatible changes):
   - `format_version`: `2`
   - `type`: `"full"` or `"ui"`
   - `version`: release/package label
   - `recovery`: ordered list of permanent recovery binaries targeting
     `/orb_data/recovery/...` (`mixpad_updater`, `mixpad_recovery_web`,
     `mixpad_recovery_lcd`, marked `"role": "recovery"` in `deploy/package.json`)
   - `files`: ordered list of target payload entries (`path`, `mode`, `size`,
     `sha256`, `component`, `version`) with destinations under `/oem/...` or
     `/userdata/...`. A file that belongs in `/etc` rides under `/oem` and
     `system_init.sh` copies it at boot: the D-Bus policy goes to
     `/oem/dbus/org.mixpad.conf`, and `sync_dbus_policy` copies it to
     `/etc/dbus-1/system.d/org.mixpad.conf` through the merged path (with
     `/overlay` remounted read-write) and reloads the bus, only when it
     differs. The remote access script goes to `/oem/init.d/S50dropbear`,
     and `sync_remote_access` copies it to `/etc/init.d/S50dropbear` the
     same way, then restarts it, which ends open SSH sessions once. It runs
     before the boot guard, so also on a boot that ends in Recovery Mode.
     Installed updaters and `mixpad_webd` already in the field
     reject any other destination, so this keeps every package installable.
2. `recovery/0000`, `recovery/0001`, ... (when `recovery` is non-empty)
3. `payload/0000`, `payload/0001`, ...

Integrity is validated solely via SHA-256 + byte `size` (plus whole-archive
SHA-256 in the `mixpad-update.json` release descriptor); there is no Ed25519
signing or key provisioning so any community contributor can build packages.

## Two-Pass Streaming Installation & Self-Update

1. **Pass 1 (Dry Validation)**: Streams `manifest.json` from the gzip archive,
   checks schema rules, path safety, sizes, and SHA-256 digests for every
   `recovery/*` and `payload/*` entry before any normal service is stopped.
2. **Recovery Two-Slot Promotion**: If the package carries `recovery/*` entries,
   `mixpad_updater` streams them into `/orb_data/recovery.next`, spawns
   `/orb_data/recovery.next/mixpad_updater --recovery-handoff`, promotes the
   previous `/orb_data/recovery` to `/orb_data/recovery.prev`, and moves
   `recovery.next` into `/orb_data/recovery`.
3. **Managed Handoff**: `mixpad_updater` writes `/tmp/update_active.pid`, starts
   `mixpad_recovery_lcd` (`UPDATING`) and `mixpad_recovery_web --updating`,
   stops the target service scope (`system` for `"full"`, `user` for `"ui"`),
   and clears `/tmp/update_active.pid` once `mixpad_recovery_web` owns `:80`/`:8080`.
4. **Crash Marker & Pass 2 Install**: Creates `/orb_data/.update_in_progress`,
   remounts `/oem` read-write if needed, streams each `payload/*` entry directly
   into `<dest>.new` (freeing the existing destination if constrained), calls
   `fsync`, atomically renames into place, updates `/userdata/update-manifest.json`
   (preserving untouched paths on `"ui"` packages), and restores `/oem` to its
   prior mount state.
5. **Startup Health Gate**: Stops the recovery daemons, restarts normal services,
   probes `:8080/healthz` and `mixpad_gui` stability, and removes
   `/orb_data/.update_in_progress` + `/tmp/update.tar.gz` on success. If the
   health gate fails, `mixpad_updater` logs the cause to
   `/orb_data/last_update_error.log` and falls back to `/orb_data/recovery/` in
   Recovery Mode (`mixpad_recovery_lcd` + `mixpad_recovery_web`).

6. **Stale-File Cleanup (complete releases only)**: An unfiltered full build ships
   `/oem/release_stamp` (component `release_stamp`), which marks the package as the complete
   snapshot of a release. It is an ordinary payload entry on purpose: `manifest.json` gains no
   field, because already-installed `webd` rejects any manifest that does not re-encode
   byte-for-byte under its own schema. After the health gate passes and the marker is
   removed, the updater deletes files that `/userdata/update-manifest.json` tracks but the
   package no longer ships, and drops them from the state. This needs no list of removed
   components, so jumping from release A to D works. It is best-effort and idempotent: a
   failure leaves extra files, never missing ones. It only touches tracked plain files under
   `/oem` and `/userdata`, never the boot scripts or `/orb_data`, and is skipped unless
   `/orb_data/recovery/{mixpad_updater,mixpad_recovery_web,mixpad_recovery_lcd}` are
   executable. Pass 1 rejects a package carrying the stamp that lacks `system_init.sh`,
   `user_services.sh`, `wifi_failover.sh` or any of those three recovery tools. UI packages and
   `--components`-filtered builds omit the stamp and never delete anything.

7. **Reboot (`"full"` packages, managed updates)**: After the health gate and the stale-file
   cleanup, a full update restarts the device; a `"ui"` package does not. The updater writes the
   status phase `rebooting` and returns, and a detached helper waits three seconds and asks
   `mixpad_webd` for its graceful reboot (`POST /api/system/reboot`, which flushes config and energy
   state first), falling back to `sync; /sbin/reboot`. The pause lets the ssh or web session that asked
   for the update get its answer; `scripts/deploy.sh full` and the web console both wait for the device to
   go down and come back (about a minute), and the web console reloads when it is back. `apply
   --no-reboot` skips it, for testing.

   Why not just restart what changed: the updater leaves the failsafes running through an update (Wi-Fi
   failover, thermal watchdog, button listener, 30-second hold daemon). A package that replaces one of
   their files, by renaming a new file over it, leaves the running copy using the old file, now deleted,
   and the kernel refuses to remount `/oem` read-only while any deleted file is in use on it, whether a
   script holds it open or a program runs from it. The first fix restarted each of them as a group and then
   remounted; it needed a table of failsafes and their start commands, took four installs to get right,
   and still left every other leftover of the old release. A reboot does all of it: every process runs the
   new files, and the boot mounts `/oem` read-only. The cost is about a minute without the web console, Wi-Fi
   and screen UI. The dimmer keeps its state across a warm reboot (the PL7211 is adopted, not reset, see
   `dbus_daemons_and_ipc.md`). The reboot comes after the marker is removed, so a release that boots badly is
   caught by the existing crash-loop rule (three quick `mixpad_gui` or `mixpad_webd` failures enter Recovery
   Mode), not by the update itself.

   Two smaller fixes belong with it: the updater closes every descriptor before it starts a daemon and opens
   the package close-on-exec (a daemon it started used to inherit the package and keep a deleted copy of it,
   25 MB, in RAM), and it starts a `thermal_supervisor.sh` only if none is running (it used to start one on
   every full update, and three had accumulated). `"ui"` updates, which do not reboot, still remount `/oem`
   read-only at the end.

## Interrupted Updates

`mixpad_updater apply` refuses to start while another `mixpad_updater` is running. Otherwise,
before touching anything it looks for leftovers of an earlier attempt: the
`.update_in_progress` marker, a staged `/orb_data/recovery.next`, a dead updater's
`/tmp/update_active.pid`, and half-written `*.mixpad-new` / `update-manifest.json.new` files.
It logs each one, removes the safe ones, and re-applies the package. The marker is never cleared
except by a verified update. `mixpad_updater check-leftovers [--clean]` runs the same check
manually (exit 1 while anything, including the marker, remains).

## Component Versions

Every component in `deploy/package.json` carries an independent SemVer `version`
with build metadata `+g<12-char-hash>` (plus `.dirty` on dirty worktrees). Executables
expose `--version`, while `user_services.sh`, `system_init.sh`, `wifi_failover.sh`,
and Flutter `libapp.so` report their package-recorded versions.
