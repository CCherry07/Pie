//
//  SetupViews.swift
//  PiCode
//
//  Launching, empty, and "Pi is not installed" states.
//
//  PiCode never installs, updates, or reconfigures Pi. When Pi is missing, this
//  screen explains how to install it and how PiCode looks for it, then re-runs
//  discovery on request.
//

import SwiftUI

struct LaunchingView: View {
    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
            Text("Looking for your Pi installation…")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct WelcomeView: View {
    @Bindable var state: AppState
    @Environment(\.locale) private var locale

    private var recentProjects: [ProjectGroup] {
        Array(state.projects.prefix(4))
    }

    var body: some View {
        let _ = locale
        let _ = state.preferences.appearanceRevision
        ZStack {
            RadialGradient(
                colors: [AppTheme.accent.opacity(0.075), Color.clear],
                center: .center,
                startRadius: 24,
                endRadius: 390
            )
            .allowsHitTesting(false)

            VStack(spacing: 18) {
                brandMark

                VStack(spacing: 8) {
                    BuildPromptHero(projectName: state.selectedProject?.name, titleSize: 27)

                    Text(
                        state.selectedProject == nil
                            ? "Open a project to start a new session, or continue from a recent workspace."
                            : "Start a new conversation in this project, or pick a recent workspace below."
                    )
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 470)

                Button {
                    if let project = state.selectedProject?.path {
                        Task { await state.startNewSession(projectPath: project) }
                    } else {
                        Task { await state.addProject() }
                    }
                } label: {
                    Label(
                        state.selectedProject == nil ? "Open a project folder" : "New chat",
                        systemImage: state.selectedProject == nil ? "folder" : "square.and.pencil"
                    )
                }
                .buttonStyle(.settingsPillProminent)

                if state.selectedProject == nil && !recentProjects.isEmpty {
                    recentProjectsSection
                        .padding(.top, 10)
                }
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 40)
            .frame(maxWidth: 520)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // With a folder to work in, there is nothing to ask: go straight to an
        // empty chat there. The button stays for the case with no folder yet.
        .task {
            guard state.selectedSessionKey == nil, let path = state.landingProjectPath else { return }
            await state.startNewSession(projectPath: path)
        }
    }

    private var brandMark: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [AppTheme.accent, AppTheme.accent.opacity(0.72)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            HugeIcon(name: "sparkles", size: 25)
                .foregroundStyle(AppTheme.accentForeground)
        }
        .frame(width: 58, height: 58)
        .overlay(
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
        )
        .shadow(color: AppTheme.accent.opacity(0.24), radius: 16, y: 7)
    }

    private var recentProjectsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Recent Projects")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)

            VStack(spacing: 6) {
                ForEach(recentProjects) { project in
                    WelcomeRecentProjectButton(project: project) {
                        Task { await state.open(project: project) }
                    }
                }
            }
        }
        .frame(maxWidth: 430)
    }
}

private struct WelcomeRecentProjectButton: View {
    let project: ProjectGroup
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                HugeIcon(name: "folder-02", size: 15)
                    .foregroundStyle(isHovered ? AppTheme.accent : Color.secondary)
                    .frame(width: 22, height: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: project.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(verbatim: project.displayPath)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 8)

                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isHovered ? AppTheme.sidebarRowHighlight : AppTheme.settingsCard.opacity(0.72))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isHovered ? AppTheme.accent.opacity(0.35) : AppTheme.cardStroke.opacity(0.72),
                        lineWidth: 0.8
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

/// The landing line of an empty chat: one question that names the project the
/// chat runs in.
struct BuildPromptHero: View {
    var projectName: String?
    var titleSize: CGFloat = 21

    var body: some View {
        title
            .font(.system(size: titleSize, weight: .medium))
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 24)
    }

    private var title: Text {
        guard let projectName else { return Text("What should we build?") }
        let styledProject = Text(verbatim: projectName).underline(true, pattern: .dot, color: .secondary)
        return Text("What should we build in \(styledProject)?")
    }
}

struct PiSetupView: View {
    @Bindable var state: AppState

    @State private var isChecking = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Pi was not found", huge: "alert-01")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text("PiCode is a client for Pi Coding Agent. It does not bundle Pi, and it never installs or updates it for you.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let detail = state.discoveryDetail, !detail.isEmpty {
                    Text(detail)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                }

                InspectorSection(
                    title: "Install Pi",
                    subtitle: "Any of these put `pi` on your PATH.",
                    systemImage: "arrow-down-01"
                ) {
                    VStack(alignment: .leading, spacing: 8) {
                        CommandLineRow(command: "npm install --global @pi-rs/cli")
                        CommandLineRow(command: "bun install -g @pi-rs/cli")
                    }
                }

                InspectorSection(
                    title: "How PiCode looks for Pi",
                    subtitle: "It asks your login shell first, then falls back to common install locations.",
                    systemImage: "search-01"
                ) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Login shell: `command -v pi` in your shell, with your shell's PATH.")
                            .font(.callout)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    Button {
                        isChecking = true
                        Task {
                            await state.launch()
                            isChecking = false
                        }
                    } label: {
                        if isChecking {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Checking…")
                            }
                        } else {
                            Text("Check again")
                        }
                    }
                    .buttonStyle(.settingsPillProminent)
                    .disabled(isChecking)

                    Button("Open Terminal in Home") {
                        state.openTerminal(at: NSHomeDirectory())
                    }
                }

                Text("Nothing on this screen changes your Pi configuration. Pi settings, sessions, and trust decisions stay in `\(PiPaths.agentDirectory.path.abbreviatingHomeDirectory)`.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(28)
            .frame(maxWidth: 640, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A copyable shell command with a monospaced presentation.
struct CommandLineRow: View {
    var command: String

    var body: some View {
        HStack(spacing: 8) {
            Text(command)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            CopyButton(text: command, help: "Copy command")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 7))
    }
}
