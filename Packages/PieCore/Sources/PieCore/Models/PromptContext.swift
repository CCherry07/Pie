//
//  PromptContext.swift
//  PiCode
//
//  Structured carried-context items attached to Main or Sidecar prompts
//  (selection quotes, review annotations, linked main-session context,
//  Sidecar conclusions, subagent findings, and browser captures), plus a
//  lossless wire codec and backward-compatible legacy Markdown parser so
//  prompts echo cleanly in both the Composer and Transcript across reloads.
//

import Foundation

/// A single carried context payload attached to a prompt before sending or
/// parsed back out of a persisted user message in the transcript.
public struct PromptContext: Identifiable, Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Equatable, Hashable, Sendable {
        /// Linked main-session read-only context summary carried into Sidecar.
        case sidecarLinked
        /// Direct selection quote from Transcript, Diff, Code Editor, Tool Output, Terminal, or Browser.
        case quote
        /// One or more review annotations routed from the pending annotation pool.
        case annotations
        /// Sidecar assistant response routed back to Main Chat.
        case sidecarConclusion
        /// Subagent findings routed back to Main Chat.
        case subagentReport
        /// Browser diagnostics or picked DOM element routed to Main or Sidecar.
        case browserContext
    }

    public var id: UUID
    public var kind: Kind
    /// Compact contextual source label (e.g. `AppState.swift:L42–48`, `bash`, `Terminal`, `reviewer`).
    /// Intentionally `nil` for plain transcript quotes so the pill renders cleanly as `“ <snippet>`.
    public var sourceLabel: String?
    /// Single-line preview text displayed inside the compact pill.
    public var preview: String
    /// Full LLM-facing Markdown/text payload serialized into the prompt.
    public var content: String
    /// Optional item count (e.g. number of review annotations in a batch).
    public var itemCount: Int?
    /// Optional human-friendly body shown in hover cards and expanded `Show` drawers.
    public var displayBody: String?

    public init(
        id: UUID = UUID(),
        kind: Kind,
        sourceLabel: String? = nil,
        preview: String,
        content: String,
        itemCount: Int? = nil,
        displayBody: String? = nil
    ) {
        self.id = id
        self.kind = kind
        let cleanedSource = sourceLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sourceLabel = (cleanedSource?.isEmpty == false) ? cleanedSource : nil
        self.preview = preview.trimmingCharacters(in: .whitespacesAndNewlines)
        self.content = content.trimmingCharacters(in: .whitespacesAndNewlines)
        self.itemCount = itemCount
        let cleanedDisplay = displayBody?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.displayBody = (cleanedDisplay?.isEmpty == false) ? cleanedDisplay : nil
    }

    /// Clean, human-readable body for Composer hover preview cards and Transcript `Show` drawers.
    public var readableBody: String {
        if let displayBody, !displayBody.isEmpty {
            return displayBody
        }
        return Self.deriveReadableBody(kind: kind, content: content)
    }

    /// Whether the readable body is primarily code/diff/terminal output (prefer monospace in hover cards).
    public var prefersMonospacePreview: Bool {
        switch kind {
        case .quote:
            let body = readableBody
            if body.contains("```") { return true }
            if let source = sourceLabel?.lowercased() {
                if source.contains(":l") || source == "terminal" || source == "bash" {
                    return true
                }
            }
            return false
        case .browserContext:
            return readableBody.contains("```")
        default:
            return false
        }
    }

    /// Compact leading prefix label for pill display (e.g. `Started from`, `AppState.swift:L42`, `2 annotations`).
    public var pillPrefixText: String? {
        switch kind {
        case .sidecarLinked:
            return PieCoreL10n.string("Started from")
        case .quote:
            return sourceLabel
        case .annotations:
            let count = itemCount ?? 1
            let countText = count == 1
                ? PieCoreL10n.string("1 annotation")
                : PieCoreL10n.string("\(count) annotations")
            if let sourceLabel, !sourceLabel.isEmpty {
                return "\(countText) · \(sourceLabel)"
            }
            return countText
        case .sidecarConclusion:
            return PieCoreL10n.string("From Sidecar")
        case .subagentReport:
            if let sourceLabel, !sourceLabel.isEmpty {
                return PieCoreL10n.string("Subagent (\(sourceLabel))")
            }
            return PieCoreL10n.string("Subagent")
        case .browserContext:
            return sourceLabel ?? PieCoreL10n.string("Browser")
        }
    }

    /// Clean popover header title when inspecting a chip in Composer.
    public var inspectorHeading: String {
        switch kind {
        case .sidecarLinked:
            return PieCoreL10n.string("Linked main context")
        case .quote:
            if let sourceLabel, !sourceLabel.isEmpty {
                return sourceLabel
            }
            return PieCoreL10n.string("Quoted context")
        case .annotations:
            let count = itemCount ?? 1
            return count == 1
                ? PieCoreL10n.string("1 review annotation")
                : PieCoreL10n.string("\(count) review annotations")
        case .sidecarConclusion:
            return PieCoreL10n.string("From Sidecar")
        case .subagentReport:
            if let sourceLabel, !sourceLabel.isEmpty {
                return PieCoreL10n.string("Subagent (\(sourceLabel))")
            }
            return PieCoreL10n.string("Subagent findings")
        case .browserContext:
            return sourceLabel ?? PieCoreL10n.string("Browser context")
        }
    }

    // MARK: - Factories

    public static func sidecarLinked(from input: SidecarContextSummaryInput) -> PromptContext? {
        let cleanedTurns = input.recentTurns.compactMap { turn -> SidecarTurnDigest? in
            let cleanedText: String
            if turn.role == .user {
                cleanedText = PromptContextCodec.cleanPromptSummary(from: turn.text, limit: SidecarContextBuilder.maxTurnSnippetCharacters)
                    ?? turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                cleanedText = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !cleanedText.isEmpty else { return nil }
            return SidecarTurnDigest(role: turn.role, text: cleanedText)
        }
        let cleanedInput = SidecarContextSummaryInput(
            projectName: input.projectName,
            gitBranch: input.gitBranch,
            activeFilePath: input.activeFilePath,
            recentTurns: cleanedTurns
        )
        guard let summary = SidecarContextBuilder.buildContextPrefix(from: cleanedInput) else {
            return nil
        }

        let anchorPreview: String = {
            if let lastUser = cleanedTurns.last(where: { $0.role == .user }),
               let snippet = singleLineSnippet(lastUser.text, limit: 88) {
                return snippet
            }
            if let lastAssistant = cleanedTurns.last(where: { $0.role == .assistant }),
               let snippet = SidecarPillSnapshot.sanitizePreview(lastAssistant.text, maxLength: 88) {
                return snippet
            }
            if let activeFile = input.activeFilePath?.trimmingCharacters(in: .whitespacesAndNewlines), !activeFile.isEmpty {
                return (activeFile as NSString).lastPathComponent
            }
            return input.projectName
        }()

        let readable = stripLinkedHeader(summary)
        return PromptContext(
            kind: .sidecarLinked,
            sourceLabel: input.projectName,
            preview: anchorPreview,
            content: summary,
            displayBody: readable
        )
    }

    public static func sidecarLinked(fromRawSummary raw: String) -> PromptContext? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let preview = extractLinkedPreview(from: trimmed) ?? PieCoreL10n.string("Main session")
        return PromptContext(
            kind: .sidecarLinked,
            sourceLabel: extractLinkedProjectName(from: trimmed),
            preview: preview,
            content: trimmed,
            displayBody: stripLinkedHeader(trimmed)
        )
    }

    public static func quote(from snapshot: TextSelectionSnapshot) -> PromptContext? {
        let normalized = ReviewAnnotation.normalizeQuote(snapshot.selectedText) ?? snapshot.trimmedText
        guard !normalized.isEmpty else { return nil }
        let formatted = ReviewAnnotationFormatter.formatDirectQuote(snapshot, note: nil)
        guard !formatted.isEmpty else { return nil }

        let sourceLabel = compactSourceLabel(for: snapshot.source, omitPlainTranscriptRole: true)
        let preview = singleLineSnippet(normalized, limit: 120) ?? normalized.oneLinePreview(limit: 120)

        let displayBody: String
        switch snapshot.source {
        case .transcript, .selection:
            displayBody = normalized
        default:
            displayBody = formatted
        }

        return PromptContext(
            kind: .quote,
            sourceLabel: sourceLabel,
            preview: preview,
            content: formatted,
            displayBody: displayBody
        )
    }

    public static func annotations(_ annotations: [ReviewAnnotation]) -> PromptContext? {
        guard !annotations.isEmpty else { return nil }
        let formatted = ReviewAnnotationFormatter.format(annotations)
        guard !formatted.isEmpty else { return nil }

        var uniqueSources: [String] = []
        for ann in annotations {
            let label = compactSourceLabel(for: ann.source, omitPlainTranscriptRole: false) ?? ann.source.displayTitle
            if !label.isEmpty, !uniqueSources.contains(label) {
                uniqueSources.append(label)
            }
        }
        let sourceSummary: String?
        if uniqueSources.isEmpty {
            sourceSummary = nil
        } else if uniqueSources.count <= 2 {
            sourceSummary = uniqueSources.joined(separator: ", ")
        } else {
            sourceSummary = "\(uniqueSources[0]), \(uniqueSources[1]) +\(uniqueSources.count - 2)"
        }

        let firstComment = annotations
            .map { $0.body.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        let firstQuote = annotations
            .compactMap { $0.quote ?? ($0.linePreview.isEmpty ? nil : $0.linePreview) }
            .first
        let previewSource = firstComment ?? firstQuote ?? sourceSummary ?? PieCoreL10n.string("Review annotations")
        let preview = singleLineSnippet(previewSource, limit: 110) ?? previewSource.oneLinePreview(limit: 110)

        return PromptContext(
            kind: .annotations,
            sourceLabel: sourceSummary,
            preview: preview,
            content: formatted,
            itemCount: annotations.count,
            displayBody: formatted
        )
    }

    public static func sidecarConclusion(_ response: String) -> PromptContext? {
        let trimmed = response.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let formatted = ReviewAnnotationFormatter.formatSidecarConclusion(trimmed)
        let preview = SidecarPillSnapshot.sanitizePreview(trimmed, maxLength: 100)
            ?? singleLineSnippet(trimmed, limit: 100)
            ?? PieCoreL10n.string("Sidecar reply")
        return PromptContext(
            kind: .sidecarConclusion,
            sourceLabel: PieCoreL10n.string("Sidecar"),
            preview: preview,
            content: formatted,
            displayBody: trimmed
        )
    }

    public static func subagentReport(_ report: String, title: String) -> PromptContext? {
        let trimmed = report.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = cleanTitle.isEmpty ? PieCoreL10n.string("Subagent") : cleanTitle
        let formatted = "Subagent (`\(resolvedTitle)`) findings:\n\n\(trimmed)"
        let preview = SidecarPillSnapshot.sanitizePreview(trimmed, maxLength: 100)
            ?? singleLineSnippet(trimmed, limit: 100)
            ?? resolvedTitle
        return PromptContext(
            kind: .subagentReport,
            sourceLabel: resolvedTitle,
            preview: preview,
            content: formatted,
            displayBody: trimmed
        )
    }

    public static func browserContext(markdown: String, sourceLabel: String?) -> PromptContext? {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let preview = SidecarPillSnapshot.sanitizePreview(trimmed, maxLength: 100)
            ?? singleLineSnippet(trimmed, limit: 100)
            ?? (sourceLabel ?? PieCoreL10n.string("Browser"))
        return PromptContext(
            kind: .browserContext,
            sourceLabel: sourceLabel,
            preview: preview,
            content: trimmed,
            displayBody: trimmed
        )
    }

    // MARK: - Internal Helpers

    public static func compactSourceLabel(
        for source: AnnotationSource,
        omitPlainTranscriptRole: Bool
    ) -> String? {
        switch source {
        case .diff(let filePath, _, _, let start, let end):
            let name = (filePath as NSString).lastPathComponent
            let range = end > start ? "L\(start)–\(end)" : "L\(start)"
            return name.isEmpty ? range : "\(name):\(range)"
        case .file(let filePath, let start, let end):
            let name = (filePath as NSString).lastPathComponent
            let range = end > start ? "L\(start)–\(end)" : "L\(start)"
            return name.isEmpty ? range : "\(name):\(range)"
        case .transcript(_, let role, let label):
            if let label, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return label
            }
            return omitPlainTranscriptRole ? nil : role.promptLabel
        case .toolOutput(_, let toolName):
            let trimmed = toolName.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .terminal(let workingDirectory):
            if let dir = workingDirectory, !dir.isEmpty {
                let name = (dir as NSString).lastPathComponent
                if !name.isEmpty { return "\(PieCoreL10n.string("Terminal")) · \(name)" }
            }
            return PieCoreL10n.string("Terminal")
        case .browser(_, let urlString, let title, let selector):
            if let selector, !selector.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return selector
            }
            if let url = URL(string: urlString), let host = url.host, !host.isEmpty {
                if let port = url.port {
                    return "\(host):\(port)"
                }
                return host
            }
            if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return title.oneLinePreview(limit: 32)
            }
            return PieCoreL10n.string("Browser")
        case .selection(let surfaceLabel):
            let trimmed = surfaceLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    public static func singleLineSnippet(_ raw: String, limit: Int = 120) -> String? {
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        guard collapsed.count > limit else { return collapsed }
        return String(collapsed.prefix(max(1, limit - 1))).trimmingCharacters(in: .whitespaces) + "…"
    }

    public static func deriveReadableBody(kind: Kind, content: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .sidecarLinked:
            return stripLinkedHeader(trimmed)
        case .quote:
            if let unquoted = stripTranscriptRegardingQuote(trimmed) {
                return unquoted
            }
            return trimmed
        case .sidecarConclusion:
            if trimmed.hasPrefix("From Sidecar:\n\n") {
                return String(trimmed.dropFirst("From Sidecar:\n\n".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return trimmed
        case .subagentReport:
            if trimmed.hasPrefix("Subagent ("),
               let range = trimmed.range(of: ") findings:\n\n") {
                return String(trimmed[range.upperBound...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return trimmed
        case .annotations, .browserContext:
            return trimmed
        }
    }

    fileprivate static func stripLinkedHeader(_ summary: String) -> String {
        let marker = "[Linked main session context — read-only summary]"
        if summary.hasPrefix(marker) {
            return String(summary.dropFirst(marker.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return summary
    }

    fileprivate static func stripTranscriptRegardingQuote(_ raw: String) -> String? {
        let prefixes = [
            "Regarding assistant reply:\n",
            "Regarding user message:\n",
            "Regarding system notice:\n"
        ]
        guard let prefix = prefixes.first(where: { raw.hasPrefix($0) }) else { return nil }
        let body = String(raw.dropFirst(prefix.count))
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
        guard !lines.isEmpty, lines.allSatisfy({ $0.hasPrefix(">") }) else { return nil }
        let unquoted = lines.map { line -> String in
            if line.hasPrefix("> ") { return String(line.dropFirst(2)) }
            if line.hasPrefix(">") { return String(line.dropFirst(1)) }
            return String(line)
        }.joined(separator: "\n")
        return unquoted.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    fileprivate static func extractLinkedPreview(from summary: String) -> String? {
        var lastUser: String?
        var lastAssistant: String?
        var activeFile: String?
        var projectName: String?

        for rawLine in summary.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("- User: ") {
                let value = String(line.dropFirst("- User: ".count)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { lastUser = value }
            } else if line.hasPrefix("- Assistant: ") {
                let value = String(line.dropFirst("- Assistant: ".count)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { lastAssistant = value }
            } else if line.contains("Active inspector file: "),
                      let range = line.range(of: "Active inspector file: ") {
                let path = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !path.isEmpty { activeFile = (path as NSString).lastPathComponent }
            } else if line.hasPrefix("Project: ") {
                let rest = String(line.dropFirst("Project: ".count))
                let head = rest.components(separatedBy: " · ").first ?? rest
                let withoutBranch = head.components(separatedBy: " (branch:").first ?? head
                let cleaned = withoutBranch.trimmingCharacters(in: .whitespaces)
                if !cleaned.isEmpty { projectName = cleaned }
            }
        }

        if let lastUser, let s = singleLineSnippet(lastUser, limit: 88) { return s }
        if let lastAssistant, let s = SidecarPillSnapshot.sanitizePreview(lastAssistant, maxLength: 88) { return s }
        if let activeFile { return activeFile }
        return projectName
    }

    fileprivate static func extractLinkedProjectName(from summary: String) -> String? {
        for rawLine in summary.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Project: ") {
                let rest = String(line.dropFirst("Project: ".count))
                let head = rest.components(separatedBy: " · ").first ?? rest
                let withoutBranch = head.components(separatedBy: " (branch:").first ?? head
                let cleaned = withoutBranch.trimmingCharacters(in: .whitespaces)
                if !cleaned.isEmpty { return cleaned }
            }
        }
        return nil
    }
}

// MARK: - Wire Codec & Legacy Markdown Parser

public enum PromptContextCodec {
    public static let openTagPrefix = "<pie-context"
    public static let closeTag = "</pie-context>"
    private static let escapedCloseTag = "<\\/pie-context>"

    public struct ParsedUserPrompt: Equatable, Sendable {
        public var skill: TranscriptItem.SkillInvocation?
        public var contexts: [PromptContext]
        public var userText: String
        /// Exact leading serialized context segment (preserved during inline fork-edit).
        public var rawContextPrefix: String?

        public init(
            skill: TranscriptItem.SkillInvocation? = nil,
            contexts: [PromptContext],
            userText: String,
            rawContextPrefix: String? = nil
        ) {
            self.skill = skill
            self.contexts = contexts
            self.userText = userText
            self.rawContextPrefix = rawContextPrefix
        }

        public var isContextOnly: Bool {
            !contexts.isEmpty && userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Serializes carried contexts + user prompt into an LLM-friendly wire prompt
    /// that round-trips losslessly through `pi-rs` JSONL session persistence.
    public static func compose(userText: String, contexts: [PromptContext]) -> String {
        let trimmedUser = userText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !contexts.isEmpty else { return trimmedUser }

        let serializedBlocks = contexts.map(serializeTag).joined(separator: "\n\n")
        guard !trimmedUser.isEmpty else { return serializedBlocks }

        // Keep leading `/skill:<name>` or `/command` at byte 0 so `pi-rs` slash-command
        // expansion still triggers cleanly.
        if trimmedUser.hasPrefix("/skill:") {
            let afterPrefix = trimmedUser.dropFirst("/skill:".count)
            let nameEnd = afterPrefix.firstIndex(where: { $0.isWhitespace }) ?? afterPrefix.endIndex
            let invocation = String(trimmedUser[..<nameEnd])
            let rest = String(trimmedUser[nameEnd...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if rest.isEmpty {
                return "\(invocation)\n\n\(serializedBlocks)"
            }
            return "\(invocation)\n\n\(serializedBlocks)\n\n\(rest)"
        }
        if trimmedUser.hasPrefix("/") {
            return "\(trimmedUser)\n\n\(serializedBlocks)"
        }

        return "\(serializedBlocks)\n\n\(trimmedUser)"
    }

    /// True when `prompt` is a bare slash command (excluding `/skill:`) that should
    /// not have auto-linked Sidecar context prepended when no explicit context chips exist.
    public static func isBareNonSkillSlashCommand(_ prompt: String) -> Bool {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/"), !trimmed.hasPrefix("/skill:") else { return false }
        return !trimmed.contains("\n")
    }

    /// Strips non-printable ASCII C0 control characters (such as `U+0008` Backspace
    /// emitted by macOS IME / key-event edge cases into `STTextView`), `U+007F` DEL,
    /// and `U+FFFC` Object Replacement Character while preserving tabs (`\t`),
    /// newlines (`\n`, `\r`), and all printable Unicode / CJK / emoji scalars.
    /// Zero-allocation fast path when the string contains no control characters.
    public static func strippingNonPrintableControls(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: isDisallowedControlScalar) else {
            return text
        }
        var filtered = String.UnicodeScalarView()
        filtered.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars where !isDisallowedControlScalar(scalar) {
            filtered.append(scalar)
        }
        return String(filtered)
    }

    private static func isDisallowedControlScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v <= 0x08 || v == 0x0B || v == 0x0C || (v >= 0x0E && v <= 0x1F) || v == 0x7F || v == 0xFFFC {
            return true
        }
        return false
    }

    /// Parses any user prompt (newly serialized `<pie-context>` tags OR historical
    /// Pie Markdown blocks) into structured contexts + clean user prompt text.
    public static func parse(_ rawText: String) -> ParsedUserPrompt {
        let trimmed = strippingNonPrintableControls(rawText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ParsedUserPrompt(skill: nil, contexts: [], userText: "", rawContextPrefix: nil)
        }

        var working = trimmed
        var skill: TranscriptItem.SkillInvocation?

        // 1. Optional leading `<skill ...>...</skill>` or `/skill:<name>`.
        if let parsedSkill = extractLeadingSkill(from: working) {
            skill = parsedSkill
            working = parsedSkill.userText
        }

        // 2. Structured `<pie-context ...>...</pie-context>` blocks (exact round-trip).
        let structured = extractLeadingStructuredTags(from: working)
        if !structured.contexts.isEmpty {
            var remainingUser = structured.remainder
            if skill == nil, let trailingSkill = extractLeadingSkill(from: remainingUser) {
                skill = trailingSkill
                remainingUser = trailingSkill.userText
            }
            if var s = skill {
                s.userText = remainingUser
                skill = s
            }
            return ParsedUserPrompt(
                skill: skill,
                contexts: structured.contexts,
                userText: remainingUser,
                rawContextPrefix: structured.rawPrefix
            )
        }

        // 3. Backward-compatible parsing for historical sessions written before `<pie-context>`.
        let legacy = extractLegacyContexts(from: working)
        if !legacy.contexts.isEmpty {
            var remainingUser = legacy.remainder
            if skill == nil, let trailingSkill = extractLeadingSkill(from: remainingUser) {
                skill = trailingSkill
                remainingUser = trailingSkill.userText
            }
            if var s = skill {
                s.userText = remainingUser
                skill = s
            }
            return ParsedUserPrompt(
                skill: skill,
                contexts: legacy.contexts,
                userText: remainingUser,
                rawContextPrefix: legacy.rawPrefix
            )
        }

        return ParsedUserPrompt(
            skill: skill,
            contexts: [],
            userText: working,
            rawContextPrefix: nil
        )
    }

    /// Produces a clean single-line summary for sidebar session titles, turn metadata,
    /// and auto-titling, never exposing raw `<pie-context>` tags or linked context walls.
    public static func cleanPromptSummary(from rawText: String, limit: Int = 140) -> String? {
        let parsed = parse(rawText)
        let candidate: String
        if !parsed.userText.isEmpty {
            candidate = parsed.userText
        } else if let primary = parsed.contexts.last(where: { $0.kind != .sidecarLinked }) ?? parsed.contexts.last {
            candidate = primary.preview
        } else {
            candidate = rawText
        }
        return PromptContext.singleLineSnippet(candidate, limit: limit)
    }

    // MARK: - Tag Serialization

    public static func serializeTag(_ context: PromptContext) -> String {
        var attrs: [String] = ["kind=\"\(escapeAttr(context.kind.rawValue))\""]
        if let source = context.sourceLabel, !source.isEmpty {
            attrs.append("source=\"\(escapeAttr(source))\"")
        }
        if !context.preview.isEmpty {
            attrs.append("preview=\"\(escapeAttr(context.preview))\"")
        }
        if let count = context.itemCount, count > 0 {
            attrs.append("count=\"\(count)\"")
        }
        let safeBody = context.content.replacingOccurrences(of: closeTag, with: escapedCloseTag)
        return "\(openTagPrefix) \(attrs.joined(separator: " "))>\n\(safeBody)\n\(closeTag)"
    }

    private static func escapeAttr(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\r", with: "&#13;")
            .replacingOccurrences(of: "\n", with: "&#10;")
    }

    private static func unescapeAttr(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&#10;", with: "\n")
            .replacingOccurrences(of: "&#13;", with: "\r")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    // MARK: - Structured Tag Extraction

    private static func extractLeadingStructuredTags(
        from text: String
    ) -> (contexts: [PromptContext], remainder: String, rawPrefix: String?) {
        var cursor = text.startIndex
        var contexts: [PromptContext] = []
        var lastTagEnd: String.Index?

        while cursor < text.endIndex {
            while cursor < text.endIndex, text[cursor].isWhitespace {
                cursor = text.index(after: cursor)
            }
            guard text[cursor...].hasPrefix(openTagPrefix) else { break }

            let afterPrefix = text.index(cursor, offsetBy: openTagPrefix.count)
            guard afterPrefix < text.endIndex else { break }
            let boundary = text[afterPrefix]
            guard boundary == " " || boundary == ">" || boundary == "\n" || boundary == "\t" else { break }

            guard let openEnd = findOpeningTagEnd(in: text, from: afterPrefix),
                  let closeRange = text.range(of: closeTag, range: openEnd..<text.endIndex) else {
                break
            }

            let attrString = String(text[afterPrefix..<openEnd])
            let attrs = parseAttributes(attrString)
            let bodyStart = text.index(after: openEnd)
            let rawBody = String(text[bodyStart..<closeRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: escapedCloseTag, with: closeTag)

            let kind = attrs["kind"].flatMap(PromptContext.Kind.init(rawValue:)) ?? .quote
            let source = attrs["source"]
            let itemCount = attrs["count"].flatMap(Int.init)
            let preview = attrs["preview"]
                ?? PromptContext.singleLineSnippet(PromptContext.deriveReadableBody(kind: kind, content: rawBody), limit: 110)
                ?? ""

            contexts.append(
                PromptContext(
                    kind: kind,
                    sourceLabel: source,
                    preview: preview,
                    content: rawBody,
                    itemCount: itemCount
                )
            )
            cursor = closeRange.upperBound
            lastTagEnd = closeRange.upperBound
        }

        guard let lastTagEnd, !contexts.isEmpty else {
            return ([], text, nil)
        }

        let rawPrefix = String(text[..<lastTagEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        let remainder = String(text[lastTagEnd...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (contexts, remainder, rawPrefix)
    }

    private static func findOpeningTagEnd(in text: String, from start: String.Index) -> String.Index? {
        var idx = start
        var inQuotes = false
        while idx < text.endIndex {
            let ch = text[idx]
            if ch == "\"" {
                inQuotes.toggle()
            } else if ch == ">" && !inQuotes {
                return idx
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    private static func parseAttributes(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        var idx = raw.startIndex
        while idx < raw.endIndex {
            while idx < raw.endIndex, raw[idx].isWhitespace {
                idx = raw.index(after: idx)
            }
            guard idx < raw.endIndex else { break }
            let keyStart = idx
            while idx < raw.endIndex, raw[idx] != "=", !raw[idx].isWhitespace {
                idx = raw.index(after: idx)
            }
            let key = String(raw[keyStart..<idx])
            while idx < raw.endIndex, raw[idx].isWhitespace {
                idx = raw.index(after: idx)
            }
            guard idx < raw.endIndex, raw[idx] == "=" else { break }
            idx = raw.index(after: idx)
            while idx < raw.endIndex, raw[idx].isWhitespace {
                idx = raw.index(after: idx)
            }
            guard idx < raw.endIndex, raw[idx] == "\"" else { break }
            idx = raw.index(after: idx)
            let valStart = idx
            while idx < raw.endIndex, raw[idx] != "\"" {
                idx = raw.index(after: idx)
            }
            let value = String(raw[valStart..<idx])
            if !key.isEmpty {
                result[key] = unescapeAttr(value)
            }
            if idx < raw.endIndex {
                idx = raw.index(after: idx)
            }
        }
        return result
    }

    // MARK: - Skill Envelope Extraction

    private static func extractLeadingSkill(from trimmed: String) -> TranscriptItem.SkillInvocation? {
        if trimmed.hasPrefix("<skill ") || trimmed.hasPrefix("<skill>"),
           let closeTagRange = trimmed.range(of: "</skill>") {
            let headerEnd = trimmed.firstIndex(of: ">") ?? trimmed.startIndex
            let header = String(trimmed[trimmed.startIndex..<headerEnd])
            var name = "skill"
            if let nameRange = header.range(of: "name=\""),
               let quoteEnd = header[nameRange.upperBound...].firstIndex(of: "\"") {
                let parsed = String(header[nameRange.upperBound..<quoteEnd])
                if !parsed.isEmpty { name = parsed }
            }
            let bodyStart = headerEnd < trimmed.endIndex ? trimmed.index(after: headerEnd) : headerEnd
            let body = String(trimmed[bodyStart..<closeTagRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let trailing = String(trimmed[closeTagRange.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return TranscriptItem.SkillInvocation(name: name, skillBody: body.isEmpty ? nil : body, userText: trailing)
        }
        if trimmed.hasPrefix("/skill:") {
            let afterPrefix = trimmed.dropFirst("/skill:".count)
            let nameEnd = afterPrefix.firstIndex(where: { $0.isWhitespace }) ?? afterPrefix.endIndex
            let name = String(afterPrefix[..<nameEnd])
            if !name.isEmpty {
                let rest = String(afterPrefix[nameEnd...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return TranscriptItem.SkillInvocation(name: name, skillBody: nil, userText: rest)
            }
        }
        return nil
    }

    // MARK: - Legacy Markdown Context Extraction

    private static func extractLegacyContexts(
        from text: String
    ) -> (contexts: [PromptContext], remainder: String, rawPrefix: String?) {
        var working = text
        var contexts: [PromptContext] = []
        var prefixSegments: [String] = []

        // 1. Legacy Sidecar linked summary: `[Linked main session context — read-only summary] ... \n\n---\n\n`
        let linkedMarker = "[Linked main session context — read-only summary]"
        if working.hasPrefix(linkedMarker),
           let sepRange = working.range(of: "\n\n---\n\n") {
            let summaryBlock = String(working[..<sepRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let linked = PromptContext.sidecarLinked(fromRawSummary: summaryBlock) {
                contexts.append(linked)
                prefixSegments.append(String(working[..<sepRange.upperBound]).trimmingCharacters(in: .whitespacesAndNewlines))
                working = String(working[sepRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // 2. Legacy direct quote: `Regarding <source>:\n> ...` or `Regarding <source>:\n```...````
        if let legacyQuote = extractLegacyDirectQuote(from: working) {
            contexts.append(legacyQuote.context)
            prefixSegments.append(legacyQuote.rawBlock)
            working = legacyQuote.remainder
        } else if let legacyAnnotations = extractLegacyAnnotations(from: working) {
            contexts.append(legacyAnnotations.context)
            prefixSegments.append(legacyAnnotations.rawBlock)
            working = legacyAnnotations.remainder
        } else if let legacyConclusion = extractLegacySidecarConclusion(from: working) {
            contexts.append(legacyConclusion.context)
            prefixSegments.append(legacyConclusion.rawBlock)
            working = legacyConclusion.remainder
        } else if let legacySubagent = extractLegacySubagentReport(from: working) {
            contexts.append(legacySubagent.context)
            prefixSegments.append(legacySubagent.rawBlock)
            working = legacySubagent.remainder
        }

        guard !contexts.isEmpty else {
            return ([], text, nil)
        }
        let rawPrefix = prefixSegments.joined(separator: "\n\n")
        return (contexts, working, rawPrefix)
    }

    private static func extractLegacyDirectQuote(
        from text: String
    ) -> (context: PromptContext, rawBlock: String, remainder: String)? {
        guard text.hasPrefix("Regarding "),
              let firstNewline = text.firstIndex(of: "\n") else {
            return nil
        }
        let headerLine = String(text[..<firstNewline]).trimmingCharacters(in: .whitespaces)
        guard headerLine.hasSuffix(":") else { return nil }
        let headerTarget = String(headerLine.dropFirst("Regarding ".count).dropLast())
            .trimmingCharacters(in: .whitespaces)
        guard !headerTarget.isEmpty else { return nil }

        let afterHeaderStart = text.index(after: firstNewline)
        let afterHeader = String(text[afterHeaderStart...])
        let lines = afterHeader.split(separator: "\n", omittingEmptySubsequences: false)
        guard let firstBodyLine = lines.first else { return nil }

        let sourceLabel = legacySourceLabel(fromRegardingTarget: headerTarget)

        // Case A: Transcript blockquote (`> ...`)
        if firstBodyLine.hasPrefix(">") {
            var endLineIdx = 0
            while endLineIdx < lines.count, lines[endLineIdx].hasPrefix(">") {
                endLineIdx += 1
            }
            let quoteLines = lines[..<endLineIdx]
            let blockText = headerLine + "\n" + quoteLines.joined(separator: "\n")
            let unquoted = quoteLines.map { line -> String in
                if line.hasPrefix("> ") { return String(line.dropFirst(2)) }
                if line.hasPrefix(">") { return String(line.dropFirst(1)) }
                return String(line)
            }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)

            let remainingLines = lines[endLineIdx...]
            let remainder = remainingLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            let preview = PromptContext.singleLineSnippet(unquoted, limit: 120) ?? unquoted.oneLinePreview(limit: 120)
            let ctx = PromptContext(
                kind: .quote,
                sourceLabel: sourceLabel,
                preview: preview,
                content: blockText,
                displayBody: sourceLabel == nil ? unquoted : blockText
            )
            return (ctx, blockText, remainder)
        }

        // Case B: Fenced code block (``` or longer backtick run)
        let trimmedFirst = firstBodyLine.trimmingCharacters(in: .whitespaces)
        let fenceLen = trimmedFirst.prefix(while: { $0 == "`" }).count
        if fenceLen >= 3 {
            let closingFence = String(repeating: "`", count: fenceLen)
            var closeIdx: Int?
            for idx in 1..<lines.count {
                let candidate = lines[idx].trimmingCharacters(in: .whitespaces)
                if candidate.count >= fenceLen, candidate.allSatisfy({ $0 == "`" }), candidate.hasPrefix(closingFence) {
                    closeIdx = idx
                    break
                }
            }
            guard let closeIdx else { return nil }
            let codeBlockLines = lines[...closeIdx]
            let innerCode = lines[1..<closeIdx].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            let blockText = headerLine + "\n" + codeBlockLines.joined(separator: "\n")
            let remainder = lines[(closeIdx + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            let preview = PromptContext.singleLineSnippet(innerCode, limit: 120) ?? headerTarget
            let ctx = PromptContext(
                kind: .quote,
                sourceLabel: sourceLabel,
                preview: preview,
                content: blockText,
                displayBody: blockText
            )
            return (ctx, blockText, remainder)
        }

        return nil
    }

    private static func legacySourceLabel(fromRegardingTarget target: String) -> String? {
        let lower = target.lowercased()
        if lower == "assistant reply" || lower == "user message" || lower == "system notice" {
            return nil
        }
        if target.hasPrefix("`"), let closeTick = target.dropFirst().firstIndex(of: "`") {
            let inside = String(target[target.index(after: target.startIndex)..<closeTick])
            let base = (inside as NSString).lastPathComponent
            if !base.isEmpty { return base }
            return inside
        }
        return target.replacingOccurrences(of: "`", with: "")
    }

    private static func extractLegacyAnnotations(
        from text: String
    ) -> (context: PromptContext, rawBlock: String, remainder: String)? {
        let prefixes = ["Review comments:\n\n### ", "Review annotations:\n\n### "]
        guard prefixes.contains(where: { text.hasPrefix($0) }) else { return nil }

        let headingLines = text
            .components(separatedBy: .newlines)
            .filter { $0.hasPrefix("### ") }
        let count = max(1, headingLines.count)
        let firstHeading = headingLines.first?
            .replacingOccurrences(of: "### ", with: "")
            .replacingOccurrences(of: "`", with: "")
        let sourceLabel = firstHeading.map { heading -> String in
            let pathPart = heading.components(separatedBy: " (").first ?? heading
            let base = (pathPart as NSString).lastPathComponent
            return base.isEmpty ? pathPart : base
        }
        let preview = PromptContext.singleLineSnippet(firstHeading ?? PieCoreL10n.string("Review annotations"), limit: 100)
            ?? PieCoreL10n.string("Review annotations")
        let ctx = PromptContext(
            kind: .annotations,
            sourceLabel: sourceLabel,
            preview: preview,
            content: text,
            itemCount: count,
            displayBody: text
        )
        return (ctx, text, "")
    }

    private static func extractLegacySidecarConclusion(
        from text: String
    ) -> (context: PromptContext, rawBlock: String, remainder: String)? {
        guard text.hasPrefix("From Sidecar:\n\n") else { return nil }
        let body = String(text.dropFirst("From Sidecar:\n\n".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, let ctx = PromptContext.sidecarConclusion(body) else { return nil }
        return (ctx, text, "")
    }

    private static func extractLegacySubagentReport(
        from text: String
    ) -> (context: PromptContext, rawBlock: String, remainder: String)? {
        guard text.hasPrefix("Subagent (`"),
              let range = text.range(of: "`) findings:\n\n") else { return nil }
        let titleStart = text.index(text.startIndex, offsetBy: "Subagent (`".count)
        let title = String(text[titleStart..<range.lowerBound])
        let body = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, let ctx = PromptContext.subagentReport(body, title: title) else { return nil }
        return (ctx, text, "")
    }
}
