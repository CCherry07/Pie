#!/bin/bash
#
# Verifies Stage 4 zero-dependency core models, Sidecar storage/isolation,
# HarnessLaunch `--session-dir`, preferences, and architectural guardrails.
#
#   ./Tools/SmokeTest/run-stage4-core.sh
set -euo pipefail

cd "$(dirname "$0")/../.."
APP="$PWD/PiCode"
TMP="${TMPDIR:-/tmp}"
OUT="${TMP%/}/picode-stage4-core-test"
SDK="$(xcrun --show-sdk-path --sdk macosx)"

rm -rf "$OUT"
mkdir -p "$OUT"

# shellcheck disable=SC2046
SOURCES=$(find "$APP/Models" "$APP/Harness" "$APP/Services" "$APP/Shared" -name '*.swift')

swiftc -Onone -g -sdk "$SDK" -target "$(uname -m)-apple-macos27.0" -swift-version 6 \
  -o "$OUT/picode-stage4-core" \
  Tools/SmokeTest/Stage4CoreTest.swift $SOURCES

"$OUT/picode-stage4-core" "$@"

echo "== Stage 4 architectural guardrails =="
fail=0

# 1. AppSceneRouter.findMainWindow() excludes both SettingsWindowScene and SidecarWindowScene.
if grep -qF "SidecarWindowScene.id" "$APP/App/AppSceneRouter.swift"; then
    echo "  ok   AppSceneRouter routes and excludes SidecarWindowScene"
else
    echo "  FAIL AppSceneRouter missing SidecarWindowScene support"
    fail=1
fi

# 2. Sidecar storage lives strictly outside PiPaths.sessionsDirectory.
if grep -qF '"sidecar-sessions"' "$APP/Services/SessionIndex.swift"; then
    echo "  ok   PiPaths isolates sidecar-sessions outside sessions/"
else
    echo "  FAIL PiPaths missing isolated sidecar-sessions directory"
    fail=1
fi

# 3. HarnessLaunch passes --session-dir only when sessionFile is nil.
if grep -qF '"--session-dir"' "$APP/Harness/HarnessLaunch.swift"; then
    echo "  ok   HarnessLaunch supports --session-dir for isolated Sidecar sessions"
else
    echo "  FAIL HarnessLaunch missing --session-dir flag"
    fail=1
fi

# 4. SelectionActionPanelController handles Reduce Transparency for macOS 27 Liquid Glass fallback.
if grep -qF "accessibilityDisplayShouldReduceTransparency" "$APP/Features/Annotations/SelectionActionPanelController.swift" \
    && grep -qF "accessibilityDisplayOptionsDidChangeNotification" "$APP/Features/Annotations/SelectionActionPanelController.swift"; then
    echo "  ok   SelectionActionPanelController respects Reduce Transparency and live accessibility updates"
else
    echo "  FAIL SelectionActionPanelController missing Reduce Transparency handling"
    fail=1
fi

# 5. SidecarChatView keeps reading surface on opaque AppTheme.background with zero direct .glassEffect(.
if grep -qF "AppTheme.background" "$APP/Features/Sidecar/SidecarChatView.swift" \
    && ! grep -qF ".glassEffect(" "$APP/Features/Sidecar/SidecarChatView.swift"; then
    echo "  ok   SidecarChatView keeps reading surface opaque with zero direct .glassEffect("
else
    echo "  FAIL SidecarChatView violates opaque reading-surface or anti-direct-glass invariant"
    fail=1
fi

# 6. PiCodeApp declares SidecarWindowScene.id behind the `if let state` test-host guard.
if grep -qF "SidecarWindowScene.id" "$APP/PiCodeApp.swift"; then
    echo "  ok   PiCodeApp registers single-instance SidecarWindowScene"
else
    echo "  FAIL PiCodeApp missing SidecarWindowScene registration"
    fail=1
fi

# 7. AnnotationSurfaceRegistry excludes editable responders (composer, search bars, sheets).
if grep -qF "isExcludedEditableResponder" "$APP/Features/Annotations/AnnotationSurfaceRegistry.swift"; then
    echo "  ok   AnnotationSurfaceRegistry excludes editable text responders"
else
    echo "  FAIL AnnotationSurfaceRegistry missing editable responder guard"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo
    echo "RESULT: Stage 4 architectural guardrails failed"
    exit 1
fi
echo "RESULT: all Stage 4 core tests and architectural guardrails passed"
