#!/bin/bash
# From a connected bb terminal on the display Mac: [host_ID [--session term_ID [--standby term_ID]]]
set -euo pipefail
cd "$(dirname "$0")"
type -P bb >/dev/null || { echo "Run this in a connected bb terminal." >&2; exit 1; }
build="$(mktemp -d "${TMPDIR:-/tmp}/mac-usage.XXXXXXXX")"
trap 'rm -f "$build/Lifeboat Mac Usage"; rmdir "$build"' EXIT
swiftc -parse-as-library -target "$(uname -m)-apple-macos14.0" \
    ../Sources/LimitLifeboat/MacUsageReader.swift \
    ../Sources/LimitLifeboat/MacUsageWindow.swift MacUsageMain.swift \
    -o "$build/Lifeboat Mac Usage"
"$build/Lifeboat Mac Usage" "$@"
