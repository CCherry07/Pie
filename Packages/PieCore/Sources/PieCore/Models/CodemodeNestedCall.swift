//
//  CodemodeNestedCall.swift
//  PiCode
//
//  Foundation-only parser for nested tool calls recorded by program tools such
//  as `codemode` and `fabric_exec`, plus lightweight static summary inference
//  while a script is still streaming before `details.calls` arrives.
//

import Foundation

public enum CodemodeNestedStatus: String, Equatable, Hashable, Sendable {
    case running
    case ok
    case error
    case cancelled

    public var isFailure: Bool { self == .error || self == .cancelled }
}

public struct CodemodeNestedCall: Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var status: CodemodeNestedStatus
    public var args: JSONValue?
    public var rawArgs: String?
    public var durationMs: Double?
    public var cost: Double? = nil
    public var error: String?
    public var output: String?
    public var diff: String?

    public init(
        id: String,
        name: String,
        status: CodemodeNestedStatus,
        args: JSONValue? = nil,
        rawArgs: String? = nil,
        durationMs: Double? = nil,
        cost: Double? = nil,
        error: String? = nil,
        output: String? = nil,
        diff: String? = nil
    ) {
        self.id = id
        self.name = name
        self.status = status
        self.args = args
        self.rawArgs = rawArgs
        self.durationMs = durationMs
        self.cost = cost
        self.error = error
        self.output = output
        self.diff = diff
    }

    /// Primary file path argument, when this nested call targeted a file.
    public var filePath: String? {
        for key in ["file_path", "path", "filePath"] {
            if let path = args?.string(key), !path.isEmpty { return path }
        }
        return nil
    }

    public var fileDisplayName: String? {
        guard let path = filePath else { return nil }
        return (path as NSString).lastPathComponent
    }

    /// Compact parent directory hint for `filePath` (e.g. `"src/App.tsx"` -> `"src/"`,
    /// `"Pie/PiCode/Features/Conversation/File.swift"` -> `"…/Features/Conversation/"`).
    public var directoryHint: String? {
        guard let rawPath = filePath, !rawPath.isEmpty else { return nil }
        var normalized = rawPath
        while normalized.hasPrefix("./") { normalized.removeFirst(2) }
        let dir = (normalized as NSString).deletingLastPathComponent
        guard !dir.isEmpty, dir != ".", dir != "/" else { return nil }
        let parts = dir.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return nil }
        if parts.count <= 2 {
            return parts.joined(separator: "/") + "/"
        }
        return "…/" + parts.suffix(2).joined(separator: "/") + "/"
    }

    /// 1-based starting line requested by a `read` or line-addressed call.
    public var startLine: Int? {
        for key in ["offset", "start_line", "line"] {
            if let value = args?.int(key), value > 0 {
                return value
            }
        }
        return nil
    }

    /// Compact line range badge (e.g. `"L1–120"`, `"L178–289"`, `"L45+"`) for
    /// paginated file reads so multiple reads of the same file stay distinct.
    public var lineRangeBadge: String? {
        let lower = name.lowercased()
        guard lower == "read" || lower == "view" else { return nil }
        let offset = args?.int("offset").flatMap { $0 > 0 ? $0 : nil }
        let limit = args?.int("limit").flatMap { $0 > 0 ? $0 : nil }
        if let offset, let limit {
            let end = offset + limit - 1
            return end <= offset ? "L\(offset)" : "L\(offset)–\(end)"
        }
        if let start = args?.int("start_line"), start > 0,
           let end = args?.int("end_line"), end >= start {
            return end == start ? "L\(start)" : "L\(start)–\(end)"
        }
        if let offset {
            return "L\(offset)+"
        }
        if let limit {
            return "L1–\(limit)"
        }
        return nil
    }

    /// Number of edit hunks when an `edit`/`hashline_edit` call batched multiple edits.
    public var editBlockCount: Int? {
        let lower = name.lowercased()
        guard ["edit", "hashline_edit", "multiedit", "patch", "apply_patch"].contains(lower) else {
            return nil
        }
        guard let count = args?.array("edits")?.count, count > 1 else { return nil }
        return count
    }

    public var isCommandTool: Bool {
        ["bash", "powershell", "shell", "terminal"].contains(name.lowercased())
    }

    public var isFileReadTool: Bool {
        ["read", "view"].contains(name.lowercased())
    }

    public var commandText: String? {
        guard let command = args?.string("command"), !command.isEmpty else { return nil }
        return command
    }

    /// Primary display target without trailing directory/scope annotations, paired
    /// with `secondaryPathHint` and `lineRangeBadge` for rich multi-column rows.
    public var primaryTarget: String {
        let lower = name.lowercased()
        if let command = commandText {
            return command.oneLinePreview(limit: 120)
        }
        if lower == "grep" || lower == "search" || lower == "ripgrep" {
            let pattern = args?.string("pattern") ?? args?.string("query") ?? ""
            if !pattern.isEmpty { return "\"\(pattern.oneLinePreview(limit: 64))\"" }
        }
        if lower == "find" || lower == "glob" {
            let pattern = args?.string("pattern") ?? args?.string("glob") ?? ""
            if !pattern.isEmpty { return pattern.oneLinePreview(limit: 64) }
        }
        if lower == "ls" {
            if let path = filePath, !path.isEmpty { return path.oneLinePreview(limit: 80) }
            return "."
        }
        if let file = fileDisplayName {
            return file
        }
        return targetSummary
    }

    /// Secondary path/scope hint displayed beside `primaryTarget` (parent directory
    /// for file reads/edits, or search scope directory for grep/find).
    public var secondaryPathHint: String? {
        let lower = name.lowercased()
        if lower == "grep" || lower == "search" || lower == "ripgrep" || lower == "find" || lower == "glob" {
            guard let raw = filePath, !raw.isEmpty, raw != "." else { return nil }
            var cleaned = raw
            while cleaned.hasPrefix("./") { cleaned.removeFirst(2) }
            guard !cleaned.isEmpty, cleaned != "." else { return nil }
            let parts = cleaned.split(separator: "/").map(String.init)
            if parts.count > 2 {
                return "…/" + parts.suffix(2).joined(separator: "/")
            }
            return cleaned
        }
        if lower == "ls" { return nil }
        return directoryHint
    }

    /// Compact non-localized metadata badge (line range for `read`, glob filter for `grep`).
    public var technicalMetaBadge: String? {
        if let range = lineRangeBadge { return range }
        let lower = name.lowercased()
        if lower == "grep" || lower == "search" || lower == "ripgrep" {
            if let glob = args?.string("glob") ?? args?.string("include"), !glob.isEmpty {
                return glob.oneLinePreview(limit: 28)
            }
        }
        return nil
    }

    /// Compact one-line summary of the nested call's target (filename, command,
    /// search pattern, URL, subagent, etc.).
    public var targetSummary: String {
        let lower = name.lowercased()
        if let command = commandText {
            return command.oneLinePreview(limit: 100)
        }
        if lower == "grep" || lower == "search" || lower == "ripgrep" {
            let pattern = args?.string("pattern") ?? args?.string("query") ?? ""
            let path = fileDisplayName
            if !pattern.isEmpty, let path, path != "." {
                return "\"\(pattern.oneLinePreview(limit: 50))\" in \(path)"
            }
            if !pattern.isEmpty { return "\"\(pattern.oneLinePreview(limit: 60))\"" }
        }
        if lower == "find" || lower == "glob" {
            let pattern = args?.string("pattern") ?? args?.string("glob") ?? ""
            let path = fileDisplayName
            if !pattern.isEmpty, let path, path != "." {
                return "\(pattern.oneLinePreview(limit: 50)) in \(path)"
            }
            if !pattern.isEmpty { return pattern.oneLinePreview(limit: 60) }
        }
        if lower == "ls" {
            if let path = filePath, !path.isEmpty { return path.oneLinePreview(limit: 80) }
            return "."
        }
        if let file = fileDisplayName {
            return file
        }
        if let url = args?.string("url"), !url.isEmpty {
            return url.oneLinePreview(limit: 90)
        }
        if let query = args?.string("query"), !query.isEmpty {
            return query.oneLinePreview(limit: 90)
        }
        if let agent = args?.string("agent") ?? args?.string("target"), !agent.isEmpty {
            if let task = args?.string("task") ?? args?.string("message"), !task.isEmpty {
                return "\(agent): \(task.oneLinePreview(limit: 70))"
            }
            return agent
        }
        if let args, case .object(let dict) = args {
            for key in ["prompt", "pattern", "task", "message", "id"] {
                if let val = dict[key]?.stringValue, !val.isEmpty {
                    return val.oneLinePreview(limit: 90)
                }
            }
            if let firstKey = dict.keys.sorted().first, let val = dict[firstKey] {
                let text = val.stringValue ?? val.compactDescription
                if !text.isEmpty { return "\(firstKey): \(text.oneLinePreview(limit: 80))" }
            }
        }
        if let rawArgs, !rawArgs.isEmpty {
            return rawArgs.oneLinePreview(limit: 80)
        }
        return ""
    }

    /// File change implied by this nested call, when it created, edited, or read a file.
    public var fileChange: FileChange? {
        FileChange.fromToolCall(
            toolName: name,
            path: filePath,
            arguments: args,
            diffText: diff,
            zeroCountsAsNil: true
        )
    }
}

