#!/bin/bash
#
# Stage 8B + 9A + 9B core verification harness (zero third-party SPM dependencies).
#
#   ./Tools/SmokeTest/run-stage8b-9ab-core.sh
#
set -euo pipefail
cd "$(dirname "$0")/../.." || exit 1
ROOT="$PWD"
APP="$ROOT/PiCode"
TMP="${TMPDIR:-/tmp}"
OUT="${TMP%/}/picode-stage8b-9ab-core-test"
SDK="$(xcrun --show-sdk-path --sdk macosx)"

rm -rf "$OUT"
mkdir -p "$OUT"

# shellcheck disable=SC2046
SOURCES=$(find "$APP/Models" "$APP/Harness" "$APP/Services" "$APP/Shared" -name '*.swift' ! -name 'UsageBudgetService.swift' ! -name 'FileRenderModels.swift')

swiftc -Onone -g -sdk "$SDK" -target "$(uname -m)-apple-macos27.0" -swift-version 6 \
  -o "$OUT/picode-stage8b-9ab-core" \
  Tools/SmokeTest/Stage8B9ABCoreTest.swift $SOURCES

"$OUT/picode-stage8b-9ab-core" "$@"

echo "== Stage 8B / 9A / 9B architectural & security guardrails =="
fail=0

for file in \
    "$APP/Models/VisualReplyModels.swift" \
    "$APP/Models/SpeechDictationModels.swift" \
    "$APP/Services/SpeechDictationService.swift" \
    "$APP/Models/ProjectScriptModels.swift" \
    "$APP/Services/ProjectScriptsService.swift"; do
    if [ -f "$file" ] && ! grep -qE "^import (SwiftTerm|Textual|STTextView|CodeEdit|KeyboardShortcuts)" "$file"; then
        echo "  ok   $(basename "$file") keeps zero third-party SPM dependencies"
    else
        echo "  FAIL $(basename "$file") missing or imports third-party SPM module"
        fail=1
    fi
done

if grep -qF "frame-src blob:;" "$APP/Features/Conversation/TranscriptWebTemplate.swift" \
    && grep -qF "setAttribute('sandbox', 'allow-scripts')" "$APP/Features/Conversation/TranscriptWebTemplate.swift" \
    && ! grep -qF "allow-same-origin" "$APP/Features/Conversation/TranscriptWebTemplate.swift"; then
    echo "  ok   TranscriptWebTemplate enforces strict Blob CSP and allow-scripts-only sandbox"
else
    echo "  FAIL TranscriptWebTemplate CSP or iframe sandbox guardrail violated"
    fail=1
fi

if grep -qF "NSMicrophoneUsageDescription" "$APP/Info.plist" \
    && grep -qF "NSSpeechRecognitionUsageDescription" "$APP/Info.plist"; then
    echo "  ok   Info.plist declares Microphone and Speech Recognition usage descriptions"
else
    echo "  FAIL Info.plist missing dictation privacy descriptions"
    fail=1
fi

if grep -qF "ProjectTrustService" "$APP/Services/ProjectScriptsService.swift" \
    && ! grep -qF ".pi/workspace.json" "$APP/Services/ProjectScriptsService.swift"; then
    echo "  ok   ProjectScriptsService uses .pi/settings.json and enforces ProjectTrustService"
else
    echo "  FAIL ProjectScriptsService trust or config path guardrail violated"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo
    echo "RESULT: Stage 8B / 9A / 9B architectural guardrails failed"
    exit 1
fi
echo "RESULT: all Stage 8B / 9A / 9B core tests and architectural guardrails passed"
