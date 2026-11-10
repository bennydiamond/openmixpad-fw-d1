#!/bin/sh
# Cross-compiles the two device-side helpers into tools/perf/bin/ (static arm64).
set -e
cd "$(dirname "$0")"
mkdir -p bin
for t in touchinject touchrec; do
    (cd "$t" && CGO_ENABLED=0 GOOS=linux GOARCH=arm64 GOFLAGS=-mod=mod GOPROXY=off \
        go build -ldflags="-s -w" -o ../bin/"$t" .)
    echo "built bin/$t"
done
