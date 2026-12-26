# Context for AI coding agents

This file is the entry point for an AI agent working in this repository, and it owns the rules and
conventions for agents. Humans should start at [`README.md`](README.md); everything here is also true
for them, but terser. It points to the document that owns each topic instead of repeating it.

## What this is

Open firmware for the Orvibo MixPad D1 smart dimmer (Rockchip RK3326, Linux 4.4, aarch64, **glibc
2.29**, BusyBox): Go daemons, C programs, a Flutter touch UI, shell services, and a C updater with a
permanent recovery suite. It runs on real hardware that a person owns.

## Where to find context

Most of the work on this project is on the UI and the web front end. The hardware, the boot process,
the daemons underneath and the reverse-engineering notes are a stable base layer that rarely needs
changing, and they are long. **Do not read the base-layer documents unless the person asks for them or
the task cannot be done without them**, so they do not fill your context window. When a question or
task touches that layer, tell the person once that the documentation exists (and where) so they can ask
you to load it.

[`skills/mixpad-os/SKILL.md`](skills/mixpad-os/SKILL.md) is the map: it lists every document under
"UI and front end: read by default" or "Base layer: only when asked", names the owner of each topic, and
holds the rules for working on a real device. Beyond that, [`README.md`](README.md) has what the project
does, its status and limits, the commands and the repository layout.

### If the person asks how to install this on their device

A device that still runs the stock Orvibo software is converted with the companion
[`mixpad-provisioner`](https://github.com/bennydiamond/mixpad-provisioner) repository, or by hand. Point
them to [`README.md`](README.md) (*FAQ*), then to
[`stock_ota_takeover.md`](docs/architecture/stock_ota_takeover.md) (getting SSH),
[`lean_system_and_boot.md`](docs/reverse_engineering/lean_system_and_boot.md) (what the stock system is)
and [`provisioning_and_hardening.md`](docs/architecture/provisioning_and_hardening.md) (the procedure).
Read those for this question, and for no other. `scripts/deploy.sh bootstrap` only installs the
recovery suite, and `scripts/deploy.sh` only updates a device that is already converted. Do not run
anything that writes to the device until they ask for it.

## Rules that matter

- **Use the scripts.** Everything runs through [`scripts/`](scripts/), which run the toolchain in
  Docker. Do not install or call Go, a cross compiler or Flutter on the host, and do not run `make` on
  the host.
- **Run `scripts/test.sh` and `scripts/lint.sh` before saying a change is done.** Both must pass.
- **A device is real hardware.** `status.sh` and `logs.sh` only read. Do not run `deploy.sh`, or any
  other command that writes to a device, unless the person asked for that deployment. The rest of the
  device rules (recoverability, hand edits, BusyBox) are in the skill.
- **`sysroot/` holds only free software, and never `libmali`.** The Mali GPU driver is ARM's
  proprietary code and is deliberately not committed (the runner links with
  `--allow-shlib-undefined`). The other libraries are third-party free software under their own
  licenses; [`sysroot/README.md`](sysroot/README.md) lists them, flags the rows whose license is not
  confirmed, and explains `refresh.py`. Check a library's license before adding it.
- **The technical constraints are hard rules.** The old build toolchain (do not "modernise" the image
  or link against the host's libc), no network at build time, the pinned Flutter and Dart versions,
  and BusyBox `ash` on the device are listed in [`README.md`](README.md) (*Developing*), with their
  reasons in [`docker/README.md`](docker/README.md).
- **Built binaries are not tracked.** Do not commit them: build with `scripts/build.sh`, and releases are built
  by CI ([`docker/README.md`](docker/README.md), *Releases*).
- **One owner per fact.** Before writing something down, find the document that owns the topic and
  put it there; elsewhere, link to it. When documents disagree, the owner wins.

## Conventions

- Follow the commit and documentation conventions in [`README.md`](README.md) (*Developing*), one
  commit per feature or fix.
- The repository owner does not want AI co-author trailers in commits.
