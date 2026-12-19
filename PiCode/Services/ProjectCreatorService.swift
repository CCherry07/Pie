//
//  ProjectCreatorService.swift
//  PiCode
//
//  Creates a brand-new local project directory and optionally initializes a Git
//  repository in it. Never invokes a shell (`sh -c`).
//

import Foundation

enum ProjectCreationError: LocalizedError, Equatable, Sendable {
    case emptyName
    case invalidName
    case parentMissing
    case alreadyExists(path: String)
    case creationFailed(String)

    var errorDescription: String? {
        switch self {
        case .emptyName:
            return L10n.string("Project name cannot be empty.")
        case .invalidName:
            return L10n.string("Project name cannot contain path separators or be '.' or '..'.")
        case .parentMissing:
            return L10n.string("The chosen parent folder does not exist.")
        case .alreadyExists(let path):
            let name = URL(fileURLWithPath: path).lastPathComponent
            return L10n.string("A file or folder named “\(name)” already exists there.")
        case .creationFailed(let detail):
            return L10n.string("Could not create project folder: \(detail)")
        }
    }
}

struct CreatedProject: Equatable, Sendable {
    var path: String
    var gitInitialized: Bool
    var gitWarning: String?
}

enum ProjectCreatorService {
    /// Validates a proposed project name inside `parentDirectory` and returns
    /// the canonical destination path if creation is allowed.
    static func validate(name: String, parentDirectory: String) -> Result<String, ProjectCreationError> {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.emptyName) }
        if trimmed == "." || trimmed == ".."
            || trimmed.contains("/") || trimmed.contains(":") || trimmed.contains("\0") {
            return .failure(.invalidName)
        }

        let canonicalParent = CanonicalPath.of(parentDirectory)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonicalParent, isDirectory: &isDir),
              isDir.boolValue else {
            return .failure(.parentMissing)
        }

        let destination = URL(fileURLWithPath: canonicalParent)
            .appendingPathComponent(trimmed, isDirectory: true)
            .path
        let canonicalDestination = CanonicalPath.of(destination)
        if FileManager.default.fileExists(atPath: canonicalDestination) {
            return .failure(.alreadyExists(path: canonicalDestination))
        }
        return .success(canonicalDestination)
    }

    /// Creates the folder on disk and optionally runs `/usr/bin/git init`.
    /// A git-init failure is returned as a non-fatal warning so the newly
    /// created folder can still be opened immediately.
    static func create(
        name: String,
        parentDirectory: String,
        initializeGit: Bool,
        gitExecutable: URL = URL(fileURLWithPath: "/usr/bin/git")
    ) async throws -> CreatedProject {
        let destination: String
        switch validate(name: name, parentDirectory: parentDirectory) {
        case .success(let path):
            destination = path
        case .failure(let error):
            throw error
        }

        do {
            try FileManager.default.createDirectory(
                atPath: destination,
                withIntermediateDirectories: false
            )
        } catch {
            throw ProjectCreationError.creationFailed(error.localizedDescription)
        }

        let canonicalPath = CanonicalPath.of(destination)
        guard initializeGit else {
            return CreatedProject(path: canonicalPath, gitInitialized: false, gitWarning: nil)
        }

        let gitResult = await runGitInit(at: canonicalPath, executable: gitExecutable)
        if gitResult.exitCode == 0 {
            return CreatedProject(path: canonicalPath, gitInitialized: true, gitWarning: nil)
        }
        let detail = gitResult.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = detail.isEmpty
            ? L10n.string("Folder created, but git init failed.")
            : L10n.string("Folder created, but git init failed: \(detail)")
        return CreatedProject(path: canonicalPath, gitInitialized: false, gitWarning: message)
    }

    private static func runGitInit(at directory: String, executable: URL) async -> (exitCode: Int32, stderr: String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executable
                process.arguments = ["-C", directory, "init"]
                process.standardInput = FileHandle.nullDevice
                let out = Pipe()
                let err = Pipe()
                process.standardOutput = out
                process.standardError = err

                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: (-1, error.localizedDescription))
                    return
                }

                _ = try? out.fileHandleForReading.readToEnd()
                let errData = (try? err.fileHandleForReading.readToEnd()) ?? Data()
                process.waitUntilExit()
                let errText = String(data: errData, encoding: .utf8) ?? ""
                continuation.resume(returning: (process.terminationStatus, errText))
            }
        }
    }
}
