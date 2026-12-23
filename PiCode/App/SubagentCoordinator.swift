//
//  SubagentCoordinator.swift
//  PiCode
//
//  Owns zero-process read-only subagent controllers, live `.jsonl` file-system
//  watchers, and coalesced reload tasks backing `.subagent(id:)` right-Inspector tabs.
//

import Foundation
import Observation

@Observable
@MainActor
final class SubagentCoordinator {
    @ObservationIgnored weak var app: AppState?

    /// Zero-process read-only controllers backing open `.subagent(id:)` right-Inspector tabs.
    private var controllersByKey: [String: PiSessionController] = [:]
    /// Live file-system watchers tailing running subagent `.jsonl` files on disk.
    @ObservationIgnored private var fileWatchers: [String: DispatchSourceFileSystemObject] = [:]
    /// Coalesced reload tasks per open subagent tab.
    @ObservationIgnored private var reloadTasks: [String: Task<Void, Never>] = [:]
    /// Last access timestamps per subagent cache key for idle LRU pruning.
    @ObservationIgnored private var lastAccessByKey: [String: Date] = [:]

    private func cacheKey(mainKey: String, agentID: String) -> String {
        "\(mainKey)::\(agentID)"
    }

    func summary(for agentID: String, in explicitController: PiSessionController? = nil) -> SubagentSessionSummary? {
        let controller = explicitController ?? app?.activeController
        return controller?.subagentsByID[agentID]
    }

    func title(for agentID: String) -> String {
        summary(for: agentID)?.displayTitle ?? L10n.string("Subagent")
    }

    func controller(for agentID: String) -> PiSessionController? {
        guard let key = app?.currentWorkspaceKey else { return nil }
        return controllersByKey[cacheKey(mainKey: key, agentID: agentID)]
    }

    func resolveToolItem(id itemId: String, in mainKey: String) -> TranscriptItem? {
        let prefix = "\(mainKey)::"
        for (key, subController) in controllersByKey where key.hasPrefix(prefix) {
            if let hit = subController.items.first(where: { $0.id == itemId }) {
                return hit
            }
        }
        return nil
    }

    /// Opens a background subagent's session as a read-only dynamic tab in the right
    /// Inspector panel (mirroring Sidecar tabs, without a composer).
    func openSession(_ agentID: String) {
        guard let app, let mainKey = app.currentWorkspaceKey, let mainController = app.activeController else { return }
        let key = cacheKey(mainKey: mainKey, agentID: agentID)
        let summary = mainController.subagentsByID[agentID] ?? SubagentSessionSummary(
            id: agentID,
            profileName: "",
            task: nil,
            childSessionId: nil,
            childPath: nil,
            state: .completed,
            outcome: nil,
            lastReportSummary: nil,
            totalTokens: nil,
            cost: nil,
            createdAt: nil,
            updatedAt: nil
        )

        if controllersByKey[key] == nil {
            let installation = app.harnesses.installation(for: mainController.harness.id)
                ?? HarnessInstallation(
                    harnessID: mainController.harness.id,
                    executableURL: URL(fileURLWithPath: "/usr/bin/true"),
                    version: mainController.piVersion,
                    origin: "subagent-readonly"
                )
            let backends = app.resolveSessionBackends(for: nil, cwd: mainController.projectPath, sessionID: nil)
            let readOnly = PiSessionController(
                projectPath: mainController.projectPath,
                sessionFile: summary.childPath,
                isSidecar: false,
                isReadOnlySubagent: true,
                readOnlySubagentID: agentID,
                runtimeFactory: backends.runtimeFactory,
                workspaceBackend: backends.workspaceBackend,
                installation: installation,
                preferences: app.preferences,
                drafts: app.drafts,
                harness: mainController.harness
            )
            controllersByKey[key] = readOnly
        }

        lastAccessByKey[key] = Date()
        app.inspector.openTab(.subagent(id: agentID), line: nil)
        scheduleReload(agentID: agentID, mainKey: mainKey, mainController: mainController)
    }

