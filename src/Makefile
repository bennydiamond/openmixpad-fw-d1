CC ?= gcc
CXX ?= g++
# Device libraries the C programs link against: the repository carries everything the build needs in
# sysroot/ (see its README). The two bench drivers that use ALSA and ffmpeg are skipped if those
# libraries have been removed from it (for instance to slim a fork).
ROOTFS ?= $(abspath ../sysroot)
FULL_ROOTFS ?= $(ROOTFS)
HAVE_FULL_ROOTFS := $(wildcard $(FULL_ROOTFS)/rom/usr/lib/libavcodec.so)

CFLAGS ?= -Wall -Wextra -O2 -std=gnu11 \
    -Ilib/ember-host -Ilib/ember-host/include -Ilib/ember-host/node-handlers \
    -Ilib/ember-host/iot_net/serialbus/engine/platform_control/dimmer \
    -Ilib/liborbdimmer/include
CXXFLAGS ?= -Wall -Wextra -O2 -std=c++11 \
    -Ilib/ember-host -Ilib/ember-host/include -Ilib/ember-host/node-handlers \
    -Ilib/ember-host/iot_net/serialbus/engine/platform_control/dimmer \
    -Ilib/liborbdimmer/include

# Headers of the host's dev packages (libdrm, glib, alsa, ffmpeg). Natively they are searched with -I;
# the build container (docker/run.sh) searches them after the cross toolchain's own libc headers
# (-idirafter) so the host's libc headers cannot shadow them, and adds the arch-specific directories.
HOST_INC_FLAG ?= -I
HOST_INC_ARCH ?=
GLIB_ARCH_INC ?= /usr/lib/glib-2.0/include
HOSTINC = $(HOST_INC_FLAG) /usr/include $(if $(HOST_INC_ARCH),$(HOST_INC_FLAG) $(HOST_INC_ARCH))
# Static libc startup helpers, for a toolchain whose crt1.o needs them (see docker/run.sh).
LIBC_NONSHARED ?=

# Libraries
SRCS_EMBER_C = lib/ember-host/node-handlers/dimmer_forD.c
SRCS_EMBER_CXX = \
    lib/ember-host/iot_net/serialbus/engine/platform_control/dimmer/serialbus_interface_dimmer_uart.cpp \
    lib/ember-host/iot_net/serialbus/engine/platform_control/dimmer/serialbus_interface_dimmer_protocol.cpp \
    lib/ember-host/iot_net/serialbus/engine/platform_control/dimmer/serialbus_interface_dimmer_func.cpp \
    lib/ember-host/iot_net/serialbus/engine/platform_control/dimmer/serialbus_interface_dimmer.cpp

OBJS_EMBER = $(SRCS_EMBER_C:.c=.o) $(SRCS_EMBER_CXX:.cpp=.o)

SRCS_ORBDIMMER = lib/liborbdimmer/dimmer_curves.c
OBJS_ORBDIMMER = $(SRCS_ORBDIMMER:.c=.o)

LIB_EMBER = lib/ember-host/libember_dimmer.a
LIB_ORBDIMMER = lib/liborbdimmer/liborbdimmer.a

# Drivers Targets
CLI_TARGET = drivers/mixpad_dimmer_cli/mixpad_dimmer_cli
DEMO_TARGET = drivers/mixpad_dimmer_cli/dimmer_demo
AUDIO_TARGET = drivers/mixpad_audio/mixpad_mic_stream
SENSOR_TARGET = drivers/mixpad_light_sensor/mixpad_light_sensor
TOUCH_TARGET = drivers/mixpad_touch/mixpad_touch_monitor
BACKLIGHT_TARGET = drivers/mixpad_backlight/mixpad_backlight
DRM_TARGET = drivers/mixpad_drm_view/mixpad_drm_view
FB_TARGET = drivers/mixpad_drm_view/mixpad_fb

# Daemons Targets
BTN_TARGET = daemons/mixpad_btn_daemon/mixpad_btn_daemon
BLE_IMPROV_TARGET = daemons/mixpad_ble_improv/mixpad_ble_improv
PORTAL_TARGET = daemons/mixpad_portal/mixpad_portal

# Recovery Suite Targets
RECOVERY_LCD_TARGET = recovery/mixpad_recovery_lcd
RECOVERY_UPDATER_TARGET = recovery/mixpad_updater
RECOVERY_WEB_TARGET = recovery/mixpad_recovery_web

