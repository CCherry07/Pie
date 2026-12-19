#!/bin/bash
#
# Verifies Stage 3 zero-dependency core models, preferences persistence, and
# architectural boundary guardrails.
#
#   ./Tools/SmokeTest/run-stage3-core.sh
set -euo pipefail

cd "$(dirname "$0")/../.."
APP="$PWD/PiCode"
TMP="${TMPDIR:-/tmp}"
OUT="${TMP%/}/picode-stage3-core-test"
SDK="$(xcrun --show-sdk-path --sdk macosx)"

rm -rf "$OUT"
mkdir -p "$OUT"

# shellcheck disable=SC2046
SOURCES=$(find "$APP/Models" "$APP/Harness" "$APP/Services" "$APP/Shared" -name '*.swift')

swiftc -Onone -g -sdk "$SDK" -target "$(uname -m)-apple-macos27.0" -swift-version 6 \
  -o "$OUT/picode-stage3-core" \
  Tools/SmokeTest/Stage3CoreTest.swift $SOURCES

"$OUT/picode-stage3-core" "$@"

echo "== Stage 3 SPM isolation checks =="
if grep -rn "import KeyboardShortcuts" "$APP/Models" "$APP/Harness" "$APP/Services" "$APP/Shared" "$APP/App/AppState.swift" >/dev/null 2>&1; then
    echo "  FAIL KeyboardShortcuts leaked into zero-dependency layers or AppState.swift"
    exit 1
else
    echo "  ok   KeyboardShortcuts is strictly isolated from zero-dependency layers and AppState"
fi
