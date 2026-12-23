//
//  SkillsSettingsView.swift
//  PiCode
//
//  Browse, search, create, import, edit, and safely trash Pi skills
//  (`SKILL.md`) across global and project directories.
//

import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

@Observable
@MainActor
final class SkillsSettingsModel {
    enum ScopeFilter: String, CaseIterable, Identifiable {
        case all
        case global
        case project

        var id: String { rawValue }

        var label: String {
            switch self {
            case .all: return L10n.string("All")
            case .global: return L10n.string("Global")
            case .project: return L10n.string("This project")
            }
        }
    }

    var query = "" {
        didSet { recomputeFilteredSkills() }
    }
    var scopeFilter: ScopeFilter = .all {
        didSet { recomputeFilteredSkills() }
    }
    private(set) var skills: [PiSkillsService.SkillItem] = [] {
        didSet { recomputeFilteredSkills() }
    }
    private(set) var filteredSkills: [PiSkillsService.SkillItem] = []
    var enableSkillCommands = true
    private(set) var untrustedProjectSkillsCount = 0
    var needsSessionReload = false
    var statusMessage: String?
    var lastError: String?
    @ObservationIgnored private var reloadGeneration: UInt64 = 0

    private func recomputeFilteredSkills() {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        filteredSkills = skills.filter { skill in
            switch scopeFilter {
            case .all: break
            case .global: if skill.origin.isWorkspaceOrProjectScoped { return false }
            case .project: if !skill.origin.isWorkspaceOrProjectScoped { return false }
            }
            guard !needle.isEmpty else { return true }
            return skill.name.lowercased().contains(needle)
                || skill.description.lowercased().contains(needle)
                || skill.filePath.lowercased().contains(needle)
        }
    }

    func reload(
        projectPath: String?,
        additionalProjectPaths: [String] = [],
        workspacePreset: WorkspacePreset? = nil
    ) {
        let trustAlways = workspacePreset?.settings?["defaultProjectTrust"]?.stringValue == "always"
        let trusted = trustAlways || (projectPath.map { ProjectTrustService().effectiveTrust(cwd: $0) } ?? false)
        let wsPaths = workspacePreset.map { PiSkillsService.configuredSkillPaths(from: $0) } ?? []
        let discovery = PiSkillsService.discover(
            projectPath: projectPath,
            projectTrusted: trusted,
            additionalProjectPaths: additionalProjectPaths,
            workspaceSkillPaths: wsPaths
        )
        skills = discovery.skills
        enableSkillCommands = discovery.enableSkillCommands
        untrustedProjectSkillsCount = discovery.untrustedProjectSkillsCount
    }

    func reloadAsync(
        projectPath: String?,
        additionalProjectPaths: [String] = [],
        workspacePreset: WorkspacePreset? = nil
    ) async {
        reloadGeneration &+= 1
        let expectedGen = reloadGeneration
        let discovery = await Task.detached(priority: .userInitiated) {
            let trustAlways = workspacePreset?.settings?["defaultProjectTrust"]?.stringValue == "always"
            let trusted = trustAlways || (projectPath.map { ProjectTrustService().effectiveTrust(cwd: $0) } ?? false)
            let wsPaths = workspacePreset.map { PiSkillsService.configuredSkillPaths(from: $0) } ?? []
            return PiSkillsService.discover(
                projectPath: projectPath,
                projectTrusted: trusted,
                additionalProjectPaths: additionalProjectPaths,
                workspaceSkillPaths: wsPaths
            )
        }.value
        guard reloadGeneration == expectedGen else { return }
        skills = discovery.skills
        enableSkillCommands = discovery.enableSkillCommands
        untrustedProjectSkillsCount = discovery.untrustedProjectSkillsCount
    }

    func setEnableSkillCommands(_ enabled: Bool) {
        lastError = nil
        do {
            try PiSkillsService.setEnableSkillCommands(enabled)
            enableSkillCommands = enabled
            needsSessionReload = true
            statusMessage = enabled
                ? L10n.string("Enabled /skill:<name> command suggestions.")
                : L10n.string("Hidden /skill:<name> from autocomplete (manual invocation still works).")
        } catch {
            lastError = error.localizedDescription
        }
    }

