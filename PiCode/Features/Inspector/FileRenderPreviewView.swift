//
//  FileRenderPreviewView.swift
//  PiCode
//
//  Shared file rendering surface for dual-mode (`Preview` / `Raw`) files:
//  - Markdown (`.md`, `.markdown`, `.mdx`) via sandboxed `WKWebView` sharing
//    `TranscriptWebTemplate`'s GFM renderer & syntax palettes
//  - SVG (`.svg`) via Retina-crisp sandboxed `WKWebView` with backdrop switcher
//  - HTML (`.html`, `.htm`, `.xhtml`) via static script-disabled `WKWebView`
//  - JSON / JSONL (`.json`, `.jsonl`, `.ndjson`, `.geojson`) via searchable,
//    flattened `LazyVStack` collapsible tree
//  - CSV / TSV (`.csv`, `.tsv`) via searchable 2D scrollable data table
//  - Raster images (`.png`, `.jpg`, `.webp`, ...) with backdrop switcher
//
//  Every preview surface integrates with Pie's unified review-annotation
//  pipeline (floating Liquid Glass selection pill, ⌘L / ⌘⇧L shortcuts, native
//  context menus, and image/snapshot routing to Main & Sidecar).
//

import AppKit
import ImageIO
import SwiftUI
import WebKit

// MARK: - Compact Preview / Raw Segmented Control

struct FileViewModeControl: View {
    @Binding var selection: FileViewMode

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        DiffSegmentedControl(
            selection: $selection,
            options: [
                DiffSegmentedOption(value: FileViewMode.preview, title: "Preview"),
                DiffSegmentedOption(value: FileViewMode.raw, title: "Raw")
            ],
            expandsHorizontally: false,
            style: .embedded
        )
    }
}

// MARK: - Unified File Render Router

struct FileRenderPreviewView: View {
    var filePath: String
    var relativePath: String? = nil
    var kind: FileRenderKind
    var text: String
    var state: AppState? = nil
    var isCompact: Bool = false
    var onSwitchToRaw: () -> Void

    @Environment(\.locale) private var locale

    private var effectiveRelativePath: String {
        if let relativePath, !relativePath.isEmpty {
            return relativePath
        }
        if let root = state?.activeController?.projectPath ?? state?.selectedProject?.path {
            return InspectorPathHelper.relativePath(of: filePath, from: root)
        }
        return (filePath as NSString).lastPathComponent
    }

    var body: some View {
        let _ = locale
        let relPath = effectiveRelativePath
        switch kind {
        case .markdown:
            MarkdownDocumentPreviewView(
                filePath: filePath,
                relativePath: relPath,
                text: text,
                state: state,
                isCompact: isCompact,
                onSwitchToRaw: onSwitchToRaw
            )
        case .svg:
            SVGFilePreviewView(
                filePath: filePath,
                relativePath: relPath,
                svgMarkup: text,
                state: state,
                isCompact: isCompact
            )
        case .html:
            HTMLFilePreviewView(
                filePath: filePath,
                relativePath: relPath,
                rawHTML: text,
                state: state
            )
        case .json, .jsonl:
            JSONTreePreviewView(
                relativePath: relPath,
                text: text,
                isJSONLines: kind == .jsonl,
                state: state,
                isCompact: isCompact,
                onSwitchToRaw: onSwitchToRaw
            )
        case .csv, .tsv:
            CSVTablePreviewView(
                relativePath: relPath,
                text: text,
                delimiter: kind.tableDelimiter,
                state: state,
                isCompact: isCompact,
                onSwitchToRaw: onSwitchToRaw
            )
        }
    }
}

// MARK: - Isolated WebView Selection Bridge & Annotatable WKWebView

enum FilePreviewWebMenuAction: Int {
    case annotateSelection = 1
    case askSidecar = 2
    case quoteInMain = 3
    case annotateFile = 4
    case sendSnapshotToSidecar = 5
    case sendSnapshotToMain = 6
}

enum FilePreviewWebSelectionBridge {
    /// Isolated WebKit content world so selection observation works cleanly even
    /// when `WKWebpagePreferences.allowsContentJavaScript` is `false` (HTML/SVG)
    /// without ever exposing the bridge to untrusted page content.
    @MainActor
    static let isolatedWorld = WKContentWorld.world(name: "pie.filePreview.selection")
    static let handlerName = "pieFilePreviewSelection"

    struct CachedSelection: Equatable, Sendable {
        var text: String
        var heading: String?
        var viewportRect: CGRect?
    }

