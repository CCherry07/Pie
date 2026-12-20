//
//  TranscriptActionRouter.swift
//  PiCode
//
//  Single unified, Equatable action router injected once at `ConversationView`
//  for every transcript click/navigation/annotation intent (replacing 8 separate
//  `PiCodeOpen*Action` EnvironmentKeys previously living inside `MarkdownView.swift`).
//
//  Equality is keyed by `identity` (e.g. `ObjectIdentifier(controller)`) so
//  streaming environment refreshes never invalidate `Equatable` transcript rows.
//

import SwiftUI

enum TranscriptRouterIdentity: Hashable, Sendable {
    case disabled
    case unique(UUID)
    case object(ObjectIdentifier)
    case tag(String)
}

struct TranscriptActionRouter: Equatable, Sendable {
    var identity: TranscriptRouterIdentity = .disabled
    var openFileHandler: @MainActor @Sendable (String, Int?) -> Void = { _, _ in }
    var openWebURLHandler: @MainActor @Sendable (URL) -> Void = { url in
        WorkspaceLauncher.openWebURL(url.absoluteString)
    }
    var openChangeHandler: @MainActor @Sendable (String) -> Void = { _ in }
    var openTurnReviewHandler: @MainActor @Sendable ([String], String?) -> Void = { _, _ in }
    var openToolHandler: @MainActor @Sendable (String) -> Void = { _ in }
    var openToolDiffHandler: @MainActor @Sendable (String, String?) -> Void = { _, _ in }
    var openSubagentHandler: @MainActor @Sendable (String) -> Void = { _ in }

    static let disabled = TranscriptActionRouter(identity: .disabled)

    static func == (lhs: TranscriptActionRouter, rhs: TranscriptActionRouter) -> Bool {
        lhs.identity == rhs.identity
    }

    @MainActor func openFile(_ path: String, line: Int? = nil) { openFileHandler(path, line) }
    @MainActor func openWebURL(_ url: URL) { openWebURLHandler(url) }
    @MainActor func openChange(_ path: String) { openChangeHandler(path) }
    @MainActor func openTurnReview(paths: [String], prompt: String?) { openTurnReviewHandler(paths, prompt) }
    @MainActor func openTool(_ itemId: String) { openToolHandler(itemId) }
    @MainActor func openToolDiff(_ itemId: String, nestedCallId: String? = nil) { openToolDiffHandler(itemId, nestedCallId) }
    @MainActor func openSubagent(_ agentID: String) { openSubagentHandler(agentID) }
}

private struct TranscriptActionRouterKey: EnvironmentKey {
    static let defaultValue = TranscriptActionRouter.disabled
}

extension EnvironmentValues {
    var transcriptRouter: TranscriptActionRouter {
        get { self[TranscriptActionRouterKey.self] }
        set { self[TranscriptActionRouterKey.self] = newValue }
    }
}

/// Routes `picode://file?path=…&line=…` links to the Inspector and http(s) links
/// through the app's browser link-routing policy.
struct PiCodeLinkHandler: ViewModifier {
    @Environment(\.transcriptRouter) private var router

    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            guard url.scheme == "picode" else {
                router.openWebURL(url)
                return .handled
            }
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let path = components?.queryItems?.first(where: { $0.name == "path" })?.value
            let line = components?.queryItems?.first(where: { $0.name == "line" })?.value.flatMap(Int.init)
            if let path {
                router.openFile(path, line: line)
            }
            return .handled
        })
    }
}

extension View {
    func handlesPiCodeLinks() -> some View { modifier(PiCodeLinkHandler()) }
}
