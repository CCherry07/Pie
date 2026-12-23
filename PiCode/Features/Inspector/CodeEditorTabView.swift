//
//  CodeEditorTabView.swift
//  PiCode
//
//  Editable inspector code tab backed by `CodeEditSourceEditor` and
//  `SharedDocumentStore`. This is the only file in PiCode that imports
//  `CodeEditSourceEditor` and `CodeEditLanguages`.
//

import AppKit
import CodeEditLanguages
import CodeEditSourceEditor
import SwiftUI

struct CodeEditorTabView: View {
    var path: String
    var line: Int?
    var jumpToken: Int
    var controller: PiSessionController
    @Bindable var state: AppState
    @Binding var wrapsText: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    @State private var editorState = SourceEditorState()
    @State private var coordinator = CodeEditorCoordinator()
    @State private var openError: String?
    @State private var didJustSave = false
    @State private var saveFeedbackTask: Task<Void, Never>?
    @State private var reloadRetryCount = 0
    @State private var annotationProviderID = UUID()
    @State private var viewMode: FileViewMode = .preview
    @State private var cachedCanonicalPath: String?
    @State private var cachedMatchingDiffTarget: (path: String, source: DiffSource)?
    @State private var cachedDetectedLanguage: CodeLanguage = .default

    private var canonicalPath: String {
        cachedCanonicalPath ?? CanonicalPath.of(path)
    }

    private var renderKind: FileRenderKind? {
        FileRenderKind.detect(forPath: canonicalPath)
    }

    private var isRasterImage: Bool {
        FileClassification.isImage(path: canonicalPath)
    }

    private var diffLookupKey: String {
        "\(canonicalPath)::\(controller.projectPath)::\(controller.sessionChanges.count)::\(controller.git.changes.count)::\(controller.git.lastUpdated?.timeIntervalSinceReferenceDate ?? 0)"
    }

    private func recomputeMatchingDiffTarget() {
        let targetCanonical = canonicalPath
        let projectPath = controller.projectPath
        if let sessionChange = controller.sessionChanges.first(where: {
            CanonicalPath.of(InspectorPathHelper.absolutePath(for: $0.path, projectPath: projectPath)) == targetCanonical
        }) {
            cachedMatchingDiffTarget = (sessionChange.path, .sessionWrite)
            return
        }
        if let gitChange = controller.git.changes.first(where: {
            CanonicalPath.of(InspectorPathHelper.absolutePath(for: $0.path, projectPath: projectPath)) == targetCanonical
        }) {
            let source: DiffSource = (gitChange.hasStagedChanges && !gitChange.hasUnstagedChanges) ? .staged : .workingTree
            cachedMatchingDiffTarget = (gitChange.path, source)
            return
        }
        cachedMatchingDiffTarget = nil
    }

    private var activeBuffer: DocumentBuffer? {
        state.sharedDocuments.buffer(for: canonicalPath)
    }

    private var relativeDisplayPath: String {
        InspectorPathHelper.relativePath(of: canonicalPath, from: controller.projectPath)
    }

    private var detectedLanguage: CodeLanguage {
        cachedDetectedLanguage
    }

    private var loadKey: String {
        "\(canonicalPath)::\(state.activeInspectorWorkspaceKey ?? "active")::\(reloadRetryCount)"
    }

