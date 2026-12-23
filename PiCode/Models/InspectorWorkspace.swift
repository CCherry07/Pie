//
//  InspectorWorkspace.swift
//  PiCode
//
//  Session-scoped multi-tab state machine for the right inspector panel.
//  All tabs are on-demand and closable; tabs deduplicate by identity and
//  fall back cleanly to neighbors or empty (`nil`) when closed.
//

import Foundation

enum InspectorTab: Hashable, Identifiable, Sendable {
    case changes
    case files
    case sessionInfo
    case terminal(id: UUID)
    case sidecar(id: UUID)
    case subagent(id: String)
    case file(path: String)
    case diff(path: String, source: DiffSource)
    case turnReview(paths: [String], prompt: String? = nil)
    case tool(itemId: String)
    case toolDiff(itemId: String, nestedCallId: String? = nil)
    case browser(id: UUID)
    case visualPreview(id: String)

    static let pinnedTabs: [InspectorTab] = []

    var id: String {
        switch self {
        case .changes: return "changes"
        case .files: return "files"
        case .sessionInfo: return "sessionInfo"
        case .terminal(let tabID): return "terminal:\(tabID.uuidString)"
        case .sidecar(let threadID): return "sidecar:\(threadID.uuidString)"
        case .subagent(let agentID): return "subagent:\(agentID)"
        case .file(let path): return "file:\(path)"
        case .diff(let path, let source): return "diff:\(source.rawValue):\(path)"
        case .turnReview(let paths, _): return "turnReview:\(paths.joined(separator: "|"))"
        case .tool(let itemId): return "tool:\(itemId)"
        case .toolDiff(let itemId, let nestedCallId):
            if let nestedCallId {
                return "toolDiff:\(itemId):\(nestedCallId)"
            }
            return "toolDiff:\(itemId)"
        case .browser(let id): return "browser:\(id.uuidString)"
        case .visualPreview(let id): return "visual:\(id)"
        }
    }

    var isPinned: Bool { false }

    var sidecarThreadID: UUID? {
        guard case .sidecar(let id) = self else { return nil }
        return id
    }

    var terminalTabID: UUID? {
        guard case .terminal(let id) = self else { return nil }
        return id
    }

    var subagentID: String? {
        guard case .subagent(let id) = self else { return nil }
        return id
    }
}

struct InspectorWorkspace: Equatable, Sendable {
    private(set) var openTabs: [InspectorTab]
    private(set) var activeTab: InspectorTab?
    var pendingHighlightLine: Int?

    init(
        openTabs: [InspectorTab] = [],
        activeTab: InspectorTab? = nil,
        pendingHighlightLine: Int? = nil
    ) {
        var normalizedTabs: [InspectorTab] = []
        for tab in openTabs where !normalizedTabs.contains(tab) {
            normalizedTabs.append(tab)
        }
        self.openTabs = normalizedTabs
        if let activeTab, normalizedTabs.contains(activeTab) {
            self.activeTab = activeTab
        } else {
            self.activeTab = normalizedTabs.first
        }
        self.pendingHighlightLine = pendingHighlightLine
    }

    var dynamicTabs: [InspectorTab] {
        openTabs.filter { !$0.isPinned }
    }

    /// Reorders one tab to the slot of another tab while preserving `activeTab`.
    mutating func moveDynamicTab(_ source: InspectorTab, to target: InspectorTab) {
        guard !source.isPinned, !target.isPinned, source != target else { return }
        guard let sourceIndex = openTabs.firstIndex(of: source),
              let targetIndex = openTabs.firstIndex(of: target) else { return }
        let moved = openTabs.remove(at: sourceIndex)
        openTabs.insert(moved, at: targetIndex)
    }

    /// Returns all tabs positioned after `tab` in current tab order.
    func dynamicTabsToRight(of tab: InspectorTab) -> [InspectorTab] {
        let tabs = dynamicTabs
        guard let index = tabs.firstIndex(of: tab), index + 1 < tabs.count else { return [] }
        return Array(tabs[(index + 1)...])
    }

    mutating func open(_ tab: InspectorTab, highlightLine: Int? = nil) {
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
        let rightNeighbor = index < openTabs.count ? openTabs[index] : nil
        let leftNeighbor = index > 0 ? openTabs[index - 1] : nil
        activeTab = rightNeighbor ?? leftNeighbor
    }

    mutating func closeOthers(except tab: InspectorTab) {
        openTabs = openTabs.filter { $0.isPinned || $0 == tab }
        if !openTabs.contains(tab) {
            openTabs.append(tab)
        }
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