DRIVERS_CORE = $(CLI_TARGET) $(DEMO_TARGET) $(SENSOR_TARGET) $(TOUCH_TARGET) $(BACKLIGHT_TARGET) $(FB_TARGET)
DRIVERS_FULL = $(AUDIO_TARGET) $(DRM_TARGET)
DRIVERS = $(DRIVERS_CORE) $(if $(HAVE_FULL_ROOTFS),$(DRIVERS_FULL))
DAEMONS = $(BTN_TARGET) $(BLE_IMPROV_TARGET) $(PORTAL_TARGET)
RECOVERY = $(RECOVERY_LCD_TARGET) $(RECOVERY_UPDATER_TARGET) $(RECOVERY_WEB_TARGET)

daemons: $(DAEMONS)

all: update-tool $(LIB_EMBER) $(LIB_ORBDIMMER) $(DRIVERS) $(DAEMONS) $(RECOVERY) wakeword
	@$(if $(HAVE_FULL_ROOTFS),,echo "note: skipped $(notdir $(DRIVERS_FULL)): their ALSA and ffmpeg libraries are not in $(FULL_ROOTFS)")

$(LIB_EMBER): $(OBJS_EMBER)
	ar rcs $@ $^

$(LIB_ORBDIMMER): $(OBJS_ORBDIMMER)
	ar rcs $@ $^

$(CLI_TARGET): drivers/mixpad_dimmer_cli/mixpad_dimmer_cli.o $(LIB_EMBER) $(LIB_ORBDIMMER)
	$(CXX) $(CXXFLAGS) -o $@ $^ -lpthread

$(DEMO_TARGET): drivers/mixpad_dimmer_cli/main_demo.o $(LIB_EMBER) $(LIB_ORBDIMMER)
	$(CXX) $(CXXFLAGS) -o $@ $^ -lpthread

daemons/mixpad_btn_daemon/mixpad_btn_daemon.o: daemons/mixpad_btn_daemon/mixpad_btn_daemon.c FORCE_COMPONENT_VERSION | update-tool
	$(CC) $(CFLAGS) -DMIXPAD_VERSION='"$(call COMPONENT_VERSION,mixpad_btn_daemon)"' -c $< -o $@

$(BTN_TARGET): daemons/mixpad_btn_daemon/mixpad_btn_daemon.o
	$(CC) $(CFLAGS) -o $@ $^ \
	  $(ROOTFS)/lib/libc.so.6 $(LIBC_NONSHARED) \
	  $(ROOTFS)/lib/ld-linux-aarch64.so.1 \
	  -Wl,-rpath-link=$(ROOTFS)/lib \
	  -Wl,--dynamic-linker=/lib/ld-linux-aarch64.so.1

$(AUDIO_TARGET): drivers/mixpad_audio/mixpad_mic_stream.o
	$(CC) $(CFLAGS) -o $@ $^ \
	  $(FULL_ROOTFS)/rom/usr/lib/libasound.so.2 \
	  $(FULL_ROOTFS)/lib/libc.so.6 $(LIBC_NONSHARED) \
	  $(FULL_ROOTFS)/lib/ld-linux-aarch64.so.1 \
	  -Wl,-rpath-link=$(FULL_ROOTFS)/lib \
	  -Wl,--dynamic-linker=/lib/ld-linux-aarch64.so.1

audio: $(AUDIO_TARGET)

wakeword:
	$(MAKE) -C drivers/mixpad_wakeword TARGET=arm64 -j4

drivers/mixpad_audio/mixpad_mic_stream.o: drivers/mixpad_audio/mixpad_mic_stream.c
	$(CC) $(CFLAGS) $(HOSTINC) -c $< -o $@

$(SENSOR_TARGET): drivers/mixpad_light_sensor/mixpad_light_sensor.o
	$(CC) $(CFLAGS) -o $@ $^ \
	  $(ROOTFS)/lib/libc.so.6 $(LIBC_NONSHARED) \
	  $(ROOTFS)/lib/ld-linux-aarch64.so.1 \
	  -Wl,-rpath-link=$(ROOTFS)/lib \
	  -Wl,--dynamic-linker=/lib/ld-linux-aarch64.so.1

$(TOUCH_TARGET): drivers/mixpad_touch/mixpad_touch_monitor.o
	$(CC) $(CFLAGS) -o $@ $^ -lm \
	  $(ROOTFS)/lib/libc.so.6 $(LIBC_NONSHARED) \
	  $(ROOTFS)/lib/ld-linux-aarch64.so.1 \
	  -Wl,-rpath-link=$(ROOTFS)/lib \
	  -Wl,--dynamic-linker=/lib/ld-linux-aarch64.so.1

