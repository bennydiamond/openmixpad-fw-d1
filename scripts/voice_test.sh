#!/usr/bin/env bash
# Test mixpad_wakeword + mixpad_voiced on the host PC.
#
# Usage:
#   scripts/voice_test.sh --wav path/to/okay_nabu.wav   # test wake word on a 16 kHz mono WAV
#   scripts/voice_test.sh --live [--mock-ha]            # stream from PC mic (arecord) to :10700
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

mode="live"
wav=""
mock_flag=""
while [ $# -gt 0 ]; do
	case "$1" in
		--wav) mode="wav"; wav="${2:-}"; shift 2 ;;
		--live) mode="live"; shift ;;
		--mock-ha) mock_flag="-mock-ha"; shift ;;
		-h|--help) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		*) die "unknown option: $1" ;;
	esac
done

need_docker
export_compose_env
ensure_image build

info "Building host mixpad_wakeword and mixpad_voiced..."
run_in build make -C src/drivers/mixpad_wakeword TARGET=host -j8
run_in build sh -c 'cd src/go/mixpad && GOFLAGS=-mod=mod GOPROXY=off GOSUMDB=off go build -o ../../../build/host/mixpad_voiced ./cmd/mixpad_voiced'

if [ "$mode" = "wav" ]; then
	[ -n "$wav" ] || die "--wav requires a path"
	info "Running mixpad_wakeword on $wav..."
	./build/host/mixpad_wakeword --model assets/wakewords/okay_nabu.tflite --wav "$wav"
	exit 0
fi

command -v arecord >/dev/null 2>&1 || die "arecord is required for --live (install alsa-utils)"
info "Starting mixpad_voiced on :10700 (say 'Okay Nabu' into your PC mic; Ctrl-C to stop)..."
# shellcheck disable=SC2086
exec ./build/host/mixpad_voiced \
	-standalone -enabled -listen :10700 $mock_flag \
	-wake-bin ./build/host/mixpad_wakeword \
	-wake-model ./assets/wakewords/okay_nabu.tflite \
	-mic-cmd "arecord -q -f S16_LE -r 16000 -c 1 -t raw"

