//
//  MultiRepoWorkspaceTests.swift
//  PiCodeTests
//
//  Comprehensive tests for single-project multi-repository support:
//  - `PiWorkspacesService` & `ProjectIdentity` (`workspaces.json` parity, FNV-1a bucket parity)
//  - v4 JSONL workspace header decoding, collision-free `SessionIndex` grouping & SQLite v4 cache
//  - `HarnessLaunch` multi-root CLI argument construction (`--workspace`, `--cwd`, `--add-dir`)
//  - `ProjectFileIndex.search(roots:query:limit:)` cross-root `@` file lookup
//  - `GitRepositoryDiscoveryService` (explicit multi-root, dedup, non-Git parent shallow scan,
//    symlink-cycle safety, basename disambiguation, cross-repo `GitFileChange.id` uniqueness)
//  - Multi-repo Turn Checkpoints (capture, preview, exact delta restore, multi-repo Undo)
//  - Multi-repo Worktree Groups (atomic creation, rollback on failure, catalog store, safety audit, cleanup)
//

import Foundation
import SQLite3
import XCTest
@testable import Pie

final class MultiRepoWorkspaceTests: XCTestCase {

    // MARK: - Helpers

    private static func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func makeTempGitRepo(at url: URL? = nil, readme: String = "hello\n") async throws -> URL {
        let root = try url ?? makeTempDir(prefix: "picode-multirepo")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        func runGit(_ args: [String]) async {
            let res = await GitStatusService.runProcess(
                executable: URL(fileURLWithPath: "/usr/bin/git"),
                arguments: ["-C", root.path] + args
            )
            XCTAssertEqual(res.exitCode, 0, "git \(args.joined(separator: " ")) failed: \(res.stderr)")
        }

        await runGit(["init", "-b", "main"])
        await runGit(["config", "user.name", "Pie Test"])
        await runGit(["config", "user.email", "test@pie.local"])

        try readme.write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        await runGit(["add", "-A"])
        await runGit(["commit", "-m", "Initial commit"])
        return root
    }

    // MARK: - 1. Workspaces Store & Bucket Parity

    func testWorkspaceBucketNameParityWithPiRs() {
        // Plain safe names keep exact stem without hash.
        XCTAssertEqual(ProjectIdentity.workspaceSessionBucketName(for: "fullstack"), "--workspace-fullstack--")
        XCTAssertEqual(ProjectIdentity.workspaceSessionBucketName(for: "web_api-2"), "--workspace-web_api-2--")

        // Spaces / punctuation trigger FNV-1a 32-bit suffix matching `pi-rs`.
        let spaced = ProjectIdentity.workspaceSessionBucketName(for: "My Workspace!")
        XCTAssertTrue(spaced.hasPrefix("--workspace-My-Workspace-"))
        XCTAssertTrue(spaced.hasSuffix("--"))
        let expectedHash = String(format: "%08x", ProjectIdentity.fnv1a32("My Workspace!"))
        XCTAssertEqual(spaced, "--workspace-My-Workspace-\(expectedHash)--")

        // Pure Unicode alphanumeric stays plain-safe just like Rust `char::is_alphanumeric`.
        XCTAssertEqual(ProjectIdentity.workspaceSessionBucketName(for: "前后端联动"), "--workspace-前后端联动--")

        // Punctuation-only falls back to "preset" stem + hash.
        let punct = ProjectIdentity.workspaceSessionBucketName(for: "!!!")
        let punctHash = String(format: "%08x", ProjectIdentity.fnv1a32("!!!"))
        XCTAssertEqual(punct, "--workspace-preset-\(punctHash)--")

        // ProjectIdentity preserves `"workspace:<name>"` keys without turning them into filesystem paths.
        XCTAssertEqual(ProjectIdentity.normalizeProjectKey("workspace:fullstack"), "workspace:fullstack")
        XCTAssertTrue(ProjectIdentity.isWorkspaceProjectID("workspace:fullstack"))
        XCTAssertEqual(ProjectIdentity.workspacePresetName(fromProjectID: "workspace:fullstack"), "fullstack")
    }

