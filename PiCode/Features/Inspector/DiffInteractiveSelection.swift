//
//  DiffInteractiveSelection.swift
//  PiCode
//
//  Shared cross-line character-level selection engine, frame tracker,
//  comment anchoring helpers, and Equatable interactive Unified/Split diff
//  rows shared across `DiffReviewView`, `TurnDiffReviewView`, and
//  `ToolDiffReviewView`.
//

import AppKit
import SwiftUI

enum DiffInteractiveCanvas {
    static let coordinateSpaceName = "diffCanvas"
}

struct DiffCanvasLineKey: Hashable, Sendable {
    var scopeID: String
    var lineID: Int
}

struct DiffDragSelection: Equatable, Sendable {
    let scopeID: String
    let startLineID: Int
    let currentLineID: Int
    let startUTF16Offset: Int?
    let currentUTF16Offset: Int?
    let forcedSide: DiffReviewComment.Side?
}

struct DiffResolvedSelectionSnapshot: Equatable, Sendable {
    static let empty = DiffResolvedSelectionSnapshot()

    var highlightedRowIDs: Set<Int> = []
    var charRangesByLineID: [Int: DiffUTF16Range] = [:]

    func isRowHighlighted(lineID: Int) -> Bool {
        highlightedRowIDs.contains(lineID)
    }

    func charRange(for line: GitDiffLine) -> DiffUTF16Range? {
        charRangesByLineID[line.id]
    }

    static func characterSelection(
        slice: [GitDiffLine],
        startOffset: Int,
        endOffset: Int
    ) -> DiffResolvedSelectionSnapshot {
        guard !slice.isEmpty else { return .empty }
        var ranges: [Int: DiffUTF16Range] = [:]
        var rowHighlights: Set<Int> = []

        if slice.count == 1, let single = slice.first {
            let len = (single.text as NSString).length
            let lo = min(max(0, min(startOffset, endOffset)), len)
            let hi = min(max(0, max(startOffset, endOffset)), len)
            if hi > lo {
                ranges[single.id] = DiffUTF16Range(location: lo, length: hi - lo)
            } else {
                rowHighlights.insert(single.id)
            }
            return DiffResolvedSelectionSnapshot(
                highlightedRowIDs: rowHighlights,
                charRangesByLineID: ranges
            )
        }

        for (index, line) in slice.enumerated() {
            let len = (line.text as NSString).length
            if index == 0 {
                let lo = min(max(0, startOffset), len)
                if len > lo {
                    ranges[line.id] = DiffUTF16Range(location: lo, length: len - lo)
                } else {
                    rowHighlights.insert(line.id)
                }
            } else if index == slice.count - 1 {
                let hi = min(max(0, endOffset), len)
                if hi > 0 {
                    ranges[line.id] = DiffUTF16Range(location: 0, length: hi)
                } else {
                    rowHighlights.insert(line.id)
                }
            } else {
                if len > 0 {
                    ranges[line.id] = DiffUTF16Range(location: 0, length: len)
                } else {
                    rowHighlights.insert(line.id)
                }
            }
        }
        return DiffResolvedSelectionSnapshot(
            highlightedRowIDs: rowHighlights,
            charRangesByLineID: ranges
        )
    }
}

@MainActor
final class DiffRowFrameTracker {
    private static let maxEntriesPerScope = 2_000

    private var unifiedFrames: [String: [Int: ClosedRange<CGFloat>]] = [:]
    private var splitOldFrames: [String: [Int: ClosedRange<CGFloat>]] = [:]
    private var splitNewFrames: [String: [Int: ClosedRange<CGFloat>]] = [:]
    private var unifiedTextRects: [String: [Int: CGRect]] = [:]
    private var splitOldTextRects: [String: [Int: CGRect]] = [:]
    private var splitNewTextRects: [String: [Int: CGRect]] = [:]

    func reset(scopeID: String? = nil) {
        guard let scopeID else {
            unifiedFrames.removeAll(keepingCapacity: true)
            splitOldFrames.removeAll(keepingCapacity: true)
            splitNewFrames.removeAll(keepingCapacity: true)
            unifiedTextRects.removeAll(keepingCapacity: true)
            splitOldTextRects.removeAll(keepingCapacity: true)
            splitNewTextRects.removeAll(keepingCapacity: true)
            return
        }
        unifiedFrames.removeValue(forKey: scopeID)
        splitOldFrames.removeValue(forKey: scopeID)
        splitNewFrames.removeValue(forKey: scopeID)
        unifiedTextRects.removeValue(forKey: scopeID)
        splitOldTextRects.removeValue(forKey: scopeID)
        splitNewTextRects.removeValue(forKey: scopeID)
    }

    func setUnified(lineID: Int, scopeID: String = "", yRange: ClosedRange<CGFloat>) {
        if unifiedFrames[scopeID]?[lineID] == yRange { return }
        if (unifiedFrames[scopeID]?.count ?? 0) > Self.maxEntriesPerScope {
            unifiedFrames[scopeID]?.removeAll(keepingCapacity: true)
        }
        unifiedFrames[scopeID, default: [:]][lineID] = yRange
    }

    func setSplitOld(lineID: Int, scopeID: String = "", yRange: ClosedRange<CGFloat>) {
        if splitOldFrames[scopeID]?[lineID] == yRange { return }
        if (splitOldFrames[scopeID]?.count ?? 0) > Self.maxEntriesPerScope {
            splitOldFrames[scopeID]?.removeAll(keepingCapacity: true)
        }
        splitOldFrames[scopeID, default: [:]][lineID] = yRange
    }

