# Build environment for the whole MixPad tree: the Go daemons, the C programs, the Flutter UI and
# the update package.
#
# Ubuntu 20.04 on purpose: its GCC 9 headers match the device's libstdc++ (6.0.28) and its glibc
# 2.31 headers do not reference symbols the device's glibc 2.29 lacks. A newer toolchain emits
# references to std::__throw_bad_array_new_length, __isoc23_*, stat/lstat link symbols, ...
#
# Only tools live in the image. The repository, the flutter-elinux SDK (tools/flutter-elinux), the
# device sysroot (mixpad_d1_backup/rootfs_tree) and the host's Go module and pub caches are
# bind-mounted by build.sh, at the same absolute paths as on the host.
FROM ubuntu:20.04

ENV DEBIAN_FRONTEND=noninteractive TZ=UTC
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl git unzip xz-utils zip make pkg-config \
        clang lld cmake ninja-build \
        gcc-aarch64-linux-gnu g++-aarch64-linux-gnu \
        zlib1g-dev libdrm-dev libglib2.0-dev libasound2-dev \
        libavformat-dev libavcodec-dev libavutil-dev libswscale-dev libswresample-dev \
        libwayland-dev libxkbcommon-dev libegl1-mesa-dev libgles2-mesa-dev \
        libegl1 libgles2 libgl1-mesa-dri libwayland-egl1 libxkbcommon0 \
        fonts-dejavu-core \
    && rm -rf /var/lib/apt/lists/*

# Go: the version go.mod asks for. GOPROXY stays off in the Makefile, so modules come from the
# host's module cache.
ARG GO_VERSION=1.27.3
RUN curl -fsSL "https://go.dev/dl/go${GO_VERSION}.linux-amd64.tar.gz" | tar -C /usr/local -xz
ENV PATH=/usr/local/go/bin:$PATH

# The tools need a writable HOME for their state and caches. The container runs as the host user,
# so the directory is world-writable; a named volume mounted here keeps the Go build cache.
RUN mkdir -p /home/dev && chmod 777 /home/dev
ENV HOME=/home/dev \
    MIXPAD_IN_CONTAINER=1 \
    FLUTTER_SUPPRESS_ANALYTICS=true \
    CI=true \
    GIT_CONFIG_COUNT=1 \
    GIT_CONFIG_KEY_0=safe.directory \
    GIT_CONFIG_VALUE_0=*
