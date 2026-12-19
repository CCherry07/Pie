#!/bin/bash
#
# Verifies Stage 5 zero-dependency core browser models, URL normalization,
# dev-server detection, bridge parsing, preferences, and all 8 architectural guardrails.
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

echo "== Stage 5 architectural guardrails =="
fail=0

# 1. AppSceneRouter.findMainWindow() excludes Settings, Sidecar, and Browser scenes.
if grep -qF "BrowserWindowScene.id" "$APP/App/AppSceneRouter.swift" \
    && grep -qF "SidecarWindowScene.id" "$APP/App/AppSceneRouter.swift" \
    && grep -qF "SettingsWindowScene.id" "$APP/App/AppSceneRouter.swift"; then
    echo "  ok   AppSceneRouter routes and excludes BrowserWindowScene from main lookup"
else
    echo "  FAIL AppSceneRouter missing BrowserWindowScene exclusion/routing"
    fail=1
fi

# 2. PiCodeApp declares BrowserWindowScene.id behind the `if let state` test-host guard.
if grep -qF "BrowserWindowScene.id" "$APP/PiCodeApp.swift"; then
    echo "  ok   PiCodeApp registers single-instance BrowserWindowScene"
else
    echo "  FAIL PiCodeApp missing BrowserWindowScene registration"
    fail=1
fi

# 3. WeakScriptMessageHandler prevents retain cycles and tearDown detaches handlers.
if grep -qF "class WeakScriptMessageHandler" "$APP/Features/Browser/PiWebView.swift" \
    && grep -qF "WeakScriptMessageHandler(" "$APP/Features/Browser/BrowserSessionManager.swift" \
    && grep -qF "removeAllScriptMessageHandlers()" "$APP/Features/Browser/BrowserSessionManager.swift"; then
    echo "  ok   PiWebView uses WeakScriptMessageHandler and removes handlers on teardown"
else
    echo "  FAIL Browser script handler retain-cycle guard missing"
    fail=1
fi

# 4. PiWebView enables Safari Web Inspector and TLS trust override is strictly loopback-gated.
if grep -qF "isInspectable = true" "$APP/Features/Browser/PiWebView.swift" \
    && grep -qF "BrowserURLNormalizer.isLoopbackHost" "$APP/Features/Browser/BrowserSessionManager.swift"; then
    echo "  ok   PiWebView enables isInspectable and gates TLS override to loopback hosts only"
else
    echo "  FAIL PiWebView missing isInspectable or loopback TLS guard"
    fail=1
fi

# 5. Browser surfaces keep web canvas & diagnostics opaque with zero direct .glassEffect(.
if ! grep -qF ".glassEffect(" "$APP/Features/Browser/BrowserTabView.swift" \
    && ! grep -qF ".glassEffect(" "$APP/Features/Browser/BrowserDiagnosticsDrawer.swift" \
    && ! grep -qF ".glassEffect(" "$APP/Features/Browser/BrowserElementPickerBar.swift" \
    && grep -qF ".piGlassSurface(" "$APP/Features/Browser/BrowserTabView.swift" \
    && grep -qF ".piGlassSurface(" "$APP/Features/Browser/BrowserElementPickerBar.swift"; then
    echo "  ok   Browser floating controls route through .piGlassSurface with zero direct .glassEffect("
else
    echo "  FAIL Browser views violate anti-direct-glass or .piGlassSurface invariant"
    fail=1
fi

# 6. ATS plist allows local networking & web content HTTP only (never global NSAllowsArbitraryLoads).
if [ -f "$APP/Info.plist" ] \
    && grep -qF "<key>NSAllowsLocalNetworking</key>" "$APP/Info.plist" \
    && grep -qF "<key>NSAllowsArbitraryLoadsInWebContent</key>" "$APP/Info.plist" \
    && ! grep -qF "<key>NSAllowsArbitraryLoads</key>" "$APP/Info.plist"; then
    echo "  ok   Info.plist configures scoped ATS (local networking + web content only)"
else
    echo "  FAIL Info.plist missing scoped ATS keys or contains unsafe global NSAllowsArbitraryLoads"
    fail=1
fi

# 7. BrowserModels.swift keeps zero third-party SPM imports.
if [ -f "$APP/Models/BrowserModels.swift" ] \
    && ! grep -qE "^import (SwiftTerm|Textual|STTextView|CodeEdit|KeyboardShortcuts)" "$APP/Models/BrowserModels.swift"; then
    echo "  ok   BrowserModels.swift has zero third-party SPM dependencies"
else
    echo "  FAIL BrowserModels.swift missing or imports third-party SPM modules"
    fail=1
fi

# 8. BrowserSessionManager supports migrate(from:to:) and stopAll() wired into AppState & PiCodeApp.
if grep -qF "func migrate(from " "$APP/Features/Browser/BrowserSessionManager.swift" \
    && grep -qF "func stopAll()" "$APP/Features/Browser/BrowserSessionManager.swift" \
    && grep -qF "browserSessions.migrate(" "$APP/App/AppState.swift" \
    && grep -qF "browserSessions.stopAll()" "$APP/PiCodeApp.swift"; then
    echo "  ok   BrowserSessionManager lifecycle migration and teardown wired cleanly"
else
    echo "  FAIL BrowserSessionManager migrate/stopAll wiring incomplete"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo
    echo "RESULT: Stage 5 architectural guardrails failed"
    exit 1
fi
echo "RESULT: all Stage 5 core tests and architectural guardrails passed"
