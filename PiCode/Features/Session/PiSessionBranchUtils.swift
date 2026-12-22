import Foundation

/// Sibling branch navigation metadata (`< 1 / 2 >`) for a user prompt entry
/// when multiple conversation branches diverge from the same parent turn inside
/// a single `.jsonl` session file.
struct UserBranchNavigation: Equatable, Codable, Sendable {
    var currentIndex: Int
    var totalCount: Int
    var previousLeafId: String?
    var nextLeafId: String?
}

extension PiSessionController {
    private nonisolated static let passthroughConfigEntryTypes: Set<String> = [
        "model_change",
        "thinking_level_change",
        "active_tools_change"
    ]

    nonisolated static func visibleUserEntryIDs(messages: [PiMessage], entries: [PiSessionEntry], leafId: String?, forkPoints: [PiForkPoint]) -> [String] {
        let activeBranch = TranscriptBuilder.activeBranchEntries(entries: entries, leafId: leafId)
        return visibleUserEntryIDs(messages: messages, activeBranch: activeBranch, forkPoints: forkPoints)
    }

    nonisolated static func visibleUserEntryIDs(messages: [PiMessage], activeBranch: [PiSessionEntry], forkPoints: [PiForkPoint]) -> [String] {
        let branchUsers = activeBranch
            .filter { $0.message?.isUser == true }
        var entryIDs: [TranscriptMessageIdentity: [String]] = [:]
        for entry in branchUsers {
            guard let message = entry.message else { continue }
            let key = TranscriptMessageIdentity(role: message.role, timestamp: message.timestamp, text: message.textContent)
            entryIDs[key, default: []].append(entry.id)
        }
        let pointsByText = Dictionary(grouping: forkPoints, by: \.text)
        return messages.filter(\.isUser).map { message in
            let key = TranscriptMessageIdentity(role: message.role, timestamp: message.timestamp, text: message.textContent)
            if let matches = entryIDs[key], matches.count == 1 { return matches[0] }
            // The quick RPC includes abandoned branches. Only an unambiguous
            // text match is safe until the active branch entries have loaded.
            let points = pointsByText[message.textContent] ?? []
            return points.count == 1 ? points[0].entryId : ""
        }
    }

    /// Resolves the parent entry ID immediately preceding `entryId` to check out
    /// via `navigate_tree` before resending or editing that user turn in-place.
    /// Walks across pure config-change entries (`model_change`, `thinking_level_change`,
    /// `active_tools_change`) while keeping at least the root preamble entry so
    /// even the first user turn in a session has a valid in-session anchor.
    nonisolated static func branchAnchorParentId(
        forEntryId entryId: String,
        entries: [PiSessionEntry]
    ) -> String? {
        var byId: [String: PiSessionEntry] = [:]
        byId.reserveCapacity(entries.count)
        for entry in entries {
            byId[entry.id] = entry
        }
        guard let userEntry = byId[entryId] else { return nil }
        return branchAnchorParentId(for: userEntry, byId: byId)
    }

    private nonisolated static func branchAnchorParentId(
        for userEntry: PiSessionEntry,
        byId: [String: PiSessionEntry]
    ) -> String? {
        guard var anchorId = userEntry.parentId else { return nil }
        var visited: Set<String> = [userEntry.id]
        while let entry = byId[anchorId],
              passthroughConfigEntryTypes.contains(entry.type),
              let parentId = entry.parentId,
              visited.insert(anchorId).inserted {
            anchorId = parentId
        }
        return anchorId
    }

    /// Computes `< current / total >` sibling branch switchers for every active
    /// user entry whose turn anchor has 2 or more user-bearing branches.
    nonisolated static func computeUserBranchNavigation(
        entries: [PiSessionEntry],
        leafId: String?
    ) -> [String: UserBranchNavigation] {
        let activeBranch = TranscriptBuilder.activeBranchEntries(entries: entries, leafId: leafId)
        return computeUserBranchNavigation(entries: entries, activeBranch: activeBranch)
    }