    func testWorkspacesServiceLosslessRoundTripAndStrictValidation() throws {
        let agentDir = try Self.makeTempDir(prefix: "picode-agent")
        let repoA = try Self.makeTempDir(prefix: "picode-repoA")
        let repoB = try Self.makeTempDir(prefix: "picode-repoB")
        let repoC = try Self.makeTempDir(prefix: "picode-repoC")
        defer {
            try? FileManager.default.removeItem(at: agentDir)
            try? FileManager.default.removeItem(at: repoA)
            try? FileManager.default.removeItem(at: repoB)
            try? FileManager.default.removeItem(at: repoC)
        }

        // Write an object-envelope workspaces.json containing advanced pi-rs fields.
        let initialJSON = """
        {
          "$schema": "./schemas/workspaces.schema.json",
          "workspaces": [
            {
              "name": "fullstack",
              "primaryRoot": "\(repoA.path)",
              "roots": [
                "\(repoB.path)"
              ],
              "confineToRoots": true,
              "default": true,
              "description": "Web + API",
              "instructions": "Keep contracts in sync.",
              "instructionsFile": "WORKSPACE.md",
              "baseRef": "origin/main",
              "allowlistedBuildCommands": ["cargo test", "swift test"],
              "settings": {
                "defaultThinkingLevel": "high"
              }
            }
          ]
        }
        """
        let fileURL = PiWorkspacesService.fileURL(agentDirectory: agentDir)
        try initialJSON.write(to: fileURL, atomically: true, encoding: .utf8)

        let loaded = try PiWorkspacesService.load(agentDirectory: agentDir)
        XCTAssertTrue(loaded.usesObjectEnvelope)
        XCTAssertEqual(loaded.schema, "./schemas/workspaces.schema.json")
        XCTAssertEqual(loaded.workspaces.count, 1)
        XCTAssertEqual(loaded.workspaces[0].baseRef, "origin/main")
        XCTAssertEqual(loaded.workspaces[0].allowlistedBuildCommands, ["cargo test", "swift test"])
        XCTAssertEqual(loaded.workspaces[0].settings?["defaultThinkingLevel"]?.stringValue, "high")

        // Partial update via Pie UI (adding repoC & renaming) must preserve untouched fields.
        let edited = WorkspacePreset(
            name: "fullstack-v2",
            primaryRoot: repoA.path,
            roots: [
                WorkspacePresetRootEntry(path: repoB.path),
                WorkspacePresetRootEntry(name: "shared", path: repoC.path, description: "Shared schemas")
            ],
            confineToRoots: true,
            isDefault: true,
            description: "Web + API + Shared",
            instructions: "Keep contracts in sync."
        )
        let afterUpsert = try PiWorkspacesService.upsert(
            edited,
            replacingName: "fullstack",
            verifyDirectoriesExist: true,
            agentDirectory: agentDir
        )
        XCTAssertEqual(afterUpsert.workspaces.count, 1)
        let reloaded = try PiWorkspacesService.load(agentDirectory: agentDir)
        let saved = try XCTUnwrap(reloaded.preset(named: "fullstack-v2"))
        XCTAssertEqual(saved.roots.count, 2)
        XCTAssertEqual(saved.instructionsFile, "WORKSPACE.md")
        XCTAssertEqual(saved.baseRef, "origin/main")
        XCTAssertEqual(saved.allowlistedBuildCommands, ["cargo test", "swift test"])
        XCTAssertEqual(saved.settings?["defaultThinkingLevel"]?.stringValue, "high")

        // Bare array envelope is also supported and preserved.
        let arrayJSON = """
        [
          {
            "name": "bare-array",
            "primaryRoot": "\(repoA.path)",
            "roots": ["\(repoB.path)"]
          }
        ]
        """
        let arrayDoc = try PiWorkspacesService.parse(data: Data(arrayJSON.utf8))
        XCTAssertFalse(arrayDoc.usesObjectEnvelope)
        XCTAssertEqual(arrayDoc.workspaces.first?.name, "bare-array")

        // Strict deny_unknown_fields validation rejects unknown keys.
        let unknownKeyJSON = """
        {
          "workspaces": [
            {
              "name": "bad",
              "primaryRoot": "\(repoA.path)",
              "pieOnlyCustomField": true
            }
          ]
        }
        """
        XCTAssertThrowsError(try PiWorkspacesService.parse(data: Data(unknownKeyJSON.utf8)))

        // Deleting a preset removes only that entry.
        let afterDelete = try PiWorkspacesService.delete(named: "fullstack-v2", agentDirectory: agentDir)
        XCTAssertTrue(afterDelete.workspaces.isEmpty)
    }

