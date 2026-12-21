//
//  BrowserSessionMCPExecutor.swift
//  PiCode
//
//  Bridges `LocalBrowserMCPBridge` tool calls onto live `ManagedBrowserTab`
//  instances owned by `BrowserSessionManager`, enforcing Pause / Take Over
//  locks, URL scheme safety, and Isolated-World DOM interaction.
//

import Foundation

final class BrowserSessionMCPExecutor: BrowserMCPToolExecutor, @unchecked Sendable {
    struct TargetContext: Sendable {
        var sessionKey: String
        var projectPath: String
        var profileMode: BrowserProfileMode
    }

    private let browserManager: BrowserSessionManager
    private let resolveTarget: @MainActor @Sendable () -> TargetContext?

    init(
        browserManager: BrowserSessionManager,
        resolveTarget: @escaping @MainActor @Sendable () -> TargetContext?
    ) {
        self.browserManager = browserManager
        self.resolveTarget = resolveTarget
    }

    func executeBrowserTool(name: String, arguments: JSONValue) async -> BrowserMCPToolResult {
        await MainActor.run {
            // Perform quick target resolution on MainActor before awaiting async WebKit work.
            resolveTarget()
        } != nil
            ? await executeOnMain(name: name, arguments: arguments)
            : .error("The associated Pie session is no longer active.")
    }