    func setSplitNew(lineID: Int, scopeID: String = "", yRange: ClosedRange<CGFloat>) {
        if splitNewFrames[scopeID]?[lineID] == yRange { return }
        if (splitNewFrames[scopeID]?.count ?? 0) > Self.maxEntriesPerScope {
            splitNewFrames[scopeID]?.removeAll(keepingCapacity: true)
        }
        splitNewFrames[scopeID, default: [:]][lineID] = yRange
    }

    func setUnifiedTextRect(lineID: Int, scopeID: String = "", rect: CGRect) {
        if unifiedTextRects[scopeID]?[lineID] == rect { return }
        if (unifiedTextRects[scopeID]?.count ?? 0) > Self.maxEntriesPerScope {
            unifiedTextRects[scopeID]?.removeAll(keepingCapacity: true)
        }
        unifiedTextRects[scopeID, default: [:]][lineID] = rect
    }

    func setSplitOldTextRect(lineID: Int, scopeID: String = "", rect: CGRect) {
        if splitOldTextRects[scopeID]?[lineID] == rect { return }
        if (splitOldTextRects[scopeID]?.count ?? 0) > Self.maxEntriesPerScope {
            splitOldTextRects[scopeID]?.removeAll(keepingCapacity: true)
        }
        splitOldTextRects[scopeID, default: [:]][lineID] = rect
    }

    func setSplitNewTextRect(lineID: Int, scopeID: String = "", rect: CGRect) {
        if splitNewTextRects[scopeID]?[lineID] == rect { return }
        if (splitNewTextRects[scopeID]?.count ?? 0) > Self.maxEntriesPerScope {
            splitNewTextRects[scopeID]?.removeAll(keepingCapacity: true)
        }
        splitNewTextRects[scopeID, default: [:]][lineID] = rect
    }

    func textRect(
        for lineID: Int,
        scopeID: String = "",
        forcedSide: DiffReviewComment.Side?
    ) -> CGRect? {
        switch forcedSide {
        case .none: return unifiedTextRects[scopeID]?[lineID]
        case .old: return splitOldTextRects[scopeID]?[lineID]
        case .new, .context: return splitNewTextRects[scopeID]?[lineID]
        }
    }

    func lineID(
        atY y: CGFloat,
        scopeID: String = "",
        forcedSide: DiffReviewComment.Side?
    ) -> Int? {
        let bucket: [Int: ClosedRange<CGFloat>]? = switch forcedSide {
        case .none: unifiedFrames[scopeID]
        case .old: splitOldFrames[scopeID]
        case .new, .context: splitNewFrames[scopeID]
        }
        guard let bucket, !bucket.isEmpty else { return nil }

        var nearestID: Int?
        var nearestDistance = CGFloat.greatestFiniteMagnitude
        for (lineID, range) in bucket {
            if range.contains(y) {
                return lineID
            }
            let mid = (range.lowerBound + range.upperBound) / 2
            let distance = abs(mid - y)
            if distance < nearestDistance {
                nearestDistance = distance
                nearestID = lineID
            }
        }
        return nearestID
    }
}

// MARK: - Shared Selection & Comment Anchoring Helpers

enum DiffCommentAttachment {
    static func commentAnchor(for line: GitDiffLine) -> DiffCommentAnchor? {
        switch line.kind {
        case .addition:
            guard let newLine = line.newLine else { return nil }
            return DiffCommentAnchor(side: .new, lineNumber: newLine, linePreview: line.text, selectedLineIDs: [line.id])
        case .deletion:
            guard let oldLine = line.oldLine else { return nil }
            return DiffCommentAnchor(side: .old, lineNumber: oldLine, linePreview: line.text, selectedLineIDs: [line.id])
        case .context:
            guard let lineNumber = line.newLine ?? line.oldLine else { return nil }
            return DiffCommentAnchor(side: .context, lineNumber: lineNumber, linePreview: line.text, selectedLineIDs: [line.id])
        case .metadata, .hunk:
            return nil
        }
    }

    static func attachesToLine(
        side: DiffReviewComment.Side,
        endLineNumber: Int,
        line: GitDiffLine,
        forcedSide: DiffReviewComment.Side?
    ) -> Bool {
        guard line.kind != .metadata && line.kind != .hunk else { return false }
        if let forcedSide {
            switch forcedSide {
            case .old:
                return side == .old && line.oldLine == endLineNumber
            case .new:
                if side == .new { return line.newLine == endLineNumber }
                if side == .context { return line.kind == .context && (line.newLine ?? line.oldLine) == endLineNumber }
                return false
            case .context:
                return side == .context && line.kind == .context && (line.newLine ?? line.oldLine) == endLineNumber
            }
        }
        switch side {
        case .old:
            return line.oldLine == endLineNumber
        case .new:
            return line.newLine == endLineNumber
        case .context:
            return line.kind == .context && (line.newLine ?? line.oldLine) == endLineNumber
        }
    }

    static func commentAttachesToLine(
        _ comment: DiffReviewComment,
        line: GitDiffLine,
        forcedSide: DiffReviewComment.Side?
    ) -> Bool {
        attachesToLine(side: comment.side, endLineNumber: comment.endLineNumber, line: line, forcedSide: forcedSide)
    }