    // MARK: - 2. v4 JSONL Decoding, Collision-Free Grouping & SQLite v4

    func testV4HeaderDecodingGroupingAndSQLiteV4RoundTrip() throws {
        let tempRoot = try Self.makeTempDir(prefix: "picode-index")
        let agentDir = tempRoot.appendingPathComponent("agent", isDirectory: true)
        let repoA = tempRoot.appendingPathComponent("frontend", isDirectory: true)
        let repoB = tempRoot.appendingPathComponent("backend", isDirectory: true)
        let dbURL = tempRoot.appendingPathComponent("sessions.db")
        try FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let canonicalA = CanonicalPath.of(repoA.path)
        let canonicalB = CanonicalPath.of(repoB.path)

        let preset = WorkspacePreset(
            name: "fullstack",
            primaryRoot: canonicalA,
            roots: [WorkspacePresetRootEntry(name: "backend", path: canonicalB)],
            confineToRoots: true
        )

        // Write a real v4 JSONL session with `metadata["pi-rs.workspace"]` + `pi-rs.workspace-preset`.
        let wsBucket = agentDir
            .appendingPathComponent("sessions", isDirectory: true)
            .appendingPathComponent(PiPaths.workspacePresetBucketName(for: "fullstack"), isDirectory: true)
        try FileManager.default.createDirectory(at: wsBucket, withIntermediateDirectories: true)
        let wsSessionURL = wsBucket.appendingPathComponent("ws-1.jsonl")
        let wsJSONL = """
        {"kind":"header","version":4,"id":"ws-1","createdAt":1766365200000,"cwd":"\(canonicalA)","metadata":{"pi-rs.workspace-preset":"fullstack","pi-rs.workspace-confine":true,"pi-rs.workspace":{"primaryRoot":"primary","executionDir":"\(canonicalA)","roots":[{"id":"primary","name":"frontend","path":"\(canonicalA)"},{"id":"backend","name":"backend","path":"\(canonicalB)"}]}}}
        {"kind":"entry","lane":"main","id":"m1","seq":1,"parentId":null,"timestamp":1766365201000,"type":"message","message":{"role":"user","content":"Update frontend and backend"}}
        """
        try wsJSONL.write(to: wsSessionURL, atomically: true, encoding: .utf8)

        let parsedWS = try XCTUnwrap(PiSessionJSONLDecoder.parseMetadata(fileURL: wsSessionURL))
        XCTAssertEqual(parsedWS.workspacePresetName, "fullstack")
        XCTAssertTrue(parsedWS.workspaceConfineToRoots)
        XCTAssertEqual(parsedWS.workspaceRoots.count, 2)
        XCTAssertEqual(parsedWS.workspaceRoots.map { $0.path }, [canonicalA, canonicalB])
        XCTAssertTrue(parsedWS.isMultiRootSession)

        // Also create a standalone folder session sharing the EXACT SAME primaryRoot `canonicalA`.
        let folderBucket = agentDir
            .appendingPathComponent("sessions", isDirectory: true)
            .appendingPathComponent(PiPaths.workspaceBucketName(for: canonicalA), isDirectory: true)
        let folderSession = SessionRef(
            id: "folder-1",
            sessionId: "folder-1",
            filePath: folderBucket.appendingPathComponent("folder-1.jsonl").path,
            name: "Standalone Frontend Chat",
            cwd: canonicalA,
            createdAt: Date(),
            updatedAt: Date(),
            messageCount: 1,
            firstUserMessage: "Fix CSS",
            parentSession: nil
        )

        // Grouping must produce 2 DISTINCT ProjectGroups with zero ID collision.
        let groups: [ProjectGroup] = SessionIndex.groupByProject(
            [parsedWS, folderSession],
            workspacePresets: [preset],
            agentDirectory: agentDir
        )
        XCTAssertEqual(groups.count, 2)
        let wsGroup = try XCTUnwrap(groups.first(where: { $0.id == "workspace:fullstack" }))
        let folderGroup = try XCTUnwrap(groups.first(where: { $0.id == canonicalA }))
        XCTAssertTrue(wsGroup.isWorkspace)
        XCTAssertTrue(wsGroup.isMultiRoot)
        XCTAssertEqual(wsGroup.sessions.map { $0.id }, ["ws-1"])
        XCTAssertEqual(wsGroup.roots.map { $0.path }, [canonicalA, canonicalB])
        XCTAssertFalse(folderGroup.isWorkspace)
        XCTAssertEqual(folderGroup.sessions.map { $0.id }, ["folder-1"])

        // Pre-seed a legacy v3 SQLite file to verify v4 cleanly drops/recreates it.
        do {
            var legacyDB: OpaquePointer?
            XCTAssertEqual(sqlite3_open(dbURL.path, &legacyDB), SQLITE_OK)
            XCTAssertEqual(sqlite3_exec(legacyDB, "PRAGMA user_version = 3; CREATE TABLE projects (path TEXT PRIMARY KEY, name TEXT);", nil, nil, nil), SQLITE_OK)
            sqlite3_close(legacyDB)
        }

        // Open v4 SessionCatalogDatabase, save both groups, flush, and reload cleanly.
        let catalog = SessionCatalogDatabase(url: dbURL)
        catalog.save(projects: groups)
        catalog.flush()

        let reloadedGroups = catalog.loadProjects()
        XCTAssertEqual(reloadedGroups.count, 2)
        let reloadedWS = try XCTUnwrap(reloadedGroups.first(where: { $0.id == "workspace:fullstack" }))
        XCTAssertEqual(reloadedWS.workspacePresetName, "fullstack")
        XCTAssertEqual(reloadedWS.roots.map(\.path), [canonicalA, canonicalB])
        XCTAssertEqual(reloadedWS.sessions.first?.workspacePresetName, "fullstack")
        XCTAssertEqual(reloadedWS.sessions.first?.workspaceRoots.count, 2)
        XCTAssertEqual(reloadedWS.sessions.first?.workspaceConfineToRoots, true)
    }

