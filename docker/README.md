# Build container

One container builds everything that ends up on the device: the Go daemons, the C programs, the
Flutter UI and the update package. Nothing depends on the host's compiler, libc, Go or Flutter
installation; the host needs Docker (and the flutter-elinux SDK in `tools/flutter-elinux` and the
device sysroot in `mixpad_d1_backup/rootfs_tree`, which are mounted, not copied).

```sh
docker/build.sh make update-package UPDATE_VERSION=2026.11.14   # whole package, as on the host
docker/build.sh make go recovery                                # any make target of src/Makefile
docker/build.sh make flutter                                    # Flutter UI -> libapp.so
docker/build.sh full                                            # same Flutter build, keeps the bundle
docker/build.sh preview                                         # UI on this machine (see below)
docker/build.sh shell                                           # a shell in the build environment
```

`deploy/update-device.sh` and `deploy/dev-push.sh --build` build through it too;
`BUILD_IN_DOCKER=0` makes them use the host toolchain instead. `make -C src ...` on the host still
works as before.

## What is in the image

Ubuntu 20.04, on purpose. Its GCC 9 headers match the device's libstdc++ (6.0.28) and its glibc
2.31 headers do not reference anything the device's glibc 2.29 lacks. A newer toolchain emits
references to `std::__throw_bad_array_new_length`, `__isoc23_*` and the `stat`/`lstat` link symbols,
which is why the host build could not link the Flutter runner or the C programs against the device
libc without workarounds. Built here, the C programs and the runner need only `GLIBC_2.17`, and the
runner `GLIBCXX_3.4.26` (device: 2.29 / 3.4.28).

Tools: Go (the version `go.mod` asks for), `aarch64-linux-gnu-gcc/g++`, clang + cmake + ninja for
flutter-elinux, and the dev headers the C programs use (libdrm, glib, alsa, ffmpeg, zlib).
The image is tagged with a hash of `Dockerfile` and rebuilt when it changes.

How it plugs into the repo:

- The repo, the Go module cache and the pub cache are mounted at their host paths (git, Go and
  Flutter record absolute paths, and the Go build runs with `GOPROXY=off`).
- `build.sh make` sets `CC`/`CXX` to the cross compilers, the device sysroot, and
  `LIBC_NONSHARED` (static startup helpers the device rootfs lacks). The Makefile searches the
  dev packages' headers *after* the cross libc headers (`HOST_INC_FLAG=-idirafter`).
- The same `build.sh` runs inside the container, so `make flutter` there does the Flutter build
  directly instead of starting another container.

## Flutter preview

`docker/build.sh preview` builds an x64 debug bundle from a copy of the app in memory (the device
`libapp.so` in `elinux/flutter/ephemeral` is never touched) and shows it through the host's Wayland
compositor, 170x320 like the LCD (`--size WxH`, `--no-run`). Each run rebuilds from the current
sources (about 15 s); there is no hot reload.

Off the device the UI finds no `mixpad_uid`, dimmer CLI or `/userdata`. It retries
`127.0.0.1:9090`, so `docker/mock_uid.py` stands in for `mixpad_uid`: start it on the host, then
type `switch`, `dimmer` or `name Kitchen` to change what the UI shows.

## Known limits

- `drivers/mixpad_dimmer_cli` (`mixpad_dimmer_cli`, `dimmer_demo`) links with the toolchain's own
  libc (2.31) instead of the device's. They are bench tools and are not part of any package.
- `player.c` (`mixpad_drm_view`) compiles against Ubuntu's ffmpeg 4.2 headers; the device has 4.4
  (same major ABI).