$(BACKLIGHT_TARGET): drivers/mixpad_backlight/mixpad_backlight.o
	$(CC) $(CFLAGS) -o $@ $^ -lm \
	  $(ROOTFS)/lib/libc.so.6 $(LIBC_NONSHARED) \
	  $(ROOTFS)/lib/ld-linux-aarch64.so.1 \
	  -Wl,-rpath-link=$(ROOTFS)/lib \
	  -Wl,--dynamic-linker=/lib/ld-linux-aarch64.so.1

$(FB_TARGET): drivers/mixpad_drm_view/mixpad_fb.o
	$(CC) $(CFLAGS) -o $@ $^ \
	  $(ROOTFS)/lib/libc.so.6 $(LIBC_NONSHARED) \
	  $(ROOTFS)/lib/ld-linux-aarch64.so.1 \
	  -Wl,-rpath-link=$(ROOTFS)/lib \
	  -Wl,--dynamic-linker=/lib/ld-linux-aarch64.so.1

$(DRM_TARGET): drivers/mixpad_drm_view/mixpad_drm_view.o drivers/mixpad_drm_view/player.o drivers/mixpad_drm_view/embedded_images.o drivers/mixpad_drm_view/grab.o
	$(CC) $(CFLAGS) -o $@ $^ \
	  $(FULL_ROOTFS)/rom/usr/lib/libavformat.so \
	  $(FULL_ROOTFS)/rom/usr/lib/libavcodec.so \
	  $(FULL_ROOTFS)/rom/usr/lib/libavutil.so \
	  $(FULL_ROOTFS)/rom/usr/lib/libswscale.so \
	  $(FULL_ROOTFS)/rom/usr/lib/libswresample.so \
	  $(FULL_ROOTFS)/rom/usr/lib/libasound.so.2 \
	  $(FULL_ROOTFS)/rom/usr/lib/libdrm.so.2 \
	  $(FULL_ROOTFS)/lib/libdl.so.2 \
	  $(FULL_ROOTFS)/lib/libgcc_s.so.1 \
	  $(FULL_ROOTFS)/lib/libm.so.6 \
	  $(FULL_ROOTFS)/lib/libpthread.so.0 \
	  $(FULL_ROOTFS)/lib/libc.so.6 $(LIBC_NONSHARED) \
	  $(FULL_ROOTFS)/lib/ld-linux-aarch64.so.1 \
	  -Wl,-rpath-link=$(FULL_ROOTFS)/lib \
	  -Wl,-rpath-link=$(FULL_ROOTFS)/rom/usr/lib \
	  -Wl,--dynamic-linker=/lib/ld-linux-aarch64.so.1

drivers/mixpad_drm_view/mixpad_drm_view.o: drivers/mixpad_drm_view/mixpad_drm_view.c FORCE_COMPONENT_VERSION | update-tool
	$(CC) $(CFLAGS) -DMIXPAD_VERSION='"$(call COMPONENT_VERSION,mixpad_drm_view)"' $(HOSTINC) $(HOST_INC_FLAG) /usr/include/libdrm -c $< -o $@

drivers/mixpad_drm_view/grab.o: drivers/mixpad_drm_view/grab.c drivers/mixpad_drm_view/grab.h
	$(CC) $(CFLAGS) $(HOSTINC) $(HOST_INC_FLAG) /usr/include/libdrm -c $< -o $@

# The still images are built into the viewer (assets/screens/*.raw, included by the assembler).
SCREEN_IMAGES = $(addprefix ../assets/screens/,home_assistant_screen.raw recovery_screen.raw connecting_screen.raw connected_screen.raw pw_recovery_screen.raw)
drivers/mixpad_drm_view/embedded_images.o: drivers/mixpad_drm_view/embedded_images.c drivers/mixpad_drm_view/embedded_images.h $(SCREEN_IMAGES)
	$(CC) $(CFLAGS) -DSCREENS_DIR='"$(abspath ../assets/screens)"' -c $< -o $@

drivers/mixpad_drm_view/player.o: drivers/mixpad_drm_view/player.c
	$(CC) $(CFLAGS) $(HOST_INC_FLAG) /usr/include/ffmpeg4.4 $(HOSTINC) -c $< -o $@

$(BLE_IMPROV_TARGET): daemons/mixpad_ble_improv/mixpad_ble_improv.o
	$(CC) $(CFLAGS) -o $@ $^ \
	  $(ROOTFS)/rom/usr/lib/libgio-2.0.so \
	  $(ROOTFS)/rom/usr/lib/libgobject-2.0.so \
	  $(ROOTFS)/rom/usr/lib/libglib-2.0.so \
	  $(ROOTFS)/lib/libc.so.6 $(LIBC_NONSHARED) \
	  $(ROOTFS)/lib/ld-linux-aarch64.so.1 \
	  -Wl,-rpath-link=$(ROOTFS)/lib \
	  -Wl,-rpath-link=$(ROOTFS)/rom/usr/lib \
	  -Wl,--dynamic-linker=/lib/ld-linux-aarch64.so.1

