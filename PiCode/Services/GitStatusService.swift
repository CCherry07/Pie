//
//  GitStatusService.swift
//  PiCode
//
//  Read-only git inspection for the Changes inspector. PiCode never stages,
//  reverts, or commits: git remains the source of truth for repository state and
//  the agent remains responsible for edits.
//

import Foundation

struct GitEnvironmentInfo: Equatable, Sendable {
    var executablePath: String
    var version: String?
    var error: String?

    var isAvailable: Bool { version != nil && error == nil }
}

struct GitRepositoryIdentity: Equatable, Sendable {
    var root: String
    var branch: String
    var remoteURL: String?
    var effectiveUserName: String?
    var effectiveUserEmail: String?
    var localUserName: String?
    var localUserEmail: String?
}

struct GitStatusService {
    var executable: URL = URL(fileURLWithPath: "/usr/bin/git")
    /// Diff output is truncated for display; the full text stays available
    /// through "Show All".
    var maxDiffBytes = 2 * 1024 * 1024

    // MARK: - Environment & Identity

    /// Probes the configured `git` binary with `--version`.
    func environmentInfo() async -> GitEnvironmentInfo {
        let path = executable.path
        guard FileManager.default.isExecutableFile(atPath: path) else {
            return GitEnvironmentInfo(
                executablePath: path,
                version: nil,
                error: L10n.string("Executable not found at \(path).")
            )
        }
        let result = await git(["--version"])
        guard result.exitCode == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return GitEnvironmentInfo(
                executablePath: path,
                version: nil,
                error: detail.isEmpty ? L10n.string("git exited with code \(result.exitCode).") : detail
            )
        }
        let versionLine = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return GitEnvironmentInfo(
            executablePath: path,
            version: versionLine.isEmpty ? "git" : versionLine,
            error: nil
        )
    }

    /// Reads repository root, branch, primary remote URL, and effective/local author identity.
    func repositoryIdentity(for directory: String) async -> GitRepositoryIdentity? {
        guard FileManager.default.fileExists(atPath: directory) else { return nil }
        let inside = await git(["-C", directory, "rev-parse", "--is-inside-work-tree"])
        guard inside.exitCode == 0,
              inside.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true" else {
            return nil
        }

        async let rootResult = git(["-C", directory, "rev-parse", "--show-toplevel"])
        async let branchResult = git(["-C", directory, "rev-parse", "--abbrev-ref", "HEAD"])
        async let remoteResult = git(["-C", directory, "config", "--get", "remote.origin.url"])
        async let effNameResult = git(["-C", directory, "config", "--get", "user.name"])
        async let effEmailResult = git(["-C", directory, "config", "--get", "user.email"])
        async let localNameResult = git(["-C", directory, "config", "--local", "--get", "user.name"])
        async let localEmailResult = git(["-C", directory, "config", "--local", "--get", "user.email"])

        let root = await rootResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        var branch = await branchResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if branch.isEmpty || branch == "HEAD" {
            let short = await git(["-C", directory, "rev-parse", "--short", "HEAD"])
            let sha = short.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            branch = sha.isEmpty ? "(no commits)" : "detached @ \(sha)"
        }

        func trimmedOrNil(_ result: PiDiscoveryService.CommandResult) -> String? {
            guard result.exitCode == 0 else { return nil }
            let trimmed = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        return GitRepositoryIdentity(
            root: root.isEmpty ? directory : root,
            branch: branch,
            remoteURL: trimmedOrNil(await remoteResult),
            effectiveUserName: trimmedOrNil(await effNameResult),
            effectiveUserEmail: trimmedOrNil(await effEmailResult),
            localUserName: trimmedOrNil(await localNameResult),
            localUserEmail: trimmedOrNil(await localEmailResult)
        )
    }

    /// Sets or unsets repository-local `user.name` and `user.email`.
    /// Passing `nil` or empty string clears the local override so global git config applies.
    func setLocalIdentity(
        directory: String,
        userName: String?,
        userEmail: String?
    ) async -> String? {
        for (key, rawValue) in [("user.name", userName), ("user.email", userEmail)] {
            let trimmed = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmed.isEmpty {
                let result = await git(["-C", directory, "config", "--local", "--unset-all", key])
                // Exit code 5 means the key was not present — treat as clean no-op.
                if result.exitCode != 0 && result.exitCode != 5 {
                    let message = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    return message.isEmpty ? L10n.string("Could not clear local \(key).") : message
                }
            } else {
                let result = await git(["-C", directory, "config", "--local", key, trimmed])
                if result.exitCode != 0 {
                    let message = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    return message.isEmpty ? L10n.string("Could not save local \(key).") : message
                }
            }
        }
        return nil
    }

    // MARK: - Repository state

    func repositoryState(for directory: String) async -> GitRepositoryState {
        guard FileManager.default.fileExists(atPath: directory) else {
            return GitRepositoryState(isRepository: false, error: "Project folder is missing.")
        }

        let inside = await git(["-C", directory, "rev-parse", "--is-inside-work-tree"])
        guard inside.exitCode == 0, inside.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true" else {
            return GitRepositoryState(isRepository: false)
        }

        async let rootResult = git(["-C", directory, "rev-parse", "--show-toplevel"])
        async let branchResult = git(["-C", directory, "rev-parse", "--abbrev-ref", "HEAD"])
        async let statusResult = git(["-C", directory, "status", "--porcelain=v1", "-z", "--untracked-files=all"])
        async let unstaged = git(["-C", directory, "diff", "--numstat", "-z"])
        async let staged = git(["-C", directory, "diff", "--cached", "--numstat", "-z"])

        let root = await rootResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        var branch = await branchResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let status = await statusResult
        let unstagedStats = Self.parseNumstat(await unstaged.stdout)
        let stagedStats = Self.parseNumstat(await staged.stdout)

        if branch.isEmpty || branch == "HEAD" {
            let short = await git(["-C", directory, "rev-parse", "--short", "HEAD"])
            let sha = short.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            branch = sha.isEmpty ? "(no commits)" : "detached @ \(sha)"
        }

        var changes = Self.parsePorcelain(status.stdout)
        for index in changes.indices {
            let path = changes[index].path
            let stagedStat = changes[index].hasStagedChanges ? stagedStats[path] : nil
            let unstagedStat = changes[index].hasUnstagedChanges ? unstagedStats[path] : nil
            if stagedStat != nil || unstagedStat != nil {
                changes[index].additions = (stagedStat?.additions ?? 0) + (unstagedStat?.additions ?? 0)
                changes[index].deletions = (stagedStat?.deletions ?? 0) + (unstagedStat?.deletions ?? 0)
            }
        }

        return GitRepositoryState(
            isRepository: true,
            root: root.isEmpty ? directory : root,
            branch: branch,
            changes: changes,
            error: status.exitCode == 0 ? nil : status.stderr.oneLinePreview(limit: 200),
            lastUpdated: Date()
        )
    }

    // MARK: - Branches

    /// Local branches, most recently committed first.
    func branches(directory: String) async -> [String] {
        let result = await git(["-C", directory, "for-each-ref", "--sort=-committerdate",
                                "--format=%(refname:short)", "refs/heads"])
        guard result.exitCode == 0 else { return [] }
        return result.stdout.split(separator: "\n").map(String.init)
    }

    /// Switches the working tree to `branch`, creating it first when `create`.
    /// Returns git's error text on failure. Only ever run for an explicit pick
    /// in the composer's branch menu.
    func switchBranch(directory: String, to branch: String, create: Bool = false) async -> String? {
        let args = create ? ["-C", directory, "switch", "-c", branch] : ["-C", directory, "switch", branch]
        let result = await git(args)
        return result.exitCode == 0 ? nil : result.stderr.oneLinePreview(limit: 200)
    }

    // MARK: - Diffs

    func diff(
        directory: String,
        path: String,
        staged: Bool,
        ignoreWhitespace: Bool = false
    ) async -> String {
        var arguments = ["-C", directory, "diff", "--no-color"]
        if staged { arguments.append("--cached") }
        if ignoreWhitespace { arguments.append("-w") }
        arguments.append(contentsOf: ["--", path])
        let result = await git(arguments)
        if result.exitCode != 0, !result.stderr.isEmpty {
            return L10n.string("Could not read the diff for \(path):\n\(result.stderr)")
        }
        return truncate(result.stdout)
    }

    func diff(
        directory: String,
        path: String,
        source: DiffSource,
        status: GitFileChange.Status,
        ignoreWhitespace: Bool = false
    ) async -> String {
        switch source {
        case .staged:
            return await diff(directory: directory, path: path, staged: true, ignoreWhitespace: ignoreWhitespace)
        case .workingTree:
            if status == .untracked {
                return untrackedDiff(directory: directory, path: path)
            }
            return await diff(directory: directory, path: path, staged: false, ignoreWhitespace: ignoreWhitespace)
        case .sessionWrite:
            return ""
        }
    }

    /// Reads the full UTF-8 lines of the new-side file so `DiffReviewView` can
    /// expand hidden unchanged lines between hunks. Returns `nil` for binary,
    /// oversized, unreadable, or session-write diffs.
    func fileLines(directory: String, path: String, source: DiffSource) async -> [String]? {
        switch source {
        case .workingTree:
            let fullPath = path.isAbsolutePath
                ? path
                : (directory as NSString).appendingPathComponent(path)
            let resolvedURL = URL(fileURLWithPath: fullPath).resolvingSymlinksInPath()
            let values = try? resolvedURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true,
                  let size = values?.fileSize, size < maxDiffBytes,
                  let data = try? Data(contentsOf: resolvedURL),
                  !data.contains(0),
                  let text = String(data: data, encoding: .utf8) else {
                return nil
            }
            return Self.splitFileLines(text)

        case .staged:
            let relative = Self.relativePath(of: path, from: directory)
            let result = await git(["-C", directory, "show", ":\(relative)"])
            guard result.exitCode == 0,
                  result.stdout.utf8.count < maxDiffBytes,
                  !result.stdout.utf8.contains(0) else {
                return nil
            }
            return Self.splitFileLines(result.stdout)

        case .sessionWrite:
            return nil
        }
    }

    /// Applies a single-hunk unified patch using `git apply`.
    /// Returns `nil` on success, or git's stderr message on failure.
    func applyPatch(
        directory: String,
        patch: String,
        cached: Bool,
        reverse: Bool
    ) async -> String? {
        var arguments = ["-C", directory, "apply", "--whitespace=nowarn"]
        if cached { arguments.append("--cached") }
        if reverse { arguments.append("-R") }
        arguments.append("-")
        let result = await git(arguments, stdinData: Data(patch.utf8))
        if result.exitCode == 0 {
            return nil
        }
        let message = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? L10n.string("git apply failed with exit code \(result.exitCode).") : message
    }

    private static func splitFileLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if text.hasSuffix("\n") {
            lines.removeLast()
        }
        return lines
    }

    private static func relativePath(of path: String, from directory: String) -> String {
        guard path.isAbsolutePath else { return path }
        let normalizedDir = directory.hasSuffix("/") ? directory : directory + "/"
        if path.hasPrefix(normalizedDir) {
            return String(path.dropFirst(normalizedDir.count))
        }
        let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let resolvedDir = URL(fileURLWithPath: directory).resolvingSymlinksInPath().path
        let resolvedPrefix = resolvedDir.hasSuffix("/") ? resolvedDir : resolvedDir + "/"
        if resolvedPath.hasPrefix(resolvedPrefix) {
            return String(resolvedPath.dropFirst(resolvedPrefix.count))
        }
        return path
    }

    /// Synthesizes an all-addition unified diff for an untracked UTF-8 text file.
    /// Returns `nil` for binary data, invalid UTF-8, or content >= `maxBytes`.
    static func syntheticUntrackedDiff(
        content: String,
        path: String,
        maxBytes: Int = 2 * 1024 * 1024
    ) -> String? {
        syntheticUntrackedDiff(data: Data(content.utf8), path: path, maxBytes: maxBytes)
    }

    static func syntheticUntrackedDiff(
        data: Data,
        path: String,
        maxBytes: Int = 2 * 1024 * 1024
    ) -> String? {
        guard data.count < maxBytes else { return nil }
        guard !data.contains(0) else { return nil }
        guard let text = String(data: data, encoding: .utf8) else { return nil }

        var header: [String] = [
            "diff --git a/\(path) b/\(path)",
            "new file mode 100644",
            "--- /dev/null",
            "+++ b/\(path)"
        ]
        guard !text.isEmpty else {
            return header.joined(separator: "\n")
        }

        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let hasTrailingNewline = text.hasSuffix("\n")
        if hasTrailingNewline {
            lines.removeLast()
        }
        header.append("@@ -0,0 +1,\(lines.count) @@")
        for line in lines {
            header.append("+\(line)")
        }
        if !hasTrailingNewline {
            header.append("\\ No newline at end of file")
        }
        return header.joined(separator: "\n")
    }

    private func untrackedDiff(directory: String, path: String) -> String {
        let fullPath = path.isAbsolutePath
            ? path
            : (directory as NSString).appendingPathComponent(path)
        let resolvedURL = URL(fileURLWithPath: fullPath).resolvingSymlinksInPath()
        let values = try? resolvedURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else {
            return L10n.string("Could not read the diff for \(path).")
        }
        if let size = values?.fileSize, size >= maxDiffBytes {
            return L10n.string("Untracked file is too large to preview as a diff (\(size / 1024) KB).")
        }
        guard let data = try? Data(contentsOf: resolvedURL) else {
            return L10n.string("Could not read the diff for \(path).")
        }
        guard let synthesized = Self.syntheticUntrackedDiff(data: data, path: path, maxBytes: maxDiffBytes) else {
            return L10n.string("Untracked binary or non-UTF-8 file cannot be previewed as a diff.")
        }
        return synthesized
    }

    func fullDiff(directory: String) async -> String {
        async let unstaged = git(["-C", directory, "diff", "--no-color"])
        async let staged = git(["-C", directory, "diff", "--cached", "--no-color"])
        var text = ""
        let stagedText = await staged.stdout
        let unstagedText = await unstaged.stdout
        if !stagedText.isEmpty {
            text += "# \(L10n.string("Staged"))\n" + stagedText
        }
        if !unstagedText.isEmpty {
            if !text.isEmpty { text += "\n" }
            text += "# \(L10n.string("Working tree"))\n" + unstagedText
        }
        if text.isEmpty {
            let status = await git(["-C", directory, "status", "--porcelain=v1", "--untracked-files=all"])
            let untracked = Self.parsePorcelain(status.stdout).filter { $0.status == .untracked }
            if !untracked.isEmpty {
                text = L10n.string("Untracked files are not part of the diff view:") + "\n"
                    + untracked.map { "  \($0.path)" }.joined(separator: "\n")
            }
        }
        return truncate(text)
    }

    // MARK: - Parsing

    /// Parses `git status --porcelain=v1 -z` output.
    static func parsePorcelain(_ output: String) -> [GitFileChange] {
        var changes: [GitFileChange] = []
        var tokens = output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        if tokens.last?.isEmpty == true { tokens.removeLast() }

        var index = 0
        while index < tokens.count {
            let entry = tokens[index]
            index += 1
            guard entry.count > 3 else { continue }
            let statusField = String(entry.prefix(2))
            let path = String(entry.dropFirst(3))

            var oldPath: String?
            if statusField.contains("R") || statusField.contains("C") {
                if index < tokens.count {
                    oldPath = tokens[index]
                    index += 1
                }
            }

            let indexStatus = statusField.first.map(String.init) ?? " "
            let worktreeStatus = statusField.last.map(String.init) ?? " "
            let isUntracked = indexStatus == "?" && worktreeStatus == "?"
            let hasStagedChanges = indexStatus != " " && indexStatus != "?"
            let hasUnstagedChanges = worktreeStatus != " "
            let code = isUntracked ? "?" : (hasStagedChanges ? indexStatus : worktreeStatus)

            changes.append(GitFileChange(
                path: path,
                oldPath: oldPath,
                status: Self.status(from: code),
                isStaged: hasStagedChanges,
                hasStagedChanges: hasStagedChanges,
                hasUnstagedChanges: hasUnstagedChanges
            ))
        }
        return changes.sorted { $0.path < $1.path }
    }

    /// Parses `git diff --numstat -z` output into `[path: (additions, deletions)]`.
    static func parseNumstat(_ output: String) -> [String: (additions: Int, deletions: Int)] {
        var result: [String: (Int, Int)] = [:]
        var tokens = output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        if tokens.last?.isEmpty == true { tokens.removeLast() }

        for token in tokens {
            let parts = token.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count >= 3 else { continue }
            let additions = Int(parts[0]) ?? 0
            let deletions = Int(parts[1]) ?? 0
            let path = String(parts[2])
            guard !path.isEmpty else { continue }
            result[path] = (additions, deletions)
        }
        return result
    }

    static func status(from code: String) -> GitFileChange.Status {
        switch code {
        case "M": return .modified
        case "A": return .added
        case "D": return .deleted
        case "R": return .renamed
        case "C": return .copied
        case "?": return .untracked
        case "U": return .conflicted
        case "T": return .typeChanged
        default: return .modified
        }
    }

    private func truncate(_ text: String) -> String {
        guard text.utf8.count > maxDiffBytes else { return text }
        let prefix = text.prefix(maxDiffBytes)
        return prefix + "\n\n[Diff truncated at \(maxDiffBytes / 1024) KB. Use Open in Editor for the full file.]"
    }

    // MARK: - Process

    private func git(_ arguments: [String], stdinData: Data? = nil) async -> PiDiscoveryService.CommandResult {
        await Self.runProcess(executable: executable, arguments: arguments, stdinData: stdinData)
    }

    /// Runs a child process with concurrent stdin write and stdout/stderr draining
    /// so large payloads (>64KB kernel pipe buffer) can never deadlock.
    static func runProcess(
        executable: URL,
        arguments: [String],
        stdinData: Data? = nil
    ) async -> PiDiscoveryService.CommandResult {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue.global(qos: .userInitiated)
            queue.async {
                let process = Process()
                process.executableURL = executable
                process.arguments = arguments
                let stdinPipe = stdinData != nil ? Pipe() : nil
                process.standardInput = stdinPipe ?? FileHandle.nullDevice
                let out = Pipe()
                let err = Pipe()
                process.standardOutput = out
                process.standardError = err

                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: PiDiscoveryService.CommandResult(
                        stdout: "",
                        stderr: error.localizedDescription,
                        exitCode: -1
                    ))
                    return
                }

                final class DataBox: @unchecked Sendable {
                    var value = Data()
                }
                let outBox = DataBox()
                let errBox = DataBox()
                let ioGroup = DispatchGroup()

                if let stdinPipe, let stdinData {
                    ioGroup.enter()
                    queue.async {
                        try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
                        try? stdinPipe.fileHandleForWriting.close()
                        ioGroup.leave()
                    }
                }

                ioGroup.enter()
                queue.async {
                    outBox.value = (try? out.fileHandleForReading.readToEnd()) ?? Data()
                    ioGroup.leave()
                }

                ioGroup.enter()
                queue.async {
                    errBox.value = (try? err.fileHandleForReading.readToEnd()) ?? Data()
                    ioGroup.leave()
                }

                ioGroup.wait()
                process.waitUntilExit()
                continuation.resume(returning: PiDiscoveryService.CommandResult(
                    stdout: String(data: outBox.value, encoding: .utf8) ?? "",
                    stderr: String(data: errBox.value, encoding: .utf8) ?? "",
                    exitCode: process.terminationStatus
                ))
            }
        }
    }
}
