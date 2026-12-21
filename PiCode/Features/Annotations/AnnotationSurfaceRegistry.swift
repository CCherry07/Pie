//
//  AnnotationSurfaceRegistry.swift
//  PiCode
//
//  Tracks active text surfaces (Tier 1 structured selection providers for Diff,
//  Code Editor, and Embedded Terminal + Tier 2 semantic bounds tags for
//  Transcript/Markdown and Tool Artifacts) and extracts `TextSelectionSnapshot`
//  without disturbing the user's clipboard.
//

import AppKit
import SwiftUI

/// Semantic surface tag registered by read-only SwiftUI text surfaces
/// (Transcript rows, Tool Artifact viewers) so Tier 2 selection probes know
/// the exact message or tool provenance of a selected passage.
enum AnnotationSurfaceTag: Equatable, Sendable {
    case transcript(messageID: String, role: AnnotationTranscriptRole, label: String?)
    case toolOutput(itemID: String, toolName: String)
    case file(filePath: String)
    case selection(surfaceLabel: String)

    func makeSource(lineRange: ClosedRange<Int>? = nil) -> AnnotationSource {
        switch self {
        case .transcript(let messageID, let role, let label):
            return .transcript(messageID: messageID, role: role, label: label)
        case .toolOutput(let itemID, let toolName):
            return .toolOutput(itemID: itemID, toolName: toolName)
        case .file(let filePath):
            let start = max(1, lineRange?.lowerBound ?? 1)
            let end = max(start, lineRange?.upperBound ?? start)
            return .file(filePath: filePath, startLine: start, endLine: end)
        case .selection(let surfaceLabel):
            return .selection(surfaceLabel: surfaceLabel)
        }
    }
}

@MainActor
final class AnnotationSurfaceRegistry {
    struct StructuredProvider {
        let id: UUID
        let surfaceKind: String
        let windowNumberProvider: () -> Int?
        let screenRectProvider: () -> CGRect
        let selectionProvider: (_ pointerScreenPoint: CGPoint?) -> TextSelectionSnapshot?
    }

    private struct TaggedSurface {
        let id: UUID
        weak var view: NSView?
        var tag: AnnotationSurfaceTag
        var origin: SidecarTriggerOrigin?
        var lineResolver: ((String) -> ClosedRange<Int>)?
    }

    private var structuredProviders: [UUID: StructuredProvider] = [:]
    private var taggedSurfaces: [UUID: TaggedSurface] = [:]
    private weak var inspectorContainerView: NSView?

    /// Optional live selection published directly by DiffReviewView while a diff
    /// selection or inline composer anchor is active.
    var activeDiffSelection: TextSelectionSnapshot?

    // MARK: - Registration

    func registerInspectorContainer(_ view: NSView) {
        inspectorContainerView = view
    }

    func unregisterInspectorContainer(_ view: NSView) {
        if inspectorContainerView === view {
            inspectorContainerView = nil
        }
    }

    func isPointInInspector(_ screenPoint: CGPoint, in window: NSWindow) -> Bool {
        if window.identifier?.rawValue == BrowserWindowScene.id {
            return true
        }
        guard let container = inspectorContainerView,
              let containerWindow = container.window,
              containerWindow.windowNumber == window.windowNumber,
              !container.isHiddenOrHasHiddenAncestor else {
            return false
        }
        let rectInWindow = container.convert(container.bounds, to: nil)
        let screenRect = containerWindow.convertToScreen(rectInWindow)
        return !screenRect.isEmpty && screenRect.contains(screenPoint)
    }

    func isResponderInInspector(_ responder: NSResponder?, in window: NSWindow) -> Bool {
        if window.identifier?.rawValue == BrowserWindowScene.id {
            return true
        }
        guard let container = inspectorContainerView,
              let containerWindow = container.window,
              containerWindow.windowNumber == window.windowNumber,
              !container.isHiddenOrHasHiddenAncestor else {
            return false
        }
        guard let view = responder as? NSView, view.window === containerWindow else {
            return false
        }
        if view.isDescendant(of: container) {
            return true
        }
        let containerScreenRect = containerWindow.convertToScreen(container.convert(container.bounds, to: nil))
        let responderScreenRect = containerWindow.convertToScreen(view.convert(view.bounds, to: nil))
        guard !containerScreenRect.isEmpty, !responderScreenRect.isEmpty else { return false }
        return containerScreenRect.contains(CGPoint(x: responderScreenRect.midX, y: responderScreenRect.midY))
    }

