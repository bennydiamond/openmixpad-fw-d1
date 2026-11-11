# MixPad software updates

The update format is a gzip-compressed tar archive with a JSON manifest,
SHA-256 hashes, and payload files. Ed25519 signatures are optional: packages
without signatures are accepted when their payloads match the manifest hashes.
If a package or release descriptor includes a signature, it is verified against
the configured trusted public key. The target updater is a statically linked Go
binary; it does not depend on Python, rsync, or target-side tar.

Hashes detect file corruption and mismatches with the package manifest; without
a signature, they do not prove who created the package or prevent a malicious
party from replacing both the manifest and files. Use HTTPS and trusted package
sources where that distinction matters.

The updater stages and verifies every file before changing the device. It only
installs paths under `/oem` or `/userdata`, rejects links and unexpected archive
entries, backs up replaced files, and rolls back if installation or the service
restart fails. Config and data are preserved unless explicitly listed in the
package spec. Service restarts are limited to the existing `system` and `user`
supervisor scripts.

## One-time setup

Signing is optional. To create signed packages, generate a keypair on a trusted
development machine and keep the private key out of the repository:

```sh
make -C src update-tool
build/mixpad-update keygen \
  --private /secure/path/mixpad-update-private.pem \
  --public update-ed25519.pub
```

Build the ARM64 updater and provision it to a device over SSH as root. If you
plan to use signed packages, also provision the matching public key:

```sh
make -C src go
./deploy/bootstrap.sh root@DEVICE
```

For signed-package support, run bootstrap with `UPDATE_PUBLIC_KEY` set to the
trusted public key path.

Treat the public key on the device as a trust root. Replacing it requires a
trusted out-of-band operation. Unsigned packages need no signing key or device
public key.

## Create and push a package

From the repository root, build an unsigned package by default. To sign it,
provide a private key with `UPDATE_SIGNING_KEY`. The package spec is
[`package.json`](./package.json); it lists the build outputs, device
destinations, permissions, and restart scope. Each entry has a component name;
select a subset or add optional components with `UPDATE_COMPONENTS`
(comma-separated). By default, the package includes the updater, web/config/
hardware daemons, and `user_services`; less commonly updated programs are
available by selecting their component names. Bump the relevant component's
SemVer `version` in the spec when its shipped behavior changes. Builds append
the current Git hash and `.dirty` when the worktree has uncommitted changes;
the release-level `UPDATE_VERSION` remains separate.

```sh
make -C src update-package \
  UPDATE_SIGNING_KEY=/secure/path/mixpad-update-private.pem \
  UPDATE_VERSION=2026.11.10
./deploy/push.sh root@DEVICE build/update/mixpad-update.tar.gz
```

Unsigned packages retain manifest and per-file SHA-256 validation:

```sh
make -C src update-package UPDATE_SIGNING_KEY= UPDATE_VERSION=2026.11.10
```

For a repeatable build, bootstrap, deploy, and verification in one command:

```sh
SSH_IDENTITY_FILE=/path/to/device-ssh-key \
  ./deploy/update-device.sh root@DEVICE mixpad_webd,mixpad_uid
```

By default the script builds and deploys an unsigned package and does not
generate or provision signing keys. To sign packages, set `UPDATE_SIGNING_KEY`
to a private-key path and `UPDATE_PUBLIC_KEY` to its matching public key. Signed
packages require that their matching public key already be trusted by the
device; bootstrap refuses to replace a different trusted key.
If `/oem` is mounted read-only, bootstrap and the updater temporarily remount it
read-write for installation and restore it to read-only afterward.
Web UI and CLI update activity is logged to syslog with the `mixpad_update`
tag. On the device, these entries are included in `/var/log/messages` and the
web console's Logs page, subject to the configured syslog retention.

Supported components are `mixpad_update`, `mixpad_configd`, `mixpad_dimmerd`,
`mixpad_buttond`, `mixpad_dimmer_coordinator`, `mixpad_energyd`, `mixpad_webd`,
`mixpad_dimmer`, `mixpad_thermald`, `mixpad_uid`, `mixpad_ble_improv`,
`mixpad_btn_daemon`, `mixpad_portal`, `user_services`, and `mixpad_flutter_gui`.
`mixpad_buttond` is the Go daemon; `mixpad_btn_daemon` is the separate native
daemon.

For a smaller update, select only the components that changed:

```sh
make -C src update-package \
  UPDATE_SIGNING_KEY=/secure/path/mixpad-update-private.pem \
  UPDATE_VERSION=2026.11.10 \
  UPDATE_COMPONENTS=mixpad_webd,mixpad_uid
```

