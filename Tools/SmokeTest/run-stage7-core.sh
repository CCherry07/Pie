#!/bin/bash
#
# Stage 7 Interactive Permissions core verification harness (zero third-party SPM dependencies).
#
#   ./Tools/SmokeTest/run-stage7-core.sh
#
set -euo pipefail
cd "$(dirname "$0")/../.." || exit 1
ROOT="$PWD"
APP="$ROOT/PiCode"
TMP="${TMPDIR:-/tmp}"
OUT="${TMP%/}/picode-stage7-core-test"
SDK="$(xcrun --show-sdk-path --sdk macosx)"

rm -rf "$OUT"
mkdir -p "$OUT"

# shellcheck disable=SC2046
SOURCES=$(find "$APP/Models" "$APP/Harness" "$APP/Services" "$APP/Shared" -name '*.swift' ! -name 'UsageBudgetService.swift' ! -name 'FileRenderModels.swift')

swiftc -Onone -g -sdk "$SDK" -target "$(uname -m)-apple-macos27.0" -swift-version 6 \
  -o "$OUT/picode-stage7-core" \
  Tools/SmokeTest/Stage7CoreTest.swift $SOURCES

"$OUT/picode-stage7-core" "$@"

echo "== Stage 7 architectural & security guardrails =="
fail=0

for file in \
    "$APP/Models/PermissionModels.swift" \
    "$APP/Services/PiPermissionsService.swift"; do
    if [ -f "$file" ] && ! grep -qE "^import (SwiftTerm|Textual|STTextView|CodeEdit|KeyboardShortcuts)" "$file"; then
        echo "  ok   $(basename "$file") keeps zero third-party SPM dependencies"
    else
        echo "  FAIL $(basename "$file") missing or imports third-party SPM module"
        fail=1
    fi
done

if grep -qF "if controller.supportsPermissions" "$APP/Features/Composer/ComposerPermissionControl.swift"; then
    echo "  ok   ComposerPermissionControl hides cleanly when connected to legacy Pi without permissions capability"
else
    echo "  FAIL ComposerPermissionControl missing supportsPermissions compatibility gate"
    fail=1
fi

if grep -qF "PermissionApprovalBanner(controller: controller)" "$APP/Features/Session/SessionView.swift" \
    && grep -qF "!pendingPermissionRequests.isEmpty" "$APP/Features/Session/PiSessionController.swift"; then
    echo "  ok   Inline PermissionApprovalBanner wired into SessionView tray and .needsInput attention state"
else
    echo "  FAIL PermissionApprovalBanner or .needsInput linkage missing"
    fail=1
fi

if grep -qF "PiFileLock.withExclusiveLock" "$APP/Services/PiPermissionsService.swift"; then
    echo "  ok   PiPermissionsService uses exclusive .lock protocol matching pi-rs SettingsManager"
else
    echo "  FAIL PiPermissionsService missing exclusive file lock"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo
    echo "RESULT: Stage 7 architectural guardrails failed"
    exit 1
fi
echo "RESULT: all Stage 7 core tests and architectural guardrails passed"