    func registerStructuredProvider(_ provider: StructuredProvider) {
        structuredProviders[provider.id] = provider
    }

    func unregisterStructuredProvider(id: UUID) {
        structuredProviders.removeValue(forKey: id)
    }

    func registerTaggedSurface(
        id: UUID,
        view: NSView,
        tag: AnnotationSurfaceTag,
        origin: SidecarTriggerOrigin? = nil,
        lineResolver: ((String) -> ClosedRange<Int>)? = nil
    ) {
        taggedSurfaces[id] = TaggedSurface(
            id: id,
            view: view,
            tag: tag,
            origin: origin,
            lineResolver: lineResolver
        )
    }

    func unregisterTaggedSurface(id: UUID) {
        taggedSurfaces.removeValue(forKey: id)
    }

    // MARK: - Selection capture

    /// Captures the active text selection inside `window` using Tier 1 structured
    /// adapters first (zero clipboard touch), then read-only `NSTextView`, then
    /// an atomic clipboard-preserving responder probe for SwiftUI selectable text.
    func captureCurrentSelection(
        in window: NSWindow,
        pointerScreenPoint: CGPoint? = nil,
        allowClipboardProbe: Bool = true
    ) -> TextSelectionSnapshot? {
        let windowNumber = window.windowNumber

        // 1. Check Tier 1 structured providers (Code Editor, Terminal, etc.)
        if let structured = captureFromStructuredProviders(
            windowNumber: windowNumber,
            pointerScreenPoint: pointerScreenPoint,
            firstResponder: window.firstResponder
        ) {
            return structured
        }

        // 2. Check active Diff selection when inside the same window
        if let diffSelection = activeDiffSelection,
           diffSelection.windowNumber == windowNumber,
           !diffSelection.isEmpty {
            return diffSelection
        }

        // 3. Never capture selections from editable prompt inputs, search bars, or sheets
        if Self.isExcludedEditableResponder(window.firstResponder) {
            return nil
        }

        // 4. Direct read for read-only NSTextView responders (zero clipboard touch)
        var extractedText: String?
        if let textView = window.firstResponder as? NSTextView, !textView.isEditable {
            let range = textView.selectedRange()
            if range.length > 0 {
                let ns = textView.string as NSString
                if NSMaxRange(range) <= ns.length {
                    extractedText = ns.substring(with: range)
                }
            }
        }

        // 5. Atomic clipboard-preserving responder probe (SwiftUI Text selection)
        if extractedText == nil, allowClipboardProbe {
            extractedText = ClipboardPreservingSelectionProbe.extractSelectionText(in: window)
        }

        guard let rawText = extractedText,
              !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let resolvedPoint = pointerScreenPoint ?? responderAnchorPoint(in: window)
        let anchorRect = CGRect(
            x: resolvedPoint.x - 16,
            y: resolvedPoint.y - 10,
            width: 32,
            height: 20
        )
        let resolvedTag = resolveTaggedSurface(
            in: window,
            screenPoint: resolvedPoint,
            selectedText: rawText
        )
        let source = resolvedTag?.source ?? .selection(surfaceLabel: L10n.string("Selection"))
        let origin: SidecarTriggerOrigin = {
            if let explicitOrigin = resolvedTag?.origin {
                return explicitOrigin
            }
            if isPointInInspector(resolvedPoint, in: window) {
                return .inspectorTab
            }
            return source.defaultSidecarTriggerOrigin
        }()

        return TextSelectionSnapshot(
            source: source,
            selectedText: rawText,
            screenRect: anchorRect,
            windowNumber: windowNumber,
            origin: origin
        )
    }

