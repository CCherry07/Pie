//
//  WorkspaceEditorSheet.swift
//  PiCode
//
//  Creates or edits a named multi-root workspace synced bidirectionally with
//  `<agent_dir>/workspaces.json` (shared with `pi --workspace` and `pi-daemon`).
//

import SwiftUI

struct PendingWorkspaceEditor: Identifiable, Equatable {
    let id = UUID()
    /// Existing preset name when editing; `nil` when creating a new preset.
    var editingPresetName: String? = nil
    /// Source single-folder project when promoting into a named workspace.
    var promotingSourceProject: ProjectGroup? = nil
    /// Pre-populated workspace name.
    var initialName: String = ""
    /// Pre-populated primary root directory.
    var initialPrimaryRoot: String = ""
    /// Pre-populated supplemental roots.
    var initialAdditionalRoots: [WorkspacePresetRootEntry] = []
    var initialDescription: String = ""
    var initialInstructions: String = ""
    var initialConfineToRoots: Bool = false
    var openAfterSave: Bool = true
}

struct WorkspaceEditorSheet: View {
    private struct EditableRoot: Identifiable, Equatable {
        var id = UUID()
        var name: String
        var path: String
        var description: String
        var isPrimary: Bool
    }

    private enum FocusField: Hashable {
        case name
        case description
        case instructions
        case rootName(UUID)
        case rootDescription(UUID)
    }

    @Bindable var state: AppState
    var request: PendingWorkspaceEditor
    var onFinish: () -> Void

    @State private var name: String = ""
    @State private var roots: [EditableRoot] = []
    @State private var descriptionText: String = ""
    @State private var instructionsText: String = ""
    @State private var confineToRoots: Bool = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var focusedField: FocusField?
    @Environment(\.locale) private var locale

    private var isEditingExisting: Bool {
        request.editingPresetName != nil
    }

    private var primaryRoot: EditableRoot? {
        roots.first(where: \.isPrimary) ?? roots.first
    }

