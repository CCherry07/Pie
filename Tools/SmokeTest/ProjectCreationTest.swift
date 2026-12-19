//
//  ProjectCreationTest.swift
//  PiCode Smoke Test
//
//  Verifies ProjectCreatorService validation/directory creation/git init,
//  PreferencesStore empty-project persistence, and ProjectGroup recency sorting.
//

import Foundation

@MainActor private var failures = 0
@MainActor private var assertions = 0

@MainActor private func expect(_ condition: Bool, _ message: String) {
    assertions += 1
    if !condition {
        fputs("FAIL: \(message)\n", stderr)
        failures += 1
    }
}

@MainActor private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
    assertions += 1
    if actual != expected {
        fputs("FAIL: \(message) — expected \(expected), got \(actual)\n", stderr)
        failures += 1
    }
}

@main
@MainActor
struct ProjectCreationTest {
    static func main() async {
        print("Running project creation tests...")
        let fm = FileManager.default
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("picode-project-creation-test-\(UUID().uuidString)")
        try! fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let parentDir = tempRoot.path

        // 1. Validation edge cases
        expectEqual(
            ProjectCreatorService.validate(name: "   ", parentDirectory: parentDir),
            .failure(.emptyName),
            "whitespace-only name rejected as empty"
        )
        expectEqual(
            ProjectCreatorService.validate(name: ".", parentDirectory: parentDir),
            .failure(.invalidName),
            "dot name rejected"
        )
        expectEqual(
            ProjectCreatorService.validate(name: "..", parentDirectory: parentDir),
            .failure(.invalidName),
            "double-dot name rejected"
        )
        expectEqual(
            ProjectCreatorService.validate(name: "foo/bar", parentDirectory: parentDir),
            .failure(.invalidName),
            "slash in name rejected"
        )
        expectEqual(
            ProjectCreatorService.validate(name: "foo:bar", parentDirectory: parentDir),
            .failure(.invalidName),
            "colon in name rejected"
        )
        expectEqual(
            ProjectCreatorService.validate(name: "demo", parentDirectory: tempRoot.appendingPathComponent("missing").path),
            .failure(.parentMissing),
            "missing parent directory rejected"
        )

        let existingPath = tempRoot.appendingPathComponent("already-here").path
        try! fm.createDirectory(atPath: existingPath, withIntermediateDirectories: false)
        expectEqual(
            ProjectCreatorService.validate(name: "already-here", parentDirectory: parentDir),
            .failure(.alreadyExists(path: CanonicalPath.of(existingPath))),
            "existing directory collision rejected"
        )

        let validResult = ProjectCreatorService.validate(name: "  my-app  ", parentDirectory: parentDir)
        let expectedValidPath = CanonicalPath.of(tempRoot.appendingPathComponent("my-app").path)
        expectEqual(validResult, .success(expectedValidPath), "trimmed valid name resolves to canonical path")

        // 2. Create with git init
        do {
            let created = try await ProjectCreatorService.create(
                name: "  git-demo  ",
                parentDirectory: parentDir,
                initializeGit: true
            )
            let expectedPath = CanonicalPath.of(tempRoot.appendingPathComponent("git-demo").path)
            expectEqual(created.path, expectedPath, "created path matches canonical path")
            expect(created.gitInitialized, "git init succeeds")
            expect(created.gitWarning == nil, "no git warning on successful init")

            var isDir: ObjCBool = false
            expect(fm.fileExists(atPath: created.path, isDirectory: &isDir) && isDir.boolValue, "project folder exists")
            var isGitDir: ObjCBool = false
            let gitDirPath = (created.path as NSString).appendingPathComponent(".git")
            expect(fm.fileExists(atPath: gitDirPath, isDirectory: &isGitDir) && isGitDir.boolValue, ".git directory created")
        } catch {
            expect(false, "create with git init threw unexpected error: \(error)")
        }

        // 3. Create without git init
        do {
            let created = try await ProjectCreatorService.create(
                name: "plain-demo",
                parentDirectory: parentDir,
                initializeGit: false
            )
            expect(!created.gitInitialized, "gitInitialized is false when disabled")
            expect(created.gitWarning == nil, "no git warning when git init disabled")
            let gitDirPath = (created.path as NSString).appendingPathComponent(".git")
            expect(!fm.fileExists(atPath: gitDirPath), ".git is not created when disabled")
        } catch {
            expect(false, "create without git init threw unexpected error: \(error)")
        }

        // 4. PreferencesStore persistence for empty added projects & default parent folder
        let suiteName = "picode.project.creation.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = Date(timeIntervalSince1970: 1_766_000_000)
        let demoPath = CanonicalPath.of(tempRoot.appendingPathComponent("git-demo").path)
        let prefs1 = PreferencesStore(defaults: defaults)
        prefs1.rememberAddedProject(demoPath, at: now)
        prefs1.defaultNewProjectParentPath = CanonicalPath.of(parentDir)
        prefs1.persist()

        let prefs2 = PreferencesStore(defaults: defaults)
        expectEqual(
            prefs2.addedProjectDates[demoPath]?.timeIntervalSince1970,
            now.timeIntervalSince1970,
            "addedProjectDates persists across reload"
        )
        expectEqual(
            prefs2.defaultNewProjectParentPath,
            CanonicalPath.of(parentDir),
            "defaultNewProjectParentPath persists across reload"
        )

        prefs2.forgetAddedProject(demoPath)
        let prefs3 = PreferencesStore(defaults: defaults)
        expect(prefs3.addedProjectDates[demoPath] == nil, "forgetAddedProject removes persisted project")

        // 5. Empty newly added project sorts ahead of older session-backed project
        let olderSession = SessionRef(
            id: "old",
            sessionId: "old",
            filePath: nil,
            name: "Old",
            cwd: "/tmp/old",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            messageCount: 2,
            firstUserMessage: nil,
            parentSession: nil,
            isPinned: false
        )
        let oldProject = ProjectGroup(
            id: "/tmp/old",
            path: "/tmp/old",
            name: "old",
            sessions: [olderSession],
            isPinned: false
        )
        let freshEmptyProject = ProjectGroup(
            id: demoPath,
            path: demoPath,
            name: "git-demo",
            sessions: [],
            isPinned: false,
            addedAt: now
        )
        expect(
            freshEmptyProject.mostRecentActivity > oldProject.mostRecentActivity,
            "newly added empty project sorts ahead of older session-backed project"
        )

        if failures > 0 {
            fputs("FAILED: \(failures) failure(s) out of \(assertions) assertion(s)\n", stderr)
            exit(1)
        }
        print("PASS: \(assertions) assertion(s) passed")
    }
}
