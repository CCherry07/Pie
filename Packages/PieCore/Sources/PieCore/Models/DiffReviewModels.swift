//
//  DiffReviewModels.swift
//  PiCode
//
//  Pure value types for git/session diffs, line-level review comments, comment
//  anchoring & formatting, and chronological session write diffs. Zero UI or
//  third-party dependencies so standalone Foundation tests compile directly.
//

import Foundation

/// One parsed line of a unified diff with original and updated line numbers.
public struct GitDiffLine: Identifiable, Equatable, Hashable, Sendable {
    public enum Kind: String, Equatable, Hashable, Sendable {
        case metadata
        case hunk
        case context
        case addition
        case deletion
    }

    public let id: Int
    public let kind: Kind
    public let text: String
    public let oldLine: Int?
    public let newLine: Int?

    public init(
        id: Int,
        kind: Kind,
        text: String,
        oldLine: Int?,
        newLine: Int?
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.oldLine = oldLine
        self.newLine = newLine
    }

    public var marker: String {
        switch kind {
        case .addition: return "+"
        case .deletion: return "−"
        default: return ""
        }
    }
}

/// Origin of a diff displayed in the inspector.
public enum DiffSource: String, Codable, Hashable, Sendable {
    case workingTree
    case staged
    case sessionWrite
    case branchDiff
    case commitDiff

    public var label: String {
        switch self {
        case .workingTree: return PieCoreL10n.string("Working Tree")
        case .staged: return PieCoreL10n.string("Staged")
        case .sessionWrite: return PieCoreL10n.string("Session Write")
        case .branchDiff: return PieCoreL10n.string("Branch")
        case .commitDiff: return PieCoreL10n.string("Commit")
        }
    }

    public var promptLabel: String {
        switch self {
        case .workingTree: return "Working Tree"
        case .staged: return "Staged"
        case .sessionWrite: return "Session Write"
        case .branchDiff: return "Branch Diff"
        case .commitDiff: return "Commit Diff"
        }
    }
}

/// Display layout for the diff review viewer.
public enum DiffLayoutMode: String, CaseIterable, Identifiable, Sendable {
    case unified
    case split

    public var id: String { rawValue }
}

/// Draft line- or range-level review comment attached to a specific file, diff source, side, and line(s).
public struct DiffReviewComment: Identifiable, Equatable, Sendable {
    public enum Side: String, Codable, Hashable, Sendable {
        case old
        case new
        case context
    }

    public let id: UUID
    public let filePath: String
    public let source: DiffSource
    public let side: Side
    public let lineNumber: Int
    public let endLineNumber: Int
    public let linePreview: String
    public let codeSnippet: String?
    public var body: String

    public var isMultiLine: Bool {
        endLineNumber > lineNumber || snippetLineCount > 1
    }

    public var lineRange: ClosedRange<Int> {
        lineNumber...endLineNumber
    }

    public var selectedLineCount: Int {
        max(1, max(endLineNumber - lineNumber + 1, snippetLineCount))
    }

    private var snippetLineCount: Int {
        guard let codeSnippet, !codeSnippet.isEmpty else { return 0 }
        return codeSnippet.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    public init(
        id: UUID = UUID(),
        filePath: String,
        source: DiffSource,
        side: Side,
        lineNumber: Int,
        endLineNumber: Int? = nil,
        linePreview: String,
        codeSnippet: String? = nil,
        body: String
    ) {
        self.id = id
        self.filePath = filePath
        self.source = source
        self.side = side
        let normalizedEnd = endLineNumber ?? lineNumber
        self.lineNumber = min(lineNumber, normalizedEnd)
        self.endLineNumber = max(lineNumber, normalizedEnd)
        let collapsed = linePreview.oneLinePreview(limit: 120)
        if collapsed.count > 120 {
            self.linePreview = String(collapsed.prefix(119)) + "…"
        } else {
            self.linePreview = collapsed
        }
        self.codeSnippet = Self.normalizeSnippet(codeSnippet)
        self.body = body
    }

    private static func normalizeSnippet(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return nil }
        let maxLines = 40
        let maxChars = 2_400
        let lines = trimmed.split(separator: "\n", omittingEmptySubsequences: false)
        var clipped = lines.prefix(maxLines).joined(separator: "\n")
        if lines.count > maxLines {
            clipped += "\n…"
        }
        if clipped.count > maxChars {
            clipped = String(clipped.prefix(maxChars - 1)) + "…"
        }
        return clipped
    }
}

