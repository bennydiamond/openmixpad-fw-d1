# Flutter UI build and preview container

`make -C src flutter` compiles the Dart code into the device's arm64 `libapp.so` inside this
container, so it no longer depends on the host's compiler or libraries. `FLUTTER_DOCKER=0` uses the
host toolchain instead. The result is byte-identical either way.

Only OS packages live in the image. The flutter-elinux SDK (`tools/flutter-elinux`), the device
sysroot (`mixpad_d1_backup/rootfs_tree`) and the host's `~/.pub-cache` are mounted at their host
paths. The image is tagged with a hash of the `Dockerfile` and rebuilt when that changes.

```
docker/flutter/flutter-docker.sh app-so            # what `make flutter` runs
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
