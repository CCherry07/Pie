//
//  TranscriptStore.swift
//  PiCode
//
//  Dedicated session-scoped store owning transcript windowing, live/durable item
//  recomposition, and O(1) versioned incremental Turn & segment-level projection.
//
//  Extracted from `PiSessionController` so process/RPC orchestration stays
//  separate from transcript projection, and so completed turns are frozen by
//  base-content version rather than deep-comparing `JSONValue` trees on every
//  streaming flush.
//

import Foundation
import Observation

@Observable
@MainActor
public final class TranscriptStore {
    public let initialPageItemCount: Int
    public let earlierPageItemCount: Int

    @ObservationIgnored public private(set) var allBaseItems: [TranscriptItem] = []
    @ObservationIgnored public private(set) var baseItems: [TranscriptItem] = []
    @ObservationIgnored private var baseItemIDs: Set<String> = []
    @ObservationIgnored private var baseVersion: UInt64 = 0
    @ObservationIgnored private var visibleItemLimit: Int

    // O(1) versioned frozen-turn cache: everything strictly before the final user
    // turn never changes during streaming. When `splitIndex <= baseItems.count`
    // and `baseVersion` is unchanged, we hit the cache in O(1) with zero array
    // slicing and zero deep `TranscriptItem` / `JSONValue` equality comparisons.
    @ObservationIgnored private var cachedFrozenBaseVersion: UInt64 = .max
    @ObservationIgnored private var cachedFrozenSplitIndex: Int = -1
    @ObservationIgnored private var cachedFrozenPrefix: [TranscriptItem] = []
    @ObservationIgnored private var cachedFrozenTurns: [ConversationTurn] = []
    @ObservationIgnored private var cachedFrozenRenderEntries: [TranscriptRenderEntry] = []

    public private(set) var items: [TranscriptItem] = []
    public private(set) var turns: [ConversationTurn] = []
    public private(set) var renderEntries: [TranscriptRenderEntry] = []
    public private(set) var projectionRevision: UInt64 = 0
    /// Stable empty/non-empty flag that flips ONLY on `0 <-> >0` transitions,
    /// keeping `SessionView` / `SidebarView` / `MenuBarStatusLabel` off the 30 Hz
    /// `items` mutation stream during live streaming.
    public private(set) var hasItems = false
    /// Cached text of the first `.user` prompt (mutates at most once per session
    /// unless reset), so sidebar and menu-bar titles never subscribe to `items`.
    public private(set) var firstUserMessageText: String?
    public private(set) var hasEarlierTranscript = false
    public var isLoadingTranscriptHistory = false

    public init(initialPageItemCount: Int = 160, earlierPageItemCount: Int = 80) {
        self.initialPageItemCount = initialPageItemCount
        self.earlierPageItemCount = earlierPageItemCount
        self.visibleItemLimit = initialPageItemCount
    }

    // MARK: - Updates

    /// Replaces the durable base item list, updates the visible history window,
    /// and recomposes live items into turns.
    public func updateBaseItems(
        _ newAllBaseItems: [TranscriptItem],
        optimisticUserItems: [TranscriptItem],
        liveItems: [TranscriptItem],
        isStreaming: Bool
    ) {
        allBaseItems = newAllBaseItems
        rebuildVisibleWindow(
            optimisticUserItems: optimisticUserItems,
            liveItems: liveItems,
            isStreaming: isStreaming
        )
    }

    /// Direct replacement used by preview harnesses and read-only subagent logs
    /// where all loaded items should be visible without pagination.
    public func setDirectItems(_ directItems: [TranscriptItem], isStreaming: Bool) {
        allBaseItems = directItems
        setVisibleBaseItems(directItems)
        hasEarlierTranscript = false
        items = directItems
        syncStableSummaryFlags()
        recomputeProjection(isStreaming: isStreaming)
    }

    /// Expands the visible history window upward by one page.
    public func loadEarlierTranscript(
        optimisticUserItems: [TranscriptItem],
        liveItems: [TranscriptItem],
        isStreaming: Bool
    ) {
        guard hasEarlierTranscript else { return }
        visibleItemLimit = max(visibleItemLimit, baseItems.count) + earlierPageItemCount
        rebuildVisibleWindow(
            optimisticUserItems: optimisticUserItems,
            liveItems: liveItems,
            isStreaming: isStreaming
        )
    }

    /// Merges durable visible items, optimistic prompts, and live streaming items
    /// (deduplicating by id with durable-first precedence using the precomputed
    /// `baseItemIDs` set), then incrementally updates only the active tail turn.
    public func recompose(
        optimisticUserItems: [TranscriptItem],
        liveItems: [TranscriptItem],
        isStreaming: Bool
    ) {
        if optimisticUserItems.isEmpty && liveItems.isEmpty {
            items = baseItems
            syncStableSummaryFlags()
            recomputeProjection(isStreaming: isStreaming)
            return
        }

        var result = baseItems
        result.reserveCapacity(baseItems.count + optimisticUserItems.count + liveItems.count)
        var extraSeen = Set<String>()
        extraSeen.reserveCapacity(optimisticUserItems.count + liveItems.count)

        for item in optimisticUserItems {
            if !baseItemIDs.contains(item.id) && extraSeen.insert(item.id).inserted {
                result.append(item)
            }
        }
        for item in liveItems {
            if !baseItemIDs.contains(item.id) && extraSeen.insert(item.id).inserted {
                result.append(item)
            }
        }

        items = result
        syncStableSummaryFlags()
        recomputeProjection(isStreaming: isStreaming)
    }

    /// Re-projects the active turn when `isStreaming` flips without touching items.
    public func updateStreaming(_ isStreaming: Bool) {
        recomputeProjection(isStreaming: isStreaming)
    }

