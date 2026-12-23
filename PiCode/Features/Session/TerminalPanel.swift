//
//  TerminalPanel.swift
//  PiCode
//
//  Shared dual-mode terminal surface (`Shell` PTY + `Pi bash`) and the resizable
//  bottom `TerminalPanel` hosted beneath the conversation.
//

import AppKit
import SwiftUI

/// Active surface inside a dual-mode terminal (`TerminalPanel` or `InspectorTerminalTabView`).
enum TerminalPanelMode: String, CaseIterable, Identifiable {
    case shell
    case piBash

    var id: String { rawValue }
}

// MARK: - Shared Dual-Mode Terminal Building Blocks

/// Shared dev-server URL preview pill (single button for 1 URL, dropdown menu for 2+).
struct DetectedDevServerPreviewChip: View {
    var urls: [URL]
    var onOpen: (URL) -> Void

    var body: some View {
        if urls.count == 1, let onlyURL = urls.first {
            Button {
                onOpen(onlyURL)
            } label: {
                chipLabel(LocalDevURLDetector.compactLabel(for: onlyURL))
            }
            .buttonStyle(.plain)
            .help("Preview \(onlyURL.absoluteString) in Browser panel")
        } else if urls.count > 1, let latest = urls.first {
            Menu {
                ForEach(urls, id: \.absoluteString) { url in
                    Button {
                        onOpen(url)
                    } label: {
                        Label(verbatim: url.absoluteString, huge: "globe")
                    }
                }
            } label: {
                chipLabel("\(LocalDevURLDetector.compactLabel(for: latest)) +\(urls.count - 1)")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Preview detected local dev servers in Browser panel")
        }
    }

    private func chipLabel(_ text: String) -> some View {
        HStack(spacing: 4) {
            HugeIcon(name: "globe", size: 11)
            Text(verbatim: text)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
        }
        .foregroundStyle(AppTheme.accent)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(AppTheme.accent.opacity(0.12), in: Capsule())
        .overlay(
            Capsule()
                .stroke(AppTheme.accent.opacity(0.28), lineWidth: 0.5)
        )
    }
}

/// Shared body rendering either the interactive login-shell PTY (with exit banner)
/// or Pi's integrated `bash` tool history (`TerminalPane`).
struct DualModeTerminalBody: View {
    @Bindable var state: AppState
    var controller: PiSessionController
    var mode: TerminalPanelMode
    var sessionKey: String
    var autoFocusOnMount: Bool
    var focusToken: Int
    var triggerOrigin: SidecarTriggerOrigin = .mainSession
    var showsLoadingSpinnerWhenStarting: Bool = false
    var usesPillRestartButton: Bool = false
    var onRestartShell: () -> Void
    var onToggleTerminal: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    static func activeWorkingDirectory(
        mode: TerminalPanelMode,
        ptySession: ManagedPTYSession?,
        projectPath: String
    ) -> String {
        if mode == .shell,
           let reported = ptySession?.currentDirectory,
           !reported.isEmpty {
            return reported
        }
        return projectPath
    }

    static func shellSubtitle(
        ptySession: ManagedPTYSession?,
        workingDirectory: String
    ) -> String {
        if let title = ptySession?.title.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty {
            return title
        }
        return workingDirectory.abbreviatingHomeDirectory
    }

    static func isPiBashRunning(in controller: PiSessionController) -> Bool {
        controller.items.contains { $0.toolName == "bash" && !$0.toolStatus.isTerminal }
    }

    var body: some View {
        let _ = state.preferences.appearanceRevision
        switch mode {
        case .shell:
            if let session = state.terminalSessions.existingSession(for: sessionKey) {
                VStack(spacing: 0) {
                    PTYTerminalView(
                        session: session,
                        colorScheme: colorScheme,
                        autoFocusOnMount: autoFocusOnMount,
                        focusToken: focusToken,
                        annotationRegistry: state.annotationSurfaces,
                        triggerOrigin: triggerOrigin,
                        onSelectionAction: { target, snapshot in
                            if let target {
                                Task { await state.sendSelection(snapshot, note: nil, to: target) }
                            } else {
                                state.presentQuickAnnotation(for: snapshot)
                            }
                        },
                        onToggleTerminal: onToggleTerminal
                    )
                    .id(session.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if session.hasExited {
                        exitedBanner(session: session)
                    }
                }
            } else if showsLoadingSpinnerWhenStarting {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                AppTheme.background
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

        case .piBash:
            TerminalPane(controller: controller)
        }
    }

    private func exitedBanner(session: ManagedPTYSession) -> some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(AppTheme.cardStroke)
                .frame(height: 1)
            HStack(spacing: 8) {
                HugeIcon(name: "alert-01", size: 12)
                    .foregroundStyle(session.exitCode == 0 ? Color.secondary : Color.orange)
                if let code = session.exitCode {
                    Text("Shell exited (code \(Int(code)))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text("Shell exited")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if usesPillRestartButton {
                    Button("Restart", action: onRestartShell)
                        .buttonStyle(.settingsPill)
                } else {
                    Button("Restart", action: onRestartShell)
                        .buttonStyle(.borderless)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.accent)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(AppTheme.elevated)
        }
    }
}

// MARK: - Bottom Resizable Terminal Panel

/// The resizable terminal panel under the conversation.
/// Isolates live drag height in an outer shell so dragging the top splitter
/// never re-evaluates `topBar`, `DualModeTerminalBody`, or `PTYTerminalView.updateNSView`
/// on every pixel.
struct TerminalPanel: View {
    @Bindable var state: AppState
    var controller: PiSessionController

    private static let minHeight: CGFloat = 120
    private static let maxHeight: CGFloat = 420

    @State private var heightAtDragStart: CGFloat?
    @State private var liveDragHeight: CGFloat?
    @State private var isHoveringHandle = false

    var body: some View {
        let _ = state.preferences.appearanceRevision
        VStack(spacing: 0) {
            resizeHandle
            TerminalPanelContent(state: state, controller: controller)
        }
        .frame(height: liveDragHeight ?? state.terminalHeight)
        .background(AppTheme.background)
        .onDisappear {
            if isHoveringHandle {
                isHoveringHandle = false
                NSCursor.pop()
            }
        }
    }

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
                    let start = heightAtDragStart ?? state.terminalHeight
                    if heightAtDragStart == nil { heightAtDragStart = start }
                    let clamped = Self.clamp(start - value.translation.height)
                    if liveDragHeight != clamped {
                        liveDragHeight = clamped
                    }
                }
                .onEnded { value in
                    if let start = heightAtDragStart {
                        state.terminalHeight = Self.clamp(start - value.translation.height)
                    } else if let liveDragHeight {
                        state.terminalHeight = liveDragHeight
                    }
                    heightAtDragStart = nil
                    liveDragHeight = nil
                }
        )
        .help("Drag to resize the terminal")
    }