    private var canSave: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && primaryRoot != nil && !isSaving
    }

    var body: some View {
        let _ = locale
        SheetScaffold(
            title: isEditingExisting ? "Edit Multi-Repo Workspace" : "New Multi-Repo Workspace",
            message: "Synced with ~/.pi/agent/workspaces.json so Pie, pi CLI (--workspace), and pi-daemon share the same repositories and sessions.",
            primaryTitle: isSaving ? "Saving…" : (isEditingExisting ? "Save Workspace" : "Create Workspace"),
            isPrimaryDisabled: !canSave,
            onCancel: onFinish
        ) {
            save()
        } content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Workspace Name")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        inputSurface(isFocused: focusedField == .name) {
                            TextField("fullstack", text: $name)
                                .textFieldStyle(.plain)
                                .font(.system(size: 13, design: .monospaced))
                                .focused($focusedField, equals: .name)
                                .onChange(of: name) { _, _ in errorMessage = nil }
                                .onSubmit {
                                    if canSave { save() }
                                }
                        }
                        Text("Used by `pi --workspace <name>` and `/workspace <name>`.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center) {
                            Text("Repositories & Folders")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Button {
                                addFolder()
                            } label: {
                                Label("Add Folder…", huge: "add-01")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.settingsPill)
                        }

                        if roots.isEmpty {
                            HStack(spacing: 9) {
                                HugeIcon(name: "folder-02", size: 15)
                                    .foregroundStyle(.secondary)
                                Text("Add one or more repository folders. Mark one as the Primary root (working directory).")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 11)
                            .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(AppTheme.cardStroke, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            )
                        } else {
                            VStack(spacing: 8) {
                                ForEach($roots) { $root in
                                    rootRow($root)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Description (optional)")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        inputSurface(isFocused: focusedField == .description) {
                            TextField("Frontend + backend services", text: $descriptionText)
                                .textFieldStyle(.plain)
                                .font(.system(size: 13))
                                .focused($focusedField, equals: .description)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Cross-Repository Instructions (optional)")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        ZStack(alignment: .topLeading) {
                            if instructionsText.isEmpty {
                                Text("Keep shared API schemas and tests in sync across repositories…")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 9)
                                    .allowsHitTesting(false)
                            }
                            TextEditor(text: $instructionsText)
                                .scrollContentBackground(.hidden)
                                .font(.system(size: 12.5, design: .monospaced))
                                .focused($focusedField, equals: .instructions)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 6)
                                .frame(minHeight: 82, maxHeight: 120)
                        }
                        .background(
                            AppTheme.settingsCard,
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(
                                    focusedField == .instructions
                                        ? AppTheme.accent.opacity(0.85)
                                        : AppTheme.cardStroke,
                                    lineWidth: focusedField == .instructions ? 1.5 : 1
                                )
                        )
                        .shadow(
                            color: focusedField == .instructions ? AppTheme.accent.opacity(0.14) : .clear,
                            radius: 3,
                            y: 0
                        )
                        Text("Injected into the system prompt across all repositories in this workspace.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Confine file tools to listed roots")
                                .font(.system(size: 13, weight: .medium))
                            Text("Enables `confineToRoots` in workspaces.json so file tools cannot escape these folders.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Toggle("", isOn: $confineToRoots)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(AppTheme.settingsCard, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(AppTheme.cardStroke, lineWidth: 1)
                    )

                    HStack(alignment: .top, spacing: 8) {
                        HugeIcon(name: "alert-01", size: 13)
                            .foregroundStyle(.secondary)
                            .padding(.top, 1.5)
                        Text("Note: When a workspaces.json preset is active, pi-rs merges Global settings with the preset's inline settings and skips <primaryRoot>/.pi/settings.json.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(AppTheme.cardStroke.opacity(0.65), lineWidth: 0.75)
                    )

                    if let errorMessage {
                        Label(verbatim: errorMessage, huge: "alert-01")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 3)
                .padding(.vertical, 3)
            }
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .frame(maxHeight: 470)
        }
        .onAppear {
            loadInitialState()
            if !isEditingExisting {
                focusedField = .name
            }
        }
    }

    private func inputSurface<Content: View>(
        isFocused: Bool,
        horizontalPadding: CGFloat = 10,
        verticalPadding: CGFloat = 7,
        cornerRadius: CGFloat = 9,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(
                AppTheme.settingsCard,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(
                        isFocused ? AppTheme.accent.opacity(0.85) : AppTheme.cardStroke,
                        lineWidth: isFocused ? 1.5 : 1
                    )
            )
            .shadow(
                color: isFocused ? AppTheme.accent.opacity(0.14) : .clear,
                radius: 3,
                y: 0
            )
            .animation(.easeOut(duration: 0.12), value: isFocused)
    }

    private func rootRow(_ binding: Binding<EditableRoot>) -> some View {
        let root = binding.wrappedValue
        let nameFocused = focusedField == .rootName(root.id)
        let descFocused = focusedField == .rootDescription(root.id)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                HugeIcon(name: root.isPrimary ? "package" : "folder-02", size: 14)
                    .foregroundStyle(root.isPrimary ? AppTheme.accent : Color.secondary)

                inputSurface(
                    isFocused: nameFocused,
                    horizontalPadding: 8,
                    verticalPadding: 4.5,
                    cornerRadius: 7
                ) {
                    TextField("Label", text: binding.name)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .focused($focusedField, equals: .rootName(root.id))
                }
                .frame(width: 128)

                Text(verbatim: root.path.abbreviatingHomeDirectory)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(root.path)

                Spacer(minLength: 4)

                if root.isPrimary {
                    Text("Primary")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(AppTheme.accent.opacity(0.12), in: Capsule())
                } else {
                    Button("Set Primary") {
                        setPrimary(root.id)
                    }
                    .buttonStyle(.settingsPill)
                    .controlSize(.mini)
                }

                Button {
                    removeRoot(root.id)
                } label: {
                    HugeIcon(name: "delete-01", size: 12)
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Remove folder from workspace")
            }

            if !root.isPrimary {
                inputSurface(
                    isFocused: descFocused,
                    horizontalPadding: 8,
                    verticalPadding: 5,
                    cornerRadius: 7
                ) {
                    TextField("Optional role description (e.g. Shared Rust SDK)", text: binding.description)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .focused($focusedField, equals: .rootDescription(root.id))
                }
            }
        }
        .padding(10)
        .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(root.isPrimary ? AppTheme.accent.opacity(0.35) : AppTheme.cardStroke, lineWidth: 1)
        )
    }

    private func loadInitialState() {
        if let editingName = request.editingPresetName,
           let preset = state.workspacePresets.first(where: { $0.name == editingName }) {
            name = preset.name
            descriptionText = preset.description ?? ""
            instructionsText = preset.instructions ?? ""
            confineToRoots = preset.confineToRoots
            let primaryPath = preset.resolvedPrimaryRoot()
            var built: [EditableRoot] = [
                EditableRoot(
                    name: URL(fileURLWithPath: primaryPath).lastPathComponent,
                    path: primaryPath,
                    description: "",
                    isPrimary: true
                )
            ]
            for entry in preset.roots {
                let resolved = entry.resolvedCanonicalPath(relativeTo: primaryPath)
                let fallback = URL(fileURLWithPath: resolved).lastPathComponent
                built.append(EditableRoot(
                    name: entry.name ?? fallback,
                    path: resolved,
                    description: entry.description ?? "",
                    isPrimary: false
                ))
            }
            roots = built
            return
        }

        let existingNames = Set(state.workspacePresets.map(\.name))
        name = request.initialName.isEmpty
            ? ""
            : PiWorkspacesService.uniquePresetName(basedOn: request.initialName, existingNames: existingNames)
        descriptionText = request.initialDescription
        instructionsText = request.initialInstructions
        confineToRoots = request.initialConfineToRoots

        var built: [EditableRoot] = []
        if !request.initialPrimaryRoot.isEmpty {
            let canonical = CanonicalPath.of(request.initialPrimaryRoot)
            built.append(EditableRoot(
                name: URL(fileURLWithPath: canonical).lastPathComponent,
                path: canonical,
                description: "",
                isPrimary: true
            ))
        }
        for entry in request.initialAdditionalRoots {
            let base = built.first?.path ?? "/"
            let canonical = entry.resolvedCanonicalPath(relativeTo: base)
            guard !built.contains(where: { $0.path == canonical }) else { continue }
            built.append(EditableRoot(
                name: entry.name ?? URL(fileURLWithPath: canonical).lastPathComponent,
                path: canonical,
                description: entry.description ?? "",
                isPrimary: built.isEmpty
            ))
        }
        roots = built
    }

    private func addFolder() {
        guard let picked = WorkspaceLauncher.chooseDirectory(prompt: L10n.string("Add Repository Folder")) else {
            return
        }
        let canonical = CanonicalPath.of(picked)
        guard !roots.contains(where: { $0.path == canonical }) else {
            errorMessage = L10n.string("That folder is already in this workspace.")
            return
        }
        errorMessage = nil
        let isFirst = roots.isEmpty
        roots.append(EditableRoot(
            name: URL(fileURLWithPath: canonical).lastPathComponent,
            path: canonical,
            description: "",
            isPrimary: isFirst
        ))
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let existingNames = Set(state.workspacePresets.map(\.name))
            name = PiWorkspacesService.uniquePresetName(
                basedOn: URL(fileURLWithPath: canonical).lastPathComponent,
                existingNames: existingNames
            )
        }
    }

    private func setPrimary(_ id: UUID) {
        for idx in roots.indices {
            roots[idx].isPrimary = (roots[idx].id == id)
        }
        if let primaryIndex = roots.firstIndex(where: \.isPrimary), primaryIndex != 0 {
            let item = roots.remove(at: primaryIndex)
            roots.insert(item, at: 0)
        }
    }

    private func removeRoot(_ id: UUID) {
        roots.removeAll { $0.id == id }
        if !roots.isEmpty && !roots.contains(where: \.isPrimary) {
            roots[0].isPrimary = true
        }
    }

    private func save() {
        guard let primary = primaryRoot else { return }
        isSaving = true
        errorMessage = nil

        let additionalEntries: [WorkspacePresetRootEntry] = roots
            .filter { $0.id != primary.id }
            .map { entry in
                let trimmedName = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedDesc = entry.description.trimmingCharacters(in: .whitespacesAndNewlines)
                let defaultLabel = URL(fileURLWithPath: entry.path).lastPathComponent
                let explicitName = (trimmedName.isEmpty || trimmedName == defaultLabel) ? nil : trimmedName
                return WorkspacePresetRootEntry(
                    name: explicitName,
                    path: entry.path,
                    description: trimmedDesc.isEmpty ? nil : trimmedDesc,
                    prefersCompactStringEncoding: explicitName == nil && trimmedDesc.isEmpty
                )
            }

        let existing = request.editingPresetName.flatMap { oldName in
            state.workspacePresets.first { $0.name == oldName }
        }
        let preset = WorkspacePreset(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            primaryRoot: primary.path,
            roots: additionalEntries,
            confineToRoots: confineToRoots,
            isDefault: existing?.isDefault ?? false,
            description: descriptionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil : descriptionText.trimmingCharacters(in: .whitespacesAndNewlines),
            instructions: instructionsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil : instructionsText.trimmingCharacters(in: .whitespacesAndNewlines),
            instructionsFile: existing?.instructionsFile,
            baseRef: existing?.baseRef,
            allowlistedBuildCommands: existing?.allowlistedBuildCommands ?? [],
            settings: existing?.settings
        )

        Task {
            do {
                if let source = request.promotingSourceProject {
                    _ = try await state.promoteFolderToWorkspace(
                        sourceProject: source,
                        preset: preset,
                        openAfterSave: request.openAfterSave
                    )
                } else {
                    _ = try await state.saveWorkspacePreset(
                        preset,
                        replacingName: request.editingPresetName,
                        openAfterSave: request.openAfterSave
                    )
                    state.showToast(
                        isEditingExisting
                            ? L10n.string("Updated workspace “\(preset.name)” in workspaces.json")
                            : L10n.string("Created workspace “\(preset.name)” in workspaces.json")
                    )
                }
                isSaving = false
                onFinish()
            } catch {
                isSaving = false
                errorMessage = error.localizedDescription
            }
        }
    }
}