/// Resolved single-line or multi-line anchor produced from a user selection in a diff.
public struct DiffSelectionRangeAnchor: Equatable, Hashable, Sendable {
    public let side: DiffReviewComment.Side
    public let startLine: Int
    public let endLine: Int
    public let linePreview: String
    public let codeSnippet: String?
    public let selectedLineIDs: Set<Int>

    public let startUTF16Offset: Int?
    public let endUTF16Offset: Int?

    public var isMultiLine: Bool {
        endLine > startLine || selectedLineIDs.count > 1
    }

    public var lineCount: Int {
        max(selectedLineIDs.count, endLine - startLine + 1)
    }

    public init(
        side: DiffReviewComment.Side,
        startLine: Int,
        endLine: Int,
        linePreview: String,
        codeSnippet: String?,
        selectedLineIDs: Set<Int>,
        startUTF16Offset: Int? = nil,
        endUTF16Offset: Int? = nil
    ) {
        self.side = side
        self.startLine = startLine
        self.endLine = endLine
        self.linePreview = linePreview
        self.codeSnippet = codeSnippet
        self.selectedLineIDs = selectedLineIDs
        self.startUTF16Offset = startUTF16Offset
        self.endUTF16Offset = endUTF16Offset
    }
}

/// Builds a `DiffSelectionRangeAnchor` from one or more selected `GitDiffLine`s,
/// optionally sliced to exact UTF-16 character bounds on the first and last line.
public enum DiffCommentRangeBuilder {
    public static func build(
        from selectedLines: [GitDiffLine],
        forcedSide: DiffReviewComment.Side? = nil,
        startUTF16Offset: Int? = nil,
        endUTF16Offset: Int? = nil
    ) -> DiffSelectionRangeAnchor? {
        let codeLines = selectedLines.filter { $0.kind != .metadata && $0.kind != .hunk }
        guard !codeLines.isEmpty else { return nil }

        let lineIDs = Set(codeLines.map(\.id))

        if codeLines.count == 1, let single = codeLines.first {
            guard let resolved = singleLineTarget(single, forcedSide: forcedSide) else { return nil }
            let nsText = single.text as NSString
            let length = nsText.length
            var normalizedStart: Int?
            var normalizedEnd: Int?
            var excerpt: String?
            if let s = startUTF16Offset, let e = endUTF16Offset {
                let lo = min(max(0, min(s, e)), length)
                let hi = min(max(0, max(s, e)), length)
                if hi > lo {
                    let sliced = nsText.substring(with: NSRange(location: lo, length: hi - lo))
                    if !sliced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        normalizedStart = lo
                        normalizedEnd = hi
                        excerpt = sliced
                    }
                }
            }
            return DiffSelectionRangeAnchor(
                side: resolved.side,
                startLine: resolved.lineNumber,
                endLine: resolved.lineNumber,
                linePreview: excerpt ?? single.text,
                codeSnippet: excerpt ?? (single.text.isEmpty ? nil : single.text),
                selectedLineIDs: lineIDs,
                startUTF16Offset: normalizedStart,
                endUTF16Offset: normalizedEnd
            )
        }

        let hasAdditions = codeLines.contains { $0.kind == .addition }
        let hasDeletions = codeLines.contains { $0.kind == .deletion }
        let isMixedDiffSides = hasAdditions && hasDeletions

        let resolvedSide: DiffReviewComment.Side
        if let forcedSide {
            resolvedSide = forcedSide
        } else if !hasAdditions && !hasDeletions {
            resolvedSide = .context
        } else if !hasDeletions {
            resolvedSide = .new
        } else if !hasAdditions {
            resolvedSide = .old
        } else if let last = codeLines.last {
            resolvedSide = (last.kind == .deletion) ? .old : .new
        } else {
            resolvedSide = .new
        }

