//
//  PiSessionJSONLDecoder.swift
//  PiCode
//
//  Read-only decoder for `pi-rs` durable v4 JSONL session journals and legacy v3
//  JSONL session files. Keeps zero third-party dependencies and never modifies
//  session files on disk.
//
//  Wire shapes match `pi-rs`:
//   - Header: `{"kind":"header","version":4,"id":...,"createdAt":<epoch_ms>,"cwd":...,"parentSessionId":...}`
//   - Entry:  `{"kind":"entry","lane":"main","id":...,"seq":...,"parentId":...,"timestamp":<iso|ms>,"type":...}`
//   - Fact:   `{"kind":"fact","seq":...,"fact":"name","name"?:...}`
//   - Legacy: `{"type":"session","id":...,"timestamp":<iso>,"cwd":...,"parentSession":...}`
//

import Foundation

public enum PiSessionJSONLDecoder {
    private static let newline: UInt8 = 0x0A
    private static let formatProbeChunkBytes = 4 * 1024
    private static let maxFormatProbeBytes = 1024 * 1024
    private static let mainLane = "main"

    // MARK: - Format detection

    /// Synchronously inspects the first non-empty JSONL line of `fileURL` without
    /// reading the full file.
    public static func detectFormat(fileURL: URL) -> SessionFormatVersion {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return .unknown }
        defer { try? handle.close() }

