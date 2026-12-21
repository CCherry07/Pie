#!/bin/bash
#
# Stage 6 core verification harness (zero third-party SPM dependencies).
#
#   ./Tools/SmokeTest/run-stage6-core.sh
#
set -euo pipefail
cd "$(dirname "$0")/../.." || exit 1
ROOT="$PWD"
APP="$ROOT/PiCode"
TMP="${TMPDIR:-/tmp}"
OUT="${TMP%/}/picode-stage6-core-test"
SDK="$(xcrun --show-sdk-path --sdk macosx)"

rm -rf "$OUT"
mkdir -p "$OUT"

# shellcheck disable=SC2046
SOURCES=$(find "$APP/Models" "$APP/Harness" "$APP/Services" "$APP/Shared" -name '*.swift' ! -name 'UsageBudgetService.swift' ! -name 'FileRenderModels.swift')

swiftc -Onone -g -sdk "$SDK" -target "$(uname -m)-apple-macos27.0" -swift-version 6 \
  -o "$OUT/picode-stage6-core" \
  Tools/SmokeTest/Stage6CoreTest.swift $SOURCES

"$OUT/picode-stage6-core" "$@"

echo "== Stage 6 architectural guardrails =="
fail=0

for file in \
    "$APP/Models/WorktreeModels.swift" \
    "$APP/Services/GitWorktreeService.swift" \
    "$APP/Services/GitCheckpointService.swift" \
    "$APP/Services/GitWriteService.swift" \
    "$APP/Services/GitHubCLIService.swift"; do
    if [ -f "$file" ] && ! grep -qE "^import (SwiftTerm|Textual|STTextView|CodeEdit|KeyboardShortcuts)" "$file"; then
        echo "  ok   $(basename "$file") keeps zero third-party SPM dependencies"
    else
        echo "  FAIL $(basename "$file") missing or imports third-party SPM module"
        fail=1
    fi
done

if grep -qF "SessionIndex.groupByProject" "$APP/Services/SessionCatalogDatabase.swift" \
    && grep -qF "GitWorktreeLocator.resolveGroupingProjectPath" "$APP/Services/SessionIndex.swift"; then
    echo "  ok   SessionIndex and SessionCatalogDatabase share zero-subprocess worktree grouping"
else
    echo "  FAIL Worktree grouping drift between SessionIndex and SessionCatalogDatabase"
    fail=1
fi

if grep -qF "checkExternalChangesAsync" "$APP/Features/Session/PiSessionController.swift" \
    && grep -qF "maxUntrackedFileBytes" "$APP/Services/GitCheckpointService.swift"; then
    echo "  ok   Turn checkpoints guard oversized untracked files and sync SharedDocumentStore"
else
    echo "  FAIL Checkpoint large-file guard or SharedDocumentStore sync missing"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo
    echo "RESULT: Stage 6 architectural guardrails failed"
    exit 1
fi
echo "RESULT: all Stage 6 core tests and architectural guardrails passed"
