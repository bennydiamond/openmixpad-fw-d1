#!/bin/sh
# shellcheck disable=SC1007  # `CDPATH= cd` is the intended idiom
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)

usage() {
    cat <<EOF
Usage: $0 [--build|-b] [--no-restart|-n] DEVICE COMPONENT [COMPONENT ...]

Fast development deploy: pushes freshly compiled binaries or service scripts
over scp and restarts only the affected service(s) on the MixPad D1.
(Use deploy/push.sh with build/update/mixpad-update.tar.gz for release packages.)

Components:
  Go daemons:   mixpad_webd mixpad_dimmerd mixpad_buttond
                mixpad_dimmer_coordinator mixpad_configd mixpad_energyd
                mixpad_uid mixpad_thermald mixpad_dimmer
  Bluetooth:    mixpad_btd btproxy (btproxy restarts mixpad_btd, which runs it)
  Native bins:  mixpad_portal mixpad_ble_improv mixpad_btn_daemon mixpad_drm_view (the still-image viewer, with
                its images built in)
  Scripts:      system_init user_services wifi_failover
  Recovery:     mixpad_updater mixpad_recovery_web mixpad_recovery_lcd
  D-Bus policy: dbus_policy (services/dbus/org.mixpad.conf to /oem/dbus and /etc; the bus reloads it)
  SSH at boot:  remote_access (services/S50dropbear to /oem/init.d; system_init.sh installs it in /etc at the next boot)
  UI bundle:    mixpad_flutter_gui (or libapp.so; uses FLUTTER_APP_SO)
  Shortcuts:    ui (mixpad_webd + FLUTTER_APP_SO if set)
                go (all Go daemons, mixpad_btd and btproxy)
                all (all Go, native, scripts, recovery + FLUTTER_APP_SO if set)

Environment:
  SSH_IDENTITY_FILE   Optional path to SSH private key
  CC                  Cross-compiler for --build (default: aarch64-linux-gnu-gcc)
  FLUTTER_APP_SO      Path to compiled libapp.so for mixpad_flutter_gui/libapp.so
EOF
}

DO_BUILD=0
DO_RESTART=1

while [ "$#" -gt 0 ]; do
    case "$1" in
        --build|-b) DO_BUILD=1; shift ;;
        --no-restart|-n) DO_RESTART=0; shift ;;
        --help|-h) usage; exit 0 ;;
        --) shift; break ;;
        -*) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
        *) break ;;
    esac
done

if [ "$#" -lt 2 ]; then
    usage >&2
    exit 2
fi

DEVICE=$1
shift

CC_BIN=${CC:-aarch64-linux-gnu-gcc}

ssh_cmd() {
    if [ -n "${SSH_IDENTITY_FILE:-}" ]; then
        ssh -o ForwardX11=no -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -i "$SSH_IDENTITY_FILE" "$@"
    else
        ssh -o ForwardX11=no -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 "$@"
    fi
}

scp_cmd() {
    if [ -n "${SSH_IDENTITY_FILE:-}" ]; then
        scp -o ForwardX11=no -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -q -i "$SSH_IDENTITY_FILE" "$@"
    else
        scp -o ForwardX11=no -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -q "$@"
    fi
}

EXPANDED=""
add_comp() {
    case " $EXPANDED " in
        *" $1 "*) ;;
        *) EXPANDED="${EXPANDED:+$EXPANDED }$1" ;;
    esac
}

# Our own Flutter runner, the two libraries it loads, and the data it reads (the ICU data and the assets of the build; see
# docs/architecture/own_flutter_runner_plan.md).
add_flutter_runner() {
    add_comp mixpad_flutter_runner
    add_comp mixpad_flutter_engine
    add_comp mixpad_flutter_backend
    add_comp mixpad_flutter_icu
    add_comp mixpad_flutter_icons
    add_comp mixpad_flutter_font_manifest
    add_comp mixpad_flutter_asset_manifest
    add_comp mixpad_flutter_notices
    add_comp mixpad_flutter_shader_ink_sparkle
}