        let numbers: [Int] = codeLines.compactMap { line in
            switch resolvedSide {
            case .old: return line.oldLine
            case .new: return line.newLine
            case .context: return line.newLine ?? line.oldLine
            }
        }
        let snippet = formatSnippet(
            codeLines,
            includeDiffMarkers: isMixedDiffSides,
            startUTF16Offset: startUTF16Offset,
            endUTF16Offset: endUTF16Offset
        )
        guard let startLine = numbers.min(), let endLine = numbers.max() else {
            guard let fallback = codeLines.last.flatMap({ singleLineTarget($0, forcedSide: forcedSide) }) else {
                return nil
            }
            return DiffSelectionRangeAnchor(
                side: fallback.side,
                startLine: fallback.lineNumber,
                endLine: fallback.lineNumber,
                linePreview: codeLines.first?.text ?? "",
                codeSnippet: snippet,
                selectedLineIDs: lineIDs,
                startUTF16Offset: startUTF16Offset,
                endUTF16Offset: endUTF16Offset
            )
        }

        let preview = codeLines.first(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty })?.text
            ?? codeLines.first?.text
            ?? ""

        return DiffSelectionRangeAnchor(
            side: resolvedSide,
            startLine: startLine,
            endLine: endLine,
            linePreview: preview,
            codeSnippet: snippet,
            selectedLineIDs: lineIDs,
            startUTF16Offset: startUTF16Offset,
            endUTF16Offset: endUTF16Offset
        )
    }

    private static func singleLineTarget(
        _ line: GitDiffLine,
        forcedSide: DiffReviewComment.Side?
    ) -> (side: DiffReviewComment.Side, lineNumber: Int)? {
        if let forcedSide {
            switch forcedSide {
            case .old:
                guard let n = line.oldLine else { return nil }
                return (.old, n)
            case .new:
                guard let n = line.newLine else { return nil }
                return (.new, n)
            case .context:
                guard let n = line.newLine ?? line.oldLine else { return nil }
                return (.context, n)
            }
        }
        switch line.kind {
        case .addition:
            guard let n = line.newLine else { return nil }
            return (.new, n)
        case .deletion:
            guard let n = line.oldLine else { return nil }
            return (.old, n)
        case .context:
            guard let n = line.newLine ?? line.oldLine else { return nil }
            return (.context, n)
        case .metadata, .hunk:
            return nil
        }
    }

    private static func formatSnippet(
        _ lines: [GitDiffLine],
        includeDiffMarkers: Bool,
        startUTF16Offset: Int?,
        endUTF16Offset: Int?
    ) -> String {
        lines.enumerated().map { idx, line in
            let text: String
            if idx == 0, let s = startUTF16Offset {
                let ns = line.text as NSString
                let clamped = min(max(0, s), ns.length)
                text = ns.substring(from: clamped)
            } else if idx == lines.count - 1, let e = endUTF16Offset {
                let ns = line.text as NSString
                let clamped = min(max(0, e), ns.length)
                text = ns.substring(to: clamped)
            } else {
                text = line.text
            }
            guard includeDiffMarkers else { return text }
            switch line.kind {
            case .addition: return "+\(text)"
            case .deletion: return "-\(text)"
            default: return " \(text)"
            }
        }.joined(separator: "\n")
    }
}

public enum DiffCommentFormatter {
    /// Partitions comments belonging strictly to `(filePath, source)` into those
    /// whose `(side, lineNumber)` still exists in `diffLines` and those whose line
    /// disappeared. Comments for other files or diff sources are excluded from both.
    public static func partition(
        comments: [DiffReviewComment],
        diffLines: [GitDiffLine],
        filePath: String,
        source: DiffSource
    ) -> (anchored: [DiffReviewComment], stale: [DiffReviewComment]) {
        var anchored: [DiffReviewComment] = []
        var stale: [DiffReviewComment] = []

        for comment in comments where comment.filePath == filePath && comment.source == source {
            if isAnchored(comment, in: diffLines) {
                anchored.append(comment)
            } else {
                stale.append(comment)
            }
        }
        return (anchored: anchored, stale: stale)
    }

