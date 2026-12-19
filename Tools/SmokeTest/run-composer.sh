#!/bin/bash
#
# Composer verification harness.
#
#   ./Tools/SmokeTest/run-composer.sh
#
# Two halves:
#
#   1. Source structure checks: STTextView isolation, control row wiring/order,
#      metrics, overlay layout, highlight plugin, caret-anchored completion panel,
#      and smart paste folding chips.
#   2. Automated XCTest suite (`PiCodeTests/ComposerTests`) via xcodebuild:
#      key arbitration matrix, IME marked-text preemption, mid-text multiline
#      `@` trigger & non-mutating TextKit 2 highlighting, undo/copy invariants,
#      completion panel flip/clamp geometry, and paste folding/plain-text bypass.
#
set -euo pipefail
cd "$(dirname "$0")/../.." || exit 1
ROOT="$PWD"

PREFERENCES="$ROOT/PiCode/Services/PreferencesStore.swift"
COMPOSER="$ROOT/PiCode/Features/Composer/ComposerView.swift"
TEXTVIEW="$ROOT/PiCode/Features/Composer/ComposerTextView.swift"
PLUGIN="$ROOT/PiCode/Features/Composer/ComposerTokenHighlightPlugin.swift"
PANEL="$ROOT/PiCode/Features/Composer/ComposerCompletionPanelController.swift"
PASTE="$ROOT/PiCode/Features/Composer/ComposerPasteHandler.swift"
ARBITRATOR="$ROOT/PiCode/Features/Composer/ComposerKeyArbitrator.swift"
SCANNER="$ROOT/PiCode/Features/Composer/ComposerTriggerScanner.swift"
PROJECT_MODEL="$ROOT/PiCode/Models/Project.swift"
SESSION="$ROOT/PiCode/Features/Session/SessionView.swift"
CONVERSATION="$ROOT/PiCode/Features/Conversation/ConversationView.swift"
COLUMN="$ROOT/PiCode/Features/Conversation/ConversationLayout.swift"

echo "== composer structure checks =="
fail=0
check_source() {
    if grep -qF "$2" "$1"; then
        echo "  ok   $3"
    else
        echo "  FAIL $3"
        fail=1
    fi
}
check_absent() {
    if grep -qF "$2" "$1"; then
        echo "  FAIL $3"
        fail=1
    else
        echo "  ok   $3"
    fi
}

check_source "$PREFERENCES" 'case returnKey' "SendKey still has a Return-sends mode"
check_source "$PREFERENCES" 'case commandReturn' "SendKey still has a Command-Return-sends mode"
check_absent "$PREFERENCES" 'case shiftReturn' "SendKey has no third mode the harness would miss"

# STTextView architecture & dependency isolation
check_source "$TEXTVIEW" 'import STTextView' "ComposerTextView is backed by STTextView"
check_source "$TEXTVIEW" 'ComposerKeyArbitrator.resolve(' "ComposerTextView delegates key arbitration"
check_source "$TEXTVIEW" 'onPastePayload' "ComposerTextView intercepts paste payloads"
check_source "$PLUGIN" 'STPlugin' "ComposerTokenHighlightPlugin conforms to STPlugin"
check_source "$PLUGIN" 'addRenderingAttribute' "Token highlights use ephemeral TextKit 2 rendering attributes"
check_source "$PANEL" 'static func panelFrame(' "Completion panel exposes pure positioning math"
check_source "$PASTE" 'enum ComposerPasteHandler' "ComposerPasteHandler classifies paste payloads"
check_source "$ARBITRATOR" 'enum ComposerKeyArbitrator' "ComposerKeyArbitrator is isolated for testing"
check_source "$SCANNER" 'enum ComposerTriggerScanner' "ComposerTriggerScanner handles UTF-16 triggers"
check_source "$PROJECT_MODEL" 'static func pastedSnippet(' "Attachment supports folded pasted text snippets"
check_source "$PROJECT_MODEL" 'var isPastedSnippet: Bool = false' "Attachment tracks isPastedSnippet metadata"

if grep -rn "import STTextView" "$ROOT/PiCode/Models" "$ROOT/PiCode/Services" "$ROOT/PiCode/Shared" >/dev/null 2>&1; then
    echo "  FAIL STTextView leaked into Models/Services/Shared"
    fail=1
else
    echo "  ok   STTextView is confined to Features/Composer"
fi

