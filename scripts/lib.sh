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
	# The image depends on its Dockerfile and on the user it is built for.
	export MIXPAD_IMAGE_HASH MIXPAD_SIMULATOR_HASH
	MIXPAD_IMAGE_HASH="$( { cat "$MIXPAD_ROOT/docker/Dockerfile"; echo "$MIXPAD_UID:$MIXPAD_GID"; } | sha256_of | cut -c1-16)"
	MIXPAD_SIMULATOR_HASH="$(sha256_of < "$MIXPAD_ROOT/docker/Dockerfile.simulator" | cut -c1-16)"
}

dc() { docker compose -f "$COMPOSE_FILE" "$@"; }

# Builds a service's image when it is missing or no longer matches its Dockerfile.
# ensure_image [build|simulator]
ensure_image() {
	local service="${1:-build}" image want have
	case "$service" in
		build) image=mixpad-build:local; want="$MIXPAD_IMAGE_HASH" ;;
		simulator) image=mixpad-simulator:local; want="$MIXPAD_SIMULATOR_HASH" ;;
		*) die "unknown service: $service" ;;
	esac
	have="$(docker image inspect --format '{{index .Config.Labels "mixpad.dockerfile"}}' "$image" 2>/dev/null || true)"
	if [ "$have" != "$want" ]; then
		info "Building the $service image ($image)"
		dc build "$service" >&2
	fi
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
