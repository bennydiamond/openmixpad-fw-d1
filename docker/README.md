# Build container

One container builds everything that ends up on the device: the Go daemons, the C programs, the
Flutter UI and the update package. Nothing depends on the host's compiler, libc, Go or Flutter
installation; the host needs Docker (and the flutter-elinux SDK in `tools/flutter-elinux` and the
device libraries in `sysroot/`, which are mounted, not copied).

Use it through the scripts in [`scripts/`](../scripts/): everything except `simulator.sh` (`init`,
`build`, `test`, `lint`, `shell`, `deploy`, `status`, `logs`, `clean`) runs in the build image;
`simulator.sh` runs in the simulator image, and the Home Assistant integration's tests and lint run in the
`ha` image (see [Home Assistant image](#home-assistant-image)). They start the
containers from [`compose.yaml`](compose.yaml) and call [`run.sh`](run.sh), which does the work
inside. Do not run `run.sh` on the host.

The images are refreshed automatically when `Dockerfile`, `entrypoint.sh`, `Dockerfile.simulator` or `Dockerfile.ha`
change (or when you run `scripts/init.sh`): see [Published images](#published-images). `BUILD_IN_DOCKER=0` makes `deploy/dev-push.sh` and `deploy/update-device.sh`
use the host toolchain; `make -C src ...` on the host works as before.

## What is in the image

Ubuntu 20.04, on purpose. Its GCC 9 headers match the device's libstdc++ (6.0.28) and its glibc
2.31 headers do not reference anything the device's glibc 2.29 lacks. A newer toolchain emits
references to `std::__throw_bad_array_new_length`, `__isoc23_*` and the `stat`/`lstat` link symbols,
which is why the host build could not link the Flutter runner or the C programs against the device
libc without workarounds. Built here, the C programs and the runner need only `GLIBC_2.17`, and the
runner `GLIBCXX_3.4.26` (device: 2.29 / 3.4.28).

Build image tools: Go (the version `go.mod` asks for), `aarch64-linux-gnu-gcc/g++`, clang + cmake + ninja for
flutter-elinux, and the dev headers the C programs and the Flutter display backend use (libdrm, glib, alsa,
ffmpeg, zlib, libinput, libudev, libgbm, EGL, GLES, xkbcommon). `run.sh backend` builds the display
backend (`libflutter_elinux_gbm.so`) from Sony's `flutter-embedded-linux` (cloned into `tools/` by `setup`) with
clang, against the device libraries in `sysroot/`; `scripts/build.sh flutter` does it as part of the UI build, and rebuilds the whole
Flutter stack when the SDK, the pins in `run.sh`, the backend patches or the runner's CMake file change (a hash kept in
`build/flutter_gui/.stack-stamp`). Before moving to another Flutter version, `scripts/shell.sh docker/flutter-compat.sh <tag>` checks
its engine against the device's glibc and libraries; the procedure is in
[`flutter_upgrade_plan.md`](../docs/architecture/flutter_upgrade_plan.md).
The image carries a hash of its sources (`image-hash.sh`) as a label and is replaced when it changes.
It is not built for a particular user: the container runs as your uid (`compose.yaml`) and
`entrypoint.sh` gives that uid a passwd entry, so one image serves every host.

How it plugs into the repo:

- The repo, the Go module cache and the pub cache are mounted at their host paths (git, Go and
  Flutter record absolute paths, and the Go build runs with `GOPROXY=off`).
- Flutter works on a copy of the app in `/preview`, without `build/` or `.dart_tool/`, so the host's checkout is never
  written. `run.sh` runs `flutter pub get --offline` in the copy (from the pub cache) before testing, analysing or
  building: `flutter test` and `flutter analyze` find no packages otherwise.
- `run.sh make` sets `CC`/`CXX` to the cross compilers, the device libraries (`sysroot/`), and
  `LIBC_NONSHARED` (static startup helpers the device rootfs lacks). The Makefile searches the
  dev packages' headers *after* the cross libc headers (`HOST_INC_FLAG=-idirafter`).
- The same `build.sh` runs inside the container, so `make flutter` there does the Flutter build
  directly instead of starting another container.

## Published images

[`.github/workflows/build-images.yml`](../.github/workflows/build-images.yml) builds the three images on
GitHub and publishes them to `ghcr.io/bennydiamond/openmixpad-fw-d1-build`, `.../openmixpad-fw-d1-simulator` and
`.../openmixpad-fw-d1-ha`
(linux/amd64 only). Pull requests only build. Tags on each published image:

| Tag | Meaning |
| :--- | :--- |
| `dockerfile-<hash>` | The hash of the image's sources, from `docker/image-hash.sh`. The one `scripts/init.sh` pulls, so a checkout always gets the image matching its own files. |
| `latest` | The newest image from `main` or from a version tag. |
| `1.2.3`, `1.2` | Only for a git tag such as `v1.2.3`: `git tag v1.2.3 && git push origin v1.2.3`. |

The packages inherit the repository's visibility: while the repository is private, pulling needs `docker login ghcr.io`
with a token that has `read:packages`; without it `scripts/init.sh` quietly builds the same image locally (a few minutes).
Making the images public is a package setting on GitHub (Packages, the package's settings, *Change visibility*); there is
no API for it.

`scripts/init.sh` (and every script that needs an image) pulls `dockerfile-<hash>` when the host is
x86_64 and the image is published, and otherwise builds the image from this directory. That covers
other architectures, no network, and a Dockerfile change that has not been published yet.
`init.sh --no-pull` always builds locally; `MIXPAD_REGISTRY=ghcr.io/you` points the pull at a fork's
images. The first publication creates the packages as private: make them public in the repository's
Packages settings, or nobody else can pull them.

## Releases

[`.github/workflows/release.yml`](../.github/workflows/release.yml) builds the update packages in this image and publishes
them as a GitHub release. It always publishes the `full` package, and the `ui` one only when everything that changed since
the previous release is in it ([`release-profiles.sh`](../deploy/release-profiles.sh)). Releases are versioned like Home Assistant (`YYYY.M.PATCH`).
Start it with `gh workflow run release.yml` for the next patch number of the month, or push a tag such as
`2026.12.1`. It runs the tests and lint first.

For a beta or release candidate, give the version with its suffix: `gh workflow run release.yml -f version=2026.12.3-beta.1`
(or `-rc.1`). It is published as a GitHub pre-release, so it is offered only to devices with the beta update channel on
([`software_updates.md`](../docs/architecture/software_updates.md), *Releases and Update Channels*). The stable release
that follows is `2026.12.3`, which those devices are offered too.

## Simulator

`scripts/simulator.sh` builds an x64 debug bundle from a copy of the app in memory (the device
`libapp.so` in `elinux/flutter/ephemeral` is never touched) and shows it through the host's Wayland
compositor, 170x320 like the LCD (`--size WxH`, `--mode dimmer|switch`, `--no-run`). Each run
rebuilds from the current sources (about 15 s); there is no hot reload.

It has its own image (`Dockerfile.simulator`, Debian): the build image's toolchain is old on purpose,
and its Ubuntu 20.04 libwayland/Mesa cannot run a window on a current compositor. Nothing built in
the simulator image goes to the device. Two quirks, both recorded in the code: the app only
stays up as the container's main process (`exec`, no init wrapper).

Off the device the UI finds no `mixpad_uid`, dimmer CLI or `/userdata`. It retries
`127.0.0.1:9090`, so `mock_uid.py` stands in for `mixpad_uid` and is started with the simulator: type
`switch`, `dimmer` or `name Kitchen` in the terminal to change what the UI shows.

## Home Assistant image

`Dockerfile.ha` (`python:3.14-slim-bookworm`) is for `integrations/home_assistant`, the Home Assistant
integration. It is separate from the build image because Home Assistant needs a current Python and the
build image's toolchain is old on purpose; nothing built here goes to the device. It carries
`pytest-homeassistant-custom-component` and `ruff`, both pinned in the Dockerfile. The harness release decides
the Home Assistant version (and the minimum Python): `0.13.375` installs `homeassistant==2026.10.4`. To move to a
newer Home Assistant, bump the harness and check its `Requires-Python` against the base image.

The dependencies are baked in at image build, so tests and lint run without a network. The service in
`compose.yaml` mounts only the repo (no Go, pub or sysroot) and runs as your uid; reach it from a script with
`run_in ha <command>`. The integration's pytest configuration must set `asyncio_mode = auto`, which the harness's
`hass` fixtures need.

`scripts/ha.sh` runs a real Home Assistant in a second container, the official `ghcr.io/home-assistant/home-assistant` image
(`ha-dev` in `compose.yaml`), at the version the harness pins, so what the tests exercise is what runs. It listens on
`localhost:8123`, keeps its configuration in the named volume `mixpad-ha-dev-config` (nothing lands in the repo) and
mounts the integration's `custom_components/openmixpad` read-only, so code changes need `scripts/ha.sh restart`. The image is pulled the first
time (about 2.4 GB). When the harness moves to a newer Home Assistant, change the version in `compose.yaml` to match.

## Known limits

- The image is built and published for x86_64. Its Go toolchain and include paths follow the
  architecture it is built on, so `init.sh --no-pull` on an arm64 host builds an arm64 image, but
  that has not been tried: the aarch64 cross compiler package and the Flutter host tools may
  not exist for arm64 Linux.

- `player.c` (`mixpad_drm_view`) compiles against Ubuntu's ffmpeg 4.2 headers; the device has 4.4
  (same major ABI).
