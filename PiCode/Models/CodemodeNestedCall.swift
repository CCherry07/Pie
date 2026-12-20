//
//  CodemodeNestedCall.swift
//  PiCode
//
//  Foundation-only parser for nested tool calls recorded by program tools such
//  as `codemode` and `fabric_exec`, plus lightweight static summary inference
//  while a script is still streaming before `details.calls` arrives.
//

import Foundation

enum CodemodeNestedStatus: String, Equatable, Hashable, Sendable {
    case running
    case ok
    case error
    case cancelled

    var isFailure: Bool { self == .error || self == .cancelled }
}

struct CodemodeNestedCall: Identifiable, Equatable, Hashable {
    var id: String
    var name: String
    var status: CodemodeNestedStatus
    var args: JSONValue?
    var rawArgs: String?
    var durationMs: Double?
    var error: String?
    var output: String?
    var diff: String?

    /// Primary file path argument, when this nested call targeted a file.
    var filePath: String? {
        for key in ["file_path", "path", "filePath"] {
            if let path = args?.string(key), !path.isEmpty { return path }
        }
        return nil
    }

    var fileDisplayName: String? {
        guard let path = filePath else { return nil }
        return (path as NSString).lastPathComponent
    }

    var commandText: String? {
        guard let command = args?.string("command"), !command.isEmpty else { return nil }
        return command
    }

    /// Compact one-line summary of the nested call's target (filename, command,
    /// search pattern, URL, subagent, etc.).
    var targetSummary: String {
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
    var fileChange: FileChange? {
        FileChange.fromToolCall(
            toolName: name,
            path: filePath,
            arguments: args,
            diffText: diff,
            zeroCountsAsNil: true
        )
    }
}

struct CodemodeNestedRun: Equatable {
    var calls: [CodemodeNestedCall]
    var omitted: Int

    var isEmpty: Bool { calls.isEmpty && omitted == 0 }
    var totalCount: Int { calls.count + omitted }
}

enum CodemodeNestedParser {
    static func isProgramTool(_ toolName: String?) -> Bool {
        switch (toolName ?? "").lowercased() {
        case "codemode", "fabric_exec", "eval", "run_js":
            return true
        default:
            return false
        }
    }

    /// Extracts nested calls from `details.calls` or `details.audits` (matching
    /// `pi-rs`'s `pi-plugin-tidy` nested call schema).
    static func parse(details: JSONValue?) -> CodemodeNestedRun? {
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
    static func recoverClippedJSONArgs(_ raw: String) -> JSONValue? {
        if let data = raw.data(using: .utf8),
           let decoded = try? JSONCoding.decode(data),
           case .object = decoded {
            return decoded
        }

        let candidateKeys = [
            "command", "file_path", "filePath", "path", "pattern",
            "url", "query", "agent", "target", "task", "glob", "message",
            "content", "oldText", "newText", "old_string", "new_string"
        ]
        var recovered: [String: JSONValue] = [:]
        for key in candidateKeys {
            if let value = extractClippedStringField(key: key, from: raw) {
                recovered[key] = .string(value)
            }
        }
        return recovered.isEmpty ? nil : .object(recovered)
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
    static func diffLineCounts(_ diff: String) -> (additions: Int, deletions: Int)? {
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
    static func formattedMCPToolName(_ raw: String) -> String {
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
enum CodemodeScriptSummary {
    private static let filePathRegex = try? NSRegularExpression(
        pattern: #"["']([^"'\n]{2,140}\.[A-Za-z0-9]{1,8})["']"#
    )
    private static let toolCallRegex = try? NSRegularExpression(
        pattern: #"\b(?:tools|pi|native|api)\.([a-zA-Z_][a-zA-Z0-9_]*)\s*\("#
    )

    /// Produces a clean, human-readable one-line summary for a `codemode` call
    /// when `details.calls` is not yet populated.
    static func infer(from code: String) -> String {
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
            return Format.lineCount(lineCount)
        }
        return trimmed.oneLinePreview(limit: 80)
    }

    /// Recovers the full content written to `targetPath` inside a `codemode` JS
    /// script when `details.calls[i].args` was clipped. Supports inline template
    /// literals (`` `...` ``), inline quoted strings, and local `const`/`let`/`var`
    /// bindings (e.g. `const check = \`...\`; tools.write({path: "...", content: check})`).
    static func extractWrittenContent(forPath targetPath: String, from code: String) -> String? {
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