    /// Formats review comments as structured Markdown suitable for inserting into the composer.
    public static func format(_ comments: [DiffReviewComment]) -> String {
        guard !comments.isEmpty else { return "" }

        struct GroupKey: Hashable {
            public let filePath: String
            public let source: DiffSource
        }

        var orderedKeys: [GroupKey] = []
        var grouped: [GroupKey: [DiffReviewComment]] = [:]
        for comment in comments {
            let key = GroupKey(filePath: comment.filePath, source: comment.source)
            if grouped[key] == nil {
                orderedKeys.append(key)
            }
            grouped[key, default: []].append(comment)
        }

        var sections: [String] = ["Review comments:"]
        for key in orderedKeys {
            let groupComments = (grouped[key] ?? []).sorted {
                if $0.lineNumber != $1.lineNumber { return $0.lineNumber < $1.lineNumber }
                return $0.endLineNumber < $1.endLineNumber
            }
            var lines: [String] = ["### `\(key.filePath)` (\(key.source.promptLabel))"]
            for comment in groupComments {
                let hasMultilineSnippet = comment.codeSnippet?.contains("\n") == true
                if comment.isMultiLine || hasMultilineSnippet {
                    let lineSpec = comment.endLineNumber > comment.lineNumber
                        ? "Lines \(comment.lineNumber)–\(comment.endLineNumber)"
                        : "Line \(comment.lineNumber)"
                    var header = "- **\(lineSpec) (\(comment.side.rawValue))**"
                    if comment.codeSnippet == nil, !comment.linePreview.isEmpty {
                        header += ": \(inlineCode(comment.linePreview))"
                    }
                    lines.append(header)
                    if let snippet = comment.codeSnippet, !snippet.isEmpty {
                        let fence = fencedCodeDelimiter(for: snippet)
                        lines.append("  \(fence)")
                        for snippetLine in snippet.split(separator: "\n", omittingEmptySubsequences: false) {
                            lines.append("  \(snippetLine)")
                        }
                        lines.append("  \(fence)")
                    }
                } else {
                    var header = "- **Line \(comment.lineNumber) (\(comment.side.rawValue))**"
                    let inlineTarget = comment.codeSnippet ?? comment.linePreview
                    if !inlineTarget.isEmpty {
                        header += ": \(inlineCode(inlineTarget))"
                    }
                    lines.append(header)
                }
                let trimmedBody = comment.body.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedBody.isEmpty {
                    for bodyLine in trimmedBody.split(separator: "\n", omittingEmptySubsequences: false) {
                        lines.append("  \(bodyLine)")
                    }
                }
            }
            sections.append(lines.joined(separator: "\n"))
        }
        return sections.joined(separator: "\n\n")
    }

    private static func isAnchored(_ comment: DiffReviewComment, in diffLines: [GitDiffLine]) -> Bool {
        let anchorLine = comment.endLineNumber
        return diffLines.contains { line in
            switch comment.side {
            case .old:
                return line.kind != .metadata && line.kind != .hunk && line.oldLine == anchorLine
            case .new:
                return line.kind != .metadata && line.kind != .hunk && line.newLine == anchorLine
            case .context:
                return line.kind == .context && (line.newLine ?? line.oldLine) == anchorLine
            }
        }
    }

    private static func fencedCodeDelimiter(for text: String) -> String {
        var longestRun = 0
        var currentRun = 0
        for character in text {
            if character == "`" {
                currentRun += 1
                if currentRun > longestRun { longestRun = currentRun }
            } else {
                currentRun = 0
            }
        }
        return String(repeating: "`", count: max(3, longestRun + 1))
    }

    private static func inlineCode(_ text: String) -> String {
        var longestRun = 0
        var currentRun = 0
        for character in text {
            if character == "`" {
                currentRun += 1
                if currentRun > longestRun { longestRun = currentRun }
            } else {
                currentRun = 0
            }
        }
        let fence = String(repeating: "`", count: max(1, longestRun + 1))
        let needsPadding = text.hasPrefix("`") || text.hasSuffix("`")
        if needsPadding {
            return "\(fence) \(text) \(fence)"
        }
        return "\(fence)\(text)\(fence)"
    }
}

/// Isolated diff metadata and unified patch produced by a single file-mutating
/// tool call (either a standalone `edit`/`write`/etc. call or one nested call
/// inside a `codemode` / `fabric_exec` script).
public struct ToolScopedDiff: Equatable, Sendable {
    public enum ActionKind: String, Equatable, Hashable, Sendable {
        case created
        case edited