    static func composerMatchesLine(
        _ anchor: DiffCommentAnchor,
        line: GitDiffLine,
        forcedSide: DiffReviewComment.Side?
    ) -> Bool {
        if let lastLineID = anchor.lastLineID {
            return line.id == lastLineID
        }
        return attachesToLine(side: anchor.side, endLineNumber: anchor.endLineNumber, line: line, forcedSide: forcedSide)
    }

    static func commentsAttachedTo(
        line: GitDiffLine,
        in anchored: [DiffReviewComment]
    ) -> [DiffReviewComment] {
        anchored.filter { commentAttachesToLine($0, line: line, forcedSide: nil) }
    }

    static func splitRowComments(
        oldLine: GitDiffLine?,
        newLine: GitDiffLine?,
        in anchored: [DiffReviewComment]
    ) -> [DiffReviewComment] {
        var result: [DiffReviewComment] = []
        var seen: Set<UUID> = []
        if let oldLine {
            for comment in anchored where commentAttachesToLine(comment, line: oldLine, forcedSide: .old) {
                if seen.insert(comment.id).inserted { result.append(comment) }
            }
        }
        if let newLine {
            for comment in anchored where commentAttachesToLine(comment, line: newLine, forcedSide: .new) {
                if seen.insert(comment.id).inserted { result.append(comment) }
            }
        }
        return result
    }
}

@MainActor
enum DiffSelectionController {
    static func orderedCodeLines(
        visibleLines: [GitDiffLine],
        splitRows: [EnhancedSplitDiffRow],
        forcedSide: DiffReviewComment.Side?
    ) -> [GitDiffLine] {
        if let forcedSide {
            return splitRows.compactMap { row in
                guard case .pair(let oldLine, let newLine) = row.kind else { return nil }
                return forcedSide == .old ? oldLine : newLine
            }
        }
        return visibleLines.filter { $0.kind != .metadata && $0.kind != .hunk }
    }

    static func selectedCodeLines(
        between startID: Int,
        and endID: Int,
        in ordered: [GitDiffLine]
    ) -> [GitDiffLine] {
        guard let firstIdx = ordered.firstIndex(where: { $0.id == startID }) else { return [] }
        let secondIdx = ordered.firstIndex(where: { $0.id == endID }) ?? firstIdx
        let lower = min(firstIdx, secondIdx)
        let upper = max(firstIdx, secondIdx)
        return Array(ordered[lower...upper])
    }

    static func utf16Offset(
        at canvasPoint: CGPoint,
        lineID: Int,
        scopeID: String = "",
        orderedLines: [GitDiffLine],
        tracker: DiffRowFrameTracker,
        forcedSide: DiffReviewComment.Side?,
        wrapsText: Bool
    ) -> Int {
        guard let line = orderedLines.first(where: { $0.id == lineID }), !line.text.isEmpty else {
            return 0
        }
        guard let textRect = tracker.textRect(for: lineID, scopeID: scopeID, forcedSide: forcedSide) else {
            return 0
        }
        let localPoint = CGPoint(
            x: canvasPoint.x - textRect.minX,
            y: canvasPoint.y - textRect.minY
        )
        return DiffTextHitTester.utf16Offset(
            at: localPoint,
            in: line.text,
            maxWidth: textRect.width,
            wrapsText: wrapsText
        )
    }

    static func resolveGutterDragEnd(
        ordered: [GitDiffLine],
        startLineID: Int,
        resolvedEndID: Int,
        lastAnchorLineID: Int?,
        lastAnchorSide: DiffReviewComment.Side?,
        forcedSide: DiffReviewComment.Side?,
        isShiftHeld: Bool,
        forceSingleLine: Bool
    ) -> (anchor: DiffCommentAnchor, updatedLastAnchorLineID: Int?)? {
        let effectiveStartID: Int
        let effectiveEndID: Int
        let updatedLastAnchor: Int?

        if startLineID == resolvedEndID,
           !forceSingleLine,
           isShiftHeld,
           let anchorID = lastAnchorLineID,
           lastAnchorSide == forcedSide {
            effectiveStartID = anchorID
            effectiveEndID = startLineID
            updatedLastAnchor = lastAnchorLineID
        } else {
            effectiveStartID = startLineID
            effectiveEndID = resolvedEndID
            updatedLastAnchor = startLineID
        }

        let lines = selectedCodeLines(between: effectiveStartID, and: effectiveEndID, in: ordered)
        guard let selection = DiffCommentRangeBuilder.build(from: lines, forcedSide: forcedSide) else {
            return nil
        }
        let anchor = DiffCommentAnchor(
            selection: selection,
            firstLineID: lines.first?.id,
            lastLineID: lines.last?.id
        )
        return (anchor, updatedLastAnchor)
    }

