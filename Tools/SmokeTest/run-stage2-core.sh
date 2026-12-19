#!/bin/bash
#
# Verifies Stage 2 zero-dependency core models, navigate_tree RPC encoding,
# dual-state git status & synthetic untracked diffs, diff review comments,
# multi-tab inspector workspace, shared document buffer store, and safe
# notification policy.
#
#   ./Tools/SmokeTest/run-stage2-core.sh
set -euo pipefail

cd "$(dirname "$0")/../.."
APP="$PWD/PiCode"
TMP="${TMPDIR:-/tmp}"
OUT="${TMP%/}/picode-stage2-core-test"
SDK="$(xcrun --show-sdk-path --sdk macosx)"

rm -rf "$OUT"
mkdir -p "$OUT"

# shellcheck disable=SC2046
SOURCES=$(find "$APP/Models" "$APP/Harness" "$APP/Services" "$APP/Shared" -name '*.swift')

swiftc -Onone -g -sdk "$SDK" -target "$(uname -m)-apple-macos27.0" -swift-version 6 \
  -o "$OUT/picode-stage2-core" \
  Tools/SmokeTest/Stage2CoreTest.swift $SOURCES

exec "$OUT/picode-stage2-core" "$@"