        public var badgeLabel: String {
            switch self {
            case .created: return PieCoreL10n.string("Created file")
            case .edited: return PieCoreL10n.string("Edited file")
            }
        }

        public var tabTag: String {
            switch self {
            case .created: return PieCoreL10n.string("Create")
            case .edited: return PieCoreL10n.string("Edit")
            }
        }

        public var systemImage: String {
            switch self {
            case .created: return "file-01"
            case .edited: return "edit-02"
            }
        }
    }

    public var itemId: String
    public var nestedCallId: String?
    public var toolName: String
    public var isCodemodeNested: Bool
    public var filePath: String?
    public var actionKind: ActionKind
    public var diffText: String?
    public var isRunning: Bool
    public var isFailure: Bool
    public var isCancelled: Bool
    public var errorMessage: String?
    public var durationMs: Double?

    public init(
        itemId: String,
        nestedCallId: String? = nil,
        toolName: String,
        isCodemodeNested: Bool,
        filePath: String? = nil,
        actionKind: ActionKind,
        diffText: String? = nil,
        isRunning: Bool,
        isFailure: Bool,
        isCancelled: Bool,
        errorMessage: String? = nil,
        durationMs: Double? = nil
    ) {
        self.itemId = itemId
        self.nestedCallId = nestedCallId
        self.toolName = toolName
        self.isCodemodeNested = isCodemodeNested
        self.filePath = filePath
        self.actionKind = actionKind
        self.diffText = diffText
        self.isRunning = isRunning
        self.isFailure = isFailure
        self.isCancelled = isCancelled
        self.errorMessage = errorMessage
        self.durationMs = durationMs
    }

    /// Display label identifying the exact tool origin, e.g. `edit`, `write`, or `codemode · edit`.
    public var toolOriginLabel: String {
        isCodemodeNested ? "codemode · \(toolName)" : toolName
    }
}

/// Concatenates chronological `edit`/`write` patches for one file from transcript items,
/// and extracts isolated single-tool patches for tool-scoped diff review tabs.
public enum SessionWriteDiffBuilder {
    public static let writeToolNames: Set<String> = [
        "write", "edit", "hashline_edit", "multiedit", "patch", "apply_patch"
    ]

    public static func isFileWriteTool(_ toolName: String?) -> Bool {
        guard let toolName else { return false }
        return writeToolNames.contains(toolName.lowercased())
    }

    /// Extracts ONLY the diff produced by a single tool invocation (`item`, or a
    /// specific `nestedCallId` inside a `codemode` / `fabric_exec` script).
    public static func toolDiff(for item: TranscriptItem, nestedCallId: String? = nil) -> ToolScopedDiff? {
        guard item.kind == .toolCall else { return nil }

        if let nestedCallId {
            guard CodemodeNestedParser.isProgramTool(item.toolName),
                  let call = item.nestedCalls.first(where: { $0.id == nestedCallId }),
                  isFileWriteTool(call.name) else {
                return nil
            }
            let lower = call.name.lowercased()
            let patch = nestedPatchText(for: call, scriptCode: item.scriptCode)
            let rawDiffSource = call.diff
                ?? call.args?.string("patch")
                ?? call.args?.string("diff")
                ?? call.output
            let resolvedPath = call.filePath
                ?? rawDiffSource.flatMap(extractPathFromDiff)
                ?? patch.flatMap(extractPathFromDiff)
            let isRunning = call.status == .running
                || ((item.isStreaming || item.toolStatus == .running) && patch == nil && !call.status.isFailure)
            return ToolScopedDiff(
                itemId: item.id,
                nestedCallId: call.id,
                toolName: call.name,
                isCodemodeNested: true,
                filePath: resolvedPath,
                actionKind: lower == "write" ? .created : .edited,
                diffText: patch,
                isRunning: isRunning,
                isFailure: call.status == .error,
                isCancelled: call.status == .cancelled,
                errorMessage: call.error,
                durationMs: call.durationMs
            )
        }

        guard let toolName = item.toolName, isFileWriteTool(toolName) else {
            return nil
        }
        let lower = toolName.lowercased()
        let patch = patchText(for: item)
        let rawDiffSource = item.toolDetails?.string("patch")
            ?? item.toolDetails?.string("diff")
            ?? item.toolArguments?.string("patch")
            ?? item.toolArguments?.string("diff")
            ?? item.toolArguments?.string("input")
            ?? item.toolOutput
        let resolvedPath = item.toolFilePath
            ?? rawDiffSource.flatMap(extractPathFromDiff)
            ?? patch.flatMap(extractPathFromDiff)
        let durationMs = item.toolDurationMs ?? item.duration.map { $0 * 1000.0 }
        let errorMessage: String? = {
            guard item.toolStatus == .failure else { return nil }
            let trimmed = item.toolOutput?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }()
        return ToolScopedDiff(
            itemId: item.id,
            nestedCallId: nil,
            toolName: toolName,
            isCodemodeNested: false,
            filePath: resolvedPath,
            actionKind: lower == "write" ? .created : .edited,
            diffText: patch,
            isRunning: item.isStreaming || item.toolStatus == .running,
            isFailure: item.toolStatus == .failure,
            isCancelled: item.toolStatus == .cancelled,
            errorMessage: errorMessage,
            durationMs: durationMs
        )
    }

