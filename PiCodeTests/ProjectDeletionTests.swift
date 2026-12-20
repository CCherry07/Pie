//
//  ProjectDeletionTests.swift
//  PiCodeTests
//
//  Unit tests for project deletion safety policy, sidebar removal vs. optional
//  session history deletion & Finder Trash, resource teardown, and hidden-project restore.
//

import XCTest
@testable import Pie

@MainActor
final class ProjectDeletionTests: XCTestCase {
    private func makeIsolatedHarness() throws -> (
        state: AppState,
        sandbox: URL,
        projectA: ProjectGroup,
        projectB: ProjectGroup,
        sessionFileA: URL,
        cleanup: () -> Void
    ) {
        let suiteName = "app.picode.projectdeletion.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)

        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-projdel-\(UUID().uuidString)", isDirectory: true)
        let projectADir = sandbox.appendingPathComponent("Alpha", isDirectory: true)
        let projectBDir = sandbox.appendingPathComponent("Beta", isDirectory: true)
        let sessionsDir = sandbox.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: projectADir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectBDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)

        let sessionFileA = sessionsDir.appendingPathComponent("alpha-1.jsonl")
        try Data("{\"type\":\"session\",\"id\":\"alpha-1\"}\n".utf8).write(to: sessionFileA)

        let router = AppSceneRouter(windowsProvider: { [] })
        let preferences = PreferencesStore(defaults: defaults)
        let drafts = DraftStore(fileURL: sandbox.appendingPathComponent("drafts.json"))
        let catalog = SessionCatalogDatabase(url: sandbox.appendingPathComponent("sessions.db"))
        let state = AppState(preferences: preferences, drafts: drafts, catalog: catalog, sceneRouter: router)

        let installation = HarnessInstallation(
            harnessID: .pi,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/pi"),
            version: "1.0.3",
            origin: "test"
        )
        state.harnesses.installPreviewInstallations([.pi: installation])

        let pathA = CanonicalPath.of(projectADir.path)
        let pathB = CanonicalPath.of(projectBDir.path)

        let sessionRefA = SessionRef(
            id: "alpha-1",
            sessionId: "alpha-1",
            filePath: sessionFileA.path,
            name: "Alpha chat",
            cwd: pathA,
            createdAt: Date(),
            updatedAt: Date(),
            messageCount: 2,
            firstUserMessage: "Hello alpha",
            isPinned: true,
            harnessID: .pi
        )
        let projectA = ProjectGroup(
            id: pathA,
            path: pathA,
            name: "Alpha",
            sessions: [sessionRefA],
            isPinned: true,
            trustState: .trusted,
            workingDirectory: nil,
            addedAt: Date()
        )
        let projectB = ProjectGroup(
            id: pathB,
            path: pathB,
            name: "Beta",
            sessions: [],
            isPinned: false,
            trustState: .trusted,
            workingDirectory: nil,
            addedAt: Date()
        )

        preferences.rememberAddedProject(pathA)
        preferences.rememberAddedProject(pathB)
        preferences.pinnedProjects.insert(pathA)
        preferences.pinnedSessions.insert(sessionRefA.id)
        preferences.setProjectSettings(ProjectSettings(name: "Alpha Custom"), for: pathA)
        preferences.persist()

        let controllerA = PiSessionController(
            projectPath: pathA,
            sessionFile: sessionFileA.path,
            isSidecar: false,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )
        controllerA.configureForPreview(sessionName: "Alpha chat", sessionId: "alpha-1", connection: .connected)

        let keyA = sessionRefA.controllerKey
        state.configureForPreview(
            phase: .ready,
            projects: [projectA, projectB],
            expandedProjects: [pathA],
            selectedProjectPath: pathA,
            selectedSessionKey: keyA,
            controllers: [keyA: controllerA]
        )