for arg in "$@"; do
    case "$arg" in
        ui)
            add_comp mixpad_webd
            if [ -n "${FLUTTER_APP_SO:-}" ]; then
                add_comp mixpad_flutter_gui
                add_flutter_runner
            fi
            ;;
        voice)
            add_comp mixpad_voiced
            add_comp mixpad_wakeword
            add_comp mixpad_mic_stream
            add_comp wakeword_model
            ;;
        go)
            for c in mixpad_configd mixpad_dimmerd mixpad_buttond mixpad_dimmer_coordinator \
                     mixpad_energyd mixpad_webd mixpad_dimmer mixpad_thermald mixpad_uid \
                     mixpad_btd mixpad_voiced btproxy thermal_supervisor proc_limits; do
                add_comp "$c"
            done
            ;;
        thermal_supervisor)
            # The script is only read when it starts: the daemon is restarted with it.
            add_comp thermal_supervisor
            add_comp mixpad_thermald
            ;;
        all)
            for c in mixpad_configd mixpad_dimmerd mixpad_buttond mixpad_dimmer_coordinator \
                     mixpad_energyd mixpad_webd mixpad_dimmer mixpad_thermald mixpad_uid \
                     mixpad_btd btproxy mixpad_portal mixpad_ble_improv mixpad_btn_daemon \
                     mixpad_drm_view \
                     system_init user_services wifi_failover thermal_supervisor proc_limits \
                     mixpad_updater mixpad_recovery_web mixpad_recovery_lcd; do
                add_comp "$c"
            done
            if [ -n "${FLUTTER_APP_SO:-}" ]; then
                add_comp mixpad_flutter_gui
                add_flutter_runner
            fi
            ;;
        btproxy)
            # mixpad_btd runs btproxy: it is restarted with it.
            add_comp btproxy
            add_comp mixpad_btd
            ;;
        libapp.so)
            add_comp mixpad_flutter_gui
            ;;
        flutter)
            add_comp mixpad_flutter_gui
            add_flutter_runner
            ;;
        *)
            add_comp "$arg"
            ;;
    esac
done

if [ "$DO_BUILD" -eq 1 ]; then
    NEED_GO=0
    NEED_DAEMONS=0
    NEED_DRM=0
    NEED_AUDIO=0
    NEED_WAKEWORD=0
    NEED_RECOVERY=0
    for c in $EXPANDED; do
        case "$c" in
            mixpad_configd|mixpad_dimmerd|mixpad_buttond|mixpad_dimmer_coordinator|\
            mixpad_energyd|mixpad_webd|mixpad_dimmer|mixpad_thermald|mixpad_uid|mixpad_btd|mixpad_voiced|btproxy)
                NEED_GO=1 ;;
            mixpad_portal|mixpad_ble_improv|mixpad_btn_daemon)
                NEED_DAEMONS=1 ;;
            mixpad_drm_view)
                NEED_DRM=1 ;;
            mixpad_mic_stream)
                NEED_AUDIO=1 ;;
            mixpad_wakeword)
                NEED_WAKEWORD=1 ;;
            mixpad_updater|mixpad_recovery_web|mixpad_recovery_lcd)
                NEED_RECOVERY=1 ;;
        esac
    done
    # Built in the build container (scripts/build.sh) unless BUILD_IN_DOCKER=0.
    build_make() {
        if [ -n "${MIXPAD_IN_CONTAINER:-}" ]; then
            "$REPO_ROOT/docker/run.sh" make "$1"
        elif [ "${BUILD_IN_DOCKER:-1}" = 1 ]; then
            "$REPO_ROOT/scripts/build.sh" "$1"
        else
            make -C "$REPO_ROOT/src" "$1" CC="$CC_BIN"
        fi
    }
    [ "$NEED_GO" -eq 1 ] && build_make go
    [ "$NEED_DAEMONS" -eq 1 ] && build_make daemons
    [ "$NEED_AUDIO" -eq 1 ] && build_make audio
    [ "$NEED_WAKEWORD" -eq 1 ] && build_make wakeword
    # scripts/build.sh takes the component, make the build- target.
    if [ "$NEED_DRM" -eq 1 ]; then
        if [ -n "${MIXPAD_IN_CONTAINER:-}" ] || [ "${BUILD_IN_DOCKER:-1}" != 1 ]; then
            build_make build-mixpad_drm_view
        else
            build_make mixpad_drm_view
        fi
    fi
    [ "$NEED_RECOVERY" -eq 1 ] && build_make recovery
