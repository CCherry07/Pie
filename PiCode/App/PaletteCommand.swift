//
//  PaletteCommand.swift
//  PiCode
//
//  The single list of actions that menus, keyboard shortcuts, and the command
//  palette all share. Views own the dispatch (they have the focused controls);
//  this file only names the actions and their presentation.
//

import Foundation

enum PaletteCommand: String, CaseIterable, Identifiable, Hashable {
    case newSession
    case newWorktreeSession
    case removeWorktree
    case gitCommitPush
    case workOnPR
    case createProject
    case createWorkspace
    case addProject
    case deleteProject
    case refreshSessions
    case renameSession
    case cloneSession
    case forkLatest
    case compactContext
    case compactWithInstructions
    case exportSession
    case deleteSession

    case focusComposer
    case findInConversation
    case jumpToNextAttentionSession
    case toggleDictation
    case runProjectScript
    case interrupt
    case pauseRun
    case resumeRun
    case abortRun
    case cycleModel
    case cycleThinkingLevel
    case cyclePermissionMode

    case toggleInspector
    case openSessionInfo
    case toggleSidebar
    case toggleTerminal
    case toggleBrowser
    case newBrowserTab
    case toggleSidecar
    case askSidecar

    case copyTranscript
    case copyLastResponse
    case openInTerminal
    case openInVSCode
    case revealInFinder
    case revealPiDirectory

    case openSettings
    case appearanceSettings
    case featuresSettings
    case mcpSettings
    case skillsSettings
    case pluginsSettings
    case projectsSettings
    case gitSettings
    case permissionsSettings
    case providersSettings
    case usageBudgetSettings
    case packages
    case showPiSetup
    case checkForPiUpdates

    var id: String { rawValue }

    var englishTitle: String {
        switch self {
        case .newSession: return "New Session"
        case .newWorktreeSession: return "New Worktree Session…"
        case .removeWorktree: return "Remove Session Worktree…"
        case .gitCommitPush: return "Commit, Push & Pull Request…"
        case .workOnPR: return "Work on Pull Request…"
        case .createProject: return "New Project…"
        case .createWorkspace: return "New Multi-Repo Workspace…"
        case .addProject: return "Open Project Folder…"
        case .deleteProject: return "Delete Project…"
        case .refreshSessions: return "Reload Sessions"
        case .renameSession: return "Rename Session…"
        case .cloneSession: return "Clone Current Branch"
        case .forkLatest: return "Fork…"
        case .compactContext: return "Compact Context"
        case .compactWithInstructions: return "Compact with Instructions…"
        case .exportSession: return "Export Session as HTML…"
        case .deleteSession: return "Delete Session…"
        case .focusComposer: return "Focus Composer"
        case .findInConversation: return "Find in Conversation…"
        case .jumpToNextAttentionSession: return "Jump to Next Attention Session"
        case .toggleDictation: return "Start / Stop Voice Dictation"
        case .runProjectScript: return "Run Project Script…"
        case .interrupt: return "Interrupt and Restore Queue"
        case .pauseRun: return "Pause After Current Step"
        case .resumeRun: return "Resume Paused or Interrupted Run"
        case .abortRun: return "Stop the Agent"
        case .cycleModel: return "Cycle Model"
        case .cycleThinkingLevel: return "Cycle Thinking Level"
        case .cyclePermissionMode: return "Cycle Permission Mode"
        case .toggleInspector: return "Toggle Inspector"
        case .openSessionInfo: return "Session Info"
        case .toggleSidebar: return "Toggle Sidebar"
        case .toggleTerminal: return "Toggle Terminal"
        case .toggleBrowser: return "Toggle Browser"
        case .newBrowserTab: return "New Browser Tab"
        case .toggleSidecar: return "Toggle Sidecar Chat"
        case .askSidecar: return "Ask Sidecar"
        case .copyTranscript: return "Copy Transcript"
        case .copyLastResponse: return "Copy Last Response"
        case .openInTerminal: return "Open Project in Terminal"
        case .openInVSCode: return "Open Project in VS Code"
        case .revealInFinder: return "Reveal Project in Finder"
        case .revealPiDirectory: return "Reveal Pi's Config Folder"
        case .openSettings: return "Settings…"
        case .appearanceSettings: return "Appearance Settings…"
        case .featuresSettings: return "Features Settings…"
        case .mcpSettings: return "MCP Servers…"
        case .skillsSettings: return "Skills Settings…"
        case .pluginsSettings: return "Plugins & Packages…"
        case .projectsSettings: return "Project & Workspace Insights…"
        case .gitSettings: return "Git Settings…"
        case .permissionsSettings: return "Permission Rules & Mode…"
        case .providersSettings: return "Providers and Credentials…"
        case .usageBudgetSettings: return "Usage & Budget…"
        case .packages: return "Packages"
        case .showPiSetup: return "Pi Setup Help"
        case .checkForPiUpdates: return "Check Pi Version"
        }
    }

