//
//  SettingsFilePreviewSheet.swift
//  PiCode
//
//  In-Settings read-only file preview sheet supporting rendered Markdown,
//  searchable JSON/JSONL trees, HTML/SVG/CSV, raster images, and syntax-
//  highlighted raw source — with one-click jump to Finder folder or Editor.
//

import AppKit
import SwiftUI

struct SettingsFilePreviewTarget: Identifiable, Equatable {
    var path: String
    var title: String? = nil
    var badge: String? = nil

    var id: String { path }

    var fileName: String {
        (path as NSString).lastPathComponent
    }
}

struct SettingsFilePreviewSheet: View {
    let target: SettingsFilePreviewTarget
    @Bindable var state: AppState

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    @State private var preview: FilePreview?
    @State private var isLoading = true
    @State private var loadsFullFile = false
    @State private var viewMode: FileViewMode = .preview
    @State private var wrapsText = true
    @State private var didCopyContent = false
    @State private var didCopyPath = false
    @State private var isHoveringPath = false

    private var canonicalPath: String {
        CanonicalPath.of(target.path)
    }

    private var isImageFile: Bool {
        FileClassification.isImage(path: canonicalPath)
    }

    private var renderKind: FileRenderKind? {
        FileRenderKind.detect(forPath: canonicalPath)
    }

    private var canTogglePreview: Bool {
        !isImageFile && renderKind != nil && preview?.error == nil && !(preview?.text.isEmpty ?? true)
    }

    private var loadKey: String {
        "\(canonicalPath)::\(loadsFullFile)"
    }

