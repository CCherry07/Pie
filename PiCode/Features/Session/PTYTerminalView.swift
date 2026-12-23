//
//  PTYTerminalView.swift
//  PiCode
//
//  `NSViewRepresentable` wrapper that hosts a `ManagedPTYSession`'s persistent
//  `LocalProcessTerminalView` inside a lightweight AppKit container.
//
//  Lifecycle guarantee: `dismantleNSView` ONLY detaches the terminal view from
//  its container and tears down the scoped key monitor — it NEVER terminates the
//  underlying PTY process. Switching sessions, toggling to `Pi bash`, or hiding
//  the bottom panel leaves running shells and dev servers untouched.
//

import AppKit
import SwiftTerm
import SwiftUI

struct PTYTerminalView: NSViewRepresentable {
    var session: ManagedPTYSession
    var colorScheme: ColorScheme
    var autoFocusOnMount: Bool
    var focusToken: Int
    var annotationRegistry: AnnotationSurfaceRegistry? = nil
    var triggerOrigin: SidecarTriggerOrigin = .mainSession
    var onSelectionAction: ((AnnotationRouteTarget?, TextSelectionSnapshot) -> Void)? = nil
    var onToggleTerminal: () -> Void
    @Environment(\.piAppearanceRevision) private var appearanceRevision

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> PTYTerminalContainerView {
        let _ = appearanceRevision
        let container = PTYTerminalContainerView()
        context.coordinator.lastFocusToken = focusToken
        container.attach(
            session: session,
            coordinator: context.coordinator,
            colorScheme: colorScheme,
            appearanceRevision: appearanceRevision,
            annotationRegistry: annotationRegistry,
            triggerOrigin: triggerOrigin,
            onSelectionAction: onSelectionAction,
            onToggleTerminal: onToggleTerminal,
            requestFocus: autoFocusOnMount
        )
        return container
    }

    func updateNSView(_ nsView: PTYTerminalContainerView, context: Context) {
        let shouldFocus = context.coordinator.lastFocusToken != focusToken
        context.coordinator.lastFocusToken = focusToken
        nsView.attach(
            session: session,
            coordinator: context.coordinator,
            colorScheme: colorScheme,
            appearanceRevision: appearanceRevision,
            annotationRegistry: annotationRegistry,
            triggerOrigin: triggerOrigin,
            onSelectionAction: onSelectionAction,
            onToggleTerminal: onToggleTerminal,
            requestFocus: shouldFocus
        )
    }

    static func dismantleNSView(_ nsView: PTYTerminalContainerView, coordinator: Coordinator) {
        // Strictly detach the view only — NEVER terminate the running PTY process here.
        nsView.detach(coordinator: coordinator)
    }

    // MARK: - Coordinator

    /// View-scoped SwiftTerm delegate coordinator attached while `PTYTerminalView`
    /// is mounted. `LocalProcessTerminalView.terminalDelegate` remains owned by
    /// `LocalProcessTerminalView` itself so keyboard input and `TIOCSWINSZ` resize
    /// handling stay intact; `ManagedPTYSession` forwards `processDelegate` events
    /// here while visible and continues capturing background exits when hidden.
    @MainActor
    final class Coordinator: NSObject, TerminalViewDelegate, LocalProcessTerminalViewDelegate {
        var lastFocusToken: Int = 0

        // MARK: LocalProcessTerminalViewDelegate

        nonisolated func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

        nonisolated func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

        nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        nonisolated func processTerminated(source: TerminalView, exitCode: Int32?) {}

        // MARK: TerminalViewDelegate

        nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}

        nonisolated func setTerminalTitle(source: TerminalView, title: String) {}

        nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
            // `LocalProcessTerminalView` keeps `terminalDelegate = self`, so input
            // flows directly to `LocalProcess.send(data:)`.
        }

        nonisolated func scrolled(source: TerminalView, position: Double) {}

        nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}

// MARK: - Host container NSView

/// Lightweight AppKit host that mounts and detaches a `ManagedPTYSession`'s
/// `PiTerminalView` without owning its process lifecycle.
@MainActor
final class PTYTerminalContainerView: NSView {
    private static let horizontalInset: CGFloat = 8
    private static let verticalInset: CGFloat = 6

