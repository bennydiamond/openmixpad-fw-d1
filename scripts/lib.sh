# shellcheck shell=bash
# Shared by the scripts in this directory (sourced, not run). Host side only: everything that needs
# the toolchain runs inside the build container, started through docker/compose.yaml.

MIXPAD_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export MIXPAD_ROOT
COMPOSE_FILE="$MIXPAD_ROOT/docker/compose.yaml"

info() { printf '\033[1m==> %s\033[0m\n' "$*" >&2; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }

# Settings that belong to this machine, not to the repository (git-ignored): MIXPAD_DEVICE,
# SSH_IDENTITY_FILE. Variables already in the environment win.
load_config() {
	local cfg="$MIXPAD_ROOT/scripts/local.env" saved_device="${MIXPAD_DEVICE-}" saved_key="${SSH_IDENTITY_FILE-}"
	# shellcheck disable=SC1090
	[ -f "$cfg" ] && . "$cfg"
	[ -n "$saved_device" ] && MIXPAD_DEVICE="$saved_device"
	[ -n "$saved_key" ] && SSH_IDENTITY_FILE="$saved_key"
	if [ -z "${SSH_IDENTITY_FILE-}" ]; then
		local k
		for k in mixpad_d1_ecdsa mixpad_d1_id_ed25519; do
			[ -f "$MIXPAD_ROOT/$k" ] && { SSH_IDENTITY_FILE="$MIXPAD_ROOT/$k"; break; }
		done
	fi
	export MIXPAD_DEVICE="${MIXPAD_DEVICE-}" SSH_IDENTITY_FILE="${SSH_IDENTITY_FILE-}"
}

# --device / --identity, shared by the scripts that talk to a device. In an option loop:
#     if device_option "$@"; then shift "$DEVICE_OPT_SHIFT"; continue; fi
device_option() {
	case "${1:-}" in
		--device) [ $# -ge 2 ] || die "--device needs a value"; MIXPAD_DEVICE="$2" ;;
		--identity) [ $# -ge 2 ] || die "--identity needs a value"; SSH_IDENTITY_FILE="$2" ;;
		*) return 1 ;;
	esac
	# shellcheck disable=SC2034  # read by the callers
	DEVICE_OPT_SHIFT=2
}

