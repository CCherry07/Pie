//
//  IOSConversationView.swift
//  PiCodeIOS
//
//  Live streaming conversation view for a remote `pi-daemon` session:
//  sticky connectivity pill, Markdown + collapsible thinking/tool-call cards,
//  inline permission & extension UI prompts, PhotosPicker blob attachments,
//  streaming-aware Send/Steer/Queue/Stop composer, and Workspace Inspector.
//

import PhotosUI
import PieCore
import SwiftUI
import UIKit

struct IOSConversationView: View {
    @Bindable var model: IOSAppModel
    @Bindable var sessionStore: RemoteSessionStore
    var dashboard: RemoteHostDashboardStore?

    @State private var draftText = ""
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var pendingAttachments: [PendingImageAttachment] = []
    @State private var isInspectorPresented = false
    @State private var isControlsSheetPresented = false
    @State private var extensionInputText = ""
    @State private var autoScrollPinned = true

    struct PendingImageAttachment: Identifiable {
        let id = UUID()
        let data: Data
        let mimeType: String
        let previewImage: UIImage?
    }

    var body: some View {
        VStack(spacing: 0) {
            statusHeaderBar

            if sessionStore.transcript.profile == .background {
                backgroundTakeoverBanner
            }

            transcriptScrollArea

            if let permission = sessionStore.transcript.pendingPermissions.first {
                Divider()
                inlinePermissionCard(permission)
            } else if let extUI = sessionStore.transcript.pendingExtensionUI.first {
                Divider()
                inlineExtensionUICard(extUI)
            }

            Divider()
            composerArea
        }
        .navigationTitle(sessionTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    isInspectorPresented = true
                } label: {
                    Image(systemName: "doc.text.magnifyingglass")
                }
                .accessibilityLabel("Inspect Git & Files")

                Button {
                    isControlsSheetPresented = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .accessibilityLabel("Session Controls")
            }
        }
        .sheet(isPresented: $isInspectorPresented) {
            IOSWorkspaceInspectorSheet(
                host: sessionStore.host,
                supervisor: sessionStore.supervisor,
                cwd: sessionStore.transcript.cwd,
                projects: dashboard?.projects ?? [],
                onSendReviewComment: { comment in
                    if draftText.isEmpty {
                        draftText = comment
                    } else {
                        draftText += "\n\n" + comment
                    }
                }
            )
        }
        .sheet(isPresented: $isControlsSheetPresented) {
            IOSSessionControlsSheet(
                sessionStore: sessionStore,
                models: dashboard?.models ?? []
            )
        }
        .onChange(of: selectedPhotoItems) { _, newItems in
            Task { await loadPickedPhotos(newItems) }
        }
        .task {
            await sessionStore.connect()
        }
    }

    private var sessionTitle: String {
        if let title = sessionStore.transcript.sessionTitle, !title.isEmpty {
            return title
        }
        let cwd = sessionStore.transcript.cwd
        if !cwd.isEmpty {
            return URL(fileURLWithPath: cwd).lastPathComponent
        }
        return "Remote Session"
    }

    // MARK: - Status Bar & Background Banner

    private var statusHeaderBar: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(connectionColor)
                .frame(width: 8, height: 8)
            Text(connectionLabel)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            if let modelLabel = sessionStore.transcript.modelLabel {
                Text(modelLabel.split(separator: "/").last.map(String.init) ?? modelLabel)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if case .reconnecting = sessionStore.connectionState {
                Button("Retry") {
                    Task { await sessionStore.retryConnection() }
                }
                .font(.caption2.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(.bar)
    }

    private var connectionColor: Color {
        switch sessionStore.connectionState {
        case .live: return .green
        case .connecting, .syncingSnapshot, .reconnecting: return .orange
        case .disconnected: return .red
        }
    }

    private var connectionLabel: String {
        switch sessionStore.connectionState {
        case .live(_, let seq):
            return "\(sessionStore.host.displayName) · Live (#\(seq))"
        case .connecting:
            return "Connecting to \(sessionStore.host.displayName)…"
        case .syncingSnapshot:
            return "Syncing transcript…"
        case .reconnecting(let attempt, _):
            return "Reconnecting (#\(attempt))…"
        case .disconnected:
            return "Disconnected"
        }
    }

    private var backgroundTakeoverBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                .foregroundStyle(.purple)
            VStack(alignment: .leading, spacing: 2) {
                Text("Background Daemon Session")
                    .font(.caption.weight(.semibold))
                Text("Take over to switch into full interactive RPC control.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Take Over") {
                Task { await sessionStore.takeoverBackgroundSession() }
            }
            .buttonStyle(.borderedProminent)
            .tint(.purple)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.purple.opacity(0.08))
    }

    // MARK: - Transcript Timeline

    private var transcriptScrollArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if sessionStore.transcript.messages.isEmpty {
                        ContentUnavailableView {
                            Label("Ready to Code", systemImage: "sparkles")
                        } description: {
                            Text("Connected to \(sessionStore.transcript.cwd.isEmpty ? sessionStore.host.displayName : sessionStore.transcript.cwd). Send a prompt below.")
                        }
                        .padding(.top, 48)
                    } else {
                        ForEach(sessionStore.transcript.messages) { msg in
                            IOSMessageBubble(message: msg)
                                .id(msg.id)
                        }
                    }

                    if let error = sessionStore.actionError ?? sessionStore.transcript.lastError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    }

                    Color.clear
                        .frame(height: 1)
                        .id("transcript-bottom-anchor")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: sessionStore.transcript.messages.count) { _, _ in
                if autoScrollPinned {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("transcript-bottom-anchor", anchor: .bottom)
                    }
                }
            }
            .onChange(of: sessionStore.transcript.messages.last?.text.count) { _, _ in
                if autoScrollPinned {
                    proxy.scrollTo("transcript-bottom-anchor", anchor: .bottom)
                }
            }
        }
    }

    // MARK: - Inline Sticky Permission & Extension UI Cards

    private func inlinePermissionCard(_ prompt: RemotePermissionPrompt) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.shield.fill")
                    .foregroundStyle(prompt.risk == "high" ? .red : .orange)
                Text("Approve \(prompt.toolName)?")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(prompt.risk.capitalized)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((prompt.risk == "high" ? Color.red : Color.orange).opacity(0.15), in: Capsule())
                    .foregroundStyle(prompt.risk == "high" ? .red : .orange)
            }

            Text(prompt.summary)
                .font(.footnote)

            if let detail = prompt.primaryDetail {
                Text(detail)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(3)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(spacing: 8) {
                Button("Allow Once") {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    Task { await sessionStore.respondToPermission(id: prompt.id, decision: .allowOnce) }
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .controlSize(.small)

                Button("Allow Session") {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    Task { await sessionStore.respondToPermission(id: prompt.id, decision: .allowSession) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button("Deny", role: .destructive) {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    Task { await sessionStore.respondToPermission(id: prompt.id, decision: .reject(reason: "Denied from iOS")) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(.orange.opacity(0.08))
    }

    private func inlineExtensionUICard(_ prompt: RemoteExtensionUIPrompt) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(prompt.title)
                .font(.subheadline.weight(.semibold))
            if let message = prompt.message, !message.isEmpty {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            switch prompt.method {
            case "confirm":
                HStack {
                    Button("Confirm") {
                        Task { await sessionStore.respondToExtensionUI(id: prompt.id, confirmed: true) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Button("Cancel", role: .cancel) {
                        Task { await sessionStore.respondToExtensionUI(id: prompt.id, cancelled: true) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

            case "select":
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(prompt.options, id: \.self) { option in
                            Button(option) {
                                Task { await sessionStore.respondToExtensionUI(id: prompt.id, value: option) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        Button("Cancel", role: .cancel) {
                            Task { await sessionStore.respondToExtensionUI(id: prompt.id, cancelled: true) }
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .controlSize(.small)
                    }
                }

            default:
                HStack(spacing: 8) {
                    TextField(prompt.placeholder ?? "Enter response…", text: $extensionInputText)
                        .textFieldStyle(.roundedBorder)
                    Button("Submit") {
                        let val = extensionInputText
                        extensionInputText = ""
                        Task { await sessionStore.respondToExtensionUI(id: prompt.id, value: val) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Button("Cancel") {
                        extensionInputText = ""
                        Task { await sessionStore.respondToExtensionUI(id: prompt.id, cancelled: true) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .background(.blue.opacity(0.08))
    }

    // MARK: - Composer

    private var composerArea: some View {
        VStack(spacing: 8) {
            if !pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(pendingAttachments) { item in
                            ZStack(alignment: .topTrailing) {
                                if let uiImage = item.previewImage {
                                    Image(uiImage: uiImage)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 52, height: 52)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                } else {
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(.secondary.opacity(0.2))
                                        .frame(width: 52, height: 52)
                                        .overlay(Image(systemName: "photo"))
                                }
                                Button {
                                    pendingAttachments.removeAll { $0.id == item.id }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.white, .black.opacity(0.75))
                                }
                                .offset(x: 4, y: -4)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                PhotosPicker(selection: $selectedPhotoItems, maxSelectionCount: 4, matching: .images) {
                    Image(systemName: "photo.badge.plus")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 6)
                }
                .disabled(!sessionStore.canWriteSession)

                TextField(
                    sessionStore.transcript.isStreaming
                        ? "Steer or queue follow-up…"
                        : "Message \(sessionStore.host.displayName)…",
                    text: $draftText,
                    axis: .vertical
                )
                .lineLimit(1...5)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .disabled(!sessionStore.canWriteSession)

                if sessionStore.transcript.isStreaming {
                    HStack(spacing: 6) {
                        if !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Menu {
                                Button("Steer Now") {
                                    let text = draftText
                                    draftText = ""
                                    Task { await sessionStore.sendSteer(text: text) }
                                }
                                Button("Queue Follow-Up") {
                                    let text = draftText
                                    draftText = ""
                                    Task { await sessionStore.sendFollowUp(text: text) }
                                }
                            } label: {
                                Image(systemName: "arrow.up.circle.fill")
                                    .font(.title2)
                            }
                        }
                        Button {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            Task { await sessionStore.abort() }
                        } label: {
                            Image(systemName: "stop.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.red)
                        }
                        .keyboardShortcut(".", modifiers: .command)
                    }
                    .padding(.bottom, 3)
                } else {
                    Button {
                        let text = draftText
                        let attachments = pendingAttachments.map { (data: $0.data, mimeType: $0.mimeType) }
                        draftText = ""
                        pendingAttachments = []
                        selectedPhotoItems = []
                        Task { await sessionStore.sendPrompt(text: text, attachments: attachments) }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                    }
                    .disabled(
                        !sessionStore.canWriteSession
                            || sessionStore.isSending
                            || (draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pendingAttachments.isEmpty)
                    )
                    .padding(.bottom, 3)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }

    private func loadPickedPhotos(_ items: [PhotosPickerItem]) async {
        var loaded: [PendingImageAttachment] = []
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
                let image = UIImage(data: data)
                // Re-encode large images as JPEG for mobile bandwidth efficiency.
                let jpegData = image?.jpegData(compressionQuality: 0.82) ?? data
                loaded.append(
                    PendingImageAttachment(
                        data: jpegData,
                        mimeType: image != nil ? "image/jpeg" : "application/octet-stream",
                        previewImage: image
                    )
                )
            }
        }
        pendingAttachments = loaded
    }
}

// MARK: - Message Bubble & Tool Cards

private struct IOSMessageBubble: View {
    let message: RemoteTranscriptMessage
    @State private var isThinkingExpanded = false

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 42)
                Text(message.text)
                    .font(.body)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .textSelection(.enabled)
            }

        case .system:
            HStack {
                Spacer()
                Text(message.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.secondary.opacity(0.12), in: Capsule())
                Spacer()
            }

        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                if !message.thinking.isEmpty {
                    DisclosureGroup(isExpanded: $isThinkingExpanded) {
                        Text(message.thinking)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                    } label: {
                        Label("Thinking", systemImage: "brain")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }

                if !message.toolCalls.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(message.toolCalls) { call in
                            IOSToolCallRow(call: call)
                        }
                    }
                }

                if !message.text.isEmpty {
                    markdownTextView(message.text)
                        .foregroundStyle(message.isError ? .red : .primary)
                        .textSelection(.enabled)
                        .contextMenu {
                            Button {
                                UIPasteboard.general.string = message.text
                            } label: {
                                Label("Copy Response", systemImage: "doc.on.doc")
                            }
                        }
                }

                if message.isStreaming {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.mini)
                        Text("Streaming…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func markdownTextView(_ raw: String) -> some View {
        if let attributed = try? AttributedString(
            markdown: raw,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            Text(attributed)
                .font(.body)
        } else {
            Text(raw)
                .font(.body)
        }
    }
}

private struct IOSToolCallRow: View {
    let call: RemoteToolCallRecord
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 6) {
                if !call.argumentsPreview.isEmpty {
                    Text(call.argumentsPreview)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if !call.outputText.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(String(call.outputText.prefix(2000)))
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(call.status == .failed ? .red : .primary)
                            .textSelection(.enabled)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.black.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(.top, 4)
        } label: {
            HStack(spacing: 8) {
                statusIndicator
                Text(call.name)
                    .font(.caption.monospaced().weight(.semibold))
                if !call.argumentsPreview.isEmpty {
                    Text(call.argumentsPreview)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if let ms = call.durationMs {
                    Text(String(format: "%.1fs", ms / 1000.0))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private var statusIndicator: some View {
        switch call.status {
        case .running:
            ProgressView()
                .controlSize(.mini)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }
}

// MARK: - Session Controls Sheet

private struct IOSSessionControlsSheet: View {
    @Bindable var sessionStore: RemoteSessionStore
    let models: [RemoteModelOption]
    @Environment(\.dismiss) private var dismiss

    private let thinkingLevels = ["off", "minimal", "low", "medium", "high"]
    private let permissionModes = ["default", "accept-edits", "auto", "plan", "dont-ask"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Session Info") {
                    LabeledContent("Host", value: sessionStore.host.displayName)
                    LabeledContent("Directory", value: sessionStore.transcript.cwd)
                    LabeledContent("Profile", value: sessionStore.transcript.profile.rawValue)
                }

                Section("Thinking Level") {
                    Picker("Thinking", selection: Binding(
                        get: { sessionStore.transcript.thinkingLevel },
                        set: { next in Task { await sessionStore.setThinkingLevel(next) } }
                    )) {
                        ForEach(thinkingLevels, id: \.self) { level in
                            Text(level.capitalized).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if sessionStore.canChangePermissionMode {
                    Section("Permission Mode") {
                        Picker("Mode", selection: Binding(
                            get: { sessionStore.transcript.permissionMode },
                            set: { next in Task { await sessionStore.setPermissionMode(next) } }
                        )) {
                            ForEach(permissionModes, id: \.self) { mode in
                                Text(mode).tag(mode)
                            }
                        }
                    }
                }

                if !models.isEmpty {
                    Section("Model") {
                        ForEach(models) { option in
                            Button {
                                Task {
                                    await sessionStore.setModel(provider: option.provider, modelID: option.modelID)
                                    dismiss()
                                }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(option.name)
                                            .foregroundStyle(.primary)
                                        Text(option.provider)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if sessionStore.transcript.modelLabel == option.id {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.blue)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Session Controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
