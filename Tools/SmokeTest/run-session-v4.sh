#!/bin/bash
#
# Verifies pi-rs v4 JSONL metadata parsing, PiSessionEntry projection,
# legacy v3 detection, non-mutation, and SessionCatalogDatabase schema migration.
#
#   ./Tools/SmokeTest/run-session-v4.sh
set -euo pipefail

cd "$(dirname "$0")/../.."
APP="$PWD/PiCode"
TMP="${TMPDIR:-/tmp}"
OUT="${TMP%/}/picode-session-v4-test"
SDK="$(xcrun --show-sdk-path --sdk macosx)"

rm -rf "$OUT"
mkdir -p "$OUT"

# shellcheck disable=SC2046
SOURCES=$(find "$APP/Models" "$APP/Harness" "$APP/Services" "$APP/Shared" -name '*.swift')

swiftc -Onone -g -sdk "$SDK" -target "$(uname -m)-apple-macos27.0" -swift-version 6 \
  -o "$OUT/picode-session-v4" \
  Tools/SmokeTest/SessionV4Test.swift $SOURCES

exec "$OUT/picode-session-v4" "$@"