fi

STAGE_LIST=""
SCP_SOURCES=""

for c in $EXPANDED; do
    src_path=""
    dst_path=""
    mode="755"
    case "$c" in
        mixpad_configd|mixpad_dimmerd|mixpad_buttond|mixpad_dimmer_coordinator|\
        mixpad_energyd|mixpad_webd|mixpad_dimmer|mixpad_thermald|mixpad_uid)
            src_path="$REPO_ROOT/build/arm64/$c"
            dst_path="/oem/$c"
            ;;
        mixpad_btd|mixpad_voiced|mixpad_wakeword|btproxy)
            src_path="$REPO_ROOT/build/arm64/$c"
            dst_path="/oem/$c"
            ;;
        mixpad_mic_stream)
            src_path="$REPO_ROOT/src/drivers/mixpad_audio/mixpad_mic_stream"
            dst_path="/oem/mixpad_mic_stream"
            ;;
        wakeword_model)
            src_path="$REPO_ROOT/assets/wakewords/okay_nabu.tflite"
            dst_path="/oem/wakewords/okay_nabu.tflite"
            mode="644"
            ;;
        dbus_policy)
            # Shipped in /oem like an update package does; copied to /etc below, as system_init.sh does at boot.
            src_path="$REPO_ROOT/services/dbus/org.mixpad.conf"
            dst_path="/oem/dbus/org.mixpad.conf"
            mode="644"
            ;;
        remote_access)
            # Only shipped in /oem: installing it restarts SSH, which would cut this push short.
            src_path="$REPO_ROOT/services/S50dropbear"
            dst_path="/oem/init.d/S50dropbear"
            ;;
        mixpad_portal|mixpad_ble_improv|mixpad_btn_daemon)
            src_path="$REPO_ROOT/src/daemons/$c/$c"
            dst_path="/oem/$c"
            ;;
        mixpad_drm_view)
            # A running viewer keeps its old image of the file until it exits: no restart needed.
            src_path="$REPO_ROOT/src/drivers/mixpad_drm_view/mixpad_drm_view"
            dst_path="/oem/mixpad_drm_view"
            ;;
        system_init|user_services|wifi_failover|thermal_supervisor|proc_limits)
            src_path="$REPO_ROOT/services/$c.sh"
            dst_path="/oem/$c.sh"
            ;;
        mixpad_updater|mixpad_recovery_web|mixpad_recovery_lcd)
            src_path="$REPO_ROOT/src/recovery/$c"
            dst_path="/orb_data/recovery/$c"
            ;;
        mixpad_flutter_gui)
            src_path="${FLUTTER_APP_SO:-$REPO_ROOT/build/update/mixpad_flutter_gui_libapp.so}"
            dst_path="/userdata/flutter_gui/bundle/lib/libapp.so"
            mode="644"
            ;;
        mixpad_flutter_runner)
            src_path="$REPO_ROOT/build/flutter_gui/mixpad_gui"
            dst_path="/userdata/flutter_gui/mixpad_gui"
            ;;
        mixpad_flutter_engine)
            src_path="$REPO_ROOT/build/flutter_gui/libflutter_engine.so"
            dst_path="/userdata/flutter_gui/bundle/lib/libflutter_engine.so"
            mode="644"
            ;;
        mixpad_flutter_backend)
            src_path="$REPO_ROOT/build/flutter_gui/libflutter_elinux_gbm.so"
            dst_path="/userdata/flutter_gui/bundle/lib/libflutter_elinux_gbm.so"
            mode="644"
            ;;
        mixpad_flutter_icu)
            src_path="$REPO_ROOT/build/flutter_gui/data/icudtl.dat"
            dst_path="/userdata/flutter_gui/bundle/data/icudtl.dat"
            mode="644"
            ;;
        mixpad_flutter_icons)
            src_path="$REPO_ROOT/build/flutter_gui/data/flutter_assets/fonts/MaterialIcons-Regular.otf"
            dst_path="/userdata/flutter_gui/bundle/data/flutter_assets/fonts/MaterialIcons-Regular.otf"
            mode="644"
            ;;
        mixpad_flutter_font_manifest)
            src_path="$REPO_ROOT/build/flutter_gui/data/flutter_assets/FontManifest.json"
            dst_path="/userdata/flutter_gui/bundle/data/flutter_assets/FontManifest.json"
            mode="644"
            ;;
        mixpad_flutter_asset_manifest)
            src_path="$REPO_ROOT/build/flutter_gui/data/flutter_assets/AssetManifest.bin"
            dst_path="/userdata/flutter_gui/bundle/data/flutter_assets/AssetManifest.bin"
            mode="644"
            ;;
        mixpad_flutter_notices)
            src_path="$REPO_ROOT/build/flutter_gui/data/flutter_assets/NOTICES.Z"
            dst_path="/userdata/flutter_gui/bundle/data/flutter_assets/NOTICES.Z"
            mode="644"
            ;;
        mixpad_flutter_shader_ink_sparkle)
            src_path="$REPO_ROOT/build/flutter_gui/data/flutter_assets/shaders/ink_sparkle.frag"
            dst_path="/userdata/flutter_gui/bundle/data/flutter_assets/shaders/ink_sparkle.frag"
            mode="644"
            ;;
        *)
            echo "Unknown component: $c" >&2
            exit 2
            ;;
    esac

    if [ ! -f "$src_path" ]; then
        echo "Artifact missing for '$c': $src_path (pass --build or build first)" >&2
        exit 1
    fi

    SCP_SOURCES="$SCP_SOURCES $src_path"
    STAGE_LIST="${STAGE_LIST}${c}|$(basename "$src_path")|${dst_path}|${mode}
