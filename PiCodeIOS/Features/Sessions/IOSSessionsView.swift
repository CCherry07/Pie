//
//  IOSSessionsView.swift
//  PiCodeIOS
//
//  Unified interactive + background remote sessions browser with host switching,
//  live connection diagnostics, project filtering, session creation, and
//  background-to-interactive takeover.
//

import PieCore
import SwiftUI

struct IOSSessionsView: View {
    @Bindable var model: IOSAppModel
    @Environment(\.locale) private var locale
    @State private var searchText = ""
    @State private var selectedProfileFilter: ProfileFilter = .all
    @State private var groupingMode: IOSSessionGroupingMode = .status
    @State private var isNewSessionSheetPresented = false

    enum ProfileFilter: String, CaseIterable, Identifiable {
        case all
        case interactive
        case background
        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return IOSL10n.string("All")
            case .interactive: return IOSL10n.string("Interactive")
            case .background: return IOSL10n.string("Background")
            }
        }
    }

    var body: some View {
        let _ = locale
        Group {
            if let host = model.selectedHost, let dash = model.dashboard(for: host) {
                sessionsList(host: host, dashboard: dash)
            } else {
                ContentUnavailableView {
                    Label("Connect a Remote Host", systemImage: "server.rack")
                } description: {
                    Text("Pair Pie with a Mac or Linux host running `pi-daemon` to view and control your coding sessions from iOS.")
                } actions: {
                    Button("Pair Remote Host") {
                        model.isPairSheetPresented = true
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .navigationTitle(model.selectedHost?.displayName ?? IOSL10n.string("Sessions"))
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if model.remoteHosts.hosts.count > 1 {
                    Menu {
                        ForEach(model.remoteHosts.hosts) { host in
                            Button {
                                model.selectedHostID = host.id
                                Task { await model.dashboard(for: host)?.refreshAll() }
                            } label: {
                                Label(
                                    host.displayName,
                                    systemImage: host.id == model.selectedHostID ? "checkmark" : "server.rack"
                                )
                            }
                        }
                    } label: {
                        Label("Switch Host", systemImage: "chevron.up.chevron.down")
                    }
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.isSettingsSheetPresented = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                if model.selectedHost != nil {
                    Button {
                        isNewSessionSheetPresented = true
                    } label: {
                        Label("New Session", systemImage: "square.and.pencil")
                    }
                    .keyboardShortcut("n", modifiers: .command)
                }
            }
        }
        .sheet(isPresented: $isNewSessionSheetPresented) {
            if let host = model.selectedHost, let dash = model.dashboard(for: host) {
                IOSNewSessionSheet(model: model, host: host, dashboard: dash)
            }
        }
    }

    private func sessionsList(host: HostDescriptor, dashboard: RemoteHostDashboardStore) -> some View {
        let diag = model.remoteHosts.diagnosis(for: host.id)
        let filtered = filteredSessions(dashboard.sessions)
        let groups = IOSSessionGrouper.groups(filtered, by: groupingMode)

        return List {
            Section {
                IOSConnectionStatusBanner(diagnosis: diag) {
                    Task {
                        if let sup = model.remoteHosts.supervisor(for: host.id) {
                            await sup.start()
                            await sup.retryNow()
                        }
                        await dashboard.refreshAll()
                    }
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
            }

            Section {
                HStack(spacing: 8) {
                    Picker("Profile", selection: $selectedProfileFilter) {
                        ForEach(ProfileFilter.allCases) { f in
                            Text(verbatim: f.title).tag(f)
                        }
                    }
                    .pickerStyle(.segmented)

                    Menu {
                        Picker("Group by", selection: $groupingMode) {
                            ForEach(IOSSessionGroupingMode.allCases) { mode in
                                Label(mode.title, systemImage: mode.systemImage).tag(mode)
                            }
                        }
                    } label: {
                        Image(systemName: groupingMode.systemImage)
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 30, height: 28)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel(IOSL10n.string("Group sessions"))
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            }

            if let err = dashboard.lastError {
                Section {
                    Label(IOSL10n.localizeActionMessage(err), systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            if filtered.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label(
                            dashboard.isRefreshing ? IOSL10n.string("Loading Sessions…") : IOSL10n.string("No Sessions"),
                            systemImage: "bubble.left.and.bubble.right"
                        )
                    } description: {
                        Text("Tap the compose button to start a new interactive session on \(host.displayName).")
                    }
                    .listRowBackground(Color.clear)
                }
            } else {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.sessions) { session in
                            sessionButton(session, host: host, dashboard: dashboard)
                        }
                    } header: {
                        HStack(spacing: 6) {
                            if let icon = group.systemImage {
                                Image(systemName: icon)
                                    .font(.caption2.weight(.semibold))
                            }
                            Text(verbatim: group.title)
                            Spacer(minLength: 6)
                            Text(verbatim: "\(group.sessions.count)")
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
        .searchable(text: $searchText, prompt: "Filter sessions or folders")
        .refreshable {
            await dashboard.refreshAll()
        }
        .task(id: host.id) {
            await dashboard.refreshAll()
        }
    }

    private func filteredSessions(_ list: [RemoteUnifiedSessionSummary]) -> [RemoteUnifiedSessionSummary] {
        list.filter { item in
            switch selectedProfileFilter {
            case .all: break
            case .interactive: if item.profile != .interactive { return false }
            case .background: if item.profile != .background { return false }
            }
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if query.isEmpty { return true }
            return (item.title ?? "").localizedCaseInsensitiveContains(query)
                || (item.firstUserMessage ?? "").localizedCaseInsensitiveContains(query)
                || (item.workspacePreset ?? "").localizedCaseInsensitiveContains(query)
                || (item.branch ?? "").localizedCaseInsensitiveContains(query)
                || item.cwd.localizedCaseInsensitiveContains(query)
                || item.sessionId.localizedCaseInsensitiveContains(query)
        }
    }

    @ViewBuilder
    private func sessionButton(
        _ session: RemoteUnifiedSessionSummary,
        host: HostDescriptor,
        dashboard: RemoteHostDashboardStore
    ) -> some View {
        Button {
            model.openSession(session, on: host)
        } label: {
            sessionRow(session)
        }
        .tint(.primary)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                Task {
                    model.evictSessionController(hostID: host.id, sessionID: session.sessionId)
                    await dashboard.deleteSession(id: session.sessionId)
                }
            } label: {
                Label("Delete", systemImage: "trash")
            }
            if session.profile == .background {
                Button {
                    Task {
                        if let opened = try? await dashboard.takeoverSession(id: session.sessionId) {
                            model.evictSessionController(hostID: host.id, sessionID: session.sessionId)
                            model.activeSessionRoute = ActiveRemoteSessionRoute(
                                hostID: host.id,
                                sessionID: opened.sessionId,
                                cwd: opened.snapshot.cwd,
                                profile: opened.snapshot.profile,
                                title: session.resolvedTitle
                            )
                        }
                    }
                } label: {
                    Label("Take Over", systemImage: "hand.raised.fill")
                }
                .tint(.indigo)
            }
        }
    }

    private func sessionRow(_ item: RemoteUnifiedSessionSummary) -> some View {
        let resolvedTitle = item.resolvedTitle
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if item.isRunning {
                    ProgressView()
                        .controlSize(.mini)
                }
                Text(verbatim: resolvedTitle ?? IOSL10n.string("New Session"))
                    .font(.headline)
                    .foregroundStyle(resolvedTitle == nil ? .secondary : .primary)
                    .lineLimit(1)
                Spacer()
                Text(verbatim: IOSL10n.profileLabel(item.profile))
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        (item.profile == .interactive ? Color.blue : Color.purple).opacity(0.14),
                        in: Capsule()
                    )
                    .foregroundStyle(item.profile == .interactive ? .blue : .purple)
            }

            HStack(spacing: 6) {
                Label(item.projectDisplayName, systemImage: "folder")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if let branch = item.branch, !branch.isEmpty {
                    Text(verbatim: "·")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Label(branch, systemImage: "arrow.triangle.branch")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Text(verbatim: item.cwd)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)

            HStack(spacing: 10) {
                if item.pendingApprovals > 0 {
                    Label(IOSL10n.string("\(item.pendingApprovals) pending approval(s)"), systemImage: "exclamationmark.shield.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                if item.activeSubscribers > 0 {
                    Label("\(item.activeSubscribers)", systemImage: "person.2")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(Date(timeIntervalSince1970: Double(item.updatedAtMs) / 1000.0), style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }
}

struct IOSNewSessionSheet: View {
    @Bindable var model: IOSAppModel
    let host: HostDescriptor
    let dashboard: RemoteHostDashboardStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    @State private var selectedCwd: String = ""
    @State private var permissionMode: IOSPermissionMode = .default
    @State private var isCreating = false
    @State private var errorMessage: String?

    var body: some View {
        let _ = locale
        NavigationStack {
            Form {
                if !dashboard.projects.isEmpty {
                    Section("Workspace") {
                        Picker("Project", selection: $selectedCwd) {
                            ForEach(dashboard.projects) { project in
                                Text(verbatim: "\(project.name) (\(project.rootPath))").tag(project.rootPath)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                }

                Section("Working Directory") {
                    TextField(IOSL10n.string("/path/on/host"), text: $selectedCwd)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.footnote, design: .monospaced))
                }

                Section("Permission Mode") {
                    Picker("Mode", selection: $permissionMode) {
                        ForEach(IOSPermissionMode.popoverRiskOrder) { mode in
                            Text(verbatim: mode.title).tag(mode)
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(verbatim: errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("New Remote Session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isCreating ? IOSL10n.string("Starting…") : IOSL10n.string("Start")) {
                        Task { await create() }
                    }
                    .disabled(isCreating || selectedCwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if selectedCwd.isEmpty {
                    selectedCwd = dashboard.projects.first?.rootPath ?? ""
                }
            }
        }
    }

    private func create() async {
        isCreating = true
        errorMessage = nil
        defer { isCreating = false }
        do {
            try await model.createAndOpenSession(
                on: host,
                cwd: selectedCwd.trimmingCharacters(in: .whitespacesAndNewlines),
                permissionMode: permissionMode.rawValue
            )
            dismiss()
        } catch {
            errorMessage = IOSL10n.localizeError(error)
        }
    }
}

struct IOSConnectionStatusBanner: View {
    let diagnosis: ConnectionDiagnosis
    var onRetry: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        HStack(spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 9, height: 9)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(.caption.weight(.semibold))
                if let detail {
                    Text(verbatim: IOSL10n.localizeActionMessage(detail))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            if !diagnosis.isHealthy {
                Button("Retry", action: onRetry)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }
        }
    }

    private var statusColor: Color {
        switch diagnosis {
        case .live: return .green
        case .connecting, .probing, .reconnecting: return .orange
        case .authRevoked, .unreachable: return .red
        case .idle: return .secondary
        }
    }

    private var title: String {
        switch diagnosis {
        case .idle: return IOSL10n.string("Disconnected")
        case .connecting: return IOSL10n.string("Connecting to Host…")
        case .live(let url):
            let endpoint = url.host ?? url.absoluteString
            return IOSL10n.string("Connected · \(endpoint)")
        case .probing: return IOSL10n.string("Verifying Connection…")
        case .reconnecting(let attempt, _): return IOSL10n.string("Reconnecting (Attempt \(attempt))…")
        case .authRevoked: return IOSL10n.string("Device Revoked")
        case .unreachable: return IOSL10n.string("Host Unreachable")
        }
    }

    private var detail: String? {
        switch diagnosis {
        case .reconnecting(_, let reason): return reason
        case .authRevoked(let msg): return msg
        case .unreachable(_, let err): return err
        default: return nil
        }
    }
}
