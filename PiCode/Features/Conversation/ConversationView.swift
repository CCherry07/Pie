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
    @State private var isFindPresented = false
    @State private var findQuery = ""
    @FocusState private var isFindFieldFocused: Bool

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        let _ = state.preferences.appearanceRevision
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
        .overlay(alignment: .topTrailing) {
            if isFindPresented {
                transcriptFindBar
                    .padding(.top, 10)
                    .padding(.trailing, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.14), value: isFindPresented)
        .overlay(alignment: .bottom) {
            if !canvasStatus.isOpeningSession, !canvasStatus.isPinnedToBottom {
                Button {
                    canvasStatus.jumpToLatest()
                } label: {
                    HugeIcon(name: "arrow-down-01", size: 15)
                        .foregroundStyle(.primary)
                        .frame(width: 32, height: 32)
                        .piGlassSurface(
                            in: Circle(),
                            interactive: true,
                            fallbackFill: AppTheme.composerFill,
                            fallbackStroke: AppTheme.cardStroke
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Jump to latest")
                .help("Jump to latest")
                .padding(.bottom, bottomInset)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.14), value: canvasStatus.isPinnedToBottom)
        .background(
            ScopedWindowKeyMonitor { event, inside in
                handleFindKeyEvent(event, inside: inside)
            }
        )
        .onChange(of: state.transcriptFindRequestTick) { _, _ in
            guard role == .main else { return }
            openFindBar()
        }
        .onChange(of: ObjectIdentifier(controller)) { _, _ in
            if isFindPresented {
                closeFindBar()
            }
        }
    }

    // MARK: - In-Transcript Find Bar (⌘F)

    private var transcriptFindBar: some View {
        HStack(spacing: 6) {
            HugeIcon(name: "search-01", size: 13)
                .foregroundStyle(.secondary)

            TextField("Find in conversation", text: $findQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .frame(width: 170)
                .focused($isFindFieldFocused)
                .onChange(of: findQuery) { _, next in
                    canvasStatus.updateFindQuery(next)
                }
                .onSubmit {
                    if NSEvent.modifierFlags.contains(.shift) {
                        canvasStatus.navigateFind(delta: -1)
                    } else {
                        canvasStatus.navigateFind(delta: 1)
                    }
                }

            if !findQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(findMatchCounterLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(canvasStatus.findMatchCount > 0 ? .secondary : .tertiary)
                    .fixedSize()
            }

            Divider()
                .frame(height: 14)

            Button {
                canvasStatus.navigateFind(delta: -1)
            } label: {
                HugeIcon(name: "arrow-up-01", size: 12)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .disabled(canvasStatus.findMatchCount == 0)
            .help(L10n.string("Previous match (⇧⌘G)"))

            Button {
                canvasStatus.navigateFind(delta: 1)
            } label: {
                HugeIcon(name: "arrow-down-01", size: 12)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .disabled(canvasStatus.findMatchCount == 0)
            .help(L10n.string("Next match (⌘G)"))

            Button {
                closeFindBar()
            } label: {
                HugeIcon(name: "cancel-circle", size: 13)
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .help(L10n.string("Close find bar (Esc)"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .piGlassSurface(
            in: RoundedRectangle(cornerRadius: 11, style: .continuous),
            interactive: false,
            fallbackFill: AppTheme.composerFill,
            fallbackStroke: AppTheme.cardStroke
        )
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
    }

    private var findMatchCounterLabel: String {
        if canvasStatus.findMatchCount == 0 {
            return L10n.string("0 matches")
        }
        return "\(canvasStatus.findCurrentIndex) / \(canvasStatus.findMatchCount)"
    }

    private func openFindBar() {
        isFindPresented = true
        isFindFieldFocused = true
        if !findQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            canvasStatus.updateFindQuery(findQuery)
        }
    }

    private func closeFindBar() {
        isFindPresented = false
        isFindFieldFocused = false
        findQuery = ""
        canvasStatus.clearFind()
    }

    private func handleFindKeyEvent(_ event: NSEvent, inside: Bool) -> Bool {
        let flags = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // `Esc` closes an active find bar cleanly.
        if event.keyCode == 53, isFindPresented, (inside || isFindFieldFocused) {
            closeFindBar()
            return true
        }

        // `⌘F` opens the transcript find bar only when focus is NOT inside the
        // Inspector/Browser (so CodeEditor and Browser keep their own native `⌘F`).
        if flags == .command, key == "f" {
            guard role == .main else {
                if inside {
                    openFindBar()
                    return true
                }
                return false
            }
            if let window = event.window, state.annotationSurfaces.isResponderInInspector(window.firstResponder, in: window) {
                return false
            }
            openFindBar()
            return true
        }

        // `⌘G` / `⇧⌘G` navigate matches while the find bar is open.
        if isFindPresented, key == "g" {
            if flags == .command {
                canvasStatus.navigateFind(delta: 1)
                return true
            }
            if flags == [.command, .shift] {
                canvasStatus.navigateFind(delta: -1)
                return true
            }
        }

        return false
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