# Composer chrome & control row structure
check_source "$COMPOSER" 'ComposerAccessControl(controller: controller)' "access/trust sits in the control row"
check_source "$COMPOSER" 'iconButton("add-01"' "attach sits in the control row"
check_source "$COMPOSER" 'in: RoundedRectangle(cornerRadius: ComposerMetrics.cornerRadius' \
    "the box is the only filled shape, at ComposerMetrics.cornerRadius"
check_source "$COMPOSER" 'onFollowUp: { send(delivery: .followUp) }' "Option-Return can queue a follow-up"
check_source "$COMPOSER" 'onPastePayload: handlePastePayload' "ComposerView wires smart paste handling"
check_source "$COMPOSER" 'ComposerTokenHighlightPlugin()' "ComposerView installs the token highlight plugin"
check_source "$COMPOSER" 'ComposerCompletionPanelController()' "ComposerView uses the caret-anchored completion panel"
check_source "$COMPOSER" 'expandSnippetIntoEditor(' "Pasted snippet popover can expand back into the editor"
check_absent "$COMPOSER" 'Send as steering message' "the steering/follow-up dropdown is gone"
check_absent "$COMPOSER" 'queued", systemImage: "list.bullet"' "the queue pill is gone"
check_absent "$COMPOSER" 'Label("Interrupt"' "the separate interrupt button is gone"
check_absent "$SESSION" '.background(.bar)' "there is no container background behind the composer"

# Floating overlay & column alignment
check_absent "$SESSION" 'ExtensionStatusBar' "no status line under the composer"
check_source "$SESSION" 'placement: .belowEditor' "a widget Pi placed below the editor is still shown"
check_source "$SESSION" '.overlay { composerLayer }' "the composer is an overlay on the transcript"
check_source "$SESSION" 'bottomInset: composerHeight' "the transcript is told how tall the overlay is"
check_source "$CONVERSATION" 'bottomInset: CGFloat = 0' "the transcript takes a bottom inset"
check_source "$CONVERSATION" '.frame(height: 8 + bottomInset)' "the inset is room inside the bottom anchor"
check_source "$SESSION" 'ConversationColumn { composerStack }' "the composer is laid out in the transcript's column"
check_source "$CONVERSATION" 'ConversationColumn {' "the transcript's rows are laid out in that column"
check_source "$COLUMN" 'static var maxColumnWidth' "the column's own cap is derived from the content width"

# Metrics
check_source "$COMPOSER" 'static func boxHeight(forEditor' "the box's height is derivable"
check_source "$COMPOSER" '.padding(.horizontal, ComposerMetrics.boxHorizontalPadding)' "the box's side padding is a metric"
check_source "$COMPOSER" '.padding(.top, ComposerMetrics.boxTopPadding)' "the box's top padding is a metric"
check_source "$COMPOSER" '.padding(.bottom, ComposerMetrics.boxBottomPadding)' "the box's bottom padding is a metric"
check_source "$COMPOSER" 'controlRow.padding(.top, ComposerMetrics.editorControlGap)' "the gap above the control row is a metric"
check_absent "$COMPOSER" '.padding(.horizontal, 9)' "no literal box padding is left behind"

# Editor sizing
check_source "$TEXTVIEW" 'func sizeThatFits' "the editor reports the height it needs"
check_source "$TEXTVIEW" 'static let minimumLines = 2' "the editor never drops below two lines"
check_source "$TEXTVIEW" 'static let maximumLines = 6' "the editor scrolls after six lines"
check_source "$COMPOSER" 'ComposerMetrics.editorMaxHeight' "the editor is clamped to the six-line metric"

# Order on the row: attach (add-01) left, access, model+reasoning, send right.
python3 - "$COMPOSER" <<'PY'
import sys
source = open(sys.argv[1]).read()
row = source[source.index('private var controlRow'):source.index('private func startDictation')]
order = ['iconButton("add-01"', 'ComposerAccessControl(controller: controller)', 'modelThinkingMenu', 'primaryActionButton']
positions = [row.find(token) for token in order]
if all(p >= 0 for p in positions) and positions == sorted(positions):
    print("  ok   the row reads attach · access · model+reasoning · send")
else:
    print("  FAIL the row order changed:", dict(zip(order, positions)))
    sys.exit(1)
PY
if [ $? -ne 0 ]; then
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo
    echo "RESULT: composer structure checks failed"
    exit 1
fi

echo
echo "== PiCodeTests/ComposerTests =="
xcodebuild test \
    -project "$ROOT/PiCode.xcodeproj" \
    -scheme PiCode \
    -destination 'platform=macOS' \
    -skipPackagePluginValidation \
    -only-testing:PiCodeTests/ComposerTests
