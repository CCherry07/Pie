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
    @State private var searchText = ""
    @State private var selectedProfileFilter: ProfileFilter = .all
    @State private var isNewSessionSheetPresented = false

    enum ProfileFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case interactive = "Interactive"
        case background = "Background"
        var id: String { rawValue }
    }

    var body: some View {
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
        .navigationTitle(model.selectedHost?.displayName ?? "Sessions")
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
            ToolbarItem(placement: .primaryAction) {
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
                Picker("Profile", selection: $selectedProfileFilter) {
                    ForEach(ProfileFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            }

            if let err = dashboard.lastError {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            if filtered.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label(
                            dashboard.isRefreshing ? "Loading Sessions…" : "No Sessions",
                            systemImage: "bubble.left.and.bubble.right"
                        )
                    } description: {
                        Text("Tap the compose button to start a new interactive session on \(host.displayName).")
                    }
                    .listRowBackground(Color.clear)
                }
            } else {
                Section("Sessions (\(filtered.count))") {
                    ForEach(filtered) { session in
                        Button {
                            model.openSession(session, on: host)
                        } label: {
                            sessionRow(session)
                        }
                        .tint(.primary)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                Task { await dashboard.deleteSession(id: session.sessionId) }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            if session.profile == .background {
                                Button {
                                    Task {
                                        if let opened = try? await dashboard.takeoverSession(id: session.sessionId) {
                                            model.activeSessionRoute = ActiveRemoteSessionRoute(
                                                hostID: host.id,
                                                sessionID: opened.sessionId,
                                                cwd: opened.snapshot.cwd,
                                                profile: opened.snapshot.profile,
                                                title: session.workspacePreset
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
            return (item.workspacePreset ?? "").localizedCaseInsensitiveContains(query)
                || (item.branch ?? "").localizedCaseInsensitiveContains(query)
                || item.cwd.localizedCaseInsensitiveContains(query)
                || item.sessionId.localizedCaseInsensitiveContains(query)
        }
    }

    private func sessionRow(_ item: RemoteUnifiedSessionSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if item.isRunning {
                    ProgressView()
                        .controlSize(.mini)
                }
                Text(item.workspacePreset?.isEmpty == false ? item.workspacePreset! : URL(fileURLWithPath: item.cwd).lastPathComponent)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Text(item.profile == .interactive ? "Interactive" : "Daemon")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        (item.profile == .interactive ? Color.blue : Color.purple).opacity(0.14),
                        in: Capsule()
                    )
                    .foregroundStyle(item.profile == .interactive ? .blue : .purple)
            }

            Text(item.cwd)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            HStack(spacing: 10) {
                if item.pendingApprovals > 0 {
                    Label("\(item.pendingApprovals) approval", systemImage: "exclamationmark.shield.fill")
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

    @State private var selectedCwd: String = ""
    @State private var permissionMode: String = "default"
    @State private var isCreating = false
    @State private var errorMessage: String?

    private let permissionModes = ["default", "accept-edits", "auto", "plan", "dont-ask"]

    var body: some View {
        NavigationStack {
            Form {
                if !dashboard.projects.isEmpty {
                    Section("Workspace") {
                        Picker("Project", selection: $selectedCwd) {
                            ForEach(dashboard.projects) { project in
                                Text("\(project.name) (\(project.rootPath))").tag(project.rootPath)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                }

                Section("Working Directory") {
                    TextField("/path/on/host", text: $selectedCwd)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.footnote, design: .monospaced))
                }

                Section("Permission Mode") {
                    Picker("Mode", selection: $permissionMode) {
                        ForEach(permissionModes, id: \.self) { m in
                            Text(m).tag(m)
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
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
                    Button(isCreating ? "Starting…" : "Start") {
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
                permissionMode: permissionMode
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct IOSConnectionStatusBanner: View {
    let diagnosis: ConnectionDiagnosis
    var onRetry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 9, height: 9)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.semibold))
                if let detail {
                    Text(detail)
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
        case .idle: return "Disconnected"
        case .connecting: return "Connecting to Host…"
        case .live(let url): return "Connected · \(url.host ?? url.absoluteString)"
        case .probing: return "Verifying Connection…"
        case .reconnecting(let attempt, _): return "Reconnecting (Attempt \(attempt))…"
        case .authRevoked: return "Device Revoked"
        case .unreachable: return "Host Unreachable"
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