    private func captureFromStructuredProviders(
        windowNumber: Int,
        pointerScreenPoint: CGPoint?,
        firstResponder: NSResponder?
    ) -> TextSelectionSnapshot? {
        // Prefer the provider whose screen rect directly contains the pointer
        if let point = pointerScreenPoint {
            for provider in structuredProviders.values {
                guard provider.windowNumberProvider() == windowNumber else { continue }
                let rect = provider.screenRectProvider()
                if rect.contains(point), let snap = provider.selectionProvider(point), !snap.isEmpty {
                    return snap
                }
            }
        }

        // Fallback for keyboard shortcuts (⌘L / ⌘⇧L): match provider containing firstResponder
        let responderPoint: CGPoint? = {
            guard let view = firstResponder as? NSView, let win = view.window else { return nil }
            let winRect = view.convert(view.bounds, to: nil)
            let screenRect = win.convertToScreen(winRect)
            return CGPoint(x: screenRect.midX, y: screenRect.midY)
        }()

        for provider in structuredProviders.values {
            guard provider.windowNumberProvider() == windowNumber else { continue }
            let rect = provider.screenRectProvider()
            if let rp = responderPoint, !rect.isEmpty, rect.contains(rp) {
                if let snap = provider.selectionProvider(pointerScreenPoint), !snap.isEmpty {
                    return snap
                }
            }
        }
        return nil
    }

    private func resolveTaggedSurface(
        in window: NSWindow,
        screenPoint: CGPoint,
        selectedText: String
    ) -> (source: AnnotationSource, origin: SidecarTriggerOrigin?)? {
        var bestMatch: (
            area: CGFloat,
            tag: AnnotationSurfaceTag,
            origin: SidecarTriggerOrigin?,
            lineResolver: ((String) -> ClosedRange<Int>)?
        )?
        var staleIDs: [UUID] = []

        for (id, entry) in taggedSurfaces {
            guard let view = entry.view else {
                staleIDs.append(id)
                continue
            }
            guard let entryWindow = view.window, entryWindow.windowNumber == window.windowNumber else {
                continue
            }
            guard !view.isHiddenOrHasHiddenAncestor else { continue }
            let rectInWindow = view.convert(view.bounds, to: nil)
            let screenRect = entryWindow.convertToScreen(rectInWindow)
            guard !screenRect.isEmpty, screenRect.contains(screenPoint) else { continue }
            let area = screenRect.width * screenRect.height
            if bestMatch == nil || area < bestMatch!.area {
                bestMatch = (area: area, tag: entry.tag, origin: entry.origin, lineResolver: entry.lineResolver)
            }
        }

        for id in staleIDs {
            taggedSurfaces.removeValue(forKey: id)
        }
        guard let bestMatch else { return nil }
        let lineRange = bestMatch.lineResolver?(selectedText)
        return (bestMatch.tag.makeSource(lineRange: lineRange), bestMatch.origin)
    }