    static func resolveCodeDragEnd(
        ordered: [GitDiffLine],
        startLineID: Int,
        endLineID: Int,
        startOffset: Int,
        endOffset: Int,
        forcedSide: DiffReviewComment.Side?
    ) -> (anchor: DiffCommentAnchor, firstLineID: Int?)? {
        guard let firstIdx = ordered.firstIndex(where: { $0.id == startLineID }) else { return nil }
        let secondIdx = ordered.firstIndex(where: { $0.id == endLineID }) ?? firstIdx

        let slice: [GitDiffLine]
        let normalizedStart: Int
        let normalizedEnd: Int
        if firstIdx < secondIdx {
            slice = Array(ordered[firstIdx...secondIdx])
            normalizedStart = startOffset
            normalizedEnd = endOffset
        } else if firstIdx > secondIdx {
            slice = Array(ordered[secondIdx...firstIdx])
            normalizedStart = endOffset
            normalizedEnd = startOffset
        } else {
            let line = ordered[firstIdx]
            slice = [line]
            normalizedStart = min(startOffset, endOffset)
            normalizedEnd = max(startOffset, endOffset)
            if normalizedStart == normalizedEnd && !line.text.isEmpty {
                return nil
            }
        }

        guard let selection = DiffCommentRangeBuilder.build(
            from: slice,
            forcedSide: forcedSide,
            startUTF16Offset: normalizedStart,
            endUTF16Offset: normalizedEnd
        ) else {
            return nil
        }
        let anchor = DiffCommentAnchor(
            selection: selection,
            firstLineID: slice.first?.id,
            lastLineID: slice.last?.id
        )
        return (anchor, slice.first?.id)
    }

    static func resolveDoubleTap(
        line: GitDiffLine,
        tapLocation: CGPoint,
        scopeID: String = "",
        orderedLines: [GitDiffLine],
        tracker: DiffRowFrameTracker,
        forcedSide: DiffReviewComment.Side?,
        wrapsText: Bool
    ) -> DiffCommentAnchor? {
        let offset = utf16Offset(
            at: tapLocation,
            lineID: line.id,
            scopeID: scopeID,
            orderedLines: orderedLines,
            tracker: tracker,
            forcedSide: forcedSide,
            wrapsText: wrapsText
        )
        let word = DiffTextHitTester.wordRange(around: offset, in: line.text)
        guard let selection = DiffCommentRangeBuilder.build(
            from: [line],
            forcedSide: forcedSide,
            startUTF16Offset: word?.location,
            endUTF16Offset: word.map { $0.location + $0.length }
        ) else {
            return nil
        }
        return DiffCommentAnchor(
            selection: selection,
            firstLineID: line.id,
            lastLineID: line.id
        )
    }

    static func resolvedSnapshot(
        scopeID: String = "",
        splitSide: DiffReviewComment.Side?,
        dragSelection: DiffDragSelection?,
        activeComposerScopeID: String?,
        activeComposerAnchor: DiffCommentAnchor?,
        hoveredCommentScopeID: String?,
        hoveredComment: DiffReviewComment?,
        orderedLines: [GitDiffLine],
        visibleLines: [GitDiffLine]
    ) -> DiffResolvedSelectionSnapshot {
        // 1. Live drag takes top priority
        if let drag = dragSelection, drag.scopeID == scopeID, drag.forcedSide == splitSide {
            guard let firstIdx = orderedLines.firstIndex(where: { $0.id == drag.startLineID }) else {
                return .empty
            }
            let secondIdx = orderedLines.firstIndex(where: { $0.id == drag.currentLineID }) ?? firstIdx
            let isForward = firstIdx <= secondIdx
            let lower = min(firstIdx, secondIdx)
            let upper = max(firstIdx, secondIdx)
            let slice = Array(orderedLines[lower...upper])
            let ids = Set(slice.map(\.id))

            guard let startOff = drag.startUTF16Offset, let endOff = drag.currentUTF16Offset else {
                return DiffResolvedSelectionSnapshot(highlightedRowIDs: ids)
            }
            let effStart = isForward ? startOff : endOff
            let effEnd = isForward ? endOff : startOff
            return DiffResolvedSelectionSnapshot.characterSelection(
                slice: slice,
                startOffset: effStart,
                endOffset: effEnd
            )
        }

        // 2. Open inline composer / active selection
        if let anchor = activeComposerAnchor, activeComposerScopeID == scopeID {
            let matchesSide: Bool
            if let splitSide {
                matchesSide = (anchor.side == splitSide || anchor.side == .context)
            } else {
                matchesSide = true
            }
            guard matchesSide else { return .empty }

            if let startOff = anchor.startUTF16Offset,
               let endOff = anchor.endUTF16Offset,
               let firstID = anchor.firstLineID,
               let lastID = anchor.lastLineID {
                let slice = selectedCodeLines(between: firstID, and: lastID, in: orderedLines)
                if !slice.isEmpty {
                    return DiffResolvedSelectionSnapshot.characterSelection(
                        slice: slice,
                        startOffset: startOff,
                        endOffset: endOff
                    )
                }
            }
            let ids = !anchor.selectedLineIDs.isEmpty
                ? anchor.selectedLineIDs
                : lineIDs(matching: splitSide ?? anchor.side, range: anchor.lineNumber...anchor.endLineNumber, in: visibleLines)
            return DiffResolvedSelectionSnapshot(highlightedRowIDs: ids)
        }

        // 3. Hovered existing comment card
        if let hovered = hoveredComment, hoveredCommentScopeID == scopeID {
            if let splitSide, hovered.side != splitSide && hovered.side != .context {
                return .empty
            }
            return DiffResolvedSelectionSnapshot(
                highlightedRowIDs: lineIDs(matching: splitSide ?? hovered.side, range: hovered.lineRange, in: visibleLines)
            )
        }

        return .empty
    }