        var buffer = Data()
        while buffer.count < maxFormatProbeBytes {
            guard let chunk = try? handle.read(upToCount: formatProbeChunkBytes), !chunk.isEmpty else {
                break
            }
            buffer.append(chunk)
            if let line = firstNonEmptyLine(in: buffer, isEOF: chunk.count < formatProbeChunkBytes) {
                return detectFormat(firstLine: line)
            }
        }
        guard let line = firstNonEmptyLine(in: buffer, isEOF: true) else { return .unknown }
        return detectFormat(firstLine: line)
    }

    public static func detectFormat(firstLine data: Data) -> SessionFormatVersion {
        guard let value = try? JSONCoding.decode(data) else { return .unknown }
        return formatVersion(for: value)
    }

    private static func formatVersion(for value: JSONValue) -> SessionFormatVersion {
        if value.string("kind") == "header", value.int("version") == 4 {
            return .v4
        }
        if value.string("type") == "session" {
            return .legacyV3
        }
        return .unknown
    }

    private static func firstNonEmptyLine(in data: Data, isEOF: Bool) -> Data? {
        var searchStart = data.startIndex
        while searchStart < data.endIndex {
            let lineEnd = data[searchStart...].firstIndex(of: newline)
            guard let end = lineEnd else {
                guard isEOF else { return nil }
                let slice = data[searchStart..<data.endIndex]
                return isBlank(slice) ? nil : Data(slice)
            }
            let slice = data[searchStart..<end]
            if !isBlank(slice) {
                return Data(slice)
            }
            searchStart = data.index(after: end)
        }
        return nil
    }

    private static func isBlank(_ slice: Data.SubSequence) -> Bool {
        slice.allSatisfy { byte in
            byte == 0x20 || byte == 0x09 || byte == 0x0D || byte == 0x0A
        }
    }

    // MARK: - Streaming metadata parsing

    /// Extracts sidebar metadata from the head and tail of a session file without
    /// loading the entire transcript.
    public static func parseMetadata(
        fileURL: URL,
        headBytes: Int = 512 * 1024,
        tailBytes: Int = 128 * 1024,
        knownModified: Date? = nil,
        knownSize: Int? = nil
    ) -> SessionRef? {
        let modified: Date
        let size: Int
        if let knownModified, let knownSize {
            modified = knownModified
            size = knownSize
        } else {
            let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
            modified = (attributes?[.modificationDate] as? Date) ?? Date.distantPast
            size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        }
        guard size > 0 else { return nil }

        // Open a SINGLE FileHandle per file (previously opened up to 3 separate handles).
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }

        let headLines: [Data.SubSequence]
        var tailLines: [Data.SubSequence] = []
        if size <= max(0, headBytes) + max(0, tailBytes) {
            // Reads are contiguous with no middle gap; read once so no line spanning
            // `headBytes` gets trimmed from both sides.
            let whole = (try? handle.read(upToCount: size)) ?? Data()
            guard !whole.isEmpty else { return nil }
            headLines = whole.split(separator: newline, omittingEmptySubsequences: true)
        } else {
            let headLength = min(size, max(0, headBytes))
            let head = (try? handle.read(upToCount: headLength)) ?? Data()
            var lines = head.split(separator: newline, omittingEmptySubsequences: true)
            if headLength > 0, head.last != newline, !lines.isEmpty {
                lines.removeLast()
            }
            headLines = lines

            if tailBytes > 0 {
                let tailStart = size - tailBytes
                let readStart = tailStart > 0 ? tailStart - 1 : 0
                let readLen = tailStart > 0 ? tailBytes + 1 : tailBytes
                if (try? handle.seek(toOffset: UInt64(readStart))) != nil,
                   let rawTail = try? handle.read(upToCount: readLen),
                   !rawTail.isEmpty {
                    let startsAtLineBoundary = tailStart == 0 || rawTail.first == newline
                    let tailSlice = tailStart > 0 ? rawTail.dropFirst() : rawTail[...]
                    tailLines = tailSlice.split(separator: newline, omittingEmptySubsequences: true)
                    if !startsAtLineBoundary, !tailLines.isEmpty {
                        tailLines.removeFirst()
                    }
                }
            }

            if headLines.isEmpty && tailLines.isEmpty { return nil }
        }

        var formatVersion: SessionFormatVersion = .unknown
        var sawHeader = false
        var sessionId: String?
        var cwd: String?
        var createdAt = modified
        var parentSession: String?
        var name: String?
        var firstUserMessage: String?
        var messageCount = 0
        var workspacePresetName: String?
        var workspaceRoots: [WorkspaceRootDescriptor] = []
        var workspaceConfineToRoots = false

        let factMarker = Data("\"fact\"".utf8)
        let sessionInfoMarker = Data("\"session_info\"".utf8)
        let messageTypeMarker = Data("\"message\"".utf8)

        func clampFirstUserMessage(_ text: String) -> String {
            text.count <= 512 ? text : String(text.prefix(512))
        }

        func ingest(_ line: Data.SubSequence, isTail: Bool) {
            // Fast-path byte filter on tail lines once header & first user message
            // are already known: skip parsing huge non-metadata / tool-result lines.
            if isTail && sawHeader && firstUserMessage != nil {
                let isFactOrInfo = line.range(of: factMarker) != nil || line.range(of: sessionInfoMarker) != nil
                if !isFactOrInfo {
                    if line.range(of: messageTypeMarker) != nil {
                        messageCount += 1
                    }
                    return
                }
            }
            guard let value = try? JSONScanner.parse(line) else { return }

            if !sawHeader {
                let detected = Self.formatVersion(for: value)
                if detected != .unknown {
                    formatVersion = detected
                    sawHeader = true
                }
            }

            if formatVersion == .v4 || value.string("kind") != nil {
                switch value.string("kind") {
                case "header":
                    guard sessionId == nil, value.int("version") == 4 else { return }
                    formatVersion = .v4
                    sawHeader = true
                    sessionId = value.string("id")
                    cwd = value.string("cwd")
                    parentSession = value.string("parentSessionId")
                    if let date = decodeTimestamp(value["createdAt"]) {
                        createdAt = date
                    }
                    if let metadata = value.object("metadata") {
                        let rawPreset = metadata.string("pi-rs.workspace-preset")?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if let rawPreset, !rawPreset.isEmpty {
                            workspacePresetName = rawPreset
                        }
                        let confine = metadata.bool("pi-rs.workspace-confine") ?? false
                        workspaceConfineToRoots = confine
                        if let snapshot = SessionWorkspaceSnapshot.decode(
                            workspaceJSON: metadata.object("pi-rs.workspace"),
                            presetName: workspacePresetName,
                            confineToRoots: confine
                        ) {
                            workspaceRoots = snapshot.roots
                            if cwd == nil {
                                cwd = snapshot.executionDir
                            }
                        }
                    }
                case "entry":
                    guard value.string("type") == "message" else { return }
                    messageCount += 1
                    let isMainLane = value.string("lane").map { $0 == mainLane } ?? true
                    if firstUserMessage == nil, isMainLane,
                       let messageJSON = value.object("message"),
                       messageJSON.string("role") == "user" {
                        let text = PiMessage(raw: messageJSON).textContent
                        if !text.isEmpty { firstUserMessage = clampFirstUserMessage(text) }
                    }
                case "fact":
                    if value.string("fact") == "name" {
                        name = value.string("name")
                    }
                default:
                    break
                }
                return
            }

            switch value.string("type") {
            case "session":
                if sessionId == nil {
                    formatVersion = .legacyV3
                    sawHeader = true
                    sessionId = value.string("id")
                    cwd = value.string("cwd")
                    parentSession = value.string("parentSession")
                    if let date = decodeTimestamp(value["timestamp"]) {
                        createdAt = date
                    }
                }
            case "message":
                messageCount += 1
                if firstUserMessage == nil, value.object("message")?.string("role") == "user" {
                    let message = PiMessage(raw: value.object("message") ?? .null)
                    let text = message.textContent
                    if !text.isEmpty { firstUserMessage = clampFirstUserMessage(text) }
                }
            case "session_info":
                if let candidate = value.string("name") { name = candidate }
            default:
                break
            }
        }

        for line in headLines { ingest(line, isTail: false) }
        for line in tailLines { ingest(line, isTail: true) }

        if cwd == nil {
            let directoryName = fileURL.deletingLastPathComponent().lastPathComponent
            cwd = PiSessionPathCodec.decodeDirectoryName(directoryName)
        }
        guard let cwd else { return nil }

        return SessionRef(
            id: sessionId ?? fileURL.deletingPathExtension().lastPathComponent,
            sessionId: sessionId,
            filePath: fileURL.path,
            name: name,
            cwd: cwd,
            createdAt: createdAt,
            updatedAt: modified,
            messageCount: messageCount,
            firstUserMessage: firstUserMessage,
            parentSession: parentSession,
            formatVersion: formatVersion,
            fileSize: Int64(size),
            workspacePresetName: workspacePresetName,
            workspaceRoots: workspaceRoots,
            workspaceConfineToRoots: workspaceConfineToRoots
        )
    }

    // MARK: - Full history projection

    /// Reads Pi's append-only session file off the main actor without modifying it.
    public static func readEntries(at path: String) async -> [JSONValue] {
        await readEntriesAndRuns(at: path).entries
    }

    /// Reads both persisted entries and durable v4 `kind: "record"` run summaries
    /// from Pi's append-only session file in a single pass off the main actor.
    public static func readEntriesAndRuns(at path: String) async -> (entries: [JSONValue], runs: [PiSessionRun]) {
        await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else {
                return (entries: [JSONValue](), runs: [PiSessionRun]())
            }
            let decoded = decodeEntriesAndRuns(from: data)
            return (entries: decoded.entries, runs: decoded.runs)
        }.value
    }

    public struct IncrementalReadResult: Sendable {
        public var format: SessionFormatVersion
        public var entries: [JSONValue]
        public var runs: [PiSessionRun] = []
        public var nextOffset: UInt64
        public var didReset: Bool

        public init(
            format: SessionFormatVersion,
            entries: [JSONValue],
            runs: [PiSessionRun] = [],
            nextOffset: UInt64,
            didReset: Bool
        ) {
            self.format = format
            self.entries = entries
            self.runs = runs
            self.nextOffset = nextOffset
            self.didReset = didReset
        }
    }

    /// Reads only newly appended complete JSONL lines past `fromOffset` (falling back
    /// to a full read if the file was truncated/replaced or `fromOffset == 0`).
    public static func readEntriesIncremental(
        at path: String,
        fromOffset: UInt64,
        existingFormat: SessionFormatVersion
    ) async -> IncrementalReadResult {
        await Task.detached(priority: .userInitiated) {
            let url = URL(fileURLWithPath: path)
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let fileSize = (attrs[.size] as? NSNumber)?.uint64Value else {
                return IncrementalReadResult(format: existingFormat, entries: [], nextOffset: fromOffset, didReset: false)
            }
            if fromOffset == 0 || fileSize < fromOffset {
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                    return IncrementalReadResult(format: .unknown, entries: [], nextOffset: 0, didReset: true)
                }
                let usableLength = completePrefixLength(in: data)
                let slice = usableLength == data.count ? data : data.subdata(in: 0..<usableLength)
                let decoded = decodeEntriesAndRuns(from: slice)
                return IncrementalReadResult(
                    format: decoded.format,
                    entries: decoded.entries,
                    runs: decoded.runs,
                    nextOffset: UInt64(usableLength),
                    didReset: true
                )
            }
            guard fileSize > fromOffset else {
                return IncrementalReadResult(format: existingFormat, entries: [], nextOffset: fromOffset, didReset: false)
            }
            guard let handle = try? FileHandle(forReadingFrom: url) else {
                return IncrementalReadResult(format: existingFormat, entries: [], nextOffset: fromOffset, didReset: false)
            }
            defer { try? handle.close() }
            do {
                try handle.seek(toOffset: fromOffset)
                guard let tailData = try handle.readToEnd(), !tailData.isEmpty else {
                    return IncrementalReadResult(format: existingFormat, entries: [], nextOffset: fromOffset, didReset: false)
                }
                let completeLen = completePrefixLength(in: tailData)
                guard completeLen > 0 else {
                    // Wait for the currently-streaming partial JSONL line to finish.
                    return IncrementalReadResult(format: existingFormat, entries: [], nextOffset: fromOffset, didReset: false)
                }
                let completeSlice = completeLen == tailData.count ? tailData : tailData.subdata(in: 0..<completeLen)
                let decoded = decodeEntriesAndRuns(from: completeSlice, knownFormat: existingFormat)
                return IncrementalReadResult(
                    format: decoded.format,
                    entries: decoded.entries,
                    runs: decoded.runs,
                    nextOffset: fromOffset + UInt64(completeLen),
                    didReset: false
                )
            } catch {
                return IncrementalReadResult(format: existingFormat, entries: [], nextOffset: fromOffset, didReset: false)
            }
        }.value
    }

    /// Returns the byte length of the complete JSONL prefix of `data`.
    /// Files ending in `\n` take the O(1) fast path; if a trailing line omits `\n`,
    /// it is included if it already parses as valid JSON, or held back if truncated mid-write.
    private static func completePrefixLength(in data: Data) -> Int {
        guard !data.isEmpty else { return 0 }
        if data.last == newline { return data.count }
        let lastNL = data.lastIndex(of: newline)
        let tailStart = lastNL.map { data.index(after: $0) } ?? data.startIndex
        let tailSlice = data[tailStart..<data.endIndex]
        let hasNonWhitespace = tailSlice.contains { byte in
            byte != 0x20 && byte != 0x09 && byte != 0x0D && byte != 0x0A
        }
        if !hasNonWhitespace { return data.count }
        if (try? JSONScanner.parse(Data(tailSlice))) != nil {
            return data.count
        }
        return lastNL.map { data.distance(from: data.startIndex, to: $0) + 1 } ?? 0
    }

    /// Decodes a session JSONL buffer into entries compatible with `PiSessionEntry.init(json:)`.
    public static func decodeEntries(
        from data: Data,
        knownFormat: SessionFormatVersion? = nil
    ) -> (format: SessionFormatVersion, entries: [JSONValue]) {
        let decoded = decodeEntriesAndRuns(from: data, knownFormat: knownFormat)
        return (format: decoded.format, entries: decoded.entries)
    }

    /// Decodes a session JSONL buffer into both `PiSessionEntry`-compatible JSON values
    /// and durable `PiSessionRun` summaries reconstructed from v4 `kind: "record"` lines
    /// (`operation_started`, `step_attempt`, `tool_started`, `operation_finished`, etc.).
    public static func decodeEntriesAndRuns(
        from data: Data,
        knownFormat: SessionFormatVersion? = nil
    ) -> (format: SessionFormatVersion, entries: [JSONValue], runs: [PiSessionRun]) {
        let lines = data.split(separator: newline, omittingEmptySubsequences: true)
        var format: SessionFormatVersion = knownFormat ?? .unknown
        var sawFirstRecord = (knownFormat != nil && knownFormat != .unknown)
        var entries: [JSONValue] = []
        entries.reserveCapacity(lines.count)

        var runs: [PiSessionRun] = []
        var runIndexByID: [String: Int] = [:]
        var seenEntriesByRun: [Set<String>] = []

        func ensureRunIndex(_ runId: String, lane: String) -> Int {
            if let existing = runIndexByID[runId] {
                return existing
            }
            let idx = runs.count
            runIndexByID[runId] = idx
            runs.append(PiSessionRun(runId: runId, lane: lane))
            seenEntriesByRun.append(Set<String>())
            return idx
        }

        func appendEntryID(_ entryId: String?, toRunIndex idx: Int) {
            guard let entryId, !entryId.isEmpty else { return }
            if seenEntriesByRun[idx].insert(entryId).inserted {
                runs[idx].entryIds.append(entryId)
            }
        }

        for line in lines {
            guard let value = try? JSONScanner.parse(line) else { continue }
            if !sawFirstRecord {
                sawFirstRecord = true
                format = formatVersion(for: value)
                if format == .v4 || format == .legacyV3 {
                    continue
                }
            }

            switch format {
            case .v4:
                let kind = value.string("kind")
                if let lane = value.string("lane"), lane != mainLane { continue }
                if kind == "entry" {
                    entries.append(projectV4Entry(value))
                } else if kind == "record" {
                    let lane = value.string("lane") ?? mainLane
                    let recordType = value.string("type")
                    let timestamp = decodeTimestamp(value["timestamp"])
                    switch recordType {
                    case "operation_started":
                        guard let runId = value.string("id"), !runId.isEmpty else { continue }
                        let idx = ensureRunIndex(runId, lane: lane)
                        let intent = value.object("intent")
                        if let intentKind = intent?.string("type") {
                            runs[idx].kind = intentKind
                        }
                        if let sourceLeafId = value.string("sourceLeafId") {
                            runs[idx].sourceLeafId = sourceLeafId
                        }
                        if runs[idx].startedAt == nil {
                            runs[idx].startedAt = timestamp
                        }
                        if let initialMessages = intent?.array("initialMessages") {
                            for msg in initialMessages {
                                appendEntryID(msg.string("id"), toRunIndex: idx)
                            }
                        }
                        appendEntryID(intent?.string("resultEntryId"), toRunIndex: idx)
                        appendEntryID(intent?.string("summaryEntryId"), toRunIndex: idx)

                    case "step_attempt":
                        guard let runId = value.string("runId"), !runId.isEmpty else { continue }
                        let idx = ensureRunIndex(runId, lane: lane)
                        appendEntryID(value.string("resultEntryId"), toRunIndex: idx)

                    case "tool_started":
                        guard let runId = value.string("runId"), !runId.isEmpty else { continue }
                        let idx = ensureRunIndex(runId, lane: lane)
                        appendEntryID(value.string("assistantEntryId"), toRunIndex: idx)
                        appendEntryID(value.string("resultEntryId"), toRunIndex: idx)
                        if let callId = value.string("toolCallId"), !callId.isEmpty,
                           let timestamp,
                           runs[idx].toolStartTimes[callId] == nil {
                            runs[idx].toolStartTimes[callId] = timestamp
                        }

                    case "queue_enqueued", "write_deferred":
                        guard let runId = value.string("runId"), !runId.isEmpty else { continue }
                        let idx = ensureRunIndex(runId, lane: lane)
                        appendEntryID(value.object("target")?.string("id"), toRunIndex: idx)

                    case "operation_finished":
                        guard let runId = value.string("runId"), !runId.isEmpty else { continue }
                        let idx = ensureRunIndex(runId, lane: lane)
                        runs[idx].finishedAt = timestamp
                        runs[idx].outcome = PiRunOutcome(raw: value.string("outcome"))

                    case "usage":
                        if let attr = value.object("attribution"),
                           let runId = attr.string("runId"), !runId.isEmpty {
                            let idx = ensureRunIndex(runId, lane: lane)
                            appendEntryID(attr.string("entryId"), toRunIndex: idx)
                        }

                    default:
                        break
                    }
                }
            case .legacyV3:
                if value.string("type") == "session" { continue }
                entries.append(value)
            case .unknown:
                let kind = value.string("kind")
                if kind == "header" || kind == "record" || kind == "lane" || kind == "fact" {
                    continue
                }
                if value.string("type") == "session" { continue }
                entries.append(value)
            }
        }

        return (format: format, entries: entries, runs: runs)
    }

    private static func projectV4Entry(_ value: JSONValue) -> JSONValue {
        guard var object = value.objectValue else { return value }
        object.removeValue(forKey: "kind")
        object.removeValue(forKey: "lane")

        // Both `PiSessionEntry.init(json:)` and `PiMessage.init(raw:)` consume numeric
        // millisecond timestamps natively, avoiding thousands of ISO-8601 format+parse round-trips.
        let originalTimestamp = object["timestamp"]
        if object["type"]?.stringValue == "message",
           var message = object["message"]?.objectValue {
            if message["timestamp"] == nil || message["timestamp"]?.isNull == true,
               let originalTimestamp {
                message["timestamp"] = originalTimestamp
            }
            object["message"] = .object(message)
        }

        return .object(object)
    }

    private static func decodeTimestamp(_ value: JSONValue?) -> Date? {
        guard let value else { return nil }
        if case .number(let millis) = value {
            return Date(timeIntervalSince1970: millis / 1000.0)
        }
        if case .string(let iso) = value {
            return PiCodeISO8601.date(from: iso)
        }
        return nil
    }

    private static func read(url: URL, from offset: Int, length: Int) -> Data {
        guard length > 0, let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: UInt64(offset))
            return try handle.read(upToCount: length) ?? Data()
        } catch {
            return Data()
        }
    }
}
