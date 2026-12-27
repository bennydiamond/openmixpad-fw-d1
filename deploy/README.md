# MixPad Software Updates

> **Day to day, use [`scripts/deploy.sh`](../scripts/deploy.sh)**: it runs the scripts below from
> the build container with the right paths (`scripts/deploy.sh` for a dev deploy,
> `scripts/deploy.sh full|ui` for a package, `scripts/deploy.sh bootstrap` to provision). This page
> documents what they do.

> **Fast dev iteration vs. release updates:** For rapid compile-and-test cycles during
> development, use [`dev-push.sh`](./dev-push.sh) to `scp` single freshly compiled
> binaries directly onto `/oem` and restart only the affected daemon. Use the
> `.tar.gz` update package flow below (`push.sh` / Web UI) for official releases
> and atomic end-user distribution.

## Fast Dev Iteration (`dev-push.sh`)

```sh
# Rebuild and push a single daemon (or use ui / go / all shortcuts)
SSH_IDENTITY_FILE=mixpad_d1_ecdsa \
  ./deploy/dev-push.sh --build root@DEVICE mixpad_webd

# Push pre-built binaries without rebuilding
SSH_IDENTITY_FILE=mixpad_d1_ecdsa \
  ./deploy/dev-push.sh root@DEVICE mixpad_dimmerd mixpad_buttond

# Push UI changes + Flutter libapp.so
SSH_IDENTITY_FILE=mixpad_d1_ecdsa FLUTTER_APP_SO=/path/to/libapp.so \
  ./deploy/dev-push.sh --build root@DEVICE ui
```

`dev-push.sh` intentionally leaves `/userdata/update-manifest.json` untouched (so
`Installed Components` in the Web UI reports dev-pushed files as `modified`
until an official release package is installed).

Two things to know when deploying by hand:

- **Restarting `mixpad_configd` and `mixpad_dimmerd` together is safe, but deploy `configd` first when you can.**
  `mixpad_dimmerd` reads its saved settings from `configd` over D-Bus when it starts. It waits up to 5 s for `configd`
  to appear on the bus; if it still does not answer it comes up as a switch that is off and a lit lamp goes straight to
  off (`dbus_daemons_and_ipc.md`, startup): safe, but the lamp stays off. Checked on hardware: once `configd` answers
  again it saves that state, so the saved `state` becomes `off` (every other saved setting is kept). Switch the lamp
  on again afterwards. The D-Bus service starts only after dimmerd has read its settings; before, it published
  placeholder defaults that `configd` saved over the user's settings.
  (Before this wait existed, `scripts/deploy.sh mixpad_configd mixpad_dimmerd` could send a lit lamp to 100%.) To avoid even that,
  deploy `configd`, check it is up (`dbus-send --system --print-reply --dest=org.mixpad.Config /org/mixpad/Config
  org.freedesktop.DBus.Peer.Ping` on the device), then deploy `dimmerd`. At boot `configd` starts first.
- **`/etc/init.d/S01logging` is not part of an update package or of `scripts/deploy.sh`.** It lives in the overlay
  and is installed once, by provisioning (the initial deploy script, `provisioning_and_hardening.md` section 7.1, which also
  says how it differs from stock and what breaks without it); until then a change to `services/S01logging` has to
  be copied to the device by hand through the overlay (`skills/mixpad-os/SKILL.md`, rule 5).

---

MixPad D1 uses v2 gzip-compressed tar update packages validated with per-file
SHA-256 digests and exact byte sizes (and whole-archive SHA-256 in
`mixpad-update.json`). There is no Ed25519 signing or device key requirement so
any community contributor can build and install custom packages.

Updates are executed by the permanent C recovery suite provisioned in
`/orb_data/recovery/` (`mixpad_updater`, `mixpad_recovery_web`,
`mixpad_recovery_lcd`) so the screen shows live progress (`UPDATING` spinner and
progress bar), the web UI remains responsive on `:80`/`:8080`, hardware
failsafes (`btn_listener.sh` 30s reboot, `wifi_failover.sh`,
`thermal_supervisor.sh`, `dropbear` SSH) stay active throughout, and failed or
power-interrupted updates drop safely into Recovery Mode.

## One-Time Setup / Provisioning

Cross-compile the ARM64 Go binaries and C recovery suite (in the build container, see
[`docker/README.md`](../docker/README.md)), then run
`deploy/bootstrap.sh` as `root` over SSH (this cleans any leftover stock Orvibo
files under `/orb_data` while preserving `lost+found`, and installs
`mixpad_updater`, `mixpad_recovery_web`, and `mixpad_recovery_lcd` into
`/orb_data/recovery/`):

```sh
scripts/build.sh go recovery
SSH_IDENTITY_FILE=mixpad_d1_ecdsa ./deploy/bootstrap.sh root@DEVICE
```