# Settles which device to talk to (after prepare): --device, else MIXPAD_DEVICE from the environment
# or scripts/local.env. A bare address means root@address.
require_device() {
	[ -n "${MIXPAD_DEVICE:-}" ] || die "no device: pass --device root@IP or set MIXPAD_DEVICE in scripts/local.env"
	case "$MIXPAD_DEVICE" in *@*) ;; *) MIXPAD_DEVICE="root@$MIXPAD_DEVICE" ;; esac
	[ -n "${SSH_IDENTITY_FILE:-}" ] || die "no ssh identity: pass --identity FILE or set SSH_IDENTITY_FILE in scripts/local.env"
	case "$SSH_IDENTITY_FILE" in /*) ;; *) SSH_IDENTITY_FILE="$MIXPAD_ROOT/$SSH_IDENTITY_FILE" ;; esac
	[ -r "$SSH_IDENTITY_FILE" ] || die "ssh identity is not readable: $SSH_IDENTITY_FILE"
	export MIXPAD_DEVICE SSH_IDENTITY_FILE
}

# device_ssh <command>: run a shell command on the device over ssh, from the build container. Never
# asks for a password (key only), and gives up quickly when the device is unreachable.
device_ssh() {
	run_in build ssh -o ForwardX11=no -o BatchMode=yes -o ConnectTimeout=8 \
		-i "$SSH_IDENTITY_FILE" "$MIXPAD_DEVICE" "$@"
}

sha256_of() {
	if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1
	else shasum -a 256 | cut -d' ' -f1; fi
}

# Docker and Compose are the only prerequisites on the host.
need_docker() {
	command -v docker >/dev/null 2>&1 || die "docker is not installed"
	docker compose version >/dev/null 2>&1 || die "docker compose (the v2 plugin) is not installed"
	docker info >/dev/null 2>&1 || die "cannot talk to the docker daemon (is it running, and is your user allowed to use it?)"
}

# Variables docker/compose.yaml refers to.
export_compose_env() {
	export MIXPAD_UID MIXPAD_GID
	MIXPAD_UID="$(id -u)"; MIXPAD_GID="$(id -g)"
	# The pub and Go module caches are the host's, at their own paths (see docker/compose.yaml).
	export MIXPAD_PUB_CACHE="${PUB_CACHE:-$HOME/.pub-cache}"
	export MIXPAD_GOMODCACHE="${GOMODCACHE:-$HOME/go/pkg/mod}"
	mkdir -p "$MIXPAD_PUB_CACHE" "$MIXPAD_GOMODCACHE"
	# git's data is outside the checkout when this is a submodule or a worktree of another repository.
	export MIXPAD_GITDIR
	MIXPAD_GITDIR="$(git -C "$MIXPAD_ROOT" rev-parse --path-format=absolute --git-common-dir)"
	# The images depend on their sources only (the container takes the host's uid at run time).
	export MIXPAD_IMAGE_HASH MIXPAD_SIMULATOR_HASH MIXPAD_HA_HASH
	MIXPAD_IMAGE_HASH="$("$MIXPAD_ROOT/docker/image-hash.sh" build)"
	MIXPAD_SIMULATOR_HASH="$("$MIXPAD_ROOT/docker/image-hash.sh" simulator)"
	MIXPAD_HA_HASH="$("$MIXPAD_ROOT/docker/image-hash.sh" ha)"
}

dc() { docker compose -f "$COMPOSE_FILE" "$@"; }

# Where the published images live. Forks can point MIXPAD_REGISTRY at their own; MIXPAD_PULL=0
# (init.sh --no-pull) never pulls.
MIXPAD_REGISTRY="${MIXPAD_REGISTRY:-ghcr.io/bennydiamond}"

# image_label <image>: the source hash an image was built from, or nothing.
image_label() {
	docker image inspect --format '{{index .Config.Labels "mixpad.dockerfile"}}' "$1" 2>/dev/null || true
}

# pull_image <service> <image> <hash>: fetches the published image built from exactly these sources
# and tags it as the local one. Fails (quietly) when pulling is off, the host is not x86_64 (that is
# all the registry has), the registry cannot be reached, or the image is not published.
pull_image() {
	local service="$1" image="$2" want="$3" ref
	[ "${MIXPAD_PULL:-1}" != 0 ] || return 1
	[ "$(docker info --format '{{.Architecture}}' 2>/dev/null)" = x86_64 ] || return 1
	ref="$MIXPAD_REGISTRY/openmixpad-fw-d1-$service:dockerfile-$want"
	docker pull --quiet --platform linux/amd64 "$ref" >/dev/null 2>&1 || return 1
	[ "$(image_label "$ref")" = "$want" ] || return 1
	docker tag "$ref" "$image"
}

# Makes a service's image current: pulls the published one when there is one for these sources,
# otherwise builds it from docker/. Does nothing when the local image already matches.
# ensure_image [build|simulator|ha]
ensure_image() {
	local service="${1:-build}" image want
	case "$service" in
		build) image=mixpad-build:local; want="$MIXPAD_IMAGE_HASH" ;;
		simulator) image=mixpad-simulator:local; want="$MIXPAD_SIMULATOR_HASH" ;;
		ha) image=mixpad-ha:local; want="$MIXPAD_HA_HASH" ;;
		*) die "unknown service: $service" ;;
	esac
	[ "$(image_label "$image")" != "$want" ] || return 0
	info "Fetching the $service image from $MIXPAD_REGISTRY"
	if pull_image "$service" "$image" "$want"; then return 0; fi
	info "No published $service image for this host and these sources; building it ($image)"
	dc build "$service" >&2
}

# Prepares the host side and the image; every script calls this first.
prepare() {
	need_docker
	export_compose_env
	load_config
	ensure_image "${1:-build}"
}

# run_in <service> <command...>: run a command in the container, in the repo root. Allocates a
# terminal only when there is one.
run_in() {
	local service="$1"; shift
	local tty=(-T)
	[ -t 0 ] && [ -t 1 ] && tty=()
	dc --progress quiet run --rm "${tty[@]}" "$service" "$@"
}

# in_container <run.sh args...>: docker/run.sh inside the build container.
in_container() { run_in build "$MIXPAD_ROOT/docker/run.sh" "$@"; }

# The Home Assistant integration is its own repository (bennydiamond/openmixpad-ha), included as a git
# submodule. need_ha_integration stops with the fix when it is not checked out.
HA_INTEGRATION=integrations/home_assistant
need_ha_integration() {
	[ -f "$MIXPAD_ROOT/$HA_INTEGRATION/custom_components/openmixpad/manifest.json" ] ||
		die "the Home Assistant integration ($HA_INTEGRATION) is not checked out: git submodule update --init"
}