    // MARK: - 3. HarnessLaunch Multi-Root CLI Arguments

    func testHarnessLaunchMultiRootArguments() throws {
        let piDescriptor = try XCTUnwrap(HarnessDescriptor.all.first(where: { $0.id == .pi }))

        // Brand-new workspace preset session with worktree cwd override.
        let presetArgs = HarnessLaunch.piFamilyArguments(
            for: piDescriptor,
            sessionFile: nil,
            sessionDirectory: "/tmp/sessions/--workspace-fullstack--",
            workspacePreset: "fullstack",
            additionalDirectories: [],
            workingDirectoryOverride: "/tmp/wt/frontend",
            systemPrompt: nil,
            model: nil,
            trustArguments: [],
            extra: []
        )
        XCTAssertTrue(presetArgs.contains("--workspace"))
        XCTAssertTrue(presetArgs.contains("fullstack"))
        XCTAssertTrue(presetArgs.contains("--cwd"))
        XCTAssertTrue(presetArgs.contains("/tmp/wt/frontend"))
        XCTAssertTrue(presetArgs.contains("--session-dir"))

        // Brand-new multi-repo worktree session using --cwd + repeated --add-dir.
        let addDirArgs = HarnessLaunch.piFamilyArguments(
            for: piDescriptor,
            sessionFile: nil,
            sessionDirectory: "/tmp/sessions/--workspace-fullstack--",
            workspacePreset: nil,
            additionalDirectories: ["/tmp/wt/backend", "/tmp/shared"],
            workingDirectoryOverride: "/tmp/wt/frontend",
            systemPrompt: nil,
            model: nil,
            trustArguments: [],
            extra: []
        )
        XCTAssertFalse(addDirArgs.contains("--workspace"))
        XCTAssertEqual(addDirArgs.filter { $0 == "--add-dir" }.count, 2)
        XCTAssertTrue(addDirArgs.contains("/tmp/wt/backend"))
        XCTAssertTrue(addDirArgs.contains("/tmp/shared"))
        XCTAssertTrue(addDirArgs.contains("--cwd"))

        // Resuming an existing session omits --workspace and --add-dir so pi-rs restores header metadata.
        let resumeArgs = HarnessLaunch.piFamilyArguments(
            for: piDescriptor,
            sessionFile: "/tmp/sessions/--workspace-fullstack--/s1.jsonl",
            sessionDirectory: "/tmp/sessions/--workspace-fullstack--",
            workspacePreset: "fullstack",
            additionalDirectories: ["/tmp/other"],
            workingDirectoryOverride: "/tmp/wt/frontend",
            systemPrompt: nil,
            model: "sonnet",
            trustArguments: [],
            extra: []
        )
        XCTAssertTrue(resumeArgs.contains("--session"))
        XCTAssertFalse(resumeArgs.contains("--workspace"))
        XCTAssertFalse(resumeArgs.contains("--add-dir"))
        XCTAssertFalse(resumeArgs.contains("--cwd"))
    }