    static func lineIDs(
        matching side: DiffReviewComment.Side,
        range: ClosedRange<Int>,
        in visibleLines: [GitDiffLine]
    ) -> Set<Int> {
        var ids: Set<Int> = []
        for line in visibleLines where line.kind != .metadata && line.kind != .hunk {
            let lineNum: Int? = switch side {
            case .old: line.oldLine
            case .new: line.newLine
            case .context: line.kind == .context ? (line.newLine ?? line.oldLine) : nil
            }
            if let lineNum, range.contains(lineNum) {
                ids.insert(line.id)
            }
        }
        return ids
    }

    static func sidecarSnapshot(
        for line: GitDiffLine,
        filePath: String,
        source: DiffSource,
        forcedSide: DiffReviewComment.Side?
    ) -> TextSelectionSnapshot? {
        let side: DiffReviewComment.Side
        let lineNumber: Int?
        switch forcedSide {
        case .old:
            side = .old
            lineNumber = line.oldLine
        case .new:
            side = .new
            lineNumber = line.newLine
        case .context:
            side = .context
            lineNumber = line.newLine ?? line.oldLine
        case nil:
            if line.kind == .context, let num = line.newLine ?? line.oldLine {
                side = .context
                lineNumber = num
            } else if let newLine = line.newLine {
                side = .new
                lineNumber = newLine
            } else {
                side = .old
                lineNumber = line.oldLine
            }
        }
        guard let lineNumber else { return nil }
        return TextSelectionSnapshot(
            source: .diff(
                filePath: filePath,
                diffSource: source,
                side: side,
                startLine: lineNumber,
                endLine: lineNumber
            ),
            selectedText: line.text,
            screenRect: .zero,
            windowNumber: NSApp.keyWindow?.windowNumber ?? 0
        )
    }

    static func activeDiffSnapshot(
        for anchor: DiffCommentAnchor?,
        filePath: String,
        source: DiffSource
    ) -> TextSelectionSnapshot? {
        guard let anchor else { return nil }
        let text = anchor.codeSnippet ?? anchor.linePreview
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return TextSelectionSnapshot(
            source: .diff(
                filePath: filePath,
                diffSource: source,
                side: anchor.side,
                startLine: anchor.lineNumber,
                endLine: anchor.endLineNumber
            ),
            selectedText: text,
            screenRect: .zero,
            windowNumber: NSApp.keyWindow?.windowNumber ?? 0
        )
    }
}

// MARK: - Equal-Width Split Diff Row Layout & Viewport-Width Scroll Container

/// Two equal-width diff columns separated by a 1pt hairline divider.
/// Computes exact 50/50 column widths purely inside SwiftUI's layout engine so
/// resizing the Inspector or Review file tree never invalidates `InteractiveSplitDiffCellView.body`
/// or defeats `.equatable()` diffing.
struct DiffSplitPairLayout: Layout {
    var dividerWidth: CGFloat = 1

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let totalWidth = max(0, proposal.width ?? 0)
        let colWidth = max(0, (totalWidth - dividerWidth) / 2)
        let colProposal = ProposedViewSize(width: colWidth, height: nil)
        let leftSize = subviews[0].sizeThatFits(colProposal)
        let rightSize = subviews[2].sizeThatFits(colProposal)
        let rowHeight = max(leftSize.height, rightSize.height)
        return CGSize(width: totalWidth, height: rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let colWidth = max(0, (bounds.width - dividerWidth) / 2)
        let colProposal = ProposedViewSize(width: colWidth, height: bounds.height)
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: colProposal
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX + colWidth, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: dividerWidth, height: bounds.height)
        )
        subviews[2].place(
            at: CGPoint(x: bounds.minX + colWidth + dividerWidth, y: bounds.minY),
            anchor: .topLeading,
            proposal: colProposal
        )
    }
}

/// Wraps a `ScrollView` so unwrapped horizontal-scroll content always stretches to
/// at least the visible viewport width without wrapping parent diff views in a
/// `GeometryReader` that re-evaluates every row on each resize pixel.
/// Because `content` is a stored `View` value, updating `viewportWidth` adjusts
/// only the `.frame(minWidth:)` modifier without re-running parent `body` closures.
struct DiffViewportScrollView<Content: View>: View {
    var axes: Axis.Set
    var onScrollPhaseChange: ((ScrollPhase, ScrollPhase) -> Void)? = nil
    var content: Content

    @State private var viewportWidth: CGFloat = 0

    init(
        _ axes: Axis.Set,
        onScrollPhaseChange: ((ScrollPhase, ScrollPhase) -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.axes = axes
        self.onScrollPhaseChange = onScrollPhaseChange
        self.content = content()
    }

    var body: some View {
        let tracksHorizontalViewport = axes.contains(.horizontal)
        ScrollView(axes) {
            content
                .frame(
                    minWidth: tracksHorizontalViewport ? viewportWidth : nil,
                    maxWidth: tracksHorizontalViewport ? nil : .infinity,
                    alignment: .leading
                )
        }
        .onScrollPhaseChange { oldPhase, newPhase in
            onScrollPhaseChange?(oldPhase, newPhase)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            tracksHorizontalViewport ? proxy.size.width : 0
        } action: { newWidth in
            guard tracksHorizontalViewport, newWidth.isFinite, abs(newWidth - viewportWidth) > 0.5 else {
                return
            }
            viewportWidth = newWidth
        }
    }
}

// MARK: - Quiet Inline Thread Lane Container

struct DiffCommentThreadLane<Content: View>: View {
    var width: CGFloat? = nil
    var constrainToViewport: Bool = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        let lane = VStack(alignment: .leading, spacing: 6) {
            content()
        }
        .padding(.vertical, 6)
        .background(AppTheme.background)