    private(set) weak var attachedSession: ManagedPTYSession?
    private(set) weak var attachedTerminalView: PiTerminalView?
    private weak var annotationRegistry: AnnotationSurfaceRegistry?
    private var triggerOrigin: SidecarTriggerOrigin = .mainSession
    private let annotationProviderID = UUID()
    private var onToggleTerminal: (() -> Void)?
    private var keyMonitor: Any?
    private var pendingFocus = false
    private var appliedColorScheme: ColorScheme?
    private var appliedAppearanceRevision: Int?
    private var didRegisterAnnotationProvider = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func attach(
        session: ManagedPTYSession,
        coordinator: PTYTerminalView.Coordinator,
        colorScheme: ColorScheme,
        appearanceRevision: Int = 0,
        annotationRegistry: AnnotationSurfaceRegistry? = nil,
        triggerOrigin: SidecarTriggerOrigin = .mainSession,
        onSelectionAction: ((AnnotationRouteTarget?, TextSelectionSnapshot) -> Void)? = nil,
        onToggleTerminal: @escaping () -> Void,
        requestFocus: Bool
    ) {
        self.onToggleTerminal = onToggleTerminal
        let registryChanged = self.annotationRegistry !== annotationRegistry
        let originChanged = self.triggerOrigin != triggerOrigin
        self.annotationRegistry = annotationRegistry
        self.triggerOrigin = triggerOrigin
        if !didRegisterAnnotationProvider || registryChanged || originChanged {
            registerAnnotationProvider()
            didRegisterAnnotationProvider = (annotationRegistry != nil)
        }

        let terminalView = session.terminalView
        let didReattach = attachedSession !== session || attachedTerminalView !== terminalView || terminalView.superview !== self
        if didReattach {
            session.terminalView.onSelectionContextAction = { [weak self, weak session] target, text in
                guard let self, let window = self.window else { return }
                let screenRect = window.convertToScreen(self.convert(self.bounds, to: nil))
                let snapshot = TextSelectionSnapshot(
                    source: .terminal(workingDirectory: session?.currentDirectory),
                    selectedText: text,
                    screenRect: CGRect(x: screenRect.midX - 16, y: screenRect.midY - 10, width: 32, height: 20),
                    windowNumber: window.windowNumber,
                    origin: self.triggerOrigin
                )
                onSelectionAction?(target, snapshot)
            }
            detachCurrentTerminal(matchingCoordinator: coordinator)
            if terminalView.superview !== self {
                terminalView.removeFromSuperview()
                terminalView.translatesAutoresizingMaskIntoConstraints = true
                terminalView.autoresizingMask = []
                addSubview(terminalView)
            }
            attachedSession = session
            attachedTerminalView = terminalView
            terminalView.onAppearanceChanged = { [weak self, weak terminalView] in
                guard let self, let terminalView, self.window != nil else { return }
                let resolved = PiTerminalView.effectiveColorScheme(for: terminalView.effectiveAppearance)
                terminalView.applyTheme(colorScheme: resolved)
                self.layer?.backgroundColor = PiTerminalView.backgroundNSColor(for: resolved).cgColor
            }
        }

        if session.viewDelegate !== coordinator {
            session.viewDelegate = coordinator
        }

        if didReattach || appliedColorScheme != colorScheme || appliedAppearanceRevision != appearanceRevision {
            appliedColorScheme = colorScheme
            appliedAppearanceRevision = appearanceRevision
            applyTheme(colorScheme: colorScheme)
        }
        if didReattach {
            layoutAttachedTerminal()
        }

        if window != nil {
            installKeyMonitorIfNeeded()
        }

        if requestFocus {
            focusAttachedTerminal()
        }
    }

    func detach(coordinator: PTYTerminalView.Coordinator?) {
        if attachedTerminalView?.superview === self {
            attachedTerminalView?.onSelectionContextAction = nil
        }
        annotationRegistry?.unregisterStructuredProvider(id: annotationProviderID)
        annotationRegistry = nil
        didRegisterAnnotationProvider = false
        appliedColorScheme = nil
        appliedAppearanceRevision = nil
        removeKeyMonitor()
        onToggleTerminal = nil
        pendingFocus = false
        detachCurrentTerminal(matchingCoordinator: coordinator)
    }