The package can select `mixpad_ble_improv`, `mixpad_btn_daemon`, and
`mixpad_portal` as well; those native daemons are built when selected. The
`mixpad_thermald`, `mixpad_uid`, and `mixpad_dimmer` Go commands are built with
the other Go targets. If building a native daemon from source, set `ROOTFS` to
the device root filesystem tree used for its ARM64 link. To package the Flutter
UI's AOT snapshot, first build it
using the Flutter instructions in
[`src/ui/mixpad_flutter_gui/README.md`](../src/ui/mixpad_flutter_gui/README.md),
then select it and point `FLUTTER_APP_SO` at the generated `app.so`:

```sh
make -C src update-package \
  UPDATE_SIGNING_KEY=/secure/path/mixpad-update-private.pem \
  UPDATE_VERSION=2026.11.10 \
  UPDATE_COMPONENTS=mixpad_flutter_gui \
  FLUTTER_APP_SO=/absolute/path/to/app.so
```

The updater replaces the UI snapshot at
`/userdata/flutter_gui/bundle/lib/libapp.so`; the existing device runner and
Flutter engine are not included. The component inventory reports checksums for
all of these paths.

Package creation also writes `build/update/mixpad-update.json`, a release
descriptor that points to the adjacent archive. The descriptor is signed when
the package is signed and unsigned otherwise. Publish both files to the HTTP
server. In the web console's **Software Update** page, enter the descriptor URL
to check for a release; the page fetches only this small descriptor until the
user presses **Download & Install**.

The push uses SSH and the device's existing `cat`, then invokes the updater;
it needs no target-side SCP or archive utility. To combine the build/package/
push steps, use:

```sh
make -C src deploy \
  DEVICE=root@DEVICE \
  UPDATE_SIGNING_KEY=/secure/path/mixpad-update-private.pem \
  UPDATE_VERSION=2026.11.10
```

The package includes `/oem/mixpad_update` itself, so the updater can update its
own executable along with the daemons. It installs the new file atomically;
the currently running updater finishes using its already-loaded executable,
and subsequent invocations use the new version. The one-time bootstrap is only
needed to install the updater and trusted public key initially. The SSH deploy
script runs a temporary copy from `/tmp`, so an updater self-update does not
keep `/oem` busy while restoring its read-only mount.

## Device-initiated download after user approval

The web console supports uploading a package file as well. Uploading verifies
and stages it; installation still requires a separate confirmation. The page
lists component-reported versions (or the package-recorded version for
non-executable artifacts), package versions, current SHA-256 values, and
compares hashes with the last installed package manifest. Partial updates
preserve recorded checksums and versions for components not included in that
update. A first successful managed update establishes the checksum baseline
for the files it includes on an existing device.
The install confirmation warns that `mixpad_webd` and other managed services
stop during installation, so the web page and device screen are temporarily
unavailable until services restart.

The download command is deliberately explicit: the web console calls it only
after the user accepts the update. The updater does not poll, auto-download, or
install in the background. It supports HTTP and HTTPS; HTTPS certificates are
validated against the device's system trust store. Package payload checksums
are always validated; included signatures are verified when present:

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

Run the commands as root. HTTPS certificates are validated by the device.
Signed packages additionally require the matching `/oem/update-ed25519.pub`.
Run the temporary copy when the package updates `mixpad_update` itself.

Component selection only controls which package files are included; every
selected file's SHA-256 is checked against the manifest before installation.
When present, the package signature is also verified.
Additional applications or supporting files can be added to the package spec
with a source, component name, absolute destination under `/oem` or `/userdata`,
and numeric Unix mode. Do not list mutable configuration or user data unless
replacing it is intentional.

To fit large updates on the limited `/oem` partition, the updater stops managed
processes and removes each old destination before copying in its replacement.
It temporarily keeps copies of `mixpad_update`, `mixpad_webd`,
`mixpad_configd`, and the installed update manifest under `/orb_data`; these
are restored if installation or service restart fails. The package spec sets a
37 MiB rollback budget based on the device's measured `/orb_data` free space,
leaving about 1.5 MiB of partition slack. Package generation checks the sizes
of critical package payloads, and the device updater checks the actual backup
sizes and free space before stopping services. The budget is kept out of the
package manifest for compatibility with older deployed updaters. Other
components are not rolled back. Successful updates remove the temporary
backups. A power loss can leave a partial update; automatic recovery after
reboot is not implemented.
