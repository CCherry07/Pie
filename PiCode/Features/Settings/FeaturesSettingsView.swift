//
//  FeaturesSettingsView.swift
//  PiCode
//
//  Settings → Features ("功能特性"):
//  Visual editor for `pi-rs` runtime capability switches (`features` in
//  `~/.pi/agent/settings.json`, trusted `<project>/.pi/settings.json`, and
//  named `~/.pi/agent/workspaces.json` inline `settings.features`).
//

import Observation
import SwiftUI

@Observable
@MainActor
final class FeaturesSettingsModel {
    var selectedScope: PiFeaturesService.Scope = .global
    private(set) var snapshot: PiFeaturesService.Snapshot = PiFeaturesService.load()
    var needsSessionReload = false
    var statusMessage: String?
    var lastError: String?
    @ObservationIgnored private var reloadGeneration: UInt64 = 0

    var availableScopes: [PiFeaturesService.Scope] {
        if snapshot.hasWorkspacePreset {
            return [.global, .workspace]
        }
        if snapshot.projectPath != nil {
            return [.global, .project]
        }
        return [.global]
    }

    var canEditSelectedScope: Bool {
        switch selectedScope {
        case .global:
            return true
        case .workspace:
            return snapshot.hasWorkspacePreset
        case .project:
            return snapshot.projectPath != nil && snapshot.projectTrusted && !snapshot.hasWorkspacePreset
        }
    }

    func scopeLabel(for scope: PiFeaturesService.Scope) -> String {
        switch scope {
        case .global:
            return L10n.string("Global")
        case .project:
            return L10n.string("This project")
        case .workspace:
            if let name = snapshot.workspacePresetName, !name.isEmpty {
                return L10n.string("Workspace (\(name))")
            }
            return L10n.string("Workspace")
        }
    }

    func reload(projectPath: String?, workspacePreset: WorkspacePreset?) {
        let loaded = PiFeaturesService.load(
            projectPath: projectPath,
            workspacePreset: workspacePreset
        )
        applyLoaded(loaded)
    }

    func reloadAsync(projectPath: String?, workspacePreset: WorkspacePreset?) async {
        reloadGeneration &+= 1
        let expected = reloadGeneration
        let loaded = await Task.detached(priority: .userInitiated) {
            PiFeaturesService.load(
                projectPath: projectPath,
                workspacePreset: workspacePreset
            )
        }.value
        guard reloadGeneration == expected else { return }
        applyLoaded(loaded)
    }

    private func applyLoaded(_ loaded: PiFeaturesService.Snapshot) {
        snapshot = loaded
        if !availableScopes.contains(selectedScope) {
            selectedScope = .global
        }
        if let parseError = loaded.parseError {
            lastError = parseError
        }
    }

    func setFeature(
        _ key: PiFeaturesService.FeatureKey,
        enabled: Bool,
        projectPath: String?,
        workspacePreset: WorkspacePreset?,
        onWorkspaceMutated: () -> Void
    ) {
        lastError = nil
        statusMessage = nil
        do {
            try PiFeaturesService.setFeature(
                key,
                value: enabled,
                scope: selectedScope,
                projectPath: projectPath,
                workspacePresetName: workspacePreset?.name
            )
            reload(projectPath: projectPath, workspacePreset: workspacePreset)
            if selectedScope == .workspace {
                onWorkspaceMutated()
            }
            needsSessionReload = true
            statusMessage = enabled
                ? L10n.string("Enabled \(key.title) in \(scopeLabel(for: selectedScope)).")
                : L10n.string("Disabled \(key.title) in \(scopeLabel(for: selectedScope)).")
        } catch {
            lastError = error.localizedDescription
        }
    }

    func clearOverride(
        _ key: PiFeaturesService.FeatureKey,
        projectPath: String?,
        workspacePreset: WorkspacePreset?,
        onWorkspaceMutated: () -> Void
    ) {
        lastError = nil
        statusMessage = nil
        do {
            try PiFeaturesService.setFeature(
                key,
                value: nil,
                scope: selectedScope,
                projectPath: projectPath,
                workspacePresetName: workspacePreset?.name
            )
            reload(projectPath: projectPath, workspacePreset: workspacePreset)
            if selectedScope == .workspace {
                onWorkspaceMutated()
            }
            needsSessionReload = true
            statusMessage = selectedScope == .global
                ? L10n.string("Reset \(key.title) to built-in default.")
                : L10n.string("Reset \(key.title) to inherit from global defaults.")
        } catch {
            lastError = error.localizedDescription
        }
    }