    private func responderAnchorPoint(in window: NSWindow) -> CGPoint {
        if let view = window.firstResponder as? NSView, view.window === window {
            let winRect = view.convert(view.bounds, to: nil)
            let screenRect = window.convertToScreen(winRect)
            if !screenRect.isEmpty {
                return CGPoint(x: screenRect.midX, y: min(screenRect.maxY - 24, screenRect.midY))
            }
        }
        let frame = window.frame
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    /// Returns `true` when `responder` is an editable prompt/form input where
    /// selecting text should NEVER spawn a floating annotation pill.
    /// (`CodeEditSourceEditor`'s `TextView` is handled by Tier 1 before this check.)
    static func isExcludedEditableResponder(_ responder: NSResponder?) -> Bool {
        guard let responder else { return false }
        let className = String(describing: type(of: responder))
        if className.contains("STTextView") || className.contains("Composer") || className.contains("DiffCommentNSTextView") {
            return true
        }
        if let textView = responder as? NSTextView, textView.isEditable {
            return true
        }
        if responder is NSTextField {
            return true
        }
        return false
    }
}

// MARK: - Atomic Clipboard-Preserving Responder Probe

@MainActor
enum ClipboardPreservingSelectionProbe {
    /// Extracts the current selection from non-NSTextView responders (e.g. SwiftUI
    /// `.textSelection(.enabled)` views) by snapshotting `NSPasteboard.general`, invoking `#selector(NSText.copy(_:))`,
    /// reading the copied string, and immediately restoring the user's exact clipboard.
    static func extractSelectionText(in window: NSWindow) -> String? {
        guard window.isKeyWindow || window.isMainWindow else { return nil }
        guard let responder = window.firstResponder else { return nil }
        guard responder.responds(to: #selector(NSText.copy(_:)))
                || NSApp.target(forAction: #selector(NSText.copy(_:)), to: nil, from: nil) != nil else {
            return nil
        }

        let pasteboard = NSPasteboard.general
        let savedItems = snapshotPasteboard(pasteboard)
        let beforeCount = pasteboard.changeCount

        let handled = NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
        guard handled, pasteboard.changeCount != beforeCount else {
            return nil
        }

        let extracted = pasteboard.string(forType: .string)
        restorePasteboard(pasteboard, from: savedItems)
        return extracted
    }

    private struct SavedPasteboardItem {
        var dataByType: [(NSPasteboard.PasteboardType, Data)]
    }

    private static func snapshotPasteboard(_ pasteboard: NSPasteboard) -> [SavedPasteboardItem] {
        guard let items = pasteboard.pasteboardItems else { return [] }
        return items.map { item in
            var pairs: [(NSPasteboard.PasteboardType, Data)] = []
            for type in item.types {
                if let data = item.data(forType: type) {
                    pairs.append((type, data))
                }
            }
            return SavedPasteboardItem(dataByType: pairs)
        }
    }

    private static func restorePasteboard(_ pasteboard: NSPasteboard, from saved: [SavedPasteboardItem]) {
        pasteboard.clearContents()
        guard !saved.isEmpty else { return }
        let restored: [NSPasteboardItem] = saved.map { entry in
            let item = NSPasteboardItem()
            for (type, data) in entry.dataByType {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(restored)
    }
}

// MARK: - Lightweight SwiftUI Surface Tagging Modifier

struct AnnotationSurfaceTagModifier: ViewModifier {
    var tag: AnnotationSurfaceTag
    var registry: AnnotationSurfaceRegistry
    var origin: SidecarTriggerOrigin?
    var lineResolver: ((String) -> ClosedRange<Int>)?

    func body(content: Content) -> some View {
        content.background(
            AnnotationSurfaceAnchorView(
                tag: tag,
                registry: registry,
                origin: origin,
                lineResolver: lineResolver
            )
            .allowsHitTesting(false)
        )
    }
}

extension View {
    func annotationSurface(
        _ tag: AnnotationSurfaceTag,
        in registry: AnnotationSurfaceRegistry,
        origin: SidecarTriggerOrigin? = nil,
        lineResolver: ((String) -> ClosedRange<Int>)? = nil
    ) -> some View {
        modifier(
            AnnotationSurfaceTagModifier(
                tag: tag,
                registry: registry,
                origin: origin,
                lineResolver: lineResolver
            )
        )
    }

    func inspectorOriginContainer(in registry: AnnotationSurfaceRegistry) -> some View {
        background(
            InspectorContainerAnchorView(registry: registry)
                .allowsHitTesting(false)
        )
    }
}

private struct InspectorContainerAnchorView: NSViewRepresentable {
    var registry: AnnotationSurfaceRegistry

    func makeCoordinator() -> Coordinator {
        Coordinator(registry: registry)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        context.coordinator.attach(view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.attach(nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach(nsView)
    }

    @MainActor
    final class Coordinator {
        weak var registry: AnnotationSurfaceRegistry?

        init(registry: AnnotationSurfaceRegistry) {
            self.registry = registry
        }

        func attach(_ view: NSView) {
            registry?.registerInspectorContainer(view)
        }

        func detach(_ view: NSView) {
            registry?.unregisterInspectorContainer(view)
        }
    }
}

private struct AnnotationSurfaceAnchorView: NSViewRepresentable {
    var tag: AnnotationSurfaceTag
    var registry: AnnotationSurfaceRegistry
    var origin: SidecarTriggerOrigin?
    var lineResolver: ((String) -> ClosedRange<Int>)?

    func makeCoordinator() -> Coordinator {
        Coordinator(registry: registry)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        context.coordinator.register(view: view, tag: tag, origin: origin, lineResolver: lineResolver)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.register(view: nsView, tag: tag, origin: origin, lineResolver: lineResolver)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.unregister()
    }

    @MainActor
    final class Coordinator {
        let id = UUID()
        weak var registry: AnnotationSurfaceRegistry?

        init(registry: AnnotationSurfaceRegistry) {
            self.registry = registry
        }

        func register(
            view: NSView,
            tag: AnnotationSurfaceTag,
            origin: SidecarTriggerOrigin?,
            lineResolver: ((String) -> ClosedRange<Int>)?
        ) {
            registry?.registerTaggedSurface(
                id: id,
                view: view,
                tag: tag,
                origin: origin,
                lineResolver: lineResolver
            )
        }

        func unregister() {
            registry?.unregisterTaggedSurface(id: id)
        }
    }
}
