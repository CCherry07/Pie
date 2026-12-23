//
//  BrowserDiagnosticsDrawer.swift
//  PiCode
//
//  Resizable bottom drawer inside `BrowserTabView` showing captured Console logs
//  and Fetch/XHR network activity on an opaque `AppTheme.background` surface,
//  with one-click forwarding of individual or failed entries to Main Chat or Sidecar.
//

import AppKit
import SwiftUI

struct BrowserDiagnosticsDrawer: View {
    enum SectionTab: String, CaseIterable, Identifiable {
        case console
        case network
        var id: String { rawValue }
    }

    @Bindable var tab: ManagedBrowserTab
    @Bindable var state: AppState

    @State private var heightAtDragStart: CGFloat?
    @State private var liveDragHeight: CGFloat?
    @State private var isHoveringHandle = false

    private static let minHeight: CGFloat = 120
    private static let maxHeight: CGFloat = 320

    var body: some View {
        VStack(spacing: 0) {
            resizeHandle
            BrowserDiagnosticsDrawerBody(tab: tab, state: state)
        }
        .frame(height: liveDragHeight ?? tab.diagnosticsDrawerHeight)
        .background(AppTheme.background)
        .onDisappear {
            if isHoveringHandle {
                isHoveringHandle = false
                NSCursor.pop()
            }
        }
    }

    // MARK: - Resize handle

    private var resizeHandle: some View {
        ZStack(alignment: .top) {
            Color.clear
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: 1)
        }
        .frame(height: 7)
        .contentShape(Rectangle())
        .onHover { inside in
            guard inside != isHoveringHandle else { return }
            isHoveringHandle = inside
            if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    let start = heightAtDragStart ?? tab.diagnosticsDrawerHeight
                    if heightAtDragStart == nil { heightAtDragStart = start }
                    let clamped = min(max(start - value.translation.height, Self.minHeight), Self.maxHeight)
                    if liveDragHeight != clamped {
                        liveDragHeight = clamped
                    }
                }
                .onEnded { value in
                    if let start = heightAtDragStart {
                        tab.diagnosticsDrawerHeight = min(max(start - value.translation.height, Self.minHeight), Self.maxHeight)
                    } else if let liveDragHeight {
                        tab.diagnosticsDrawerHeight = liveDragHeight
                    }
                    heightAtDragStart = nil
                    liveDragHeight = nil
                }
        )
    }
}

private struct BrowserDiagnosticsDrawerBody: View {
    typealias SectionTab = BrowserDiagnosticsDrawer.SectionTab

    @Bindable var tab: ManagedBrowserTab
    @Bindable var state: AppState

    @State private var activeSection: SectionTab = .console
    @State private var errorsOnly = false
    @State private var filterText = ""
    @State private var cachedReversedConsole: [BrowserConsoleEntry] = []
    @State private var cachedReversedNetwork: [BrowserNetworkEntry] = []

    private var filterKey: String {
        "\(tab.id.uuidString)::\(tab.diagnosticsRevision)::\(activeSection.rawValue)::\(errorsOnly)::\(filterText)"
    }

    private func rebuildFilteredLists() {
        let needle = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch activeSection {
        case .console:
            cachedReversedConsole = tab.consoleLogs.reversed().filter { entry in
                if errorsOnly && entry.level != .error && entry.level != .warn { return false }
                if !needle.isEmpty {
                    if entry.message.lowercased().contains(needle) { return true }
                    if let stack = entry.stack, stack.lowercased().contains(needle) { return true }
                    if let url = entry.sourceURL, url.lowercased().contains(needle) { return true }
                    return false
                }
                return true
            }
        case .network:
            cachedReversedNetwork = tab.networkEntries.reversed().filter { entry in
                if errorsOnly && !entry.isFailure { return false }
                if !needle.isEmpty {
                    if entry.url.lowercased().contains(needle) { return true }
                    if entry.method.lowercased().contains(needle) { return true }
                    if let err = entry.errorText, err.lowercased().contains(needle) { return true }
                    if let status = entry.status, String(status).contains(needle) { return true }
                    return false
                }
                return true
            }
        }
    }

