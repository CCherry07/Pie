//
//  TranscriptActionRouter.swift
//  PiCode
//
//  Single unified, Equatable action router passed to `TranscriptWebView`
//  for every transcript click/navigation intent.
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
    var restoreCheckpointHandler: @MainActor @Sendable (String) -> Void = { _ in }
    var openVisualPreviewHandler: @MainActor @Sendable (VisualReplyArtifact) -> Void = { _ in }
    var saveVisualPreviewHandler: @MainActor @Sendable (VisualReplyArtifact) -> Void = { _ in }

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
    @MainActor func restoreCheckpoint(_ checkpointID: String) { restoreCheckpointHandler(checkpointID) }
    @MainActor func openVisualPreview(_ artifact: VisualReplyArtifact) { openVisualPreviewHandler(artifact) }
    @MainActor func saveVisualPreview(_ artifact: VisualReplyArtifact) { saveVisualPreviewHandler(artifact) }
}
