//
//  SidecarWindowView.swift
//  PiCode
//
//  Standalone popped-out companion Sidecar window (`SidecarWindowScene`),
//  hosting the exact same live `SidecarChatView` & `PiSessionController` as the
//  in-window floating panel, with optional Always-on-Top window level support.
//

import AppKit
import SwiftUI

struct SidecarWindowView: View {
    @Bindable var state: AppState

    var body: some View {
        SidecarChatView(
            state: state,
            mode: .poppedOutWindow,
            threadID: state.sidecarOverlayThreadID(for: .mainPane)
        )
            .background(
                SidecarWindowConfigurator(
                    isAlwaysOnTop: state.isSidecarAlwaysOnTop,
                    onWillClose: { state.handleSidecarWindowDidClose() }
                )
            )
            .onAppear {
                if state.sidecarPresentation != .poppedOutWindow {
                    state.sidecarPresentation = .poppedOutWindow
                }
                if let id = state.sidecarOverlayThreadID(for: .mainPane) {
                    state.sidecarController(for: id)?.markAttentionRead()
                }
            }
    }
}

private struct SidecarWindowConfigurator: NSViewRepresentable {
    var isAlwaysOnTop: Bool
    var onWillClose: () -> Void

    func makeNSView(context: Context) -> SidecarWindowObserverNSView {
        let view = SidecarWindowObserverNSView()
        view.isAlwaysOnTop = isAlwaysOnTop
        view.onWillClose = onWillClose
        return view
    }

    func updateNSView(_ nsView: SidecarWindowObserverNSView, context: Context) {
        nsView.isAlwaysOnTop = isAlwaysOnTop
        nsView.onWillClose = onWillClose
        nsView.applyWindowLevel()
    }
}

private final class SidecarWindowObserverNSView: NSView {
    var isAlwaysOnTop = false
    var onWillClose: (() -> Void)?
    private var closeObserver: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeObserver()
        guard let window else { return }
        applyWindowLevel()
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.onWillClose?()
            }
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            removeObserver()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    func applyWindowLevel() {
        guard let window else { return }
        let desiredLevel: NSWindow.Level = isAlwaysOnTop ? .floating : .normal
        if window.level != desiredLevel {
            window.level = desiredLevel
        }
    }

    private func removeObserver() {
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
            self.closeObserver = nil
        }
    }
}