    // MARK: - 4. Multi-Root File Index Search (`@` Completion)

    func testProjectFileIndexSearchesAcrossMultipleRoots() async throws {
        let rootA = try Self.makeTempDir(prefix: "picode-idxA")
        let rootB = try Self.makeTempDir(prefix: "picode-idxB")
        defer {
            try? FileManager.default.removeItem(at: rootA)
            try? FileManager.default.removeItem(at: rootB)
        }

        try "export const a = 1;".write(to: rootA.appendingPathComponent("Router.ts"), atomically: true, encoding: .utf8)
        try "pub struct Router;".write(to: rootB.appendingPathComponent("Router.rs"), atomically: true, encoding: .utf8)

        let roots = [
            WorkspaceRootDescriptor(id: "primary", name: "web", path: CanonicalPath.of(rootA.path), isPrimary: true),
            WorkspaceRootDescriptor(id: "api", name: "api", path: CanonicalPath.of(rootB.path), isPrimary: false)
        ]

        let matches = await ProjectFileIndex.shared.search(roots: roots, query: "Router", limit: 10)
        XCTAssertEqual(matches.count, 2)
        let webMatch = try XCTUnwrap(matches.first(where: { $0.root.id == "primary" }))
        let apiMatch = try XCTUnwrap(matches.first(where: { $0.root.id == "api" }))
        XCTAssertTrue(webMatch.root.isPrimary)
        XCTAssertEqual(webMatch.node.name, "Router.ts")
        XCTAssertFalse(apiMatch.root.isPrimary)
        XCTAssertEqual(apiMatch.node.name, "Router.rs")
        XCTAssertEqual(CanonicalPath.of(apiMatch.node.path), CanonicalPath.of(rootB.appendingPathComponent("Router.rs").path))
    }

    // MARK: - 5. Git Repository Discovery, Non-Git Parent Scan & Disambiguation