    var body: some View {
        let _ = locale
        let _ = state.preferences.appearanceRevision
        VStack(spacing: 0) {
            headerBar

            Rectangle()
                .fill(AppTheme.cardStroke.opacity(0.8))
                .frame(height: 1)

            previewBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(AppTheme.background)
        .frame(minWidth: 700, idealWidth: 820, minHeight: 520, idealHeight: 640)
        .task(id: loadKey) {
            await loadPreview()
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                FileTypeIcon(path: canonicalPath, size: 15)

                Text(verbatim: target.title ?? target.fileName)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)

                if let badge = target.badge, !badge.isEmpty {
                    Text(verbatim: badge)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }

                Spacer(minLength: 10)

                HStack(spacing: 4) {
                    if canTogglePreview {
                        FileViewModeControl(selection: $viewMode)
                            .fixedSize()

                        Rectangle()
                            .fill(AppTheme.cardStroke.opacity(0.8))
                            .frame(width: 1, height: 14)
                            .padding(.horizontal, 4)
                    }

                    if !isImageFile, let preview, preview.error == nil {
                        if !canTogglePreview || viewMode == .raw {
                            DiffCircularIconButton(
                                iconName: "text-align-left",
                                iconSize: 12,
                                diameter: 26,
                                isActive: wrapsText,
                                help: "Text Wrap"
                            ) {
                                wrapsText.toggle()
                            }
                        }

                        DiffCircularIconButton(
                            iconName: didCopyContent ? "checkmark-circle-01" : "copy-01",
                            iconSize: 12,
                            diameter: 26,
                            isActive: didCopyContent,
                            activeColor: .green,
                            help: "Copy contents"
                        ) {
                            WorkspaceLauncher.copyToPasteboard(preview.text)
                            didCopyContent = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                didCopyContent = false
                            }
                        }
                    }

                    DiffCircularIconButton(
                        iconName: "arrow-up-right-01",
                        iconSize: 12,
                        diameter: 26,
                        help: "Open in Editor"
                    ) {
                        openInEditor()
                    }

                    DiffCircularIconButton(
                        iconName: "folder-02",
                        iconSize: 12,
                        diameter: 26,
                        help: "Reveal in Finder"
                    ) {
                        WorkspaceLauncher.reveal(canonicalPath)
                    }

                    DiffCircularIconButton(
                        iconName: "cancel-circle",
                        iconSize: 12.5,
                        diameter: 26,
                        help: "Close preview"
                    ) {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }
                .fixedSize()
            }

            HStack(spacing: 8) {
                Button {
                    WorkspaceLauncher.reveal(canonicalPath)
                } label: {
                    HStack(spacing: 4) {
                        HugeIcon(name: "folder-02", size: 10.5)
                            .foregroundStyle(isHoveringPath ? AppTheme.accent : Color.secondary)
                        Text(verbatim: canonicalPath.abbreviatingHomeDirectory)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(isHoveringPath ? AppTheme.accent : Color.secondary)
                            .underline(isHoveringPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .buttonStyle(.plain)
                .help("Reveal in Finder")
                .onHover { isHoveringPath = $0 }

                Button {
                    WorkspaceLauncher.copyToPasteboard(canonicalPath)
                    didCopyPath = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        didCopyPath = false
                    }
                } label: {
                    HugeIcon(name: didCopyPath ? "checkmark-circle-01" : "copy-01", size: 11)
                        .foregroundStyle(didCopyPath ? Color.green : Color.secondary)
                }
                .buttonStyle(.plain)
                .help("Copy Path")

                Spacer(minLength: 8)

                if let preview, preview.error == nil {
                    if preview.byteSize > 0 {
                        Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(preview.byteSize), countStyle: .file))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    if !preview.text.isEmpty {
                        let lineCount = preview.text.utf8.reduce(1) { $0 + ($1 == 0x0A ? 1 : 0) }
                        Text(verbatim: "·")
                            .foregroundStyle(.tertiary)
                        Text(verbatim: "\(lineCount)L")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    if preview.truncated {
                        StatusPill(text: "preview truncated", tint: .orange)
                        Button("Show All") {
                            loadsFullFile = true
                        }
                        .buttonStyle(.borderless)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.accent)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(AppTheme.elevated)
    }

    // MARK: - Content

    @ViewBuilder
    private var previewBody: some View {
        if isLoading {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading file…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isImageFile {
            RasterImageFilePreviewView(
                filePath: canonicalPath,
                relativePath: target.fileName,
                state: state,
                isCompact: false
            )
        } else if let preview {
            if let error = preview.error {
                VStack(spacing: 12) {
                    EmptyStateView(
                        systemImage: "file-01",
                        title: "Cannot preview this file",
                        verbatimMessage: error
                    )
                    HStack(spacing: 8) {
                        Button("Reveal in Finder") {
                            WorkspaceLauncher.reveal(canonicalPath)
                        }
                        .buttonStyle(.settingsPill)
                        Button("Open Externally") {
                            WorkspaceLauncher.open(canonicalPath)
                        }
                        .buttonStyle(.settingsPill)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if preview.text.isEmpty {
                EmptyStateView(
                    systemImage: "file-01",
                    title: "Empty file",
                    message: "This file has no content."
                )
            } else if let renderKind, viewMode == .preview {
                FileRenderPreviewView(
                    filePath: canonicalPath,
                    relativePath: target.fileName,
                    kind: renderKind,
                    text: preview.text,
                    state: state,
                    isCompact: false,
                    onSwitchToRaw: { viewMode = .raw }
                )
            } else {
                CodeViewer(
                    text: preview.text,
                    language: preview.language,
                    highlightLine: nil,
                    wrapsText: wrapsText,
                    annotationFilePath: nil,
                    state: state
                )
            }
        }
    }

    // MARK: - Actions

    private func loadPreview() async {
        isLoading = true
        let path = canonicalPath
        let full = loadsFullFile
        if FileClassification.isImage(path: path) {
            preview = nil
            isLoading = false
            return
        }
        let loaded = await Task.detached(priority: .userInitiated) {
            full ? FilePreviewLoader.loadFully(path: path) : FilePreviewLoader.load(path: path)
        }.value
        guard !Task.isCancelled else { return }
        preview = loaded
        isLoading = false
    }

    private func openInEditor() {
        if state.activeController != nil {
            state.openInspectorTab(.file(path: canonicalPath), line: nil)
            state.isInspectorVisible = true
            state.sceneRouter.showMainWindow()
            dismiss()
        } else {
            WorkspaceLauncher.open(canonicalPath)
        }
    }
}