    @MainActor
    private func executeOnMain(name: String, arguments: JSONValue) async -> BrowserMCPToolResult {
        guard let target = resolveTarget() else {
            return .error("The associated Pie session is no longer active.")
        }

        let tab = browserManager.ensureActiveTab(
            forSessionKey: target.sessionKey,
            projectPath: target.projectPath,
            profileMode: target.profileMode
        )

        if tab.isAgentControlPaused {
            return .error(
                "Browser automation is paused because the user took over this tab. Ask the user to click “Resume Agent” in the browser toolbar before retrying."
            )
        }

        switch name {
        case "browser_navigate":
            guard let rawURL = arguments.string("url"),
                  let url = BrowserURLNormalizer.normalizeUserInput(rawURL) else {
                return .error("Invalid or disallowed URL. Only http:// and https:// URLs are permitted.")
            }
            let waitUntilLoaded = arguments.bool("waitUntilLoaded") ?? true
            tab.beginAgentAction(L10n.string("Navigating to \(LocalDevURLDetector.compactLabel(for: url))"))
            defer { tab.endAgentAction() }

            browserManager.surfaceTabForAgent(tab)
            do {
                try browserManager.navigate(tabID: tab.id, url: url)
            } catch {
                return .error(error.localizedDescription)
            }
            if waitUntilLoaded {
                await tab.waitForNavigationSettle(timeoutSeconds: 8.0)
            }
            let finalURL = tab.currentURL?.absoluteString ?? url.absoluteString
            let pageTitle = tab.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let loadNote = tab.lastLoadError.map { "\nLoad warning: \($0)" } ?? ""
            return .text(
                "Navigated to \(finalURL)\nTitle: \(pageTitle.isEmpty ? "(untitled)" : pageTitle)\nLoading: \(tab.isLoading ? "in progress" : "complete")\(loadNote)"
            )

        case "browser_snapshot":
            let maxElements = max(10, min(arguments.int("maxElements") ?? 120, 250))
            tab.beginAgentAction(L10n.string("Inspecting page snapshot"))
            defer { tab.endAgentAction() }
            do {
                let snapshot = try await tab.captureAccessibilitySnapshot(maxElements: maxElements)
                return .text(snapshot)
            } catch {
                return .error("Could not capture page snapshot: \(error.localizedDescription)")
            }

        case "browser_click":
            let ref = arguments.string("ref")?.trimmingCharacters(in: .whitespacesAndNewlines)
            let selector = arguments.string("selector")?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (ref?.isEmpty == false) || (selector?.isEmpty == false) else {
                return .error("Provide either `ref` (e.g. `@e3`) or `selector`.")
            }
            let targetLabel = (ref?.isEmpty == false) ? ref! : selector!
            tab.beginAgentAction(L10n.string("Clicking \(targetLabel)"))
            defer { tab.endAgentAction() }

            browserManager.surfaceTabForAgent(tab)
            do {
                let outcome = try await tab.performAgentClick(ref: ref, selector: selector)
                return .text(outcome)
            } catch {
                return .error("Click failed: \(error.localizedDescription)")
            }

        case "browser_type":
            guard let text = arguments.string("text") else {
                return .error("Missing required parameter `text`.")
            }
            let ref = arguments.string("ref")?.trimmingCharacters(in: .whitespacesAndNewlines)
            let selector = arguments.string("selector")?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (ref?.isEmpty == false) || (selector?.isEmpty == false) else {
                return .error("Provide either `ref` (e.g. `@e5`) or `selector`.")
            }
            let clear = arguments.bool("clear") ?? true
            let submit = arguments.bool("submit") ?? false
            let targetLabel = (ref?.isEmpty == false) ? ref! : selector!
            tab.beginAgentAction(L10n.string("Typing into \(targetLabel)"))
            defer { tab.endAgentAction() }

            browserManager.surfaceTabForAgent(tab)
            do {
                let outcome = try await tab.performAgentType(
                    ref: ref,
                    selector: selector,
                    text: text,
                    clear: clear,
                    submit: submit
                )
                return .text(outcome)
            } catch {
                return .error("Typing failed: \(error.localizedDescription)")
            }

        case "browser_screenshot":
            tab.beginAgentAction(L10n.string("Capturing screenshot"))
            defer { tab.endAgentAction() }

            browserManager.surfaceTabForAgent(tab)
            do {
                let png = try await browserManager.captureSnapshotPNG(tabID: tab.id, clipRect: nil)
                let base64 = png.base64EncodedString()
                let urlText = tab.currentURL?.absoluteString ?? "about:blank"
                return BrowserMCPToolResult(
                    content: [
                        .image(base64: base64, mimeType: "image/png"),
                        .text("Captured viewport screenshot of \(urlText) (\(png.count) bytes).")
                    ],
                    isError: false
                )
            } catch {
                return .error("Screenshot failed: \(error.localizedDescription)")
            }

        case "browser_console":
            let levelFilter = arguments.string("level")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "all"
            let limit = max(1, min(arguments.int("limit") ?? 50, 200))
            let diag = browserManager.diagnosticsSummary(tabID: tab.id, maxEntries: 200)
            let filtered = diag.console.filter { entry in
                if levelFilter == "all" || levelFilter.isEmpty { return true }
                return entry.level.rawValue.lowercased() == levelFilter
            }
            let slice = Array(filtered.suffix(limit))
            if slice.isEmpty {
                return .text("No console messages recorded (filter: \(levelFilter)).")
            }
            let lines = slice.map { entry -> String in
                var line = "[\(entry.level.rawValue.uppercased())] \(entry.message)"
                if let source = entry.sourceURL, !source.isEmpty {
                    let loc = entry.lineNumber.map { "\(source):\($0)" } ?? source
                    line += " (\(loc))"
                }
                return line
            }
            return .text(lines.joined(separator: "\n"))

        case "browser_network":
            let onlyErrors = arguments.bool("onlyErrors") ?? false
            let limit = max(1, min(arguments.int("limit") ?? 50, 200))
            let diag = browserManager.diagnosticsSummary(tabID: tab.id, maxEntries: 200)
            let filtered = diag.network.filter { entry in
                !onlyErrors || entry.isFailure
            }
            let slice = Array(filtered.suffix(limit))
            if slice.isEmpty {
                return .text(onlyErrors ? "No failed network requests recorded." : "No network requests recorded.")
            }
            let lines = slice.map { entry -> String in
                let status = entry.status.map(String.init) ?? "ERR"
                let duration = entry.durationMs.map { "\($0)ms" } ?? "-"
                var line = "\(entry.method) \(status) \(entry.url) (\(duration))"
                if let err = entry.errorText, !err.isEmpty {
                    line += " — \(err)"
                }
                return line
            }
            return .text(lines.joined(separator: "\n"))

        default:
            return .error("Unsupported browser tool `\(name)`.")
        }
    }
}