daemons/mixpad_ble_improv/mixpad_ble_improv.o: daemons/mixpad_ble_improv/mixpad_ble_improv.c daemons/mixpad_network_config.h FORCE_COMPONENT_VERSION | update-tool
	$(CC) $(CFLAGS) -DMIXPAD_VERSION='"$(call COMPONENT_VERSION,mixpad_ble_improv)"' $(HOSTINC) $(HOST_INC_FLAG) /usr/include/glib-2.0 $(HOST_INC_FLAG) $(GLIB_ARCH_INC) -c $< -o $@

daemons/mixpad_portal/mixpad_portal.o: daemons/mixpad_portal/mixpad_portal.c daemons/mixpad_network_config.h FORCE_COMPONENT_VERSION | update-tool
	$(CC) $(CFLAGS) -DMIXPAD_VERSION='"$(call COMPONENT_VERSION,mixpad_portal)"' -c $< -o $@

$(PORTAL_TARGET): daemons/mixpad_portal/mixpad_portal.o
	$(CC) $(CFLAGS) -o $@ $^ \
	  $(ROOTFS)/lib/libc.so.6 $(LIBC_NONSHARED) \
	  $(ROOTFS)/lib/ld-linux-aarch64.so.1 \
	  -Wl,-rpath-link=$(ROOTFS)/lib \
	  -Wl,--dynamic-linker=/lib/ld-linux-aarch64.so.1

recovery/mixpad_recovery_lcd.o: recovery/mixpad_recovery_lcd.c recovery/boot_gate.h FORCE_COMPONENT_VERSION
	$(CC) $(CFLAGS) -idirafter /usr/include -idirafter /usr/include/libdrm -DMIXPAD_VERSION='"$(UPDATE_VERSION)+g$(UPDATE_GIT_HASH)$(if $(strip $(UPDATE_DIRTY_FLAG)),.dirty,)"' -c $< -o $@

recovery/boot_gate.o: recovery/boot_gate.c recovery/boot_gate.h
	$(CC) $(CFLAGS) -c $< -o $@

$(RECOVERY_LCD_TARGET): recovery/mixpad_recovery_lcd.o recovery/boot_gate.o
	$(CC) $(CFLAGS) -s -o $@ $^ \
	  $(ROOTFS)/rom/usr/lib/libdrm.so.2 \
	  $(ROOTFS)/lib/libc.so.6 $(LIBC_NONSHARED) \
	  $(ROOTFS)/lib/ld-linux-aarch64.so.1 \
	  -Wl,-rpath-link=$(ROOTFS)/lib \
	  -Wl,-rpath-link=$(ROOTFS)/rom/usr/lib \
	  -Wl,--dynamic-linker=/lib/ld-linux-aarch64.so.1

recovery/sha256.o: recovery/sha256.c recovery/sha256.h
	$(CC) $(CFLAGS) -c $< -o $@

recovery/pkg_stream.o: recovery/pkg_stream.c recovery/pkg_stream.h recovery/sha256.h
	$(CC) $(CFLAGS) -idirafter /usr/include -c $< -o $@

recovery/mixpad_updater.o: recovery/mixpad_updater.c recovery/backup.h recovery/boot_guard.h recovery/pkg_stream.h recovery/sha256.h FORCE_COMPONENT_VERSION
	$(CC) $(CFLAGS) -DMIXPAD_VERSION='"$(UPDATE_VERSION)+g$(UPDATE_GIT_HASH)$(if $(strip $(UPDATE_DIRTY_FLAG)),.dirty,)"' -c $< -o $@

recovery/backup.o: recovery/backup.c recovery/backup.h recovery/boot_guard.h recovery/pkg_stream.h recovery/sha256.h FORCE_COMPONENT_VERSION
	$(CC) $(CFLAGS) -idirafter /usr/include -DMIXPAD_VERSION='"$(UPDATE_VERSION)+g$(UPDATE_GIT_HASH)$(if $(strip $(UPDATE_DIRTY_FLAG)),.dirty,)"' -c $< -o $@

recovery/boot_guard.o: recovery/boot_guard.c recovery/boot_guard.h recovery/sha256.h FORCE_COMPONENT_VERSION
	$(CC) $(CFLAGS) -idirafter /usr/include -DMIXPAD_VERSION='"$(UPDATE_VERSION)+g$(UPDATE_GIT_HASH)$(if $(strip $(UPDATE_DIRTY_FLAG)),.dirty,)"' -c $< -o $@

