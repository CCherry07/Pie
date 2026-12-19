//
//  MCPSettingsView.swift
//  PiCode
//
//  Manages global (~/.pi/agent/mcp.json) and project (.pi/mcp.json) MCP servers
//  with instant disk listing, live `pi mcp list --json` probing, policy toggles,
//  add/edit/remove forms, and browser OAuth sign-in/out.
//

import Observation
import SwiftUI

@Observable
@MainActor
final class MCPSettingsModel {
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

    var scopeFilter: ScopeFilter = .all
    private(set) var servers: [PiMCPService.ServerEntry] = []
    private(set) var errors: [String] = []
    private(set) var note: String?
    private(set) var isProbing = false
    private(set) var hasLiveProbe = false
    private(set) var busyServers: Set<String> = []
    private(set) var expandedToolServers: Set<String> = []
    var needsSessionReload = false
    var statusMessage: String?
    var lastError: String?

    var filteredServers: [PiMCPService.ServerEntry] {
        switch scopeFilter {
        case .all:
            return servers
        case .global:
            return servers.filter { $0.scope == .global }
        case .project:
            return servers.filter { $0.scope == .project }
        }
    }

    func isBusy(_ server: PiMCPService.ServerEntry) -> Bool {
        busyServers.contains(server.id)
    }

    func toggleExpandedTools(for id: String) {
        if expandedToolServers.contains(id) {
            expandedToolServers.remove(id)
        } else {
            expandedToolServers.insert(id)
        }
    }

    func reloadFromDisk(projectPath: String?) {
        let trusted = projectPath.map { ProjectTrustService().effectiveTrust(cwd: $0) } ?? false
        let disk = PiMCPService.loadConfiguredServers(
            projectPath: projectPath,
            projectTrusted: trusted
        )
        servers = disk.servers
        errors = disk.errors
        note = disk.note
        hasLiveProbe = false
    }

    func probeLive(projectPath: String?, installation: PiInstallation?) async {
        let trusted = projectPath.map { ProjectTrustService().effectiveTrust(cwd: $0) } ?? false
        let disk = PiMCPService.loadConfiguredServers(
            projectPath: projectPath,
            projectTrusted: trusted
        )
        guard let installation else {
            servers = disk.servers
            errors = disk.errors
            note = disk.note
            return
        }

        isProbing = true
        lastError = nil
        defer { isProbing = false }

        do {
            let live = try await PiMCPService.inspectLive(
                projectPath: projectPath,
                installation: installation
            )
            let merged = PiMCPService.mergeLiveReport(live, withDisk: disk)
            servers = merged.servers
            errors = merged.errors
            note = merged.note
            hasLiveProbe = true
        } catch {
            servers = disk.servers
            errors = disk.errors
            note = disk.note
            lastError = error.localizedDescription
        }
    }

