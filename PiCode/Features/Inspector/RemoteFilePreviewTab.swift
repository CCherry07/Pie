//
//  RemoteFilePreviewTab.swift
//  PiCode
//
//  Read-only syntax-highlighted preview for files hosted on an external remote
//  `pi-daemon` workspace (`GET /v1/workspaces/:id/files/content`).
//  Never touches `SharedDocumentStore` or the local filesystem.
//

import AppKit
import PieCore
import SwiftUI

struct RemoteFilePreviewTab: View {
    let path: String
    let line: Int?
    let jumpToken: Int
    let controller: PiSessionController
    @Bindable var state: AppState
    @Binding var wrapsText: Bool

    @State private var response: RemoteFileContentResponse?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var copiedPath = false
    @State private var maxBytesLimit = 256 * 1024

    @Environment(\.locale) private var locale

    private var relativePath: String {
        let cwd = controller.projectPath
        let prefix = cwd.hasSuffix("/") ? cwd : cwd + "/"
        if path.hasPrefix(prefix) {
            return String(path.dropFirst(prefix.count))
        }
        return path
    }

    private var fileName: String {
        (relativePath as NSString).lastPathComponent
    }

    private var hostDisplayName: String {
        controller.remoteTarget?.hostDisplayName ?? L10n.string("Remote")
    }

    private var syntaxLanguage: SyntaxLanguage {
        SyntaxLanguage(path: relativePath)
    }

    var body: some View {
        let _ = locale
        VStack(spacing: 0) {
            headerBar
            Divider()
            if let response, response.truncated {
                truncationBanner(response: response)
                Divider()
            }
            contentView
        }
        .background(AppTheme.background)
        .task(id: "\(ObjectIdentifier(controller))::\(relativePath)::\(maxBytesLimit)") {
            await loadFile()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: fileName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)

                    HStack(spacing: 4) {
                        HugeIcon(name: "globe", size: 10)
                        Text(L10n.string("Read-only · \(hostDisplayName)"))
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(AppTheme.elevated, in: Capsule())
                    .overlay(Capsule().stroke(AppTheme.cardStroke, lineWidth: 0.75))
                }

                Text(verbatim: relativePath)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 6)

            Button {
                wrapsText.toggle()
            } label: {
                Image(systemName: wrapsText ? "text.word.spacing" : "arrow.right.to.line")
                    .font(.system(size: 11))
                    .foregroundStyle(wrapsText ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help(wrapsText ? L10n.string("Disable line wrap") : L10n.string("Enable line wrap"))

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(relativePath, forType: .string)
                copiedPath = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    copiedPath = false
                }
            } label: {
                Image(systemName: copiedPath ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11))
                    .foregroundStyle(copiedPath ? Color.green : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help(L10n.string("Copy Relative Path"))

            Button {
                Task { await loadFile() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .disabled(isLoading)
            .help(L10n.string("Refresh"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func truncationBanner(response: RemoteFileContentResponse) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
            Text(L10n.string("Showing lines \(response.startLine)–\(response.endLine) of \(response.totalLines) (truncated)."))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if maxBytesLimit < 2 * 1024 * 1024 {
                Button("Load More") {
                    maxBytesLimit = 2 * 1024 * 1024
                }
                .font(.caption.weight(.medium))
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.08))
    }

    @ViewBuilder
    private var contentView: some View {
        if !controller.canReadFiles {
            ContentUnavailableView {
                Label("File Preview Unavailable", systemImage: "lock.fill")
            } description: {
                Text("This device does not have permission to read files on the remote host.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isLoading && response == nil {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading remote file…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage, response == nil {
            ContentUnavailableView {
                Label("Could Not Open Remote File", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: errorMessage)
            } actions: {
                Button("Retry") {
                    Task { await loadFile() }
                }
                .buttonStyle(.settingsPill)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let response {
            CodeViewer(
                text: response.content,
                language: syntaxLanguage,
                highlightLine: line,
                wrapsText: wrapsText,
                annotationFilePath: relativePath,
                state: state
            )
            .id("\(relativePath)::\(jumpToken)")
        }
    }

    private func loadFile() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            response = try await controller.readFileContent(
                relativePath: relativePath,
                startLine: nil,
                endLine: nil,
                maxBytes: maxBytesLimit
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