    var title: String {
        switch self {
        case .newSession: return L10n.string("New Session")
        case .newWorktreeSession: return L10n.string("New Worktree Session…")
        case .removeWorktree: return L10n.string("Remove Session Worktree…")
        case .gitCommitPush: return L10n.string("Commit, Push & Pull Request…")
        case .workOnPR: return L10n.string("Work on Pull Request…")
        case .createProject: return L10n.string("New Project…")
        case .createWorkspace: return L10n.string("New Multi-Repo Workspace…")
        case .addProject: return L10n.string("Open Project Folder…")
        case .deleteProject: return L10n.string("Delete Project…")
        case .refreshSessions: return L10n.string("Reload Sessions")
        case .renameSession: return L10n.string("Rename Session…")
        case .cloneSession: return L10n.string("Clone Current Branch")
        case .forkLatest: return L10n.string("Fork…")
        case .compactContext: return L10n.string("Compact Context")
        case .compactWithInstructions: return L10n.string("Compact with Instructions…")
        case .exportSession: return L10n.string("Export Session as HTML…")
        case .deleteSession: return L10n.string("Delete Session…")
        case .focusComposer: return L10n.string("Focus Composer")
        case .findInConversation: return L10n.string("Find in Conversation…")
        case .jumpToNextAttentionSession: return L10n.string("Jump to Next Attention Session")
        case .toggleDictation: return L10n.string("Start / Stop Voice Dictation")
        case .runProjectScript: return L10n.string("Run Project Script…")
        case .interrupt: return L10n.string("Interrupt and Restore Queue")
        case .pauseRun: return L10n.string("Pause After Current Step")
        case .resumeRun: return L10n.string("Resume Paused or Interrupted Run")
        case .abortRun: return L10n.string("Stop the Agent")
        case .cycleModel: return L10n.string("Cycle Model")
        case .cycleThinkingLevel: return L10n.string("Cycle Thinking Level")
        case .cyclePermissionMode: return L10n.string("Cycle Permission Mode")
        case .toggleInspector: return L10n.string("Toggle Inspector")
        case .openSessionInfo: return L10n.string("Session Info")
        case .toggleSidebar: return L10n.string("Toggle Sidebar")
        case .toggleTerminal: return L10n.string("Toggle Terminal")
        case .toggleBrowser: return L10n.string("Toggle Browser")
        case .newBrowserTab: return L10n.string("New Browser Tab")
        case .toggleSidecar: return L10n.string("Toggle Sidecar Chat")
        case .askSidecar: return L10n.string("Ask Sidecar")
        case .copyTranscript: return L10n.string("Copy Transcript")
        case .copyLastResponse: return L10n.string("Copy Last Response")
        case .openInTerminal: return L10n.string("Open Project in Terminal")
        case .openInVSCode: return L10n.string("Open Project in VS Code")
        case .revealInFinder: return L10n.string("Reveal Project in Finder")
        case .revealPiDirectory: return L10n.string("Reveal Pi's Config Folder")
        case .openSettings: return L10n.string("Settings…")
        case .appearanceSettings: return L10n.string("Appearance Settings…")
        case .featuresSettings: return L10n.string("Features Settings…")
        case .mcpSettings: return L10n.string("MCP Servers…")
        case .skillsSettings: return L10n.string("Skills Settings…")
        case .pluginsSettings: return L10n.string("Plugins & Packages…")
        case .projectsSettings: return L10n.string("Project & Workspace Insights…")
        case .gitSettings: return L10n.string("Git Settings…")
        case .permissionsSettings: return L10n.string("Permission Rules & Mode…")
        case .providersSettings: return L10n.string("Providers and Credentials…")
        case .usageBudgetSettings: return L10n.string("Usage & Budget…")
        case .packages: return L10n.string("Packages")
        case .showPiSetup: return L10n.string("Pi Setup Help")
        case .checkForPiUpdates: return L10n.string("Check Pi Version")
        }
    }