public struct CodemodeNestedRun: Equatable, Sendable {
    public var calls: [CodemodeNestedCall]
    public var omitted: Int

    public init(calls: [CodemodeNestedCall], omitted: Int) {
        self.calls = calls
        self.omitted = omitted
    }

    public var isEmpty: Bool { calls.isEmpty && omitted == 0 }
    public var totalCount: Int { calls.count + omitted }
}

public enum CodemodeNestedParser {
    public static func isProgramTool(_ toolName: String?) -> Bool {
        switch (toolName ?? "").lowercased() {
        case "codemode", "fabric_exec", "eval", "run_js":
            return true
        default:
            return false
        }
    }

    /// Extracts nested calls from `details.calls` or `details.audits` (matching
    /// `pi-rs`'s `pi-plugin-tidy` nested call schema).
    public static func parse(details: JSONValue?) -> CodemodeNestedRun? {
        guard case .object(let object) = details else { return nil }
        if case .array(let audits) = object["audits"] {
            let calls = fromAudits(audits)
            let omitted = omittedCount(object)
            if !calls.isEmpty || omitted > 0 {
                return CodemodeNestedRun(calls: calls, omitted: omitted)
            }
        }
        if case .array(let callsList) = object["calls"] {
            let calls = fromCalls(callsList)
            let omitted = omittedCount(object)
            if !calls.isEmpty || omitted > 0 {
                return CodemodeNestedRun(calls: calls, omitted: omitted)
            }
        }
        return nil
    }