## Create and Push a Package

Packages support two profiles (`UPDATE_PROFILE`):

- `full` (default): everything in the spec: the Go and native daemons (including `mixpad_btn_daemon`), `system_init.sh`,
  `user_services.sh`, `wifi_failover.sh`, the C recovery suite (`/orb_data/recovery/*`), and the whole Flutter stack
  (`libapp.so`, the runner, the engine and the display backend) and the data it reads (the ICU data and the assets, including the
  icon font).
- `ui`: `mixpad_webd` and the whole Flutter stack.

Not in any package, because provisioning installs them by hand: `proc_limits.sh`, `btn_listener.sh`, `power-key.sh` and
the `/etc/init.d` overlay scripts other than `S50dropbear` (`provisioning_and_hardening.md`). The D-Bus policy
(`dbus_policy`) and `S50dropbear` (`remote_access`) ride in the `full` package as `/oem/dbus/org.mixpad.conf` and
`/oem/init.d/S50dropbear`; `system_init.sh` copies them to `/etc` at boot (`docs/architecture/software_updates.md`).

The package spec is [`package.json`](./package.json). To build a package in the build
container and push it to the device:

```sh
scripts/build.sh full --version 2026.11.10
scripts/deploy.sh full        # or, by hand: SSH_IDENTITY_FILE=mixpad_d1_ecdsa ./deploy/push.sh root@DEVICE build/update/full/mixpad-update.tar.gz
```

Or run build + bootstrap + push + verify in one command:

```sh
SSH_IDENTITY_FILE=mixpad_d1_ecdsa \
  ./deploy/update-device.sh root@DEVICE
```

For a UI-only package:

```sh
scripts/build.sh ui
scripts/deploy.sh ui
```

`build.sh` stages the Flutter stack itself. `FLUTTER_APP_SO` is only for using a `libapp.so` built somewhere else.

`deploy/push.sh` runs `/orb_data/recovery/mixpad_updater apply --package ...`
in place. A `full` package ends with a reboot of the device (`apply --no-reboot` skips it); `scripts/deploy.sh full`
waits for the device to come back before it verifies the install. If the package carries a newer updater, it hands off to it itself.

## Web Console & Recovery UI Flow

1. In `mixpad_webd`'s **Software Update** tab, upload a `.tar.gz` package
   (streamed directly in 64 KB chunks to `/tmp/update.tar.gz` with a `statvfs`
   free-space check and Pass-1 validation) or check a `mixpad-update.json` URL.
   Only **Upload & Verify** / **Check for Update** are shown at first; once a
   package is staged (or a newer release found), **Install** appears together
   with **Delete & Cancel Update** (`DELETE /api/update/upload`, or
   `DELETE /api/update/check` for a URL).
2. Confirm installation: `POST /api/update/install` launches
   `/orb_data/recovery/mixpad_updater` detached (`setsid`) and immediately
   returns `202 Accepted`.
3. The web page transitions into a live progress view polling
   `/api/update/status` across the handoff from `mixpad_webd` to
   `mixpad_recovery_web`, while `mixpad_recovery_lcd` renders progress on screen.
4. Once `mixpad_updater` restarts services and verifies `/healthz` + `mixpad_gui`,
   it removes `/orb_data/.update_in_progress` and the web page reloads.
5. If an update is interrupted (cold boot sees `/orb_data/.update_in_progress`),
   fails startup health checks, or `mixpad_gui`/`mixpad_webd` crash-loops 3
   times, the device launches `/orb_data/recovery/` in **Recovery Mode**,
   allowing `.tar.gz` re-upload, HTTP/HTTPS URL fetch (descriptor or direct
   archive via `/rom/usr/bin/curl`), or reboot from `:80` / `:8080` (`:8080`
   stays reachable even if 7-click Wi-Fi AP failover gives `:80` to
   `mixpad_portal`).

## Manual CLI Usage on Device

```sh
# Verify an archive without touching services or filesystems
/orb_data/recovery/mixpad_updater verify-package --package /tmp/update.tar.gz

# Apply a local package
/orb_data/recovery/mixpad_updater apply --package /tmp/update.tar.gz

# After an update: check the files on the device against the installed state,
# and read a component's recorded version
/orb_data/recovery/mixpad_updater verify-installed [--components a,b]
/orb_data/recovery/mixpad_updater version --component mixpad_webd

# Look for (and with --clean, remove) leftovers of an interrupted update
/orb_data/recovery/mixpad_updater check-leftovers [--clean]

# Download from HTTP/HTTPS and apply
/orb_data/recovery/mixpad_updater install --url https://UPDATE_HOST/mixpad-update.tar.gz --sha256 <HEX>
```
