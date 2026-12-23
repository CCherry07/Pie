#!/usr/bin/env bash
#
# Measures the sidebar's one visual promise: a session title starts where its
# project's name starts. Renders the real layout in a window and captures that
# window itself, so it needs a GUI session (not SSH) but no screen-recording
# permission.
#
# Run: ./Tools/SmokeTest/run-sidebar-align.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

WORK="${TMPDIR:-/tmp%/}/picode-sidebar-align"
rm -rf "$WORK"
mkdir -p "$WORK"

# Compile against the real metrics rather than a copy of the numbers.
python3 - "$ROOT/PiCode/Features/Sidebar/SidebarView.swift" "$ROOT/PiCode/Shared/UI/Typography.swift" "$WORK/SidebarStyle.swift" <<'PY'
import sys
source, typography, destination = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(source).read()
start = text.index('enum SidebarStyle')
end = text.index('struct SidebarView')
shared = open(typography).read()
open(destination, 'w').write('import SwiftUI\n\n' + shared + '\n' + text[start:end])
PY

echo "== the view wires the metrics the way the measurement assumes =="
fail=0
check_source() {
    if grep -qF "$2" "$1"; then
        echo "  ok   $3"
    else
        echo "  FAIL $3"
        fail=1
    fi
}
SIDEBAR="$ROOT/PiCode/Features/Sidebar/SidebarView.swift"
check_source "$SIDEBAR" '.frame(width: SidebarStyle.projectIconSize' \
    "the project glyph has a fixed width, so the indent is exact"
check_source "$SIDEBAR" '.padding(.leading, SidebarStyle.titleIndent)' \
    "the empty-state line is indented past the glyph"
# SessionRow's leading 11pt slot is shared with the folder glyph above it
# (fixed `projectIconSize` frame at `-projectIconOffset`), rendering attention
# strictly in priority order: `.needsInput` > `isRunning` > `.failed` > `.unreadDone`.
if python3 - "$SIDEBAR" <<'PY'
import sys
text = open(sys.argv[1]).read()
start = text.index("struct SessionRow")
section = text[start:]
order = [
    "if attention == .needsInput",
    "else if state.isRunning(session)",
    "else if attention == .failed",
    "else if attention == .unreadDone",
]
positions = [section.find(marker) for marker in order]
if any(p == -1 for p in positions) or positions != sorted(positions):
    sys.exit(1)
slot_end = section.find(".offset(x: -SidebarStyle.projectIconOffset)", positions[0])
if slot_end == -1 or "width: SidebarStyle.projectIconSize" not in section[positions[0]:slot_end]:
    sys.exit(1)
PY
then
    echo "  ok   SessionRow's 11pt leading slot enforces needsInput > running > failed > unreadDone"
else
    echo "  FAIL SessionRow's leading slot is missing the fixed 11pt frame or priority order"
    fail=1
fi
check_source "$SIDEBAR" '.font(SidebarStyle.rowFont)' \
    "the shared row font is what both use"
check_source "$SIDEBAR" '.sidebarRow(fill: isNewChatHovering' \
    "New chat is a list row, drawn with the project rows' own chrome"
check_source "$SIDEBAR" 'state.newChatInCurrentProject' \
    "the New chat row starts in the project the user is already in"
check_source "$SIDEBAR" 'onOpenPalette' \
    "the search icon raises the command palette"
check_source "$SIDEBAR" 'SidebarHeader(state: state, onOpenPalette: onOpenPalette)' \
    "search sits in the sidebar's own header line"
check_source "$SIDEBAR" 'SidebarFooterBar(state: state, onOpenSettings: onOpenSettings)' \
    "compact sidebar footer bar is mounted via safeAreaInset"
if grep -qF 'SidebarColumnBackground' "$SIDEBAR"; then
    echo "  FAIL SidebarColumnBackground should be removed for native NavigationSplitView glass sidebar"
    fail=1
else
    echo "  ok   sidebar uses native NavigationSplitView material (no SidebarColumnBackground)"
fi
check_source "$SIDEBAR" 'state.toggleCollapsed(project: project)' \
    "clicking a project folds its chats (no chevron to click)"
check_source "$SIDEBAR" 'state.showsChats(of: project)' \
    "a folded project hides its chats"
check_source "$SIDEBAR" '.offset(x: -SidebarStyle.projectIconOffset)' \
    "the project glyph is shifted to its own mark beside the search field"
# The menu is one weight: normal. Anything heavier in text styles is a regression —
# a heading shouts, and the whole design is that a project is not a heading.
# Allow explicit `.fontWeight(.regular)` and the disclosure chevron glyph inside
# `collapseToggle`.
WEIGHT_OFFENDERS="$(python3 - "$SIDEBAR" <<'PY'
import re, sys
lines = open(sys.argv[1]).read().splitlines()
pat = re.compile(r'weight:\s*\.(medium|semibold|bold|heavy|black|ultraLight|thin|light)|\.bold\(\)|fontWeight\(\s*\.(medium|semibold|bold|heavy|black|ultraLight|thin|light)\s*\)')
offenders = []
for i, line in enumerate(lines):
    if not pat.search(line):
        continue
    prev = lines[i - 1] if i > 0 else ""
    if 'Image(systemName: "chevron.right")' in prev or 'Image(systemName: "chevron.right")' in line:
        continue
    offenders.append(f"{i + 1}: {line}")
