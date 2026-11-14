# Flutter UI build and preview container

`make -C src flutter` runs the whole flutter-elinux arm64 release build inside this container: the
Dart AOT compile (`libapp.so`) and the native runner, linked against the device sysroot. It no
longer depends on the host's compiler or libraries. `FLUTTER_DOCKER=0` uses the host toolchain
instead; that can only build `libapp.so` (the host's headers are newer than the device's libc). The
`libapp.so` is byte-identical either way.

The image is Ubuntu 20.04 on purpose: its GCC 9 matches the device's libstdc++ (6.0.28), and the
runner needs only `GLIBC_2.17` / `GLIBCXX_3.4.26` or older (device: 2.29 / 3.4.28). The cmake files
take the device sysroot, the toolchain's `libc_nonshared.a` and the C++ header paths from
`flutter-docker.sh`.

Only OS packages live in the image. The flutter-elinux SDK (`tools/flutter-elinux`), the device
sysroot (`mixpad_d1_backup/rootfs_tree`) and the host's `~/.pub-cache` are mounted at their host
paths. The image is tagged with a hash of the `Dockerfile` and rebuilt when that changes.

```
docker/flutter/flutter-docker.sh app-so            # what `make flutter` runs
docker/flutter/flutter-docker.sh full [outdir]     # same build from a copy; keeps the bundle (build/full)
docker/flutter/flutter-docker.sh preview           # build for this machine, open a 170x320 window
docker/flutter/flutter-docker.sh preview --size 340x640
docker/flutter/flutter-docker.sh shell [cmd...]
```

## Preview

`preview` builds an x64 debug bundle from a copy of the app in memory (the device `libapp.so` in
`elinux/flutter/ephemeral` is never touched) and shows it through the host's Wayland compositor.
Each run rebuilds from the current sources (about 15 s); there is no hot reload.

Off the device the UI finds no `mixpad_uid`, dimmer CLI or `/userdata`. It retries `127.0.0.1:9090`,
so `docker/flutter/mock_uid.py` stands in for `mixpad_uid`: start it on the host, then type `switch`,
`dimmer` or `name Kitchen` to change what the UI shows.