    /// Matches either the active localized title/group or the English source title/group
    /// so bilingual users can search in either language.
    func matches(query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return true }
        return title.lowercased().contains(needle)
            || group.label.lowercased().contains(needle)
            || englishTitle.lowercased().contains(needle)
            || group.englishLabel.lowercased().contains(needle)
    }

    var systemImage: String {
        switch self {
        case .newSession: return "message-add-01"
        case .newWorktreeSession: return "git-branch"
        case .removeWorktree: return "delete-01"
        case .gitCommitPush: return "git-branch"
        case .workOnPR: return "git-branch"
        case .createProject: return "folder-add"
        case .createWorkspace: return "package"
        case .addProject: return "folder-02"
        case .deleteProject: return "delete-01"
        case .refreshSessions: return "refresh"
        case .renameSession: return "edit-02"
        case .cloneSession: return "copy-01"
        case .forkLatest: return "git-branch"
        case .compactContext, .compactWithInstructions: return "shrink"
        case .exportSession: return "arrow-up-right-01"
        case .deleteSession: return "delete-01"
        case .focusComposer: return "edit-02"
        case .findInConversation: return "search-01"
        case .jumpToNextAttentionSession: return "notification-01"
        case .toggleDictation: return "mic-01"
        case .runProjectScript: return "terminal"
        case .interrupt: return "stop"
        case .pauseRun: return "stop"
        case .resumeRun: return "arrow-right-01"
        case .abortRun: return "stop-circle"
        case .cycleModel: return "cpu"
        case .cycleThinkingLevel: return "bulb"
        case .cyclePermissionMode: return "shield-01"
        case .toggleInspector: return "layout-align-right"
        case .openSessionInfo: return "information-circle"
        case .toggleSidebar: return "layout-align-left"
        case .toggleTerminal: return "terminal"
        case .toggleBrowser, .newBrowserTab: return "globe"
        case .toggleSidecar: return "message-multiple-01"
        case .askSidecar: return "message-add-01"
        case .copyTranscript: return "clipboard-text"
        case .copyLastResponse: return "checkmark-circle-01"
        case .openInTerminal: return "terminal"
        case .openInVSCode: return "code"
        case .revealInFinder: return "folder"
        case .revealPiDirectory: return "setting-3"
        case .openSettings: return "settings-02"
        case .appearanceSettings: return "magic-wand-01"
        case .featuresSettings: return "toggle-off"
        case .mcpSettings: return "globe"
        case .skillsSettings: return "bulb"
        case .pluginsSettings: return "puzzle"
        case .projectsSettings: return "chart-01"
        case .gitSettings: return "git-branch"
        case .permissionsSettings: return "shield-01"
        case .providersSettings: return "key-01"
        case .usageBudgetSettings: return "chart-01"
        case .packages: return "package"
        case .showPiSetup: return "message-question"
        case .checkForPiUpdates: return "refresh-circle"
        }
    }

    /// Actions that only make sense with a live session.
    var requiresSession: Bool {
        switch self {
        case .newSession, .newWorktreeSession, .workOnPR, .runProjectScript, .toggleDictation, .jumpToNextAttentionSession, .createProject, .createWorkspace, .addProject, .deleteProject, .refreshSessions, .toggleInspector, .toggleSidebar,
             .toggleTerminal, .openSettings, .appearanceSettings, .featuresSettings, .mcpSettings, .skillsSettings,
             .pluginsSettings, .projectsSettings, .gitSettings, .permissionsSettings, .providersSettings, .usageBudgetSettings, .packages, .showPiSetup,
             .checkForPiUpdates, .revealPiDirectory:
            return false
        default:
            return true
        }
    }

    /// Actions that require Pi to be idle.
    var requiresIdleAgent: Bool {
        switch self {
        case .compactContext, .compactWithInstructions, .deleteSession, .renameSession,
             .cloneSession, .forkLatest, .exportSession, .newSession:
            return true
        default:
            return false
        }
    }

    var shortcutHint: String? {
        switch self {
        case .newSession: return "⌘N"
        case .createProject: return "⇧⌘N"
        case .addProject: return "⇧⌘O"
        case .refreshSessions: return "⌘R"
        case .renameSession: return "⇧⌘R"
        case .compactContext: return "⌘K"
        case .exportSession: return "⇧⌘E"
        case .focusComposer: return "⌘L"
        case .findInConversation: return "⌘F"
        case .jumpToNextAttentionSession: return "⌥⌘J"
        case .toggleDictation: return "⇧⌘D"
        case .cyclePermissionMode: return "⇧⌘A"
        case .interrupt: return "esc"
        case .pauseRun: return "⌥⌘P"
        case .abortRun: return "⌘."
        case .toggleInspector: return "⌥⌘I"
        case .toggleSidebar: return "⌃⌘S"
        case .toggleTerminal: return "⌃`"
        case .toggleBrowser: return "⌥⌘B"
        case .toggleSidecar: return "⌥⌘L"
        case .askSidecar: return "⇧⌘L"
        case .openSettings: return "⌘,"
        case .openInTerminal: return "⇧⌘T"
        default: return nil
        }
    }

    var group: Group {
        switch self {
        case .newSession, .newWorktreeSession, .removeWorktree, .gitCommitPush, .workOnPR, .jumpToNextAttentionSession, .createProject, .createWorkspace, .addProject, .deleteProject, .refreshSessions, .renameSession, .cloneSession,
             .forkLatest, .compactContext, .compactWithInstructions, .exportSession, .deleteSession:
            return .session
        case .focusComposer, .findInConversation, .toggleDictation, .runProjectScript, .interrupt, .pauseRun, .resumeRun, .abortRun, .cycleModel, .cycleThinkingLevel, .cyclePermissionMode:
            return .run
        case .toggleInspector, .openSessionInfo, .toggleSidebar, .toggleTerminal, .toggleBrowser, .newBrowserTab, .toggleSidecar, .askSidecar, .packages:
            return .view
        case .copyTranscript, .copyLastResponse, .openInTerminal, .openInVSCode, .revealInFinder,
             .revealPiDirectory:
            return .share
        case .openSettings, .appearanceSettings, .featuresSettings, .mcpSettings, .skillsSettings, .pluginsSettings,
             .projectsSettings, .gitSettings, .permissionsSettings, .providersSettings, .usageBudgetSettings, .showPiSetup, .checkForPiUpdates:
            return .app
        }
    }

    enum Group: String, CaseIterable, Identifiable {
        case session
        case run
        case view
        case share
        case app

        var id: String { rawValue }

        var englishLabel: String {
            switch self {
            case .session: return "Session"
            case .run: return "Agent"
            case .view: return "View"
            case .share: return "Share"
            case .app: return "PiCode"
            }
        }

        var label: String {
            switch self {
            case .session: return L10n.string("Session")
            case .run: return L10n.string("Agent")
            case .view: return L10n.string("View")
            case .share: return L10n.string("Share")
            case .app: return "PiCode"
            }
        }
    }
}
