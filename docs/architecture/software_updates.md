# MixPad Software Update Architecture

This document describes the package format and update behavior for developers
working on the updater, web console, or package tooling. For deployment
commands, component selection, and device operations, see
[`deploy/README.md`](../../deploy/README.md).

## Components

- `src/go/mixpad/cmd/mixpad_update` provides package creation, application,
  download, key generation, and installed-file verification commands.
- `src/go/mixpad/internal/updatepkg` implements the package format, hash and
  optional signature checks, safe staging, installation, rollback, and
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
`/userdata`. Files are staged before installation, existing files are backed
up, and installation or service-restart failures trigger rollback.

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

## Version semantics

Versions are labels supplied when packaging; they are not automatically
extracted from or embedded in component binaries. The package command's
`--version` overrides the version in the package spec. `make update-package`
uses `UPDATE_VERSION` (default `dev`). `deploy/update-device.sh` uses
`UPDATE_VERSION` when set and otherwise generates a UTC timestamp label.

The package manifest carries the package version and assigns that version to
each included component. On successful installation, the updater merges the
new entries into `/userdata/update-manifest.json`, preserving versions and
hashes for components not included in a partial update. The web inventory
reports the recorded version and compares each tracked installed file's live
SHA-256 with its recorded package SHA-256. This is package-provenance metadata,
not independent semantic version information compiled into each daemon.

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
   confirmation. Upload follows the same explicit confirmation flow.
5. The updater validates the package (including all hashes and any present
   signature), stages all selected files, installs them, and runs the declared
   restart groups. A read-only `/oem` is temporarily remounted read-write and
   restored read-only.

The updater does not poll or install automatically. Package generation and
deployment examples, including optional signing and unsigned package commands,
are maintained in [`deploy/README.md`](../../deploy/README.md).
