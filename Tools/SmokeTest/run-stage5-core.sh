#!/bin/bash
#
# Verifies Stage 5 zero-dependency core browser models, URL normalization,
# dev-server detection, bridge parsing, preferences, and architectural guardrails.
#
#   ./Tools/SmokeTest/run-stage5-core.sh
set -euo pipefail

cd "$(dirname "$0")/../.."
APP="$PWD/PiCode"
TMP="${TMPDIR:-/tmp}"
OUT="${TMP%/}/picode-stage5-core-test"
SDK="$(xcrun --show-sdk-path --sdk macosx)"

rm -rf "$OUT"
mkdir -p "$OUT"

# shellcheck disable=SC2046
SOURCES=$(find "$APP/Models" "$APP/Harness" "$APP/Services" "$APP/Shared" -name '*.swift')

swiftc -Onone -g -sdk "$SDK" -target "$(uname -m)-apple-macos27.0" -swift-version 6 \
  -o "$OUT/picode-stage5-core" \
  Tools/SmokeTest/Stage5CoreTest.swift $SOURCES

"$OUT/picode-stage5-core" "$@"

echo "== Stage 5 Task 1 guardrails =="
fail=0

# ATS plist allows local networking & web content HTTP only (never global NSAllowsArbitraryLoads).
if [ -f "$APP/Info.plist" ] \
    && grep -qF "<key>NSAllowsLocalNetworking</key>" "$APP/Info.plist" \
    && grep -qF "<key>NSAllowsArbitraryLoadsInWebContent</key>" "$APP/Info.plist" \
    && ! grep -qF "<key>NSAllowsArbitraryLoads</key>" "$APP/Info.plist"; then
    echo "  ok   Info.plist configures scoped ATS (local networking + web content only)"
else
    echo "  FAIL Info.plist missing scoped ATS keys or contains unsafe global NSAllowsArbitraryLoads"
    fail=1
fi

# BrowserModels.swift keeps zero third-party imports.
if [ -f "$APP/Models/BrowserModels.swift" ] \
    && ! grep -qE "^import (SwiftTerm|Textual|STTextView|CodeEdit|KeyboardShortcuts)" "$APP/Models/BrowserModels.swift"; then
    echo "  ok   BrowserModels.swift has zero third-party SPM dependencies"
else
    echo "  FAIL BrowserModels.swift missing or imports third-party SPM modules"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo
    echo "RESULT: Stage 5 core guardrails failed"
    exit 1
fi
echo "RESULT: all Stage 5 core tests passed"
