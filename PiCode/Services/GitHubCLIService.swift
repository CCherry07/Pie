//
//  GitHubCLIService.swift
//  PiCode
//
//  Zero-dependency GitHub CLI (`gh`) integration for Pull Requests, CI check
//  rollups, Issue/PR `#` composer completions, and `Work on PR` worktrees.
//  Reuses the user's local `gh auth login` session — PiCode stores zero GitHub tokens.
//

import Foundation

struct GitHubEnvironmentInfo: Equatable, Sendable {
    var executablePath: String?
    var version: String?
    var accountSummary: String?
    var isAuthenticated: Bool
    var error: String?

    var isReady: Bool { executablePath != nil && isAuthenticated && error == nil }
}

struct GitHubCheckRollupItem: Identifiable, Equatable, Hashable, Sendable {
    enum Verdict: String, Equatable, Hashable, Sendable {
        case passing
        case failing
        case pending
        case neutral
    }

    var id: String { "\(name)::\(detailsURL ?? "")" }
    let name: String
    let verdict: Verdict
    let detailsURL: String?
}

struct GitHubPullRequestSummary: Identifiable, Equatable, Hashable, Sendable {
    var id: Int { number }
    let number: Int
    let title: String
    let state: String
    let isDraft: Bool
    let url: String
    let headRefName: String
    let baseRefName: String
    let authorLogin: String?
    let updatedAt: String?
    let checks: [GitHubCheckRollupItem]

    var failingCheckCount: Int { checks.filter { $0.verdict == .failing }.count }
    var pendingCheckCount: Int { checks.filter { $0.verdict == .pending }.count }
    var passingCheckCount: Int { checks.filter { $0.verdict == .passing }.count }

    var checksBadgeText: String? {
        guard !checks.isEmpty else { return nil }
        if failingCheckCount > 0 {
            return L10n.string("\(failingCheckCount) failing")
        }
        if pendingCheckCount > 0 {
            return L10n.string("\(pendingCheckCount) running")
        }
        return L10n.string("\(passingCheckCount)/\(checks.count) passing")
    }
}

struct GitHubIssueSummary: Identifiable, Equatable, Hashable, Sendable {
    var id: Int { number }
    let number: Int
    let title: String
    let state: String
    let url: String
    let authorLogin: String?
    let labels: [String]
}

/// Unified PR / Issue reference item surfaced by `#` autocomplete in the Composer.
enum GitHubReferenceItem: Identifiable, Equatable, Hashable, Sendable {
    case pullRequest(GitHubPullRequestSummary)
    case issue(GitHubIssueSummary)

    var id: String {
        switch self {
        case .pullRequest(let pr): return "pr:\(pr.number)"
        case .issue(let issue): return "issue:\(issue.number)"
        }
    }

    var number: Int {
        switch self {
        case .pullRequest(let pr): return pr.number
        case .issue(let issue): return issue.number
        }
    }

    var title: String {
        switch self {
        case .pullRequest(let pr): return pr.title
        case .issue(let issue): return issue.title
        }
    }

    var isPullRequest: Bool {
        if case .pullRequest = self { return true }
        return false
    }

    var tokenText: String {
        "#\(number)"
    }

    func matches(query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return true }
        if "\(number)".contains(needle) { return true }
        if title.lowercased().contains(needle) { return true }
        switch self {
        case .pullRequest(let pr):
            return pr.headRefName.lowercased().contains(needle)
                || (pr.authorLogin?.lowercased().contains(needle) ?? false)
        case .issue(let issue):
            return issue.labels.contains { $0.lowercased().contains(needle) }
                || (issue.authorLogin?.lowercased().contains(needle) ?? false)
        }
    }

    func toPromptContext() -> PromptContext? {
        switch self {
        case .pullRequest(let pr):
            let header = "PR #\(pr.number): \(pr.title)"
            let body = """
            GitHub Pull Request #\(pr.number): \(pr.title)
            State: \(pr.isDraft ? "DRAFT" : pr.state) · Branch: `\(pr.headRefName)` → `\(pr.baseRefName)`
            URL: \(pr.url)
            """
            return PromptContext(
                kind: .quote,
                sourceLabel: "PR #\(pr.number)",
                preview: pr.title.oneLinePreview(limit: 72),
                content: "\(header)\n\(body)"
            )
        case .issue(let issue):
            let labelsLine = issue.labels.isEmpty ? "" : "\nLabels: \(issue.labels.joined(separator: ", "))"
            let body = """
            GitHub Issue #\(issue.number): \(issue.title)
            State: \(issue.state)\(labelsLine)
            URL: \(issue.url)
            """
            return PromptContext(
                kind: .quote,
                sourceLabel: "Issue #\(issue.number)",
                preview: issue.title.oneLinePreview(limit: 72),
                content: body
            )
        }
    }
}