    func refreshSession(_ agentID: String) {
        guard let app, let mainKey = app.currentWorkspaceKey, let mainController = app.activeController else { return }
        scheduleReload(agentID: agentID, mainKey: mainKey, mainController: mainController)
    }

    /// Quotes a subagent's report/conclusion straight into the Main composer with Undo.
    func sendReportToMain(_ explicitText: String? = nil, from agentID: String) {
        guard let app, let mainController = app.activeController else { return }
        let subController = controller(for: agentID)
        let summary = summary(for: agentID)
        let raw = explicitText
            ?? subController?.latestAssistantResponseText
            ?? summary?.lastReportSummary
        guard let raw else { return }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let displayTitle = summary?.displayTitle ?? L10n.string("Subagent")
        guard let context = PromptContext.subagentReport(trimmed, title: displayTitle) else { return }
        app.insertContextIntoMainComposer(
            context,
            in: mainController,
            toastMessage: L10n.string("Inserted subagent report into main composer")
        )
    }

    func refreshOpenTabs(for mainController: PiSessionController) {
        guard let app,
              let mainKey = app.controllerKey(for: mainController) ?? app.currentWorkspaceKey else {
            return
        }
        let openSubagents = app.inspector.workspace(for: mainKey).openTabs.compactMap(\.subagentID)
        for agentID in openSubagents {
            scheduleReload(agentID: agentID, mainKey: mainKey, mainController: mainController)
        }
    }

    private func scheduleReload(
        agentID: String,
        mainKey: String,
        mainController: PiSessionController,
        debounceMs: UInt64 = 0
    ) {
        let key = cacheKey(mainKey: mainKey, agentID: agentID)
        guard let readOnly = controllersByKey[key] else { return }
        lastAccessByKey[key] = Date()
        let summary = mainController.subagentsByID[agentID] ?? SubagentSessionSummary(
            id: agentID,
            profileName: "",
            task: nil,
            childSessionId: nil,
            childPath: readOnly.sessionFile,
            state: .completed,
            outcome: nil,
            lastReportSummary: nil,
            totalTokens: nil,
            cost: nil,
            createdAt: nil,
            updatedAt: nil
        )
        let fallbackEvents = mainController.items.filter {
            $0.kind == .subagentEvent && $0.subagentId == agentID
        }

        reloadTasks[key]?.cancel()
        reloadTasks[key] = Task { [weak self, weak readOnly, weak mainController] in
            if debounceMs > 0 {
                try? await Task.sleep(nanoseconds: debounceMs * 1_000_000)
                guard !Task.isCancelled else { return }
            }
            guard let self, let readOnly, let mainController else { return }
            await readOnly.loadReadOnlySubagentSession(summary: summary, fallbackEvents: fallbackEvents)
            guard !Task.isCancelled else { return }
            self.syncFileWatcher(
                cacheKey: key,
                agentID: agentID,
                mainKey: mainKey,
                mainController: mainController,
                summary: summary
            )
        }
    }

