#!/usr/bin/env bash
# A Home Assistant on this PC, to try the integration (integrations/home_assistant) against a real device.
#
#   scripts/ha.sh up         start it (http://localhost:8123; the first start takes a minute or two)
#   scripts/ha.sh check      onboard it, add the device through the real config flow, and exercise it
#                            (changes the light and two settings for a moment, then puts them back)
#   scripts/ha.sh restart    reload the integration's code (it is mounted read-only; edits need a restart)
#   scripts/ha.sh logs [-f]  its log
#   scripts/ha.sh down       stop it (keeps its configuration)
#   scripts/ha.sh reset      stop it and delete its configuration (back to the onboarding screen)
#
#   --device USER@HOST       the device `check` adds (default: MIXPAD_DEVICE in scripts/local.env)
#
# The container is the official image at the version the tests pin (docker/compose.yaml). Its sign-in is
# user "dev", password "mixpad-dev": a throwaway instance on this machine, not a real home.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

cmd="${1:-}"
case "$cmd" in -h|--help|"") sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;; esac
shift
while [ $# -gt 0 ]; do
	if device_option "$@"; then shift "$DEVICE_OPT_SHIFT"; continue; fi
	break
done
need_docker
export_compose_env
load_config

wait_for_ha() {
	info "Waiting for Home Assistant on :8123 (the first start takes a minute or two)"
	local tries=90
	while [ "$tries" -gt 0 ]; do
		tries=$((tries - 1))
		curl -fsS -m 3 -o /dev/null http://127.0.0.1:8123/api/onboarding 2>/dev/null && return 0
		curl -sS -m 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:8123/ 2>/dev/null | grep -q '^[23]' && return 0
		sleep 2
	done
	die "Home Assistant did not come up in 3 minutes (scripts/ha.sh logs)"
}

case "$cmd" in
	up) dc up -d ha-dev >&2; wait_for_ha; info "Up: http://localhost:8123  (user dev, password mixpad-dev once onboarded)" ;;
	down) dc stop ha-dev >&2; dc rm -f ha-dev >&2 ;;
	restart) dc restart ha-dev >&2; wait_for_ha ;;
	logs) dc logs "$@" ha-dev ;;
	reset) dc stop ha-dev >&2 || true; dc rm -f ha-dev >&2 || true; docker volume rm mixpad-ha-dev-config >/dev/null 2>&1 || true
		info "Configuration deleted; scripts/ha.sh up starts a fresh one" ;;
	check)
		require_device
		curl -fsS -m 3 -o /dev/null http://127.0.0.1:8123/ || die "Home Assistant is not running (scripts/ha.sh up)"
		ensure_image ha
		run_in ha python tests/ha_live/check.py "${MIXPAD_DEVICE#*@}" ;;
	*) die "unknown command: $cmd (see --help)" ;;
esac