        if let width {
            lane.frame(width: width, alignment: .leading)
        } else if constrainToViewport {
            lane
                .frame(maxWidth: .infinity, alignment: .leading)
                .containerRelativeFrame(.horizontal, alignment: .leading)
        } else {
            lane.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Shared Interactive Equatable Unified & Split Diff Rows

struct InteractiveUnifiedDiffRowView: View, @MainActor Equatable {
    private static let gutterWidth: CGFloat = DiffVisualMetrics.unifiedGutterWidth

    var line: GitDiffLine
    var language: SyntaxLanguage
    var wordRanges: [DiffUTF16Range]
    var searchMatches: [DiffSearchMatch]
    var activeSearchMatch: DiffSearchMatch?
    var selectionRange: DiffUTF16Range?
    var isCommentable: Bool
    var isRowSelected: Bool
    var hasAccentSelection: Bool
    var wrapsText: Bool
    var appearanceRevision: Int
    var onTextRectChanged: (CGRect) -> Void
    var onGutterDragChanged: (CGFloat) -> Void
    var onGutterDragEnded: (CGFloat) -> Void
    var onCodeDragChanged: (CGPoint, CGPoint) -> Void
    var onCodeDragEnded: (CGPoint, CGPoint) -> Void
    var onCodeDoubleTap: (CGPoint) -> Void
    var onCodeSingleTap: () -> Void
    var onQuickComment: (() -> Void)?
    var onAskSidecar: (() -> Void)?
    var onCopyLine: () -> Void

    static func == (lhs: InteractiveUnifiedDiffRowView, rhs: InteractiveUnifiedDiffRowView) -> Bool {
        lhs.line == rhs.line
            && lhs.language == rhs.language
            && lhs.wordRanges == rhs.wordRanges
            && lhs.searchMatches == rhs.searchMatches
            && lhs.activeSearchMatch == rhs.activeSearchMatch
            && lhs.selectionRange == rhs.selectionRange
            && lhs.isCommentable == rhs.isCommentable
            && lhs.isRowSelected == rhs.isRowSelected
            && lhs.hasAccentSelection == rhs.hasAccentSelection
            && lhs.wrapsText == rhs.wrapsText
            && lhs.appearanceRevision == rhs.appearanceRevision
            && (lhs.onQuickComment != nil) == (rhs.onQuickComment != nil)
            && (lhs.onAskSidecar != nil) == (rhs.onAskSidecar != nil)
    }

    @State private var isGutterHovered = false
    @State private var isCodeHovered = false

    var body: some View {
        let lineNumber = line.newLine ?? line.oldLine
        let isSearchFocused = activeSearchMatch != nil
        let attributed = DiffCodeLineRenderer.attributedText(
            line: line,
            language: language,
            wordRanges: wordRanges,
            searchMatches: searchMatches,
            activeSearchMatch: activeSearchMatch,
            selectionRange: selectionRange
        )

        HStack(alignment: .top, spacing: 0) {
            Text(verbatim: lineNumber.map(String.init) ?? "")
                .font(.system(size: 11, weight: isSearchFocused ? .semibold : .regular, design: .monospaced).monospacedDigit())
                .foregroundStyle(lineNumberColor)
                .frame(width: Self.gutterWidth - 8, alignment: .trailing)
                .padding(.trailing, 8)
                .padding(.vertical, 2)
                .frame(maxHeight: .infinity, alignment: .topTrailing)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named(DiffInteractiveCanvas.coordinateSpaceName))
                        .onChanged { value in
                            guard isCommentable else { return }
                            onGutterDragChanged(value.location.y)
                        }
                        .onEnded { value in
                            guard isCommentable else { return }
                            onGutterDragEnded(value.location.y)
                        }
                )
                .onHover { hovering in
                    isGutterHovered = hovering
                    if isCommentable {
                        if hovering {
                            NSCursor.pointingHand.push()
                        } else {
                            NSCursor.pop()
                        }
                    }
                }
                .onDisappear {
                    if isGutterHovered && isCommentable {
                        isGutterHovered = false
                        NSCursor.pop()
                    }
                }
                .help(isCommentable ? LocalizedStringKey("Drag text or click line numbers to comment") : "")

            Text(attributed)
                .fixedSize(horizontal: !wrapsText, vertical: false)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named(DiffInteractiveCanvas.coordinateSpaceName))
                } action: { rect in
                    onTextRectChanged(rect)
                }
                .padding(.leading, 9)
                .padding(.trailing, 12)
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, minHeight: DiffVisualMetrics.minimumLineHeight, alignment: .leading)
                .background(DiffVisualMetrics.codeBackground(for: line.kind, isSelected: isRowSelected))
                .overlay {
                    if isSearchFocused {
                        DiffVisualMetrics.activeSearchMatchRowWash
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .leading) {
                    DiffVisualMetrics.gutterRule(
                        for: line.kind,
                        isSelected: hasAccentSelection,
                        isSearchFocused: isSearchFocused
                    )
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 3, coordinateSpace: .named(DiffInteractiveCanvas.coordinateSpaceName))
                        .onChanged { value in
                            guard isCommentable else { return }
                            onCodeDragChanged(value.startLocation, value.location)
                        }
                        .onEnded { value in
                            guard isCommentable else { return }
                            onCodeDragEnded(value.startLocation, value.location)
                        }
                )
                .highPriorityGesture(
                    SpatialTapGesture(count: 2, coordinateSpace: .named(DiffInteractiveCanvas.coordinateSpaceName))
                        .onEnded { value in
                            guard isCommentable else { return }
                            onCodeDoubleTap(value.location)
                        }
                )
                .simultaneousGesture(
                    TapGesture(count: 1)
                        .onEnded { onCodeSingleTap() }
                )
                .onHover { hovering in
                    isCodeHovered = hovering
                    if isCommentable {
                        if hovering {
                            NSCursor.iBeam.push()
                        } else {
                            NSCursor.pop()
                        }
                    }
                }
                .onDisappear {
                    if isCodeHovered && isCommentable {
                        isCodeHovered = false
                        NSCursor.pop()
                    }
                }
        }
        .fixedSize(horizontal: false, vertical: true)
        .font(Typography.codeBlockCompact)
        .frame(maxWidth: .infinity, minHeight: DiffVisualMetrics.minimumLineHeight, alignment: .leading)
        .background(AppTheme.background)
        .overlay(alignment: .top) {
            if isSearchFocused {
                Rectangle()
                    .fill(DiffVisualMetrics.activeSearchMatchHairline)
                    .frame(height: 0.75)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if isSearchFocused {
                Rectangle()
                    .fill(DiffVisualMetrics.activeSearchMatchHairline)
                    .frame(height: 0.75)
                    .allowsHitTesting(false)
            }
        }
        .contextMenu {
            if isCommentable {
                if let onQuickComment {
                    Button("Add comment", action: onQuickComment)
                }
                if let onAskSidecar {
                    Button("Ask Sidecar", action: onAskSidecar)
                }
            }
            Button("Copy", action: onCopyLine)
        }
    }

    private var lineNumberColor: Color {
        if hasAccentSelection { return AppTheme.diffSelectionAccent }
        if activeSearchMatch != nil { return DiffVisualMetrics.activeSearchMatchAccent }
        if isGutterHovered && isCommentable { return .primary.opacity(0.85) }
        return .secondary.opacity(0.55)
    }
}