    nonisolated static func computeUserBranchNavigation(
        entries: [PiSessionEntry],
        activeBranch: [PiSessionEntry]
    ) -> [String: UserBranchNavigation] {
        guard !entries.isEmpty, !activeBranch.isEmpty else { return [:] }

        var byId: [String: PiSessionEntry] = [:]
        var orderById: [String: Int] = [:]
        var childrenByParent: [String?: [PiSessionEntry]] = [:]
        byId.reserveCapacity(entries.count)
        orderById.reserveCapacity(entries.count)

        for (index, entry) in entries.enumerated() {
            byId[entry.id] = entry
            orderById[entry.id] = index
            childrenByParent[entry.parentId, default: []].append(entry)
        }

        let activeIds = Set(activeBranch.map(\.id))

        func subtreeSummary(rootId: String) -> (latestLeafId: String, hasUserTurn: Bool) {
            var stack = [rootId]
            var visited = Set<String>()
            var hasUserTurn = false
            var bestLeafId = rootId
            var bestLeafOrder = orderById[rootId] ?? -1

            while let currentId = stack.popLast() {
                guard visited.insert(currentId).inserted,
                      let entry = byId[currentId] else {
                    continue
                }
                if entry.type == "message", entry.message?.isUser == true {
                    hasUserTurn = true
                }
                let children = childrenByParent[currentId] ?? []
                if children.isEmpty {
                    let order = orderById[currentId] ?? -1
                    if order >= bestLeafOrder {
                        bestLeafOrder = order
                        bestLeafId = currentId
                    }
                } else {
                    for child in children {
                        stack.append(child.id)
                    }
                }
            }
            return (bestLeafId, hasUserTurn)
        }

        var result: [String: UserBranchNavigation] = [:]
        for entry in activeBranch where entry.type == "message" && entry.message?.isUser == true {
            let anchorKey: String? = branchAnchorParentId(for: entry, byId: byId)
            let candidateChildren = childrenByParent[anchorKey] ?? []
            guard candidateChildren.count >= 2 else { continue }

            var validBranches: [(rootId: String, leafId: String)] = []
            validBranches.reserveCapacity(candidateChildren.count)
            for child in candidateChildren {
                let summary = subtreeSummary(rootId: child.id)
                if summary.hasUserTurn {
                    validBranches.append((rootId: child.id, leafId: summary.latestLeafId))
                }
            }
            guard validBranches.count >= 2,
                  let activeIndex = validBranches.firstIndex(where: { activeIds.contains($0.rootId) }) else {
                continue
            }

            result[entry.id] = UserBranchNavigation(
                currentIndex: activeIndex + 1,
                totalCount: validBranches.count,
                previousLeafId: activeIndex > 0 ? validBranches[activeIndex - 1].leafId : nil,
                nextLeafId: activeIndex + 1 < validBranches.count ? validBranches[activeIndex + 1].leafId : nil
            )
        }
        return result
    }

    nonisolated static func imagePayloads(from message: PiMessage?) -> [PiImagePayload] {
        guard let blocks = message?.images, !blocks.isEmpty else { return [] }
        return blocks.compactMap { block in
            guard let data = block.imageData, !data.isEmpty else { return nil }
            return PiImagePayload(data: data, mimeType: block.imageMimeType ?? "image/png")
        }
    }

    /// RPC fork excludes its selected user message. Selecting the following
    /// user therefore retains the entire response the user chose to branch from.
    func branch(afterUserEntryId entryId: String) async {
        guard !runtime.isBusy, !isChangingBranch else { return }
        let users = items.filter { $0.kind == .user }
        guard let index = users.firstIndex(where: { $0.forkEntryId == entryId }) else { return }
        if index + 1 < users.count {
            guard let nextID = users[index + 1].forkEntryId else { return }
            await fork(fromEntryId: nextID, prefill: false)
        } else {
            isChangingBranch = true
            defer { isChangingBranch = false }
            await cloneSession()
        }
    }
}