    static let observerScriptSource = #"""
    (() => {
      if (window.__pieFilePreviewSelectionInstalled) return;
      window.__pieFilePreviewSelectionInstalled = true;

      function findHeadingHint(node) {
        let el = node && node.nodeType === 1 ? node : node?.parentElement;
        if (!el) return '';
        const headings = document.querySelectorAll('h1, h2, h3, h4, h5, h6');
        if (!headings.length) return '';
        let best = '';
        for (let i = 0; i < headings.length; i++) {
          const h = headings[i];
          const pos = h.compareDocumentPosition(el);
          if (h === el || (pos & Node.DOCUMENT_POSITION_FOLLOWING) || (pos & Node.DOCUMENT_POSITION_CONTAINED_BY)) {
            best = (h.textContent || '').trim();
          } else {
            break;
          }
        }
        return best;
      }

      function readSelectionPayload() {
        const sel = window.getSelection();
        const text = sel ? sel.toString() : '';
        if (!sel || sel.rangeCount === 0 || !text || !text.trim()) {
          return { type: 'selectionChanged', text: '', heading: '', rect: null };
        }
        const range = sel.getRangeAt(0);
        let rect = range.getBoundingClientRect();
        if ((!rect || (rect.width === 0 && rect.height === 0)) && range.getClientRects) {
          const rects = range.getClientRects();
          if (rects && rects.length > 0) rect = rects[0];
        }
        const rectPayload = rect && (rect.width > 0 || rect.height > 0)
          ? { x: rect.left, y: rect.top, width: rect.width, height: rect.height }
          : null;
        return {
          type: 'selectionChanged',
          text,
          heading: findHeadingHint(range.startContainer),
          rect: rectPayload
        };
      }

      window.__pieReadFilePreviewSelection = readSelectionPayload;

      let timer = null;
      let lastKey = '';
      function publish(force) {
        const payload = readSelectionPayload();
        const r = payload.rect;
        const key = payload.text + '|' + payload.heading + '|' + (r ? Math.round(r.x) + ',' + Math.round(r.y) + ',' + Math.round(r.width) : '');
        if (!force && key === lastKey) return;
        lastKey = key;
        try {
          window.webkit?.messageHandlers?.pieFilePreviewSelection?.postMessage(payload);
        } catch (_) {}
      }

      function schedulePublish() {
        if (timer) clearTimeout(timer);
        timer = setTimeout(() => { timer = null; publish(false); }, 16);
      }

      document.addEventListener('selectionchange', schedulePublish, true);
      document.addEventListener('mouseup', () => setTimeout(() => publish(true), 0), true);
      document.addEventListener('keyup', schedulePublish, true);
      document.addEventListener('contextmenu', () => publish(true), true);
    })();
    """#

    static let snapshotFunctionJS = #"""
    if (typeof window.__pieReadFilePreviewSelection === 'function') {
      return window.__pieReadFilePreviewSelection();
    }
    const sel = window.getSelection();
    const text = sel ? sel.toString() : '';
    if (!sel || sel.rangeCount === 0 || !text || !text.trim()) {
      return null;
    }
    const range = sel.getRangeAt(0);
    let rect = range.getBoundingClientRect();
    if ((!rect || (rect.width === 0 && rect.height === 0)) && range.getClientRects) {
      const rects = range.getClientRects();
      if (rects && rects.length > 0) rect = rects[0];
    }
    return {
      text,
      heading: '',
      rect: rect && (rect.width > 0 || rect.height > 0)
        ? { x: rect.left, y: rect.top, width: rect.width, height: rect.height }
        : null
    };
    """#

    @MainActor
    static func makeObserverUserScript() -> WKUserScript {
        WKUserScript(
            source: observerScriptSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: isolatedWorld
        )
    }

    static func parseSelectionPayload(_ body: Any) -> CachedSelection? {
        guard let dict = body as? [String: Any],
              let rawText = dict["text"] as? String,
              !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let heading = (dict["heading"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedHeading = (heading?.isEmpty == false) ? heading : nil
        var viewportRect: CGRect?
        if let rectDict = dict["rect"] as? [String: Any],
           let x = (rectDict["x"] as? NSNumber)?.doubleValue,
           let y = (rectDict["y"] as? NSNumber)?.doubleValue,
           let w = (rectDict["width"] as? NSNumber)?.doubleValue,
           let h = (rectDict["height"] as? NSNumber)?.doubleValue,
           w > 0 || h > 0 {
            viewportRect = CGRect(x: x, y: y, width: max(1, w), height: max(1, h))
        }
        return CachedSelection(text: rawText, heading: normalizedHeading, viewportRect: viewportRect)
    }

    @MainActor
    static func screenRect(
        for viewportRect: CGRect?,
        in webView: WKWebView,
        pointerScreenPoint: CGPoint?
    ) -> CGRect {
        guard let window = webView.window else { return .zero }
        let webScreenRect = window.convertToScreen(webView.convert(webView.bounds, to: nil))

        if let viewportRect {
            let localY: CGFloat = webView.isFlipped
                ? viewportRect.origin.y
                : (webView.bounds.height - viewportRect.origin.y - viewportRect.height)
            let localRect = CGRect(
                x: viewportRect.origin.x,
                y: localY,
                width: max(1, viewportRect.width),
                height: max(1, viewportRect.height)
            )
            let converted = window.convertToScreen(webView.convert(localRect, to: nil))
            if !converted.isEmpty && webScreenRect.intersects(converted) {
                return converted
            }
        }

        if let point = pointerScreenPoint {
            return CGRect(x: point.x - 16, y: point.y - 10, width: 32, height: 20)
        }
        return CGRect(
            x: webScreenRect.midX - 16,
            y: webScreenRect.midY - 10,
            width: 32,
            height: 20
        )
    }

    @MainActor
    static func capturePNG(from webView: WKWebView) async -> Data? {
        let config = WKSnapshotConfiguration()
        config.rect = webView.bounds
        guard config.rect.width > 1, config.rect.height > 1 else { return nil }
        guard let image: NSImage = await withCheckedContinuation({ continuation in
            webView.takeSnapshot(with: config) { image, _ in
                continuation.resume(returning: image)
            }
        }) else {
            return nil
        }
        guard let tiff = image.tiffRepresentation else { return nil }
        return await Task.detached(priority: .userInitiated) {
            NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        }.value
    }
}

final class PreviewAnnotatableWKWebView: WKWebView {
    var cachedHasSelection = false
    var supportsRenderedSnapshot = false
    var onContextMenuAction: ((FilePreviewWebMenuAction) -> Void)?

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard onContextMenuAction != nil else { return }

        var insertIndex = 0
        func insertItem(title: String, action: FilePreviewWebMenuAction, iconName: String) {
            let item = NSMenuItem(title: title, action: #selector(handlePreviewMenuItem(_:)), keyEquivalent: "")
            item.target = self
            item.tag = action.rawValue
            let img = NSImage.huge(iconName)
            img.size = NSSize(width: 14, height: 14)
            item.image = img
            menu.insertItem(item, at: insertIndex)
            insertIndex += 1
        }

        if cachedHasSelection {
            insertItem(title: L10n.string("Annotate Selection…"), action: .annotateSelection, iconName: "edit-02")
            insertItem(title: L10n.string("Ask Sidecar"), action: .askSidecar, iconName: "message-multiple-01")
            insertItem(title: L10n.string("Quote in Main Chat"), action: .quoteInMain, iconName: "message-01")
        } else {
            insertItem(title: L10n.string("Annotate File…"), action: .annotateFile, iconName: "edit-02")
            insertItem(title: L10n.string("Ask Sidecar"), action: .askSidecar, iconName: "message-multiple-01")
            insertItem(title: L10n.string("Quote in Main Chat"), action: .quoteInMain, iconName: "message-01")
        }

        if supportsRenderedSnapshot {
            menu.insertItem(.separator(), at: insertIndex)
            insertIndex += 1
            insertItem(title: L10n.string("Send Preview to Sidecar"), action: .sendSnapshotToSidecar, iconName: "image-01")
            insertItem(title: L10n.string("Send Preview to Main"), action: .sendSnapshotToMain, iconName: "image-01")
        }

        menu.insertItem(.separator(), at: insertIndex)
    }

    @objc
    private func handlePreviewMenuItem(_ sender: NSMenuItem) {
        guard let action = FilePreviewWebMenuAction(rawValue: sender.tag) else { return }
        onContextMenuAction?(action)
    }
}

@MainActor
private final class FilePreviewWebActionProxy {
    var onAnnotate: (() -> Void)?
    var onSendSnapshot: ((AnnotationRouteTarget) -> Void)?
}

@MainActor
private final class FilePreviewWebAnnotationController {
    private let providerID = UUID()
    private weak var webView: PreviewAnnotatableWKWebView?
    private weak var registeredRegistry: AnnotationSurfaceRegistry?
    private weak var state: AppState?

    private var filePath: String = ""
    private var relativePath: String = ""
    private var rawSourceText: String = ""
    private var fallbackKindLabel: String?
    private var cachedSelection: FilePreviewWebSelectionBridge.CachedSelection?

    func attach(
        webView: PreviewAnnotatableWKWebView,
        state: AppState?,
        filePath: String,
        relativePath: String,
        rawSourceText: String,
        fallbackKindLabel: String? = nil
    ) {
        self.webView = webView
        self.state = state
        self.filePath = filePath
        self.relativePath = relativePath
        self.rawSourceText = rawSourceText
        self.fallbackKindLabel = fallbackKindLabel

        webView.onContextMenuAction = { [weak self] action in
            self?.handleContextMenuAction(action)
        }

        let targetRegistry = state?.annotationSurfaces
        if registeredRegistry !== targetRegistry {
            registeredRegistry?.unregisterStructuredProvider(id: providerID)
            registeredRegistry = targetRegistry
            targetRegistry?.registerStructuredProvider(
                AnnotationSurfaceRegistry.StructuredProvider(
                    id: providerID,
                    surfaceKind: "filePreviewWeb",
                    windowNumberProvider: { [weak self] in
                        self?.webView?.window?.windowNumber
                    },
                    screenRectProvider: { [weak self] in
                        self?.webViewScreenRect ?? .zero
                    },
                    selectionProvider: { [weak self] pointerScreenPoint in
                        self?.captureStructuredSelection(pointerScreenPoint: pointerScreenPoint)
                    }
                )
            )
        }
    }

    func detach() {
        registeredRegistry?.unregisterStructuredProvider(id: providerID)
        registeredRegistry = nil
        webView?.onContextMenuAction = nil
        webView?.cachedHasSelection = false
        webView = nil
        cachedSelection = nil
    }

    func clearSelection() {
        cachedSelection = nil
        webView?.cachedHasSelection = false
    }

    func handleSelectionMessage(_ body: Any) {
        let parsed = FilePreviewWebSelectionBridge.parseSelectionPayload(body)
        cachedSelection = parsed
        webView?.cachedHasSelection = (parsed != nil)
    }

    func triggerAnnotateFromToolbar() {
        guard let state else { return }
        if let snap = captureStructuredSelection(pointerScreenPoint: nil) {
            state.presentQuickAnnotation(for: snap)
            return
        }
        Task { @MainActor [weak self] in
            guard let self, let state = self.state else { return }
            let snapshot = await self.captureLiveSelectionAsync() ?? self.wholeFileSnapshot()
            state.presentQuickAnnotation(for: snapshot)
        }
    }

    func triggerSnapshot(to target: AnnotationRouteTarget) {
        guard let webView, let state else { return }
        let currentFilePath = filePath
        let currentRelativePath = relativePath
        Task { @MainActor in
            guard let pngData = await FilePreviewWebSelectionBridge.capturePNG(from: webView) else {
                state.showToast(L10n.string("Could not capture preview snapshot."))
                return
            }
            await state.sendFilePreviewSnapshotPNG(
                pngData,
                filePath: currentFilePath,
                relativePath: currentRelativePath,
                to: target
            )
        }
    }

    private var webViewScreenRect: CGRect {
        guard let webView, let window = webView.window, !webView.isHiddenOrHasHiddenAncestor else {
            return .zero
        }
        return window.convertToScreen(webView.convert(webView.bounds, to: nil))
    }

    private func captureStructuredSelection(pointerScreenPoint: CGPoint?) -> TextSelectionSnapshot? {
        guard let webView, let window = webView.window, !webView.isHiddenOrHasHiddenAncestor else {
            return nil
        }
        guard let selection = cachedSelection else { return nil }
        return makeSelectionSnapshot(from: selection, in: webView, window: window, pointerScreenPoint: pointerScreenPoint)
    }

    private func captureLiveSelectionAsync() async -> TextSelectionSnapshot? {
        guard let webView, let window = webView.window else { return nil }
        guard let raw = try? await webView.callAsyncJavaScript(
            FilePreviewWebSelectionBridge.snapshotFunctionJS,
            arguments: [:],
            in: nil,
            contentWorld: FilePreviewWebSelectionBridge.isolatedWorld
        ), let selection = FilePreviewWebSelectionBridge.parseSelectionPayload(raw) else {
            return nil
        }
        cachedSelection = selection
        webView.cachedHasSelection = true
        return makeSelectionSnapshot(from: selection, in: webView, window: window, pointerScreenPoint: nil)
    }

    private func makeSelectionSnapshot(
        from selection: FilePreviewWebSelectionBridge.CachedSelection,
        in webView: WKWebView,
        window: NSWindow,
        pointerScreenPoint: CGPoint?
    ) -> TextSelectionSnapshot {
        let lineRange = FilePreviewSourceLocator.locateLineRange(
            for: selection.text,
            in: rawSourceText,
            headingHint: selection.heading
        )
        let screenRect = FilePreviewWebSelectionBridge.screenRect(
            for: selection.viewportRect,
            in: webView,
            pointerScreenPoint: pointerScreenPoint
        )
        return TextSelectionSnapshot(
            source: .file(
                filePath: relativePath,
                startLine: lineRange.lowerBound,
                endLine: lineRange.upperBound
            ),
            selectedText: selection.text,
            screenRect: screenRect,
            windowNumber: window.windowNumber,
            origin: .inspectorTab
        )
    }

    private func wholeFileSnapshot() -> TextSelectionSnapshot {
        let trimmed = rawSourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let previewText: String
        if !trimmed.isEmpty {
            previewText = String(trimmed.prefix(1_200))
        } else if let fallbackKindLabel {
            previewText = "\(fallbackKindLabel): \(relativePath)"
        } else {
            previewText = relativePath
        }
        return TextSelectionSnapshot(
            source: .file(filePath: relativePath, startLine: 1, endLine: 1),
            selectedText: previewText,
            screenRect: .zero,
            windowNumber: webView?.window?.windowNumber ?? NSApp.keyWindow?.windowNumber ?? 0,
            origin: .inspectorTab
        )
    }

    private func handleContextMenuAction(_ action: FilePreviewWebMenuAction) {
        guard let state else { return }
        switch action {
        case .annotateFile:
            state.presentQuickAnnotation(for: wholeFileSnapshot())

        case .annotateSelection, .askSidecar, .quoteInMain:
            Task { @MainActor [weak self] in
                guard let self, let state = self.state else { return }
                let snapshot: TextSelectionSnapshot
                if let cached = self.captureStructuredSelection(pointerScreenPoint: nil) {
                    snapshot = cached
                } else if let live = await self.captureLiveSelectionAsync() {
                    snapshot = live
                } else {
                    snapshot = self.wholeFileSnapshot()
                }
                switch action {
                case .annotateSelection:
                    state.presentQuickAnnotation(for: snapshot)
                case .askSidecar:
                    await state.sendSelection(snapshot, note: nil, to: .sidecar)
                case .quoteInMain:
                    await state.sendSelection(snapshot, note: nil, to: .main)
                default:
                    break
                }
            }

        case .sendSnapshotToSidecar:
            triggerSnapshot(to: .sidecar)

        case .sendSnapshotToMain:
            triggerSnapshot(to: .main)
        }
    }
}

private final class WeakPreviewScriptHandler: NSObject, WKScriptMessageHandler {
    private let onMessage: @MainActor (WKScriptMessage) -> Void

    init(onMessage: @escaping @MainActor (WKScriptMessage) -> Void) {
        self.onMessage = onMessage
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        MainActor.assumeIsolated {
            onMessage(message)
        }
    }
}

// MARK: - Markdown Preview

private struct MarkdownDocumentPreviewView: View {
    private static let maxPreviewBytes = 400_000

    var filePath: String
    var relativePath: String
    var text: String
    var state: AppState?
    var isCompact: Bool
    var onSwitchToRaw: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.piAppearanceRevision) private var appearanceRevision

    private var previewSlice: (content: String, truncated: Bool) {
        if text.utf8.count <= Self.maxPreviewBytes {
            return (text, false)
        }
        let endIdx = text.utf8.index(text.startIndex, offsetBy: Self.maxPreviewBytes, limitedBy: text.endIndex) ?? text.endIndex
        let safeIdx = String.Index(endIdx, within: text) ?? text.endIndex
        return (String(text[..<safeIdx]), true)
    }

    private var previewOptions: FileHTMLPreviewDocument.MarkdownPreviewOptions {
        let _ = appearanceRevision
        let isDark = colorScheme == .dark
        let resolved = state?.preferences.resolvedTheme(isDark: isDark) ?? AppTheme.resolved(isDark: isDark)
        return FileHTMLPreviewDocument.MarkdownPreviewOptions(
            palette: resolved,
            baseFontSize: Double(Typography.baseSize),
            codeFontFamily: Typography.codeFontFamilyName,
            isCompact: isCompact,
            copyLabel: L10n.string("Copy"),
            copiedLabel: L10n.string("Copied")
        )
    }

    var body: some View {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            EmptyStateView(
                systemImage: "file-01",
                title: "Empty file",
                message: "This file has no content."
            )
        } else {
            let slice = previewSlice
            VStack(spacing: 0) {
                if slice.truncated {
                    previewNoticeStrip(
                        icon: "alert-01",
                        message: "Large preview truncated",
                        actionTitle: "View Raw",
                        action: onSwitchToRaw
                    )
                    Rectangle()
                        .fill(AppTheme.cardStroke)
                        .frame(height: 1)
                }

                MarkdownWebPreviewView(
                    filePath: filePath,
                    relativePath: relativePath,
                    markdown: slice.content,
                    rawSourceText: text,
                    options: previewOptions,
                    state: state,
                    onOpenFile: { rawPath, line in
                        openReferencedFile(rawPath, line: line)
                    },
                    onOpenWebURL: { url in
                        if let state {
                            state.openWebURL(url)
                        } else {
                            WorkspaceLauncher.openWebURL(url.absoluteString)
                        }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(AppTheme.background)
        }
    }

    private func openReferencedFile(_ rawPath: String, line: Int?) {
        let expanded = (rawPath as NSString).expandingTildeInPath
        let candidates: [String]
        if expanded.hasPrefix("/") {
            candidates = [expanded]
        } else {
            var list: [String] = []
            let parentDir = (filePath as NSString).deletingLastPathComponent
            if !parentDir.isEmpty {
                list.append((parentDir as NSString).appendingPathComponent(expanded))
            }
            if let root = state?.activeController?.projectPath ?? state?.selectedProject?.path {
                list.append((root as NSString).appendingPathComponent(expanded))
            }
            candidates = list
        }
        if let resolved = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) {
            state?.openInInspector(path: resolved, line: line)
        } else {
            state?.showToast(L10n.string("File not found: \(rawPath)"))
        }
    }
}

private struct MarkdownWebPreviewView: NSViewRepresentable {
    var filePath: String
    var relativePath: String
    var markdown: String
    var rawSourceText: String
    var options: FileHTMLPreviewDocument.MarkdownPreviewOptions
    var state: AppState?
    var onOpenFile: @MainActor (String, Int?) -> Void
    var onOpenWebURL: @MainActor (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onOpenFile: onOpenFile, onOpenWebURL: onOpenWebURL)
    }

    func makeNSView(context: Context) -> PreviewAnnotatableWKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let coordinator = context.coordinator
        config.userContentController.add(
            WeakPreviewScriptHandler { [weak coordinator] message in
                coordinator?.handleCopyMessage(message.body)
            },
            name: Coordinator.bridgeName
        )
        config.userContentController.addUserScript(FilePreviewWebSelectionBridge.makeObserverUserScript())
        config.userContentController.add(
            WeakPreviewScriptHandler { [weak coordinator] message in
                coordinator?.annotationController.handleSelectionMessage(message.body)
            },
            contentWorld: FilePreviewWebSelectionBridge.isolatedWorld,
            name: FilePreviewWebSelectionBridge.handlerName
        )

        let webView = PreviewAnnotatableWKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = coordinator
        webView.supportsRenderedSnapshot = false
        webView.setValue(false, forKey: "drawsBackground")
        coordinator.annotationController.attach(
            webView: webView,
            state: state,
            filePath: filePath,
            relativePath: relativePath,
            rawSourceText: rawSourceText,
            fallbackKindLabel: "Markdown"
        )
        coordinator.update(markdown: markdown, options: options, into: webView)
        return webView
    }

    func updateNSView(_ nsView: PreviewAnnotatableWKWebView, context: Context) {
        context.coordinator.onOpenFile = onOpenFile
        context.coordinator.onOpenWebURL = onOpenWebURL
        context.coordinator.annotationController.attach(
            webView: nsView,
            state: state,
            filePath: filePath,
            relativePath: relativePath,
            rawSourceText: rawSourceText,
            fallbackKindLabel: "Markdown"
        )
        context.coordinator.update(markdown: markdown, options: options, into: nsView)
    }

    static func dismantleNSView(_ nsView: PreviewAnnotatableWKWebView, coordinator: Coordinator) {
        coordinator.annotationController.detach()
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: Coordinator.bridgeName)
        nsView.configuration.userContentController.removeScriptMessageHandler(
            forName: FilePreviewWebSelectionBridge.handlerName,
            contentWorld: FilePreviewWebSelectionBridge.isolatedWorld
        )
        nsView.configuration.userContentController.removeAllUserScripts()
        nsView.stopLoading()
        nsView.navigationDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        static let bridgeName = "pieMarkdownBridge"

        let annotationController = FilePreviewWebAnnotationController()
        var onOpenFile: @MainActor (String, Int?) -> Void
        var onOpenWebURL: @MainActor (URL) -> Void

        private var lastMarkdown: String?
        private var lastOptions: FileHTMLPreviewDocument.MarkdownPreviewOptions?

        init(
            onOpenFile: @escaping @MainActor (String, Int?) -> Void,
            onOpenWebURL: @escaping @MainActor (URL) -> Void
        ) {
            self.onOpenFile = onOpenFile
            self.onOpenWebURL = onOpenWebURL
        }

        func update(
            markdown: String,
            options: FileHTMLPreviewDocument.MarkdownPreviewOptions,
            into webView: WKWebView
        ) {
            guard lastMarkdown != markdown || lastOptions != options else { return }
            lastMarkdown = markdown
            lastOptions = options
            let targetAppearance = NSAppearance(named: options.palette.isDark ? .darkAqua : .aqua)
            if webView.appearance?.name != targetAppearance?.name {
                webView.appearance = targetAppearance
            }
            annotationController.clearSelection()
            let html = FileHTMLPreviewDocument.markdownDocument(markdown: markdown, options: options)
            webView.loadHTMLString(html, baseURL: nil)
        }

        func handleCopyMessage(_ body: Any) {
            guard let dict = body as? [String: Any],
                  (dict["type"] as? String) == "copyCode",
                  let text = dict["text"] as? String else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            preferences: WKWebpagePreferences,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
        ) {
            if navigationAction.navigationType == .other {
                let scheme = navigationAction.request.url?.scheme?.lowercased()
                if scheme == nil || scheme == "about" || scheme == "data" {
                    decisionHandler(.allow, preferences)
                    return
                }
                decisionHandler(.cancel, preferences)
                return
            }

            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url {
                if url.scheme == "about", url.fragment != nil {
                    decisionHandler(.allow, preferences)
                    return
                }
                let scheme = url.scheme?.lowercased()
                if scheme == "picode" {
                    let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
                    let path = components?.queryItems?.first(where: { $0.name == "path" })?.value
                    let line = components?.queryItems?.first(where: { $0.name == "line" })?.value.flatMap(Int.init)
                    if let path {
                        onOpenFile(path, line)
                    }
                } else if scheme == "http" || scheme == "https" {
                    onOpenWebURL(url)
                } else if scheme == "mailto" {
                    NSWorkspace.shared.open(url)
                }
            }
            decisionHandler(.cancel, preferences)
        }
    }
}

// MARK: - SVG Preview

private struct SVGFilePreviewView: View {
    var filePath: String
    var relativePath: String
    var svgMarkup: String
    var state: AppState?
    var isCompact: Bool

    @State private var backdrop: FileVisualBackdrop = .checker
    @State private var renderedHTML: String?
    @State private var webProxy = FilePreviewWebActionProxy()

    private var renderKey: String {
        "\(backdrop.rawValue)::\(svgMarkup.utf8.count)::\(svgMarkup.hashValue)"
    }

    var body: some View {
        if svgMarkup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            EmptyStateView(
                systemImage: "image-01",
                title: "Empty file",
                message: "This file has no content."
            )
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Text(verbatim: "SVG")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if state != nil {
                        DiffCircularIconButton(
                            iconName: "edit-02",
                            iconSize: 11,
                            diameter: 22,
                            help: "Annotate File…"
                        ) {
                            webProxy.onAnnotate?()
                        }

                        Menu {
                            Button("Send Preview to Sidecar") {
                                webProxy.onSendSnapshot?(.sidecar)
                            }
                            Button("Send Preview to Main") {
                                webProxy.onSendSnapshot?(.main)
                            }
                        } label: {
                            HugeIcon(name: "image-01", size: 11.5)
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 22)
                                .contentShape(Circle())
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Send Preview to Chat")
                    }
                    VisualBackdropPicker(selection: $backdrop)
                }
                .padding(.horizontal, isCompact ? 10 : 12)
                .padding(.vertical, 5)
                .background(AppTheme.elevated)

                Rectangle()
                    .fill(AppTheme.cardStroke)
                    .frame(height: 1)

                if let renderedHTML {
                    SandboxedStaticWebView(
                        filePath: filePath,
                        relativePath: relativePath,
                        rawSourceText: svgMarkup,
                        fallbackKindLabel: "SVG",
                        html: renderedHTML,
                        state: state,
                        supportsRenderedSnapshot: true,
                        actionProxy: webProxy
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(AppTheme.background)
            .task(id: renderKey) {
                let markup = svgMarkup
                let bg = backdrop
                let html = await Task.detached(priority: .userInitiated) {
                    FileHTMLPreviewDocument.svgDocument(svgMarkup: markup, backdrop: bg)
                }.value
                guard !Task.isCancelled else { return }
                renderedHTML = html
            }
        }
    }
}

// MARK: - HTML Preview

private struct HTMLFilePreviewView: View {
    var filePath: String
    var relativePath: String
    var rawHTML: String
    var state: AppState?

    @State private var renderedHTML: String?
    @State private var webProxy = FilePreviewWebActionProxy()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.piAppearanceRevision) private var appearanceRevision

    private var resolvedPalette: ResolvedThemePalette {
        let _ = appearanceRevision
        let isDark = colorScheme == .dark
        return state?.preferences.resolvedTheme(isDark: isDark) ?? AppTheme.resolved(isDark: isDark)
    }

    private var renderKey: String {
        "\(rawHTML.utf8.count)::\(rawHTML.hashValue)::\(resolvedPalette.signature)"
    }

    var body: some View {
        if rawHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            EmptyStateView(
                systemImage: "file-01",
                title: "Empty file",
                message: "This file has no content."
            )
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    HugeIcon(name: "globe", size: 11)
                        .foregroundStyle(.secondary)
                    Text("Static HTML preview · Scripts disabled")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if state != nil {
                        DiffCircularIconButton(
                            iconName: "edit-02",
                            iconSize: 11,
                            diameter: 22,
                            help: "Annotate File…"
                        ) {
                            webProxy.onAnnotate?()
                        }

                        Menu {
                            Button("Send Preview to Sidecar") {
                                webProxy.onSendSnapshot?(.sidecar)
                            }
                            Button("Send Preview to Main") {
                                webProxy.onSendSnapshot?(.main)
                            }
                        } label: {
                            HugeIcon(name: "image-01", size: 11.5)
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 22)
                                .contentShape(Circle())
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Send Preview to Chat")
                    }
                    Button("Open in External Editor") {
                        WorkspaceLauncher.open(filePath)
                    }
                    .buttonStyle(.borderless)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(AppTheme.accent)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(AppTheme.elevated)

                Rectangle()
                    .fill(AppTheme.cardStroke)
                    .frame(height: 1)

                if let renderedHTML {
                    SandboxedStaticWebView(
                        filePath: filePath,
                        relativePath: relativePath,
                        rawSourceText: rawHTML,
                        fallbackKindLabel: "HTML",
                        html: renderedHTML,
                        state: state,
                        supportsRenderedSnapshot: true,
                        actionProxy: webProxy
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(AppTheme.background)
            .task(id: renderKey) {
                let raw = rawHTML
                let palette = resolvedPalette
                let html = await Task.detached(priority: .userInitiated) {
                    FileHTMLPreviewDocument.staticHTMLDocument(rawHTML: raw, palette: palette)
                }.value
                guard !Task.isCancelled else { return }
                renderedHTML = html
            }
        }
    }
}

// MARK: - Sandboxed Script-Free WKWebView

private struct SandboxedStaticWebView: NSViewRepresentable {
    var filePath: String
    var relativePath: String
    var rawSourceText: String
    var fallbackKindLabel: String
    var html: String
    var state: AppState?
    var supportsRenderedSnapshot: Bool = true
    var actionProxy: FilePreviewWebActionProxy? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> PreviewAnnotatableWKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        // Keep webpage/content JavaScript strictly disabled; our selection observer
        // runs only in an isolated `WKContentWorld` unreachable from untrusted markup.
        config.defaultWebpagePreferences.allowsContentJavaScript = false

        let coordinator = context.coordinator
        config.userContentController.addUserScript(FilePreviewWebSelectionBridge.makeObserverUserScript())
        config.userContentController.add(
            WeakPreviewScriptHandler { [weak coordinator] message in
                coordinator?.annotationController.handleSelectionMessage(message.body)
            },
            contentWorld: FilePreviewWebSelectionBridge.isolatedWorld,
            name: FilePreviewWebSelectionBridge.handlerName
        )

        let webView = PreviewAnnotatableWKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = coordinator
        webView.supportsRenderedSnapshot = supportsRenderedSnapshot
        webView.setValue(false, forKey: "drawsBackground")

        bindAnnotationAndProxy(webView: webView, coordinator: coordinator)
        coordinator.load(html: html, into: webView)
        return webView
    }

    func updateNSView(_ nsView: PreviewAnnotatableWKWebView, context: Context) {
        nsView.supportsRenderedSnapshot = supportsRenderedSnapshot
        bindAnnotationAndProxy(webView: nsView, coordinator: context.coordinator)
        context.coordinator.load(html: html, into: nsView)
    }

    static func dismantleNSView(_ nsView: PreviewAnnotatableWKWebView, coordinator: Coordinator) {
        coordinator.annotationController.detach()
        nsView.configuration.userContentController.removeScriptMessageHandler(
            forName: FilePreviewWebSelectionBridge.handlerName,
            contentWorld: FilePreviewWebSelectionBridge.isolatedWorld
        )
        nsView.configuration.userContentController.removeAllUserScripts()
        nsView.stopLoading()
        nsView.navigationDelegate = nil
        nsView.loadHTMLString("", baseURL: nil)
    }

    private func bindAnnotationAndProxy(webView: PreviewAnnotatableWKWebView, coordinator: Coordinator) {
        coordinator.annotationController.attach(
            webView: webView,
            state: state,
            filePath: filePath,
            relativePath: relativePath,
            rawSourceText: rawSourceText,
            fallbackKindLabel: fallbackKindLabel
        )
        actionProxy?.onAnnotate = { [weak coordinator] in
            coordinator?.annotationController.triggerAnnotateFromToolbar()
        }
        actionProxy?.onSendSnapshot = { [weak coordinator] target in
            coordinator?.annotationController.triggerSnapshot(to: target)
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let annotationController = FilePreviewWebAnnotationController()
        private var lastLoadedHTML: String?

        func load(html: String, into webView: WKWebView) {
            guard lastLoadedHTML != html else { return }
            lastLoadedHTML = html
            annotationController.clearSelection()
            webView.loadHTMLString(html, baseURL: nil)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            preferences: WKWebpagePreferences,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
        ) {
            preferences.allowsContentJavaScript = false
            if navigationAction.navigationType == .other {
                let scheme = navigationAction.request.url?.scheme?.lowercased()
                if scheme == nil || scheme == "about" || scheme == "data" {
                    decisionHandler(.allow, preferences)
                    return
                }
                decisionHandler(.cancel, preferences)
                return
            }

            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel, preferences)
        }
    }
}

// MARK: - JSON / JSONL Tree Preview

private struct JSONTreePreviewView: View {
    var relativePath: String
    var text: String
    var isJSONLines: Bool
    var state: AppState?
    var isCompact: Bool
    var onSwitchToRaw: () -> Void

    @State private var parsedRoot: FileJSONNode?
    @State private var cachedAllContainerIDs: Set<String> = []
    @State private var totalNodeCount = 0
    @State private var wasTruncated = false
    @State private var parseError: String?
    @State private var isParsing = true
    @State private var expandedIDs: Set<String> = []
    @State private var searchQuery = ""
    @State private var cachedVisibleRows: [FileJSONFlatRow] = []
    @State private var filterTask: Task<Void, Never>?

    private var parseTaskKey: String {
        "\(isJSONLines)::\(text.hashValue)::\(text.utf8.count)"
    }

    private var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func scheduleRowsRebuild(immediate: Bool) {
        filterTask?.cancel()
        guard let root = parsedRoot else {
            cachedVisibleRows = []
            return
        }
        let query = trimmedQuery
        let expanded = expandedIDs
        if query.isEmpty {
            // Unfiltered flatten is fast and needs instant expand/collapse responsiveness.
            cachedVisibleRows = FileJSONParser.flatten(root: root, expandedIDs: expanded, forceExpandAll: false)
            return
        }
        filterTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
            }
            let rows = await Task.detached(priority: .userInitiated) { () -> [FileJSONFlatRow] in
                guard let filtered = FileJSONParser.filter(root, query: query) else { return [] }
                return FileJSONParser.flatten(root: filtered, expandedIDs: expanded, forceExpandAll: true)
            }.value
            guard !Task.isCancelled, trimmedQuery == query else { return }
            cachedVisibleRows = rows
        }
    }

    var body: some View {
        Group {
            if isParsing {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.background)
            } else if let parseError {
                VStack(spacing: 12) {
                    EmptyStateView(
                        systemImage: "alert-01",
                        title: "Invalid JSON",
                        verbatimMessage: parseError
                    )
                    Button("View Raw", action: onSwitchToRaw)
                        .buttonStyle(.settingsPill)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.background)
            } else if let parsedRoot {
                VStack(spacing: 0) {
                    toolbar(root: parsedRoot)

                    Rectangle()
                        .fill(AppTheme.cardStroke)
                        .frame(height: 1)

                    if wasTruncated {
                        previewNoticeStrip(
                            icon: "alert-01",
                            message: "Large preview truncated",
                            actionTitle: "View Raw",
                            action: onSwitchToRaw
                        )
                        Rectangle()
                            .fill(AppTheme.cardStroke)
                            .frame(height: 1)
                    }

                    let rows = cachedVisibleRows
                    if rows.isEmpty {
                        EmptyStateView(
                            systemImage: "search-01",
                            title: "No matching items",
                            message: "Try a different key or value filter."
                        )
                    } else {
                        let treeScroll = ScrollView([.vertical, .horizontal]) {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(rows) { row in
                                    JSONFlatRowView(
                                        row: row,
                                        canAnnotate: state != nil,
                                        onToggle: { toggleExpand(row.node.id) },
                                        onAnnotate: { annotateNode(row.node) },
                                        onAskSidecar: { routeNode(row.node, to: .sidecar) },
                                        onQuoteInMain: { routeNode(row.node, to: .main) }
                                    )
                                }
                            }
                            .padding(.vertical, 6)
                            .frame(minWidth: 260, alignment: .leading)
                        }
                        .background(AppTheme.background)

                        if let state {
                            let rawText = text
                            treeScroll.annotationSurface(
                                .file(filePath: relativePath),
                                in: state.annotationSurfaces,
                                origin: .inspectorTab,
                                lineResolver: { selected in
                                    FilePreviewSourceLocator.locateLineRange(for: selected, in: rawText)
                                }
                            )
                        } else {
                            treeScroll
                        }
                    }
                }
            }
        }
        .task(id: parseTaskKey) {
            isParsing = true
            let source = text
            let jsonl = isJSONLines
            let result = await Task.detached(priority: .userInitiated) {
                () -> Result<(root: FileJSONNode, totalNodes: Int, truncated: Bool, allContainers: Set<String>, defaultExpanded: Set<String>), FileJSONParseError> in
                switch FileJSONParser.parse(source, isJSONLines: jsonl) {
                case .success(let payload):
                    let allContainers = FileJSONParser.allContainerIDs(in: payload.root)
                    let defaultExpanded = FileJSONParser.defaultExpandedIDs(for: payload.root, maxDepth: 1)
                    return .success((payload.root, payload.totalNodes, payload.truncated, allContainers, defaultExpanded))
                case .failure(let error):
                    return .failure(error)
                }
            }.value
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let payload):
                parsedRoot = payload.root
                cachedAllContainerIDs = payload.allContainers
                totalNodeCount = payload.totalNodes
                wasTruncated = payload.truncated
                parseError = nil
                expandedIDs = payload.defaultExpanded
                scheduleRowsRebuild(immediate: true)
            case .failure(let error):
                parsedRoot = nil
                cachedAllContainerIDs = []
                cachedVisibleRows = []
                totalNodeCount = 0
                wasTruncated = false
                parseError = error.message
            }
            isParsing = false
        }
        .onChange(of: searchQuery) { _, _ in
            scheduleRowsRebuild(immediate: false)
        }
        .onChange(of: expandedIDs) { _, _ in
            scheduleRowsRebuild(immediate: true)
        }
    }

    private func makeSnapshot(for node: FileJSONNode) -> TextSelectionSnapshot {
        TextSelectionSnapshot(
            source: .file(
                filePath: relativePath,
                startLine: node.sourceStartLine,
                endLine: node.sourceEndLine
            ),
            selectedText: node.annotationSnippetText,
            screenRect: .zero,
            windowNumber: NSApp.keyWindow?.windowNumber ?? 0,
            origin: .inspectorTab
        )
    }

    private func annotateNode(_ node: FileJSONNode) {
        state?.presentQuickAnnotation(for: makeSnapshot(for: node))
    }

    private func routeNode(_ node: FileJSONNode, to target: AnnotationRouteTarget) {
        guard let state else { return }
        let snapshot = makeSnapshot(for: node)
        Task { await state.sendSelection(snapshot, note: nil, to: target) }
    }

    private func toolbar(root: FileJSONNode) -> some View {
        HStack(spacing: 6) {
            compactFilterField(placeholder: "Filter keys or values", text: $searchQuery)

            Text(verbatim: rootSummary(root))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .fixedSize()

            if trimmedQuery.isEmpty {
                let allIDs = cachedAllContainerIDs
                if !allIDs.isEmpty {
                    let allExpanded = allIDs.isSubset(of: expandedIDs)
                    DiffCircularIconButton(
                        iconName: allExpanded ? "shrink" : "arrow-down-01",
                        iconSize: 11,
                        diameter: 22,
                        help: allExpanded ? "Collapse All" : "Expand All"
                    ) {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            if allExpanded {
                                expandedIDs = [root.id]
                            } else {
                                expandedIDs = allIDs
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, isCompact ? 10 : 12)
        .padding(.vertical, 6)
        .background(AppTheme.elevated)
    }

    private func rootSummary(_ root: FileJSONNode) -> String {
        switch root.value {
        case .object(let children):
            return "{\(children.count)}"
        case .array(let children):
            return "[\(children.count)]"
        default:
            return isJSONLines ? "JSONL" : "JSON"
        }
    }

    private func toggleExpand(_ id: String) {
        if expandedIDs.contains(id) {
            expandedIDs.remove(id)
        } else {
            expandedIDs.insert(id)
        }
    }
}

private struct JSONFlatRowView: View {
    var row: FileJSONFlatRow
    var canAnnotate: Bool
    var onToggle: () -> Void
    var onAnnotate: () -> Void
    var onAskSidecar: () -> Void
    var onQuoteInMain: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if row.node.isContainer {
                Button(action: onToggle) {
                    HugeIcon(name: row.isExpanded ? "arrow-down-01" : "arrow-right-01", size: 10)
                        .foregroundStyle(.tertiary)
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Color.clear
                    .frame(width: 14, height: 14)
            }

            if let key = row.node.key {
                Text(verbatim: "\"\(key)\"")
                    .foregroundStyle(Color.primary)
                Text(verbatim: ":")
                    .foregroundStyle(.tertiary)
            } else if let idx = row.node.index {
                Text(verbatim: "[\(idx)]")
                    .foregroundStyle(.tertiary)
            }

            valueView(row.node.value)

            Spacer(minLength: 8)

            if canAnnotate {
                DiffCircularIconButton(
                    iconName: "edit-02",
                    iconSize: 10,
                    diameter: 18,
                    help: "Annotate Node…",
                    action: onAnnotate
                )
                .opacity(isHovered ? 0.9 : 0)
                .allowsHitTesting(isHovered)
            }
        }
        .font(Typography.codeBlockCompact)
        .padding(.leading, 8 + CGFloat(row.depth) * 14)
        .padding(.trailing, 10)
        .padding(.vertical, 2.5)
        .background(isHovered ? AppTheme.sidebarRowHighlight.opacity(0.6) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            if row.node.isContainer {
                onToggle()
            }
        }
        .onHover { isHovered = $0 }
        .contextMenu {
            if canAnnotate {
                Button("Annotate Node…", action: onAnnotate)
                Button("Ask Sidecar", action: onAskSidecar)
                Button("Quote in Main Chat", action: onQuoteInMain)
                Divider()
            }
            Button("Copy Value") {
                copyToPasteboard(row.node.copyableValueText)
            }
            Button("Copy Path") {
                copyToPasteboard(row.node.id)
            }
        }
    }

    @ViewBuilder
    private func valueView(_ value: FileJSONNode.Value) -> some View {
        switch value {
        case .object(let children):
            Text(verbatim: row.isExpanded ? "{" : (children.isEmpty ? "{}" : "{ \(children.count) }"))
                .foregroundStyle(.secondary)
        case .array(let children):
            Text(verbatim: row.isExpanded ? "[" : (children.isEmpty ? "[]" : "[ \(children.count) ]"))
                .foregroundStyle(.secondary)
        case .string(let s):
            Text(verbatim: "\"\(s)\"")
                .foregroundStyle(Color(nsColor: .systemGreen))
                .textSelection(.enabled)
        case .number(let num):
            Text(verbatim: num)
                .foregroundStyle(Color(nsColor: .systemOrange))
                .textSelection(.enabled)
        case .bool(let flag):
            Text(verbatim: flag ? "true" : "false")
                .foregroundStyle(Color(nsColor: .systemPurple))
                .textSelection(.enabled)
        case .null:
            Text(verbatim: "null")
                .foregroundStyle(.tertiary)
                .italic()
                .textSelection(.enabled)
        }
    }

    private func copyToPasteboard(_ value: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
    }
}

// MARK: - CSV / TSV Table Preview

private struct CSVTablePreviewView: View {
    var relativePath: String
    var text: String
    var delimiter: Character
    var state: AppState?
    var isCompact: Bool
    var onSwitchToRaw: () -> Void

    fileprivate struct IndexedCSVRow: Identifiable, Sendable {
        var id: Int { index }
        let index: Int
        let cells: [String]
    }

    @State private var table: FileCSVTable?
    @State private var columnWidths: [CGFloat] = []
    @State private var isParsing = true
    @State private var searchQuery = ""
    @State private var cachedFilteredRows: [IndexedCSVRow] = []
    @State private var filterTask: Task<Void, Never>?

    private var parseTaskKey: String {
        "\(delimiter)::\(text.hashValue)::\(text.utf8.count)"
    }

    private var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func scheduleCSVFilter(immediate: Bool) {
        filterTask?.cancel()
        guard let currentTable = table else {
            cachedFilteredRows = []
            return
        }
        let needle = trimmedQuery
        let rows = currentTable.rows
        if needle.isEmpty {
            cachedFilteredRows = rows.enumerated().map { IndexedCSVRow(index: $0.offset + 1, cells: $0.element) }
            return
        }
        filterTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
            }
            let filtered = await Task.detached(priority: .userInitiated) { () -> [IndexedCSVRow] in
                var matched: [IndexedCSVRow] = []
                for (offset, cells) in rows.enumerated() {
                    if Task.isCancelled { return [] }
                    if cells.contains(where: { $0.lowercased().contains(needle) }) {
                        matched.append(IndexedCSVRow(index: offset + 1, cells: cells))
                    }
                }
                return matched
            }.value
            guard !Task.isCancelled, trimmedQuery == needle else { return }
            cachedFilteredRows = filtered
        }
    }

    var body: some View {
        Group {
            if isParsing {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.background)
            } else if let table, !table.isEmpty {
                VStack(spacing: 0) {
                    toolbar(table: table)

                    Rectangle()
                        .fill(AppTheme.cardStroke)
                        .frame(height: 1)

                    if table.isTruncated {
                        previewNoticeStrip(
                            icon: "alert-01",
                            message: "Large preview truncated",
                            actionTitle: "View Raw",
                            action: onSwitchToRaw
                        )
                        Rectangle()
                            .fill(AppTheme.cardStroke)
                            .frame(height: 1)
                    }

                    let rows = cachedFilteredRows
                    if rows.isEmpty && !trimmedQuery.isEmpty {
                        EmptyStateView(
                            systemImage: "search-01",
                            title: "No matching items",
                            message: "Try a different filter."
                        )
                    } else {
                        let tableScroll = ScrollView([.vertical, .horizontal]) {
                            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                                Section {
                                    ForEach(rows, id: \.index) { row in
                                        CSVTableRowView(
                                            row: row,
                                            table: table,
                                            columnWidths: columnWidths,
                                            canAnnotate: state != nil,
                                            onAnnotateRow: { annotateRow(row, in: table) },
                                            onAnnotateCell: { col in annotateCell(row, col: col, in: table) },
                                            onAskSidecarRow: { routeRow(row, in: table, to: .sidecar) },
                                            onQuoteInMainRow: { routeRow(row, in: table, to: .main) },
                                            onAskSidecarCell: { col in routeCell(row, col: col, in: table, to: .sidecar) },
                                            onQuoteInMainCell: { col in routeCell(row, col: col, in: table, to: .main) }
                                        )
                                    }
                                } header: {
                                    HStack(spacing: 0) {
                                        Text(verbatim: "#")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                            .frame(width: 44, alignment: .trailing)
                                            .padding(.trailing, 8)
                                            .padding(.vertical, 6)

                                        ForEach(0..<table.columnCount, id: \.self) { col in
                                            Text(verbatim: table.headers[col])
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                                .truncationMode(.tail)
                                                .frame(width: widthForColumn(col), alignment: .leading)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 6)
                                        }
                                    }
                                    .background(AppTheme.elevated)
                                    .overlay(alignment: .bottom) {
                                        Rectangle()
                                            .fill(AppTheme.cardStroke)
                                            .frame(height: 1)
                                    }
                                }
                            }
                        }
                        .background(AppTheme.background)

                        if let state {
                            let rawText = text
                            tableScroll.annotationSurface(
                                .file(filePath: relativePath),
                                in: state.annotationSurfaces,
                                origin: .inspectorTab,
                                lineResolver: { selected in
                                    FilePreviewSourceLocator.locateLineRange(for: selected, in: rawText)
                                }
                            )
                        } else {
                            tableScroll
                        }
                    }
                }
            } else {
                EmptyStateView(
                    systemImage: "file-01",
                    title: "Empty file",
                    message: "This file has no content."
                )
            }
        }
        .task(id: parseTaskKey) {
            isParsing = true
            let source = text
            let sep = delimiter
            let result = await Task.detached(priority: .userInitiated) { () -> (FileCSVTable, [CGFloat]) in
                let parsed = FileCSVParser.parse(source, delimiter: sep)
                let widths = Self.computeColumnWidths(for: parsed)
                return (parsed, widths)
            }.value
            guard !Task.isCancelled else { return }
            table = result.0
            columnWidths = result.1
            scheduleCSVFilter(immediate: true)
            isParsing = false
        }
        .onChange(of: searchQuery) { _, _ in
            scheduleCSVFilter(immediate: false)
        }
    }

    private func rowSnapshot(_ row: IndexedCSVRow, in table: FileCSVTable) -> TextSelectionSnapshot {
        let range = table.lineRange(forDataRowIndex: row.index)
        let quote = Self.formatRowQuote(row: row, table: table)
        return TextSelectionSnapshot(
            source: .file(filePath: relativePath, startLine: range.lowerBound, endLine: range.upperBound),
            selectedText: quote,
            screenRect: .zero,
            windowNumber: NSApp.keyWindow?.windowNumber ?? 0,
            origin: .inspectorTab
        )
    }

    private func cellSnapshot(_ row: IndexedCSVRow, col: Int, in table: FileCSVTable) -> TextSelectionSnapshot {
        let range = table.lineRange(forDataRowIndex: row.index)
        let header = col < table.headers.count ? table.headers[col] : "Col \(col + 1)"
        let value = col < row.cells.count ? row.cells[col] : ""
        let quote = value.contains("\n")
            ? "Row \(row.index) · \(header):\n\(value)"
            : "Row \(row.index) · \(header): \(value)"
        return TextSelectionSnapshot(
            source: .file(filePath: relativePath, startLine: range.lowerBound, endLine: range.upperBound),
            selectedText: quote,
            screenRect: .zero,
            windowNumber: NSApp.keyWindow?.windowNumber ?? 0,
            origin: .inspectorTab
        )
    }

    private func annotateRow(_ row: IndexedCSVRow, in table: FileCSVTable) {
        state?.presentQuickAnnotation(for: rowSnapshot(row, in: table))
    }

    private func annotateCell(_ row: IndexedCSVRow, col: Int, in table: FileCSVTable) {
        state?.presentQuickAnnotation(for: cellSnapshot(row, col: col, in: table))
    }

    private func routeRow(_ row: IndexedCSVRow, in table: FileCSVTable, to target: AnnotationRouteTarget) {
        guard let state else { return }
        let snap = rowSnapshot(row, in: table)
        Task { await state.sendSelection(snap, note: nil, to: target) }
    }

    private func routeCell(_ row: IndexedCSVRow, col: Int, in table: FileCSVTable, to target: AnnotationRouteTarget) {
        guard let state else { return }
        let snap = cellSnapshot(row, col: col, in: table)
        Task { await state.sendSelection(snap, note: nil, to: target) }
    }

    static func formatRowQuote(row: IndexedCSVRow, table: FileCSVTable) -> String {
        var pairs: [String] = []
        pairs.reserveCapacity(table.columnCount)
        for col in 0..<table.columnCount {
            let header = table.headers[col]
            let value = col < row.cells.count ? row.cells[col] : ""
            pairs.append("\(header): \(value)")
        }
        return "Row \(row.index)\n" + pairs.joined(separator: "\n")
    }

    private func toolbar(table: FileCSVTable) -> some View {
        HStack(spacing: 6) {
            compactFilterField(placeholder: "Filter rows", text: $searchQuery)

            Text(verbatim: "\(table.totalRowCount) × \(table.columnCount)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, isCompact ? 10 : 12)
        .padding(.vertical, 6)
        .background(AppTheme.elevated)
    }

    private func widthForColumn(_ index: Int) -> CGFloat {
        index < columnWidths.count ? columnWidths[index] : 120
    }

    private nonisolated static func computeColumnWidths(for table: FileCSVTable) -> [CGFloat] {
        guard table.columnCount > 0 else { return [] }
        let sampleRows = table.rows.prefix(60)
        return (0..<table.columnCount).map { col in
            var maxChars = table.headers[col].count
            for row in sampleRows where col < row.count {
                maxChars = max(maxChars, min(row[col].count, 40))
            }
            let estimated = CGFloat(maxChars) * 7.6 + 24
            return min(max(estimated, 76), 240)
        }
    }
}

private struct CSVTableRowView: View {
    var row: CSVTablePreviewView.IndexedCSVRow
    var table: FileCSVTable
    var columnWidths: [CGFloat]
    var canAnnotate: Bool
    var onAnnotateRow: () -> Void
    var onAnnotateCell: (Int) -> Void
    var onAskSidecarRow: () -> Void
    var onQuoteInMainRow: () -> Void
    var onAskSidecarCell: (Int) -> Void
    var onQuoteInMainCell: (Int) -> Void

    @State private var isRowNumberHovered = false

    private func widthForColumn(_ index: Int) -> CGFloat {
        index < columnWidths.count ? columnWidths[index] : 120
    }

    private func copyToPasteboard(_ value: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                if canAnnotate {
                    onAnnotateRow()
                }
            } label: {
                Text(verbatim: "\(row.index)")
                    .font(.caption2.monospacedDigit().weight(isRowNumberHovered && canAnnotate ? .semibold : .regular))
                    .foregroundStyle(isRowNumberHovered && canAnnotate ? AppTheme.accent : Color.secondary.opacity(0.65))
                    .frame(width: 44, alignment: .trailing)
                    .padding(.trailing, 8)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isRowNumberHovered = hovering
            }
            .help(canAnnotate ? LocalizedStringKey("Annotate Row…") : "")

            ForEach(0..<table.columnCount, id: \.self) { col in
                let value = col < row.cells.count ? row.cells[col] : ""
                Text(verbatim: value)
                    .font(Typography.codeBlockCompact)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .textSelection(.enabled)
                    .frame(width: widthForColumn(col), alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .contextMenu {
                        if canAnnotate {
                            Button("Annotate Cell…") { onAnnotateCell(col) }
                            Button("Annotate Row…", action: onAnnotateRow)
                            Divider()
                            Button("Ask Sidecar") { onAskSidecarCell(col) }
                            Button("Quote in Main Chat") { onQuoteInMainCell(col) }
                            Divider()
                        }
                        Button("Copy Cell") { copyToPasteboard(value) }
                        Button("Copy Row") {
                            copyToPasteboard(row.cells.joined(separator: String(table.delimiter)))
                        }
                    }
            }
        }
        .background(row.index.isMultiple(of: 2) ? Color.primary.opacity(0.025) : Color.clear)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(AppTheme.cardStroke.opacity(0.45))
                .frame(height: 0.5)
        }
        .contextMenu {
            if canAnnotate {
                Button("Annotate Row…", action: onAnnotateRow)
                Button("Ask Sidecar", action: onAskSidecarRow)
                Button("Quote in Main Chat", action: onQuoteInMainRow)
                Divider()
            }
            Button("Copy Row") {
                copyToPasteboard(row.cells.joined(separator: String(table.delimiter)))
            }
        }
    }
}

// MARK: - Raster Image Preview (Shared by CodeEditorTabView & RepoReadOnlyFilePreviewPane)

struct RasterImageFilePreviewView: View {
    var filePath: String
    var relativePath: String? = nil
    var state: AppState? = nil
    var preloadedImage: NSImage? = nil
    var preloadedByteSize: Int? = nil
    var isCompact: Bool = false

    @State private var loadedImage: NSImage?
    @State private var loadedPixelSize: CGSize?
    @State private var loadedByteSize: Int = 0
    @State private var isLoading = false
    @State private var backdrop: FileVisualBackdrop = .checker

    private static let maxPreviewPixelDimension: CGFloat = 2_400

    private var activeImage: NSImage? {
        preloadedImage ?? loadedImage
    }

    private var activeByteSize: Int {
        preloadedByteSize ?? loadedByteSize
    }

    private var displayPixelSize: CGSize {
        if let loadedPixelSize { return loadedPixelSize }
        return activeImage?.size ?? .zero
    }

    private var resolvedRelativePath: String {
        if let relativePath, !relativePath.isEmpty { return relativePath }
        if let root = state?.activeController?.projectPath ?? state?.selectedProject?.path {
            return InspectorPathHelper.relativePath(of: filePath, from: root)
        }
        return (filePath as NSString).lastPathComponent
    }

    var body: some View {
        VStack(spacing: 0) {
            if let image = activeImage {
                let dims = displayPixelSize
                HStack(spacing: 6) {
                    Text(verbatim: "\(Int(dims.width))×\(Int(dims.height))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if activeByteSize > 0 {
                        Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(activeByteSize), countStyle: .file))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 0)
                    if state != nil {
                        DiffCircularIconButton(
                            iconName: "edit-02",
                            iconSize: 11,
                            diameter: 22,
                            help: "Annotate Image…"
                        ) {
                            annotateImage(dims: dims)
                        }

                        Menu {
                            Button("Send Image to Sidecar") {
                                sendImage(to: .sidecar)
                            }
                            Button("Send Image to Main") {
                                sendImage(to: .main)
                            }
                        } label: {
                            HugeIcon(name: "message-multiple-01", size: 11.5)
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 22)
                                .contentShape(Circle())
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Send Image to Chat")
                    }
                    VisualBackdropPicker(selection: $backdrop)
                }
                .padding(.horizontal, isCompact ? 10 : 12)
                .padding(.vertical, 5)
                .background(AppTheme.elevated)

                Rectangle()
                    .fill(AppTheme.cardStroke)
                    .frame(height: 1)

                ScrollView([.vertical, .horizontal]) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: isCompact ? 640 : 1200, maxHeight: isCompact ? 420 : 900)
                        .padding(isCompact ? 14 : 24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .background(backdropSurface)
                .contextMenu {
                    if state != nil {
                        Button("Annotate Image…") { annotateImage(dims: dims) }
                        Button("Send Image to Sidecar") { sendImage(to: .sidecar) }
                        Button("Send Image to Main") { sendImage(to: .main) }
                        Divider()
                    }
                    Button("Copy Relative Path") {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        pasteboard.setString(resolvedRelativePath, forType: .string)
                    }
                    Button("Reveal in Finder") {
                        WorkspaceLauncher.reveal(filePath)
                    }
                }
            } else if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.background)
            } else {
                EmptyStateView(
                    systemImage: "image-01",
                    title: "Cannot preview this file",
                    message: "The image file could not be decoded."
                )
            }
        }
        .task(id: filePath) {
            guard preloadedImage == nil else { return }
            isLoading = true
            let path = filePath
            let maxPx = Self.maxPreviewPixelDimension
            let result = await Task.detached(priority: .userInitiated) { () -> (cgImage: CGImage?, pixelSize: CGSize?, byteSize: Int) in
                let url = URL(fileURLWithPath: path)
                let attrs = try? FileManager.default.attributesOfItem(atPath: path)
                let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                    return (nil, nil, size)
                }
                let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                let pw = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
                let ph = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
                let originalSize = (pw > 0 && ph > 0) ? CGSize(width: pw, height: ph) : nil

                // Decode & downsample off `@MainActor` so multi-megapixel photos never
                // materialize a 100+ MB uncompressed bitmap or stall the main thread.
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPx,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true
                ]
                let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                    ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
                return (cgImage, originalSize, size)
            }.value
            guard !Task.isCancelled else { return }
            loadedByteSize = result.byteSize
            loadedPixelSize = result.pixelSize
            if let cgImage = result.cgImage {
                loadedImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            } else {
                loadedImage = NSImage(contentsOfFile: path)
            }
            isLoading = false
        }
    }

    private func annotateImage(dims: CGSize) {
        guard let state else { return }
        let sizeText = activeByteSize > 0
            ? ", \(ByteCountFormatter.string(fromByteCount: Int64(activeByteSize), countStyle: .file))"
            : ""
        let summary = "Image: \(resolvedRelativePath) (\(Int(dims.width))×\(Int(dims.height))\(sizeText))"
        let snapshot = TextSelectionSnapshot(
            source: .file(filePath: resolvedRelativePath, startLine: 1, endLine: 1),
            selectedText: summary,
            screenRect: .zero,
            windowNumber: NSApp.keyWindow?.windowNumber ?? 0,
            origin: .inspectorTab
        )
        state.presentQuickAnnotation(for: snapshot)
    }

    private func sendImage(to target: AnnotationRouteTarget) {
        guard let state else { return }
        let path = filePath
        let rel = resolvedRelativePath
        Task {
            await state.sendFileImage(filePath: path, relativePath: rel, to: target)
        }
    }

    @ViewBuilder
    private var backdropSurface: some View {
        switch backdrop {
        case .checker:
            CheckerboardBackground()
        case .light:
            Color.white
        case .dark:
            Color(red: 0.086, green: 0.094, blue: 0.114)
        }
    }
}

// MARK: - Shared UI Helpers

private struct VisualBackdropPicker: View {
    @Binding var selection: FileVisualBackdrop

    var body: some View {
        DiffSegmentedControl(
            selection: $selection,
            options: [
                DiffSegmentedOption(value: FileVisualBackdrop.checker, title: "Checker"),
                DiffSegmentedOption(value: FileVisualBackdrop.light, title: "Light"),
                DiffSegmentedOption(value: FileVisualBackdrop.dark, title: "Dark")
            ],
            expandsHorizontally: false,
            style: .embedded
        )
    }
}

private struct CheckerboardBackground: View {
    var body: some View {
        Canvas { context, size in
            let tile: CGFloat = 10
            let light = Color(white: 0.95)
            let dark = Color(white: 0.88)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(light))
            let cols = Int(ceil(size.width / tile))
            let rows = Int(ceil(size.height / tile))
            // Batch all dark squares into a single Path draw call instead of O(rows*cols) fill calls.
            var darkPath = Path()
            for row in 0..<rows {
                let y = CGFloat(row) * tile
                let startCol = row.isMultiple(of: 2) ? 0 : 1
                var col = startCol
                while col < cols {
                    darkPath.addRect(CGRect(x: CGFloat(col) * tile, y: y, width: tile, height: tile))
                    col += 2
                }
            }
            context.fill(darkPath, with: .color(dark))
        }
    }
}

private func compactFilterField(placeholder: LocalizedStringKey, text: Binding<String>) -> some View {
    HStack(spacing: 5) {
        HugeIcon(name: "search-01", size: 11)
            .foregroundStyle(.tertiary)
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.caption)
        if !text.wrappedValue.isEmpty {
            Button {
                text.wrappedValue = ""
            } label: {
                HugeIcon(name: "cancel-circle", size: 11)
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.borderless)
            .help("Clear filter")
        }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 3.5)
    .background(
        Capsule()
            .fill(Color.primary.opacity(0.055))
    )
    .overlay(
        Capsule()
            .stroke(AppTheme.cardStroke.opacity(0.45), lineWidth: 0.5)
    )
}

private func previewNoticeStrip(
    icon: String,
    message: LocalizedStringKey,
    actionTitle: LocalizedStringKey,
    action: @escaping () -> Void
) -> some View {
    HStack(spacing: 8) {
        HugeIcon(name: icon, size: 11)
            .foregroundStyle(.orange)
        Text(message)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        Spacer(minLength: 0)
        Button(actionTitle, action: action)
            .buttonStyle(.borderless)
            .font(.caption2.weight(.medium))
            .foregroundStyle(AppTheme.accent)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
    .background(AppTheme.elevated)
}
