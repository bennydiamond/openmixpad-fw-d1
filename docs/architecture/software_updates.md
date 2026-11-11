# MixPad Software Update Architecture

This document describes the package format and update behavior for developers
working on the updater, web console, or package tooling. For deployment
commands, component selection, and device operations, see
[`deploy/README.md`](../../deploy/README.md).

## Components

- `src/go/mixpad/cmd/mixpad_update` provides package creation (`--profile full|ui`),
  local application, remote download, and installed-file verification commands.
- `src/go/mixpad/internal/updatepkg` implements the v2 package format, SHA-256 +
  size integrity checks, two-pass streaming installation, and
  `/userdata/update-manifest.json` installed state.
- `src/go/mixpad/internal/webd/update.go` implements release checks, package
  upload, user-approved install, and component inventory endpoints.
- `deploy/package.json` maps component names to built files, destinations,
  modes, and supported update profiles (`full`, `ui`). `src/Makefile` builds
  target artifacts and invokes the package tool. `deploy/update-device.sh`
  runs the SSH build/bootstrap/push/verify workflow.

The package/CLI tool is a static Go binary and does not require Python, rsync,
or tar on the device. Deployments use SSH; device-initiated package downloads
support HTTP and HTTPS. (See `docs/architecture/software_update_redesign_plan.md`
for the upcoming C recovery runtime phases under `/orb_data/recovery`.)

## Package format and integrity (v2)

Packages are gzip-compressed tar archives with entries ordered as:

1. `manifest.json`: canonical JSON containing:
   - `format_version`: `2`
   - `type`: `"full"` or `"ui"`
   - `version`: release/package label
   - `recovery`: ordered list of permanent recovery payload metadata entries
     (paths under `/orb_data/recovery.next/...`, populated when recovery binaries
     are included)
   - `files`: ordered list of target payload entries (`path`, `mode`, `size`,
     `sha256`, `component`, `version`) with destinations under `/oem/...` or
     `/userdata/...`
2. `recovery/0000`, `recovery/0001`, ... (when `recovery` is non-empty): regular
   files matching `manifest.recovery` order.
3. `payload/0000`, `payload/0001`, ...: regular files matching `manifest.files`
   order.

Every package payload entry carries its expected byte `size` and `sha256` digest
in `manifest.json`. Integrity is validated exclusively via SHA-256 (plus whole-archive
SHA-256 in the release descriptor `mixpad-update.json`); there is no Ed25519 signing
or device key provisioning so any community builder can produce packages.

Archive validation and installation use a two-pass streaming model so full payload
trees do not need to be unpacked concurrently into `/tmp`:

1. **Pass 1 (dry validation)**: Streams `manifest.json`, validates schema rules
   (`format_version == 2`, `type`, unique safe destination paths, bounds), and
   hashes/counts every `recovery/*` and `payload/*` entry on the fly before any
   managed service is stopped.
2. **Pass 2 (streaming install)**: Stops the target service scope (`system` for
   `"full"`, `user` for `"ui"`), streams each `payload/*` entry directly into a
   temporary file alongside its destination (removing the existing target binary
   first on constrained `/oem` if needed, `fsync` + atomic rename), updates
   `/userdata/update-manifest.json`, and restarts services.

No payload backups are stored on `/orb_data`.

The release descriptor (`mixpad-update.json`) records the package `version`,
relative archive `url`, and whole-archive `sha256` so clients can verify the
downloaded archive before invoking the installer.

## Component versions

Every component in `deploy/package.json` has its own manually maintained
`version` field using SemVer (`MAJOR.MINOR.PATCH`, with optional prerelease).
Bump only the components whose behavior or shipped content changed. The
package-level `version` and `UPDATE_VERSION` remain release/package labels;
they do not replace component versions.

The build captures the repository's 12-character `HEAD` hash and dirty-worktree
state once, before building. It appends that provenance as SemVer build metadata:
`1.2.3+g<12-char-hash>` for a clean tree or
`1.2.3+g<12-char-hash>.dirty` for a dirty tree. Every binary and package
manifest entry in a build therefore receives the same source provenance.
`mixpad_update component-version --spec deploy/package.json --component NAME`
prints the version that will be built.

Managed Go and native C executables support `--version`. The `user_services.sh`
launcher reports its installed component version through the updater's local
manifest; Flutter's `libapp.so` is a non-executable snapshot and uses its
package-recorded version. The updater stores each included component's full
version in `/userdata/update-manifest.json`. Profile/partial updates (`ui`) retain
the versions and hashes for untouched components.

The OTA component inventory displays the component-reported version where
available, the package-recorded version separately, and the current file's
SHA-256 alongside its comparison with the installed package hash. A reporting
failure is surfaced in the inventory rather than hiding the error.

## Update flow

1. The developer chooses a package profile (`UPDATE_PROFILE=full` or
   `UPDATE_PROFILE=ui`, optionally narrowed via `UPDATE_COMPONENTS`).
2. `make update-package` builds the required artifacts for ARM64 and creates
   `build/update/mixpad-update.tar.gz` plus the adjacent `mixpad-update.json`
   release descriptor.
3. For SSH deployment, `deploy/update-device.sh` runs `deploy/bootstrap.sh`
   (ensuring `/oem/mixpad_update` exists and `/orb_data` is clean of stock
   Orvibo files), pushes the archive, and runs `/oem/mixpad_update verify`.
   `deploy/push.sh` executes a temporary updater copy from `/tmp` so updating
   `/oem/mixpad_update` never keeps `/oem` busy.
4. For HTTP(S), a user checks a release descriptor or uploads a package in the
   web console; installation begins only after explicit confirmation.
5. The updater runs Pass 1 verification, stops the profile's service scope,
   streams files into place (remounting read-only `/oem` read-write and restoring
   read-only afterward), records `/userdata/update-manifest.json`, and restarts
   services.

The updater does not poll or install automatically. During CLI/web installs it
emits syslog events under the `mixpad_update` tag for package validation,
download hash checks, service stopping/restarting, installation results, and
failures. Package generation and deployment examples are maintained in
[`deploy/README.md`](../../deploy/README.md).