if offenders:
    print("\n".join(offenders))
PY
)"
if [ -n "$WEIGHT_OFFENDERS" ]; then
    echo "  FAIL the sidebar uses a weight other than regular:"
    printf '%s\n' "$WEIGHT_OFFENDERS" | sed 's/^/       /'
    fail=1
else
    echo "  ok   every text style in the sidebar is regular weight"
fi
# The rhythm is the list's: a row may not pad itself vertically (that also grows
# its highlight, because `listRowBackground` fills the whole cell). The one
# allowed exception is the 0.5pt–1pt trim on the highlight shape itself, which
# shrinks the pill instead of growing the cell and leaves a gap between rows.
CHROME="$(sed -n '/struct SidebarRowChrome/,/^}/p' "$SIDEBAR")"
OFFENDERS="$(printf '%s' "$CHROME" | grep -E '\.padding\(\.(top|bottom|vertical)' | grep -vE '\.padding\(\.vertical, (0\.5|1)\)' || true)"
if [ -n "$OFFENDERS" ]; then
    echo "  FAIL the shared row chrome pads its row vertically, so the rhythm is not uniform"
    printf '%s\n' "$OFFENDERS" | sed 's/^/       /'
    fail=1
else
    echo "  ok   the shared chrome only trims the highlight, so every row is on one pitch"
fi
# The rule above the footer is gone on purpose: the list and the footer share the
# column's background, and the gap is the separation. No Divider is expected in
# the column. Only the SidebarView *column* counts — a row's context menu draws
# its own rules, and those are the menu's, not the column's.
COLUMN="$(sed -n '/^struct SidebarView/,/^\/\/ MARK: - Project row/p' "$SIDEBAR")"
DIVIDERS="$(printf '%s\n' "$COLUMN" | grep -cE '^[[:space:]]*Divider\(\)' || true)"
if [ "$DIVIDERS" = 0 ]; then
    echo "  ok   the column draws no rules; the background is the only separation"
else
    echo "  FAIL the column draws $DIVIDERS Divider(s); none is expected"
    fail=1
fi
if grep -qE 'Section[ ({]' "$SIDEBAR"; then
    echo "  FAIL a project is still a Section (the sidebar turns those into a collapsible group with a chevron)"
    fail=1
else
    echo "  ok   projects are rows, so there is no disclosure chevron"
fi
if grep -qF 'Text("\(project.sessions.count)")' "$SIDEBAR"; then
    echo "  FAIL a project row still shows its session count"
    fail=1
else
    echo "  ok   the session count is gone from the project row"
fi
if grep -q 'bubble.left' "$SIDEBAR"; then
    echo "  FAIL a session row still draws a chat glyph"
    fail=1
else
    echo "  ok   session rows draw no chat glyph"
fi
if grep -q 'messageCount) messages' "$SIDEBAR"; then
    echo "  FAIL a session row still shows a message count"
    fail=1
elif python3 - "$SIDEBAR" <<'PY'
import sys
text = open(sys.argv[1]).read()
row = text[text.index("struct SessionRow"):]
guard = row.find("if !isHovering {")
diff_pos = row.find("state.diffSummary(for: session)")
rel_pos = row.find("Format.relativeTime(session.updatedAt)")
active_pos = row.find("state.hasActiveController(for: session)")
if guard == -1 or diff_pos == -1 or rel_pos == -1 or active_pos == -1:
    sys.exit(1)
if not (guard < diff_pos and guard < active_pos < rel_pos):
    sys.exit(1)
PY
then
    echo "  ok   message counts stay hidden; resting micro-metadata shows only for active controllers and hides on hover"
else
    echo "  FAIL resting micro-metadata is not gated on !isHovering and active controllers"
    fail=1
fi
if [ "$fail" -ne 0 ]; then
    echo
    echo "RESULT: the sidebar source no longer matches what this harness measures"
    exit 1
fi

echo
echo "== measure what macOS actually renders =="
SDK="$(xcrun --show-sdk-path --sdk macosx)"
swiftc -sdk "$SDK" -target "$(uname -m)-apple-macos27.0" -swift-version 6 \
    "$ROOT/PiCode/Shared/UI/ThemePalette.swift" \
    "$ROOT/PiCode/Shared/UI/AppTheme.swift" \
    "$WORK/SidebarStyle.swift" "$ROOT/Tools/SmokeTest/WindowPixels.swift" \
    "$ROOT/Tools/SmokeTest/SidebarAlignTest.swift" \
    -o "$WORK/sidebar-align" 2>&1 | grep -v "deprecated in macOS 14" || true

"$WORK/sidebar-align"
