//
//  InspectorTerminalTabView.swift
//  PiCode
//
//  On-demand interactive terminal tab hosted inside the right Inspector panel.
//  Reuses `DualModeTerminalBody` and `DetectedDevServerPreviewChip` from
//  `TerminalPanel.swift`.
//

import AppKit
import SwiftUI

struct InspectorTerminalTabView: View {
    var tabID: UUID
    @Bindable var state: AppState
    var controller: PiSessionController

    @Environment(\.locale) private var locale

    @State private var mode: TerminalPanelMode = .shell
    @State private var ptyFocusToken = 0
    @State private var shouldAutoFocusPTY = true

    private var terminalSessionKey: String {
        AppState.inspectorTerminalSessionKey(for: tabID)
    }

    private var activePTYSession: ManagedPTYSession? {
        state.terminalSessions.existingSession(for: terminalSessionKey)
    }

    private var activeWorkingDirectory: String {
        DualModeTerminalBody.activeWorkingDirectory(
            mode: mode,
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

    private var detectedDevURLs: [URL] {
        let fromTab = state.browserSessions.detectedDevURLs(forSessionKey: terminalSessionKey)
        if !fromTab.isEmpty { return fromTab }
        if let mainKey = state.selectedSessionKey {
            return state.browserSessions.detectedDevURLs(forSessionKey: mainKey)
        }
        return []
    }

    var body: some View {
        let _ = locale
        let _ = state.preferences.appearanceRevision
        VStack(spacing: 0) {
            headerBar
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 6)

            DualModeTerminalBody(
                state: state,
                controller: controller,
                mode: mode,
                sessionKey: terminalSessionKey,
                autoFocusOnMount: shouldAutoFocusPTY,
                focusToken: ptyFocusToken,
                triggerOrigin: .inspectorTab,
                showsLoadingSpinnerWhenStarting: true,
                usesPillRestartButton: true,
                onRestartShell: restartShell,
                onToggleTerminal: { state.closeInspectorTab(.terminal(id: tabID)) }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(AppTheme.background)
        .task(id: "\(mode.rawValue)::\(terminalSessionKey)") {
            guard mode == .shell else { return }
            _ = state.terminalSessions.session(
                for: terminalSessionKey,
                workingDirectory: controller.projectPath
            )
        }
        .onChange(of: mode) { _, newMode in
            if newMode == .shell {
                shouldAutoFocusPTY = true
                ptyFocusToken += 1
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            DiffSegmentedControl(
                selection: $mode,
                options: [
                    DiffSegmentedOption(value: TerminalPanelMode.shell, title: "Shell"),
                    DiffSegmentedOption(value: TerminalPanelMode.piBash, title: "Pi bash")
                ]
            )

            if mode == .shell {
                Text(verbatim: shellSubtitle)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(activeWorkingDirectory.abbreviatingHomeDirectory)
            } else if DualModeTerminalBody.isPiBashRunning(in: controller) {
                StatusPill(text: "running", tint: AppTheme.accent, isProminent: true)
            }

            Spacer(minLength: 4)

            if state.preferences.detectTerminalDevServerURLs {
                DetectedDevServerPreviewChip(
                    urls: detectedDevURLs,
                    onOpen: { state.openWebURL($0, forceBuiltIn: true) }
                )
            }

            if mode == .shell {
                DiffCircularIconButton(
                    iconName: "refresh",
                    iconSize: 12,
                    diameter: 22,
                    help: "Restart Shell",
                    action: restartShell
                )
            }

            DiffCircularIconButton(
                iconName: "arrow-up-right-01",
                iconSize: 12,
                diameter: 22,
                help: "Open in Terminal"
            ) {
                state.openTerminal(at: activeWorkingDirectory)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .piGlassSurface(
            in: RoundedRectangle(cornerRadius: 14, style: .continuous),
            interactive: false,
            fallbackFill: AppTheme.elevated,
            fallbackStroke: AppTheme.cardStroke,
            fallbackShadow: AppTheme.composerShadow
        )
    }

    private func restartShell() {
        _ = state.terminalSessions.restart(
            key: terminalSessionKey,
            workingDirectory: activeWorkingDirectory
        )
        shouldAutoFocusPTY = true
        ptyFocusToken += 1
    }
}