    private var hasAnyErrors: Bool {
        tab.errorCount > 0
    }

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        VStack(spacing: 0) {
            headerBar
            Rectangle()
                .fill(AppTheme.cardStroke.opacity(0.6))
                .frame(height: 0.5)
            contentList
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: filterKey) {
            rebuildFilteredLists()
        }
    }

    // MARK: - Header bar

    private var headerBar: some View {
        HStack(spacing: 8) {
            Picker("Diagnostics section", selection: $activeSection) {
                Text("Console (\(tab.consoleLogs.count))").tag(SectionTab.console)
                Text("Network (\(tab.networkEntries.count))").tag(SectionTab.network)
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .labelsHidden()
            .fixedSize(horizontal: true, vertical: false)

            Button {
                errorsOnly.toggle()
            } label: {
                HStack(spacing: 4) {
                    HugeIcon(name: "alert-01", size: 11)
                    Text("Errors")
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(errorsOnly ? Color.red : Color.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    (errorsOnly ? Color.red.opacity(0.14) : AppTheme.sidebarRowHighlight.opacity(0.6)),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .help("Show only errors and warnings")

            HStack(spacing: 4) {
                HugeIcon(name: "search-01", size: 10.5)
                    .foregroundStyle(.tertiary)
                TextField(L10n.string("Filter"), text: $filterText)
                    .textFieldStyle(.plain)
                    .font(.caption)
                    .frame(width: 110)
            }
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(AppTheme.cardStroke.opacity(0.7), lineWidth: 0.5)
            )

            Spacer(minLength: 4)

            if hasAnyErrors {
                Menu {
                    Button("Send Errors to Main") {
                        sendErrorBundle(to: .main)
                    }
                    Button("Ask Sidecar About Errors") {
                        sendErrorBundle(to: .sidecar)
                    }
                } label: {
                    HStack(spacing: 4) {
                        HugeIcon(name: "message-add-01", size: 11)
                        Text("Send Errors")
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(AppTheme.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(AppTheme.accent.opacity(0.12), in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Send captured browser errors to Main Chat or Sidecar")
            }

            Button {
                tab.clearDiagnostics()
            } label: {
                HugeIcon(name: "delete-01", size: 12)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Clear captured logs")
            .accessibilityLabel("Clear captured logs")

            Button {
                tab.isDiagnosticsDrawerVisible = false
            } label: {
                HugeIcon(name: "cancel-circle", size: 12)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Hide Diagnostics Drawer")
            .accessibilityLabel("Hide Diagnostics Drawer")
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(AppTheme.background)
    }

    // MARK: - List content

    @ViewBuilder
    private var contentList: some View {
        switch activeSection {
        case .console:
            if cachedReversedConsole.isEmpty {
                emptyRow(message: tab.consoleLogs.isEmpty
                         ? L10n.string("No console messages captured yet.")
                         : L10n.string("No console messages match the current filter."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(cachedReversedConsole) { entry in
                            ConsoleEntryRow(
                                entry: entry,
                                onSendMain: {
                                    let md = BrowserContextFormatter.formatConsoleEntries([entry], pageURL: tab.currentURL?.absoluteString)
                                    Task { await state.sendBrowserDiagnostics(tabID: tab.id, markdown: md, to: .main) }
                                },
                                onAskSidecar: {
                                    let md = BrowserContextFormatter.formatConsoleEntries([entry], pageURL: tab.currentURL?.absoluteString)
                                    Task { await state.sendBrowserDiagnostics(tabID: tab.id, markdown: md, to: .sidecar) }
                                },
                                onCopy: {
                                    let text = entry.stack.map { "\(entry.message)\n\($0)" } ?? entry.message
                                    state.copyToPasteboard(text)
                                }
                            )
                            Rectangle()
                                .fill(AppTheme.cardStroke.opacity(0.45))
                                .frame(height: 0.5)
                        }
                    }
                }
            }

        case .network:
            if cachedReversedNetwork.isEmpty {
                emptyRow(message: tab.networkEntries.isEmpty
                         ? L10n.string("No fetch or XHR requests captured yet.")
                         : L10n.string("No network requests match the current filter."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(cachedReversedNetwork) { entry in
                            NetworkEntryRow(
                                entry: entry,
                                onSendMain: {
                                    let md = BrowserContextFormatter.formatNetworkEntries([entry], pageURL: tab.currentURL?.absoluteString)
                                    Task { await state.sendBrowserDiagnostics(tabID: tab.id, markdown: md, to: .main) }
                                },
                                onAskSidecar: {
                                    let md = BrowserContextFormatter.formatNetworkEntries([entry], pageURL: tab.currentURL?.absoluteString)
                                    Task { await state.sendBrowserDiagnostics(tabID: tab.id, markdown: md, to: .sidecar) }
                                },
                                onCopy: {
                                    state.copyToPasteboard("\(entry.method) \(entry.status.map(String.init) ?? "FAILED") \(entry.url)")
                                }
                            )
                            Rectangle()
                                .fill(AppTheme.cardStroke.opacity(0.45))
                                .frame(height: 0.5)
                        }
                    }
                }
            }
        }
    }

    private func emptyRow(message: String) -> some View {
        Text(verbatim: message)
            .font(.caption)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sendErrorBundle(to target: AnnotationRouteTarget) {
        let consoleErrors = tab.consoleLogs.filter { $0.level == .error }
        let networkErrors = tab.networkEntries.filter(\.isFailure)
        var sections: [String] = []
        if !consoleErrors.isEmpty {
            sections.append(BrowserContextFormatter.formatConsoleEntries(consoleErrors, pageURL: tab.currentURL?.absoluteString))
        }
        if !networkErrors.isEmpty {
            sections.append(BrowserContextFormatter.formatNetworkEntries(networkErrors, pageURL: tab.currentURL?.absoluteString))
        }
        let payload = sections.joined(separator: "\n\n")
        guard !payload.isEmpty else { return }
        Task { await state.sendBrowserDiagnostics(tabID: tab.id, markdown: payload, to: target) }
    }
}

private struct ConsoleEntryRow: View {
    var entry: BrowserConsoleEntry
    var onSendMain: () -> Void
    var onAskSidecar: () -> Void
    var onCopy: () -> Void

    @State private var isHovering = false

    private var tint: Color {
        switch entry.level {
        case .error: return .red
        case .warn: return .orange
        case .info: return AppTheme.accent
        case .log: return .secondary
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(verbatim: entry.level.rawValue.uppercased())
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(tint)
                .frame(width: 40, alignment: .leading)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: entry.message)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(entry.level == .error ? Color.red : Color.primary)
                    .lineLimit(3)
                    .textSelection(.enabled)
                if let stack = entry.stack, !stack.isEmpty {
                    Text(verbatim: stack)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isHovering {
                HStack(spacing: 4) {
                    rowActionButton(icon: "message-01", help: "Send to Main", action: onSendMain)
                    rowActionButton(icon: "message-multiple-01", help: "Ask Sidecar", action: onAskSidecar)
                    rowActionButton(icon: "copy-01", help: "Copy", action: onCopy)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(entry.level == .error ? Color.red.opacity(0.05) : Color.clear)
        .onHover { isHovering = $0 }
    }

    private func rowActionButton(icon: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HugeIcon(name: icon, size: 11)
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct NetworkEntryRow: View {
    var entry: BrowserNetworkEntry
    var onSendMain: () -> Void
    var onAskSidecar: () -> Void
    var onCopy: () -> Void

    @State private var isHovering = false

    private var statusColor: Color {
        if entry.isFailure { return .red }
        if let status = entry.status, (300..<400).contains(status) { return .orange }
        return AppTheme.diffAddedAccent
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: entry.method)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .leading)

            Text(verbatim: entry.status.map(String.init) ?? "ERR")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(statusColor)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(statusColor.opacity(0.12), in: Capsule())

            Text(verbatim: entry.url)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let duration = entry.durationMs {
                Text(verbatim: "\(duration)ms")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }

            if isHovering {
                HStack(spacing: 4) {
                    rowActionButton(icon: "message-01", help: "Send to Main", action: onSendMain)
                    rowActionButton(icon: "message-multiple-01", help: "Ask Sidecar", action: onAskSidecar)
                    rowActionButton(icon: "copy-01", help: "Copy", action: onCopy)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(entry.isFailure ? Color.red.opacity(0.05) : Color.clear)
        .onHover { isHovering = $0 }
    }

    private func rowActionButton(icon: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HugeIcon(name: icon, size: 11)
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