struct InteractiveSplitDiffCellView: View, @MainActor Equatable {
    private static let gutterWidth: CGFloat = DiffVisualMetrics.splitGutterWidth

    var line: GitDiffLine?
    var language: SyntaxLanguage
    var wordRanges: [DiffUTF16Range]
    var searchMatches: [DiffSearchMatch]
    var activeSearchMatch: DiffSearchMatch?
    var selectionRange: DiffUTF16Range?
    var isCommentable: Bool
    var isRowSelected: Bool
    var hasAccentSelection: Bool
    var isNewSide: Bool
    var wrapsText: Bool
    var width: CGFloat? = nil
    var appearanceRevision: Int
    var onTextRectChanged: (CGRect) -> Void
    var onGutterDragChanged: (CGFloat) -> Void
    var onGutterDragEnded: (CGFloat) -> Void
    var onCodeDragChanged: (CGPoint, CGPoint) -> Void
    var onCodeDragEnded: (CGPoint, CGPoint) -> Void
    var onCodeDoubleTap: (CGPoint) -> Void
    var onCodeSingleTap: () -> Void
    var onQuickComment: (() -> Void)?
    var onAskSidecar: (() -> Void)?
    var onCopyLine: () -> Void

    static func == (lhs: InteractiveSplitDiffCellView, rhs: InteractiveSplitDiffCellView) -> Bool {
        let widthMatches: Bool = switch (lhs.width, rhs.width) {
        case (nil, nil): true
        case let (l?, r?): abs(l - r) < 0.5
        default: false
        }
        return lhs.line == rhs.line
            && lhs.language == rhs.language
            && lhs.wordRanges == rhs.wordRanges
            && lhs.searchMatches == rhs.searchMatches
            && lhs.activeSearchMatch == rhs.activeSearchMatch
            && lhs.selectionRange == rhs.selectionRange
            && lhs.isCommentable == rhs.isCommentable
            && lhs.isRowSelected == rhs.isRowSelected
            && lhs.hasAccentSelection == rhs.hasAccentSelection
            && lhs.isNewSide == rhs.isNewSide
            && lhs.wrapsText == rhs.wrapsText
            && widthMatches
            && lhs.appearanceRevision == rhs.appearanceRevision
            && (lhs.onQuickComment != nil) == (rhs.onQuickComment != nil)
            && (lhs.onAskSidecar != nil) == (rhs.onAskSidecar != nil)
    }

    @State private var isGutterHovered = false
    @State private var isCodeHovered = false