    public static func combinedDiff(for path: String, in items: [TranscriptItem]) -> String {
        let target = normalizePath(path)
        var sections: [String] = []
        var changeIndex = 0

        for item in items {
            guard item.kind == .toolCall,
                  item.toolStatus != .failure,
                  item.toolStatus != .cancelled,
                  let toolName = item.toolName?.lowercased() else {
                continue
            }

            if CodemodeNestedParser.isProgramTool(toolName) {
                let script = item.scriptCode
                for call in item.nestedCalls {
                    guard !call.status.isFailure,
                          writeToolNames.contains(call.name.lowercased()),
                          let callPath = call.filePath,
                          normalizePath(callPath) == target,
                          let patch = nestedPatchText(for: call, scriptCode: script),
                          !patch.isEmpty else {
                        continue
                    }
                    changeIndex += 1
                    let header = "diff --session #\(changeIndex) (codemode · \(call.name)) \(callPath)"
                    sections.append("\(header)\n\(patch)")
                }
                continue
            }

            guard writeToolNames.contains(toolName),
                  let itemPath = item.toolFilePath,
                  normalizePath(itemPath) == target,
                  let patch = patchText(for: item),
                  !patch.isEmpty else {
                continue
            }

            changeIndex += 1
            let header = "diff --session #\(changeIndex) (\(toolName)) \(itemPath)"
            sections.append("\(header)\n\(patch)")
        }

        return sections.joined(separator: "\n\n")
    }

    private static func nestedPatchText(for call: CodemodeNestedCall, scriptCode: String?) -> String? {
        if let diff = call.diff, !diff.isEmpty {
            return stripPatchHeaders(diff)
        }
        let lower = call.name.lowercased()
        if lower == "write" {
            let fromScript: String? = {
                guard let path = call.filePath, let scriptCode else { return nil }
                let extracted = CodemodeScriptSummary.extractWrittenContent(forPath: path, from: scriptCode)
                return (extracted?.isEmpty == false) ? extracted : nil
            }()
            let fromArgs = call.args?.string("content").flatMap { $0.isEmpty ? nil : $0 }
            let content: String?
            switch (fromScript, fromArgs) {
            case (let scriptText?, let argText?):
                content = scriptText.count >= argText.count ? scriptText : argText
            case (let scriptText?, nil):
                content = scriptText
            case (nil, let argText?):
                content = argText
            case (nil, nil):
                content = nil
            }
            if let content, !content.isEmpty {
                return formatUnified([(old: "", new: content)])
            }
            return nil
        }
        if let args = call.args {
            var blocks: [(old: String, new: String)] = []
            if let edits = args.array("edits"), !edits.isEmpty {
                blocks = edits.compactMap { block in
                    let old = block.string("oldText") ?? block.string("old_string") ?? ""
                    let new = block.string("newText") ?? block.string("new_string") ?? ""
                    return (old.isEmpty && new.isEmpty) ? nil : (old: old, new: new)
                }
            } else {
                let old = args.string("oldText") ?? args.string("old_string") ?? ""
                let new = args.string("newText") ?? args.string("new_string") ?? ""
                if !old.isEmpty || !new.isEmpty {
                    blocks = [(old: old, new: new)]
                }
            }
            if !blocks.isEmpty {
                let unified = formatUnified(blocks)
                return unified.isEmpty ? nil : unified
            }
            if let rawPatch = args.string("patch") ?? args.string("diff"), !rawPatch.isEmpty {
                return stripPatchHeaders(rawPatch)
            }
        }
        if let output = call.output, looksLikeUnifiedDiff(output) {
            return stripPatchHeaders(output)
        }
        return nil
    }

