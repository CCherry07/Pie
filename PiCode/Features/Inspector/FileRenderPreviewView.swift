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
    var kind: FileRenderKind
    var text: String
    var isCompact: Bool = false
    var onSwitchToRaw: () -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        switch kind {
        case .markdown:
            MarkdownDocumentPreviewView(
                filePath: filePath,
                text: text,
                isCompact: isCompact,
                onSwitchToRaw: onSwitchToRaw
            )
        case .svg:
            SVGFilePreviewView(
                svgMarkup: text,
                isCompact: isCompact
            )
        case .html:
            HTMLFilePreviewView(
                filePath: filePath,
                rawHTML: text
            )
        case .json, .jsonl:
            JSONTreePreviewView(
                text: text,
                isJSONLines: kind == .jsonl,
                isCompact: isCompact,
                onSwitchToRaw: onSwitchToRaw
            )
        case .csv, .tsv:
            CSVTablePreviewView(
                text: text,
                delimiter: kind.tableDelimiter,
                isCompact: isCompact,
                onSwitchToRaw: onSwitchToRaw
            )
        }
    }
}

// MARK: - Markdown Preview

private struct MarkdownDocumentPreviewView: View {
    private static let maxPreviewBytes = 400_000

    var filePath: String
    var text: String
    var isCompact: Bool
    var onSwitchToRaw: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppState.self) private var state: AppState?

    private var previewSlice: (content: String, truncated: Bool) {
        if text.utf8.count <= Self.maxPreviewBytes {
            return (text, false)
        }
        let endIdx = text.utf8.index(text.startIndex, offsetBy: Self.maxPreviewBytes, limitedBy: text.endIndex) ?? text.endIndex
        let safeIdx = String.Index(endIdx, within: text) ?? text.endIndex
        return (String(text[..<safeIdx]), true)
    }

    private var previewOptions: FileHTMLPreviewDocument.MarkdownPreviewOptions {
        FileHTMLPreviewDocument.MarkdownPreviewOptions(
            isDark: colorScheme == .dark,
            baseFontSize: Double(Typography.baseSize),
            codeFontFamily: Typography.codeFontFamilyName,
            syntaxPaletteID: state?.preferences.syntaxPalette.rawValue ?? SyntaxTheme.active.id,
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
                    markdown: slice.content,
                    options: previewOptions,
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
            if let root = state?.selectedProject?.path {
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
    var markdown: String
    var options: FileHTMLPreviewDocument.MarkdownPreviewOptions
    var onOpenFile: @MainActor (String, Int?) -> Void
    var onOpenWebURL: @MainActor (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onOpenFile: onOpenFile, onOpenWebURL: onOpenWebURL)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.userContentController.add(
            WeakBridgeHandler(coordinator: context.coordinator),
            name: Coordinator.bridgeName
        )

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.update(markdown: markdown, options: options, into: webView)
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.onOpenFile = onOpenFile
        context.coordinator.onOpenWebURL = onOpenWebURL
        context.coordinator.update(markdown: markdown, options: options, into: nsView)
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: Coordinator.bridgeName)
        nsView.navigationDelegate = nil
    }

    private final class WeakBridgeHandler: NSObject, WKScriptMessageHandler {
        weak var coordinator: Coordinator?

        init(coordinator: Coordinator) {
            self.coordinator = coordinator
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            MainActor.assumeIsolated {
                coordinator?.handleMessage(message.body)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        static let bridgeName = "pieMarkdownBridge"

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
            let html = FileHTMLPreviewDocument.markdownDocument(markdown: markdown, options: options)
            webView.loadHTMLString(html, baseURL: nil)
        }

        func handleMessage(_ body: Any) {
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
    var svgMarkup: String
    var isCompact: Bool

    @State private var backdrop: FileVisualBackdrop = .checker
    @State private var renderedHTML: String?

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
                HStack(spacing: 8) {
                    Text(verbatim: "SVG")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    VisualBackdropPicker(selection: $backdrop)
                }
                .padding(.horizontal, isCompact ? 10 : 12)
                .padding(.vertical, 5)
                .background(AppTheme.elevated)

                Rectangle()
                    .fill(AppTheme.cardStroke)
                    .frame(height: 1)

                if let renderedHTML {
                    SandboxedStaticWebView(html: renderedHTML)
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
    var rawHTML: String

    @State private var renderedHTML: String?

    private var renderKey: String {
        "\(rawHTML.utf8.count)::\(rawHTML.hashValue)"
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
                HStack(spacing: 8) {
                    HugeIcon(name: "globe", size: 11)
                        .foregroundStyle(.secondary)
                    Text("Static HTML preview · Scripts disabled")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button("Open in External Editor") {
                        WorkspaceLauncher.open(filePath)
                    }
                    .buttonStyle(.borderless)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(AppTheme.elevated)

                Rectangle()
                    .fill(AppTheme.cardStroke)
                    .frame(height: 1)

                if let renderedHTML {
                    SandboxedStaticWebView(html: renderedHTML)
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
                let html = await Task.detached(priority: .userInitiated) {
                    FileHTMLPreviewDocument.staticHTMLDocument(rawHTML: raw)
                }.value
                guard !Task.isCancelled else { return }
                renderedHTML = html
            }
        }
    }
}

// MARK: - Sandboxed Script-Free WKWebView

private struct SandboxedStaticWebView: NSViewRepresentable {
    var html: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.load(html: html, into: webView)
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.load(html: html, into: nsView)
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        nsView.stopLoading()
        nsView.navigationDelegate = nil
        nsView.loadHTMLString("", baseURL: nil)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private var lastLoadedHTML: String?

        func load(html: String, into webView: WKWebView) {
            guard lastLoadedHTML != html else { return }
            lastLoadedHTML = html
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
    var text: String
    var isJSONLines: Bool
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
                        ScrollView([.vertical, .horizontal]) {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(rows) { row in
                                    JSONFlatRowView(
                                        row: row,
                                        onToggle: { toggleExpand(row.node.id) }
                                    )
                                }
                            }
                            .padding(.vertical, 6)
                            .frame(minWidth: 260, alignment: .leading)
                        }
                        .background(AppTheme.background)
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
    var onToggle: () -> Void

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
        }
        .font(Typography.codeBlockCompact)
        .padding(.leading, 8 + CGFloat(row.depth) * 14)
        .padding(.trailing, 12)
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
    var text: String
    var delimiter: Character
    var isCompact: Bool
    var onSwitchToRaw: () -> Void

    private struct IndexedCSVRow: Identifiable, Sendable {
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
                        ScrollView([.vertical, .horizontal]) {
                            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                                Section {
                                    ForEach(rows, id: \.index) { row in
                                        HStack(spacing: 0) {
                                            Text(verbatim: "\(row.index)")
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.tertiary)
                                                .frame(width: 44, alignment: .trailing)
                                                .padding(.trailing, 8)
                                                .padding(.vertical, 5)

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
                                            }
                                        }
                                        .background(row.index.isMultiple(of: 2) ? Color.primary.opacity(0.025) : Color.clear)
                                        .overlay(alignment: .bottom) {
                                            Rectangle()
                                                .fill(AppTheme.cardStroke.opacity(0.45))
                                                .frame(height: 0.5)
                                        }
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

// MARK: - Raster Image Preview (Shared by CodeEditorTabView & RepoReadOnlyFilePreviewPane)

struct RasterImageFilePreviewView: View {
    var filePath: String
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

    var body: some View {
        VStack(spacing: 0) {
            if let image = activeImage {
                let dims = displayPixelSize
                HStack(spacing: 8) {
                    Text(verbatim: "\(Int(dims.width))×\(Int(dims.height))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if activeByteSize > 0 {
                        Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(activeByteSize), countStyle: .file))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 0)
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
            .foregroundStyle(Color.accentColor)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
    .background(AppTheme.elevated)
}