    private static func omittedCount(_ object: [String: JSONValue]) -> Int {
        if let n = object["omitted"]?.intValue, n > 0 { return n }
        if let n = object["omittedCount"]?.intValue, n > 0 { return n }
        return 0
    }

    private static func fromCalls(_ list: [JSONValue]) -> [CodemodeNestedCall] {
        var result: [CodemodeNestedCall] = []
        result.reserveCapacity(list.count)
        for (index, entry) in list.enumerated() {
            guard case .object(let obj) = entry,
                  let name = obj["name"]?.stringValue,
                  !name.isEmpty else { continue }
            let id = obj["id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? "nested-\(index)-\(name)"
            let (args, rawArgs) = parseArgs(obj["args"])
            let durationMs = obj["durationMs"]?.doubleValue.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            let cost = obj["cost"]?.doubleValue.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            let error = obj["error"]?.stringValue.flatMap { $0.isEmpty ? nil : stripBashTrailer(name: name, error: $0) }
            let output = obj["output"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            let diff = obj["diff"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            result.append(CodemodeNestedCall(
                id: id,
                name: name,
                status: parseStatus(obj["status"]?.stringValue),
                args: args,
                rawArgs: rawArgs,
                durationMs: durationMs,
                cost: cost,
                error: error,
                output: output,
                diff: diff
            ))
        }
        return result
    }

    private static func fromAudits(_ list: [JSONValue]) -> [CodemodeNestedCall] {
        var result: [CodemodeNestedCall] = []
        result.reserveCapacity(list.count)
        for (index, entry) in list.enumerated() {
            guard case .object(let audit) = entry else { continue }
            // Skip routine `native.load` audits that succeeded cleanly.
            if audit["ref"]?.stringValue == "native.load",
               (audit["error"]?.stringValue?.isEmpty ?? true),
               audit["result"]?.bool("isError") != true,
               audit["success"]?.boolValue == true {
                continue
            }
            guard let name = audit["tool"]?.stringValue, !name.isEmpty else { continue }
            let id = audit["id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? "audit-\(index)-\(name)"
            let durationMs: Double?
            if let s = audit["startedAt"]?.doubleValue,
               let e = audit["endedAt"]?.doubleValue,
               s.isFinite, e.isFinite, e >= s {
                durationMs = e - s
            } else {
                durationMs = nil
            }
            let status: CodemodeNestedStatus
            if let success = audit["success"]?.boolValue {
                status = success ? .ok : .error
            } else {
                status = .running
            }
            let (args, rawArgs) = parseArgs(audit["args"])
            let error = audit["error"]?.stringValue.flatMap { $0.isEmpty ? nil : stripBashTrailer(name: name, error: $0) }
            let resObj = audit["result"]
            let diff = resObj?.object("details")?.string("diff")
                ?? audit["preview"]?.object("details")?.string("diff")
            let output = resObj?.string("output")
                ?? resObj?.string("text")
            result.append(CodemodeNestedCall(
                id: id,
                name: name,
                status: status,
                args: args,
                rawArgs: rawArgs,
                durationMs: durationMs,
                error: error,
                output: output,
                diff: diff
            ))
        }
        return result
    }

    private static func parseStatus(_ raw: String?) -> CodemodeNestedStatus {
        switch raw?.lowercased() {
        case "error", "failed": return .error
        case "cancelled", "canceled": return .cancelled
        case "running", "pending": return .running
        default: return .ok
        }
    }

    private static func parseArgs(_ value: JSONValue?) -> (JSONValue?, String?) {
        switch value {
        case .some(.object):
            return (value, nil)
        case .some(.string(let raw)) where !raw.isEmpty:
            if let recovered = recoverClippedJSONArgs(raw) {
                return (recovered, nil)
            }
            return (nil, raw)
        default:
            return (nil, nil)
        }
    }

    /// Recovers key fields from clipped JSON argument strings that `pi-rs`
    /// emits inside `codemode` `details.calls` (e.g. `{"path":"src/App.css","offset":...`).
    public static func recoverClippedJSONArgs(_ raw: String) -> JSONValue? {
        if let data = raw.data(using: .utf8),
           let decoded = try? JSONCoding.decode(data),
           case .object = decoded {
            return decoded
        }

        let candidateKeys = [
            "command", "file_path", "filePath", "path", "pattern",
            "url", "query", "agent", "target", "task", "glob", "include", "message",
            "content", "oldText", "newText", "old_string", "new_string"
        ]
        var recovered: [String: JSONValue] = [:]
        for key in candidateKeys {
            if let value = extractClippedStringField(key: key, from: raw) {
                recovered[key] = .string(value)
            }
        }
        let numericKeys = [
            "offset", "limit", "line", "start_line", "end_line", "max_results", "depth"
        ]
        for key in numericKeys {
            if let value = extractClippedNumberField(key: key, from: raw) {
                recovered[key] = .number(value)
            }
        }
        return recovered.isEmpty ? nil : .object(recovered)
    }

    private static func extractClippedNumberField(key: String, from raw: String) -> Double? {
        let needle = "\"\(key)\""
        guard let keyRange = raw.range(of: needle) else { return nil }
        var cursor = keyRange.upperBound
        while cursor < raw.endIndex, raw[cursor].isWhitespace {
            cursor = raw.index(after: cursor)
        }
        guard cursor < raw.endIndex, raw[cursor] == ":" else { return nil }
        cursor = raw.index(after: cursor)
        while cursor < raw.endIndex, raw[cursor].isWhitespace {
            cursor = raw.index(after: cursor)
        }
        guard cursor < raw.endIndex else { return nil }

        var end = cursor
        if raw[end] == "-" {
            end = raw.index(after: end)
        }
        let digitsStart = end
        while end < raw.endIndex, raw[end].isNumber {
            end = raw.index(after: end)
        }
        if end < raw.endIndex, raw[end] == "." {
            // Avoid consuming a trailing truncation ellipsis `...`.
            let next = raw.index(after: end)
            if next < raw.endIndex, raw[next].isNumber {
                end = next
                while end < raw.endIndex, raw[end].isNumber {
                    end = raw.index(after: end)
                }
            }
        }
        guard end > digitsStart else { return nil }
        // If immediately followed by "..." or "…" the numeric literal itself may be truncated.
        if raw[end...].hasPrefix("...") || raw[end...].hasPrefix("…") {
            return nil
        }
        return Double(raw[cursor..<end])
    }

    private static func extractClippedStringField(key: String, from raw: String) -> String? {
        let needle = "\"\(key)\""
        guard let keyRange = raw.range(of: needle) else { return nil }
        var cursor = keyRange.upperBound
        while cursor < raw.endIndex, raw[cursor].isWhitespace {
            cursor = raw.index(after: cursor)
        }
        guard cursor < raw.endIndex, raw[cursor] == ":" else { return nil }
        cursor = raw.index(after: cursor)
        while cursor < raw.endIndex, raw[cursor].isWhitespace {
            cursor = raw.index(after: cursor)
        }
        guard cursor < raw.endIndex, raw[cursor] == "\"" else { return nil }
        cursor = raw.index(after: cursor)

        var end = cursor
        while end < raw.endIndex {
            let ch = raw[end]
            if ch == "\\" {
                let next = raw.index(after: end)
                if next < raw.endIndex {
                    end = raw.index(after: next)
                } else {
                    break
                }
                continue
            }
            if ch == "\"" { break }
            end = raw.index(after: end)
        }

        var fragment = String(raw[cursor..<end])
        while fragment.hasSuffix("...") {
            fragment.removeLast(3)
        }
        while fragment.hasSuffix("\\") {
            fragment.removeLast()
        }
        guard !fragment.isEmpty else { return nil }
        let quoted = "\"\(fragment)\""
        if let data = quoted.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(String.self, from: data) {
            return decoded
        }
        return fragment
    }

    private static func stripBashTrailer(name: String, error: String) -> String {
        guard name.lowercased() == "bash" else { return error }
        let trimmed = error.trimmingCharacters(in: .whitespacesAndNewlines)
        for marker in ["Command exited with code ", "Command terminated"] {
            if let range = trimmed.range(of: marker, options: .backwards) {
                let prefix = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !prefix.isEmpty { return prefix }
            }
        }
        return error
    }

    /// Counts `+` additions and `-` deletions in a unified diff string,
    /// ignoring `+++` / `---` file header lines.
    public static func diffLineCounts(_ diff: String) -> (additions: Int, deletions: Int)? {
        var additions = 0
        var deletions = 0
        for line in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("+++") || line.hasPrefix("---") { continue }
            if line.hasPrefix("+") {
                additions += 1
            } else if line.hasPrefix("-") {
                deletions += 1
            }
        }
        guard additions > 0 || deletions > 0 else { return nil }
        return (additions, deletions)
    }

    /// Formats an MCP tool name (`mcp__playwright__browser_navigate`) as
    /// `"playwright · browser_navigate"`.
    public static func formattedMCPToolName(_ raw: String) -> String {
        if raw.hasPrefix("mcp__") {
            let rest = String(raw.dropFirst(5))
            if let split = rest.range(of: "__") {
                let server = String(rest[..<split.lowerBound])
                let tool = String(rest[split.upperBound...])
                return "\(server) · \(tool)"
            }
            return rest
        }
        if raw.hasPrefix("mcp:") {
            let rest = String(raw.dropFirst(4))
            return rest.replacingOccurrences(of: ":", with: " · ")
        }
        return raw
    }
}

/// Lightweight static hint extractor for `codemode` JS code before `details.calls`
/// arrives (or when a script made zero nested tool calls).
public enum CodemodeScriptSummary {
    private static let filePathRegex = try? NSRegularExpression(
        pattern: #"["']([^"'\n]{2,140}\.[A-Za-z0-9]{1,8})["']"#
    )
    private static let toolCallRegex = try? NSRegularExpression(
        pattern: #"\b(?:tools|pi|native|api)\.([a-zA-Z_][a-zA-Z0-9_]*)\s*\("#
    )

    /// Produces a clean, human-readable one-line summary for a `codemode` call
    /// when `details.calls` is not yet populated.
    public static func infer(from code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let nsRange = NSRange(trimmed.startIndex..., in: trimmed)
        var detectedPaths: [String] = []
        var seenPaths = Set<String>()
        if let regex = filePathRegex {
            for match in regex.matches(in: trimmed, range: nsRange) {
                guard let range = Range(match.range(at: 1), in: trimmed) else { continue }
                let rawPath = String(trimmed[range])
                if rawPath.hasPrefix("http://") || rawPath.hasPrefix("https://") { continue }
                let base = (rawPath as NSString).lastPathComponent
                if !base.isEmpty, seenPaths.insert(base).inserted {
                    detectedPaths.append(base)
                    if detectedPaths.count == 3 { break }
                }
            }
        }

        var detectedTools: [String] = []
        var seenTools = Set<String>()
        if let regex = toolCallRegex {
            for match in regex.matches(in: trimmed, range: nsRange) {
                guard let range = Range(match.range(at: 1), in: trimmed) else { continue }
                let tool = String(trimmed[range])
                if seenTools.insert(tool).inserted {
                    detectedTools.append(tool)
                    if detectedTools.count == 3 { break }
                }
            }
        }

        if !detectedPaths.isEmpty {
            let joined = detectedPaths.joined(separator: ", ")
            if !detectedTools.isEmpty {
                return "\(detectedTools.joined(separator: ", ")) · \(joined)"
            }
            return joined
        }
        if !detectedTools.isEmpty {
            return detectedTools.joined(separator: ", ")
        }
        let lineCount = TranscriptItem.lineCount(trimmed)
        if lineCount > 1 {
            return PieCoreFormat.lineCount(lineCount)
        }
        return trimmed.oneLinePreview(limit: 80)
    }

    /// Recovers the full content written to `targetPath` inside a `codemode` JS
    /// script when `details.calls[i].args` was clipped. Supports inline template
    /// literals (`` `...` ``), inline quoted strings, and local `const`/`let`/`var`
    /// bindings (e.g. `const check = \`...\`; tools.write({path: "...", content: check})`).
    public static func extractWrittenContent(forPath targetPath: String, from code: String) -> String? {
        let normalizedTarget = normalizeRelative(targetPath)
        guard !normalizedTarget.isEmpty, !code.isEmpty else { return nil }

        let pathCandidates = [
            "\"\(targetPath)\"",
            "'\(targetPath)'",
            "\"\(normalizedTarget)\"",
            "'\(normalizedTarget)'"
        ]

        var pathLocation: Range<String.Index>?
        for needle in pathCandidates {
            if let range = code.range(of: needle) {
                pathLocation = range
                break
            }
        }
        guard let pathRange = pathLocation else { return nil }

        // Scan forward near the path literal for `content:` or `"content":`.
        let searchLimit = code.index(pathRange.upperBound, offsetBy: 400, limitedBy: code.endIndex) ?? code.endIndex
        let window = code[pathRange.upperBound..<searchLimit]
        guard let contentKeyRange = findContentKey(in: window) else { return nil }

        var cursor = contentKeyRange.upperBound
        while cursor < code.endIndex, code[cursor].isWhitespace {
            cursor = code.index(after: cursor)
        }
        guard cursor < code.endIndex else { return nil }

        // Case 1: inline string or template literal
        if let literal = readJSStringOrTemplateLiteral(in: code, from: cursor) {
            return literal
        }

        // Case 2: local identifier binding (`const foo = \`...\``)
        guard let ident = readJSIdentifier(in: code, from: cursor) else { return nil }
        return resolveVariableLiteral(named: ident, in: code, before: pathRange.lowerBound)
    }

    private static func normalizeRelative(_ path: String) -> String {
        var result = path
        while result.hasPrefix("./") { result.removeFirst(2) }
        return result
    }

    private static func findContentKey(in slice: Substring) -> Range<String.Index>? {
        for key in ["content", "\"content\"", "'content'"] {
            var searchStart = slice.startIndex
            while let range = slice.range(of: key, range: searchStart..<slice.endIndex) {
                if key == "content", range.lowerBound > slice.startIndex {
                    let prev = slice[slice.index(before: range.lowerBound)]
                    if prev.isLetter || prev.isNumber || prev == "_" {
                        searchStart = range.upperBound
                        continue
                    }
                }
                var after = range.upperBound
                while after < slice.endIndex, slice[after].isWhitespace {
                    after = slice.index(after: after)
                }
                if after < slice.endIndex, slice[after] == ":" {
                    return range.lowerBound..<slice.index(after: after)
                }
                searchStart = range.upperBound
            }
        }
        return nil
    }

    private static func readJSIdentifier(in code: String, from start: String.Index) -> String? {
        guard start < code.endIndex else { return nil }
        let first = code[start]
        guard first.isLetter || first == "_" || first == "$" else { return nil }
        var end = code.index(after: start)
        while end < code.endIndex {
            let ch = code[end]
            if ch.isLetter || ch.isNumber || ch == "_" || ch == "$" {
                end = code.index(after: end)
            } else {
                break
            }
        }
        return String(code[start..<end])
    }

    private static func resolveVariableLiteral(
        named identifier: String,
        in code: String,
        before limit: String.Index
    ) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: identifier)
        let pattern = #"\b(?:const|let|var)\s+"# + escaped + #"\s*=\s*"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let prefix = String(code[..<limit])
        let matches = regex.matches(in: prefix, range: NSRange(prefix.startIndex..., in: prefix))
        for match in matches.reversed() {
            guard let range = Range(match.range, in: prefix) else { continue }
            let valueStart = code.index(code.startIndex, offsetBy: prefix.distance(from: prefix.startIndex, to: range.upperBound))
            if let literal = readJSStringOrTemplateLiteral(in: code, from: valueStart) {
                return literal
            }
        }
        return nil
    }

    private static func readJSStringOrTemplateLiteral(in code: String, from start: String.Index) -> String? {
        guard start < code.endIndex else { return nil }
        let quote = code[start]
        guard quote == "`" || quote == "\"" || quote == "'" else { return nil }

        var cursor = code.index(after: start)
        var out = ""
        while cursor < code.endIndex {
            let ch = code[cursor]
            if ch == "\\" {
                let next = code.index(after: cursor)
                guard next < code.endIndex else { break }
                let esc = code[next]
                switch esc {
                case "n": out.append("\n")
                case "r": out.append("\r")
                case "t": out.append("\t")
                case "\\": out.append("\\")
                case "\"": out.append("\"")
                case "'": out.append("'")
                case "`": out.append("`")
                case "$": out.append("$")
                default:
                    out.append("\\")
                    out.append(esc)
                }
                cursor = code.index(after: next)
                continue
            }
            if ch == quote {
                return out
            }
            out.append(ch)
            cursor = code.index(after: cursor)
        }
        return nil
    }
}

/// Structured result extracted from raw `codemode` tool output, separating the
/// host envelope (`Script completed / Wall time / Output:`), console logs,
/// script errors, and truncation spill paths.
public struct CodemodeParsedOutput: Equatable, Sendable {
    public var body: String?
    public var consoleOutput: String?
    public var scriptError: String?
    public var wallTimeSeconds: Double?
    public var isTruncated: Bool
    public var fullOutputPath: String?

