# Build container

One container builds everything that ends up on the device: the Go daemons, the C programs, the
Flutter UI and the update package. Nothing depends on the host's compiler, libc, Go or Flutter
installation; the host needs Docker (and the flutter-elinux SDK in `tools/flutter-elinux` and the
device libraries in `sysroot/` (and, optionally, a full copy in `mixpad_d1_backup/rootfs_tree`), which are mounted, not copied).

Use it through the scripts in [`scripts/`](../scripts/): everything except `simulator.sh` (`init`,
`build`, `test`, `lint`, `shell`, `deploy`, `status`, `logs`, `clean`) runs in the build image;
`simulator.sh` runs in the simulator image. They start the
containers from [`compose.yaml`](compose.yaml) and call [`run.sh`](run.sh), which does the work
inside. Do not run `run.sh` on the host.

The images are rebuilt automatically when `Dockerfile` / `Dockerfile.simulator` change (or when you
run `scripts/init.sh`). `BUILD_IN_DOCKER=0` makes `deploy/dev-push.sh` and `deploy/update-device.sh`
use the host toolchain; `make -C src ...` on the host works as before.

## What is in the image

Ubuntu 20.04, on purpose. Its GCC 9 headers match the device's libstdc++ (6.0.28) and its glibc
2.31 headers do not reference anything the device's glibc 2.29 lacks. A newer toolchain emits
references to `std::__throw_bad_array_new_length`, `__isoc23_*` and the `stat`/`lstat` link symbols,
which is why the host build could not link the Flutter runner or the C programs against the device
libc without workarounds. Built here, the C programs and the runner need only `GLIBC_2.17`, and the
runner `GLIBCXX_3.4.26` (device: 2.29 / 3.4.28).

Build image tools: Go (the version `go.mod` asks for), `aarch64-linux-gnu-gcc/g++`, clang + cmake + ninja for
flutter-elinux, and the dev headers the C programs use (libdrm, glib, alsa, ffmpeg, zlib).
The image is tagged with a hash of `Dockerfile` and rebuilt when it changes.

How it plugs into the repo:

- The repo, the Go module cache and the pub cache are mounted at their host paths (git, Go and
  Flutter record absolute paths, and the Go build runs with `GOPROXY=off`).
- `run.sh make` sets `CC`/`CXX` to the cross compilers, the device libraries (`sysroot/`), and
  `LIBC_NONSHARED` (static startup helpers the device rootfs lacks). The Makefile searches the
  dev packages' headers *after* the cross libc headers (`HOST_INC_FLAG=-idirafter`).
- The same `build.sh` runs inside the container, so `make flutter` there does the Flutter build
  directly instead of starting another container.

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

## Known limits

- `drivers/mixpad_dimmer_cli` (`mixpad_dimmer_cli`, `dimmer_demo`) links with the toolchain's own
  libc (2.31) instead of the device's. They are bench tools and are not part of any package.
- `player.c` (`mixpad_drm_view`) compiles against Ubuntu's ffmpeg 4.2 headers; the device has 4.4
  (same major ABI).