struct GitHubCreatePRResult: Equatable, Sendable {
    let success: Bool
    let url: String?
    let errorMessage: String?
}

struct GitHubCLIService: Sendable {
    var explicitExecutable: URL? = nil

    static let candidatePaths: [String] = [
        "/opt/homebrew/bin/gh",
        "/usr/local/bin/gh",
        "/usr/bin/gh",
        "\(NSHomeDirectory())/.local/bin/gh"
    ]

    func resolveExecutableURL() -> URL? {
        if let explicitExecutable, FileManager.default.isExecutableFile(atPath: explicitExecutable.path) {
            return explicitExecutable
        }
        for path in Self.candidatePaths {
            if FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    // MARK: - Environment

    func environmentInfo() async -> GitHubEnvironmentInfo {
        guard let exec = resolveExecutableURL() else {
            return GitHubEnvironmentInfo(
                executablePath: nil,
                version: nil,
                accountSummary: nil,
                isAuthenticated: false,
                error: L10n.string("GitHub CLI (gh) was not found. Install it with `brew install gh`.")
            )
        }

        async let versionRes = runGH(exec, args: ["--version"], directory: nil)
        async let authRes = runGH(exec, args: ["auth", "status"], directory: nil)

        let versionOut = await versionRes
        let versionLine = versionOut.stdout
            .split(whereSeparator: \.isNewline)
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let authOut = await authRes
        let authCombined = [authOut.stdout, authOut.stderr]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let account = Self.parseAuthAccount(authCombined)

        if authOut.exitCode != 0 {
            return GitHubEnvironmentInfo(
                executablePath: exec.path,
                version: versionLine,
                accountSummary: nil,
                isAuthenticated: false,
                error: L10n.string("Not signed in to GitHub CLI. Run `gh auth login` in Terminal.")
            )
        }

        return GitHubEnvironmentInfo(
            executablePath: exec.path,
            version: versionLine,
            accountSummary: account,
            isAuthenticated: true,
            error: nil
        )
    }

    // MARK: - Pull Requests & Issues

    func currentBranchPR(directory: String) async -> GitHubPullRequestSummary? {
        guard let exec = resolveExecutableURL() else { return nil }
        let fields = "number,title,state,isDraft,url,headRefName,baseRefName,author,updatedAt,statusCheckRollup"
        let res = await runGH(exec, args: ["pr", "view", "--json", fields], directory: directory)
        guard res.exitCode == 0 else { return nil }
        return Self.parsePullRequestJSON(res.stdout)
    }

    func createPR(
        directory: String,
        title: String,
        body: String,
        baseRef: String? = nil,
        draft: Bool = false
    ) async -> GitHubCreatePRResult {
        guard let exec = resolveExecutableURL() else {
            return GitHubCreatePRResult(
                success: false,
                url: nil,
                errorMessage: L10n.string("GitHub CLI (gh) is not installed.")
            )
        }
        var args = ["pr", "create", "--title", title, "--body", body]
        if let baseRef, !baseRef.isEmpty {
            args.append(contentsOf: ["--base", baseRef])
        }
        if draft {
            args.append("--draft")
        }
        let res = await runGH(exec, args: args, directory: directory, timeout: 60)
        guard res.exitCode == 0 else {
            let err = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return GitHubCreatePRResult(
                success: false,
                url: nil,
                errorMessage: err.isEmpty ? "gh pr create exited with code \(res.exitCode)." : err
            )
        }
        let url = res.stdout
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .last { $0.contains("http") }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return GitHubCreatePRResult(success: true, url: url, errorMessage: nil)
    }

    func listOpenPRs(directory: String, limit: Int = 30) async -> [GitHubPullRequestSummary] {
        guard let exec = resolveExecutableURL() else { return [] }
        let fields = "number,title,state,isDraft,url,headRefName,baseRefName,author,updatedAt,statusCheckRollup"
        let res = await runGH(
            exec,
            args: ["pr", "list", "--state", "open", "--limit", "\(limit)", "--json", fields],
            directory: directory
        )
        guard res.exitCode == 0 else { return [] }
        return Self.parsePullRequestListJSON(res.stdout)
    }

    func listOpenIssues(directory: String, limit: Int = 30) async -> [GitHubIssueSummary] {
        guard let exec = resolveExecutableURL() else { return [] }
        let fields = "number,title,state,url,author,labels"
        let res = await runGH(
            exec,
            args: ["issue", "list", "--state", "open", "--limit", "\(limit)", "--json", fields],
            directory: directory
        )
        guard res.exitCode == 0 else { return [] }
        return Self.parseIssueListJSON(res.stdout)
    }

    func listReferences(directory: String, limit: Int = 25) async -> [GitHubReferenceItem] {
        async let prs = listOpenPRs(directory: directory, limit: limit)
        async let issues = listOpenIssues(directory: directory, limit: limit)
        let prItems = await prs.map(GitHubReferenceItem.pullRequest)
        let issueItems = await issues.map(GitHubReferenceItem.issue)
        return prItems + issueItems
    }

    /// Fetches a PR's head ref into a local branch (`pr-<number>` or its `headRefName`)
    /// so `GitWorktreeService` can check it out cleanly in an isolated worktree.
    func fetchPRBranch(
        directory: String,
        pr: GitHubPullRequestSummary,
        gitExecutable: URL = URL(fileURLWithPath: "/usr/bin/git")
    ) async -> Result<String, GitWorktreeError> {
        let localBranch = pr.headRefName.isEmpty ? "pr-\(pr.number)" : pr.headRefName
        let res = await GitStatusService.runProcess(
            executable: gitExecutable,
            arguments: ["-C", directory, "fetch", "origin", "pull/\(pr.number)/head:\(localBranch)"],
            timeout: 90
        )
        if res.exitCode == 0 {
            return .success(localBranch)
        }
        // Fallback when the local branch already exists and fast-forwards/matches: try origin/<headRefName>.
        let fallback = await GitStatusService.runProcess(
            executable: gitExecutable,
            arguments: ["-C", directory, "fetch", "origin", pr.headRefName],
            timeout: 90
        )
        if fallback.exitCode == 0 {
            return .success(localBranch)
        }
        let detail = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failure(.creationFailed(detail.isEmpty ? "Could not fetch PR #\(pr.number)." : detail))
    }

    // MARK: - Pure Parsers (Unit-Testable)

    static func parseAuthAccount(_ output: String) -> String? {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if let range = line.range(of: "account ") {
                let tail = line[range.upperBound...]
                let account = tail.split(whereSeparator: \.isWhitespace).first.map(String.init)
                if let account, !account.isEmpty {
                    return account
                }
            }
        }
        return nil
    }

    static func parsePullRequestJSON(_ jsonString: String) -> GitHubPullRequestSummary? {
        guard let data = jsonString.data(using: .utf8),
              let value = try? JSONCoding.decode(data) else { return nil }
        return decodePR(value)
    }

    static func parsePullRequestListJSON(_ jsonString: String) -> [GitHubPullRequestSummary] {
        guard let data = jsonString.data(using: .utf8),
              let value = try? JSONCoding.decode(data),
              let array = value.arrayValue else { return [] }
        return array.compactMap(decodePR)
    }

    static func parseIssueListJSON(_ jsonString: String) -> [GitHubIssueSummary] {
        guard let data = jsonString.data(using: .utf8),
              let value = try? JSONCoding.decode(data),
              let array = value.arrayValue else { return [] }
        return array.compactMap { item in
            guard let number = item["number"]?.intValue,
                  let title = item["title"]?.stringValue,
                  let url = item["url"]?.stringValue else { return nil }
            let state = item["state"]?.stringValue ?? "OPEN"
            let author = item["author"]?["login"]?.stringValue
            let labels = item["labels"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
            return GitHubIssueSummary(
                number: number,
                title: title,
                state: state,
                url: url,
                authorLogin: author,
                labels: labels
            )
        }
    }

    private static func decodePR(_ item: JSONValue) -> GitHubPullRequestSummary? {
        guard let number = item["number"]?.intValue,
              let title = item["title"]?.stringValue,
              let url = item["url"]?.stringValue else { return nil }
        let state = item["state"]?.stringValue ?? "OPEN"
        let isDraft = item["isDraft"]?.boolValue ?? false
        let head = item["headRefName"]?.stringValue ?? ""
        let base = item["baseRefName"]?.stringValue ?? ""
        let author = item["author"]?["login"]?.stringValue
        let updatedAt = item["updatedAt"]?.stringValue
        let checks = decodeChecks(item["statusCheckRollup"]?.arrayValue ?? [])
        return GitHubPullRequestSummary(
            number: number,
            title: title,
            state: state,
            isDraft: isDraft,
            url: url,
            headRefName: head,
            baseRefName: base,
            authorLogin: author,
            updatedAt: updatedAt,
            checks: checks
        )
    }

    private static func decodeChecks(_ array: [JSONValue]) -> [GitHubCheckRollupItem] {
        array.compactMap { raw in
            let name = raw["name"]?.stringValue
                ?? raw["context"]?.stringValue
                ?? raw["workflowName"]?.stringValue
            guard let name, !name.isEmpty else { return nil }
            let conclusion = (raw["conclusion"]?.stringValue ?? raw["state"]?.stringValue ?? "").uppercased()
            let status = (raw["status"]?.stringValue ?? "").uppercased()
            let verdict: GitHubCheckRollupItem.Verdict
            switch conclusion {
            case "SUCCESS", "SKIPPED":
                verdict = .passing
            case "FAILURE", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE", "ERROR":
                verdict = .failing
            case "NEUTRAL":
                verdict = .neutral
            default:
                if status == "IN_PROGRESS" || status == "QUEUED" || status == "PENDING" || conclusion == "PENDING" {
                    verdict = .pending
                } else {
                    verdict = .neutral
                }
            }
            let detailsURL = raw["detailsUrl"]?.stringValue ?? raw["targetUrl"]?.stringValue
            return GitHubCheckRollupItem(name: name, verdict: verdict, detailsURL: detailsURL)
        }
    }

    // MARK: - Process

    private func runGH(
        _ executable: URL,
        args: [String],
        directory: String?,
        timeout: TimeInterval = 20
    ) async -> HarnessDiscoveryService.CommandResult {
        let exec = executable
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = exec
                process.arguments = args
                if let directory {
                    process.currentDirectoryURL = URL(fileURLWithPath: directory)
                }
                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: HarnessDiscoveryService.CommandResult(
                        stdout: "",
                        stderr: error.localizedDescription,
                        exitCode: -1,
                        wasTruncated: false
                    ))
                    return
                }

                let group = DispatchGroup()
                let outBox = LockedDataBox()
                let errBox = LockedDataBox()
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    outBox.set(outPipe.fileHandleForReading.readDataToEndOfFile())
                    group.leave()
                }
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    errBox.set(errPipe.fileHandleForReading.readDataToEndOfFile())
                    group.leave()
                }
                process.waitUntilExit()
                group.wait()

                continuation.resume(returning: HarnessDiscoveryService.CommandResult(
                    stdout: String(data: outBox.get(), encoding: .utf8) ?? "",
                    stderr: String(data: errBox.get(), encoding: .utf8) ?? "",
                    exitCode: process.terminationStatus,
                    wasTruncated: false
                ))
            }
        }
    }
}