    public init(
        body: String? = nil,
        consoleOutput: String? = nil,
        scriptError: String? = nil,
        wallTimeSeconds: Double? = nil,
        isTruncated: Bool,
        fullOutputPath: String? = nil
    ) {
        self.body = body
        self.consoleOutput = consoleOutput
        self.scriptError = scriptError
        self.wallTimeSeconds = wallTimeSeconds
        self.isTruncated = isTruncated
        self.fullOutputPath = fullOutputPath
    }

    public var hasVisibleContent: Bool {
        body != nil || consoleOutput != nil || scriptError != nil
    }

    public var totalLineCount: Int {
        var total = 0
        if let body { total += TranscriptItem.lineCount(body) }
        if let consoleOutput { total += TranscriptItem.lineCount(consoleOutput) }
        if let scriptError { total += TranscriptItem.lineCount(scriptError) }
        return total
    }

    public var previewLine: String? {
        let primary = scriptError ?? body ?? consoleOutput
        guard let primary else { return nil }
        for rawLine in primary.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed.oneLinePreview(limit: 96)
            }
        }
        return nil
    }
}

public enum CodemodeOutputParser {
    private static let wallTimeRegex = try? NSRegularExpression(
        pattern: #"^Wall time\s+([0-9]+(?:\.[0-9]+)?)\s+seconds?$"#
    )
    private static let fullOutputRegex = try? NSRegularExpression(
        pattern: #"\n*\[Full output:\s*([^\]]+?)(?:\s*\([^)]*\))?\]\s*$"#
    )

