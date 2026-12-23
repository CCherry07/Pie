//
//  IOSRootView.swift
//  PiCodeIOS
//
//  Adaptive iPhone (TabView) and iPad (NavigationSplitView) root container.
//

import PieCore
import SwiftUI

enum IOSRootTab: Hashable {
    case sessions
    case approvals
    case hosts
}

struct IOSRootView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.locale) private var locale
    @Bindable var model: IOSAppModel
    @State private var selectedTab: IOSRootTab = .sessions
    @State private var iPadSidebarMode: IOSRootTab = .sessions

    var body: some View {
        let _ = locale
        Group {
            if horizontalSizeClass == .regular {
                iPadLayout
            } else {
                iPhoneLayout
            }
        }
        .sheet(isPresented: $model.isPairSheetPresented) {
            IOSPairHostSheet(model: model, prefilledURI: model.pendingPairingURI) { pairedHost in
                model.selectedHostID = pairedHost.id
                model.pendingPairingURI = nil
                Task {
                    await model.dashboard(for: pairedHost)?.refreshAll()
                }
            }
            .environment(\.locale, model.effectiveLocale)
            .preferredColorScheme(model.resolvedColorScheme)
        }
        .sheet(isPresented: $model.isSettingsSheetPresented) {
            IOSSettingsSheet(model: model)
                .environment(\.locale, model.effectiveLocale)
                .preferredColorScheme(model.resolvedColorScheme)
        }
    }

    // MARK: - iPhone Layout (Compact)

    private var iPhoneLayout: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                IOSSessionsView(model: model)
                    .navigationDestination(item: $model.activeSessionRoute) { route in
                        conversationDestination(for: route)
                            .toolbarVisibility(.hidden, for: .tabBar)
                    }
            }
            .tabItem {
                Label("Sessions", systemImage: "bubble.left.and.bubble.right")
            }
            .tag(IOSRootTab.sessions)

            NavigationStack {
                IOSApprovalsView(model: model)
            }
            .tabItem {
                Label("Approvals", systemImage: "checkmark.shield")
            }
            .badge(model.totalPendingApprovals)
            .tag(IOSRootTab.approvals)

            NavigationStack {
                IOSHostsView(model: model)
            }
            .tabItem {
                Label("Hosts", systemImage: "server.rack")
            }
            .tag(IOSRootTab.hosts)
        }
    }

    // MARK: - iPad Layout (Regular)

    private var iPadLayout: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                Picker("Section", selection: $iPadSidebarMode) {
                    Text("Sessions").tag(IOSRootTab.sessions)
                    Text(
                        model.totalPendingApprovals > 0
                            ? IOSL10n.string("Approvals (\(model.totalPendingApprovals))")
                            : IOSL10n.string("Approvals")
                    ).tag(IOSRootTab.approvals)
                    Text("Hosts").tag(IOSRootTab.hosts)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                switch iPadSidebarMode {
                case .sessions:
                    IOSSessionsView(model: model)
                case .approvals:
                    IOSApprovalsView(model: model)
                case .hosts:
                    IOSHostsView(model: model)
                }
            }
            .navigationSplitViewColumnWidth(min: 300, ideal: 340, max: 420)
        } detail: {
            NavigationStack {
                if let route = model.activeSessionRoute {
                    conversationDestination(for: route)
                } else {
                    ContentUnavailableView {
                        Label("Select a Session", systemImage: "bubble.left.and.bubble.right")
                    } description: {
                        if model.remoteHosts.hosts.isEmpty {
                            Text("Pair a Mac or Linux host running pi-daemon to start coding from iPad.")
                        } else {
                            Text("Choose an interactive or background session from the sidebar, or start a new one.")
                        }
                    } actions: {
                        if model.remoteHosts.hosts.isEmpty {
                            Button("Pair Remote Host") {
                                model.isPairSheetPresented = true
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func conversationDestination(for route: ActiveRemoteSessionRoute) -> some View {
        if let host = model.remoteHosts.hosts.first(where: { $0.id == route.hostID }),
           let controller = model.sessionController(for: route) {
            IOSConversationView(
                model: model,
                host: host,
                controller: controller,
                routeTitle: route.title,
                dashboard: model.dashboard(for: host)
            )
            .id(route.id)
        } else {
            ContentUnavailableView(
                "Host Unavailable",
                systemImage: "wifi.exclamationmark",
                description: Text("This paired host is no longer available.")
            )
        }
    }
}