    func saveServer(
        _ draft: PiMCPService.ServerDraft,
        projectPath: String?,
        installation: PiInstallation?
    ) async -> Bool {
        guard let installation else {
            lastError = PiMCPService.MCPError.piMissing.localizedDescription
            return false
        }
        lastError = nil
        statusMessage = nil
        do {
            _ = try await PiMCPService.addServer(
                draft,
                projectPath: projectPath,
                installation: installation
            )
            needsSessionReload = true
            statusMessage = L10n.string("Saved MCP server “\(draft.name)”.")
            reloadFromDisk(projectPath: projectPath)
            await probeLive(projectPath: projectPath, installation: installation)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func removeServer(
        _ server: PiMCPService.ServerEntry,
        projectPath: String?,
        installation: PiInstallation?
    ) async {
        guard let installation else {
            lastError = PiMCPService.MCPError.piMissing.localizedDescription
            return
        }
        busyServers.insert(server.id)
        lastError = nil
        statusMessage = nil
        defer { busyServers.remove(server.id) }

        do {
            _ = try await PiMCPService.removeServer(
                name: server.name,
                scope: server.scope,
                projectPath: projectPath,
                installation: installation
            )
            needsSessionReload = true
            statusMessage = L10n.string("Removed MCP server “\(server.name)”.")
            reloadFromDisk(projectPath: projectPath)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func setEnabled(
        _ enabled: Bool,
        for server: PiMCPService.ServerEntry,
        projectPath: String?
    ) {
        lastError = nil
        statusMessage = nil
        do {
            try PiMCPService.patchPolicy(
                name: server.name,
                scope: server.scope,
                projectPath: projectPath,
                enabled: enabled
            )
            if let index = servers.firstIndex(where: { $0.id == server.id }) {
                servers[index].enabled = enabled
                servers[index].state = enabled ? .configured : .disabled
            }
            needsSessionReload = true
            statusMessage = enabled
                ? L10n.string("Enabled “\(server.name)”.")
                : L10n.string("Disabled “\(server.name)”.")
        } catch {
            lastError = error.localizedDescription
        }
    }

    func setExposure(
        _ exposure: PiMCPService.Exposure,
        for server: PiMCPService.ServerEntry,
        projectPath: String?
    ) {
        lastError = nil
        statusMessage = nil
        do {
            try PiMCPService.patchPolicy(
                name: server.name,
                scope: server.scope,
                projectPath: projectPath,
                exposure: exposure
            )
            if let index = servers.firstIndex(where: { $0.id == server.id }) {
                servers[index].exposure = exposure
            }
            needsSessionReload = true
            statusMessage = L10n.string("Updated exposure for “\(server.name)” to \(exposure.label).")
        } catch {
            lastError = error.localizedDescription
        }
    }

    func login(
        _ server: PiMCPService.ServerEntry,
        projectPath: String?,
        installation: PiInstallation?
    ) async {
        guard let installation else {
            lastError = PiMCPService.MCPError.piMissing.localizedDescription
            return
        }
        busyServers.insert(server.id)
        lastError = nil
        statusMessage = L10n.string("Waiting for browser sign-in for “\(server.name)”…")
        defer { busyServers.remove(server.id) }

        do {
            let output = try await PiMCPService.login(
                name: server.name,
                scope: server.scope,
                projectPath: projectPath,
                installation: installation
            )
            needsSessionReload = true
            statusMessage = output.isEmpty
                ? L10n.string("Signed in to “\(server.name)”.")
                : output
            await probeLive(projectPath: projectPath, installation: installation)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func logout(
        _ server: PiMCPService.ServerEntry,
        projectPath: String?,
        installation: PiInstallation?
    ) async {
        guard let installation else {
            lastError = PiMCPService.MCPError.piMissing.localizedDescription
            return
        }
        busyServers.insert(server.id)
        lastError = nil
        statusMessage = nil
        defer { busyServers.remove(server.id) }

        do {
            _ = try await PiMCPService.logout(
                name: server.name,
                scope: server.scope,
                projectPath: projectPath,
                installation: installation
            )
            needsSessionReload = true
            statusMessage = L10n.string("Signed out of “\(server.name)”.")
            await probeLive(projectPath: projectPath, installation: installation)
        } catch {
            lastError = error.localizedDescription
        }
    }
}

struct MCPSettingsView: View {
    @Bindable var state: AppState
    @Environment(\.locale) private var locale

    @State private var model = MCPSettingsModel()
    @State private var isAddingServer = false
    @State private var editingDraft: PiMCPService.ServerDraft?
    @State private var pendingRemoval: PiMCPService.ServerEntry?

    var body: some View {
        let _ = locale

        SettingsPage {
            if model.needsSessionReload {
                reloadNoticeBanner
            }

            if let note = model.note, !note.isEmpty {
                trustNoticeBanner(note)
            }

            serversSection
            configFilesSection
            statusArea
        }
        .task {
            model.reloadFromDisk(projectPath: state.selectedProjectPath)
            await model.probeLive(
                projectPath: state.selectedProjectPath,
                installation: state.installation
            )
        }
        .onChange(of: state.selectedProjectPath) { _, newPath in
            model.reloadFromDisk(projectPath: newPath)
            Task {
                await model.probeLive(projectPath: newPath, installation: state.installation)
            }
        }
        .sheet(isPresented: $isAddingServer) {
            MCPServerEditorSheet(
                initialDraft: PiMCPService.ServerDraft(),
                isEditing: false,
                projectPath: state.selectedProjectPath
            ) { draft in
                await model.saveServer(
                    draft,
                    projectPath: state.selectedProjectPath,
                    installation: state.installation
                )
            }
        }
        .sheet(item: Binding(
            get: { editingDraft.map(IdentifiedDraft.init) },
            set: { if $0 == nil { editingDraft = nil } }
        )) { wrapped in
            MCPServerEditorSheet(
                initialDraft: wrapped.draft,
                isEditing: true,
                projectPath: state.selectedProjectPath
            ) { draft in
                await model.saveServer(
                    draft,
                    projectPath: state.selectedProjectPath,
                    installation: state.installation
                )
            }
        }
        .confirmationDialog(
            "Remove this MCP server?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let server = pendingRemoval {
                Button("Remove", role: .destructive) {
                    pendingRemoval = nil
                    Task {
                        await model.removeServer(
                            server,
                            projectPath: state.selectedProjectPath,
                            installation: state.installation
                        )
                    }
                }
            }
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        } message: {
            if let server = pendingRemoval {
                Text("PiCode asks Pi to remove “\(server.name)” from \(server.scope.label). Terminal `pi` loses it too.")
            }
        }
    }

    // MARK: - Sections

    private var reloadNoticeBanner: some View {
        HStack(spacing: 10) {
            HugeIcon(name: "information-circle")
                .foregroundStyle(.secondary)
            Text("MCP changes apply to new sessions. Restart running sessions to pick them up immediately.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Restart Sessions") {
                state.restartSessionsForConfigurationChange()
                model.needsSessionReload = false
            }
            .buttonStyle(.settingsPill)
        }
        .padding(12)
        .background(AppTheme.settingsCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(AppTheme.cardStroke, lineWidth: 1)
        )
    }

    private func trustNoticeBanner(_ note: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            HugeIcon(name: "shield-01")
                .foregroundStyle(.orange)
            Text(verbatim: note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let path = state.selectedProjectPath {
                Button("Trust Project") {
                    _ = try? ProjectTrustService().setDecision(cwd: path, decision: true)
                    model.reloadFromDisk(projectPath: path)
                    Task {
                        await model.probeLive(projectPath: path, installation: state.installation)
                    }
                }
                .buttonStyle(.settingsPill)
            }
        }
        .padding(12)
        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(.orange.opacity(0.28), lineWidth: 1)
        )
    }

    private var serversSection: some View {
        SettingsSection(
            "MCP Servers",
            caption: "Servers from ~/.pi/agent/mcp.json and trusted project .pi/mcp.json files."
        ) {
            SettingsBlock {
                HStack(spacing: 10) {
                    Picker("Scope", selection: $model.scopeFilter) {
                        ForEach(MCPSettingsModel.ScopeFilter.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 260)

                    Spacer(minLength: 8)

                    if model.isProbing {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("Probing…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Button("Check Status") {
                            Task {
                                await model.probeLive(
                                    projectPath: state.selectedProjectPath,
                                    installation: state.installation
                                )
                            }
                        }
                        .buttonStyle(.settingsPill)
                    }

                    Button("Add Server…") {
                        isAddingServer = true
                    }
                    .buttonStyle(.settingsPillProminent)
                }
            }

            if model.filteredServers.isEmpty {
                SettingsRow(
                    "No MCP servers configured",
                    detail: "Add a stdio command or Streamable HTTP endpoint to connect external tools to Pi."
                )
            } else {
                ForEach(model.filteredServers) { server in
                    serverRow(server)
                }
            }
        }
    }

    @ViewBuilder
    private func serverRow(_ server: PiMCPService.ServerEntry) -> some View {
        let isBusy = model.isBusy(server)
        let isExpanded = model.expandedToolServers.contains(server.id)

        SettingsBlock {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(verbatim: server.name)
                                .font(.system(size: 14, weight: .semibold))
                            scopeBadge(server.scope)
                            statusBadge(for: server)
                        }
                        if !server.transportSummary.isEmpty {
                            Text(verbatim: server.transportSummary)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    Spacer(minLength: 10)

                    if isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Dropdown(
                            selection: Binding(
                                get: { server.exposure },
                                set: { newExposure in
                                    model.setExposure(
                                        newExposure,
                                        for: server,
                                        projectPath: state.selectedProjectPath
                                    )
                                }
                            ),
                            values: PiMCPService.Exposure.allCases,
                            label: { $0.label }
                        )

                        Toggle("", isOn: Binding(
                            get: { server.enabled },
                            set: { enabled in
                                model.setEnabled(
                                    enabled,
                                    for: server,
                                    projectPath: state.selectedProjectPath
                                )
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                }

                if let error = server.error, !error.isEmpty {
                    Label(verbatim: error, huge: "alert-01")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    if !server.tools.isEmpty {
                        Button {
                            model.toggleExpandedTools(for: server.id)
                        } label: {
                            HStack(spacing: 4) {
                                HugeIcon(name: isExpanded ? "arrow-down-01" : "arrow-right-01", size: 11)
                                Text("\(server.tools.count) tools")
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    } else if model.hasLiveProbe && server.state == .connected {
                        Text("0 tools")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }

                    if server.hasResources {
                        Text("Resources")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    if server.state == .needsAuth || server.isHTTP {
                        Button("Sign In") {
                            Task {
                                await model.login(
                                    server,
                                    projectPath: state.selectedProjectPath,
                                    installation: state.installation
                                )
                            }
                        }
                        .buttonStyle(.settingsPill)
                        .disabled(isBusy)

                        if server.authProvider != nil || server.state == .connected {
                            Button("Sign Out") {
                                Task {
                                    await model.logout(
                                        server,
                                        projectPath: state.selectedProjectPath,
                                        installation: state.installation
                                    )
                                }
                            }
                            .buttonStyle(.settingsPill)
                            .disabled(isBusy)
                        }
                    }

                    if let draft = server.draft {
                        Button("Edit") {
                            editingDraft = draft
                        }
                        .buttonStyle(.settingsPill)
                        .disabled(isBusy)
                    }

                    Button("Remove") {
                        pendingRemoval = server
                    }
                    .buttonStyle(.settingsPill)
                    .disabled(isBusy)
                }

                if isExpanded && !server.tools.isEmpty {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 150), spacing: 6, alignment: .leading)],
                        alignment: .leading,
                        spacing: 6
                    ) {
                        ForEach(server.tools, id: \.self) { tool in
                            Text(verbatim: tool)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(AppTheme.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    private var configFilesSection: some View {
        SettingsSection("Configuration Files") {
            let globalURL = PiMCPService.globalConfigURL()
            SettingsRow(verbatim: "mcp.json (Global)", verbatimDetail: globalURL.path.abbreviatingHomeDirectory) {
                if FileManager.default.fileExists(atPath: globalURL.path) {
                    Button("Reveal") { WorkspaceLauncher.reveal(globalURL.path) }
                        .buttonStyle(.settingsPill)
                } else {
                    Text("missing").font(.caption).foregroundStyle(.tertiary)
                }
            }

            if let projectPath = state.selectedProjectPath {
                let projectURL = PiMCPService.projectConfigURL(projectPath: projectPath)
                SettingsRow(verbatim: ".pi/mcp.json (Project)", verbatimDetail: projectURL.path.abbreviatingHomeDirectory) {
                    if FileManager.default.fileExists(atPath: projectURL.path) {
                        Button("Reveal") { WorkspaceLauncher.reveal(projectURL.path) }
                            .buttonStyle(.settingsPill)
                    } else {
                        Text("missing").font(.caption).foregroundStyle(.tertiary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var statusArea: some View {
        ForEach(model.errors, id: \.self) { error in
            Label(verbatim: error, huge: "alert-01")
                .font(.caption)
                .foregroundStyle(.orange)
                .textSelection(.enabled)
        }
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

    // MARK: - Badges

    private func scopeBadge(_ scope: PiMCPService.Scope) -> some View {
        Text(scope.label)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func statusBadge(for server: PiMCPService.ServerEntry) -> some View {
        let tint: Color = switch server.state {
        case .connected: .green
        case .needsAuth, .pending: .orange
        case .failed: .red
        case .disabled, .disconnected, .configured: .secondary
        }
        let icon: String = switch server.state {
        case .connected: "checkmark-circle-01"
        case .needsAuth: "lock"
        case .failed: "alert-01"
        case .disabled: "toggle-off"
        case .pending, .disconnected, .configured: "circle"
        }
        StatusPill(verbatim: server.state.label, systemImage: icon, tint: tint)
    }
}

private struct IdentifiedDraft: Identifiable {
    let id = UUID()
    let draft: PiMCPService.ServerDraft
}

// MARK: - Add / Edit MCP Server Sheet

private struct MCPServerEditorSheet: View {
    var initialDraft: PiMCPService.ServerDraft
    var isEditing: Bool
    var projectPath: String?
    var onSave: (PiMCPService.ServerDraft) async -> Bool

    @State private var draft = PiMCPService.ServerDraft()
    @State private var isSaving = false
    @State private var validationError: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isEditing ? "Edit MCP Server" : "Add MCP Server")
                .font(.headline)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    field("Server name") {
                        TextField("Name", text: $draft.name, prompt: Text("playwright"))
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.callout, design: .monospaced))
                            .disabled(isEditing)
                    }

                    HStack(spacing: 12) {
                        field("Scope") {
                            Picker("Scope", selection: $draft.scope) {
                                ForEach(PiMCPService.Scope.allCases) { option in
                                    Text(option.label).tag(option)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .disabled(isEditing)
                        }

                        field("Transport") {
                            Picker("Transport", selection: $draft.transportKind) {
                                ForEach(PiMCPService.TransportKind.allCases) { option in
                                    Text(option.label).tag(option)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }
                    }

                    if draft.scope == .project && projectPath == nil {
                        Text("No project is selected, so a project-scoped server cannot be saved.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    if draft.transportKind == .stdio {
                        field("Command") {
                            TextField("Command", text: $draft.command, prompt: Text("npx"))
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.callout, design: .monospaced))
                        }

                        field("Arguments") {
                            TextField("Arguments", text: $draft.argsText, prompt: Text("-y @playwright/mcp@latest"))
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.callout, design: .monospaced))
                        }

                        field("Working directory (optional)") {
                            TextField("Working directory", text: $draft.cwd, prompt: Text("/path/to/dir"))
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.callout, design: .monospaced))
                        }

                        field("Environment variables (one KEY=VALUE per line)") {
                            TextEditor(text: $draft.envText)
                                .font(.system(size: 12, design: .monospaced))
                                .frame(height: 64)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(AppTheme.cardStroke, lineWidth: 1)
                                )
                        }
                    } else {
                        field("Endpoint URL") {
                            TextField("URL", text: $draft.url, prompt: Text("https://example.com/mcp"))
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.callout, design: .monospaced))
                        }

                        field("Bearer token env var (optional)") {
                            TextField("Env var name", text: $draft.bearerTokenEnvVar, prompt: Text("MCP_API_TOKEN"))
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.callout, design: .monospaced))
                        }

                        field("HTTP headers (one KEY=VALUE per line)") {
                            TextEditor(text: $draft.headersText)
                                .font(.system(size: 12, design: .monospaced))
                                .frame(height: 64)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(AppTheme.cardStroke, lineWidth: 1)
                                )
                        }
                    }

                    field("Tool exposure") {
                        Dropdown(
                            selection: $draft.exposure,
                            values: PiMCPService.Exposure.allCases,
                            label: { "\($0.label) — \($0.detail)" }
                        )
                    }

                    field("Description (optional)") {
                        TextField("Description", text: $draft.description, prompt: Text("What tools this server provides"))
                            .textFieldStyle(.roundedBorder)
                    }
                }
            }
            .frame(maxHeight: 420)

            if let validationError {
                Label(verbatim: validationError, huge: "alert-01")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack {
                if isSaving {
                    ProgressView().controlSize(.small)
                }
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }
                    .buttonStyle(.settingsPill)
                    .disabled(isSaving)
                Button(isEditing ? "Save" : "Add") { submit() }
                    .buttonStyle(.settingsPillProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSubmit)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            draft = initialDraft
        }
    }

    private var canSubmit: Bool {
        guard !isSaving else { return false }
        if draft.scope == .project && projectPath == nil { return false }
        return !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder
    private func field<Content: View>(_ label: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func submit() {
        validationError = nil
        do {
            _ = try PiMCPService.addServerArguments(for: draft)
        } catch {
            validationError = error.localizedDescription
            return
        }
        isSaving = true
        Task {
            let ok = await onSave(draft)
            isSaving = false
            if ok { dismiss() }
        }
    }
}