    func createSkill(
        name: String,
        description: String,
        instructions: String,
        disableModelInvocation: Bool,
        scope: PiSkillsService.DestinationScope,
        projectPath: String?,
        additionalProjectPaths: [String] = [],
        workspacePreset: WorkspacePreset? = nil
    ) -> URL? {
        lastError = nil
        statusMessage = nil
        do {
            let url = try PiSkillsService.createSkill(
                name: name,
                description: description,
                instructions: instructions,
                disableModelInvocation: disableModelInvocation,
                scope: scope,
                projectPath: projectPath
            )
            reload(
                projectPath: projectPath,
                additionalProjectPaths: additionalProjectPaths,
                workspacePreset: workspacePreset
            )
            needsSessionReload = true
            statusMessage = L10n.string("Created skill at \(url.path.abbreviatingHomeDirectory).")
            return url
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    func importSkill(
        from sourceURL: URL,
        scope: PiSkillsService.DestinationScope,
        projectPath: String?,
        additionalProjectPaths: [String] = [],
        workspacePreset: WorkspacePreset? = nil
    ) {
        lastError = nil
        statusMessage = nil
        do {
            let url = try PiSkillsService.importSkill(
                from: sourceURL,
                scope: scope,
                projectPath: projectPath
            )
            reload(
                projectPath: projectPath,
                additionalProjectPaths: additionalProjectPaths,
                workspacePreset: workspacePreset
            )
            needsSessionReload = true
            statusMessage = L10n.string("Imported skill to \(url.path.abbreviatingHomeDirectory).")
        } catch {
            lastError = error.localizedDescription
        }
    }

    func trashSkill(
        _ skill: PiSkillsService.SkillItem,
        projectPath: String?,
        additionalProjectPaths: [String] = [],
        workspacePreset: WorkspacePreset? = nil
    ) {
        lastError = nil
        statusMessage = nil
        do {
            try PiSkillsService.trashSkill(skill)
            reload(
                projectPath: projectPath,
                additionalProjectPaths: additionalProjectPaths,
                workspacePreset: workspacePreset
            )
            needsSessionReload = true
            statusMessage = L10n.string("Moved “\(skill.name)” to Trash.")
        } catch {
            lastError = error.localizedDescription
        }
    }
}

struct SkillsSettingsView: View {
    @Bindable var state: AppState
    @Environment(\.locale) private var locale

    @State private var model = SkillsSettingsModel()
    @State private var isCreatingSkill = false
    @State private var pendingTrash: PiSkillsService.SkillItem?
    @State private var previewTarget: SettingsFilePreviewTarget?

    private var activeWorkspacePreset: WorkspacePreset? {
        guard let presetName = state.selectedProject?.workspacePresetName else { return nil }
        return state.workspacePresets.first { $0.name == presetName }
    }

    private var additionalProjectPaths: [String] {
        guard let project = state.selectedProject, project.isMultiRoot else { return [] }
        return Array(project.effectiveRoots.dropFirst().map(\.path))
    }

    private var skillsReloadKey: String {
        "\(state.selectedProject?.id ?? state.selectedProjectPath ?? "")::\(activeWorkspacePreset?.name ?? "")::\(additionalProjectPaths.count)"
    }

    var body: some View {
        let _ = locale

        SettingsPage(lazy: true) {
            if model.needsSessionReload {
                reloadNoticeBanner
            }

            if model.untrustedProjectSkillsCount > 0 {
                untrustedBanner
            }

            commandsBehaviorSection
            skillsListSection
            directoriesSection
            statusArea
        }
        .task(id: skillsReloadKey) {
            await model.reloadAsync(
                projectPath: state.selectedProjectPath,
                additionalProjectPaths: additionalProjectPaths,
                workspacePreset: activeWorkspacePreset
            )
        }
        .sheet(item: $previewTarget) { target in
            SettingsFilePreviewSheet(target: target, state: state)
        }
        .sheet(isPresented: $isCreatingSkill) {
            CreateSkillSheet(projectPath: state.selectedProjectPath) { name, desc, body, manualOnly, scope in
                let created = model.createSkill(
                    name: name,
                    description: desc,
                    instructions: body,
                    disableModelInvocation: manualOnly,
                    scope: scope,
                    projectPath: state.selectedProjectPath,
                    additionalProjectPaths: additionalProjectPaths,
                    workspacePreset: activeWorkspacePreset
                )
                if let created {
                    openSkillInEditor(created.path)
                    return true
                }
                return false
            }
        }
        .confirmationDialog(
            "Move this skill to Trash?",
            isPresented: Binding(
                get: { pendingTrash != nil },
                set: { if !$0 { pendingTrash = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let skill = pendingTrash {
                Button("Move to Trash", role: .destructive) {
                    pendingTrash = nil
                    model.trashSkill(
                        skill,
                        projectPath: state.selectedProjectPath,
                        additionalProjectPaths: additionalProjectPaths,
                        workspacePreset: activeWorkspacePreset
                    )
                }
            }
            Button("Cancel", role: .cancel) { pendingTrash = nil }
        } message: {
            if let skill = pendingTrash {
                Text("PiCode will move \(skill.deletePath.abbreviatingHomeDirectory) to the Finder Trash. You can restore it from Trash anytime.")
            }
        }
    }

    // MARK: - Sections

    private var reloadNoticeBanner: some View {
        SettingsReloadBanner(
            message: "Skill changes apply to new sessions. Restart running sessions to reload the skill catalog."
        ) {
            state.restartSessionsForConfigurationChange()
            model.needsSessionReload = false
        }
    }

    private var untrustedBanner: some View {
        SettingsUntrustedProjectBanner(
            message: L10n.string("\(model.untrustedProjectSkillsCount) project skill(s) are ignored until this project is trusted."),
            projectPath: state.selectedProjectPath
        ) { path in
            _ = try? ProjectTrustService().setDecision(cwd: path, decision: true)
            model.reload(
                projectPath: path,
                additionalProjectPaths: additionalProjectPaths,
                workspacePreset: activeWorkspacePreset
            )
            model.needsSessionReload = true
        }
    }

    private var commandsBehaviorSection: some View {
        SettingsSection("Skill Commands") {
            SettingsRow(
                "Show /skill:<name> in autocomplete",
                detail: "Controls `enableSkillCommands` in Pi's settings.json. Manual `/skill:<name>` invocation always stays active."
            ) {
                Toggle("", isOn: Binding(
                    get: { model.enableSkillCommands },
                    set: { model.setEnableSkillCommands($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
        }
    }

    private var skillsListSection: some View {
        SettingsLazySection(
            "Discovered Skills",
            caption: "Loaded from ~/.pi/agent/skills, ~/.agents/skills, project .pi/skills, and configured paths."
        ) {
            SettingsBlock {
                VStack(alignment: .leading, spacing: 10) {
                    SettingsAdaptiveBar(horizontalSpacing: 10, verticalSpacing: 8) {
                        HStack(spacing: 6) {
                            HugeIcon(name: "search-01", size: 13)
                                .foregroundStyle(.secondary)
                            TextField("Search skills", text: $model.query)
                                .textFieldStyle(.plain)
                                .font(.system(size: 13))
                            if !model.query.isEmpty {
                                Button {
                                    model.query = ""
                                } label: {
                                    HugeIcon(name: "cancel-circle", size: 12)
                                        .foregroundStyle(.tertiary)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(AppTheme.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(AppTheme.cardStroke, lineWidth: 1)
                        )
                    } trailing: {
                        HStack(spacing: 8) {
                            Button("Refresh") {
                                Task {
                                    await model.reloadAsync(
                                        projectPath: state.selectedProjectPath,
                                        additionalProjectPaths: additionalProjectPaths,
                                        workspacePreset: activeWorkspacePreset
                                    )
                                }
                            }
                            .buttonStyle(.settingsPill)

                            Menu {
                                Button("Import to Global (~/.pi/agent/skills)…") {
                                    runImportPanel(scope: .user)
                                }
                                Button("Import to This Project (.pi/skills)…") {
                                    runImportPanel(scope: .project)
                                }
                                .disabled(state.selectedProjectPath == nil)
                            } label: {
                                HStack(spacing: 5) {
                                    Text("Import…")
                                        .font(.system(size: 13, weight: .medium))
                                        .lineLimit(1)
                                        .foregroundStyle(.primary)
                                    HugeIcon(name: "arrow-down-01", size: 11)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 13)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(AppTheme.railSelection.opacity(0.65)))
                                .overlay(Capsule().strokeBorder(AppTheme.cardStroke.opacity(0.85), lineWidth: 0.75))
                                .contentShape(Capsule())
                            }
                            .menuStyle(.button)
                            .buttonStyle(.plain)
                            .menuIndicator(.hidden)
                            .fixedSize()

                            Button("New Skill…") {
                                isCreatingSkill = true
                            }
                            .buttonStyle(.settingsPillProminent)
                        }
                    }

                    SettingsGlassSegmentedControl(
                        selection: $model.scopeFilter,
                        options: SkillsSettingsModel.ScopeFilter.allCases,
                        label: { $0.label }
                    )
                }
            }

            SettingsRowDivider()

            if model.filteredSkills.isEmpty {
                SettingsRow(
                    model.skills.isEmpty ? "No skills discovered yet" : "No matching skills",
                    detail: model.skills.isEmpty
                        ? "Create a SKILL.md skill or import an existing skill folder to teach Pi reusable workflows."
                        : "Try a different search keyword or scope filter."
                )
            } else {
                let firstID = model.filteredSkills.first?.id
                ForEach(model.filteredSkills) { skill in
                    if skill.id != firstID {
                        SettingsRowDivider()
                    }
                    SkillCatalogRow(
                        skill: skill,
                        onPreview: {
                            previewTarget = SettingsFilePreviewTarget(
                                path: skill.filePath,
                                title: skill.name,
                                badge: skill.origin.shortBadge
                            )
                        },
                        onEdit: { openSkillInEditor(skill.filePath) },
                        onReveal: { WorkspaceLauncher.reveal(skill.filePath) },
                        onTrash: { pendingTrash = skill }
                    )
                }
            }
        }
    }

    private var directoriesSection: some View {
        SettingsSection("Skill Directories") {
            directoryRow(title: "~/.pi/agent/skills", url: PiPaths.skillsDirectory)
            directoryRow(title: "~/.agents/skills", url: PiPaths.userAgentsSkillsDirectory)
            if let projectPath = state.selectedProjectPath {
                let projectSkills = URL(fileURLWithPath: CanonicalPath.of(projectPath))
                    .appendingPathComponent(".pi/skills")
                directoryRow(title: ".pi/skills (Project)", url: projectSkills)
            }
            if let preset = activeWorkspacePreset {
                let configured = PiSkillsService.configuredSkillPaths(from: preset)
                ForEach(configured, id: \.self) { path in
                    directoryRow(
                        title: L10n.string("Workspace (\(preset.name))"),
                        url: URL(fileURLWithPath: path)
                    )
                }
            }
        }
    }

    private func directoryRow(title: String, url: URL) -> some View {
        SettingsRow(verbatim: title, verbatimDetail: url.path.abbreviatingHomeDirectory) {
            if FileManager.default.fileExists(atPath: url.path) {
                Button("Open") { WorkspaceLauncher.open(url.path) }
                    .buttonStyle(.settingsPill)
            } else {
                Button("Create") {
                    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                    WorkspaceLauncher.open(url.path)
                }
                .buttonStyle(.settingsPill)
            }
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

    // MARK: - Actions

    private func openSkillInEditor(_ path: String) {
        if state.activeController != nil {
            state.openInspectorTab(.file(path: path))
            state.isInspectorVisible = true
            state.sceneRouter.showMainWindow()
        } else {
            WorkspaceLauncher.open(path)
        }
    }

    private func runImportPanel(scope: PiSkillsService.DestinationScope) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.folder, .plainText]
        panel.prompt = L10n.string("Import")
        panel.message = L10n.string("Choose a skill folder containing SKILL.md or a Markdown file.")
        if panel.runModal() == .OK, let url = panel.url {
            model.importSkill(
                from: url,
                scope: scope,
                projectPath: state.selectedProjectPath,
                additionalProjectPaths: additionalProjectPaths,
                workspacePreset: activeWorkspacePreset
            )
        }
    }
}

// MARK: - Skill Catalog Row (Isolated, Non-Glass)

private struct SkillCatalogRow: View {
    let skill: PiSkillsService.SkillItem
    let onPreview: () -> Void
    let onEdit: () -> Void
    let onReveal: () -> Void
    let onTrash: () -> Void

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: onPreview) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: skill.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(isHovered ? AppTheme.accent : Color.primary)
                        Text(verbatim: skill.slashCommand)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(AppTheme.background, in: Capsule())
                        Text(verbatim: skill.origin.shortBadge)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(skill.origin == .workspaceConfigured ? Color.purple : Color.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                skill.origin == .workspaceConfigured
                                    ? AnyShapeStyle(Color.purple.opacity(0.12))
                                    : AnyShapeStyle(.quaternary),
                                in: Capsule()
                            )
                        if !skill.modelVisible {
                            Text("Manual only")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                        }
                        if skill.requiresTrust {
                            StatusPill(text: "Untrusted", systemImage: "lock", tint: .orange)
                        }
                        Spacer(minLength: 8)
                    }

                    if !skill.description.isEmpty {
                        Text(verbatim: skill.description)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }

                    if let diagnostic = skill.diagnostic {
                        Label(verbatim: diagnostic, huge: "alert-01")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Click to preview SKILL.md")

            SettingsAdaptiveBar(horizontalSpacing: 8, verticalSpacing: 6) {
                Button(action: onReveal) {
                    Text(verbatim: skill.filePath.abbreviatingHomeDirectory)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.plain)
                .help("Reveal in Finder")
            } trailing: {
                HStack(spacing: 6) {
                    Button("Preview", action: onPreview)
                        .buttonStyle(.settingsRowPill)

                    Button("Edit", action: onEdit)
                        .buttonStyle(.settingsRowPill)

                    Button("Reveal", action: onReveal)
                        .buttonStyle(.settingsRowPill)

                    if skill.writable && !skill.isSymlink {
                        Button("Trash", action: onTrash)
                            .buttonStyle(.settingsRowPill)
                    }
                }
                .fixedSize()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isHovered ? Color.primary.opacity(0.025) : Color.clear)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Create Skill Sheet

private struct CreateSkillSheet: View {
    var projectPath: String?
    var onCreate: (String, String, String, Bool, PiSkillsService.DestinationScope) -> Bool

    @State private var name = ""
    @State private var description = ""
    @State private var instructions = ""
    @State private var disableModelInvocation = false
    @State private var scope: PiSkillsService.DestinationScope = .user
    @Environment(\.dismiss) private var dismiss

    private var previewSlug: String {
        PiSkillsService.slugify(name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Create Skill")
                .font(.headline)

            VStack(alignment: .leading, spacing: 6) {
                Text("Skill name")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("Name", text: $name, prompt: Text("code-review"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
                if !previewSlug.isEmpty {
                    Text("Command: /skill:\(previewSlug)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Save to")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Picker("Scope", selection: $scope) {
                    ForEach(PiSkillsService.DestinationScope.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if scope == .project && projectPath == nil {
                    Text("No project is selected, so a project skill cannot be saved.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Description")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("When should Pi trigger this skill?", text: $description)
                    .textFieldStyle(.roundedBorder)
            }

            Toggle("Manual invocation only (disable automatic model selection)", isOn: $disableModelInvocation)
                .toggleStyle(.switch)

            VStack(alignment: .leading, spacing: 6) {
                Text("Instructions (Markdown)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextEditor(text: $instructions)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(height: 120)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(AppTheme.cardStroke, lineWidth: 1)
                    )
            }

            HStack {
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }
                    .buttonStyle(.settingsPill)
                Button("Create & Edit") {
                    if onCreate(name, description, instructions, disableModelInvocation, scope) {
                        dismiss()
                    }
                }
                .buttonStyle(.settingsPillProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canCreate)
            }
        }
        .padding(20)
        .frame(minWidth: 440, idealWidth: 520, maxWidth: 620)
    }

    private var canCreate: Bool {
        guard !previewSlug.isEmpty,
              !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return scope == .user || projectPath != nil
    }
}
