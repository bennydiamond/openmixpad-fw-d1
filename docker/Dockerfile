# Build and preview environment for the MixPad Flutter UI (flutter-elinux).
#
# Only the OS-level dependencies live in the image. The flutter-elinux SDK
# (tools/flutter-elinux), the device sysroot (mixpad_d1_backup/rootfs_tree) and the sources are
# bind-mounted by flutter-docker.sh, at the same absolute path as on the host, so nothing in the
# repo has to change when the build moves into or out of the container.
# Ubuntu 20.04 on purpose: its GCC 9 headers match the device's libstdc++ (6.0.28), so the native
# runner links against the device sysroot (glibc 2.29). A newer toolchain emits references to
# symbols the device does not have (std::__throw_bad_array_new_length, __isoc23_*).
FROM ubuntu:20.04

ENV DEBIAN_FRONTEND=noninteractive TZ=UTC
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl git unzip xz-utils zip \
        clang lld cmake ninja-build pkg-config make gcc-aarch64-linux-gnu g++-aarch64-linux-gnu \
        libwayland-dev libxkbcommon-dev libegl1-mesa-dev libgles2-mesa-dev \
        libegl1 libgles2 libgl1-mesa-dri libwayland-egl1 libxkbcommon0 \
        fonts-dejavu-core \
    && rm -rf /var/lib/apt/lists/*

# flutter-elinux needs a writable HOME for its tool state. The container runs as the host user, so
# the directory is world-writable. The pub cache is not here: flutter-docker.sh mounts the host's.
RUN mkdir -p /home/dev && chmod 777 /home/dev
ENV HOME=/home/dev \
    FLUTTER_SUPPRESS_ANALYTICS=true \
    CI=true \
    GIT_CONFIG_COUNT=1 \
    GIT_CONFIG_KEY_0=safe.directory \
    GIT_CONFIG_VALUE_0=*
