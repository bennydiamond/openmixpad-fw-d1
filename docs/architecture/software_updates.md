# MixPad Software Update Architecture

This document describes the package format and update behavior for developers
working on the updater, web console, or package tooling. For deployment
commands, component selection, and device operations, see
[`deploy/README.md`](../../deploy/README.md).

## Components

- `src/go/mixpad/cmd/mixpad_update` provides package creation, application,
  download, key generation, and installed-file verification commands.
- `src/go/mixpad/internal/updatepkg` implements the package format, hash and
  optional signature checks, safe staging, installation, and
  `/userdata/update-manifest.json` installed state.
- `src/go/mixpad/internal/webd/update.go` implements release checks, package
  upload, user-approved install, and component inventory endpoints.
- `deploy/package.json` maps component names to built files, destinations,
  modes, and restart groups. `src/Makefile` builds selected targets and invokes
  the package tool. `deploy/update-device.sh` is the SSH build/bootstrap/push/
  verify workflow.

The target updater is a static Go binary and does not require Python, rsync, or
tar on the device. Deployments use SSH; device-initiated package downloads
support HTTP and HTTPS.

## Package format and integrity

Packages are gzip-compressed tar archives. Entries are ordered as:

1. `manifest.json`: canonical JSON with package version, restart groups, and
   each destination path, mode, component, and expected SHA-256.
2. `manifest.sig` (optional): base64 Ed25519 signature over the exact manifest
   bytes.
3. `payload/0000`, `payload/0001`, ...: regular files in manifest order.

The updater always hashes each staged payload and rejects a mismatch with the
manifest before installing anything. It also checks archive structure, size,
file count, paths, and file types; destinations must be under `/oem` or
`/userdata`. Package payloads are staged under the updater's temporary
directory (normally the device's `/tmp` tmpfs). To fit large updates on the
constrained `/oem` partition, managed processes are stopped and the updater
removes each existing destination before copying its replacement beside that
destination. Old copies of `mixpad_update`, `mixpad_webd`, `mixpad_configd`,
and the installed update manifest are retained temporarily under `/orb_data`.
The package spec fixes this partition's rollback budget at 37 MiB, based on the
device's measured free space with about 1.5 MiB reserved as slack. Package
generation rejects critical payloads larger than the budget (including a
manifest allowance); installation separately checks the actual old-file sizes
and `/orb_data` free space plus 1 MiB before stopping services. The budget is
an updater policy rather than a manifest field so older deployed updaters can
parse packages while upgrading to the rollback-capable updater. Installation or
restart failures restore those critical files; other updated components are
not rolled back. Successful updates remove the temporary backups. A power loss
can leave a partial update and backup files; the updater does not automatically
recover after reboot.

Package and release-descriptor signatures are optional. If a package contains
`manifest.sig`, the updater requires a trusted public key and verifies it; an
invalid signature or unavailable key rejects the package. If the signature
entry is absent, checksum validation still applies and no key is needed. The
same rule applies to release descriptors: descriptors without a signature are
accepted, while a present signature must validate with the configured key.
When using the web console or updater CLI for signed packages, the device must
have the matching public key at `/oem/update-ed25519.pub`. SSH bootstrap can
provision that key when explicitly configured.

SHA-256 detects accidental corruption and ensures payloads match the
package's manifest. For unsigned packages, it does not authenticate the
publisher: an attacker able to replace both manifest and payload can create a
different internally consistent package. HTTPS protects the download in
transit when its certificate validates; optional signatures provide
publisher authentication independently of transport.

The release descriptor (`mixpad-update.json`) records the package version,
relative archive URL, and whole-archive SHA-256. The whole-archive hash lets a
client detect a changed or corrupted download after checking the descriptor.
If the descriptor is signed, its signature covers the version, URL, and hash.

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
version in `/userdata/update-manifest.json`. Partial updates retain the
versions and hashes for untouched components.

The OTA component inventory displays the component-reported version where
available, the package-recorded version separately, and the current file's
SHA-256 alongside its comparison with the installed package hash. A reporting
failure is surfaced in the inventory rather than hiding the error.

## Update flow

1. The developer selects components from `deploy/package.json`.
2. `make update-package` builds the selected artifacts for ARM64 and creates
   the tar archive and adjacent release descriptor. Signing is disabled by
   default; set `UPDATE_SIGNING_KEY` to produce a signed package and descriptor.
3. For SSH deployment, `deploy/update-device.sh` optionally bootstraps the
   updater, pushes the archive, and asks the device to verify selected
   components. `deploy/push.sh` runs a temporary updater copy from `/tmp`;
   this permits updating `/oem/mixpad_update` without keeping `/oem` busy.
4. For HTTP(S), a user checks a release descriptor in the web console. The
   console fetches metadata first; installation starts only after user
   confirmation. Upload follows the same explicit confirmation flow. Before
   starting, the console warns that `mixpad_webd` and other managed services
   stop during installation, so the web page and device screen are temporarily
   unavailable until services restart.
5. The updater validates the package (including all hashes and any present
   signature), stages all selected files, installs them, and runs the declared
   restart groups. A read-only `/oem` is temporarily remounted read-write and
   restored read-only.

The updater does not poll or install automatically. During CLI/web installs it
emits syslog events under the `mixpad_update` tag for package validation,
download hash checks, service stopping/restarting, installation results, and
failures. The device's syslog configuration determines retention; with the
standard setup these events are available in `/var/log/messages` and the web
console's Logs page. Package generation and deployment examples, including
optional signing and unsigned package commands, are maintained in
[`deploy/README.md`](../../deploy/README.md).