    private func registerAnnotationProvider() {
        guard let annotationRegistry else { return }
        annotationRegistry.registerStructuredProvider(
            AnnotationSurfaceRegistry.StructuredProvider(
                id: annotationProviderID,
                surfaceKind: "terminal",
                windowNumberProvider: { [weak self] in
                    self?.window?.windowNumber
                },
                screenRectProvider: { [weak self] in
                    guard let self, let window = self.window else { return .zero }
                    let rectInWindow = self.convert(self.bounds, to: nil)
                    return window.convertToScreen(rectInWindow)
                },
                selectionProvider: { [weak self] pointerScreenPoint in
                    guard let self,
                          let window = self.window,
                          let terminal = self.attachedTerminalView,
                          terminal.selectionActive,
                          let text = terminal.getSelection(),
                          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        return nil
                    }
                    let screenRect = window.convertToScreen(self.convert(self.bounds, to: nil))
                    let anchorPoint = pointerScreenPoint ?? CGPoint(x: screenRect.midX, y: screenRect.midY)
                    let anchorRect = CGRect(
                        x: anchorPoint.x - 16,
                        y: anchorPoint.y - 10,
                        width: 32,
                        height: 20
                    )
                    return TextSelectionSnapshot(
                        source: .terminal(workingDirectory: self.attachedSession?.currentDirectory),
                        selectedText: text,
                        screenRect: anchorRect,
                        windowNumber: window.windowNumber,
                        origin: self.triggerOrigin
                    )
                }
            )
        )
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installKeyMonitorIfNeeded()
            layoutAttachedTerminal()
            if pendingFocus {
                pendingFocus = false
                focusAttachedTerminal()
            }
        } else {
            removeKeyMonitor()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            removeKeyMonitor()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func layout() {
        super.layout()
        layoutAttachedTerminal()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutAttachedTerminal()
    }

    private func applyTheme(colorScheme: ColorScheme) {
        let targetAppearanceName: NSAppearance.Name = colorScheme == .dark ? .darkAqua : .aqua
        if appearance?.name != targetAppearanceName {
            appearance = NSAppearance(named: targetAppearanceName)
        }
        layer?.backgroundColor = PiTerminalView.backgroundNSColor(for: colorScheme).cgColor
        attachedTerminalView?.applyTheme(colorScheme: colorScheme)
        let targetFont = Typography.monospacedNSFont(size: Typography.baseSize - 2, weight: .regular)
        if let terminalView = attachedTerminalView, terminalView.font != targetFont {
            terminalView.font = targetFont
        }
    }

    private func layoutAttachedTerminal() {
        guard let terminalView = attachedTerminalView, terminalView.superview === self else { return }
        let width = max(0, bounds.width - Self.horizontalInset * 2)
        let height = max(0, bounds.height - Self.verticalInset * 2)
        guard width > 0, height > 0 else { return }
        let insetFrame = NSRect(
            x: Self.horizontalInset,
            y: Self.verticalInset,
            width: width,
            height: height
        )
        if terminalView.frame != insetFrame {
            terminalView.frame = insetFrame
        }
    }

    private func detachCurrentTerminal(matchingCoordinator coordinator: PTYTerminalView.Coordinator?) {
        if let currentSession = attachedSession,
           let coordinator,
           currentSession.viewDelegate === coordinator {
            currentSession.viewDelegate = nil
        }
        if let currentView = attachedTerminalView, currentView.superview === self {
            currentView.onAppearanceChanged = nil
            currentView.removeFromSuperview()
        }
        attachedSession = nil
        attachedTerminalView = nil
    }

    private func focusAttachedTerminal() {
        guard let terminalView = attachedTerminalView else { return }
        guard let window else {
            pendingFocus = true
            return
        }
        DispatchQueue.main.async { [weak self, weak terminalView, weak window] in
            guard let self,
                  let terminalView,
                  let window,
                  terminalView.superview === self,
                  window.isKeyWindow,
                  window.attachedSheet == nil else {
                return
            }
            window.makeFirstResponder(terminalView)
        }
    }

    /// Intercepts `⌃\`` when the hosted PTY has first-responder focus so the
    /// shortcut toggles the bottom panel cleanly instead of sending NUL (`^``)
    /// into the shell. All other keys (`Ctrl+C`, `Ctrl+D`, `Ctrl+R`, `Up/Down`,
    /// etc.) are returned untouched and flow straight to SwiftTerm.
    private func installKeyMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  let window = self.window,
                  event.window === window,
                  let terminalView = self.attachedTerminalView,
                  window.firstResponder === terminalView,
                  PiTerminalView.isToggleTerminalShortcut(event) else {
                return event
            }
            self.onToggleTerminal?()
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}