"
done

REMOTE_STAGE="/tmp/devpush-$$"
# Single scp transfer after creating staging dir; spaces in $SCP_SOURCES are safe for repo paths.
ssh_cmd "$DEVICE" "mkdir -p '$REMOTE_STAGE'"
# shellcheck disable=SC2086
scp_cmd $SCP_SOURCES "$DEVICE:$REMOTE_STAGE/"

{
cat <<EOF
set -eu
STAGE='$REMOTE_STAGE'
RESTART='$DO_RESTART'
NEED_OEM_RW=0
cleanup() {
    rm -rf "\$STAGE"
    rm -f /tmp/update_active.pid
}
trap cleanup EXIT

ITEMS=\$(cat <<'__ITEMS__'
${STAGE_LIST}__ITEMS__
)
EOF
cat <<'EOF'
if [ "$RESTART" -eq 1 ]; then
    # The SSH session runs at nice -15 and `nice -n` adds to the inherited value, so the launches below need a shell at 0,
    # as at boot. BusyBox renice sets the value when given without -n.
    renice 0 -p $$ >/dev/null
    printf '%s\n' "$$" > /tmp/update_active.pid
fi

# /oem is read-only in normal operation; remember that, so it can be put back at the end.
OEM_WAS_RO=0
case "$(grep ' /oem ' /proc/mounts)" in *' ro,'*) OEM_WAS_RO=1 ;; esac

