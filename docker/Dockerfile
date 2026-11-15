# Build environment for the whole MixPad tree: the Go daemons, the C programs, the Flutter UI and
# the update package.
#
# Ubuntu 20.04 on purpose: its GCC 9 headers match the device's libstdc++ (6.0.28) and its glibc
# 2.31 headers do not reference symbols the device's glibc 2.29 lacks. A newer toolchain emits
# references to std::__throw_bad_array_new_length, __isoc23_*, stat/lstat link symbols, ...
#
# Only tools live in the image. The repository, the flutter-elinux SDK (tools/flutter-elinux), the
# device sysroot (mixpad_d1_backup/rootfs_tree) and the host's Go module and pub caches are
# bind-mounted by docker/compose.yaml, at the same absolute paths as on the host.
FROM ubuntu:20.04

ENV DEBIAN_FRONTEND=noninteractive TZ=UTC
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl git unzip xz-utils zip make pkg-config python3 openssh-client shellcheck \
        clang lld cmake ninja-build \
        gcc-aarch64-linux-gnu g++-aarch64-linux-gnu \
        zlib1g-dev libdrm-dev libglib2.0-dev libasound2-dev \
        libavformat-dev libavcodec-dev libavutil-dev libswscale-dev libswresample-dev \
        libwayland-dev libxkbcommon-dev libegl1-mesa-dev libgles2-mesa-dev \
        libinput-dev libudev-dev libgbm-dev libsystemd-dev \
        libegl1 libgles2 libgl1-mesa-dri libwayland-egl1 libxkbcommon0 \
        fonts-dejavu-core \
    && rm -rf /var/lib/apt/lists/*

# Go: the version go.mod asks for. GOPROXY stays off in the Makefile, so modules come from the
# host's module cache.
ARG GO_VERSION=1.27.4
# The toolchain matches the architecture the image is built for (dpkg names it amd64 or arm64, as Go does).
RUN arch="$(dpkg --print-architecture)" \
    && curl -fsSL "https://go.dev/dl/go${GO_VERSION}.linux-${arch}.tar.gz" | tar -C /usr/local -xz
ENV PATH=/usr/local/go/bin:$PATH

# The container runs as the host user (compose.yaml sets `user:`), whatever its uid is, so files
# written in the repo belong to them and one published image serves every host. OpenSSH and git
# need that uid to have a passwd entry: entrypoint.sh adds it at start-up, which is why /etc/passwd
# is writable here. HOME is /home/dev, writable by anyone; a named volume mounted there keeps the Go
# build cache and ssh known_hosts between runs.
RUN mkdir -p /home/dev && chmod 777 /home/dev && chmod 666 /etc/passwd
COPY entrypoint.sh /usr/local/bin/mixpad-entrypoint
ENTRYPOINT ["/usr/local/bin/mixpad-entrypoint"]
# The device is on the local network and its host key is not known beforehand: trust it on first
# use (a changed key is still refused).
RUN printf 'Host *\n    StrictHostKeyChecking accept-new\n    UserKnownHostsFile /home/dev/.ssh/known_hosts\n' \
        > /etc/ssh/ssh_config.d/mixpad.conf
ENV HOME=/home/dev \
    MIXPAD_IN_CONTAINER=1 \
    FLUTTER_SUPPRESS_ANALYTICS=true \
    CI=true \
    GIT_CONFIG_COUNT=1 \
    GIT_CONFIG_KEY_0=safe.directory \
    GIT_CONFIG_VALUE_0=*

# Recorded so scripts/lib.sh can tell when the image no longer matches this file.
ARG DOCKERFILE_HASH=unknown
LABEL mixpad.dockerfile="${DOCKERFILE_HASH}"
