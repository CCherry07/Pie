//
//  InspectorWorkspace.swift
//  PiCode
//
//  Session-scoped multi-tab state machine for the right inspector panel.
//  Pinned tabs stay open and cannot be closed; dynamic tabs deduplicate by
//  identity and fall back cleanly to neighbors or the most recent pinned tab.
//

import Foundation

enum InspectorTab: Hashable, Identifiable, Sendable {
    case changes
    case context
    case file(path: String)
    case diff(path: String, source: DiffSource)
    case tool(itemId: String)
    case browser(id: UUID)

    static let pinnedTabs: [InspectorTab] = [.changes, .context]

    var id: String {
        switch self {
        case .changes: return "changes"
        case .context: return "context"
        case .file(let path): return "file:\(path)"
        case .diff(let path, let source): return "diff:\(source.rawValue):\(path)"
        case .tool(let itemId): return "tool:\(itemId)"
        case .browser(let id): return "browser:\(id.uuidString)"
        }
    }

    var isPinned: Bool {
        switch self {
        case .changes, .context: return true
        case .file, .diff, .tool, .browser: return false
        }
    }
}

struct InspectorWorkspace: Equatable, Sendable {
    private(set) var openTabs: [InspectorTab]
    private(set) var activeTab: InspectorTab
    var pendingHighlightLine: Int?
    private var lastPinnedTab: InspectorTab

    init(
        openTabs: [InspectorTab] = InspectorTab.pinnedTabs,
        activeTab: InspectorTab = .changes,
        pendingHighlightLine: Int? = nil
    ) {
        var normalizedTabs = InspectorTab.pinnedTabs
        for tab in openTabs where !normalizedTabs.contains(tab) {
            normalizedTabs.append(tab)
        }
        self.openTabs = normalizedTabs
        self.activeTab = normalizedTabs.contains(activeTab) ? activeTab : .changes
        self.pendingHighlightLine = pendingHighlightLine
        self.lastPinnedTab = activeTab.isPinned ? activeTab : .changes
    }

    var dynamicTabs: [InspectorTab] {
        openTabs.filter { !$0.isPinned }
    }

    mutating func open(_ tab: InspectorTab, highlightLine: Int? = nil) {
        if tab.isPinned {
            lastPinnedTab = tab
        }
        if !openTabs.contains(tab) {
            openTabs.append(tab)
        }
        activeTab = tab
        pendingHighlightLine = highlightLine
    }

    mutating func close(_ tab: InspectorTab) {
        guard !tab.isPinned else { return }
        guard let index = openTabs.firstIndex(of: tab) else { return }
        let wasActive = activeTab == tab
        openTabs.remove(at: index)
        guard wasActive else { return }

        pendingHighlightLine = nil
        let rightNeighbor = openTabs[index...].first(where: { !$0.isPinned })
        let leftNeighbor = openTabs[..<index].last(where: { !$0.isPinned })
        activeTab = rightNeighbor ?? leftNeighbor ?? lastPinnedTab
    }

    mutating func closeOthers(except tab: InspectorTab) {
        openTabs = openTabs.filter { $0.isPinned || $0 == tab }
        if !openTabs.contains(tab) {
            openTabs.append(tab)
        }
        if tab.isPinned {
            lastPinnedTab = tab
        }
        activeTab = tab
        pendingHighlightLine = nil
    }

    mutating func revealPinned(_ tab: InspectorTab) {
        guard tab.isPinned else { return }
        if !openTabs.contains(tab) {
            let insertAt = min(openTabs.count, InspectorTab.pinnedTabs.firstIndex(of: tab) ?? 0)
            openTabs.insert(tab, at: insertAt)
        }
        lastPinnedTab = tab
        activeTab = tab
        pendingHighlightLine = nil
    }

    mutating func switchDiffTabSource(path: String, from oldSource: DiffSource, to newSource: DiffSource) {
        let oldTab = InspectorTab.diff(path: path, source: oldSource)
        let newTab = InspectorTab.diff(path: path, source: newSource)
        guard oldTab != newTab else {
            if openTabs.contains(newTab) {
                activeTab = newTab
                pendingHighlightLine = nil
            }
            return
        }

        let oldIndex = openTabs.firstIndex(of: oldTab)
        let existingNewIndex = openTabs.firstIndex(of: newTab)

        switch (oldIndex, existingNewIndex) {
        case (let oldIdx?, nil):
            openTabs[oldIdx] = newTab
        case (let oldIdx?, _?):
            openTabs.remove(at: oldIdx)
        case (nil, nil):
            openTabs.append(newTab)
        case (nil, _?):
            break
        }
        activeTab = newTab
        pendingHighlightLine = nil
    }
}
