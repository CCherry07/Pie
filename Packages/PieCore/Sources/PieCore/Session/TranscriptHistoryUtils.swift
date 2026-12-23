import Foundation

public enum TranscriptHistory {
    /// Session entries retain the full branch even when get_messages contains
    /// only the compacted model context. Merge the not-yet-persisted tail into it.
    public static func messages(entries: [PiSessionEntry], leafId: String?, context: [PiMessage]) -> [PiMessage] {
        let branch = TranscriptBuilder.activeBranchEntries(entries: entries, leafId: leafId)
        return messages(activeBranch: branch, context: context)
    }

    public static func messages(activeBranch branch: [PiSessionEntry], context: [PiMessage]) -> [PiMessage] {
        messagesWithEntryIDs(activeBranch: branch, context: context).messages
    }

    public static func messagesWithEntryIDs(
        activeBranch branch: [PiSessionEntry],
        context: [PiMessage]
    ) -> (messages: [PiMessage], entryIds: [String?]) {
        guard !branch.isEmpty else {
            return (context, Array(repeating: nil, count: context.count))
        }
        // A disconnected branch tail (whose oldest walked entry still references
        // a missing parent) cannot anchor the start of the conversation: placing
        // it ahead of `context` would reorder the newest turns before older history
        // and clip them off the top of the visible transcript window. Fall back to
        // `context` until the full entry chain is repaired.
        if branch.first?.parentId != nil, !context.isEmpty {
            return (context, Array(repeating: nil, count: context.count))
        }
        var history: [PiMessage] = []
        var entryIds: [String?] = []
        history.reserveCapacity(branch.count)
        entryIds.reserveCapacity(branch.count)
        for entry in branch {
            let projected: PiMessage?
            if let message = entry.message {
                projected = message
            } else {
                switch entry.type {
                case "compaction", "branch_summary":
                    projected = PiMessage(raw: .object([
                        "role": .string(entry.type == "compaction" ? "compactionSummary" : "branchSummary"),
                        "summary": .string(entry.summary ?? ""),
                        "fromId": .string(entry.id),
                        "timestamp": entry.raw["timestamp"] ?? .null
                    ]))
                case "custom_message":
                    projected = PiMessage(raw: .object([
                        "role": .string("custom"),
                        "content": entry.raw["content"] ?? .null,
                        "customType": entry.raw["customType"] ?? .null,
                        "display": entry.raw["display"] ?? .bool(true),
                        "details": entry.raw["details"] ?? .null,
                        "timestamp": entry.raw["timestamp"] ?? .null
                    ]))
                default:
                    projected = nil
                }
            }
            if let projected {
                history.append(projected)
                entryIds.append(entry.id.isEmpty ? nil : entry.id)
            }
        }
        // Reverse the buckets so popLast consumes repeated messages in their
        // original order without scanning the history or shifting arrays.
        var byIdentity: [TranscriptMessageIdentity: [Int]] = [:]
        var withoutTimestamp: [JSONValue: [Int]] = [:]
        for index in history.indices.reversed() {
            let message = history[index]
            if message.timestamp != nil {
                let key = TranscriptMessageIdentity(role: message.role, timestamp: message.timestamp, text: message.textContent)
                byIdentity[key, default: []].append(index)
            } else {
                withoutTimestamp[message.raw, default: []].append(index)
            }
        }
        let hasCompaction = branch.contains { $0.type == "compaction" }
        let hasBranchSummary = branch.contains { $0.type == "branch_summary" }
        for message in context {
            // Model context moves the compaction summary before kept messages;
            // the transcript shows the marker at its actual point in history.
            if message.role == "compactionSummary", hasCompaction { continue }
            if message.role == "branchSummary", hasBranchSummary { continue }
            let index: Int?
            if message.timestamp != nil {
                let key = TranscriptMessageIdentity(role: message.role, timestamp: message.timestamp, text: message.textContent)
                index = byIdentity[key]?.popLast()
            } else {
                index = withoutTimestamp[message.raw]?.popLast()
            }
            if let index {
                var merged = message
                if merged.runId == nil { merged.runId = history[index].runId }
                history[index] = merged
            } else {
                history.append(message)
                entryIds.append(nil)
            }
        }
        return (history, entryIds)
    }
}