    var body: some View {
        if let line {
            let lineNumber = isNewSide ? line.newLine : line.oldLine
            let isSearchFocused = activeSearchMatch != nil
            let attributed = DiffCodeLineRenderer.attributedText(
                line: line,
                language: language,
                wordRanges: wordRanges,
                searchMatches: searchMatches,
                activeSearchMatch: activeSearchMatch,
                selectionRange: selectionRange
            )

            HStack(alignment: .top, spacing: 0) {
                Text(verbatim: lineNumber.map(String.init) ?? "")
                    .font(.system(size: 11, weight: isSearchFocused ? .semibold : .regular, design: .monospaced).monospacedDigit())
                    .foregroundStyle(lineNumberColor)
                    .frame(width: Self.gutterWidth - 6, alignment: .trailing)
                    .padding(.trailing, 6)
                    .padding(.vertical, 2)
                    .frame(maxHeight: .infinity, alignment: .topTrailing)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named(DiffInteractiveCanvas.coordinateSpaceName))
                            .onChanged { value in
                                guard isCommentable else { return }
                                onGutterDragChanged(value.location.y)
                            }
                            .onEnded { value in
                                guard isCommentable else { return }
                                onGutterDragEnded(value.location.y)
                            }
                    )
                    .onHover { hovering in
                        isGutterHovered = hovering
                        if isCommentable {
                            if hovering {
                                NSCursor.pointingHand.push()
                            } else {
                                NSCursor.pop()
                            }
                        }
                    }
                    .onDisappear {
                        if isGutterHovered && isCommentable {
                            isGutterHovered = false
                            NSCursor.pop()
                        }
                    }
                    .help(isCommentable ? LocalizedStringKey("Drag text or click line numbers to comment") : "")

                Group {
                    if wrapsText {
                        codeText(attributed: attributed, fixedHorizontal: false)
                            .frame(maxWidth: .infinity, minHeight: DiffVisualMetrics.minimumLineHeight, maxHeight: .infinity, alignment: .topLeading)
                    } else {
                        // Avoid per-line nested `ScrollView(.horizontal)` (eliminates ~100 NSScrollViews per Split viewport).
                        codeText(attributed: attributed, fixedHorizontal: true)
                            .frame(maxWidth: .infinity, minHeight: DiffVisualMetrics.minimumLineHeight, maxHeight: .infinity, alignment: .topLeading)
                            .clipped()
                    }
                }
                .background(DiffVisualMetrics.codeBackground(for: line.kind, isSelected: isRowSelected))
                .overlay {
                    if isSearchFocused {
                        DiffVisualMetrics.activeSearchMatchRowWash
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .leading) {
                    DiffVisualMetrics.gutterRule(
                        for: line.kind,
                        isSelected: hasAccentSelection,
                        isSearchFocused: isSearchFocused
                    )
                }
            }
            .font(Typography.codeBlockCompact)
            .frame(width: width, alignment: .leading)
            .frame(
                maxWidth: width == nil ? .infinity : nil,
                minHeight: DiffVisualMetrics.minimumLineHeight,
                maxHeight: .infinity,
                alignment: .topLeading
            )
            .background(AppTheme.background)
            .overlay(alignment: .top) {
                if isSearchFocused {
                    Rectangle()
                        .fill(DiffVisualMetrics.activeSearchMatchHairline)
                        .frame(height: 0.75)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                if isSearchFocused {
                    Rectangle()
                        .fill(DiffVisualMetrics.activeSearchMatchHairline)
                        .frame(height: 0.75)
                        .allowsHitTesting(false)
                }
            }
            .contextMenu {
                if isCommentable {
                    if let onQuickComment {
                        Button("Add comment", action: onQuickComment)
                    }
                    if let onAskSidecar {
                        Button("Ask Sidecar", action: onAskSidecar)
                    }
                }
                Button("Copy", action: onCopyLine)
            }
        } else {
            HStack(spacing: 0) {
                Color.clear
                    .frame(width: Self.gutterWidth)
                Color.primary.opacity(0.018)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(AppTheme.cardStroke.opacity(0.45))
                            .frame(width: 1)
                    }
            }
            .frame(width: width, alignment: .leading)
            .frame(
                maxWidth: width == nil ? .infinity : nil,
                minHeight: DiffVisualMetrics.minimumLineHeight,
                maxHeight: .infinity,
                alignment: .topLeading
            )
        }
    }

    private func codeText(attributed: AttributedString, fixedHorizontal: Bool) -> some View {
        Text(attributed)
            .fixedSize(horizontal: fixedHorizontal, vertical: false)
            .frame(maxWidth: fixedHorizontal ? nil : .infinity, alignment: .leading)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(DiffInteractiveCanvas.coordinateSpaceName))
            } action: { rect in
                onTextRectChanged(rect)
            }
            .padding(.leading, 8)
            .padding(.trailing, 8)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .named(DiffInteractiveCanvas.coordinateSpaceName))
                    .onChanged { value in
                        guard isCommentable else { return }
                        onCodeDragChanged(value.startLocation, value.location)
                    }
                    .onEnded { value in
                        guard isCommentable else { return }
                        onCodeDragEnded(value.startLocation, value.location)
                    }
            )
            .highPriorityGesture(
                SpatialTapGesture(count: 2, coordinateSpace: .named(DiffInteractiveCanvas.coordinateSpaceName))
                    .onEnded { value in
                        guard isCommentable else { return }
                        onCodeDoubleTap(value.location)
                    }
            )
            .simultaneousGesture(
                TapGesture(count: 1)
                    .onEnded { onCodeSingleTap() }
            )
            .onHover { hovering in
                isCodeHovered = hovering
                if isCommentable {
                    if hovering {
                        NSCursor.iBeam.push()
                    } else {
                        NSCursor.pop()
                    }
                }
            }
            .onDisappear {
                if isCodeHovered && isCommentable {
                    isCodeHovered = false
                    NSCursor.pop()
                }
            }
    }

    private var lineNumberColor: Color {
        if hasAccentSelection { return AppTheme.diffSelectionAccent }
        if activeSearchMatch != nil { return DiffVisualMetrics.activeSearchMatchAccent }
        if isGutterHovered && isCommentable { return .primary.opacity(0.85) }
        return .secondary.opacity(0.55)
    }
}
