#!/bin/bash
#
# Verifies flock() trust locking (including legacy empty directory recovery and
# concurrent writer serialization), HarnessInstallation install source
# classification, @pi-rs/cli install/update channels, and stderr diagnostics.
# Everything runs inside a temporary PI_AGENT_DIR.
#
#   ./Tools/SmokeTest/run-trust-lock.sh
set -euo pipefail

cd "$(dirname "$0")/../.."
APP="$PWD/PiCode"
TMP="${TMPDIR:-/tmp}"
OUT="${TMP%/}/picode-trust-lock-test"
SDK="$(xcrun --show-sdk-path --sdk macosx)"

rm -rf "$OUT"
mkdir -p "$OUT/agent"

# shellcheck disable=SC2046
SOURCES=$(find "$APP/Models" "$APP/Harness" "$APP/Services" "$APP/Shared" -name '*.swift')

swiftc -Onone -g -sdk "$SDK" -target "$(uname -m)-apple-macos27.0" -swift-version 6 \
  -o "$OUT/picode-trust-lock" \
  Tools/SmokeTest/TrustLockTest.swift $SOURCES

PI_AGENT_DIR="$OUT/agent" exec "$OUT/picode-trust-lock" "$@"