    private static func stripPatchHeaders(_ patch: String) -> String? {
        if patch.contains("\n@@ ") || patch.hasPrefix("@@ ") {
            let lines = patch.split(separator: "\n", omittingEmptySubsequences: false)
            let body = lines.drop { !$0.hasPrefix("@@") }
            let text = body.joined(separator: "\n").trimmingCharacters(in: .newlines)
            return text.isEmpty ? nil : text
        }
        let trimmed = patch.trimmingCharacters(in: .newlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func patchText(for item: TranscriptItem) -> String? {
        if let patch = item.toolDetails?.string("patch") ?? item.toolDetails?.string("diff"),
           !patch.isEmpty,
           let cleaned = stripPatchHeaders(patch) {
            return cleaned
        }

        let blocks = item.editBlocks
        if !blocks.isEmpty {
            let unified = formatUnified(blocks)
            if !unified.isEmpty { return unified }
        }

        if let argPatch = item.toolArguments?.string("patch")
            ?? item.toolArguments?.string("diff")
            ?? item.toolArguments?.string("input"),
           looksLikeUnifiedDiff(argPatch),
           let cleaned = stripPatchHeaders(argPatch) {
            return cleaned
        }

        if let output = item.toolOutput,
           looksLikeUnifiedDiff(output),
           let cleaned = stripPatchHeaders(output) {
            return cleaned
        }

        return nil
    }

    private static func looksLikeUnifiedDiff(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("diff --git")
            || trimmed.hasPrefix("@@")
            || trimmed.contains("\n@@ ")
            || (trimmed.hasPrefix("--- ") && trimmed.contains("\n+++ "))
    }

    private static func extractPathFromDiff(_ patch: String) -> String? {
        for raw in patch.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw)
            for prefix in ["+++ b/", "+++ ", "*** Update File: ", "*** Add File: "] {
                if line.hasPrefix(prefix) {
                    let candidate = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                    if !candidate.isEmpty && candidate != "/dev/null" { return candidate }
                }
            }
        }
        return nil
    }

    private static func formatUnified(_ blocks: [(old: String, new: String)]) -> String {
        var sections: [String] = []
        var oldCursor = 1
        var newCursor = 1
        for (index, block) in blocks.enumerated() {
            var blockLines: [String] = []
            append(block.old, marker: "-", to: &blockLines)
            append(block.new, marker: "+", to: &blockLines)
            guard !blockLines.isEmpty else { continue }
            let oldCount = blockLines.reduce(0) { $0 + ($1.hasPrefix("-") ? 1 : 0) }
            let newCount = blockLines.reduce(0) { $0 + ($1.hasPrefix("+") ? 1 : 0) }
            let oldStart = oldCount > 0 ? oldCursor : 0
            let newStart = newCount > 0 ? newCursor : 0
            let heading = blocks.count > 1 ? " edit \(index + 1)" : ""
            sections.append("@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@\(heading)")
            sections.append(contentsOf: blockLines)
            oldCursor += oldCount
            newCursor += newCount
        }
        return sections.joined(separator: "\n")
    }

    private static func append(_ text: String, marker: String, to lines: inout [String]) {
        guard !text.isEmpty else { return }
        var parts = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if parts.last == "" { parts.removeLast() }
        for part in parts { lines.append(marker + part) }
    }

    private static func normalizePath(_ path: String) -> String {
        var result = path
        while result.hasPrefix("./") {
            result.removeFirst(2)
        }
        while result.contains("//") {
            result = result.replacingOccurrences(of: "//", with: "/")
        }
        return result
    }
}