    private static func clamp(_ height: CGFloat) -> CGFloat {
        min(max(height, minHeight), maxHeight)
    }
}

private struct TerminalPanelContent: View {
    @Bindable var state: AppState
    var controller: PiSessionController

    @Environment(\.locale) private var locale

    @State private var ptyFocusToken = 0
    @State private var shouldAutoFocusPTY = true

    private var sessionKey: String {
        state.selectedSessionKey
            ?? controller.sessionFile.map(AppState.key(forSessionPath:))
            ?? controller.draftKey
    }

    private var activePTYSession: ManagedPTYSession? {
        state.terminalSessions.existingSession(for: sessionKey)
    }

    private var activeWorkingDirectory: String {
        DualModeTerminalBody.activeWorkingDirectory(
            mode: state.terminalPanelMode,
            ptySession: activePTYSession,
            projectPath: controller.projectPath
        )
    }

    private var shellSubtitle: String {
        DualModeTerminalBody.shellSubtitle(
            ptySession: activePTYSession,
            workingDirectory: activeWorkingDirectory
        )
    }

    var body: some View {
        let _ = locale
        VStack(spacing: 0) {
            topBar
            Rectangle()
                .fill(AppTheme.cardStroke)
                .frame(height: 1)
            DualModeTerminalBody(
                state: state,
                controller: controller,
                mode: state.terminalPanelMode,
                sessionKey: sessionKey,
                autoFocusOnMount: shouldAutoFocusPTY,
                focusToken: ptyFocusToken,
                triggerOrigin: .mainSession,
                onRestartShell: restartShell,
                onToggleTerminal: { state.isTerminalVisible = false }
            )
        }
        .task(id: "\(state.terminalPanelMode.rawValue)::\(sessionKey)") {
            guard state.terminalPanelMode == .shell else { return }
            _ = state.terminalSessions.session(
                for: sessionKey,
                workingDirectory: controller.projectPath
            )
        }
        .onChange(of: sessionKey) { _, _ in
            shouldAutoFocusPTY = false
        }
        .onChange(of: state.terminalPanelMode) { _, newMode in
            if newMode == .shell {
                shouldAutoFocusPTY = true
                ptyFocusToken += 1
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Picker("Terminal mode", selection: $state.terminalPanelMode) {
                Text("Shell").tag(TerminalPanelMode.shell)
                Text("Pi bash").tag(TerminalPanelMode.piBash)
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .labelsHidden()
            .fixedSize(horizontal: true, vertical: false)

            if state.terminalPanelMode == .shell {
                Text(verbatim: shellSubtitle)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(activeWorkingDirectory.abbreviatingHomeDirectory)
            } else {
                if DualModeTerminalBody.isPiBashRunning(in: controller) {
                    StatusPill(text: "running", tint: AppTheme.accent, isProminent: true)
                }
                Text("Commands run through Pi's bash tool, in the project directory, and are appended to this session.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help("Commands run through Pi's bash tool, in the project directory, and are appended to this session.")
            }

            Spacer(minLength: 4)

            if state.preferences.detectTerminalDevServerURLs {
                DetectedDevServerPreviewChip(
                    urls: state.browserSessions.detectedDevURLs(forSessionKey: sessionKey),
                    onOpen: { state.openWebURL($0, forceBuiltIn: true) }
                )
            }

            if state.terminalPanelMode == .shell {
                Button(action: restartShell) {
                    HugeIcon(name: "refresh", size: 13)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Restart Shell")
                .accessibilityLabel("Restart Shell")
            }

            Button {
                state.openTerminal(at: activeWorkingDirectory)
            } label: {
                HStack(spacing: 4) {
                    HugeIcon(name: "arrow-up-right-01", size: 12)
                    Text("Open in Terminal")
                        .font(.caption)
                }
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Open in Terminal")
            .accessibilityLabel("Open in Terminal")

            Button {
                state.isTerminalVisible = false
            } label: {
                HugeIcon(name: "cancel-circle", size: 13)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Hide the terminal panel")
            .accessibilityLabel("Hide the terminal panel")
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(AppTheme.background)
    }

    private func restartShell() {
        shouldAutoFocusPTY = true
        _ = state.terminalSessions.restart(
            key: sessionKey,
            workingDirectory: activeWorkingDirectory
        )
        ptyFocusToken += 1
    }
}
