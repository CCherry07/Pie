//
//  SidebarRemoteHostsGroup.swift
//  PiCode
//
//  Isolated collapsible "Remote Hosts" section for the main macOS sidebar.
//  Renders only when at least one external remote computer is paired, letting
//  users browse and jump directly into remote workspaces and sessions without
//  opening Settings.
//

import PieCore
import SwiftUI

struct SidebarRemoteHostsGroup: View {
    @Bindable var state: AppState
    @AppStorage("sidebar.remoteHostsCollapsed") private var isCollapsed = false
    @State private var expandedHostIDs: Set<String> = []
    @State private var isAddHovering = false
    @State private var isRefreshHovering = false

    private var externalHosts: [HostDescriptor] {
        state.externalRemoteHosts
    }

    var body: some View {
        if !externalHosts.isEmpty {
            sectionHeader
            if !isCollapsed {
                ForEach(externalHosts) { host in
                    SidebarRemoteHostRow(
                        state: state,
                        host: host,
                        isExpanded: expandedHostIDs.contains(host.id),
                        onToggleExpand: { toggleExpand(host) }
                    )
                    if expandedHostIDs.contains(host.id) {
                        remoteSessionsList(for: host)
                    }
                }
            }
        }
    }

    private var sectionHeader: some View {
        HStack(spacing: 2) {
            Button {
                isCollapsed.toggle()
            } label: {
                HStack(spacing: 4) {
                    Text(L10n.string("Remote Hosts"))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .regular))
                        .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                }
                .font(SidebarStyle.rowFont)
                .foregroundStyle(.secondary)
                .opacity(0.90)
                .padding(.trailing, 4)
                .frame(minHeight: 22, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .accessibilityAddTraits(.isHeader)
            .help(isCollapsed ? "Show Remote Hosts" : "Hide Remote Hosts")

            Spacer(minLength: 0)

            Button {
                state.openRemoteHostsSettings(section: .remoteHosts)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(isAddHovering ? Color.primary : Color.secondary)
                    .frame(width: SidebarStyle.topBarButtonSize, height: SidebarStyle.topBarButtonSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isAddHovering = $0 }
            .pointerStyle(.link)
            .help(L10n.string("Add Remote Host…"))

            Button {
                Task {
                    await state.remoteCatalog.refreshAll(
                        hosts: externalHosts,
                        remoteHosts: state.remoteHosts
                    )
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(isRefreshHovering ? Color.primary : Color.secondary)
                    .frame(width: SidebarStyle.topBarButtonSize, height: SidebarStyle.topBarButtonSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isRefreshHovering = $0 }
            .pointerStyle(.link)
            .help(L10n.string("Refresh remote hosts"))
        }
        .padding(.leading, SidebarStyle.trafficLightColumn)
        .padding(.trailing, SidebarStyle.rowHighlightInset + SidebarStyle.rowTrailingActionInset)
        .padding(.top, SidebarStyle.sectionLabelTopPadding)
        .padding(.bottom, SidebarStyle.sectionLabelBottomPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func toggleExpand(_ host: HostDescriptor) {
        if expandedHostIDs.contains(host.id) {
            expandedHostIDs.remove(host.id)
        } else {
            expandedHostIDs.insert(host.id)
            if state.remoteCatalog.sessions(for: host.id).isEmpty &&
               state.remoteCatalog.projects(for: host.id).isEmpty {
                Task {
                    await state.remoteCatalog.refresh(host: host, remoteHosts: state.remoteHosts)
                }
            }
        }
    }

    @ViewBuilder
    private func remoteSessionsList(for host: HostDescriptor) -> some View {
        let sessions = state.remoteCatalog.sessions(for: host.id)
        let projects = state.remoteCatalog.projects(for: host.id)
        let error = state.remoteCatalog.error(for: host.id)

        if state.remoteCatalog.isLoading(host.id) && sessions.isEmpty {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(L10n.string("Loading sessions…"))
                    .font(SidebarStyle.captionFont)
                    .foregroundStyle(.tertiary)
            }
            .padding(.leading, SidebarStyle.trafficLightColumn + SidebarStyle.titleIndent)
            .padding(.trailing, SidebarStyle.trafficLightColumn)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if let error, sessions.isEmpty {
            Text(error)
                .font(SidebarStyle.captionFont)
                .foregroundStyle(.orange)
                .lineLimit(2)
                .padding(.leading, SidebarStyle.trafficLightColumn + SidebarStyle.titleIndent)
                .padding(.trailing, SidebarStyle.trafficLightColumn)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if !sessions.isEmpty {
            ForEach(sessions.prefix(8)) { session in
                SidebarRemoteSessionRow(
                    state: state,
                    host: host,
                    session: session,
                    isSelected: state.selectedSessionKey == "remote:\(host.id):\(session.sessionId)"
                )
            }
        } else if !projects.isEmpty {
            ForEach(projects.prefix(5)) { project in
                SidebarRemoteWorkspaceRow(state: state, host: host, project: project)
            }
        } else {
            Text(L10n.string("No sessions yet"))
                .font(SidebarStyle.rowFont)
                .foregroundStyle(.tertiary)
                .padding(.leading, SidebarStyle.trafficLightColumn + SidebarStyle.titleIndent)
                .padding(.trailing, SidebarStyle.trafficLightColumn)
                .frame(maxWidth: .infinity, minHeight: SidebarStyle.rowPillHeight, alignment: .leading)
                .padding(.vertical, SidebarStyle.rowPillVerticalInset)
        }
    }
}

private struct SidebarRemoteHostRow: View {
    @Bindable var state: AppState
    let host: HostDescriptor
    let isExpanded: Bool
    let onToggleExpand: () -> Void

    @State private var isHovering = false
    @State private var showingApprovalsPopover = false

    var body: some View {
        let diag = state.remoteHosts.diagnosis(for: host.id)
        let projects = state.remoteCatalog.projects(for: host.id)
        let approvals = state.remoteCatalog.approvals(for: host.id)

        HStack(spacing: 4) {
            Button(action: onToggleExpand) {
                HStack(spacing: SidebarStyle.iconTextSpacing) {
                    Image(systemName: RemoteUIStyle.hostSymbol(os: host.os))
                        .font(.system(size: SidebarStyle.projectIconSize + 1, weight: .regular))
                        .foregroundStyle(.secondary)
                        .frame(
                            width: SidebarStyle.projectIconSize,
                            height: SidebarStyle.projectIconSize,
                            alignment: .leading
                        )

                    Text(host.displayName)
                        .font(SidebarStyle.rowFont)
                        .foregroundStyle(.primary.opacity(SidebarStyle.rowTextOpacity))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Circle()
                        .fill(RemoteUIStyle.statusColor(for: diag))
                        .frame(width: 6, height: 6)

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !approvals.isEmpty {
                Button {
                    showingApprovalsPopover = true
                } label: {
                    Text("\(approvals.count)")
                        .font(SidebarStyle.captionFont)
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help(L10n.string("\(approvals.count) pending approval(s)"))
                .popover(isPresented: $showingApprovalsPopover, arrowEdge: .trailing) {
                    RemoteApprovalsPopoverView(state: state, host: host)
                }
            }
        }
        .sidebarRowHitArea(
            trailing: (isHovering && !projects.isEmpty)
                ? SidebarStyle.topBarButtonSize + SidebarStyle.rowTrailingActionInset
                : SidebarStyle.rowContentTrailing
        )
        .overlay(alignment: .trailing) {
            if isHovering && !projects.isEmpty {
                Menu {
                    ForEach(projects.prefix(10)) { project in
                        Button(project.name) {
                            Task {
                                do {
                                    try await state.createAndOpenRemoteSession(
                                        host: host,
                                        cwd: project.rootPath
                                    )
                                } catch {
                                    state.showToast(error.localizedDescription)
                                }
                            }
                        }
                    }
                } label: {
                    Text(Image(systemName: "plus"))
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(.secondary)
                        .frame(width: SidebarStyle.topBarButtonSize, height: SidebarStyle.rowPillHeight)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .pointerStyle(.link)
                .help(L10n.string("New session on \(host.displayName)"))
                .padding(.trailing, SidebarStyle.rowTrailingActionInset)
            }
        }
        .sidebarRow(fill: isHovering ? SidebarStyle.rowHighlightFill : .clear)
        .onHover { isHovering = $0 }
        .contextMenu {
            Button(L10n.string("Refresh")) {
                Task { await state.remoteCatalog.refresh(host: host, remoteHosts: state.remoteHosts) }
            }
            Button(L10n.string("Reconnect")) {
                Task {
                    if let sup = state.remoteHosts.supervisor(for: host.id) {
                        await sup.start()
                        await sup.retryNow()
                    }
                    await state.remoteCatalog.refresh(host: host, remoteHosts: state.remoteHosts)
                }
            }
            Divider()
            Button(L10n.string("Manage in Settings…")) {
                state.openRemoteHostsSettings(section: .remoteHosts)
            }
            Button(L10n.string("Unpair"), role: .destructive) {
                Task { await state.unpairRemoteHost(host) }
            }
        }
        .sidebarRowOuterPadding()
    }
}

private struct SidebarRemoteSessionRow: View {
    @Bindable var state: AppState
    let host: HostDescriptor
    let session: RemoteUnifiedSessionSummary
    let isSelected: Bool

    @State private var isHovering = false
    @State private var pendingDeleteConfirmation = false

    private var canWriteHost: Bool {
        host.scopes.contains(.sessionWrite)
    }

    var body: some View {
        Button {
            Task {
                await state.openRemoteSession(
                    host: host,
                    sessionID: session.sessionId,
                    cwd: session.cwd,
                    initialProfile: session.profile
                )
            }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(session.isRunning ? Color.green : Color.secondary.opacity(0.35))
                    .frame(width: 5, height: 5)
                Text(session.resolvedTitle ?? session.projectDisplayName)
                    .font(SidebarStyle.rowFont)
                    .foregroundStyle(.primary.opacity(SidebarStyle.rowTextOpacity))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if session.resolvedTitle != nil {
                    Text(session.projectDisplayName)
                        .font(SidebarStyle.captionFont)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .sidebarRowHitArea(leading: SidebarStyle.rowContentLeading + SidebarStyle.titleIndent)
        }
        .buttonStyle(.plain)
        .sidebarRow(fill: (isSelected || isHovering) ? SidebarStyle.rowHighlightFill : .clear)
        .onHover { isHovering = $0 }
        .contextMenu {
            if session.profile == .background && canWriteHost {
                Button(L10n.string("Take Over as Interactive")) {
                    Task {
                        await state.takeoverAndOpenRemoteSession(host: host, session: session)
                    }
                }
                Divider()
            }
            if canWriteHost {
                Button(L10n.string("Delete Session…"), role: .destructive) {
                    if state.preferences.confirmBeforeDeletingSessions {
                        pendingDeleteConfirmation = true
                    } else {
                        Task {
                            await state.deleteRemoteSession(host: host, session: session)
                        }
                    }
                }
            }
        }
        .alert(
            L10n.string("Delete Remote Session?"),
            isPresented: $pendingDeleteConfirmation
        ) {
            Button(L10n.string("Delete"), role: .destructive) {
                Task {
                    await state.deleteRemoteSession(host: host, session: session)
                }
            }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.string("This permanently removes the session from \(host.displayName)."))
        }
        .sidebarRowOuterPadding()
    }
}

private struct SidebarRemoteWorkspaceRow: View {
    @Bindable var state: AppState
    let host: HostDescriptor
    let project: RemoteProjectSummary

    @State private var isHovering = false

    var body: some View {
        Button {
            Task {
                do {
                    try await state.createAndOpenRemoteSession(host: host, cwd: project.rootPath)
                } catch {
                    state.showToast(error.localizedDescription)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(.tertiary)
                Text(project.name)
                    .font(SidebarStyle.rowFont)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .sidebarRowHitArea(leading: SidebarStyle.rowContentLeading + SidebarStyle.titleIndent)
        }
        .buttonStyle(.plain)
        .sidebarRow(fill: isHovering ? SidebarStyle.rowHighlightFill : .clear)
        .onHover { isHovering = $0 }
        .help(project.rootPath)
        .sidebarRowOuterPadding()
    }
}