    private func syncFileWatcher(
        cacheKey: String,
        agentID: String,
        mainKey: String,
        mainController: PiSessionController,
        summary: SubagentSessionSummary
    ) {
        guard summary.isLive,
              let path = summary.childPath,
              FileManager.default.fileExists(atPath: path) else {
            if let existing = fileWatchers.removeValue(forKey: cacheKey) {
                existing.cancel()
            }
            return
        }
        if fileWatchers[cacheKey] != nil { return }

        let fd = Darwin.open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename, .attrib],
            queue: .main
        )
        source.setEventHandler { [weak self, weak mainController] in
            guard let self, let mainController else { return }
            // Debounce rapid `.jsonl` write bursts from streaming subagents (200 ms).
            self.scheduleReload(agentID: agentID, mainKey: mainKey, mainController: mainController, debounceMs: 200)
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        fileWatchers[cacheKey] = source
        source.resume()
    }

    /// Prunes idle read-only subagent controllers and file descriptors from background
    /// sessions when total cached subagent tabs exceed `limit`. Never evicts subagents
    /// belonging to `keepingMainKey`.
    func pruneIdleControllers(keepingMainKey activeMainKey: String?, limit: Int = 4) {
        guard controllersByKey.count > limit else { return }
        let activePrefix = activeMainKey.map { "\($0)::" }
        let ordered = controllersByKey.keys.sorted {
            (lastAccessByKey[$0] ?? .distantPast) < (lastAccessByKey[$1] ?? .distantPast)
        }
        for key in ordered {
            if controllersByKey.count <= limit { break }
            if let activePrefix, key.hasPrefix(activePrefix) { continue }
            if controllersByKey[key]?.isStreaming == true { continue }
            reloadTasks.removeValue(forKey: key)?.cancel()
            fileWatchers.removeValue(forKey: key)?.cancel()
            controllersByKey.removeValue(forKey: key)?.stop()
            lastAccessByKey.removeValue(forKey: key)
        }
    }

    /// Re-keys cached read-only subagent controllers, watchers, and reload tasks
    /// when a main session migrates (e.g. ephemeral chat saved to disk or forked).
    func migrate(from oldKey: String, to newKey: String) {
        guard oldKey != newKey else { return }
        let oldPrefix = "\(oldKey)::"
        let matchingKeys = Set(controllersByKey.keys)
            .union(fileWatchers.keys)
            .union(reloadTasks.keys)
            .union(lastAccessByKey.keys)
            .filter { $0.hasPrefix(oldPrefix) }

        for key in matchingKeys {
            let agentID = String(key.dropFirst(oldPrefix.count))
            let migratedKey = cacheKey(mainKey: newKey, agentID: agentID)
            if let controller = controllersByKey.removeValue(forKey: key) {
                controllersByKey[migratedKey] = controller
            }
            if let accessed = lastAccessByKey.removeValue(forKey: key) {
                lastAccessByKey[migratedKey] = accessed
            }
            reloadTasks.removeValue(forKey: key)?.cancel()
            // Cancel the watcher bound to `oldKey` so a fresh watcher is attached
            // with `newKey` on next reload (avoiding stale closure keys).
            fileWatchers.removeValue(forKey: key)?.cancel()
        }
    }

    func teardownTab(agentID: String, in mainKey: String) {
        let key = cacheKey(mainKey: mainKey, agentID: agentID)
        reloadTasks.removeValue(forKey: key)?.cancel()
        fileWatchers.removeValue(forKey: key)?.cancel()
        controllersByKey.removeValue(forKey: key)?.stop()
        lastAccessByKey.removeValue(forKey: key)
    }

    func teardownAll(for mainKey: String) {
        let prefix = "\(mainKey)::"
        for key in Array(reloadTasks.keys) where key.hasPrefix(prefix) {
            reloadTasks.removeValue(forKey: key)?.cancel()
        }
        for key in Array(fileWatchers.keys) where key.hasPrefix(prefix) {
            fileWatchers.removeValue(forKey: key)?.cancel()
        }
        for key in Array(controllersByKey.keys) where key.hasPrefix(prefix) {
            controllersByKey.removeValue(forKey: key)?.stop()
            lastAccessByKey.removeValue(forKey: key)
        }
    }

    func stopAll() {
        for source in fileWatchers.values { source.cancel() }
        fileWatchers.removeAll()
        for task in reloadTasks.values { task.cancel() }
        reloadTasks.removeAll()
        for sub in controllersByKey.values { sub.stop() }
        controllersByKey.removeAll()
        lastAccessByKey.removeAll()
    }

    isolated deinit {
        for source in fileWatchers.values { source.cancel() }
        for task in reloadTasks.values { task.cancel() }
        for sub in controllersByKey.values { sub.stop() }
    }
}
