//
//  HarnessesSettingsView.swift
//  PiCode
//
//  Shared install-log sheet and update helpers used by the unified Pi settings tab.
//

import SwiftUI

struct InstallLogSheet: View {
    @Bindable var state: AppState
    var harnessID: HarnessID
    var onClose: () -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        let run = state.installs.run(for: harnessID)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Install \(state.harnesses.descriptor(for: harnessID).displayName)")
                    .font(.headline)
                Spacer(minLength: 0)
                if state.installs.isInstalling(harnessID) {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { state.installs.cancel(harnessID) }
                        .buttonStyle(.settingsPill)
                }
                Button("Close") { onClose() }
                    .buttonStyle(.settingsPill)
            }
            .padding(12)
            Divider()
            ScrollView {
                Group {
                    if let output = run?.output, !output.isEmpty {
                        Text(verbatim: output)
                    } else {
                        Text("Waiting for output…")
                    }
                }
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
        .frame(width: 640, height: 440)
    }
}


// MARK: - Updating

extension AppState {
    /// Looks up the newest version of every installed harness.
    func checkHarnessUpdates() async {
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" { return }
        #endif
        let entries = harnesses.descriptors.compactMap { descriptor in
            harnesses.installation(for: descriptor.id).map { (descriptor: descriptor, installation: $0) }
        }
        await harnessUpdates.check(entries)
    }

    /// Re-runs the harness's own install command (npm preferred), which installs
    /// the newest release, then refreshes what is installed.
    func updateHarness(_ descriptor: HarnessDescriptor) async {
        guard let method = HarnessUpdateChecker.updateMethod(
            for: descriptor,
            installation: harnesses.installation(for: descriptor.id),
            tag: harnessUpdates.tags[descriptor.id]
        ) else { return }
        // Joins an update already running instead of starting a second one.
        if let running = updateTasks[descriptor.id] { await running.value; return }
        updatingHarnesses.insert(descriptor.id)
        // The work runs in a task the app owns, so it survives the view that
        // asked for it going away (switching tabs, closing Settings).
        let task = Task { @MainActor [self] in
            _ = await installs.install(descriptor, using: method)
            await harnesses.refresh(descriptor.id)
            synchronizeProviders()
            await checkHarnessUpdates()
            updatingHarnesses.remove(descriptor.id)
            updateTasks[descriptor.id] = nil
        }
        updateTasks[descriptor.id] = task
        await task.value
    }

    /// True while a harness update or an app self-update is running; drives the
    /// rail's Settings glyph.
    var isUpdatingAnything: Bool {
        !updatingHarnesses.isEmpty || installs.runs.values.contains { $0.isRunning }
            || !providersRefreshing.isEmpty || updater.isBusy
    }

    private static let modelRefreshInterval: TimeInterval = 24 * 3600

    /// Fetches the provider's current model list from its endpoint the first time
    /// it is chosen after launch, and again once the last fetch is a day old.
    /// New models are merged in; existing entries keep their settings.
    /// Returns true when the registry changed.
    @discardableResult
    func refreshProviderModelsIfStale(_ providerID: String) async -> Bool {
        if let last = providerModelRefreshes[providerID],
           Date().timeIntervalSince(last) < Self.modelRefreshInterval { return false }
        guard !providersRefreshing.contains(providerID),
              let provider = ProviderRegistry.providers().first(where: { $0.id == providerID }),
              let baseURL = provider.baseURL, let api = provider.api else { return false }
        providersRefreshing.insert(providerID)
        defer { providersRefreshing.remove(providerID) }
        do {
            let result = try await PiProviderDiscovery.discover(
                baseURL: baseURL, api: api, apiKey: HarnessProviderCatalog.apiKey(provider))
            providerModelRefreshes[providerID] = Date()
            var all = ProviderRegistry.providers()
            guard let index = all.firstIndex(where: { $0.id == providerID }) else { return false }
            let known = Set(all[index].models.map(\.id))
            let added = result.models.filter { !known.contains($0.id) }
            guard !added.isEmpty else { return false }
            all[index].models += added.map {
                ProviderModelConfiguration(id: $0.id, name: $0.name, reasoning: $0.reasoning,
                                           acceptsImages: $0.acceptsImages,
                                           contextWindow: $0.contextWindow, maxTokens: $0.maxTokens)
            }
            try ProviderRegistry.save(all)
            synchronizeProviders()
            showToast(L10n.string("\(providerID): \(added.count) new model(s). Restart a session to use them."))
            return true
        } catch {
            // Offline or unsupported endpoint: keep the saved list, retry next selection.
            return false
        }
    }

    var harnessesWithUpdates: [HarnessDescriptor] {
        harnesses.descriptors.filter {
            if case .available = harnessUpdates.status(for: $0.id) { return true }
            return false
        }
    }

    func updateAllHarnesses() async {
        for descriptor in harnessesWithUpdates { await updateHarness(descriptor) }
    }
}

/// Shown at the top right of the Harnesses page while any harness is behind.
struct UpdateAllHarnessesButton: View {
    @Bindable var state: AppState

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        let pending = state.harnessesWithUpdates
        let isUpdating = pending.contains { state.updatingHarnesses.contains($0.id) || state.installs.isInstalling($0.id) }
        if !pending.isEmpty {
            let label: LocalizedStringKey = isUpdating ? "Updating…" : "Update all (\(pending.count))"
            Button(label) {
                Task { await state.updateAllHarnesses() }
            }
            .buttonStyle(.settingsPillProminent)
            .disabled(isUpdating)
        }
    }
}