printf '%s\n' "$ITEMS" | while IFS='|' read -r comp base dst mode; do
    [ -n "$comp" ] || continue
    case "$dst" in
        /oem/*) mount -o remount,rw /oem 2>/dev/null || true; break ;;
    esac
done

# /etc lives on the overlay, whose backing /overlay is read-only in normal operation.
OVERLAY_WAS_RO=0
case "$ITEMS" in
    *'dbus_policy|'*)
        case "$(grep ' /overlay ' /proc/mounts)" in *' ro,'*) OVERLAY_WAS_RO=1 ;; esac
        mount -o remount,rw /overlay 2>/dev/null || true
        ;;
esac

if [ "$RESTART" -eq 1 ]; then
    printf '%s\n' "$ITEMS" | while IFS='|' read -r comp base dst mode; do
        [ -n "$comp" ] || continue
        case "$comp" in
            mixpad_webd)
                killall mixpad_recovery_web mixpad_webd 2>/dev/null || true
                ;;
            mixpad_configd|mixpad_dimmerd|mixpad_dimmer_coordinator|mixpad_buttond|\
            mixpad_energyd|mixpad_uid)
                killall "$comp" 2>/dev/null || true
                ;;
            mixpad_thermald)
                killall thermal_supervisor.sh mixpad_thermald 2>/dev/null || true
                ;;
            mixpad_btd)
                # Its supervisor first, or it would start it again; mixpad_btd stops btproxy as it exits.
                [ -x /oem/proc_limits.sh ] && /oem/proc_limits.sh stop mixpad_btd 2>/dev/null || true
                killall mixpad_btd 2>/dev/null || true
                ;;
            mixpad_voiced)
                [ -x /oem/proc_limits.sh ] && /oem/proc_limits.sh stop mixpad_voiced 2>/dev/null || true
                killall mixpad_voiced 2>/dev/null || true
                ;;
            mixpad_btn_daemon)
                killall -9 btn_listener.sh evtest mixpad_btn_daemon 2>/dev/null || true
                ;;
            wifi_failover)
                killall wifi_failover.sh 2>/dev/null || true
                ;;
            mixpad_flutter_*)
                killall mixpad_recovery_lcd 2>/dev/null || true
                killall -9 mixpad_gui 2>/dev/null || true
                fuser -k -9 /dev/dri/card0 /dev/fb0 2>/dev/null || true
                ;;
        esac
    done
    sleep 0.3
fi

printf '%s\n' "$ITEMS" | while IFS='|' read -r comp base dst mode; do
    [ -n "$comp" ] || continue
    mkdir -p "$(dirname "$dst")"
    chmod "$mode" "$STAGE/$base"
    mv -f "$STAGE/$base" "$dst"
    echo "Installed $comp -> $dst"
done
sync

# The bus reads its policy at start and on ReloadConfig: new bus names are allowed from now on.
case "$ITEMS" in
    *'dbus_policy|'*)
        # Written through the merged path (the overlay's upper layer is never written directly).
        mkdir -p /etc/dbus-1/system.d
        cp /oem/dbus/org.mixpad.conf /etc/dbus-1/system.d/org.mixpad.conf
        chmod 644 /etc/dbus-1/system.d/org.mixpad.conf
        sync
        dbus-send --system --type=method_call --dest=org.freedesktop.DBus / org.freedesktop.DBus.ReloadConfig \
            && echo "Reloaded the D-Bus policy"
        ;;
esac
if [ "$OVERLAY_WAS_RO" -eq 1 ]; then
    sync
    mount -o remount,ro /overlay 2>/dev/null || echo "note: /overlay stays read-write"
fi

if [ "$RESTART" -eq 1 ]; then
    STARTED=""
    printf '%s\n' "$ITEMS" | while IFS='|' read -r comp base dst mode; do
        [ -n "$comp" ] || continue
        case "$comp" in
            user_services)
                setsid /oem/user_services.sh restart </dev/null >/dev/null 2>&1 &
                echo "Restarted user_services.sh"
                STARTED="user_services"
                ;;
            mixpad_configd)
                (
                    ulimit -c 0
                    export GOMEMLIMIT=16MiB GOGC=50
                    exec nice -n -5 /oem/mixpad_configd
                ) </dev/null >/dev/null 2>&1 &
                echo "Launched mixpad_configd"
                ;;
            mixpad_dimmerd)
                (
                    ulimit -c 0
                    export GOMEMLIMIT=24MiB GOGC=50
                    exec nice -n -10 /oem/mixpad_dimmerd
                ) </dev/null >/dev/null 2>&1 &
                echo "Launched mixpad_dimmerd"
                ;;
            mixpad_dimmer_coordinator|mixpad_buttond|mixpad_energyd|mixpad_uid|mixpad_webd)
                (
                    ulimit -c 0
                    export GOMEMLIMIT=16MiB GOGC=50
                    exec nice -n 0 "/oem/$comp"
                ) </dev/null >/dev/null 2>&1 &
                echo "Launched $comp"
                ;;
            mixpad_btd)
                # As user_services.sh starts it (Tier 4: nice +10, OOM +400, userland CPU cgroup), under its supervisor.
                # A restart of user_services.sh in the same push starts it already.
                case "$ITEMS" in *'user_services|'*) continue ;; esac
                if [ -x /oem/mixpad_btd ] && [ -x /oem/proc_limits.sh ]; then
                    (
                        ulimit -c 0
                        export GOMEMLIMIT=12MiB GOGC=50
                        # shellcheck disable=SC2016 # $$ is the inner shell's, which exec keeps
                        exec sh -c '[ -f /dev/cgroup/cpu/userland/cgroup.procs ] && echo $$ > /dev/cgroup/cpu/userland/cgroup.procs
                            echo 400 > /proc/$$/oom_score_adj
                            renice 10 -p $$ >/dev/null
                            exec /oem/proc_limits.sh supervise mixpad_btd /oem/mixpad_btd'
                    ) </dev/null >/dev/null 2>&1 &
                    echo "Launched mixpad_btd"
                fi
                ;;
            mixpad_voiced)
                case "$ITEMS" in *'user_services|'*) continue ;; esac
                if [ -x /oem/mixpad_voiced ] && [ -x /oem/proc_limits.sh ]; then
                    (
                        ulimit -c 0
                        export GOMEMLIMIT=12MiB GOGC=50
                        # shellcheck disable=SC2016 # $$ is the inner shell's, which exec keeps
                        exec sh -c '[ -f /dev/cgroup/cpu/userland/cgroup.procs ] && echo $$ > /dev/cgroup/cpu/userland/cgroup.procs
                            echo 400 > /proc/$$/oom_score_adj
                            renice 10 -p $$ >/dev/null
                            exec /oem/proc_limits.sh supervise mixpad_voiced /oem/mixpad_voiced'
                    ) </dev/null >/dev/null 2>&1 &
                    echo "Launched mixpad_voiced"
                fi
                ;;
            mixpad_thermald)
                if [ -x /oem/thermal_supervisor.sh ]; then
                    setsid nice -n -10 /oem/thermal_supervisor.sh </dev/null >/dev/null 2>&1 &
                    echo "Launched thermal_supervisor.sh"
                fi
                ;;
            mixpad_btn_daemon)
                if [ -x /oem/btn_listener.sh ]; then
                    setsid nice -n -10 /oem/btn_listener.sh </dev/null >/dev/null 2>&1 &
                    echo "Launched btn_listener.sh"
                fi
                if [ -x /oem/mixpad_btn_daemon ]; then
                    /oem/mixpad_btn_daemon -d </dev/null >/dev/null 2>&1
                    echo "Launched mixpad_btn_daemon"
                fi
                ;;
            wifi_failover)
                setsid nice -n -5 /oem/wifi_failover.sh </dev/null >/dev/null 2>&1 &
                echo "Launched wifi_failover.sh"
                ;;
            mixpad_flutter_*)
                # One launch for the whole set, not one per file.
                case "$STARTED" in *gui*|*user_services*) continue ;; esac
                STARTED="$STARTED gui"
                if [ -x /userdata/flutter_gui/mixpad_gui ]; then
                    (
                        cd /userdata/flutter_gui
                        export LD_LIBRARY_PATH=/userdata/flutter_gui/bundle/lib:${LD_LIBRARY_PATH:-}
                        export FLUTTER_DRM_DEVICE=/dev/dri/card0
                        echo 200 > /proc/self/oom_score_adj 2>/dev/null
                        exec nice -n 0 /userdata/flutter_gui/mixpad_gui -r 0 -b bundle
                    ) </dev/null 2>&1 | logger -t mixpad_gui -p daemon.warning &
                    echo "Launched mixpad_gui"
                fi
                ;;
        esac
    done
    sleep 1
    if [ -x /oem/proc_limits.sh ]; then
        /oem/proc_limits.sh protect 2>/dev/null || true
    fi
fi

# Put /oem back to read-only. Best effort: a running program or script whose file was just replaced keeps the old file in use,
# and the kernel refuses the remount until that process restarts (a reboot, or the next package install, puts it right).
if [ "$OEM_WAS_RO" -eq 1 ]; then
    sync
    mount -o remount,ro /oem 2>/dev/null || echo "note: /oem stays read-write: something still runs a file this push replaced"
fi
EOF
} | ssh_cmd "$DEVICE" "sh -s"