    func testGitDiscoveryExplicitMultiRootAndNonGitParentShallowScan() async throws {
        let container = try Self.makeTempDir(prefix: "picode-parent")
        defer { try? FileManager.default.removeItem(at: container) }

        // Create two nested git repos with colliding basenames (`frontend/app` and `mobile/app`),
        // plus a ignored `node_modules/fake-repo` and a cyclic symlink to verify loop safety.
        let repo1 = try await Self.makeTempGitRepo(
            at: container.appendingPathComponent("frontend/app", isDirectory: true),
            readme: "frontend v1\n"
        )
        let repo2 = try await Self.makeTempGitRepo(
            at: container.appendingPathComponent("mobile/app", isDirectory: true),
            readme: "mobile v1\n"
        )
        _ = try await Self.makeTempGitRepo(
            at: container.appendingPathComponent("node_modules/ignored-repo", isDirectory: true),
            readme: "ignored\n"
        )
        try FileManager.default.createSymbolicLink(
            at: container.appendingPathComponent("loop-link"),
            withDestinationURL: container
        )

        // Modify README.md in BOTH repos to test cross-repo change disambiguation.
        try "frontend v2\n".write(to: repo1.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "mobile v2\n".write(to: repo2.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

        let discovery = GitRepositoryDiscoveryService()

        // Mode A: Non-Git parent folder shallow scan (`maxScanDepth = 2`).
        let parentRoot = WorkspaceRootDescriptor(
            id: "primary",
            name: container.lastPathComponent,
            path: CanonicalPath.of(container.path),
            isPrimary: true
        )
        let scanned = await discovery.workspaceState(for: [parentRoot])
        XCTAssertEqual(scanned.repositories.count, 2)
        XCTAssertTrue(scanned.isMultiRepository)
        XCTAssertTrue(scanned.isPureDiscoveredSubrepos)
        XCTAssertEqual(Set(scanned.repositories.map(\.displayName)), Set(["frontend/app", "mobile/app"]))
        XCTAssertEqual(scanned.allChanges.count, 2)
        XCTAssertEqual(Set(scanned.allChanges.map(\.id)).count, 2, "Identical relative paths across repos must have distinct IDs")

        // Mode B: Explicit multi-root workspace with two roots pointing inside the SAME repo (dedup check).
        let subFolder = repo1.appendingPathComponent("subdir", isDirectory: true)
        try FileManager.default.createDirectory(at: subFolder, withIntermediateDirectories: true)
        let explicitRoots = [
            WorkspaceRootDescriptor(id: "primary", name: "app-root", path: CanonicalPath.of(repo1.path), isPrimary: true),
            WorkspaceRootDescriptor(id: "sub", name: "app-sub", path: CanonicalPath.of(subFolder.path), isPrimary: false),
            WorkspaceRootDescriptor(id: "mobile", name: "mobile-app", path: CanonicalPath.of(repo2.path), isPrimary: false)
        ]
        let explicit = await discovery.workspaceState(for: explicitRoots)
        XCTAssertEqual(explicit.repositories.count, 2, "Duplicate checkout paths must deduplicate to one repository entry")
        XCTAssertFalse(explicit.isPureDiscoveredSubrepos)
        let repo1Entry = try XCTUnwrap(explicit.repository(forRoot: repo1.path))
        XCTAssertEqual(Set(repo1Entry.associatedRootIDs), Set(["primary", "sub"]))
    }

    // MARK: - 6. Multi-Repo Turn Checkpoints (Capture, Preview, Restore, Undo)

    func testMultiRepoTurnCheckpointCapturePreviewRestoreAndUndo() async throws {
        let repoA = try await Self.makeTempGitRepo(readme: "A-original\n")
        let repoB = try await Self.makeTempGitRepo(readme: "B-original\n")
        defer {
            try? FileManager.default.removeItem(at: repoA)
            try? FileManager.default.removeItem(at: repoB)
        }

        let canonA = CanonicalPath.of(repoA.path)
        let canonB = CanonicalPath.of(repoB.path)
        let sessionKey = "multi-repo-session-\(UUID().uuidString)"
        let service = GitCheckpointService()

        // 1. Capture pre-turn snapshots across both repos.
        let beforeMap = await service.captureSnapshots(
            directories: [canonA, canonB],
            sessionKey: sessionKey,
            label: "t0-before"
        )
        XCTAssertEqual(beforeMap.count, 2)
        let beforeA = try XCTUnwrap(beforeMap[canonA])

        // 2. Simulate agent editing README.md in repoA and adding a brand-new file in repoB.
        try "A-edited-by-agent\n".write(to: repoA.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        let newFileB = repoB.appendingPathComponent("Generated.txt")
        try "new artifact\n".write(to: newFileB, atomically: true, encoding: .utf8)

        let afterMap = await service.captureSnapshots(
            directories: [canonA, canonB],
            sessionKey: sessionKey,
            label: "t0-after"
        )
        XCTAssertEqual(afterMap.count, 2)

        let record = TurnCheckpointRecord(
            id: "cp1",
            sessionKey: sessionKey,
            directory: canonA,
            turnIndex: 0,
            forkEntryId: nil,
            promptPreview: "Edit both repos",
            beforeRef: beforeA.refName,
            beforeTreeSHA: beforeA.treeSHA,
            beforeHeadSHA: beforeA.headSHA,
            afterRef: afterMap[canonA]?.refName,
            afterTreeSHA: afterMap[canonA]?.treeSHA,
            afterHeadSHA: afterMap[canonA]?.headSHA,
            skippedLargeUntrackedPaths: [],
            createdAt: Date(),
            repoSnapshots: beforeMap,
            afterRepoSnapshots: afterMap
        )
        XCTAssertTrue(record.isMultiRepository)
        XCTAssertTrue(record.hasWorkspaceDiff)

        let displayNames = [canonA: "frontend", canonB: "backend"]

        // 3. Preview restore must report repo-qualified changes across BOTH repos.
        let preview = try await service.previewRestore(
            checkpoint: record,
            concurrentActiveSessionCount: 0,
            repoDisplayNames: displayNames
        )
        XCTAssertEqual(preview.changes.count, 2)
        XCTAssertTrue(preview.changes.contains(where: { $0.displayPath == "frontend/README.md" && $0.kind == .restore }))
        XCTAssertTrue(preview.changes.contains(where: { $0.displayPath == "backend/Generated.txt" && $0.kind == .remove }))

        // 4. Restore checkpoint -> both repos revert cleanly.
        let restoreResult = try await service.restoreCheckpoint(
            record,
            sessionKey: sessionKey,
            captureUndoSnapshot: true,
            repoDisplayNames: displayNames
        )
        XCTAssertTrue(restoreResult.hasUndoSnapshot)
        XCTAssertEqual(restoreResult.undoSnapshotsByDirectory?.count, 2)
        XCTAssertEqual(try String(contentsOf: repoA.appendingPathComponent("README.md"), encoding: .utf8), "A-original\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: newFileB.path))

        // 5. Undo multi-repo restore -> both repos return to edited state.
        let undoMap = try XCTUnwrap(restoreResult.undoSnapshotsByDirectory)
        _ = try await service.restoreSnapshots(
            undoMap,
            sessionKey: sessionKey,
            deleteSourceRefs: true,
            repoDisplayNames: displayNames
        )
        XCTAssertEqual(try String(contentsOf: repoA.appendingPathComponent("README.md"), encoding: .utf8), "A-edited-by-agent\n")
        XCTAssertEqual(try String(contentsOf: newFileB, encoding: .utf8), "new artifact\n")

        // 6. Clean up all session refs across both repos.
        await service.deleteSessionRefs(directories: [canonA, canonB], sessionKey: sessionKey)
    }

    // MARK: - 7. Multi-Repo Worktree Groups (Create, Rollback, Safety Audit & Cleanup)

    func testMultiRepoWorktreeGroupCreateRollbackAndCleanup() async throws {
        let repoA = try await Self.makeTempGitRepo(readme: "repoA\n")
        let repoB = try await Self.makeTempGitRepo(readme: "repoB\n")
        let worktreesRoot = try Self.makeTempDir(prefix: "picode-wt-group")
        let catalogDir = try Self.makeTempDir(prefix: "picode-wt-catalog")
        defer {
            try? FileManager.default.removeItem(at: repoA)
            try? FileManager.default.removeItem(at: repoB)
            try? FileManager.default.removeItem(at: worktreesRoot)
            try? FileManager.default.removeItem(at: catalogDir)
        }

        let service = GitWorktreeService(worktreesRoot: worktreesRoot)

        // 1. Atomic rollback: invalid branch name on second target rolls back first worktree.
        do {
            _ = try await service.createWorktreeGroup(
                targets: [
                    .init(repoDisplayName: "repoA", repoDirectory: repoA.path, branchName: "feat/rollback-ok", baseRef: "main"),
                    .init(repoDisplayName: "repoB", repoDirectory: repoB.path, branchName: "invalid..branch..name", baseRef: "main")
                ],
                checkoutSubmodules: false
            )
            XCTFail("Expected invalid branch name error")
        } catch {
            let remainingA = await service.listWorktrees(in: repoA.path)
            XCTAssertEqual(remainingA.count, 1, "First worktree should have been rolled back on group failure")
        }

        // 2. Create a valid 2-repo worktree group.
        let members = try await service.createWorktreeGroup(
            targets: [
                .init(repoDisplayName: "repoA", repoDirectory: repoA.path, branchName: "feat/multi-wt", baseRef: "main"),
                .init(repoDisplayName: "repoB", repoDirectory: repoB.path, branchName: "feat/multi-wt", baseRef: "main")
            ],
            checkoutSubmodules: false
        )
        XCTAssertEqual(members.count, 2)
        for member in members {
            XCTAssertTrue(FileManager.default.fileExists(atPath: member.worktreePath))
            let id = try XCTUnwrap(GitWorktreeLocator.identity(for: member.worktreePath))
            XCTAssertEqual(id.mainRepositoryRoot, member.mainRepositoryRoot)
            XCTAssertEqual(id.branch, "feat/multi-wt")
        }

        // 3. Persist & reload WorktreeGroupRecord.
        let store = WorktreeGroupCatalogStore(storageDirectory: catalogDir)
        let record = WorktreeGroupRecord(
            primaryWorktreePath: members[0].worktreePath,
            workspacePresetName: "fullstack",
            members: members,
            createdAt: Date()
        )
        store.save(record)
        let loadedRecord = try XCTUnwrap(store.load(primaryWorktreePath: members[0].worktreePath))
        XCTAssertEqual(loadedRecord.members.count, 2)
        XCTAssertEqual(loadedRecord.workspacePresetName, "fullstack")

        // 4. Dirty second member blocks non-force group removal (neither member removed!).
        try "dirty\n".write(
            to: URL(fileURLWithPath: members[1].worktreePath).appendingPathComponent("Scratch.txt"),
            atomically: true,
            encoding: .utf8
        )
        let audits = await service.inspectGroupRemovalSafety(members: members)
        XCTAssertTrue(audits[0].safety.isClean)
        XCTAssertFalse(audits[1].safety.isClean)

        do {
            try await service.removeWorktreeGroup(members: members, force: false, deleteBranch: false)
            XCTFail("Expected dirtyWorktree error")
        } catch let error as GitWorktreeError {
            if case .dirtyWorktree(let uncommitted, _) = error {
                XCTAssertEqual(uncommitted, 1)
            } else {
                XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: members[0].worktreePath), "Clean member must remain intact when group pre-check fails")

        // 5. Force remove cleans up both worktrees and deletes both local branches.
        try await service.removeWorktreeGroup(members: members, force: true, deleteBranch: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: members[0].worktreePath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: members[1].worktreePath))
        store.remove(primaryWorktreePath: members[0].worktreePath)
        XCTAssertNil(store.load(primaryWorktreePath: members[0].worktreePath))
    }
}
