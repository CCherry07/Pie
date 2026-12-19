#!/bin/bash
#
# Verifies Stage 3 zero-dependency core models, preferences persistence, and
# architectural boundary guardrails (SPM isolation, legacy chrome removal,
# Reduce Transparency fallbacks, anti-glass reading surfaces, XCTest guards).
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

echo "== Stage 3 architectural guardrails =="
fail=0

# 1. KeyboardShortcuts SPM isolation: ONLY allowed in Features/Shortcuts/ (and PiCodeApp.swift if needed).
LEAKED_KS="$(grep -rn "import KeyboardShortcuts" "$APP" \
    | grep -v "^$APP/Features/Shortcuts/" \
    | grep -v "^$APP/PiCodeApp.swift:" || true)"
if [ -n "$LEAKED_KS" ]; then
    echo "  FAIL KeyboardShortcuts leaked outside Features/Shortcuts/:"
    printf '%s\n' "$LEAKED_KS" | sed 's/^/       /'
    fail=1
else
    echo "  ok   KeyboardShortcuts is strictly isolated to Features/Shortcuts/"
fi

# 2. Deleted legacy chrome symbols must have zero occurrences under PiCode/.
for sym in WindowVibrancy TitlebarDragNSView AppRail WindowChromeMetrics isSettingsPresented SidebarColumnBackground; do
    HITS="$(grep -rn "\b${sym}\b" "$APP" || true)"
    if [ -n "$HITS" ]; then
        echo "  FAIL legacy chrome symbol '$sym' still referenced:"
        printf '%s\n' "$HITS" | sed 's/^/       /'
        fail=1
    else
        echo "  ok   legacy symbol '$sym' is completely removed"
    fi
done

# 3. Reduce Transparency fallback coverage across SwiftUI and AppKit glass layers.
for file in \
    "$APP/Shared/UI/LiquidGlass.swift" \
    "$APP/Features/Composer/ComposerView.swift" \
    "$APP/Features/Session/SessionView.swift"; do
    if grep -qF "accessibilityReduceTransparency" "$file"; then
        echo "  ok   Reduce Transparency handled in ${file#"$APP/"}"
    else
        echo "  FAIL missing accessibilityReduceTransparency in ${file#"$APP/"}"
        fail=1
    fi
done

if grep -qF "accessibilityDisplayShouldReduceTransparency" "$APP/Features/Composer/ComposerCompletionPanelController.swift"; then
    echo "  ok   Reduce Transparency handled in AppKit ComposerCompletionPanelController.swift"
else
    echo "  FAIL missing accessibilityDisplayShouldReduceTransparency in ComposerCompletionPanelController.swift"
    fail=1
fi

# 4. Anti-glass guardrail: high-density reading/editing panes stay opaque high-contrast.
for file in \
    "$APP/Features/Conversation/ConversationView.swift" \
    "$APP/Features/Inspector/CodeEditorTabView.swift" \
    "$APP/Features/Inspector/DiffReviewView.swift" \
    "$APP/Features/Session/TerminalPanel.swift"; do
    if grep -qF ".glassEffect(" "$file"; then
        echo "  FAIL direct .glassEffect( found in opaque reading view ${file#"$APP/"}"
        fail=1
    else
        echo "  ok   opaque reading view ${file#"$APP/"} has no direct .glassEffect("
    fi
done
if grep -qF '.keyboardShortcut("f", modifiers: .command)' "$APP/Features/Inspector/DiffReviewView.swift"; then
    echo "  FAIL DiffReviewView uses window-wide .keyboardShortcut(\"f\", modifiers: .command) instead of focus-scoped monitor"
    fail=1
else
    echo "  ok   DiffReviewView does not attach window-wide ⌘F shortcut"
fi
for file in \
    "$APP/Features/Conversation/ConversationView.swift" \
    "$APP/Features/Inspector/CodeEditorTabView.swift" \
    "$APP/Features/Inspector/DiffReviewView.swift"; do
    if grep -qF "AppTheme.background" "$file"; then
        echo "  ok   opaque AppTheme.background preserved in ${file#"$APP/"}"
    else
        echo "  FAIL AppTheme.background missing in ${file#"$APP/"}"
        fail=1
    fi
done

# 5. PiCodeApp guards MenuBarExtra and GlobalShortcutsManager under isRunningUnitTests.
if python3 - "$APP/PiCodeApp.swift" <<'PY'
import sys
text = open(sys.argv[1]).read()
guard_pos = text.find("if Self.isRunningUnitTests")
shortcuts_pos = text.find("shortcutsManager.install(")
menubar_guard = "state?.preferences.showMenuBarExtra ?? false" in text
if guard_pos == -1 or shortcuts_pos == -1 or not (guard_pos < shortcuts_pos) or not menubar_guard:
    sys.exit(1)
PY
then
    echo "  ok   PiCodeApp guards MenuBarExtra and GlobalShortcutsManager under isRunningUnitTests"
else
    echo "  FAIL PiCodeApp unit-test guards for MenuBarExtra / GlobalShortcutsManager are broken"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo
    echo "RESULT: Stage 3 architectural guardrails failed"
    exit 1
fi
echo "RESULT: all Stage 3 core tests and architectural guardrails passed"