    func resetAllOverridesInScope(
        projectPath: String?,
        workspacePreset: WorkspacePreset?,
        onWorkspaceMutated: () -> Void
    ) {
        lastError = nil
        statusMessage = nil
        do {
            try PiFeaturesService.resetScope(
                selectedScope,
                projectPath: projectPath,
                workspacePresetName: workspacePreset?.name
            )
            reload(projectPath: projectPath, workspacePreset: workspacePreset)
            if selectedScope == .workspace {
                onWorkspaceMutated()
            }
            needsSessionReload = true
            statusMessage = selectedScope == .global
                ? L10n.string("Reset all global feature overrides to built-in defaults.")
                : L10n.string("Cleared feature overrides in \(scopeLabel(for: selectedScope)).")
        } catch {
            lastError = error.localizedDescription
        }
    }
}

struct FeaturesSettingsView: View {
    @Bindable var state: AppState
    @Environment(\.locale) private var locale
    @Environment(\.settingsLayoutTier) private var layoutTier

    @State private var model = FeaturesSettingsModel()
    @State private var previewTarget: SettingsFilePreviewTarget?

    private var activeWorkspacePreset: WorkspacePreset? {
        guard let presetName = state.selectedProject?.workspacePresetName else { return nil }
        return state.workspacePresets.first { $0.name == presetName }
    }

    private var reloadKey: String {
        "\(state.selectedProject?.id ?? state.selectedProjectPath ?? "")::\(activeWorkspacePreset?.name ?? "")::\(state.workspacePresets.count)"
    }

    var body: some View {
        let _ = locale
        SettingsPage(lazy: true) {
            if model.needsSessionReload {
                SettingsReloadBanner(
                    message: "Feature changes apply to new sessions. Restart running sessions to reload capabilities."
                ) {
                    state.restartSessionsForConfigurationChange()
                    model.needsSessionReload = false
                }
            }

            if model.selectedScope == .project,
               let projectPath = model.snapshot.projectPath,
               !model.snapshot.projectTrusted {
                SettingsUntrustedProjectBanner(
                    message: L10n.string("Project feature overrides in .pi/settings.json require trusting this folder first."),
                    projectPath: projectPath
                ) { path in
                    _ = try? ProjectTrustService().setDecision(cwd: path, decision: true)
                    model.reload(projectPath: path, workspacePreset: activeWorkspacePreset)
                    model.needsSessionReload = true
                }
            }

            scopeHeaderCard
            capabilitiesSection
            configFilesSection
            statusArea
        }
        .task(id: reloadKey) {
            await model.reloadAsync(
                projectPath: state.selectedProjectPath,
                workspacePreset: activeWorkspacePreset
            )
        }
        .sheet(item: $previewTarget) { target in
            SettingsFilePreviewSheet(target: target, state: state)
        }
    }

    // MARK: - Scope Bar

