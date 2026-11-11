# MixPad software updates

The update format (v2) is a gzip-compressed tar archive with a JSON manifest,
per-file SHA-256 digests and sizes, and payload files. Packages use SHA-256
integrity verification only (no Ed25519 signing or device keys), so any
community contributor or developer can build and install packages without
managing signing keypairs. The target updater is a statically linked Go binary;
it does not depend on Python, rsync, or target-side tar.

SHA-256 checksums (both per-payload in `manifest.json` and whole-archive in the
`mixpad-update.json` release descriptor) detect file corruption and mismatches
with the package manifest. Use HTTPS and trusted package sources where
transport authentication matters.

The updater validates the entire archive in a first streaming pass before
modifying anything or stopping services. It only installs paths under `/oem` or
`/userdata` (plus `/orb_data/recovery.next` when recovery entries are present),
rejects links and unexpected archive entries, and replaces files one at a time in
a second streaming pass. Config and data are preserved unless explicitly listed
in the package spec. Service restarts target `system` for `"full"` packages and
`user` for `"ui"` packages.

## One-time setup

Build the ARM64 binaries and bootstrap a device over SSH as `root` (also cleans
any leftover stock Orvibo files under `/orb_data` and creates
`/orb_data/recovery`):

```sh
make -C src go
./deploy/bootstrap.sh root@DEVICE
```

## Create and push a package

Packages support two profiles (`UPDATE_PROFILE`):

- `full` (default): all core daemons, CLI helpers, `user_services.sh`, `mixpad_webd`, and optionally `mixpad_flutter_gui`.
- `ui`: UI-only components (`mixpad_webd`, and `mixpad_flutter_gui` when `FLUTTER_APP_SO` is provided).

The package spec is [`package.json`](./package.json); it lists build outputs,
device destinations, permissions, and supported profiles. Bump the relevant
component's SemVer `version` in the spec when its shipped behavior changes.
Builds append the current Git hash and `.dirty` when the worktree has
uncommitted changes; the release-level `UPDATE_VERSION` remains separate.

```sh
make -C src update-package UPDATE_VERSION=2026.11.10
./deploy/push.sh root@DEVICE build/update/mixpad-update.tar.gz
```

For a repeatable build, bootstrap, deploy, and verification in one command:

```sh
SSH_IDENTITY_FILE=/path/to/device-ssh-key \
  ./deploy/update-device.sh root@DEVICE
```

Or deploy a `ui` profile update (or specific components):

```sh
SSH_IDENTITY_FILE=/path/to/device-ssh-key \
  UPDATE_PROFILE=ui \
  ./deploy/update-device.sh root@DEVICE
```

If `/oem` is mounted read-only, bootstrap and the updater temporarily remount it
read-write for installation and restore it to read-only afterward. Web UI and
CLI update activity is logged to syslog with the `mixpad_update` tag (visible in
`/var/log/messages` and the web console's Logs page).

Supported components are `mixpad_update`, `mixpad_configd`, `mixpad_dimmerd`,
`mixpad_buttond`, `mixpad_dimmer_coordinator`, `mixpad_energyd`, `mixpad_webd`,
`mixpad_dimmer`, `mixpad_thermald`, `mixpad_uid`, `mixpad_ble_improv`,
`mixpad_btn_daemon`, `mixpad_portal`, `user_services`, and `mixpad_flutter_gui`.
`mixpad_buttond` is the Go daemon; `mixpad_btn_daemon` is the separate native
daemon.

To package the Flutter UI's AOT snapshot, first build it using the Flutter
instructions in
[`src/ui/mixpad_flutter_gui/README.md`](../src/ui/mixpad_flutter_gui/README.md),
then point `FLUTTER_APP_SO` at the generated `app.so`:

```sh
make -C src update-package \
  UPDATE_PROFILE=ui \
  UPDATE_VERSION=2026.11.10 \
  FLUTTER_APP_SO=/absolute/path/to/app.so
```

The updater replaces the UI snapshot at
`/userdata/flutter_gui/bundle/lib/libapp.so`; the existing device runner and
Flutter engine are not included. The component inventory reports checksums for
all of these paths.

Package creation also writes `build/update/mixpad-update.json`, a release
descriptor that points to the adjacent archive and records its whole-archive
SHA-256. Publish both files to the HTTP server. In the web console's **Software
Update** page, enter the descriptor URL to check for a release; the page fetches
only this small descriptor until the user presses **Download & Install**.

The push uses SSH and the device's existing `cat`, then invokes the updater;
it needs no target-side SCP or archive utility. To combine the build/package/
push steps, use:

```sh
make -C src deploy \
  DEVICE=root@DEVICE \
  UPDATE_VERSION=2026.11.10
```

The `full` package includes `/oem/mixpad_update` itself, so the updater can
update its own executable along with the daemons. The SSH deploy script runs a
temporary copy from `/tmp`, so an updater self-update does not keep `/oem` busy
while restoring its read-only mount.

## Device-initiated download after user approval

The web console supports uploading a package file as well. Uploading verifies
and stages it; installation still requires a separate confirmation. The page
lists component-reported versions (or the package-recorded version for
non-executable artifacts), package versions, current SHA-256 values, and
compares hashes with the last installed package manifest. `ui` updates preserve
recorded checksums and versions for untouched components. A first successful
managed update establishes the checksum baseline for the files it includes on an
existing device.

The download command is deliberately explicit: the web console calls it only
after the user accepts the update. The updater does not poll, auto-download, or
install in the background. It supports HTTP and HTTPS; HTTPS certificates are
validated against the device's system trust store. Package payload checksums
and byte sizes are always validated:

```sh
/oem/mixpad_update install \
  --url https://UPDATE_HOST/mixpad-update.tar.gz
```

Use an HTTP URL only when the server does not support HTTPS.

For a manual update from an SSH shell on the device, either let the updater
download the archive as above, or download it with `curl` and pass the local
archive to `apply`:

```sh
curl --fail --location --show-error \
  --output /tmp/mixpad-update.tar.gz \
  https://UPDATE_HOST/mixpad-update.tar.gz
cp /oem/mixpad_update /tmp/mixpad_update
/tmp/mixpad_update apply --package /tmp/mixpad-update.tar.gz
```

Run the commands as root. HTTPS certificates are validated by the device. Run
the temporary copy when the package updates `mixpad_update` itself.

To fit large updates on the constrained `/oem` partition, the updater stops the
target service scope, removes each old destination before streaming its
replacement beside it, atomically renames each file, and restarts services. No
payload backups are stored on `/orb_data` (see
[`docs/architecture/software_update_redesign_plan.md`](../docs/architecture/software_update_redesign_plan.md)
for the upcoming C recovery runtime phases).
