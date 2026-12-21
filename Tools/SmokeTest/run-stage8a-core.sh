#!/bin/bash
#
# Stage 8A Browser Phase 3 core verification harness (zero third-party SPM dependencies).
#
#   ./Tools/SmokeTest/run-stage8a-core.sh
#
set -euo pipefail
cd "$(dirname "$0")/../.." || exit 1
ROOT="$PWD"
APP="$ROOT/PiCode"
TMP="${TMPDIR:-/tmp}"
OUT="${TMP%/}/picode-stage8a-core-test"
SDK="$(xcrun --show-sdk-path --sdk macosx)"

rm -rf "$OUT"
mkdir -p "$OUT"

# shellcheck disable=SC2046
SOURCES=$(find "$APP/Models" "$APP/Harness" "$APP/Services" "$APP/Shared" -name '*.swift' ! -name 'UsageBudgetService.swift' ! -name 'FileRenderModels.swift')

swiftc -Onone -g -sdk "$SDK" -target "$(uname -m)-apple-macos27.0" -swift-version 6 \
  -o "$OUT/picode-stage8a-core" \
  Tools/SmokeTest/Stage8ACoreTest.swift $SOURCES

"$OUT/picode-stage8a-core" "$@"

echo "== Stage 8A architectural & security guardrails =="
fail=0

for file in \
    "$APP/Models/BrowserMCPModels.swift" \
    "$APP/Services/LocalBrowserMCPBridge.swift"; do
    if [ -f "$file" ] && ! grep -qE "^import (SwiftTerm|Textual|STTextView|CodeEdit|KeyboardShortcuts|WebKit)" "$file"; then
        echo "  ok   $(basename "$file") keeps zero third-party SPM & WebKit dependencies"
    else
        echo "  FAIL $(basename "$file") missing or imports disallowed module"
        fail=1
    fi
done

if grep -qF "NWEndpoint.Host.ipv4(.loopback)" "$APP/Services/LocalBrowserMCPBridge.swift" \
    && ! grep -qF "0.0.0.0" "$APP/Services/LocalBrowserMCPBridge.swift"; then
    echo "  ok   LocalBrowserMCPBridge binds strictly to 127.0.0.1 loopback"
else
    echo "  FAIL LocalBrowserMCPBridge loopback binding guardrail violated"
    fail=1
fi

if grep -qF "constantTimeEquals" "$APP/Models/BrowserMCPModels.swift" \
    && grep -qF "verifyBearerAuthorization" "$APP/Models/BrowserMCPModels.swift"; then
    echo "  ok   BrowserMCPProtocol enforces constant-time Bearer Token verification"
else
    echo "  FAIL BrowserMCPProtocol missing constant-time Bearer auth"
    fail=1
fi

if grep -qF "pie.automation" "$APP/Features/Browser/BrowserScripts.swift" \
    && grep -qF "BrowserScripts.automationWorld" "$APP/Features/Browser/BrowserSessionManager.swift"; then
    echo "  ok   Browser automation runs inside Isolated World (pie.automation)"
else
    echo "  FAIL Browser automation missing Isolated World isolation"
    fail=1
fi

if grep -qF "Take Over" "$APP/Features/Browser/BrowserTabView.swift" \
    && grep -qF "Resume Agent" "$APP/Features/Browser/BrowserTabView.swift"; then
    echo "  ok   BrowserTabView provides Pause / Take Over / Resume Agent banner"
else
    echo "  FAIL BrowserTabView missing Agent Control banner controls"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo
    echo "RESULT: Stage 8A architectural guardrails failed"
    exit 1
fi
echo "RESULT: all Stage 8A core tests and architectural guardrails passed"