    var body: some View {
        let _ = locale
        let _ = state.preferences.appearanceRevision
        let buffer = activeBuffer

        VStack(spacing: 0) {
            headerRow(buffer: buffer)
            Rectangle()
                .fill(AppTheme.cardStroke)
                .frame(height: 1)

            if let buffer, Self.shouldShowExternalConflictBanner(for: buffer) {
                externalConflictBanner(buffer: buffer)
                Rectangle()
                    .fill(AppTheme.cardStroke)
                    .frame(height: 1)
            }

            if !isRasterImage, let buffer, buffer.isReadOnly, !Self.isDegradedPlaceholder(buffer) {
                readOnlyStrip(reason: buffer.readOnlyReason)
                Rectangle()
                    .fill(AppTheme.cardStroke)
                    .frame(height: 1)
            }

            contentArea(buffer: buffer)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(AppTheme.background)
        .task(id: loadKey) {
            cachedCanonicalPath = CanonicalPath.of(path)
            if !isRasterImage {
                loadDocument()
            }
            cachedDetectedLanguage = CodeEditorLanguageMapper.language(
                forPath: canonicalPath,
                content: activeBuffer?.text
            )
            recomputeMatchingDiffTarget()
        }
        .task(id: diffLookupKey) {
            recomputeMatchingDiffTarget()
        }
        .onChange(of: jumpToken) { _, _ in
            if let line {
                if renderKind != nil && viewMode != .raw {
                    viewMode = .raw
                }
                coordinator.requestJump(toLine: line)
            }
        }
        .onChange(of: viewMode) { _, newMode in
            coordinator.isSourceEditorActive = (renderKind == nil || newMode == .raw)
            if newMode == .raw, let text = activeBuffer?.text, text != coordinator.lastKnownEditorText {
                coordinator.applyExternalText(text)
            }
        }
        .onChange(of: activeBuffer?.text) { _, newText in
            guard let newText else { return }
            if newText != coordinator.lastKnownEditorText {
                coordinator.applyExternalText(newText)
            }
        }
        .onAppear {
            if renderKind != nil {
                viewMode = line != nil ? .raw : .preview
            }
            coordinator.isSourceEditorActive = (renderKind == nil || viewMode == .raw)
            registerAnnotationProvider()
        }
        .onDisappear {
            unregisterAnnotationProvider()
            saveFeedbackTask?.cancel()
            saveFeedbackTask = nil
        }
    }

    private func registerAnnotationProvider() {
        let providerID = annotationProviderID
        let relPath = relativeDisplayPath
        state.annotationSurfaces.registerStructuredProvider(
            AnnotationSurfaceRegistry.StructuredProvider(
                id: providerID,
                surfaceKind: "codeEditor",
                windowNumberProvider: { [weak coordinator] in
                    coordinator?.windowNumber
                },
                screenRectProvider: { [weak coordinator] in
                    coordinator?.screenRect ?? .zero
                },
                selectionProvider: { [weak coordinator] pointerScreenPoint in
                    coordinator?.captureSelection(
                        relativePath: relPath,
                        pointerScreenPoint: pointerScreenPoint
                    )
                }
            )
        )
    }

    private func unregisterAnnotationProvider() {
        state.annotationSurfaces.unregisterStructuredProvider(id: annotationProviderID)
    }

    // MARK: - Header

    private func headerRow(buffer: DocumentBuffer?) -> some View {
        let isReadOnly = buffer?.isReadOnly ?? true
        let isDirty = buffer?.isDirty ?? false
        let canInteractWithSave = !isRasterImage && buffer != nil && !isReadOnly
        let canTogglePreview = !isRasterImage && renderKind != nil && buffer != nil && !(buffer.map(Self.isDegradedPlaceholder) ?? false)

        return HStack(spacing: 8) {
            FileTypeIcon(path: canonicalPath, size: 14)
            Text(verbatim: relativeDisplayPath)
                .font(Typography.inspectorCode)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(canonicalPath.abbreviatingHomeDirectory)

            if !isRasterImage, let buffer, buffer.isReadOnly {
                Text("Read-only")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(AppTheme.sidebarRowHighlight, in: Capsule())
                    .fixedSize()
            }

            Spacer(minLength: 4)

            if canTogglePreview {
                FileViewModeControl(selection: $viewMode)
            } else if !isRasterImage && buffer != nil && !(buffer.map(Self.isDegradedPlaceholder) ?? false) {
                Text(verbatim: CodeEditorLanguageMapper.displayName(for: detectedLanguage))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize()
            }

            if let diffTarget = cachedMatchingDiffTarget {
                Button {
                    state.openInspectorTab(.diff(path: diffTarget.path, source: diffTarget.source), line: nil)
                } label: {
                    HugeIcon(name: "edit-02", size: 13)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("View Diff")
                .accessibilityLabel("View Diff")
            }

            Button {
                annotateCurrentFileOrSelection(buffer: buffer)
            } label: {
                HugeIcon(name: "message-add-01", size: 13)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Annotate selection or file")
            .accessibilityLabel("Annotate")

            Button {
                askSidecarAboutCurrentFileOrSelection(buffer: buffer)
            } label: {
                HugeIcon(name: "message-multiple-01", size: 13)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Ask Sidecar about selection or file")
            .accessibilityLabel("Ask Sidecar")

            if !isRasterImage {
                Button(action: saveDocument) {
                    Group {
                        if didJustSave {
                            HugeIcon(name: "checkmark-circle-01", size: 13)
                                .foregroundStyle(.green)
                        } else {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 12, weight: isDirty ? .semibold : .regular))
                                .foregroundStyle(isDirty ? AppTheme.accent : Color.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(!canInteractWithSave)
                .opacity(canInteractWithSave ? (isDirty || didJustSave ? 1 : 0.6) : 0.3)
                .keyboardShortcut("s", modifiers: .command)
                .help(didJustSave ? LocalizedStringKey("Saved") : LocalizedStringKey("Save (⌘S)"))
                .accessibilityLabel("Save")
            }

            Button {
                WorkspaceLauncher.open(canonicalPath)
            } label: {
                HugeIcon(name: "arrow-up-right-01", size: 13)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Open in External Editor")
            .accessibilityLabel("Open in External Editor")

            CopyButton(
                text: relativeDisplayPath,
                help: "Copy Relative Path"
            )

            Button {
                WorkspaceLauncher.reveal(canonicalPath)
            } label: {
                HugeIcon(name: "folder-02", size: 13)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Reveal in Finder")
            .accessibilityLabel("Reveal in Finder")

            if !isRasterImage && (!canTogglePreview || viewMode == .raw) {
                Menu {
                    Toggle(isOn: $wrapsText) {
                        Label("Text Wrap", huge: "text-align-left")
                    }
                } label: {
                    HugeIcon(name: "settings-02", size: 13)
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Viewer settings")
                .accessibilityLabel("Viewer settings")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: canTogglePreview ? 34 : 28)
        .background(AppTheme.background)
    }

    // MARK: - Banners

    private func externalConflictBanner(buffer: DocumentBuffer) -> some View {
        let isRemoved = buffer.isDirty && buffer.readOnlyReason == Self.removedReadOnlyReason
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                conflictLabel(isRemoved: isRemoved)
                Spacer(minLength: 4)
                conflictActions(buffer: buffer, isRemoved: isRemoved)
            }

            VStack(alignment: .leading, spacing: 6) {
                conflictLabel(isRemoved: isRemoved)
                HStack(spacing: 8) {
                    conflictActions(buffer: buffer, isRemoved: isRemoved)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.10))
    }

    private func conflictLabel(isRemoved: Bool) -> some View {
        HStack(spacing: 6) {
            HugeIcon(name: "alert-01", size: 12)
                .foregroundStyle(.orange)
            Text(isRemoved ? LocalizedStringKey("This file was removed on disk") : LocalizedStringKey("This file changed on disk"))
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }

    private func conflictActions(buffer: DocumentBuffer, isRemoved: Bool) -> some View {
        HStack(spacing: 6) {
            if isRemoved {
                if !buffer.isReadOnly {
                    Button("Save") {
                        saveDocument()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button("Keep my edits") {
                        state.sharedDocuments.keepLocalEdits(path: canonicalPath)
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.mini)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                }
            } else {
                Button("Reload from disk") {
                    reloadFromDisk()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                if buffer.isDirty && !buffer.isReadOnly {
                    Button("Keep my edits") {
                        state.sharedDocuments.keepLocalEdits(path: canonicalPath)
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.mini)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func readOnlyStrip(reason: String?) -> some View {
        let isRemoved = reason == Self.removedReadOnlyReason
        return HStack(spacing: 8) {
            HugeIcon(name: "lock", size: 12)
                .foregroundStyle(.secondary)
            Text(verbatim: Self.localizedReadOnlyMessage(for: reason))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if isRemoved {
                Button("Reveal in Finder") {
                    WorkspaceLauncher.reveal(canonicalPath)
                }
                .buttonStyle(.borderless)
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.accent)
            } else {
                Button("Open in External Editor") {
                    WorkspaceLauncher.open(canonicalPath)
                }
                .buttonStyle(.borderless)
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.accent)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(AppTheme.elevated)
    }

    // MARK: - Main content

    @ViewBuilder
    private func contentArea(buffer: DocumentBuffer?) -> some View {
        if isRasterImage {
            RasterImageFilePreviewView(
                filePath: canonicalPath,
                relativePath: relativeDisplayPath,
                state: state
            )
        } else if let openError {
            let fileExists = FileManager.default.fileExists(atPath: canonicalPath)
            VStack(spacing: 12) {
                HugeIcon(name: "alert-01", size: 34)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                Text("Cannot open this file")
                    .font(.system(size: 16, weight: .regular))
                    .multilineTextAlignment(.center)
                Text(verbatim: openError)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(6)
                    .frame(maxWidth: 380)
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    if fileExists {
                        Button("Reveal in Finder") {
                            WorkspaceLauncher.reveal(canonicalPath)
                        }
                        .buttonStyle(.settingsPillProminent)
                    } else {
                        Button("Close Tab") {
                            state.closeInspectorTab(.file(path: canonicalPath))
                        }
                        .buttonStyle(.settingsPillProminent)
                    }
                    Button("Retry") {
                        reloadRetryCount += 1
                    }
                    .buttonStyle(.settingsPill)
                    if fileExists {
                        Button("Close Tab") {
                            state.closeInspectorTab(.file(path: canonicalPath))
                        }
                        .buttonStyle(.settingsPill)
                    }
                }
                .padding(.top, 4)
            }
            .padding(28)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        } else if let buffer {
            if Self.isDegradedPlaceholder(buffer) {
                degradedReadOnlyView(reason: buffer.readOnlyReason)
            } else if let renderKind, viewMode == .preview {
                FileRenderPreviewView(
                    filePath: canonicalPath,
                    relativePath: relativeDisplayPath,
                    kind: renderKind,
                    text: buffer.text,
                    state: state,
                    isCompact: false,
                    onSwitchToRaw: { viewMode = .raw }
                )
            } else {
                let resolvedPalette = state.preferences.resolvedTheme(isDark: colorScheme == .dark)
                let configKey = StandardAppearanceConfigKey(
                    canonicalPath: canonicalPath,
                    colorScheme: colorScheme,
                    themeSignature: resolvedPalette.signature,
                    fontSizeTenths: Int(Typography.baseSize * 10),
                    codeFontFamily: Typography.codeFontFamilyName ?? "",
                    wrapsText: wrapsText,
                    tabWidth: state.preferences.editorTabWidth,
                    isReadOnly: buffer.isReadOnly,
                    languageID: detectedLanguage.id.rawValue,
                    appearanceRevision: state.preferences.appearanceRevision
                )
                StandardAppearanceHost(colorScheme: colorScheme, configKey: configKey) {
                    SourceEditor(
                        textBinding(for: buffer),
                        language: detectedLanguage,
                        configuration: editorConfiguration(isEditable: !buffer.isReadOnly),
                        state: $editorState,
                        coordinators: [coordinator]
                    )
                }
            }
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func degradedReadOnlyView(reason: String?) -> some View {
        let isRemoved = reason == Self.removedReadOnlyReason
        return VStack(spacing: 0) {
            EmptyStateView(
                systemImage: isRemoved ? "alert-01" : "file-01",
                title: "Read-only file",
                verbatimMessage: Self.localizedReadOnlyMessage(for: reason),
                actionTitle: isRemoved ? "Reveal in Finder" : "Open in External Editor",
                action: {
                    if isRemoved {
                        WorkspaceLauncher.reveal(canonicalPath)
                    } else {
                        WorkspaceLauncher.open(canonicalPath)
                    }
                }
            )
            if !isRemoved {
                Button("Reveal in Finder") {
                    WorkspaceLauncher.reveal(canonicalPath)
                }
                .buttonStyle(.borderless)
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.bottom, 24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Editor configuration & bindings

    private func textBinding(for initialBuffer: DocumentBuffer) -> Binding<String> {
        Binding(
            get: {
                state.sharedDocuments.buffer(for: canonicalPath)?.text ?? initialBuffer.text
            },
            set: { newValue in
                guard !coordinator.isApplyingExternalText else { return }
                coordinator.lastKnownEditorText = newValue
                state.sharedDocuments.updateText(path: canonicalPath, text: newValue)
            }
        )
    }

    private func editorConfiguration(isEditable: Bool) -> SourceEditorConfiguration {
        let tabWidth = state.preferences.editorTabWidth
        let resolvedPalette = state.preferences.resolvedTheme(isDark: colorScheme == .dark)
        return SourceEditorConfiguration(
            appearance: .init(
                theme: .piCode(for: colorScheme, palette: resolvedPalette),
                useThemeBackground: true,
                font: Typography.monospacedNSFont(size: Typography.baseSize - 2, weight: .regular),
                lineHeightMultiple: 1.35,
                letterSpacing: 1.0,
                wrapLines: wrapsText,
                useSystemCursor: true,
                tabWidth: tabWidth,
                bracketPairEmphasis: .flash
            ),
            behavior: .init(
                isEditable: isEditable,
                isSelectable: true,
                indentOption: .spaces(count: tabWidth),
                reformatAtColumn: 100
            ),
            layout: .init(
                editorOverscroll: 0.15,
                contentInsets: nil,
                additionalTextInsets: NSEdgeInsets(top: 6, left: 0, bottom: 10, right: 0)
            ),
            peripherals: .init(
                showGutter: true,
                showMinimap: false,
                showReformattingGuide: false,
                showFoldingRibbon: false
            )
        )
    }

    // MARK: - Actions

    private func annotateCurrentFileOrSelection(buffer: DocumentBuffer?) {
        if let snap = resolveActiveSelectionSnapshot() {
            state.presentQuickAnnotation(for: snap)
            return
        }
        let fallbackText: String = isRasterImage
            ? "Image: \(relativeDisplayPath)"
            : (buffer?.text.prefix(1_200).description ?? relativeDisplayPath)
        let snap = TextSelectionSnapshot(
            source: .file(filePath: relativeDisplayPath, startLine: 1, endLine: 1),
            selectedText: fallbackText,
            screenRect: .zero,
            windowNumber: coordinator.windowNumber ?? NSApp.keyWindow?.windowNumber ?? 0,
            origin: .inspectorTab
        )
        state.presentQuickAnnotation(for: snap)
    }

    private func askSidecarAboutCurrentFileOrSelection(buffer: DocumentBuffer?) {
        if isRasterImage {
            let path = canonicalPath
            let rel = relativeDisplayPath
            Task { await state.sendFileImage(filePath: path, relativePath: rel, to: .sidecar) }
            return
        }
        if let snap = resolveActiveSelectionSnapshot() {
            Task { await state.sendSelection(snap, note: nil, to: .sidecar) }
            return
        }
        let snap = TextSelectionSnapshot(
            source: .file(filePath: relativeDisplayPath, startLine: 1, endLine: 1),
            selectedText: buffer?.text.prefix(1_200).description ?? relativeDisplayPath,
            screenRect: .zero,
            windowNumber: coordinator.windowNumber ?? NSApp.keyWindow?.windowNumber ?? 0,
            origin: .inspectorTab
        )
        Task { await state.sendSelection(snap, note: nil, to: .sidecar) }
    }

    private func resolveActiveSelectionSnapshot() -> TextSelectionSnapshot? {
        if let snap = coordinator.captureSelection(relativePath: relativeDisplayPath, pointerScreenPoint: nil) {
            return snap
        }
        if let snap = state.captureActiveSelection(),
           snap.source.filePath == relativeDisplayPath {
            return snap
        }
        return nil
    }

    private func loadDocument() {
        let targetPath = canonicalPath
        coordinator.onFetchLatestText = { [weak state] in
            state?.sharedDocuments.buffer(for: targetPath)?.text
        }
        coordinator.onLineJumpConsumed = { [weak state] in
            state?.clearPendingHighlightLine(for: targetPath)
        }

        do {
            let buffer = try state.openSharedDocument(path: targetPath)
            openError = nil
            if buffer.text != coordinator.lastKnownEditorText {
                coordinator.applyExternalText(buffer.text)
            }
            if let line {
                coordinator.requestJump(toLine: line)
            }
        } catch {
            openError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func saveDocument() {
        guard let buffer = activeBuffer, !buffer.isReadOnly else { return }
        if let liveText = coordinator.currentEditorText, liveText != buffer.text {
            coordinator.lastKnownEditorText = liveText
            state.sharedDocuments.updateText(path: canonicalPath, text: liveText)
        }
        guard let latest = activeBuffer, latest.isDirty || latest.hasExternalConflict else { return }

        do {
            try state.saveSharedDocument(path: canonicalPath)
            didJustSave = true
            saveFeedbackTask?.cancel()
            saveFeedbackTask = Task {
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                guard !Task.isCancelled else { return }
                didJustSave = false
            }
        } catch {
            state.present(error: error.localizedDescription)
        }
    }

    private func reloadFromDisk() {
        do {
            try state.sharedDocuments.reloadFromDisk(path: canonicalPath)
            if let updated = state.sharedDocuments.buffer(for: canonicalPath) {
                coordinator.applyExternalText(updated.text)
            }
        } catch {
            state.present(error: error.localizedDescription)
        }
    }

    // MARK: - Read-only classification

    private static let removedReadOnlyReason = SharedDocumentStore.removedReadOnlyReason

    private static func shouldShowExternalConflictBanner(for buffer: DocumentBuffer) -> Bool {
        guard buffer.hasExternalConflict else { return false }
        if !buffer.isDirty && buffer.readOnlyReason == removedReadOnlyReason {
            return false
        }
        return true
    }

    private static let degradedReadOnlyReasons: Set<String> = [
        "File is too large to edit in the inspector.",
        "Binary files cannot be edited.",
        "Non-UTF-8 files cannot be edited."
    ]

    private static func isDegradedPlaceholder(_ buffer: DocumentBuffer) -> Bool {
        guard buffer.isReadOnly else { return false }
        if let reason = buffer.readOnlyReason, degradedReadOnlyReasons.contains(reason) {
            return true
        }
        return buffer.text.isEmpty && buffer.readOnlyReason == removedReadOnlyReason
    }

    private static func localizedReadOnlyMessage(for reason: String?) -> String {
        switch reason {
        case "File is too large to edit in the inspector.":
            return L10n.string("Files larger than 2 MB are read-only in the inspector.")
        case "Binary files cannot be edited.":
            return L10n.string("Binary files cannot be edited.")
        case "Non-UTF-8 files cannot be edited.":
            return L10n.string("Non-UTF-8 files cannot be edited.")
        case "File is read-only on disk.":
            return L10n.string("File is read-only on disk.")
        case "File was removed or cannot be read from disk.":
            return L10n.string("File was removed or cannot be read from disk.")
        case let custom? where !custom.isEmpty:
            return custom
        default:
            return L10n.string("File is read-only on disk.")
        }
    }
}

// MARK: - Standard NSAppearance isolation for CodeEditSourceEditor

/// Isolates `CodeEditSourceEditor` from the native `.inspector`'s vibrant
/// (`NSAppearanceNameVibrantLight` / `NSAppearanceNameVibrantDark`) and
/// accessibility high-contrast appearances.
///
/// Upstream `CodeEditSourceEditor` 0.15.2's `NSColor(light:dark:)` helper
/// (used inside `LineFoldRibbonView.init`) only switches on `.aqua` and
/// `.darkAqua`, returning a bare abstract `NSColor()` for all other appearances
/// and throwing `NSInvalidArgumentException` when `.cgColor` is evaluated.
private struct StandardAppearanceConfigKey: Equatable {
    var canonicalPath: String
    var colorScheme: ColorScheme
    var themeSignature: String
    var fontSizeTenths: Int
    var codeFontFamily: String
    var wrapsText: Bool
    var tabWidth: Int
    var isReadOnly: Bool
    var languageID: String
    var appearanceRevision: Int
}

private struct StandardAppearanceHost<Content: View>: NSViewRepresentable {
    var colorScheme: ColorScheme
    var configKey: StandardAppearanceConfigKey
    @ViewBuilder var content: () -> Content

    final class Coordinator {
        var lastConfigKey: StandardAppearanceConfigKey?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    private var targetAppearance: NSAppearance? {
        NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
    }

    func makeNSView(context: Context) -> NSHostingView<Content> {
        let appearance = targetAppearance
        let root = content()
        var hosting: NSHostingView<Content>!
        if let appearance {
            appearance.performAsCurrentDrawingAppearance {
                hosting = NSHostingView(rootView: root)
                hosting.appearance = appearance
                hosting.sizingOptions = []
            }
        } else {
            hosting = NSHostingView(rootView: root)
            hosting.sizingOptions = []
        }
        context.coordinator.lastConfigKey = configKey
        return hosting
    }

    func updateNSView(_ nsView: NSHostingView<Content>, context: Context) {
        let appearance = targetAppearance
        if nsView.appearance?.name != appearance?.name {
            nsView.appearance = appearance
        }
        // Skip tearing down / rebuilding the inner `SourceEditor` hosting hierarchy
        // on pure text keystrokes — `CodeEditorCoordinator` already owns live text sync.
        guard context.coordinator.lastConfigKey != configKey else { return }
        context.coordinator.lastConfigKey = configKey
        let root = content()
        if let appearance {
            appearance.performAsCurrentDrawingAppearance {
                nsView.rootView = root
            }
        } else {
            nsView.rootView = root
        }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: NSHostingView<Content>,
        context: Context
    ) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

// MARK: - Coordinator (line jump & external text sync)

/// Bridges `TextViewController` for programmatic line jumps (working around
/// upstream `SourceEditor.swift:164` self-comparison) and external buffer reloads
/// (`SourceEditor` only propagates its `Binding<String>` one way from the view).
@MainActor
private final class CodeEditorCoordinator: TextViewCoordinator {
    private weak var controller: TextViewController?
    private var pendingLine: Int?
    private var hasAppeared = false

    private(set) var isApplyingExternalText = false
    var isSourceEditorActive = true
    var lastKnownEditorText = ""
    var onFetchLatestText: (() -> String?)?
    var onLineJumpConsumed: (() -> Void)?

    var currentEditorText: String? {
        guard let controller, controller.isViewLoaded else { return nil }
        return controller.text
    }

    var windowNumber: Int? {
        guard isSourceEditorActive else { return nil }
        return controller?.view.window?.windowNumber
    }

    var screenRect: CGRect {
        guard isSourceEditorActive, let view = controller?.view, let window = view.window else { return .zero }
        let rectInWindow = view.convert(view.bounds, to: nil)
        return window.convertToScreen(rectInWindow)
    }

    func captureSelection(
        relativePath: String,
        pointerScreenPoint: CGPoint?
    ) -> TextSelectionSnapshot? {
        guard isSourceEditorActive, let controller, controller.isViewLoaded, let window = controller.view.window else {
            return nil
        }
        let selections = controller.textView.selectionManager.textSelections
        guard let nonEmpty = selections.first(where: { $0.range.length > 0 }) else {
            return nil
        }
        let text = controller.text
        let nsText = text as NSString
        guard nonEmpty.range.location >= 0, NSMaxRange(nonEmpty.range) <= nsText.length else {
            return nil
        }
        let selected = nsText.substring(with: nonEmpty.range)
        guard !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let startLine = Self.lineNumber(atUTF16Offset: nonEmpty.range.location, in: nsText)
        let endOffset = max(nonEmpty.range.location, NSMaxRange(nonEmpty.range) - 1)
        let endLine = max(startLine, Self.lineNumber(atUTF16Offset: endOffset, in: nsText))

        let anchorPoint = pointerScreenPoint ?? {
            let rect = screenRect
            return CGPoint(x: rect.midX, y: rect.midY)
        }()
        let anchorRect = CGRect(
            x: anchorPoint.x - 16,
            y: anchorPoint.y - 10,
            width: 32,
            height: 20
        )

        return TextSelectionSnapshot(
            source: .file(filePath: relativePath, startLine: startLine, endLine: endLine),
            selectedText: selected,
            screenRect: anchorRect,
            windowNumber: window.windowNumber
        )
    }

    private static func lineNumber(atUTF16Offset offset: Int, in text: NSString) -> Int {
        let clamped = min(max(0, offset), text.length)
        var line = 1
        var idx = 0
        while idx < clamped {
            if text.character(at: idx) == 0x0A {
                line += 1
            }
            idx += 1
        }
        return line
    }

    nonisolated func prepareCoordinator(controller: TextViewController) {
        MainActor.assumeIsolated {
            self.controller = controller
        }
    }

    nonisolated func controllerDidAppear(controller: TextViewController) {
        MainActor.assumeIsolated {
            self.controller = controller
            self.hasAppeared = true
            if let latest = self.onFetchLatestText?(), controller.text != latest {
                self.applyExternalText(latest)
            } else {
                self.lastKnownEditorText = controller.text
            }
            if let line = self.pendingLine {
                self.pendingLine = nil
                self.scheduleJump(toLine: line, on: controller)
            }
        }
    }

    nonisolated func controllerDidDisappear(controller: TextViewController) {
        MainActor.assumeIsolated {
            self.hasAppeared = false
        }
    }

    nonisolated func textViewDidChangeText(controller: TextViewController) {
        MainActor.assumeIsolated {
            guard !self.isApplyingExternalText else { return }
            self.lastKnownEditorText = controller.text
        }
    }

    nonisolated func destroy() {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.controller = nil
                self.hasAppeared = false
                self.pendingLine = nil
            }
        } else {
            Task { @MainActor [weak self] in
                self?.controller = nil
                self?.hasAppeared = false
                self?.pendingLine = nil
            }
        }
    }

    func requestJump(toLine line: Int?) {
        guard let line, line > 0 else { return }
        if hasAppeared, let controller, controller.isViewLoaded {
            pendingLine = nil
            scheduleJump(toLine: line, on: controller)
        } else {
            pendingLine = line
        }
    }

    func applyExternalText(_ newText: String) {
        guard let controller, controller.isViewLoaded else {
            lastKnownEditorText = newText
            return
        }
        guard controller.text != newText else {
            lastKnownEditorText = newText
            return
        }

        let previousCursor = controller.cursorPositions.first
        let previousScrollOrigin = controller.scrollView?.contentView.bounds.origin

        isApplyingExternalText = true
        lastKnownEditorText = newText
        controller.setText(newText)
        isApplyingExternalText = false

        if let previousCursor, previousCursor.start.line > 0 {
            let lineCount = max(1, Self.lineCount(of: newText))
            let clampedLine = min(max(1, previousCursor.start.line), lineCount)
            controller.setCursorPositions(
                [CursorPosition(line: clampedLine, column: 1)],
                scrollToVisible: false
            )
        }

        if let previousScrollOrigin, let scrollView = controller.scrollView {
            let documentHeight = scrollView.documentView?.frame.height ?? 0
            let maxY = max(0, documentHeight - scrollView.contentView.bounds.height)
            let clampedOrigin = NSPoint(
                x: max(0, previousScrollOrigin.x),
                y: min(max(0, previousScrollOrigin.y), maxY)
            )
            scrollView.contentView.scroll(to: clampedOrigin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    private func scheduleJump(toLine line: Int, on controller: TextViewController) {
        let onConsumed = onLineJumpConsumed
        DispatchQueue.main.async { [weak controller] in
            guard let controller, controller.isViewLoaded else { return }
            let totalLines = max(1, Self.lineCount(of: controller.text))
            let targetLine = min(max(1, line), totalLines)
            controller.setCursorPositions(
                [CursorPosition(line: targetLine, column: 1)],
                scrollToVisible: true
            )
            onConsumed?()
        }
    }

    private static func lineCount(of text: String) -> Int {
        text.utf8.reduce(1) { $1 == UInt8(ascii: "\n") ? $0 + 1 : $0 }
    }
}

// MARK: - Language mapping

private enum CodeEditorLanguageMapper {
    static func language(forPath path: String, content: String?) -> CodeLanguage {
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.lowercased()
        let fileName = url.lastPathComponent.lowercased()

        if let explicit = explicitLanguage(extension: ext, fileName: fileName) {
            return explicit
        }

        let byURL = CodeLanguage.detectLanguageFrom(url: url)
        if byURL.id != .plainText {
            return byURL
        }

        guard let content, !content.isEmpty else {
            return .default
        }
        let prefix = String(content.prefix(512))
        let suffix = content.utf8.count > 512 ? String(content.suffix(512)) : nil
        return CodeLanguage.detectLanguageFrom(url: url, prefixBuffer: prefix, suffixBuffer: suffix)
    }

    private static func explicitLanguage(extension ext: String, fileName: String) -> CodeLanguage? {
        if fileName == "dockerfile" || fileName.hasPrefix("dockerfile.") {
            return .dockerfile
        }
        if fileName == "go.mod" {
            return .goMod
        }
        if ["gemfile", "podfile", "rakefile"].contains(fileName) {
            return .ruby
        }
        if [".zshrc", ".bashrc", ".bash_profile", ".zprofile", ".profile", ".zshenv"].contains(fileName) {
            return .bash
        }

        switch ext {
        case "swift":
            return .swift
        case "rs":
            return .rust
        case "ts", "cts", "mts":
            return .typescript
        case "tsx":
            return .tsx
        case "js", "cjs", "mjs":
            return .javascript
        case "jsx":
            return .jsx
        case "py", "pyi", "pyw":
            return .python
        case "go":
            return .go
        case "json", "jsonl", "jsonc", "json5", "xcstrings", "geojson":
            return .json
        case "yaml", "yml":
            return .yaml
        case "toml":
            return .toml
        case "md", "markdown", "mdx", "mkd":
            return .markdown
        case "sh", "bash", "zsh", "ksh", "command":
            return .bash
        case "cxx", "hh", "hxx":
            return .cpp
        case "mm":
            return .objc
        case "rake", "gemspec", "podspec":
            return .ruby
        default:
            return nil
        }
    }

    static func displayName(for language: CodeLanguage) -> String {
        switch language.id {
        case .swift: return "Swift"
        case .rust: return "Rust"
        case .typescript: return "TypeScript"
        case .tsx: return "TSX"
        case .javascript: return "JavaScript"
        case .jsx: return "JSX"
        case .python: return "Python"
        case .go: return "Go"
        case .goMod: return "Go Mod"
        case .json: return "JSON"
        case .yaml: return "YAML"
        case .toml: return "TOML"
        case .markdown, .markdownInline: return "Markdown"
        case .bash: return "Shell"
        case .c: return "C"
        case .cpp: return "C++"
        case .cSharp: return "C#"
        case .objc: return "Objective-C"
        case .html: return "HTML"
        case .css: return "CSS"
        case .sql: return "SQL"
        case .dockerfile: return "Dockerfile"
        case .plainText: return "Plain Text"
        default: return language.id.rawValue.capitalized
        }
    }
}

// MARK: - Adaptive EditorTheme

@MainActor
extension EditorTheme {
    static func piCode(
        for colorScheme: ColorScheme,
        palette: ResolvedThemePalette? = nil
    ) -> EditorTheme {
        let resolved = palette ?? AppTheme.resolved(for: colorScheme)
        return fromResolved(resolved)
    }

    static func piCode(
        for colorScheme: ColorScheme,
        preset: AppThemePreset
    ) -> EditorTheme {
        let resolved = ResolvedThemePalette.resolve(
            configuration: AppThemeConfiguration(preset: preset),
            isDark: colorScheme == .dark
        )
        return fromResolved(resolved)
    }

    private static func fromResolved(_ p: ResolvedThemePalette) -> EditorTheme {
        // Always materialize sRGB `NSColor`s (never grayscale `NSColor(white:alpha:)`):
        // CodeEditSourceEditor's `MinimapView.setTheme(_:)` reads `background.brightnessComponent`,
        // which throws on grayscale colorspaces.
        let sel = p.selectionRGBA
        return EditorTheme(
            text: .init(color: p.foreground.nsColor()),
            insertionPoint: p.foreground.nsColor(),
            invisibles: .init(color: p.invisibles.nsColor()),
            background: p.background.nsColor(),
            lineHighlight: p.lineHighlight.nsColor(),
            selection: NSColor(srgbRed: sel.r, green: sel.g, blue: sel.b, alpha: sel.a),
            keywords: .init(color: p.syntax.keyword.nsColor()),
            commands: .init(color: p.syntax.function.nsColor()),
            types: .init(color: p.syntax.type.nsColor()),
            attributes: .init(color: p.syntax.attribute.nsColor()),
            variables: .init(color: p.syntax.variable.nsColor()),
            values: .init(color: p.syntax.number.nsColor()),
            numbers: .init(color: p.syntax.number.nsColor()),
            strings: .init(color: p.syntax.string.nsColor()),
            characters: .init(color: p.syntax.inserted.nsColor()),
            comments: .init(color: p.syntax.comment.nsColor(), italic: true)
        )
    }
}