$(RECOVERY_UPDATER_TARGET): recovery/mixpad_updater.o recovery/boot_guard.o recovery/backup.o recovery/pkg_stream.o recovery/sha256.o
	$(CC) $(CFLAGS) -s -o $@ $^ \
	  $(ROOTFS)/rom/usr/lib/libz.so.1 \
	  $(ROOTFS)/lib/libc.so.6 $(LIBC_NONSHARED) \
	  $(ROOTFS)/lib/ld-linux-aarch64.so.1 \
	  -Wl,-rpath-link=$(ROOTFS)/lib \
	  -Wl,-rpath-link=$(ROOTFS)/rom/usr/lib \
	  -Wl,--dynamic-linker=/lib/ld-linux-aarch64.so.1

recovery/mixpad_recovery_web.o: recovery/mixpad_recovery_web.c recovery/pkg_stream.h recovery/sha256.h FORCE_COMPONENT_VERSION
	$(CC) $(CFLAGS) -DMIXPAD_VERSION='"$(UPDATE_VERSION)+g$(UPDATE_GIT_HASH)$(if $(strip $(UPDATE_DIRTY_FLAG)),.dirty,)"' -c $< -o $@

$(RECOVERY_WEB_TARGET): recovery/mixpad_recovery_web.o recovery/pkg_stream.o recovery/sha256.o
	$(CC) $(CFLAGS) -s -o $@ $^ \
	  $(ROOTFS)/rom/usr/lib/libz.so.1 \
	  $(ROOTFS)/lib/libc.so.6 $(LIBC_NONSHARED) \
	  $(ROOTFS)/lib/ld-linux-aarch64.so.1 \
	  -Wl,-rpath-link=$(ROOTFS)/lib \
	  -Wl,-rpath-link=$(ROOTFS)/rom/usr/lib \
	  -Wl,--dynamic-linker=/lib/ld-linux-aarch64.so.1

recovery: $(RECOVERY)

# Flutter UI (AOT libapp.so only via flutter_assemble)
FLUTTER_ELINUX = $(abspath ../tools/flutter-elinux/bin/flutter-elinux)
FLUTTER_DIR = ui/mixpad_flutter_gui
FLUTTER_BUILD_DIR = $(abspath ../build/flutter_gui)
FLUTTER_EPHEMERAL_DIR = $(FLUTTER_DIR)/elinux/flutter/ephemeral
FLUTTER_DEFAULT_APP_SO = $(FLUTTER_EPHEMERAL_DIR)/libapp.so
FLUTTER_APP_SO ?= $(wildcard $(FLUTTER_DEFAULT_APP_SO))

# Compiles the Dart code into libapp.so and nothing else. flutter-elinux compiles the Dart code
# first and writes ephemeral/libapp.so, then builds the native runner. The runner cannot link
# against the device sysroot with the host toolchain, and it is not used from here, so
# MIXPAD_FLUTTER_APP_SO_ONLY=1 leaves it out (see elinux/CMakeLists.txt). The build therefore
# succeeds, and a real failure (a Dart compile error) fails make. It is skipped when libapp.so is
# newer than every Dart source and pubspec.yaml.
#
# By default the whole flutter-elinux build, native runner included, runs in the build container
# (docker/), so it does not depend on the host's compiler or libraries. FLUTTER_DOCKER=0 uses the
# host toolchain instead, which can only build libapp.so (see MIXPAD_FLUTTER_APP_SO_ONLY).
FLUTTER_DOCKER ?= 1
ifneq ($(MIXPAD_IN_CONTAINER),)
FLUTTER_BUILD_CMD = $(abspath ../docker/run.sh) app-so
else ifeq ($(FLUTTER_DOCKER),1)
FLUTTER_BUILD_CMD = $(abspath ../scripts/build.sh) flutter
else
FLUTTER_BUILD_CMD = cd $(FLUTTER_DIR) && MIXPAD_FLUTTER_APP_SO_ONLY=1 $(FLUTTER_ELINUX) build elinux --target-arch=arm64 --release
endif

