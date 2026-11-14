# Context for AI coding agents

This file is the entry point for an AI agent working in this repository. Humans should start at
[`README.md`](README.md); everything here is also true for them, but terser.

## What this is

Open firmware for the Orvibo MixPad D1 smart dimmer (Rockchip RK3326, Linux 4.4, aarch64, **glibc
2.29**, BusyBox). Go daemons, C programs, a Flutter touch UI, shell services, and a C updater with a
permanent recovery suite. It runs on real hardware that a person owns.

## Where to find context

| You need | Read |
| :--- | :--- |
| Architecture, runbook, recovery rules, priority tiers | [`skills/mixpad-os/SKILL.md`](skills/mixpad-os/SKILL.md) |
| Subsystem design (D-Bus, thermal, Wi-Fi recovery, web API, ...) | [`docs/architecture/`](docs/architecture/) |
| Update packages, manifest rules, interrupted updates | [`docs/architecture/software_updates.md`](docs/architecture/software_updates.md), [`deploy/README.md`](deploy/README.md) |
| Flutter UI performance rules | [`docs/architecture/flutter_ui_performance_guidelines.md`](docs/architecture/flutter_ui_performance_guidelines.md) |
| Hardware (pinout, display, touch, audio, ...) | [`docs/hardware/`](docs/hardware/) |
| How the build container works and why | [`docker/README.md`](docker/README.md) |

## Doing things: use the scripts

Everything runs through [`scripts/`](scripts/), which run the toolchain in Docker. Do not install or
call Go, a cross compiler or Flutter on the host, and do not run `make` on the host.

| Task | Command |
| :--- | :--- |
| Set up a machine | `scripts/init.sh` |
| Build everything, or one component/set | `scripts/build.sh`, `scripts/build.sh mixpad_webd`, `scripts/build.sh go`, `scripts/build.sh flutter` |
| Unit tests | `scripts/test.sh [go\|dart\|shell]` |
| Static checks | `scripts/lint.sh [--fix]` |
| Run anything else in the toolchain | `scripts/shell.sh COMMAND...` |
| Look at the Flutter UI on the PC | `scripts/simulator.sh [--mode switch]` (needs a Wayland session; it opens a window) |
| Read a device (safe) | `scripts/status.sh`, `scripts/logs.sh` |
| Change a device | `scripts/deploy.sh ...` |
| Remove build outputs | `scripts/clean.sh [--dry-run]` |

Run `scripts/test.sh` and `scripts/lint.sh` before saying a change is done. Both must pass.

## Rules that matter

- **A device is real hardware.** `status.sh` and `logs.sh` only read. `deploy.sh` changes the device:
  do not run it, or any other command that writes to a device, unless the person asked for that
  deployment. `deploy.sh --dry-run` shows what it would do.
- **The device must stay recoverable.** Keep SSH access, the emergency web interface and the
  permanent recovery suite in `/orb_data/recovery` working. Read `software_updates.md` and the
  runbook before touching the update path, `services/`, or anything under `/orb_data`.
- **Keep `sysroot/` free of proprietary code.** The Mali driver (`libmali`) is deliberately absent (the runner links with `--allow-shlib-undefined`). Check the license of anything new before adding it; `sysroot/refresh.py` regenerates the directory.
- **The toolchain is old on purpose.** The container matches the device's libc 2.29 and libstdc++
  6.0.28. Do not "modernise" the image, and do not link against the host's libc.
- **No network at build time.** Go builds with `GOPROXY=off` from the host's module cache;
  `scripts/init.sh` is what downloads things.
- **Flutter is pinned** (flutter-elinux with Flutter 3.0.4, Dart 2.17). Do not use newer language
  features or packages.
- **The device's shell is BusyBox ash.** Scripts in `services/` and the remote parts of
  `scripts/status.sh` and `scripts/logs.sh` must work there (no bashisms).
- **`build/arm64/*` and `src/daemons/mixpad_portal/mixpad_portal` are tracked binaries.** A rebuild
  modifies them. Do not include incidental rebuilds in a feature commit.

## Conventions

- Commit messages follow `type(scope): summary` (`feat`, `fix`, `build`, `docs`, `test`, ...), with
  a body that explains why. One commit per feature or fix.
- The repository owner does not want AI co-author trailers in commits.
- Update the docs in the same change when behaviour they describe changes.

## Layout

| Path | Contents |
| :--- | :--- |
| `scripts/` | The interface: init, build, test, lint, shell, deploy, status, logs, clean, simulator |
| `docker/` | Build and simulator images, `compose.yaml`, `run.sh` (runs inside the container) |
| `src/go/mixpad/` | Go daemons and the packager (`cmd/`, `internal/`) |
| `src/daemons`, `src/drivers`, `src/recovery`, `src/lib` | C programs; `src/recovery` is the updater and recovery suite |
| `src/ui/mixpad_flutter_gui/` | Flutter touch UI (170x320) |
| `services/` | Boot and runtime shell scripts installed on the device |
| `deploy/` | Update package spec and the ssh push tooling (driven by `scripts/deploy.sh`) |
| `docs/` | Architecture, hardware and reverse-engineering notes |
| `sysroot/` | The device's libraries the build links against (committed, unmodified; see its README for licenses and how to refresh it) |
| `tools/flutter-elinux/` | Local only, git-ignored: the Flutter SDK, set up by `scripts/init.sh` |
| `mixpad_d1_backup/` | Local only, git-ignored: optional firmware backups and a scratch copy of a device's libraries (`init.sh --sysroot-from`); nothing builds from it |
