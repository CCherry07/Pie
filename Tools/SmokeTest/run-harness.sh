#!/bin/bash
#
# Verifies pluggable harness interfaces, capability-gated CLI flags, runtime &
# session provider registration, and legacy preference fallback.
#
#   ./Tools/SmokeTest/run-harness.sh
set -euo pipefail

cd "$(dirname "$0")/../.."
APP="$PWD/PiCode"
TMP="${TMPDIR:-/tmp}"
OUT="${TMP%/}/picode-harness-test"
SDK="$(xcrun --show-sdk-path --sdk macosx)"

rm -rf "$OUT"
mkdir -p "$OUT"

# shellcheck disable=SC2046
SOURCES=$(find "$APP/Models" "$APP/Harness" "$APP/Services" "$APP/Shared" -name '*.swift')

swiftc -Onone -g -sdk "$SDK" -target "$(uname -m)-apple-macos27.0" -swift-version 6 \
  -o "$OUT/picode-harness" \
  Tools/SmokeTest/HarnessInterfaceTest.swift $SOURCES

exec "$OUT/picode-harness" "$@"
