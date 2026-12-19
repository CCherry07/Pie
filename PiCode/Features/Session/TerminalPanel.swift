//
//  TerminalPanel.swift
//  PiCode
//
//  The resizable dual-mode terminal panel under the conversation:
//    - `Shell` (default): an interactive login-shell PTY hosted by SwiftTerm
//      via `TerminalSessionManager`, lazily started per session and kept alive
//      across panel toggles, mode switches, session switches, controller
//      pruning, and Pi restarts.
//    - `Pi bash`: Pi's integrated `bash` tool surface (`TerminalPane`), whose
//      commands land directly in the conversation transcript.
//

import AppKit
import SwiftUI

/// Active surface inside the bottom `TerminalPanel`.
enum TerminalPanelMode: String, CaseIterable, Identifiable {
    case shell
    case piBash

    var id: String { rawValue }
}

/// The resizable terminal panel under the conversation.
struct TerminalPanel: View {
    @Bindable var state: AppState
    var controller: PiSessionController

    /// Clamped so the panel can never swallow the conversation. The floor keeps
    /// a usable terminal or bash input visible; the ceiling leaves the
    /// transcript enough room to read at the window's minimum height.
    private static let minHeight: CGFloat = 120
    private static let maxHeight: CGFloat = 420

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    /// Set while a drag is in flight so the resize is measured from where the
    /// drag began, not from the height the previous `onChanged` already wrote.
    @State private var heightAtDragStart: CGFloat?
    /// Tracked so the resize cursor is pushed and popped once per entry and exit
    /// rather than on every hover event.
    @State private var isHoveringHandle = false
    /// Incremented when the user explicitly enters `Shell` mode or restarts the
    /// shell so `PTYTerminalView` focuses the terminal without hijacking focus
    /// during unrelated session switches.
    @State private var ptyFocusToken = 0
    /// Focus the PTY automatically on initial panel open, explicit mode switch
    /// to `Shell`, or Restart — not on background session switches in the sidebar.
    @State private var shouldAutoFocusPTY = true

    private var sessionKey: String {
        state.selectedSessionKey
            ?? controller.sessionFile.map(AppState.key(forSessionPath:))
            ?? controller.draftKey
    }

    private var activePTYSession: ManagedPTYSession? {
        state.terminalSessions.existingSession(for: sessionKey)
    }

    private var shellActivationKey: String {
        "\(state.terminalPanelMode.rawValue)::\(sessionKey)"
    }

    private var isPiBashRunning: Bool {
        controller.items.contains { $0.toolName == "bash" && !$0.toolStatus.isTerminal }
    }

    private var activeWorkingDirectory: String {
        if state.terminalPanelMode == .shell,
           let reported = activePTYSession?.currentDirectory,
           !reported.isEmpty {
            return reported
        }
        return controller.projectPath
    }

    private var shellSubtitle: String {
        if let title = activePTYSession?.title.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty {
            return title
        }
        return activeWorkingDirectory.abbreviatingHomeDirectory
    }

    var body: some View {
        let _ = locale
        VStack(spacing: 0) {
            resizeHandle
            topBar
            Rectangle()
                .fill(AppTheme.cardStroke)
                .frame(height: 1)
            panelContent
        }
        .frame(height: state.terminalHeight)
        .background(AppTheme.background)
        .task(id: shellActivationKey) {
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
        .onDisappear {
            if isHoveringHandle {
                isHoveringHandle = false
                NSCursor.pop()
            }
        }
    }

    private var detectedDevURLs: [URL] {
        state.browserSessions.detectedDevURLs(forSessionKey: sessionKey)
    }

    @ViewBuilder
    private var detectedServerPreviewChip: some View {
        if detectedDevURLs.count == 1, let onlyURL = detectedDevURLs.first {
            Button {
                state.openWebURL(onlyURL, forceBuiltIn: true)
            } label: {
                HStack(spacing: 4) {
                    HugeIcon(name: "globe", size: 11)
                    Text(verbatim: LocalDevURLDetector.compactLabel(for: onlyURL))
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                }
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Color.accentColor.opacity(0.12), in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color.accentColor.opacity(0.28), lineWidth: 0.5)
                )
            }
            .buttonStyle(.plain)
            .help("Preview \(onlyURL.absoluteString) in Browser panel")
        } else if detectedDevURLs.count > 1, let latest = detectedDevURLs.first {
            Menu {
                ForEach(detectedDevURLs, id: \.absoluteString) { url in
                    Button {
                        state.openWebURL(url, forceBuiltIn: true)
                    } label: {
                        Label(verbatim: url.absoluteString, huge: "globe")
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    HugeIcon(name: "globe", size: 11)
                    Text(verbatim: "\(LocalDevURLDetector.compactLabel(for: latest)) +\(detectedDevURLs.count - 1)")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                }
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Color.accentColor.opacity(0.12), in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color.accentColor.opacity(0.28), lineWidth: 0.5)
                )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Preview detected local dev servers in Browser panel")
        }
    }

    // MARK: - Top bar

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
                if isPiBashRunning {
                    StatusPill(text: "running", tint: .accentColor, isProminent: true)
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
                detectedServerPreviewChip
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

    // MARK: - Panel body

    @ViewBuilder
    private var panelContent: some View {
        switch state.terminalPanelMode {
        case .shell:
            if let session = activePTYSession {
                VStack(spacing: 0) {
                    PTYTerminalView(
                        session: session,
                        colorScheme: colorScheme,
                        autoFocusOnMount: shouldAutoFocusPTY,
                        focusToken: ptyFocusToken,
                        annotationRegistry: state.annotationSurfaces,
                        onSelectionAction: { target, snapshot in
                            if let target {
                                Task { await state.sendSelection(snapshot, note: nil, to: target) }
                            } else {
                                state.presentQuickAnnotation(for: snapshot)
                            }
                        },
                        onToggleTerminal: { state.isTerminalVisible = false }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if session.hasExited {
                        exitedBar(session: session)
                    }
                }
            } else {
                AppTheme.background
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

        case .piBash:
            TerminalPane(controller: controller, showsHeader: false)
        }
    }

    private func exitedBar(session: ManagedPTYSession) -> some View {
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
                Spacer(minLength: 0)
                Button("Restart") {
                    restartShell()
                }
                .buttonStyle(.borderless)
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(AppTheme.elevated)
        }
    }

    private func restartShell() {
        shouldAutoFocusPTY = true
        _ = state.terminalSessions.restart(
            key: sessionKey,
            workingDirectory: controller.projectPath
        )
        ptyFocusToken += 1
    }

    // MARK: - Resize handle

    /// The panel's top edge doubles as its resize grip. The hairline separates
    /// the terminal from the conversation; the taller transparent band is the
    /// target, so the user does not have to hit a one-point line.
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
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let start = heightAtDragStart ?? state.terminalHeight
                    if heightAtDragStart == nil { heightAtDragStart = start }
                    // Dragging the edge up grows the panel, so the translation's
                    // sign is inverted.
                    state.terminalHeight = Self.clamp(start - value.translation.height)
                }
                .onEnded { _ in heightAtDragStart = nil }
        )
        .help("Drag to resize the terminal")
    }

    private static func clamp(_ height: CGFloat) -> CGFloat {
        min(max(height, minHeight), maxHeight)
    }
}
