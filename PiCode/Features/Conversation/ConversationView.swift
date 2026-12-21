//
//  ConversationView.swift
//  PiCode
//
//  Thin native SwiftUI shell wrapping the GPU-composited `TranscriptWebView`
//  canvas + macOS Liquid Glass "Jump to latest" pill + opening curtain.
//
//  `TranscriptWebView.Coordinator` observes `controller.transcript` directly via
//  `withObservationTracking` and streams O(1) incremental JSON patches over the
//  WKWebView bridge, so `ConversationView.body` never re-evaluates on live token
//  deltas and trackpad scrolling stays locked at 120Hz ProMotion.
//

import AppKit
import SwiftUI

struct ConversationView: View {
    @Bindable var state: AppState
    var controller: PiSessionController
    /// Room reserved above the bottom scroll edge for the floating composer so
    /// pinned scrolling rests the newest row cleanly above the composer box.
    var bottomInset: CGFloat = 0
    var role: SessionPresentationRole = .main

    @State private var canvasStatus = TranscriptCanvasStatus()

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        TranscriptWebView(
            state: state,
            controller: controller,
            status: canvasStatus,
            bottomInset: bottomInset,
            role: role,
            router: makeActionRouter()
        )
        .background(AppTheme.background)
        .opacity(canvasStatus.isOpeningSession ? 0 : 1)
        .animation(canvasStatus.isOpeningSession ? nil : .easeOut(duration: 0.10), value: canvasStatus.isOpeningSession)
        .allowsHitTesting(!canvasStatus.isOpeningSession)
        .overlay {
            if canvasStatus.isOpeningSession && canvasStatus.showsLoadingIndicator {
                ProgressView("Loading conversation…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.background)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.14), value: canvasStatus.showsLoadingIndicator)
        .overlay(alignment: .bottom) {
            if !canvasStatus.isOpeningSession, !canvasStatus.isPinnedToBottom {
                Button {
                    canvasStatus.jumpToLatest()
                } label: {
                    Label("Jump to latest", huge: "arrow-down-01")
                        .font(.callout)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .piGlassSurface(
                            in: Capsule(),
                            interactive: true,
                            fallbackFill: AppTheme.composerFill,
                            fallbackStroke: AppTheme.cardStroke
                        )
                }
                .buttonStyle(.plain)
                .padding(.bottom, bottomInset)
                .transition(.opacity)
            }
        }
    }

    // MARK: - Unified Action Router

    private func makeActionRouter() -> TranscriptActionRouter {
        TranscriptActionRouter(
            identity: .object(ObjectIdentifier(controller)),
            openFileHandler: { path, line in
                let resolved = resolve(path)
                guard FileManager.default.fileExists(atPath: resolved) else {
                    state.showToast(L10n.string("File not found: \(path)"))
                    return
                }
                state.openInInspector(path: resolved, line: line)
            },
            openWebURLHandler: { url in
                state.openWebURL(url)
            },
            openChangeHandler: { path in
                state.openInChanges(path: resolve(path))
            },
            openTurnReviewHandler: { paths, prompt in
                state.openTurnReview(paths: paths.map { resolve($0) }, prompt: prompt)
            },
            openToolHandler: { id in
                state.openInInspector(toolId: id)
            },
            openToolDiffHandler: { itemId, nestedCallId in
                state.openToolDiff(itemId: itemId, nestedCallId: nestedCallId)
            },
            openSubagentHandler: { agentID in
                state.openSubagentSession(agentID)
            },
            restoreCheckpointHandler: { checkpointID in
                state.presentRestoreCheckpoint(checkpointID: checkpointID, in: controller)
            },
            openVisualPreviewHandler: { artifact in
                state.openVisualPreview(artifact)
            },
            saveVisualPreviewHandler: { artifact in
                state.saveVisualArtifact(artifact)
            }
        )
    }

    func resolve(_ path: String) -> String {
        guard !path.isAbsolutePath else { return path }
        return URL(fileURLWithPath: controller.projectPath)
            .appendingPathComponent(path)
            .standardizedFileURL
            .path
    }
}