    public func reset() {
        allBaseItems = []
        setVisibleBaseItems([])
        visibleItemLimit = initialPageItemCount
        hasEarlierTranscript = false
        isLoadingTranscriptHistory = false
        clearFrozenCache()
        items = []
        turns = []
        renderEntries = []
        if hasItems { hasItems = false }
        if firstUserMessageText != nil { firstUserMessageText = nil }
        projectionRevision &+= 1
    }

    #if DEBUG
    public func debugGrowLastAssistant(
        by chunk: String,
        optimisticUserItems: [TranscriptItem],
        liveItems: [TranscriptItem],
        isStreaming: Bool
    ) {
        guard let index = allBaseItems.lastIndex(where: { $0.kind == .assistant }) else { return }
        allBaseItems[index].text += chunk
        rebuildVisibleWindow(
            optimisticUserItems: optimisticUserItems,
            liveItems: liveItems,
            isStreaming: isStreaming
        )
    }
    #endif

    // MARK: - Windowing & Incremental Turn Projection

    private func syncStableSummaryFlags() {
        let nextHasItems = !items.isEmpty
        if hasItems != nextHasItems {
            hasItems = nextHasItems
        }
        if !nextHasItems {
            if firstUserMessageText != nil { firstUserMessageText = nil }
        } else if firstUserMessageText == nil {
            if let promptText = items.first(where: { $0.kind == .user })?.text {
                firstUserMessageText = promptText
            }
        }
    }

    private func setVisibleBaseItems(_ newBaseItems: [TranscriptItem]) {
        baseItems = newBaseItems
        baseItemIDs = Set(newBaseItems.map(\.id))
        baseVersion &+= 1
    }

    private func rebuildVisibleWindow(
        optimisticUserItems: [TranscriptItem],
        liveItems: [TranscriptItem],
        isStreaming: Bool
    ) {
        var start = max(0, allBaseItems.count - visibleItemLimit)
        if start > 0 {
            let floor = max(0, start - initialPageItemCount)
            let candidates = allBaseItems[floor...start]
            if let userStart = candidates.lastIndex(where: { $0.kind == .user }) {
                start = userStart
            } else if let noteStart = candidates.lastIndex(where: { !TranscriptRows.isProcess($0) }) {
                start = noteStart
            }
        }
        setVisibleBaseItems(Array(allBaseItems[start...]))
        hasEarlierTranscript = start > 0
        recompose(
            optimisticUserItems: optimisticUserItems,
            liveItems: liveItems,
            isStreaming: isStreaming
        )
    }

    private func recomputeProjection(isStreaming: Bool) {
        guard !items.isEmpty else {
            clearFrozenCache()
            if !turns.isEmpty { turns = [] }
            if !renderEntries.isEmpty { renderEntries = [] }
            projectionRevision &+= 1
            return
        }

        // Partition into:
        // - `prefixItems`: all completed turns strictly before the final `.user` prompt.
        // - `tailItems`: the final (possibly active/streaming) turn.
        let splitIndex = items.lastIndex(where: { $0.kind == .user }) ?? 0

        if splitIndex == 0 {
            clearFrozenCache()
            let built = ConversationTurnBuilder.buildTurns(from: items, isWorking: isStreaming)
            turns = built
            renderEntries = built.flatMap { $0.renderEntries() }
            projectionRevision &+= 1
            return
        }

        // O(1) fast path: when the split lies inside durable `baseItems` and
        // `baseVersion` has not changed since we built the frozen prefix, skip
        // slicing and deep equality checks entirely!
        let canUseVersionFastPath = splitIndex <= baseItems.count
            && cachedFrozenBaseVersion == baseVersion
            && cachedFrozenSplitIndex == splitIndex

        if !canUseVersionFastPath {
            let prefixItems = Array(items[..<splitIndex])
            if prefixItems != cachedFrozenPrefix {
                let rebuiltPrefix = ConversationTurnBuilder.buildTurns(from: prefixItems, isWorking: false)
                    .map { turn -> ConversationTurn in
                        var settled = turn
                        settled.isLastTurn = false
                        settled.isLive = false
                        return settled
                    }
                cachedFrozenPrefix = prefixItems
                cachedFrozenTurns = rebuiltPrefix
                cachedFrozenRenderEntries = rebuiltPrefix.flatMap { $0.renderEntries() }
            }
            if splitIndex <= baseItems.count {
                cachedFrozenBaseVersion = baseVersion
                cachedFrozenSplitIndex = splitIndex
            } else {
                cachedFrozenBaseVersion = .max
                cachedFrozenSplitIndex = -1
            }
        }

        // O(active turn): only rebuild the final turn on every live flush!
        let tailPrompt = items[splitIndex]
        let tailBody = splitIndex + 1 < items.count ? Array(items[(splitIndex + 1)...]) : []
        let activeTurn = ConversationTurnBuilder.buildTurn(
            prompt: tailPrompt,
            bodyItems: tailBody,
            isLastTurn: true,
            isWorking: isStreaming
        )

        var nextTurns = cachedFrozenTurns
        nextTurns.append(activeTurn)
        turns = nextTurns

        var nextEntries = cachedFrozenRenderEntries
        nextEntries.append(contentsOf: activeTurn.renderEntries())
        renderEntries = nextEntries
        projectionRevision &+= 1
    }

    private func clearFrozenCache() {
        cachedFrozenBaseVersion = .max
        cachedFrozenSplitIndex = -1
        if !cachedFrozenPrefix.isEmpty { cachedFrozenPrefix = [] }
        if !cachedFrozenTurns.isEmpty { cachedFrozenTurns = [] }
        if !cachedFrozenRenderEntries.isEmpty { cachedFrozenRenderEntries = [] }
    }
}