        let cleanup: () -> Void = {
            state.terminalSessions.stopAll()
            state.browserSessions.stopAll()
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: sandbox)
        }
        return (state, sandbox, projectA, projectB, sessionFileA, cleanup)
    }

    func testTrashPolicyProtectsSystemAndHomeDirectories() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-policy-\(UUID().uuidString)", isDirectory: true)
        let fakeHome = sandbox.appendingPathComponent("Users/alice", isDirectory: true)
        let docs = fakeHome.appendingPathComponent("Documents", isDirectory: true)
        let validProject = docs.appendingPathComponent("my-app", isDirectory: true)
        let plainFile = docs.appendingPathComponent("notes.txt")
        try FileManager.default.createDirectory(at: validProject, withIntermediateDirectories: true)
        try Data("hi".utf8).write(to: plainFile)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        XCTAssertEqual(ProjectDeletionPolicy.trashEligibility(for: "/", homeDirectory: fakeHome.path), .protectedPath)
        XCTAssertEqual(ProjectDeletionPolicy.trashEligibility(for: fakeHome.path, homeDirectory: fakeHome.path), .protectedPath)
        XCTAssertEqual(ProjectDeletionPolicy.trashEligibility(for: docs.path, homeDirectory: fakeHome.path), .protectedPath)
        XCTAssertEqual(ProjectDeletionPolicy.trashEligibility(for: "/tmp", homeDirectory: fakeHome.path), .protectedPath)
        XCTAssertEqual(ProjectDeletionPolicy.trashEligibility(for: plainFile.path, homeDirectory: fakeHome.path), .notDirectory)
        XCTAssertEqual(
            ProjectDeletionPolicy.trashEligibility(for: docs.appendingPathComponent("missing").path, homeDirectory: fakeHome.path),
            .missing
        )
        XCTAssertEqual(ProjectDeletionPolicy.trashEligibility(for: validProject.path, homeDirectory: fakeHome.path), .allowed)
    }

    func testDefaultProjectDeletionRemovesFromSidebarWithoutTouchingDisk() async throws {
        let (state, _, projectA, projectB, sessionFileA, cleanup) = try makeIsolatedHarness()
        defer { cleanup() }

        let terminalID = state.openTerminalTab()
        let didProceed = await state.delete(project: projectA, options: ProjectDeletionOptions())
        XCTAssertTrue(didProceed)

        // Removed from sidebar and hidden from auto-discovery
        XCTAssertNil(state.project(for: projectA.path))
        XCTAssertEqual(state.selectedProjectPath, projectB.path)
        XCTAssertTrue(state.preferences.hiddenProjects.contains(projectA.path))
        XCTAssertNil(state.preferences.addedProjectDates[projectA.path])
        XCTAssertFalse(state.preferences.pinnedProjects.contains(projectA.path))
        XCTAssertNil(state.activeController)
        XCTAssertNil(state.terminalSessions.existingSession(for: AppState.inspectorTerminalSessionKey(for: terminalID)))

        // Both session file and local folder remain untouched on disk
        XCTAssertTrue(FileManager.default.fileExists(atPath: sessionFileA.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: projectA.path))

        // Restoring hidden projects or re-remembering clears hiddenProjects
        await state.restoreHiddenProjects()
        XCTAssertTrue(state.preferences.hiddenProjects.isEmpty)
    }

    func testProjectDeletionWithDeleteSessionsRemovesSessionFilesAndKeepsFolder() async throws {
        let (state, _, projectA, _, sessionFileA, cleanup) = try makeIsolatedHarness()
        defer { cleanup() }

        let didProceed = await state.delete(
            project: projectA,
            options: ProjectDeletionOptions(deleteSessions: true, moveFolderToTrash: false)
        )
        XCTAssertTrue(didProceed)

        XCTAssertFalse(FileManager.default.fileExists(atPath: sessionFileA.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: projectA.path))
        XCTAssertTrue(state.preferences.projectSettings(for: projectA.path).isEmpty)
        XCTAssertFalse(state.preferences.pinnedSessions.contains("alpha-1"))
    }

    func testTrashFolderMovesDisposableDirectoryToFinderTrash() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-trash-test-\(UUID().uuidString)", isDirectory: true)
        let disposableProject = sandbox.appendingPathComponent("DisposableProj", isDirectory: true)
        try FileManager.default.createDirectory(at: disposableProject, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: disposableProject.appendingPathComponent("README.md"))
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let trashedURL = try ProjectDeletionPolicy.trashFolder(at: disposableProject.path)
        defer {
            if let trashedURL {
                try? FileManager.default.removeItem(at: trashedURL)
            }
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: disposableProject.path))
        if let trashedURL {
            XCTAssertTrue(FileManager.default.fileExists(atPath: trashedURL.path))
        }
    }

    func testPaletteCommandDeleteProjectMatchesAndDoesNotRequireSession() {
        XCTAssertTrue(PaletteCommand.deleteProject.matches(query: "delete project"))
        XCTAssertFalse(PaletteCommand.deleteProject.requiresSession)
    }
}
