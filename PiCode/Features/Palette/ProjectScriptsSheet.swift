//
//  ProjectScriptsSheet.swift
//  PiCode
//
//  Modal sheet for viewing, running, and editing project lifecycle scripts stored
//  in `<project>/.pi/settings.json` (with read-only `t3.json` compatibility
//  fallback), strictly gated behind `ProjectTrustService`.
//

import SwiftUI

struct ProjectScriptsSheet: View {
    @Bindable var state: AppState
    var project: ProjectGroup
    var onFinish: () -> Void

    @State private var config: ProjectScriptsConfiguration?
    @State private var isTrusted = false
    @State private var showsAddForm = false
    @State private var scriptID = ""
    @State private var scriptName = ""
    @State private var scriptCommand = ""
    @State private var runOnWorktreeCreate = false
    @State private var runOnWorktreeRemove = false
    @State private var errorMessage: String?

    @Environment(\.locale) private var locale

    private var targetWorkingDirectory: String {
        if let active = state.activeController,
           CanonicalPath.of(active.mainProjectPath) == CanonicalPath.of(project.path) {
            return active.projectPath
        }
        return project.launchDirectory
    }

    private var targetBranch: String? {
        if let active = state.activeController,
           CanonicalPath.of(active.mainProjectPath) == CanonicalPath.of(project.path) {
            return active.worktreeIdentity?.branch ?? active.git.branch
        }
        return nil
    }

    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 14) {
            headerSection

            if !isTrusted {
                untrustedBanner
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let config, !config.scripts.isEmpty {
                        ForEach(config.scripts) { script in
                            scriptRow(script)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("No project scripts configured yet.")
                                .font(.callout.weight(.medium))
                                .foregroundStyle(.secondary)
                            Text("Add reusable commands (setup, dev, test, cleanup) to .pi/settings.json. Setup and cleanup scripts can run automatically when creating or removing Git worktrees.")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 8)
                    }

                    if showsAddForm {
                        addScriptForm
                    }

                    if let errorMessage {
                        Label(verbatim: errorMessage, huge: "alert-01")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxHeight: 380)

            HStack {
                Button(showsAddForm ? "Hide Form" : "Add Script…") {
                    withAnimation(.easeOut(duration: 0.14)) {
                        showsAddForm.toggle()
                    }
                }
                .buttonStyle(.settingsPill)

                Spacer(minLength: 0)

                Button("Done") { onFinish() }
                    .buttonStyle(.settingsPillProminent)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .task {
            reload()
        }
    }

    // MARK: - Sections

    private var headerSection: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Project Scripts")
                    .font(.title3.weight(.semibold))
                HStack(spacing: 6) {
                    Text(verbatim: project.displayPath)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let source = config?.source {
                        Text(verbatim: source == .t3Fallback ? "t3.json (read-only)" : ".pi/settings.json")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(source == .t3Fallback ? Color.orange : Color.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var untrustedBanner: some View {
        HStack(spacing: 10) {
            HugeIcon(name: "shield-01", size: 15)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Project is not trusted yet")
                    .font(.caption.weight(.semibold))
                Text("Trust this project to allow running scripts from .pi/settings.json or t3.json.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Trust Project") {
                trustProject()
            }
            .buttonStyle(.settingsPillProminent)
        }
        .padding(10)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.orange.opacity(0.28), lineWidth: 1)
        )
    }

    private func scriptRow(_ script: ProjectScriptDefinition) -> some View {
        HStack(alignment: .center, spacing: 10) {
            HugeIcon(name: script.icon, size: 14)
                .foregroundStyle(.secondary)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: script.name)
                        .font(.callout.weight(.medium))
                    if script.runOnWorktreeCreate {
                        Text("Worktree setup")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                    }
                    if script.runOnWorktreeRemove {
                        Text("Worktree cleanup")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.orange.opacity(0.12), in: Capsule())
                    }
                }
                Text(verbatim: script.command)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 8)

            if script.source == .piSettings {
                Button {
                    deleteScript(script)
                } label: {
                    HugeIcon(name: "delete-01", size: 13)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Delete script from .pi/settings.json")
            }

            Button("Run") {
                runScript(script)
            }
            .buttonStyle(.settingsPill)
            .disabled(!isTrusted)
        }
        .padding(10)
        .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(AppTheme.cardStroke, lineWidth: 1)
        )
    }

    private var addScriptForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Add Script to .pi/settings.json")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                TextField("ID (e.g. setup, dev, test)", text: $scriptID)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
                TextField("Display name (optional)", text: $scriptName)
                    .textFieldStyle(.roundedBorder)
            }

            TextField("Shell command (e.g. pnpm install)", text: $scriptCommand)
                .textFieldStyle(.roundedBorder)
                .font(.system(.callout, design: .monospaced))

            HStack(spacing: 14) {
                Toggle("Run on worktree create", isOn: $runOnWorktreeCreate)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Toggle("Run on worktree remove", isOn: $runOnWorktreeRemove)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Spacer(minLength: 0)
                Button("Save Script") {
                    saveNewScript()
                }
                .buttonStyle(.settingsPillProminent)
                .disabled(
                    scriptID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || scriptCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
        .padding(12)
        .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(AppTheme.cardStroke, lineWidth: 1)
        )
    }

    // MARK: - Actions

    private func reload() {
        errorMessage = nil
        config = state.projectScriptsService.loadConfiguration(projectRoot: project.path)
        isTrusted = state.projectScriptsService.isTrustedToRunScripts(projectRoot: project.path)
    }

    private func trustProject() {
        do {
            _ = try state.projectScriptsService.trustProject(projectRoot: project.path)
            isTrusted = true
            errorMessage = nil
            state.showToast(L10n.string("Trusted project \(project.name)"))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runScript(_ script: ProjectScriptDefinition) {
        let ok = state.runProjectScript(
            script,
            in: targetWorkingDirectory,
            mainRepositoryRoot: project.path,
            branch: targetBranch
        )
        if ok {
            onFinish()
        } else if let banner = state.errorBanner {
            errorMessage = banner
        }
    }

    private func saveNewScript() {
        do {
            try state.projectScriptsService.saveScript(
                projectRoot: project.path,
                id: scriptID,
                name: scriptName,
                command: scriptCommand,
                runOnWorktreeCreate: runOnWorktreeCreate,
                runOnWorktreeRemove: runOnWorktreeRemove
            )
            scriptID = ""
            scriptName = ""
            scriptCommand = ""
            runOnWorktreeCreate = false
            runOnWorktreeRemove = false
            showsAddForm = false
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func deleteScript(_ script: ProjectScriptDefinition) {
        do {
            try state.projectScriptsService.deleteScript(projectRoot: project.path, id: script.id)
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