# What the Flutter stack is built from, beyond our Dart and runner sources: the SDK's engine revision (so swapping the
# SDK, as when rolling back to Flutter 3.0.4, rebuilds), the pins in docker/run.sh, the backend patches and the runner's
# CMake file. The hash of these is kept next to the staged binaries; when it differs, `make flutter` rebuilds the whole
# stack. Without it, a libapp.so built for one Flutter version could be reused with another version's engine.
FLUTTER_STAMP = $(FLUTTER_BUILD_DIR)/.stack-stamp
flutter_stamp_value = $$( { cat ../tools/flutter-elinux/bin/internal/engine.version 2>/dev/null; \
	grep -h '^FLUTTER_.*_COMMIT=' ../docker/run.sh; \
	cat $(FLUTTER_DIR)/elinux/backend/patches/*.patch $(FLUTTER_DIR)/elinux/CMakeLists.txt; } | sha256sum | cut -d' ' -f1 )

flutter:
	@stamp="$(flutter_stamp_value)"; \
	if [ ! -f "$(FLUTTER_DEFAULT_APP_SO)" ] || [ ! -f "$(FLUTTER_BUILD_DIR)/mixpad_gui" ] || \
		[ "$$(cat $(FLUTTER_STAMP) 2>/dev/null)" != "$$stamp" ] || \
		[ -n "$$(find $(FLUTTER_DIR)/lib $(FLUTTER_DIR)/elinux/runner $(FLUTTER_DIR)/pubspec.yaml -newer "$(FLUTTER_DEFAULT_APP_SO)" 2>/dev/null | head -n 1)" ]; then \
		($(FLUTTER_BUILD_CMD)) || exit 1; \
		mkdir -p $(FLUTTER_BUILD_DIR); echo "$$stamp" > $(FLUTTER_STAMP); \
		rm -rf $(FLUTTER_DIR)/build; \
	fi

# Go D-Bus Daemons & Controller
GO_BUILD_DIR = $(abspath ../build/arm64)
GO_SRCS_DIR = $(abspath go/mixpad)
UPDATE_TOOL = $(abspath ../build/mixpad-update)
UPDATE_BUILD_DIR = $(abspath ../build/update)
# Where the archive and its release descriptor are written, relative to the repo root.
UPDATE_OUT_DIR ?= build/update
UPDATE_PROFILE ?= full
UPDATE_VERSION ?= dev
UPDATE_COMPONENTS ?=
UPDATE_GIT_HASH := $(shell git rev-parse --short=12 HEAD)
UPDATE_DIRTY_FLAG := $(shell if [ -n "$$(git status --porcelain --untracked-files=normal)" ]; then printf '%s' '--dirty'; fi)
UPDATE_BUILD_FLAGS = --git-hash "$(UPDATE_GIT_HASH)" $(UPDATE_DIRTY_FLAG)
COMPONENT_VERSION = $(shell $(UPDATE_TOOL) component-version --spec "$(abspath ../deploy/package.json)" --component "$(1)" --git-hash "$(UPDATE_GIT_HASH)" $(UPDATE_DIRTY_FLAG))
GO_VERSION_LDFLAGS = -s -w -X mixpad/internal/buildinfo.Version=$(call COMPONENT_VERSION,$(1))
comma := ,
UPDATE_COMPONENT_LIST = $(subst $(comma), ,$(UPDATE_COMPONENTS))
UPDATE_NATIVE_TARGETS = $(if $(strip $(UPDATE_COMPONENTS)),\
    $(if $(filter mixpad_ble_improv,$(UPDATE_COMPONENT_LIST)),$(BLE_IMPROV_TARGET)) \
    $(if $(filter mixpad_btn_daemon,$(UPDATE_COMPONENT_LIST)),$(BTN_TARGET)) \
    $(if $(filter mixpad_portal,$(UPDATE_COMPONENT_LIST)),$(PORTAL_TARGET)) \
    $(if $(filter mixpad_drm_view,$(UPDATE_COMPONENT_LIST)),$(DRM_TARGET)) \
    $(if $(filter mixpad_recovery_lcd,$(UPDATE_COMPONENT_LIST)),$(RECOVERY_LCD_TARGET)) \
    $(if $(filter mixpad_updater,$(UPDATE_COMPONENT_LIST)),$(RECOVERY_UPDATER_TARGET)) \
    $(if $(filter mixpad_recovery_web,$(UPDATE_COMPONENT_LIST)),$(RECOVERY_WEB_TARGET)),\
    $(if $(filter full,$(UPDATE_PROFILE)),$(BLE_IMPROV_TARGET) $(BTN_TARGET) $(PORTAL_TARGET) $(DRM_TARGET) $(RECOVERY)))

GO_COMPONENTS = mixpad_configd mixpad_dimmerd mixpad_buttond mixpad_dimmer_coordinator mixpad_energyd \
    mixpad_webd mixpad_dimmer mixpad_thermald mixpad_uid mixpad_btd mixpad_voiced
GO_TARGETS = $(addprefix go-,$(GO_COMPONENTS))

# btproxy, the Bluetooth proxy: our fork in the go/btproxy submodule, which knows how to build itself
# (Makefile.mixpad there, from its vendored modules). docs/architecture/ha_bluetooth_proxy_design.md §4.4.
BTPROXY_DIR = $(abspath go/btproxy)
BTPROXY_TARGET = $(GO_BUILD_DIR)/btproxy

go: $(GO_TARGETS) btproxy

btproxy:
	@test -f $(BTPROXY_DIR)/Makefile.mixpad || { echo "go/btproxy is empty: run git submodule update --init src/go/btproxy" >&2; exit 1; }
	$(MAKE) -C $(BTPROXY_DIR) -f Makefile.mixpad build OUT=$(BTPROXY_TARGET)

go-%: update-tool
	mkdir -p $(GO_BUILD_DIR)
	cd $(GO_SRCS_DIR) && export GOFLAGS=-mod=mod GOPROXY=off GOSUMDB=off && CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -ldflags="$(call GO_VERSION_LDFLAGS,$*)" -o $(GO_BUILD_DIR)/$* ./cmd/$*

# build-<component> builds one component of deploy/package.json (the shell scripts need no build).
$(addprefix build-,$(GO_COMPONENTS)): build-%: go-%
build-mixpad_ble_improv: $(BLE_IMPROV_TARGET)
build-mixpad_btn_daemon: $(BTN_TARGET)
build-mixpad_portal: $(PORTAL_TARGET)
build-mixpad_drm_view: $(DRM_TARGET)
build-mixpad_updater: $(RECOVERY_UPDATER_TARGET)
build-mixpad_recovery_web: $(RECOVERY_WEB_TARGET)
build-mixpad_recovery_lcd: $(RECOVERY_LCD_TARGET)
build-mixpad_flutter_gui: flutter
build-btproxy: btproxy

update-tool:
	mkdir -p $(dir $(UPDATE_TOOL))
	cd $(GO_SRCS_DIR) && export GOFLAGS=-mod=mod GOPROXY=off GOSUMDB=off && CGO_ENABLED=0 go build -o $(UPDATE_TOOL) ./cmd/mixpad_update

update-package: go update-tool $(UPDATE_NATIVE_TARGETS)
	@mkdir -p $(UPDATE_BUILD_DIR) ../$(UPDATE_OUT_DIR)
	@printf 'release=%s\ncommit=%s%s\n' '$(UPDATE_VERSION)' '$(UPDATE_GIT_HASH)' '$(if $(strip $(UPDATE_DIRTY_FLAG)),-dirty,)' > $(UPDATE_BUILD_DIR)/release_stamp
	@app_so="$(FLUTTER_APP_SO)"; \
	if [ -z "$$app_so" ] && [ -f "$(FLUTTER_DEFAULT_APP_SO)" ]; then \
		app_so="$(FLUTTER_DEFAULT_APP_SO)"; \
	fi; \
	if [ -n "$$app_so" ]; then \
		test -f "$$app_so" || { echo "Flutter app artifact not found: $$app_so" >&2; exit 1; }; \
		cp "$$app_so" $(UPDATE_BUILD_DIR)/mixpad_flutter_gui_libapp.so; \
	fi
	@if [ -f "$(FLUTTER_BUILD_DIR)/mixpad_gui" ]; then \
		cp "$(FLUTTER_BUILD_DIR)/mixpad_gui" $(UPDATE_BUILD_DIR)/mixpad_flutter_runner; \
		cp "$(FLUTTER_BUILD_DIR)/libflutter_engine.so" $(UPDATE_BUILD_DIR)/mixpad_flutter_engine.so; \
		cp "$(FLUTTER_BUILD_DIR)/libflutter_elinux_gbm.so" $(UPDATE_BUILD_DIR)/mixpad_flutter_backend.so; \
		cp "$(FLUTTER_BUILD_DIR)/data/icudtl.dat" $(UPDATE_BUILD_DIR)/mixpad_flutter_icu.dat; \
		cp "$(FLUTTER_BUILD_DIR)/data/flutter_assets/fonts/MaterialIcons-Regular.otf" $(UPDATE_BUILD_DIR)/mixpad_flutter_icons.otf; \
		cp "$(FLUTTER_BUILD_DIR)/data/flutter_assets/FontManifest.json" $(UPDATE_BUILD_DIR)/mixpad_flutter_font_manifest.json; \
		cp "$(FLUTTER_BUILD_DIR)/data/flutter_assets/AssetManifest.bin" $(UPDATE_BUILD_DIR)/mixpad_flutter_asset_manifest.bin; \
		cp "$(FLUTTER_BUILD_DIR)/data/flutter_assets/NOTICES.Z" $(UPDATE_BUILD_DIR)/mixpad_flutter_notices.z; \
		cp "$(FLUTTER_BUILD_DIR)/data/flutter_assets/shaders/ink_sparkle.frag" $(UPDATE_BUILD_DIR)/mixpad_flutter_shader_ink_sparkle.frag; \
	fi
	@components="$(UPDATE_COMPONENTS)"; \
	case ",$$components," in *,mixpad_flutter_gui,*) \
		test -f $(UPDATE_BUILD_DIR)/mixpad_flutter_gui_libapp.so || { echo "Run 'make flutter' or set FLUTTER_APP_SO to the built Flutter app.so artifact" >&2; exit 1; } ;; \
	esac; \
	if [ -z "$$components" ] && [ ! -f $(UPDATE_BUILD_DIR)/mixpad_flutter_gui_libapp.so ]; then \
		if [ "$(UPDATE_PROFILE)" = "ui" ]; then \
			components="mixpad_webd"; \
		else \
			components="mixpad_configd,mixpad_dimmerd,mixpad_buttond,mixpad_dimmer_coordinator,mixpad_energyd,mixpad_webd,mixpad_dimmer,mixpad_thermald,mixpad_uid,mixpad_btd,mixpad_voiced,btproxy,mixpad_ble_improv,mixpad_btn_daemon,mixpad_portal,system_init,user_services,wifi_failover,mixpad_updater,mixpad_recovery_web,mixpad_recovery_lcd"; \
		fi; \
		echo "Note: FLUTTER_APP_SO not set; building $(UPDATE_PROFILE) package without mixpad_flutter_gui"; \
	fi; \
	cd .. && ./build/mixpad-update package --spec deploy/package.json --profile "$(UPDATE_PROFILE)" --out "$(UPDATE_OUT_DIR)/mixpad-update.tar.gz" --version "$(UPDATE_VERSION)" $${components:+--components "$$components"} $(UPDATE_BUILD_FLAGS)

deploy: update-package
	@test -n "$(DEVICE)" || { echo "Set DEVICE, e.g. DEVICE=root@192.0.2.10" >&2; exit 1; }
	../deploy/push.sh "$(DEVICE)" ../$(UPDATE_OUT_DIR)/mixpad-update.tar.gz

clean:
	rm -f $(OBJS_EMBER) $(OBJS_ORBDIMMER) $(LIB_EMBER) $(LIB_ORBDIMMER)
	rm -f drivers/*/*.o daemons/*/*.o recovery/*.o
	rm -f $(DRIVERS_CORE) $(DRIVERS_FULL) $(DAEMONS) $(RECOVERY)
	rm -f $(GO_BUILD_DIR)/mixpad_configd $(GO_BUILD_DIR)/mixpad_dimmerd $(GO_BUILD_DIR)/mixpad_buttond $(GO_BUILD_DIR)/mixpad_dimmer_coordinator $(GO_BUILD_DIR)/mixpad_energyd $(GO_BUILD_DIR)/mixpad_webd $(GO_BUILD_DIR)/mixpad_dimmer $(GO_BUILD_DIR)/mixpad_thermald $(GO_BUILD_DIR)/mixpad_uid $(GO_BUILD_DIR)/mixpad_btd $(GO_BUILD_DIR)/mixpad_voiced $(GO_BUILD_DIR)/mixpad_update $(BTPROXY_TARGET)
	rm -f $(UPDATE_TOOL)
	rm -rf $(FLUTTER_BUILD_DIR) $(UPDATE_BUILD_DIR)
	rm -rf $(FLUTTER_DIR)/build $(FLUTTER_DIR)/.dart_tool $(FLUTTER_DIR)/elinux/flutter/ephemeral

# One path per line: what this Makefile generates (scripts/clean.sh deletes the untracked ones).
print-generated:
	@printf '%s\n' $(abspath $(OBJS_EMBER) $(OBJS_ORBDIMMER) $(LIB_EMBER) $(LIB_ORBDIMMER) $(DRIVERS_CORE) $(DRIVERS_FULL) $(DAEMONS) $(RECOVERY)) \
	    $(UPDATE_TOOL) $(addprefix $(GO_BUILD_DIR)/,$(GO_COMPONENTS)) $(GO_BUILD_DIR)/mixpad_update $(BTPROXY_TARGET)

FORCE_COMPONENT_VERSION:

.PHONY: all daemons clean print-generated flutter go btproxy build-btproxy update-tool update-package deploy recovery FORCE_COMPONENT_VERSION