    private var scopeHeaderCard: some View {
        let overrideCount = model.snapshot.explicitOverrideCount(in: model.selectedScope)
        return VStack(alignment: .leading, spacing: 10) {
            SettingsAdaptiveBar(horizontalSpacing: 12, verticalSpacing: 8) {
                if model.availableScopes.count > 1 {
                    SettingsGlassSegmentedControl(
                        selection: $model.selectedScope,
                        options: model.availableScopes,
                        label: { model.scopeLabel(for: $0) }
                    )
                } else {
                    HStack(spacing: 6) {
                        HugeIcon(name: "toggle-off", size: 14)
                            .foregroundStyle(AppTheme.accent)
                        Text("Global Feature Defaults")
                            .font(.system(size: 13.5, weight: .semibold))
                    }
                }
            } trailing: {
                HStack(spacing: 8) {
                    Text(verbatim: L10n.string("\(model.snapshot.enabledCount) / \(model.snapshot.items.count) enabled"))
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)

                    if overrideCount > 0 && model.canEditSelectedScope {
                        Button(model.selectedScope == .global ? "Reset Defaults" : "Clear Overrides") {
                            model.resetAllOverridesInScope(
                                projectPath: state.selectedProjectPath,
                                workspacePreset: activeWorkspacePreset,
                                onWorkspaceMutated: { Task { await state.refreshWorkspacesIfModifiedExternally() } }
                            )
                        }
                        .buttonStyle(.settingsRowPill)
                    }

                    Button {
                        Task {
                            await model.reloadAsync(
                                projectPath: state.selectedProjectPath,
                                workspacePreset: activeWorkspacePreset
                            )
                        }
                    } label: {
                        HugeIcon(name: "refresh", size: 13)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.settingsRowIcon)
                    .help("Refresh")
                }
                .fixedSize()
            }

            scopeCaptionView
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.settingsCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppTheme.cardStroke.opacity(0.85), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var scopeCaptionView: some View {
        switch model.selectedScope {
        case .global:
            VStack(alignment: .leading, spacing: 4) {
                Text("Controls Pi's default runtime capabilities in ~/.pi/agent/settings.json. Disabling a capability unloads its built-in tools and commands while keeping your saved data intact.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.snapshot.hasHigherScopeOverridesForGlobal {
                    HStack(spacing: 5) {
                        HugeIcon(name: "information-circle", size: 12)
                            .foregroundStyle(.orange)
                        Text(model.snapshot.hasWorkspacePreset
                             ? "The active workspace preset overrides one or more global feature switches."
                             : "The active trusted project overrides one or more global feature switches.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

        case .workspace:
            Text("Workspace feature overrides are saved inline under settings.features in ~/.pi/agent/workspaces.json and take precedence over global defaults (skipping .pi/settings.json).")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

        case .project:
            Text("Project feature overrides are saved to <project>/.pi/settings.json and take precedence over global defaults when this project is trusted.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Capabilities List

    private var capabilitiesSection: some View {
        let items = model.snapshot.items
        let firstID = items.first?.id
        return SettingsLazySection(
            "Runtime Capabilities",
            caption: "Matches pi-rs /features switches. Skills, Prompt Templates, and Session Transfer default to on; Memory, Subagents, Schedule, and Hashline are opt-in."
        ) {
            ForEach(items) { item in
                if item.id != firstID {
                    SettingsRowDivider()
                }
                FeatureCapabilityRow(
                    resolution: item,
                    editingScope: model.selectedScope,
                    isEditable: model.canEditSelectedScope,
                    onToggle: { enabled in
                        model.setFeature(
                            item.key,
                            enabled: enabled,
                            projectPath: state.selectedProjectPath,
                            workspacePreset: activeWorkspacePreset,
                            onWorkspaceMutated: { Task { await state.refreshWorkspacesIfModifiedExternally() } }
                        )
                    },
                    onResetOverride: {
                        model.clearOverride(
                            item.key,
                            projectPath: state.selectedProjectPath,
                            workspacePreset: activeWorkspacePreset,
                            onWorkspaceMutated: { Task { await state.refreshWorkspacesIfModifiedExternally() } }
                        )
                    }
                )
            }
        }
    }

    // MARK: - Config Files

    private var configFilesSection: some View {
        SettingsSection(
            "Configuration Files",
            caption: "Preview or inspect the JSON files that store runtime feature flags."
        ) {
            configFileRow(
                title: L10n.string("Global Settings"),
                badge: L10n.string("Global"),
                url: model.snapshot.globalSettingsURL
            )
            if let wsURL = model.snapshot.workspaceFileURL,
               let wsName = model.snapshot.workspacePresetName {
                configFileRow(
                    title: L10n.string("Workspace Presets (\(wsName))"),
                    badge: L10n.string("Workspace"),
                    url: wsURL
                )
            } else if let projURL = model.snapshot.projectSettingsURL {
                configFileRow(
                    title: L10n.string("Project Settings"),
                    badge: L10n.string("Project"),
                    url: projURL
                )
            }
        }
    }

    private func configFileRow(title: String, badge: String, url: URL) -> some View {
        let exists = FileManager.default.fileExists(atPath: url.path)
        return SettingsRow(verbatim: title, verbatimDetail: url.path.abbreviatingHomeDirectory) {
            HStack(spacing: 6) {
                if exists {
                    Button {
                        previewTarget = SettingsFilePreviewTarget(
                            path: url.path,
                            title: title,
                            badge: badge
                        )
                    } label: {
                        HugeIcon(name: "view", size: 12)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.settingsRowIcon)
                    .help("Preview File")

                    Button {
                        WorkspaceLauncher.reveal(url.path)
                    } label: {
                        HugeIcon(name: "folder-02", size: 12)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.settingsRowIcon)
                    .help("Reveal in Finder")
                } else {
                    Text("Not created yet")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                }
            }
            .fixedSize()
        }
    }

    @ViewBuilder
    private var statusArea: some View {
        if let status = model.statusMessage {
            Label(verbatim: status, huge: "checkmark-circle-01")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let error = model.lastError {
            Label(verbatim: error, huge: "alert-01")
                .font(.caption)
                .foregroundStyle(.orange)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Isolated Feature Row

private struct FeatureCapabilityRow: View {
    let resolution: PiFeaturesService.FeatureResolution
    let editingScope: PiFeaturesService.Scope
    let isEditable: Bool
    let onToggle: (Bool) -> Void
    let onResetOverride: () -> Void

    @Environment(\.settingsLayoutTier) private var layoutTier
    @State private var isHovered = false

    private var displayedValue: Bool {
        resolution.displayedValue(in: editingScope)
    }

    private var hasExplicitOverrideInScope: Bool {
        resolution.explicitValue(in: editingScope) != nil
    }

    private var isShadowedByHigherScope: Bool {
        resolution.isShadowedByHigherScope(whenEditing: editingScope)
    }

    var body: some View {
        let hPad: CGFloat = layoutTier.isCompact ? 14 : 16
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(displayedValue ? AppTheme.accent.opacity(0.12) : Color.primary.opacity(0.05))
                HugeIcon(name: resolution.key.iconName, size: 14)
                    .foregroundStyle(displayedValue ? AppTheme.accent : Color.secondary)
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 4) {
                SettingsFlowLayout(spacing: 6, rowSpacing: 4) {
                    Text(verbatim: resolution.key.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)

                    Text(verbatim: resolution.key.jsonPathLabel)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(AppTheme.background, in: Capsule())

                    provenanceBadge

                    if isShadowedByHigherScope {
                        featurePill(
                            text: resolution.hasWorkspacePreset
                                ? L10n.string("Overridden by workspace")
                                : L10n.string("Overridden by project"),
                            tint: .orange
                        )
                    }
                }

                Text(verbatim: resolution.key.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                if hasExplicitOverrideInScope && isEditable {
                    Button(editingScope == .global ? "Reset" : "Inherit") {
                        onResetOverride()
                    }
                    .buttonStyle(.settingsRowPill)
                    .help(
                        editingScope == .global
                            ? "Reset to built-in default"
                            : "Remove override and inherit global default"
                    )
                }

                Toggle("", isOn: Binding(
                    get: { displayedValue },
                    set: { onToggle($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(!isEditable)
            }
            .fixedSize()
        }
        .padding(.horizontal, hPad)
        .padding(.vertical, 13)
        .background(isHovered ? Color.primary.opacity(0.025) : Color.clear)
        .onHover { isHovered = $0 }
    }

    @ViewBuilder
    private var provenanceBadge: some View {
        switch editingScope {
        case .global:
            if resolution.globalValue != nil {
                featurePill(text: L10n.string("Global"), tint: AppTheme.accent)
            } else {
                featurePill(
                    text: resolution.key.defaultValue
                        ? L10n.string("Default: On")
                        : L10n.string("Default: Off"),
                    tint: .secondary
                )
            }

        case .workspace:
            if resolution.workspaceValue != nil {
                featurePill(text: L10n.string("Workspace override"), tint: .purple)
            } else {
                featurePill(
                    text: resolution.globalValue != nil
                        ? L10n.string("Inherited (Global)")
                        : L10n.string("Inherited (Default)"),
                    tint: .secondary
                )
            }

        case .project:
            if resolution.projectValue != nil {
                featurePill(text: L10n.string("Project override"), tint: AppTheme.accent)
            } else {
                featurePill(
                    text: resolution.globalValue != nil
                        ? L10n.string("Inherited (Global)")
                        : L10n.string("Inherited (Default)"),
                    tint: .secondary
                )
            }
        }
    }

    private func featurePill(text: String, tint: Color) -> some View {
        Text(verbatim: text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint == .secondary ? Color.secondary : tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(
                (tint == .secondary ? Color.primary.opacity(0.06) : tint.opacity(0.12)),
                in: Capsule()
            )
            .fixedSize()
    }
}