    public static func parse(rawOutput: String?, details: JSONValue? = nil) -> CodemodeParsedOutput? {
        let detailPath = details?.string("fullOutputPath") ?? details?.string("outputPath")
        guard let rawOutput else {
            guard let detailPath, !detailPath.isEmpty else { return nil }
            return CodemodeParsedOutput(
                body: nil,
                consoleOutput: nil,
                scriptError: nil,
                wallTimeSeconds: nil,
                isTruncated: false,
                fullOutputPath: detailPath
            )
        }

        var text = rawOutput.replacingOccurrences(of: "\r\n", with: "\n")
        var wallTimeSeconds: Double?
        var isTruncated = false
        var fullOutputPath = detailPath

        // 1. Strip standard pi-rs host envelope:
        //    "Script completed\nWall time 0.3 seconds\nOutput:\n..."
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.count >= 3,
           (lines[0] == "Script completed" || lines[0] == "Script failed"),
           lines[2] == "Output:" {
            if let regex = wallTimeRegex,
               let match = regex.firstMatch(in: lines[1], range: NSRange(lines[1].startIndex..., in: lines[1])),
               let range = Range(match.range(at: 1), in: lines[1]) {
                wallTimeSeconds = Double(lines[1][range])
            }
            text = lines.dropFirst(3).joined(separator: "\n")
        }

        // 2. Detect truncation header & spill path trailer.
        if text.hasPrefix("Warning: truncated output (") {
            isTruncated = true
        }
        if let regex = fullOutputRegex,
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let fullRange = Range(match.range, in: text) {
            if let pathRange = Range(match.range(at: 1), in: text) {
                let extracted = String(text[pathRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !extracted.isEmpty { fullOutputPath = extracted }
            }
            text.removeSubrange(fullRange)
        }

        // 3. Extract `<console_output>...</console_output>` blocks.
        var consoleParts: [String] = []
        while let openRange = text.range(of: "<console_output>"),
              let closeRange = text.range(of: "</console_output>", range: openRange.upperBound..<text.endIndex) {
            let inner = String(text[openRange.upperBound..<closeRange.lowerBound])
                .trimmingCharacters(in: .newlines)
            if !inner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                consoleParts.append(inner)
            }
            text.removeSubrange(openRange.lowerBound..<closeRange.upperBound)
        }
        let consoleOutput = consoleParts.isEmpty ? nil : consoleParts.joined(separator: "\n")

        // 4. Extract `Script error:\n...` block.
        var scriptError: String?
        if let errRange = text.range(of: "\nScript error:\n") {
            let errText = String(text[errRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !errText.isEmpty { scriptError = errText }
            text = String(text[..<errRange.lowerBound])
        } else if text.hasPrefix("Script error:\n") {
            let errText = String(text.dropFirst("Script error:\n".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !errText.isEmpty { scriptError = errText }
            text = ""
        }

        let trimmedBody = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = trimmedBody.isEmpty ? nil : text.trimmingCharacters(in: .newlines)

        guard body != nil || consoleOutput != nil || scriptError != nil || wallTimeSeconds != nil || isTruncated || (fullOutputPath?.isEmpty == false) else {
            return nil
        }

        return CodemodeParsedOutput(
            body: body,
            consoleOutput: consoleOutput,
            scriptError: scriptError,
            wallTimeSeconds: wallTimeSeconds,
            isTruncated: isTruncated,
            fullOutputPath: fullOutputPath
        )
    }
}
