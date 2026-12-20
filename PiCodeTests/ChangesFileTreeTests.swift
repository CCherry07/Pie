//
//  ChangesFileTreeTests.swift
//  PiCodeTests
//
//  Tests for Review (`ChangesPane`) File Tree repository containment,
//  temporary path/file exclusion, symlink escape defense, directory compaction,
//  and full-repository tree browsing/filtering.
//

import AppKit
import SwiftUI
import XCTest
@testable import Pie

@MainActor
final class ChangesFileTreeTests: XCTestCase {
    private func makeSandbox() throws -> (root: URL, repo: URL, outside: URL, cleanup: () -> Void) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-filetree-tests-\(UUID().uuidString)", isDirectory: true)
        let repo = root.appendingPathComponent("MyRepo", isDirectory: true)
        let outside = root.appendingPathComponent("MyRepo-other", isDirectory: true)
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let cleanup: () -> Void = {
            try? FileManager.default.removeItem(at: root)
        }
        return (root, repo, outside, cleanup)
    }

    func testEligibleRepositoryRootRejectsTemporaryAndMissingDirectories() throws {
        let (root, repo, _, cleanup) = try makeSandbox()
        defer { cleanup() }

        // With defaultTemporaryRoots, anything inside FileManager.default.temporaryDirectory is rejected!
        XCTAssertNil(
            RepoFileTreePolicy.eligibleRepositoryRoot(
                projectPath: repo.path,
                gitState: GitRepositoryState(isRepository: true, root: repo.path)
            )
        )
        XCTAssertNil(
            RepoFileTreePolicy.eligibleRepositoryRoot(
                projectPath: "/tmp",
                gitState: GitRepositoryState(isRepository: false)
            )
        )
        XCTAssertNil(
            RepoFileTreePolicy.eligibleRepositoryRoot(
                projectPath: "/",
                gitState: GitRepositoryState(isRepository: false),
                temporaryRoots: []
            )
        )
        XCTAssertNil(
            RepoFileTreePolicy.eligibleRepositoryRoot(
                projectPath: root.appendingPathComponent("does-not-exist").path,
                gitState: GitRepositoryState(isRepository: false),
                temporaryRoots: []
            )
        )

        // When repo is outside temporary roots, both repo root and nested subdir resolve to canonical git root.
        let nestedDir = repo.appendingPathComponent("Sources/Features", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let canonicalRepo = CanonicalPath.of(repo.path)

        XCTAssertEqual(
            RepoFileTreePolicy.eligibleRepositoryRoot(
                projectPath: repo.path,
                gitState: GitRepositoryState(isRepository: true, root: repo.path),
                temporaryRoots: []
            ),
            canonicalRepo
        )
        XCTAssertEqual(
            RepoFileTreePolicy.eligibleRepositoryRoot(
                projectPath: nestedDir.path,
                gitState: GitRepositoryState(isRepository: false),
                temporaryRoots: []
            ),
            canonicalRepo
        )
    }

    func testResolveEligibleFileEnforcesRepoContainmentNonTempAndRealFile() throws {
        let (_, repo, outside, cleanup) = try makeSandbox()
        defer { cleanup() }

        let canonicalRepo = CanonicalPath.of(repo.path)
        let sourcesDir = repo.appendingPathComponent("Sources/Inspector", isDirectory: true)
        let tmpSubdir = repo.appendingPathComponent(".tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: sourcesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmpSubdir, withIntermediateDirectories: true)

        // Valid files (including names containing "temp" as a normal word)
        let validFile = sourcesDir.appendingPathComponent("TemplateRenderer.swift")
        let validAttempt = sourcesDir.appendingPathComponent("Attempt.swift")
        try Data("struct TemplateRenderer {}".utf8).write(to: validFile)
        try Data("struct Attempt {}".utf8).write(to: validAttempt)

        // Temporary files inside repo
        let tempExtFile = sourcesDir.appendingPathComponent("scratch.tmp")
        let swapFile = sourcesDir.appendingPathComponent("file.swp")
        let tildeFile = sourcesDir.appendingPathComponent("Backup.swift~")
        let dsStore = repo.appendingPathComponent(".DS_Store")
        let insideTmpDir = tmpSubdir.appendingPathComponent("cached.swift")
        for url in [tempExtFile, swapFile, tildeFile, dsStore, insideTmpDir] {
            try Data("temp".utf8).write(to: url)
        }

        // File in sibling directory with matching prefix (/MyRepo-other) + symlink escaping repo
        let outsideFile = outside.appendingPathComponent("secret.swift")
        try Data("outside".utf8).write(to: outsideFile)
        let escapingSymlink = sourcesDir.appendingPathComponent("escape.swift")
        try FileManager.default.createSymbolicLink(at: escapingSymlink, withDestinationURL: outsideFile)

        let escapingDirLink = repo.appendingPathComponent("linked-out")
        try FileManager.default.createSymbolicLink(at: escapingDirLink, withDestinationURL: outside)

        // Real repo files pass (relative and absolute)
        let resolvedRel = RepoFileTreePolicy.resolveEligibleFile(
            path: "Sources/Inspector/TemplateRenderer.swift",
            repoRoot: canonicalRepo,
            projectPath: canonicalRepo,
            temporaryRoots: []
        )
        XCTAssertEqual(resolvedRel?.relativePath, "Sources/Inspector/TemplateRenderer.swift")
        XCTAssertEqual(resolvedRel?.canonicalPath, CanonicalPath.of(validFile.path))

        let resolvedAbs = RepoFileTreePolicy.resolveEligibleFile(
            path: validAttempt.path,
            repoRoot: canonicalRepo,
            projectPath: canonicalRepo,
            temporaryRoots: []
        )
        XCTAssertEqual(resolvedAbs?.relativePath, "Sources/Inspector/Attempt.swift")

        // Temporary files & folders are rejected
        for rejectedPath in [
            "Sources/Inspector/scratch.tmp",
            "Sources/Inspector/file.swp",
            "Sources/Inspector/Backup.swift~",
            ".DS_Store",
            ".tmp/cached.swift",
            "/tmp/adhoc.swift"
        ] {
            XCTAssertNil(
                RepoFileTreePolicy.resolveEligibleFile(
                    path: rejectedPath,
                    repoRoot: canonicalRepo,
                    projectPath: canonicalRepo,
                    temporaryRoots: ["/tmp", "/private/tmp"]
                ),
                "Expected temporary path to be rejected: \(rejectedPath)"
            )
        }

        // Outside-repo & symlink escapes are rejected
        XCTAssertNil(
            RepoFileTreePolicy.resolveEligibleFile(
                path: outsideFile.path,
                repoRoot: canonicalRepo,
                projectPath: canonicalRepo,
                temporaryRoots: []
            )
        )
        XCTAssertNil(
            RepoFileTreePolicy.resolveEligibleFile(
                path: "../MyRepo-other/secret.swift",
                repoRoot: canonicalRepo,
                projectPath: canonicalRepo,
                temporaryRoots: []
            )
        )
        XCTAssertNil(
            RepoFileTreePolicy.resolveEligibleFile(
                path: "Sources/Inspector/escape.swift",
                repoRoot: canonicalRepo,
                projectPath: canonicalRepo,
                temporaryRoots: []
            )
        )

        // Missing non-deleted file and directory path are rejected
        XCTAssertNil(
            RepoFileTreePolicy.resolveEligibleFile(
                path: "Sources/Inspector/Missing.swift",
                status: .modified,
                repoRoot: canonicalRepo,
                projectPath: canonicalRepo,
                temporaryRoots: []
            )
        )
        XCTAssertNil(
            RepoFileTreePolicy.resolveEligibleFile(
                path: "Sources/Inspector",
                status: .modified,
                repoRoot: canonicalRepo,
                projectPath: canonicalRepo,
                temporaryRoots: []
            )
        )

        // Deleted repo file passes, whereas deleted file through escaping symlink is rejected
        let deletedInRepo = RepoFileTreePolicy.resolveEligibleFile(
            path: "Sources/Inspector/Deleted.swift",
            status: .deleted,
            repoRoot: canonicalRepo,
            projectPath: canonicalRepo,
            temporaryRoots: []
        )
        XCTAssertEqual(deletedInRepo?.relativePath, "Sources/Inspector/Deleted.swift")

        XCTAssertNil(
            RepoFileTreePolicy.resolveEligibleFile(
                path: "linked-out/DeletedOutside.swift",
                status: .deleted,
                repoRoot: canonicalRepo,
                projectPath: canonicalRepo,
                temporaryRoots: []
            )
        )
    }

    func testChangesTreeBuilderCompactsFoldersAggregatesStatsAndFiltersExcluded() throws {
        let (_, repo, outside, cleanup) = try makeSandbox()
        defer { cleanup() }

        let canonicalRepo = CanonicalPath.of(repo.path)
        let deepDir = repo.appendingPathComponent("PiCode/Features/Inspector", isDirectory: true)
        try FileManager.default.createDirectory(at: deepDir, withIntermediateDirectories: true)

        let fileA = deepDir.appendingPathComponent("A.swift")
        let fileB = deepDir.appendingPathComponent("B.swift")
        let readme = repo.appendingPathComponent("README.md")
        let tempFile = deepDir.appendingPathComponent("notes.tmp")
        let outsideFile = outside.appendingPathComponent("ext.swift")
        for url in [fileA, fileB, readme, tempFile, outsideFile] {
            try Data("content".utf8).write(to: url)
        }

        let changes: [GitFileChange] = [
            GitFileChange(path: "PiCode/Features/Inspector/B.swift", status: .modified, additions: 10, deletions: 2),
            GitFileChange(path: "PiCode/Features/Inspector/A.swift", status: .added, additions: 5, deletions: 0),
            GitFileChange(path: "README.md", status: .modified, additions: 1, deletions: 1),
            GitFileChange(path: "PiCode/Features/Inspector/notes.tmp", status: .untracked, additions: 3, deletions: 0),
            GitFileChange(path: outsideFile.path, status: .modified, additions: 7, deletions: 0),
            GitFileChange(path: "PiCode/Features/Inspector/Ghost.swift", status: .modified, additions: 2, deletions: 0)
        ]

        let built = ChangesFileTreeBuilder.build(
            changes: changes,
            source: .sessionWrite,
            repoRoot: canonicalRepo,
            projectPath: canonicalRepo,
            temporaryRoots: []
        )

        XCTAssertEqual(built.eligibleCount, 3)
        XCTAssertEqual(built.excludedChanges.count, 3)
        XCTAssertEqual(built.roots.count, 2) // 1 compacted folder + 1 root file

        // Directories sort before root files
        guard case .directory(let rel, let display, let children, let count, let add, let del) = built.roots[0].kind else {
            return XCTFail("Expected compacted directory node first")
        }
        XCTAssertEqual(rel, "PiCode/Features/Inspector")
        XCTAssertEqual(display, "PiCode/Features/Inspector")
        XCTAssertEqual(count, 2)
        XCTAssertEqual(add, 15)
        XCTAssertEqual(del, 2)
        XCTAssertEqual(children.count, 2)

        guard case .file(_, let firstFile, _) = children[0].kind,
              case .file(_, let secondFile, _) = children[1].kind else {
            return XCTFail("Expected sorted file children")
        }
        XCTAssertEqual(firstFile.relativePath, "PiCode/Features/Inspector/A.swift")
        XCTAssertEqual(secondFile.relativePath, "PiCode/Features/Inspector/B.swift")

        guard case .file(_, let rootFile, _) = built.roots[1].kind else {
            return XCTFail("Expected README.md at root after directory")
        }
        XCTAssertEqual(rootFile.relativePath, "README.md")

        // Modified directory ancestors
        let modifiedDirs = ChangesFileTreeBuilder.modifiedDirectoryPaths(
            for: [CanonicalPath.of(fileA.path)],
            repoRoot: canonicalRepo
        )
        XCTAssertTrue(modifiedDirs.contains(CanonicalPath.of(deepDir.path)))
        XCTAssertTrue(modifiedDirs.contains(CanonicalPath.of(repo.appendingPathComponent("PiCode/Features").path)))
        XCTAssertTrue(modifiedDirs.contains(CanonicalPath.of(repo.appendingPathComponent("PiCode").path)))
        XCTAssertFalse(modifiedDirs.contains(canonicalRepo))
    }

    func testAllFilesDirectoryListingAndSearchExcludeTempAndSymlinkEscapes() throws {
        let (_, repo, outside, cleanup) = try makeSandbox()
        defer { cleanup() }

        let canonicalRepo = CanonicalPath.of(repo.path)
        let srcDir = repo.appendingPathComponent("src", isDirectory: true)
        let tmpDir = repo.appendingPathComponent(".tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let mainSwift = srcDir.appendingPathComponent("Main.swift")
        let tempFile = srcDir.appendingPathComponent("Main.swift.tmp")
        let hiddenTmp = tmpDir.appendingPathComponent("Main.swift")
        let outsideFile = outside.appendingPathComponent("Main.swift")
        for url in [mainSwift, tempFile, hiddenTmp, outsideFile] {
            try Data("print(1)".utf8).write(to: url)
        }
        try FileManager.default.createSymbolicLink(
            at: srcDir.appendingPathComponent("LinkedMain.swift"),
            withDestinationURL: outsideFile
        )

        let rootChildren = RepoFileTreePolicy.eligibleDirectoryChildren(
            of: canonicalRepo,
            repoRoot: canonicalRepo,
            includeHidden: true,
            temporaryRoots: []
        )
        XCTAssertEqual(rootChildren.map(\.name), ["src"])

        let srcChildren = RepoFileTreePolicy.eligibleDirectoryChildren(
            of: srcDir.path,
            repoRoot: canonicalRepo,
            includeHidden: true,
            temporaryRoots: []
        )
        XCTAssertEqual(srcChildren.map(\.name), ["Main.swift"])

        let searchHits = RepoFileTreePolicy.searchEligibleFiles(
            repoRoot: canonicalRepo,
            query: "main",
            includeHidden: true,
            temporaryRoots: []
        )
        XCTAssertEqual(searchHits.map(\.name), ["Main.swift"])
    }

    func testReviewSplitLayoutMountsAtWideAndNarrowWidths() throws {
        let suiteName = "picode-review-split-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let (_, repo, _, cleanup) = try makeSandbox()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            cleanup()
        }

        let srcDir = repo.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try Data("export const app = 1;\n".utf8).write(to: srcDir.appendingPathComponent("App.tsx"))
        try Data(".app { color: red; }\n".utf8).write(to: srcDir.appendingPathComponent("App.css"))

        let preferences = PreferencesStore(defaults: defaults)
        let drafts = DraftStore(fileURL: repo.appendingPathComponent("drafts.json"))
        let catalog = SessionCatalogDatabase(url: repo.appendingPathComponent("sessions.db"))
        let state = AppState(preferences: preferences, drafts: drafts, catalog: catalog)
        let installation = HarnessInstallation(
            harnessID: .pi,
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            version: "1.0.0",
            origin: "test"
        )
        let controller = PiSessionController(
            projectPath: repo.path,
            sessionFile: nil,
            isSidecar: false,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )
        controller.configureForPreview(
            sessionName: "Split Review Test",
            sessionId: "sr-1",
            connection: .connected,
            items: [
                TranscriptItem(
                    id: "edit-1",
                    kind: .toolCall,
                    text: "edit",
                    toolCallId: "edit-1",
                    toolName: "edit",
                    toolArguments: .object([
                        "path": .string("src/App.tsx"),
                        "oldText": .string("export const app = 0;"),
                        "newText": .string("export const app = 1;")
                    ]),
                    toolStatus: .success
                )
            ],
            git: GitRepositoryState(
                isRepository: true,
                root: repo.path,
                branch: "main",
                changes: [
                    GitFileChange(path: "src/App.tsx", status: .modified, hasUnstagedChanges: true, additions: 1, deletions: 1),
                    GitFileChange(path: "src/App.css", status: .added, hasStagedChanges: true, additions: 1, deletions: 0)
                ]
            )
        )

        let host = NSHostingView(rootView: ChangesPane(state: state, controller: controller))
        host.frame = NSRect(x: 0, y: 0, width: 820, height: 540)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.width, 820)

        host.frame = NSRect(x: 0, y: 0, width: 360, height: 540)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.width, 360)
    }

    func testReviewWidthNegotiationAllowsUpToReviewCapAndExpandsGently() throws {
        let suiteName = "picode-review-width-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let (_, repo, _, cleanup) = try makeSandbox()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            cleanup()
        }

        let normalCap = AppState.maxInspectorWidth(
            windowWidth: 1600,
            sidebarVisible: true,
            sidebarWidth: 268,
            isReviewActive: false
        )
        let reviewCap = AppState.maxInspectorWidth(
            windowWidth: 1600,
            sidebarVisible: true,
            sidebarWidth: 268,
            isReviewActive: true
        )
        XCTAssertEqual(normalCap, AppState.maxInspectorWidthCap)
        XCTAssertEqual(reviewCap, 1012)
        XCTAssertGreaterThan(reviewCap, normalCap)

        let preferences = PreferencesStore(defaults: defaults)
        let drafts = DraftStore(fileURL: repo.appendingPathComponent("drafts.json"))
        let catalog = SessionCatalogDatabase(url: repo.appendingPathComponent("sessions.db"))
        let state = AppState(preferences: preferences, drafts: drafts, catalog: catalog)
        let installation = HarnessInstallation(
            harnessID: .pi,
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            version: "1.0.0",
            origin: "test"
        )
        let controller = PiSessionController(
            projectPath: repo.path,
            sessionFile: nil,
            isSidecar: false,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )
        let sessionRef = SessionRef(
            id: "review-width-1",
            sessionId: "review-width-1",
            filePath: nil,
            name: "Review Width",
            cwd: repo.path,
            createdAt: Date(),
            updatedAt: Date(),
            messageCount: 0,
            firstUserMessage: nil,
            isPinned: false,
            harnessID: .pi
        )
        let project = ProjectGroup(
            id: repo.path,
            path: repo.path,
            name: "MyRepo",
            sessions: [sessionRef],
            isPinned: false,
            trustState: .trusted,
            workingDirectory: repo.path,
            addedAt: Date()
        )
        let key = sessionRef.controllerKey
        state.configureForPreview(
            phase: .ready,
            projects: [project],
            expandedProjects: [repo.path],
            selectedProjectPath: repo.path,
            selectedSessionKey: key,
            controllers: [key: controller]
        )

        state.windowWidth = 1440
        state.sidebarWidth = 268
        state.isSidebarVisible = true
        state.inspectorWidth = 420
        state.inspectorPreferredWidth = 420
        let revBefore = state.splitDiffExpandRevision

        state.openReviewTab()

        XCTAssertTrue(state.isInspectorVisible)
        XCTAssertTrue(state.isReviewTabActiveInInspector)
        XCTAssertTrue(state.isSidebarVisible, "Review room expansion should never collapse the left sidebar")
        XCTAssertEqual(state.inspectorPreferredWidth, AppState.idealReviewInspectorWidth)
        XCTAssertEqual(state.inspectorExpandTargetWidth, AppState.idealReviewInspectorWidth)
        XCTAssertGreaterThan(state.splitDiffExpandRevision, revBefore)
    }
}
