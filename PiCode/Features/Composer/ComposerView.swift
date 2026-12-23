//
//  ComposerView.swift
//  PiCode
//
//  The prompt composer: text, attachments, model/thinking controls, and the
//  send/queue decision.
//
//  PiCode sends exactly what the user typed. Slash commands and `@path`
//  references are Pi's own prompt syntax, so the composer only autocompletes
//  them; it never rewrites the prompt on the way out.
//

import AppKit
import SwiftUI

/// Shape, padding and height constants shared by the composer and its harness.
///
/// They are here, and not inline in the view, so the harness can *predict* the
/// box's height and width instead of hard-coding a number that then drifts: it
/// asserts the measured box against `boxHeight(forEditor:)` and against
/// `ConversationLayout.maxContentWidth`.
@MainActor
enum ComposerMetrics {
    /// Rounded enough that the box reads as one soft object next to the sidebar's
    /// pills, small enough that a single line does not look like a capsule.
    static let cornerRadius: CGFloat = 22

    /// The box's own padding. Roomy on the sides and underneath: the prompt should
    /// sit in the box rather than press against its edge, and the controls need air
    /// below the text they act on. There is deliberately *none* on top — the editor
    /// already carries its own text inset, and the box must shrink to exactly the
    /// editor's height plus this chrome, so a two-line prompt is a two-line box and
    /// not a box with a blank band above it.
    static let boxHorizontalPadding: CGFloat = 14
    static let boxTopPadding: CGFloat = 0
    static let boxBottomPadding: CGFloat = 10

    /// Between the editor and the control row, and a little more before an
    /// attachment chip row when one is showing.
    static let editorControlGap: CGFloat = 7
    static let attachmentGap: CGFloat = 8

    /// Vertical gap between the detached glass tray above the composer and
    /// `composerBox`, plus the horizontal inset of the tray relative to the box.
    static let contextStripHeight: CGFloat = 36
    static let traySpacing: CGFloat = 8
    static let contextStripInset: CGFloat = 14

    /// What one control row takes. Not a guess: the harness measures the drawn
    /// box against `boxHeight(forEditor:)`, so a control that grows taller than
    /// this is caught rather than silently absorbed.
    static let controlRowHeight: CGFloat = 28

    /// The editor's own height: two lines always visible, six before it starts
    /// scrolling instead of growing further.
    static var editorMinHeight: CGFloat { ComposerTextView.height(forLines: ComposerTextView.minimumLines) + 8 }
    static var editorMaxHeight: CGFloat { ComposerTextView.height(forLines: ComposerTextView.maximumLines) + 8 }

    /// The box's height for an editor of `editorHeight` — the number the harness
    /// checks the rendered box against. Attachments add a row on top.
    static func boxHeight(forEditor editorHeight: CGFloat) -> CGFloat {
        editorHeight + boxTopPadding + editorControlGap + controlRowHeight + boxBottomPadding
    }
}

/// Non-observable box holding the latest composer text & caret offset so
/// dictation and pill expansion read live coordinates without invalidating
/// `ComposerView.body` or `ComposerControlRowView` on every keystroke.
@MainActor
private final class ComposerCaretTracker {
    var text: String = ""
    var utf16Offset: Int = 0
}

struct ComposerView: View {
    @Bindable var state: AppState
    var controller: PiSessionController
    var focusTick: Int
    var role: SessionPresentationRole = .main
    /// What the agent has to say above the box — trust prompts, notices,
    /// extension widgets, the queue. Drawn in the same light, borderless band
    /// as the context strip, tucked behind the top of the box.
    var tray: AnyView? = nil
    /// Opens the right-hand Context inspector tab when the user clicks the
    /// compact context usage chip in the control row.
    var onOpenContext: (() -> Void)? = nil

    @State private var text = ""
    @State private var attachments: [Attachment] = []
    @State private var fileMatches: [ProjectFileIndex.MultiRootFileMatch] = []
    @State private var fileSearchTask: Task<Void, Never>?
    @State private var gitHubReferences: [GitHubReferenceItem] = []
    @State private var gitHubRefsLoadedForPath: String?
    @State private var gitHubRefsTask: Task<Void, Never>?
    @State private var caretContext: ComposerCaretContext?
    @State private var caretTracker = ComposerCaretTracker()
    @State private var pendingReplacement: ComposerRangeReplacement?
    @State private var dismissedTriggerSignature: DismissedTriggerSignature?
    @State private var lastFileQuery: FileQueryKey?
    @State private var loadedDraftKey: String?
    @State private var lastTriggerIdentity: TriggerIdentity?
    @State private var isCompletionPanelVisible = false
    @State private var completionPanel = ComposerCompletionPanelController()
    @State private var tokenHighlightPlugin = ComposerTokenHighlightPlugin()
    @State private var isSending = false
    @State private var attachmentError: String?
    @State private var isDropTargeted = false
    @State private var isEditorFocused = false
    @State private var previewingSnippetID: UUID?
    @State private var previewingImageID: UUID?
    @State private var decodedImages: [UUID: ComposerDecodedImage] = [:]
    @State private var decodedImageTasks: [UUID: Task<Void, Never>] = [:]
    @State private var pasteImageCounter = 0
    @State private var pasteSnippetCounter = 0
    @State private var measuredLayoutTier: ComposerLayoutTier?
    @State private var localFocusTick = 0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.piReduceTransparencyOverride) private var reduceTransparencyOverride
    @Environment(\.composerLayoutTier) private var inheritedLayoutTier
    @Environment(\.locale) private var locale

    private var layoutTier: ComposerLayoutTier {
        measuredLayoutTier ?? inheritedLayoutTier
    }

    private struct DismissedTriggerSignature: Equatable {
        var text: String
        var utf16Offset: Int
    }

    private struct FileQueryKey: Equatable {
        var rootPaths: [String]
        var query: String
    }

    private struct TriggerIdentity: Equatable {
        enum Kind: Equatable { case command, file, gitHubReference }
        var kind: Kind
        var location: Int
        var query: String
    }

    var body: some View {
        let _ = state.preferences.appearanceRevision
        VStack(alignment: .leading, spacing: 8) {
            if let attachmentError {
                BannerView(level: .warning, title: "Attachment not added", verbatimMessage: attachmentError, onDismiss: { self.attachmentError = nil })
            }

            VStack(spacing: ComposerMetrics.traySpacing) {
                if isTucked {
                    VStack(alignment: .leading, spacing: 0) {
                        if let tray {
                            tray.environment(\.isInComposerTray, true)
                        }
                        if role == .main, controller.items.isEmpty {
                            ComposerContextStrip(state: state, controller: controller)
                        }
                    }
                    .piGlassSurface(
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous),
                        interactive: false,
                        fallbackFill: AppTheme.composerContextFill,
                        fallbackStroke: AppTheme.cardStroke
                    )
                    .padding(.horizontal, ComposerMetrics.contextStripInset)
                }
                composerBox
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: ComposerLayoutTier?.self) { proxy in
            let width = proxy.size.width
            guard width.isFinite, width > 0 else { return nil }
            return ComposerLayoutTier.resolve(availableWidth: width, isSidecar: role == .sidecar)
        } action: { newTier in
            if let newTier, measuredLayoutTier != newTier {
                measuredLayoutTier = newTier
            }
        }
        .onAppear {
            completionPanel.onDidHide = handleCompletionPanelAutoHide
            loadDraft()
        }
        .onChange(of: controller.draftKey) { _, _ in loadDraft() }
        .onChange(of: controller.composerPrefill) { _, newValue in
            guard let newValue, !newValue.isEmpty else { return }
            text = newValue
            controller.composerPrefill = nil
        }
        .onChange(of: controller.composerSyncTick) { _, _ in
            text = controller.composerPrefill ?? controller.drafts.text(for: controller.draftKey)
            controller.composerPrefill = nil
        }
        .onChange(of: controller.composerAttachmentSyncTick) { _, _ in
            applyInjectedComposerAttachments()
        }
        .onChange(of: controller.composerInsertion) { _, newValue in
            guard let newValue, !newValue.isEmpty else { return }
            text = text.isEmpty ? newValue : text + " " + newValue
            controller.composerInsertion = nil
        }
        .onChange(of: text) { _, newValue in
            caretTracker.text = newValue
            let key = controller.draftKey
            if loadedDraftKey == key, newValue != controller.drafts.text(for: key) || !attachments.isEmpty {
                controller.drafts.setText(newValue, for: key, attachments: attachments)
            }
            if let dismissedTriggerSignature, dismissedTriggerSignature.text != newValue {
                self.dismissedTriggerSignature = nil
            }
            if caretContext != nil || isCompletionPanelVisible {
                refreshFileMatchesIfNeeded()
                updateCompletionPanel()
            }
        }
        .onChange(of: attachments.map(\.id)) { _, _ in
            syncDecodedImages()
        }
        .onChange(of: caretContext) { _, newContext in
            handleCaretContextChange(newContext)
        }
        .onChange(of: fileMatches) { _, _ in
            if caretContext != nil || isCompletionPanelVisible {
                updateCompletionPanel()
            }
        }
        .onChange(of: gitHubReferences) { _, _ in
            if caretContext != nil || isCompletionPanelVisible {
                updateCompletionPanel()
            }
        }
        .onChange(of: controller.commands) { _, _ in
            if caretContext != nil || isCompletionPanelVisible {
                updateCompletionPanel()
            }
        }
        .onChange(of: controller.connection.isConnected) { _, _ in
            if caretContext != nil || isCompletionPanelVisible {
                updateCompletionPanel()
            }
        }
        .onChange(of: locale) { _, _ in
            if caretContext != nil || isCompletionPanelVisible {
                updateCompletionPanel()
            }
        }
        .onDisappear {
            fileSearchTask?.cancel()
            for task in decodedImageTasks.values { task.cancel() }
            decodedImageTasks.removeAll()
            completionPanel.onDidHide = nil
            completionPanel.hide()
            isCompletionPanelVisible = false
            previewingSnippetID = nil
            previewingImageID = nil
        }
    }

    /// Whether a band sits behind the top of the box: the context strip of an
    /// empty chat, the agent's tray, or both.
    private var isTucked: Bool {
        (role == .main && controller.items.isEmpty) || tray != nil
    }

    // MARK: - Editor

    private var linkedComposerContext: PromptContext? {
        controller.isSidecar ? controller.pendingSidecarContext : nil
    }

    private var hasDisplayedContexts: Bool {
        linkedComposerContext != nil || !controller.composerContexts.isEmpty
    }

    private var isComposerEditable: Bool {
        controller.connection.isConnected
            && controller.canWriteSession
            && !controller.isBackgroundDaemonSession
    }

    /// One rounded box: optional carried-context pills on top, the editor below,
    /// and every control on one row beneath it.
    private var composerBox: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !controller.canWriteSession {
                HStack(spacing: 6) {
                    Image(systemName: "eye")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text("Read-only observer mode — this device cannot send prompts or modify remote files.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .padding(.top, 8)
            }

            if hasDisplayedContexts {
                ComposerContextChipsBar(
                    linkedContext: linkedComposerContext,
                    contexts: controller.composerContexts,
                    onRemoveContext: { id in controller.removeComposerContext(id: id) },
                    onDismissLinked: { controller.dismissPendingSidecarContext() },
                    onExpandIntoEditor: { id in expandContextIntoEditor(id: id) },
                    onTapBackground: { focusEditor() }
                )
                .padding(.top, 9)
            }

            // The placeholder is drawn inside the text view, at the same origin
            // as real text, so the two cannot sit on different lines.
            ComposerTextView(
                text: $text,
                placeholder: placeholder,
                focusTick: focusTick &+ localFocusTick,
                sendKey: state.preferences.sendKey,
                suggestionsActive: isCompletionPanelVisible,
                isEnabled: isComposerEditable,
                onSend: { send() },
                onFollowUp: { send(delivery: .followUp) },
                onEscape: handleEscape,
                onDismissSuggestions: dismissSuggestions,
                onMoveSuggestion: moveSuggestion,
                onAcceptSuggestion: acceptCurrentSuggestion,
                onCaretContextChange: { handleIncomingCaretContext($0) },
                onPastePayload: handlePastePayload,
                onFocusChange: { isEditorFocused = $0 },
                pendingReplacement: $pendingReplacement,
                plugins: [tokenHighlightPlugin]
            )
            .frame(minWidth: 0, maxWidth: .infinity)
            .frame(minHeight: ComposerMetrics.editorMinHeight, maxHeight: ComposerMetrics.editorMaxHeight)
            .padding(.top, hasDisplayedContexts ? 5 : 10)
            
            // `.frame(minHeight:maxHeight:)` is flexible: the composer floats in
            // an overlay, so the stack that holds the box is proposed the whole
            // pane height and hands the surplus to the only child that will take
            // it — the editor — which then sits at `editorMaxHeight` even when it
            // is empty (a blank band above the placeholder). `fixedSize` proposes
            // no height, so the frame resolves to the height `sizeThatFits`
            // measured for the text, and the box is two lines when the prompt is.
            .fixedSize(horizontal: false, vertical: true)

            if !attachments.isEmpty {
                attachmentRow.padding(.top, ComposerMetrics.attachmentGap)
            }

            ComposerControlRowView(
                state: state,
                controller: controller,
                role: role,
                layoutTier: layoutTier,
                canSend: canSend,
                isSending: isSending,
                hasOpenContext: onOpenContext != nil,
                caretTracker: caretTracker,
                dictationText: Binding(
                    get: { caretTracker.text },
                    set: { next in
                        caretTracker.text = next
                        text = next
                    }
                ),
                onChooseAttachments: { chooseAttachments() },
                onOpenContext: onOpenContext,
                onStopRestoreDraft: {
                    text = controller.drafts.text(for: controller.draftKey)
                },
                onSend: { send(delivery: .automatic) }
            )
            .equatable()
            .padding(.top, ComposerMetrics.editorControlGap)
            .environment(\.composerLayoutTier, layoutTier)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, ComposerMetrics.boxHorizontalPadding)
        .padding(.top, ComposerMetrics.boxTopPadding)
        .padding(.bottom, ComposerMetrics.boxBottomPadding)
        .background {
            Color.clear
                .contentShape(RoundedRectangle(cornerRadius: ComposerMetrics.cornerRadius, style: .continuous))
                .onTapGesture {
                    focusEditor()
                }
        }
        .modifier(
            ComposerGlassBoxChrome(
                isFocused: isEditorFocused,
                isStreaming: isStreamingRun,
                isDropTargeted: isDropTargeted,
                reduceTransparency: reduceTransparency || reduceTransparencyOverride
            )
        )
        .dropDestination(for: URL.self) { urls, _ in
            addAttachments(urls)
            return true
        } isTargeted: { isDropTargeted = $0 }
    }

    private func focusEditor() {
        guard isComposerEditable else { return }
        localFocusTick &+= 1
    }

    private var placeholder: String {
        if !controller.canWriteSession { return L10n.string("Read-only observer mode") }
        if controller.isBackgroundDaemonSession { return L10n.string("Take over this background session to send prompts…") }
        if !controller.connection.isConnected { return L10n.string("Pi is not running…") }
        if controller.isActiveOrSubmitting { return L10n.string("Steer Pi, or queue a follow-up…") }
        if role == .main && controller.isSuspended {
            return L10n.string("Paused — click ▶ to resume, or type a new message…")
        }
        if layoutTier == .tight { return L10n.string("Do anything") }
        return L10n.string("Ask anything, @ to mention, / for actions")
    }

    private var attachmentRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(attachments) { attachment in
                    attachmentChip(attachment)
                }
            }
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        focusEditor()
                    }
            }
        }
    }

    @ViewBuilder
    private func attachmentChip(_ attachment: Attachment) -> some View {
        if attachment.isPastedSnippet {
            let title = pastedSnippetTitle(for: attachment)
            HStack(spacing: 6) {
                Button {
                    previewingImageID = nil
                    previewingSnippetID = previewingSnippetID == attachment.id ? nil : attachment.id
                } label: {
                    HStack(spacing: 6) {
                        HugeIcon(name: attachment.systemImage)
                            .imageScale(.small)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: title)
                                .font(.caption)
                                .lineLimit(1)
                            Text(attachment.displaySize)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help("Preview pasted text")
                .popover(isPresented: snippetPopoverBinding(for: attachment.id), arrowEdge: .top) {
                    pastedSnippetPopover(for: attachment, title: title)
                }

                Button {
                    removeAttachment(id: attachment.id)
                } label: {
                    HugeIcon(name: "cancel-circle")
                        .imageScale(.small)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.borderless)
                .pointerStyle(.link)
                .accessibilityLabel("Remove \(title)")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(AppTheme.composerControlFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(AppTheme.composerControlStroke, lineWidth: 0.5)
            )
        } else if attachment.kind == .image {
            let decoded = decodedImages[attachment.id]
            HStack(spacing: 6) {
                Button {
                    previewingSnippetID = nil
                    previewingImageID = previewingImageID == attachment.id ? nil : attachment.id
                } label: {
                    HStack(spacing: 6) {
                        Group {
                            if let decoded {
                                Image(nsImage: decoded.image)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                HugeIcon(name: attachment.systemImage)
                                    .imageScale(.small)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 26, height: 26)
                        .background(.quaternary.opacity(0.35))
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
                        }

                        VStack(alignment: .leading, spacing: 0) {
                            Text(attachment.fileName)
                                .font(.caption)
                                .lineLimit(1)
                            Text(attachment.displaySize)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help("Preview image")
                .popover(isPresented: imagePopoverBinding(for: attachment.id), arrowEdge: .top) {
                    ComposerImagePreviewPopover(
                        attachment: attachment,
                        decoded: decoded ?? ComposerImagePreviewDecoder.decode(attachment: attachment),
                        onRemove: { removeAttachment(id: attachment.id) }
                    )
                }

                Button {
                    removeAttachment(id: attachment.id)
                } label: {
                    HugeIcon(name: "cancel-circle")
                        .imageScale(.small)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.borderless)
                .pointerStyle(.link)
                .accessibilityLabel("Remove \(attachment.fileName)")
            }
            .padding(.leading, 5)
            .padding(.trailing, 8)
            .padding(.vertical, 4)
            .background(AppTheme.composerControlFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(AppTheme.composerControlStroke, lineWidth: 0.5)
            )
        } else {
            HStack(spacing: 6) {
                FileTypeIcon(path: attachment.fileName, size: 15)
                VStack(alignment: .leading, spacing: 0) {
                    Text(attachment.fileName)
                        .font(.caption)
                        .lineLimit(1)
                    Text(attachment.displaySize)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Button {
                    removeAttachment(id: attachment.id)
                } label: {
                    HugeIcon(name: "cancel-circle")
                        .imageScale(.small)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.borderless)
                .pointerStyle(.link)
                .accessibilityLabel("Remove \(attachment.fileName)")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(AppTheme.composerControlFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(AppTheme.composerControlStroke, lineWidth: 0.5)
            )
        }
    }

    private func pastedSnippetPopover(for attachment: Attachment, title: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title)
                        .font(.headline)
                    Text(attachment.displaySize)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Button("Expand into editor") {
                    expandSnippetIntoEditor(attachment)
                }
                Button("Remove") {
                    removeAttachment(id: attachment.id)
                }
            }
            Divider()
            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: attachment.textContent ?? "")
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(8)
            }
            .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
        }
        .padding(12)
        .frame(minWidth: 380, idealWidth: 480, maxWidth: 620, minHeight: 160, idealHeight: 280, maxHeight: 420)
    }

    private func pastedSnippetTitle(for attachment: Attachment) -> String {
        let lines = attachment.lineCount ?? Attachment.lineCount(in: attachment.textContent ?? "")
        if lines == 1 {
            return L10n.string("Pasted text · 1 line")
        }
        return L10n.string("Pasted text · \(lines) lines")
    }

    private func snippetPopoverBinding(for id: UUID) -> Binding<Bool> {
        Binding(
            get: { previewingSnippetID == id },
            set: { isPresented in
                if isPresented {
                    previewingImageID = nil
                    previewingSnippetID = id
                } else if previewingSnippetID == id {
                    previewingSnippetID = nil
                }
            }
        )
    }

    private func imagePopoverBinding(for id: UUID) -> Binding<Bool> {
        Binding(
            get: { previewingImageID == id },
            set: { isPresented in
                if isPresented {
                    previewingSnippetID = nil
                    previewingImageID = id
                } else if previewingImageID == id {
                    previewingImageID = nil
                }
            }
        )
    }

    private func syncDecodedImages() {
        let activeImageAttachments = attachments.filter { $0.kind == .image }
        let activeIDs = Set(activeImageAttachments.map(\.id))

        for id in Array(decodedImages.keys) where !activeIDs.contains(id) {
            decodedImages.removeValue(forKey: id)
        }
        for id in Array(decodedImageTasks.keys) where !activeIDs.contains(id) {
            decodedImageTasks.removeValue(forKey: id)?.cancel()
        }
        if let previewingImageID, !activeIDs.contains(previewingImageID) {
            self.previewingImageID = nil
        }

        for attachment in activeImageAttachments {
            let id = attachment.id
            guard decodedImages[id] == nil, decodedImageTasks[id] == nil else { continue }
            decodedImageTasks[id] = Task {
                let decoded = await Task.detached(priority: .userInitiated) {
                    ComposerImagePreviewDecoder.decode(attachment: attachment)
                }.value
                guard !Task.isCancelled else { return }
                decodedImageTasks.removeValue(forKey: id)
                guard attachments.contains(where: { $0.id == id }), let decoded else { return }
                decodedImages[id] = decoded
            }
        }
    }

    private func removeAttachment(id: UUID) {
        if previewingSnippetID == id {
            previewingSnippetID = nil
        }
        if previewingImageID == id {
            previewingImageID = nil
        }
        decodedImageTasks.removeValue(forKey: id)?.cancel()
        decodedImages.removeValue(forKey: id)
        attachments.removeAll { $0.id == id }
    }

    private func expandContextIntoEditor(id: UUID) {
        guard let snippet = controller.takeComposerContextContentForExpansion(id: id), !snippet.isEmpty else { return }
        let utf16Length = (text as NSString).length
        let caretOffset: Int
        if caretTracker.text == text {
            caretOffset = max(0, min(caretTracker.utf16Offset, utf16Length))
        } else {
            caretOffset = utf16Length
        }
        let needsLeadingGap = caretOffset > 0 && !text.hasSuffix("\n")
        let insertion = (needsLeadingGap ? "\n\n" : "") + snippet
        pendingReplacement = ComposerRangeReplacement(
            utf16Range: NSRange(location: caretOffset, length: 0),
            insertion: insertion
        )
        focusEditor()
    }

    private func expandSnippetIntoEditor(_ attachment: Attachment) {
        let snippet = attachment.textContent ?? ""
        let utf16Length = (text as NSString).length
        let caretOffset: Int
        if caretTracker.text == text {
            caretOffset = max(0, min(caretTracker.utf16Offset, utf16Length))
        } else {
            caretOffset = utf16Length
        }
        pendingReplacement = ComposerRangeReplacement(
            utf16Range: NSRange(location: caretOffset, length: 0),
            insertion: snippet
        )
        removeAttachment(id: attachment.id)
        state.run(.focusComposer)
    }

    // MARK: - Send

    private var isStreamingRun: Bool { controller.isActiveOrSubmitting }

    private var canSend: Bool {
        guard controller.canWriteSession && !controller.isBackgroundDaemonSession else { return false }
        let sanitized = PromptContextCodec.strippingNonPrintableControls(text)
        let hasContent = !sanitized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !controller.composerContexts.isEmpty
            || attachments.contains { $0.imagePayload != nil || $0.kind == .text }
        return hasContent && controller.connection.isConnected && !isSending && !controller.isSubmittingPrompt
    }

    private func send(delivery: PiSessionController.PromptDelivery = .automatic) {
        guard canSend else { return }
        let outgoing = PromptContextCodec.strippingNonPrintableControls(text)
        let outgoingAttachments = attachments
        let outgoingContexts = controller.composerContexts
        let promotesToWorktree = role == .main
            && controller.items.isEmpty
            && !controller.isWorktreeSession
            && controller.prefersWorktreeOnFirstSend
        if !promotesToWorktree && delivery == .automatic && !controller.runtime.isBusy {
            controller.beginPendingSubmissionIfIdle()
        }
        isSending = true
        // Cleared now rather than once Pi answers, so the prompt leaves the box
        // the moment it appears in the transcript (a new chat's first prompt
        // visibly flies out of it). A failed send puts it back, unless the user
        // has started typing something else meanwhile.
        text = ""
        caretTracker.text = ""
        caretTracker.utf16Offset = 0
        caretContext = nil
        attachments = []
        previewingSnippetID = nil
        previewingImageID = nil
        for task in decodedImageTasks.values { task.cancel() }
        decodedImageTasks.removeAll()
        decodedImages.removeAll()
        fileSearchTask?.cancel()
        fileMatches = []
        lastFileQuery = nil
        lastTriggerIdentity = nil
        dismissedTriggerSignature = nil
        completionPanel.hide()
        isCompletionPanelVisible = false
        Task {
            let delivered: Bool
            if promotesToWorktree {
                delivered = await state.promoteEmptySessionToWorktreeAndSend(
                    from: controller,
                    text: outgoing,
                    attachments: outgoingAttachments,
                    contexts: outgoingContexts,
                    delivery: delivery
                )
            } else {
                delivered = await controller.send(
                    text: outgoing,
                    attachments: outgoingAttachments,
                    contexts: outgoingContexts,
                    delivery: delivery
                )
            }
            isSending = false
            if !delivered, text.isEmpty, attachments.isEmpty {
                text = outgoing
                attachments = outgoingAttachments
            }
        }
    }

    private func handleEscape() {
        if isCompletionPanelVisible && !visibleSuggestions.isEmpty {
            dismissSuggestions()
            return
        }
        if controller.hasPendingWork {
            Task {
                await controller.interrupt()
                text = controller.drafts.text(for: controller.draftKey)
            }
        }
    }

    private func dismissSuggestions() {
        if let caretContext {
            dismissedTriggerSignature = DismissedTriggerSignature(
                text: caretContext.text,
                utf16Offset: caretContext.utf16Offset
            )
        }
        completionPanel.hide()
        isCompletionPanelVisible = false
    }

    private func handleCompletionPanelAutoHide() {
        isCompletionPanelVisible = false
    }

    private func applyInjectedComposerAttachments() {
        let mutations = controller.consumeComposerAttachmentMutations()
        guard !mutations.added.isEmpty || !mutations.removedIDs.isEmpty else { return }
        if !mutations.removedIDs.isEmpty {
            attachments.removeAll { mutations.removedIDs.contains($0.id) }
        }
        for attachment in mutations.added where !attachments.contains(where: { $0.id == attachment.id }) {
            attachments.append(attachment)
        }
        let key = controller.draftKey
        if loadedDraftKey == key {
            controller.drafts.setText(text, for: key, attachments: attachments)
        }
    }

    private func loadDraft() {
        let key = controller.draftKey
        let nextText = PromptContextCodec.strippingNonPrintableControls(controller.drafts.text(for: key))
        loadedDraftKey = key

        fileSearchTask?.cancel()
        fileSearchTask = nil
        fileMatches = []
        lastFileQuery = nil
        lastTriggerIdentity = nil
        dismissedTriggerSignature = nil
        pendingReplacement = nil
        caretContext = nil
        caretTracker.text = nextText
        caretTracker.utf16Offset = (nextText as NSString).length
        previewingSnippetID = nil
        previewingImageID = nil
        for task in decodedImageTasks.values { task.cancel() }
        decodedImageTasks.removeAll()
        decodedImages.removeAll()
        attachmentError = nil
        attachments = []
        controller.restoreComposerContextsFromDraftIfNeeded()
        applyInjectedComposerAttachments()
        syncDecodedImages()
        completionPanel.hide()
        isCompletionPanelVisible = false

        text = nextText
    }

    // MARK: - Attachments

    private func chooseAttachments() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = L10n.string("Images are sent to Pi as image content. Text files are inlined as @path references.")
        guard panel.runModal() == .OK else { return }
        addAttachments(panel.urls)
    }

    private func addAttachments(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        attachmentError = nil
        Task {
            let loaded = await Task.detached(priority: .userInitiated) {
                urls.map { AttachmentLoader.load(url: $0) }
            }.value
            var failures: [String] = []
            for result in loaded {
                switch result {
                case .success(let attachment):
                    guard !attachments.contains(where: { $0.path == attachment.path && $0.fileName == attachment.fileName }) else { continue }
                    attachments.append(attachment)
                case .failure(let failure):
                    failures.append(failure.message)
                }
            }
            if !failures.isEmpty {
                attachmentError = L10n.string("\(failures.joined(separator: "\n")) (AppleScript-based and binary formats are not attached.)")
            }
        }
    }

    private func handlePastePayload(_ payload: ComposerPastePayload) -> Bool {
        let decision = ComposerPasteHandler.classify(payload, imageIndex: pasteImageCounter + 1)
        switch decision {
        case .insertPlainText:
            // Fall through to STTextView.pasteAsPlainText so Option+Shift+Command+V
            // inserts at the current selection with native undo coalescing.
            return false
        case .attachFiles(let urls):
            addAttachments(urls)
            return true
        case .attachImage(let pngData, let mimeType, let fileName):
            attachmentError = nil
            guard pngData.count <= AttachmentLoader.maxImageBytes else {
                let limit = ByteCountFormatter.string(fromByteCount: Int64(AttachmentLoader.maxImageBytes), countStyle: .file)
                attachmentError = L10n.string("\(fileName) is larger than \(limit).")
                return true
            }
            pasteImageCounter += 1
            let byteCount = pngData.count
            Task {
                let base64 = await Task.detached(priority: .userInitiated) {
                    pngData.base64EncodedString()
                }.value
                attachments.append(Attachment(
                    kind: .image,
                    fileName: fileName,
                    mimeType: mimeType,
                    byteSize: byteCount,
                    path: nil,
                    imageData: base64,
                    textContent: nil,
                    error: nil
                ))
            }
            return true
        case .foldTextSnippet(let snippetText, _, _):
            attachmentError = nil
            pasteSnippetCounter += 1
            attachments.append(Attachment.pastedSnippet(text: snippetText, index: pasteSnippetCounter))
            return true
        case .fallbackToDefault:
            return false
        }
    }

    // MARK: - Suggestions

    private var activeTrigger: ComposerActiveTrigger? {
        guard let caretContext, caretContext.text == text else { return nil }
        return ComposerTriggerScanner.activeTrigger(
            in: caretContext.text,
            caretUTF16Offset: caretContext.utf16Offset
        )
    }

    private var isTriggerDismissed: Bool {
        guard let dismissedTriggerSignature, let caretContext else { return false }
        return dismissedTriggerSignature.text == caretContext.text
            && dismissedTriggerSignature.utf16Offset == caretContext.utf16Offset
    }

    private var visibleSuggestions: [ComposerSuggestion] {
        guard !isTriggerDismissed, pendingReplacement == nil, let trigger = activeTrigger else { return [] }
        switch trigger {
        case .command(let query, _):
            return ComposerSuggestion.commandSuggestions(from: controller.commands, query: query)
        case .file:
            let isMultiRoot = controller.isMultiRootWorkspace
            return fileMatches.prefix(40).compactMap { match in
                ComposerSuggestion(node: match.node, root: match.root, isMultiRoot: isMultiRoot)
            }
        case .gitHubReference(let query, _):
            return gitHubReferences
                .filter { $0.matches(query: query) }
                .prefix(30)
                .map { ComposerSuggestion(gitHubReference: $0) }
        }
    }

    private func handleIncomingCaretContext(_ newContext: ComposerCaretContext) {
        caretTracker.text = newContext.text
        caretTracker.utf16Offset = newContext.utf16Offset
        let hasTrigger = ComposerTriggerScanner.activeTrigger(
            in: newContext.text,
            caretUTF16Offset: newContext.utf16Offset
        ) != nil
        if hasTrigger {
            if caretContext != newContext {
                caretContext = newContext
            }
        } else if caretContext != nil {
            caretContext = nil
        }
    }

    private func handleCaretContextChange(_ newContext: ComposerCaretContext?) {
        if let dismissedTriggerSignature {
            guard let newContext,
                  dismissedTriggerSignature.text == newContext.text,
                  dismissedTriggerSignature.utf16Offset == newContext.utf16Offset else {
                self.dismissedTriggerSignature = nil
                syncTriggerStateAndPanel()
                return
            }
        }
        syncTriggerStateAndPanel()
    }

    private func syncTriggerStateAndPanel() {
        let identity = triggerIdentity(for: activeTrigger)
        let triggerChanged = identity != lastTriggerIdentity
        if triggerChanged {
            lastTriggerIdentity = identity
        }
        refreshFileMatchesIfNeeded()
        refreshGitHubReferencesIfNeeded()
        updateCompletionPanel(resetSelection: triggerChanged)
    }

    private func triggerIdentity(for trigger: ComposerActiveTrigger?) -> TriggerIdentity? {
        guard let trigger else { return nil }
        switch trigger {
        case .command(let query, let range):
            return TriggerIdentity(kind: .command, location: range.location, query: query)
        case .file(let query, let range):
            return TriggerIdentity(kind: .file, location: range.location, query: query)
        case .gitHubReference(let query, let range):
            return TriggerIdentity(kind: .gitHubReference, location: range.location, query: query)
        }
    }

    private func refreshGitHubReferencesIfNeeded() {
        guard !controller.isExternalRemoteWorkspace else { return }
        guard let trigger = activeTrigger, case .gitHubReference = trigger else { return }
        let root = CanonicalPath.of(controller.projectPath)
        guard gitHubRefsLoadedForPath != root, gitHubRefsTask == nil else { return }
        gitHubRefsTask = Task {
            let refs = await GitHubCLIService().listReferences(directory: root, limit: 25)
            guard !Task.isCancelled else { return }
            gitHubReferences = refs
            gitHubRefsLoadedForPath = root
            gitHubRefsTask = nil
            updateCompletionPanel(resetSelection: true)
        }
    }

    private func refreshFileMatchesIfNeeded() {
        let isRemote = controller.isExternalRemoteWorkspace
        let roots = controller.effectiveWorkspaceRoots
        let currentFileQuery: FileQueryKey?
        if let trigger = activeTrigger, case .file(let query, _) = trigger {
            currentFileQuery = FileQueryKey(rootPaths: roots.map(\.path), query: query)
        } else {
            currentFileQuery = nil
        }

        guard currentFileQuery != lastFileQuery else { return }
        lastFileQuery = currentFileQuery

        guard let fileQuery = currentFileQuery else {
            fileSearchTask?.cancel()
            fileMatches = []
            return
        }

        let query = fileQuery.query
        let activeController = controller
        fileSearchTask?.cancel()
        fileSearchTask = Task {
            try? await Task.sleep(nanoseconds: isRemote ? 120_000_000 : 70_000_000)
            guard !Task.isCancelled else { return }
            if isRemote {
                let remoteMatches = await activeController.searchWorkspaceFiles(query: query, limit: 40)
                guard !Task.isCancelled else { return }
                let virtualRoot = WorkspaceRootDescriptor(
                    id: "remote:\(activeController.projectPath)",
                    name: activeController.projectName,
                    path: activeController.projectPath,
                    isPrimary: true
                )
                let prefix = activeController.projectPath.hasSuffix("/")
                    ? activeController.projectPath
                    : activeController.projectPath + "/"
                fileMatches = remoteMatches.map { match in
                    let fullPath = match.relativePath.hasPrefix("/")
                        ? match.relativePath
                        : prefix + match.relativePath
                    return ProjectFileIndex.MultiRootFileMatch(
                        root: virtualRoot,
                        node: FileNode(
                            path: fullPath,
                            name: match.name,
                            isDirectory: false,
                            byteSize: 0,
                            children: nil
                        )
                    )
                }
            } else {
                let matches = await ProjectFileIndex.shared.search(roots: roots, query: query, limit: 60)
                guard !Task.isCancelled else { return }
                fileMatches = matches
            }
        }
    }

    private func updateCompletionPanel(resetSelection: Bool = false) {
        if !isCompletionPanelVisible
            && (caretContext == nil || !controller.connection.isConnected || pendingReplacement != nil) {
            return
        }
        completionPanel.onDidHide = handleCompletionPanelAutoHide
        let currentSuggestions = visibleSuggestions
        guard controller.connection.isConnected,
              pendingReplacement == nil,
              !currentSuggestions.isEmpty,
              let caretContext else {
            if isCompletionPanelVisible || completionPanel.isVisible {
                completionPanel.hide()
            }
            isCompletionPanelVisible = false
            return
        }

        let desiredIndex = resetSelection ? 0 : completionPanel.selectedIndex
        let clampedIndex = min(max(desiredIndex, 0), currentSuggestions.count - 1)
        let panel = completionPanel

        completionPanel.reduceTransparencyOverride = state.preferences.reduceTransparencyOverride
        completionPanel.update(
            suggestions: currentSuggestions,
            selectedIndex: clampedIndex,
            caretScreenRect: caretContext.caretScreenRect,
            parentWindow: caretContext.window,
            onSelect: accept(suggestion:),
            onHover: { [weak panel] index in
                panel?.select(index: index, scrollIntoView: false)
            }
        )
        isCompletionPanelVisible = completionPanel.isVisible
    }

    private func accept(suggestion: ComposerSuggestion) {
        guard let trigger = activeTrigger else { return }
        let replaceRange: NSRange
        switch trigger {
        case .command(_, let range), .file(_, let range), .gitHubReference(_, let range):
            replaceRange = range
        }
        if let ref = suggestion.gitHubReference, let context = ref.toPromptContext() {
            controller.appendComposerContext(context)
        }
        pendingReplacement = ComposerRangeReplacement(
            utf16Range: replaceRange,
            insertion: suggestion.insertion
        )
        fileSearchTask?.cancel()
        fileMatches = []
        lastFileQuery = nil
        lastTriggerIdentity = nil
        dismissedTriggerSignature = nil
        completionPanel.hide()
        isCompletionPanelVisible = false
    }

    private func acceptCurrentSuggestion() {
        guard isCompletionPanelVisible else { return }
        if let selected = completionPanel.selectedSuggestion {
            accept(suggestion: selected)
            return
        }
        let list = visibleSuggestions
        guard !list.isEmpty else { return }
        accept(suggestion: list[min(completionPanel.selectedIndex, list.count - 1)])
    }

    private func moveSuggestion(_ delta: Int) {
        guard isCompletionPanelVisible else { return }
        let count = completionPanel.suggestionCount
        guard count > 0 else { return }
        let next = (completionPanel.selectedIndex + delta + count) % count
        completionPanel.select(index: next, scrollIntoView: true)
    }

}

// MARK: - Suggestions list

struct ComposerSuggestion: Identifiable, Equatable {
    enum Kind: Equatable { case command, file, gitHubReference }

    enum Group: Int, CaseIterable, Equatable, Hashable, Sendable {
        case commands = 0
        case prompts = 1
        case skills = 2
        case pullRequests = 3
        case issues = 4

        init(command: PiCommand) {
            switch command.source {
            case .session, .`extension`:
                self = .commands
            case .prompt:
                self = .prompts
            case .skill:
                self = .skills
            case .unknown:
                let normalized = command.name.hasPrefix("/") ? String(command.name.dropFirst()) : command.name
                self = normalized.hasPrefix("skill:") ? .skills : .commands
            }
        }

        var title: String {
            switch self {
            case .commands:
                return L10n.string("Commands")
            case .prompts:
                return L10n.string("Prompt Templates")
            case .skills:
                return L10n.string("Skills")
            case .pullRequests:
                return L10n.string("Pull Requests")
            case .issues:
                return L10n.string("Issues")
            }
        }

        /// Crisp native SF Symbol shown once on the section header rather than
        /// repeated on every command/skill row.
        var symbolName: String {
            switch self {
            case .commands:
                return "terminal"
            case .prompts:
                return "doc.text"
            case .skills:
                return "sparkles"
            case .pullRequests:
                return "arrow.triangle.pull"
            case .issues:
                return "exclamationmark.circle"
            }
        }
    }

    var id: String
    var kind: Kind
    var group: Group? = nil
    var title: String
    var displayPrefix: String? = nil
    var displayName: String
    var subtitle: String?
    var insertion: String
    var systemImage: String
    var filePath: String? = nil
    var gitHubReference: GitHubReferenceItem? = nil

    init(command: PiCommand) {
        let group = Group(command: command)
        let invocation = command.invocation
        id = "command-\(command.source.rawValue)-\(command.name)"
        kind = .command
        self.group = group
        title = invocation
        if invocation.hasPrefix("/skill:"), invocation.count > "/skill:".count {
            displayPrefix = "/skill:"
            displayName = String(invocation.dropFirst("/skill:".count))
        } else if invocation.hasPrefix("/"), invocation.count > 1 {
            displayPrefix = "/"
            displayName = String(invocation.dropFirst())
        } else {
            displayPrefix = nil
            displayName = invocation
        }
        subtitle = command.description.isEmpty ? nil : command.description
        insertion = invocation + " "
        systemImage = group.symbolName
        filePath = nil
    }

    init?(node: FileNode, root: String) {
        let label = URL(fileURLWithPath: root).lastPathComponent
        self.init(
            node: node,
            root: WorkspaceRootDescriptor(
                id: "primary",
                name: label.isEmpty ? "primary" : label,
                path: CanonicalPath.of(root),
                isPrimary: true
            ),
            isMultiRoot: false
        )
    }

    init?(node: FileNode, root: WorkspaceRootDescriptor, isMultiRoot: Bool) {
        guard !node.isDirectory else { return nil }
        let relative = ProjectFileTree.relativePath(of: node.path, from: root.path)
        id = "file-\(node.path)"
        kind = .file
        group = nil
        let sizeText = node.byteSize > 0
            ? ByteCountFormatter.string(fromByteCount: Int64(node.byteSize), countStyle: .file)
            : nil
        if isMultiRoot {
            title = "\(root.name)/\(relative)"
            displayPrefix = "\(root.name) · "
            displayName = relative
            subtitle = sizeText
            // Primary-root files keep cwd-relative mentions; supplemental roots use
            // absolute paths matching pi-rs's multi-root path resolution rule.
            insertion = "@" + (root.isPrimary ? relative : node.path) + " "
        } else {
            title = relative
            displayPrefix = nil
            displayName = relative
            subtitle = sizeText
            insertion = "@" + relative + " "
        }
        systemImage = "note-01"
        filePath = node.path
        gitHubReference = nil
    }

    init(gitHubReference: GitHubReferenceItem) {
        id = "gh-\(gitHubReference.id)"
        kind = .gitHubReference
        group = gitHubReference.isPullRequest ? .pullRequests : .issues
        title = gitHubReference.tokenText
        displayPrefix = "#"
        displayName = "\(gitHubReference.number)"
        subtitle = gitHubReference.title
        insertion = gitHubReference.tokenText + " "
        systemImage = gitHubReference.isPullRequest ? "arrow.triangle.pull" : "exclamationmark.circle"
        filePath = nil
        self.gitHubReference = gitHubReference
    }

    /// Filters and groups slash commands in canonical section order
    /// (`Commands` → `Prompt Templates` → `Skills`), preserving relative order
    /// when `query` is empty and prioritizing name matches ahead of
    /// description-only matches within each group when filtering.
    static func commandSuggestions(
        from commands: [PiCommand],
        query: String,
        limit: Int = 200
    ) -> [ComposerSuggestion] {
        guard limit > 0 else { return [] }
        let lowered = query.lowercased()

        var buckets: [Group: [(rank: Int, order: Int, command: PiCommand)]] = [:]
        for (order, command) in commands.enumerated() {
            let rank: Int
            if lowered.isEmpty {
                rank = 0
            } else {
                let rawNameLower = command.name.lowercased()
                let nameLower = rawNameLower.hasPrefix("/") ? String(rawNameLower.dropFirst()) : rawNameLower
                let bareNameLower = nameLower.hasPrefix("skill:")
                    ? String(nameLower.dropFirst("skill:".count))
                    : nameLower
                if nameLower.hasPrefix(lowered) || bareNameLower.hasPrefix(lowered) {
                    rank = 0
                } else if nameLower.contains(lowered) {
                    rank = 1
                } else if command.description.lowercased().contains(lowered) {
                    rank = 2
                } else {
                    continue
                }
            }
            let group = Group(command: command)
            buckets[group, default: []].append((rank: rank, order: order, command: command))
        }

        var ordered: [ComposerSuggestion] = []
        ordered.reserveCapacity(min(commands.count, limit))

        for group in Group.allCases {
            guard var entries = buckets[group], !entries.isEmpty else { continue }
            if !lowered.isEmpty {
                entries.sort { lhs, rhs in
                    if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                    return lhs.order < rhs.order
                }
            }
            for entry in entries {
                ordered.append(ComposerSuggestion(command: entry.command))
                if ordered.count >= limit {
                    return ordered
                }
            }
        }

        return ordered
    }
}

struct ComposerSuggestionSection: Identifiable, Equatable {
    struct Entry: Identifiable, Equatable {
        var flatIndex: Int
        var suggestion: ComposerSuggestion

        var id: String { "\(flatIndex)-\(suggestion.id)" }
    }

    var sectionIndex: Int
    var group: ComposerSuggestion.Group?
    var entries: [Entry]

    var id: String {
        if let group {
            return "\(sectionIndex)-group-\(group.rawValue)"
        }
        return "\(sectionIndex)-ungrouped"
    }

    /// Coalesces consecutive suggestions with the same `group` into sections
    /// while preserving exact flat indices (`0..<suggestions.count`) for
    /// keyboard navigation, hover tracking, and `ScrollViewReader`.
    static func build(from suggestions: [ComposerSuggestion]) -> [ComposerSuggestionSection] {
        var sections: [ComposerSuggestionSection] = []
        for (index, suggestion) in suggestions.enumerated() {
            let entry = Entry(flatIndex: index, suggestion: suggestion)
            if var last = sections.last, last.group == suggestion.group {
                last.entries.append(entry)
                sections[sections.count - 1] = last
            } else {
                sections.append(
                    ComposerSuggestionSection(
                        sectionIndex: sections.count,
                        group: suggestion.group,
                        entries: [entry]
                    )
                )
            }
        }
        return sections
    }
}

struct ComposerSuggestionList: View {
    var sections: [ComposerSuggestionSection]
    var selectedIndex: Int
    var isLazy: Bool = false
    var drawsShadow: Bool = true
    var drawsBackground: Bool = true
    var onSelect: (ComposerSuggestion) -> Void
    var onHover: (Int) -> Void

    init(
        sections: [ComposerSuggestionSection],
        selectedIndex: Int,
        isLazy: Bool = false,
        drawsShadow: Bool = true,
        drawsBackground: Bool = true,
        onSelect: @escaping (ComposerSuggestion) -> Void,
        onHover: @escaping (Int) -> Void
    ) {
        self.sections = sections
        self.selectedIndex = selectedIndex
        self.isLazy = isLazy
        self.drawsShadow = drawsShadow
        self.drawsBackground = drawsBackground
        self.onSelect = onSelect
        self.onHover = onHover
    }

    init(
        suggestions: [ComposerSuggestion],
        selectedIndex: Int,
        isLazy: Bool = false,
        drawsShadow: Bool = true,
        drawsBackground: Bool = true,
        onSelect: @escaping (ComposerSuggestion) -> Void,
        onHover: @escaping (Int) -> Void
    ) {
        self.init(
            sections: ComposerSuggestionSection.build(from: suggestions),
            selectedIndex: selectedIndex,
            isLazy: isLazy,
            drawsShadow: drawsShadow,
            drawsBackground: drawsBackground,
            onSelect: onSelect,
            onHover: onHover
        )
    }

    var body: some View {
        Group {
            if isLazy {
                LazyVStack(alignment: .leading, spacing: 0) {
                    sectionRows
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    sectionRows
                }
            }
        }
        .padding(.vertical, 5)
        .background {
            if drawsBackground {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AppTheme.elevated)
            }
        }
        .overlay {
            if drawsBackground {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(AppTheme.cardStroke, lineWidth: 1)
            }
        }
        .shadow(color: drawsShadow ? .black.opacity(0.12) : .clear, radius: drawsShadow ? 10 : 0, y: drawsShadow ? 3 : 0)
    }

    @ViewBuilder
    private var sectionRows: some View {
        ForEach(sections) { section in
            if section.sectionIndex > 0 {
                Divider()
                    .opacity(0.55)
                    .padding(.horizontal, 10)
                    .padding(.top, 5)
                    .padding(.bottom, 2)
            }

            if let group = section.group {
                sectionHeader(
                    group: group,
                    count: section.entries.count,
                    isFirst: section.sectionIndex == 0
                )
            }

            ForEach(section.entries) { entry in
                ComposerSuggestionRow(
                    entry: entry,
                    isSelected: entry.flatIndex == selectedIndex,
                    onSelect: onSelect,
                    onHover: onHover
                )
            }
        }
    }

    private func sectionHeader(group: ComposerSuggestion.Group, count: Int, isFirst: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: group.symbolName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
            Text(verbatim: group.title)
                .textCase(.uppercase)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(verbatim: "\(count)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.top, isFirst ? 3 : 5)
        .padding(.bottom, 3)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct ComposerSuggestionRow: View {
    var entry: ComposerSuggestionSection.Entry
    var isSelected: Bool
    var onSelect: (ComposerSuggestion) -> Void
    var onHover: (Int) -> Void

    var body: some View {
        let index = entry.flatIndex
        let suggestion = entry.suggestion
        Button {
            onSelect(suggestion)
        } label: {
            HStack(spacing: 8) {
                if let filePath = suggestion.filePath {
                    FileTypeIcon(path: filePath, size: 15)
                        .frame(width: 16)
                }
                Text(formattedTitle(for: suggestion))
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                if let subtitle = suggestion.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? AppTheme.accent.opacity(0.16) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 5)
        .id(index)
        .onHover { hovering in
            if hovering { onHover(index) }
        }
    }

    private func formattedTitle(for suggestion: ComposerSuggestion) -> AttributedString {
        var attributed = AttributedString(suggestion.title)
        if let prefix = suggestion.displayPrefix,
           !prefix.isEmpty,
           prefix.count < suggestion.title.count {
            let split = attributed.index(attributed.startIndex, offsetByCharacters: prefix.count)
            attributed[attributed.startIndex..<split].foregroundColor = .secondary
            attributed[split..<attributed.endIndex].foregroundColor = .primary
        }
        return attributed
    }
}

/// Isolated composer control row (`+`, model/effort picker, context budget,
/// permission lock, dictation mic, send/pause/stop). Conforming to `Equatable`
/// on value inputs (like `canSend: Bool` instead of `text: String`) lets SwiftUI
/// skip re-evaluating all Liquid Glass controls on every prose keystroke while
/// still reacting immediately to `@Observable` `controller`/`state` changes.
private struct ComposerControlRowView: View, @MainActor Equatable {
    var state: AppState
    var controller: PiSessionController
    var role: SessionPresentationRole
    var layoutTier: ComposerLayoutTier
    var canSend: Bool
    var isSending: Bool
    var hasOpenContext: Bool
    var caretTracker: ComposerCaretTracker
    var dictationText: Binding<String>
    var onChooseAttachments: () -> Void
    var onOpenContext: (() -> Void)?
    var onStopRestoreDraft: () -> Void
    var onSend: () -> Void

    @State private var isModelPickerPresented = false
    @Environment(\.locale) private var locale

    static func == (lhs: ComposerControlRowView, rhs: ComposerControlRowView) -> Bool {
        lhs.state === rhs.state
            && lhs.controller === rhs.controller
            && lhs.role == rhs.role
            && lhs.layoutTier == rhs.layoutTier
            && lhs.canSend == rhs.canSend
            && lhs.isSending == rhs.isSending
            && lhs.hasOpenContext == rhs.hasOpenContext
            && lhs.caretTracker === rhs.caretTracker
    }

    private var isStreamingRun: Bool { controller.isActiveOrSubmitting }

    private var shouldShowAccessControlInRow: Bool {
        if !controller.supportsPermissions {
            return true
        }
        if controller.connection.isProblem
            || controller.trustState == .asked
            || controller.trustState == .untrusted {
            return true
        }
        if case .retrying = controller.runtime {
            return true
        }
        return false
    }

    private var composerDictationTargetID: String {
        "composer-\(role == .main ? "main" : "sidecar")-\(controller.draftKey)"
    }

    private var canResumeFromPrimaryButton: Bool {
        role == .main
            && !isSending
            && !isStreamingRun
            && controller.connection.isConnected
            && !controller.hasPendingWork
            && !controller.isSubmittingPrompt
            && (controller.isSuspended
                || controller.canContinueStopped
                || controller.pendingRecovery != nil)
    }

    private var resumeButtonHelpText: String {
        if controller.pendingRecovery != nil {
            return L10n.string("Resume interrupted run")
        }
        if controller.isSuspended {
            if let summary = controller.suspendReason?.summary.trimmingCharacters(in: .whitespacesAndNewlines),
               !summary.isEmpty {
                return L10n.string("Resume paused run (\(summary))")
            }
            return L10n.string("Resume paused run")
        }
        return L10n.string("Continue stopped run")
    }

    private var effort: String? {
        guard let level = controller.thinkingLevel?.trimmingCharacters(in: .whitespaces),
              !level.isEmpty,
              level.lowercased() != "off"
        else { return nil }
        return level
    }

    var body: some View {
        let _ = locale
        let _ = state.preferences.appearanceRevision
        let leadingSpacing: CGFloat = layoutTier == .regular ? 6 : 4
        let trailingSpacing: CGFloat = layoutTier == .regular ? 6 : 4

        let canMutateSession = controller.canWriteSession && !controller.isBackgroundDaemonSession

        HStack(spacing: leadingSpacing) {
            ComposerIconCircleButton(
                systemImage: "add-01",
                size: 14.5,
                help: "Attach images or text files — drag and drop works too",
                action: onChooseAttachments
            )
            .disabled(!canMutateSession)
            .opacity(canMutateSession ? 1.0 : 0.45)
            .fixedSize()

            ComposerModelPickerTrigger(
                modelName: controller.model?.displayName ?? L10n.string("Model"),
                effortRaw: effort,
                effortLabel: effort?.localizedReasoningEffort,
                layoutTier: layoutTier,
                isPresented: isModelPickerPresented,
                onToggle: { isModelPickerPresented.toggle() }
            )
            .frame(minWidth: 0, alignment: .leading)
            .layoutPriority(-1)
            .help("Model and reasoning effort used for new prompts")
            .popover(isPresented: $isModelPickerPresented, arrowEdge: .bottom) {
                ComposerModelPicker(
                    controller: controller,
                    state: state,
                    onDismiss: { isModelPickerPresented = false }
                )
            }

            Spacer(minLength: layoutTier == .regular ? 12 : 6)

            HStack(spacing: trailingSpacing) {
                if let budgetSnapshot = controller.contextBudgetSnapshot {
                    ComposerContextBudgetChip(
                        snapshot: budgetSnapshot,
                        modelName: controller.model?.displayName,
                        spendBudgetStatus: controller.extensionStatuses["budget"],
                        onOpenContext: onOpenContext,
                        onOpenBudgetSettings: { state.openSettings(tab: .usageBudget) }
                    )
                }
                if shouldShowAccessControlInRow {
                    ComposerAccessControl(controller: controller)
                }
                ComposerPermissionControl(
                    controller: controller,
                    onOpenPermissionsSettings: { state.openSettings(tab: .permissions) }
                )
                if layoutTier != .tight || state.speechDictation.isActive(for: composerDictationTargetID) {
                    DictationMicButton(
                        targetID: composerDictationTargetID,
                        controller: state.speechDictation,
                        text: dictationText,
                        insertionUTF16Offset: {
                            caretTracker.utf16Offset
                        },
                        preferOnDevice: state.preferences.speechDictationPreferOnDevice,
                        localeIdentifier: state.preferences.speechDictationLocale,
                        iconSize: 14.5,
                        controlSize: 28,
                        compactPill: layoutTier != .regular,
                        showsChrome: false,
                        useLiquidGlass: true,
                        registerShortcut: role == .main,
                        onError: { message in
                            state.showToast(message, duration: 3.5)
                        }
                    )
                    .fixedSize()
                }
                ComposerPrimaryActionButton(
                    isStreaming: isStreamingRun && canMutateSession,
                    canPause: isStreamingRun
                        && canMutateSession
                        && controller.runtime != .stopping
                        && controller.supportsSuspend
                        && !controller.isSuspending,
                    isSuspending: controller.isSuspending,
                    canSend: canSend,
                    canResume: canResumeFromPrimaryButton && canMutateSession,
                    resumeHelp: resumeButtonHelpText,
                    onPause: {
                        Task { await controller.pause() }
                    },
                    onStop: {
                        Task {
                            await controller.interrupt()
                            onStopRestoreDraft()
                        }
                    },
                    onResume: {
                        Task { await controller.resumeOrContinue() }
                    },
                    onSend: onSend
                )
                .disabled(!canMutateSession && !canSend)
                .fixedSize()
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .frame(height: ComposerMetrics.controlRowHeight)
        .font(.system(size: 13))
    }
}

/// Liquid Glass circular icon button with local hover state so hovering never
/// invalidates `ComposerView.body`.
private struct ComposerIconCircleButton: View {
    var systemImage: String
    var size: CGFloat
    var help: LocalizedStringKey
    var action: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HugeIcon(name: systemImage, size: size)
                .foregroundStyle(isHovered ? AppTheme.composerControlText : AppTheme.composerControlIcon)
                .frame(width: 28, height: 28)
                .piGlassSurface(
                    in: Circle(),
                    interactive: true,
                    fallbackFill: isHovered ? AppTheme.composerControlHoverFill : AppTheme.composerControlFill,
                    fallbackStroke: isHovered ? AppTheme.composerControlHoverStroke : AppTheme.composerControlStroke
                )
                .scaleEffect(!reduceMotion && isHovered ? 1.04 : 1.0)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerStyle(.link)
        .animation(reduceMotion ? nil : .spring(response: 0.20, dampingFraction: 0.78), value: isHovered)
        .help(help)
    }
}

/// Liquid Glass model & reasoning trigger anchored on the leading side of the
/// composer control row, pairing a subtle intensity-tinted model glyph, crisp
/// model title, and the 4-bar reasoning effort badge.
private struct ComposerModelPickerTrigger: View {
    var modelName: String
    var effortRaw: String?
    var effortLabel: String?
    var layoutTier: ComposerLayoutTier
    var isPresented: Bool
    var onToggle: () -> Void

    @State private var isHovered = false
    @Environment(\.piAppearanceRevision) private var appearanceRevision

    private var isActive: Bool { isHovered || isPresented }

    private var effortStyle: ReasoningEffortVisualStyle {
        ReasoningEffortVisualStyle.resolve(for: effortRaw)
    }

    var body: some View {
        let _ = appearanceRevision
        Button(action: onToggle) {
            HStack(spacing: layoutTier == .regular ? 6 : 4.5) {
                if layoutTier != .tight {
                    HugeIcon(name: "cpu", size: 13.5)
                        .foregroundStyle(
                            effortStyle.isPeak
                                ? AnyShapeStyle(effortStyle.gradient)
                                : (effortStyle.isActive
                                    ? AnyShapeStyle(effortStyle.primaryTint)
                                    : AnyShapeStyle(isActive ? AppTheme.composerControlText : AppTheme.composerControlIcon))
                        )
                        .fixedSize()
                }

                Text(verbatim: modelName)
                    .font(.system(size: layoutTier == .regular ? 13 : 12, weight: .medium))
                    .foregroundStyle(AppTheme.composerControlText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(0)

                if let effortLabel, !effortLabel.isEmpty {
                    ReasoningEffortBadge(
                        rawLevel: effortRaw,
                        label: effortLabel,
                        showBars: layoutTier != .tight,
                        isActive: isActive,
                        size: .compact
                    )
                    .layoutPriority(1)
                }

                HugeIcon(name: "arrow-down-01", size: 10.5)
                    .foregroundStyle(isActive ? AppTheme.composerControlText : AppTheme.composerControlIconMuted)
                    .rotationEffect(.degrees(isPresented ? 180 : 0))
                    .fixedSize()
                    .layoutPriority(1)
            }
            .padding(.horizontal, layoutTier == .regular ? 10 : 7)
            .frame(height: 28)
            .piGlassSurface(
                in: Capsule(),
                interactive: true,
                fallbackFill: isActive ? AppTheme.composerControlHoverFill : AppTheme.composerControlFill,
                fallbackStroke: isActive ? AppTheme.composerControlHoverStroke : AppTheme.composerControlStroke
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerStyle(.link)
        .animation(.easeOut(duration: 0.14), value: isActive)
        .animation(.easeOut(duration: 0.16), value: isPresented)
    }
}

/// Single Liquid Glass circular primary action button:
/// - Active run (suspend-capable): `⏸` pauses cleanly at the next safepoint; while
///   draining (`isSuspending`), morphs into a warm-tinted `⏹` so a second click
///   force-stops immediately.
/// - Active run (legacy runtime): `⏹` stops immediately.
/// - Idle & empty & resumable: `▶` resumes paused/stopped/interrupted runs.
/// - Idle with input (or empty resting): `↑` sends.
private struct ComposerPrimaryActionButton: View {
    private enum ActionMode: Equatable {
        case pause
        case stop(draining: Bool)
        case resume
        case send
        case disabled
    }

    var isStreaming: Bool
    var canPause: Bool
    var isSuspending: Bool
    var canSend: Bool
    var canResume: Bool
    var resumeHelp: String
    var onPause: () -> Void
    var onStop: () -> Void
    var onResume: () -> Void
    var onSend: () -> Void

    @State private var isHovered = false
    @Environment(\.piAppearanceRevision) private var appearanceRevision
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var mode: ActionMode {
        if isStreaming {
            return canPause ? .pause : .stop(draining: isSuspending)
        }
        if !canSend && canResume {
            return .resume
        }
        return canSend ? .send : .disabled
    }

    private var isEnabled: Bool {
        mode != .disabled
    }

    private var fallbackFill: Color {
        switch mode {
        case .disabled:
            return AppTheme.composerSendDisabledFill
        case .pause, .stop, .resume, .send:
            return isHovered ? AppTheme.composerControlHoverFill : AppTheme.composerControlFill
        }
    }

    private var fallbackStroke: Color {
        switch mode {
        case .disabled:
            return AppTheme.composerControlStroke
        case .pause, .stop, .resume, .send:
            return isHovered ? AppTheme.composerControlHoverStroke : AppTheme.composerControlStroke
        }
    }

    private var helpText: String {
        switch mode {
        case .pause:
            return L10n.string("Pause cleanly after the current step (⌥⌘P; Esc to stop immediately)")
        case .stop(draining: true):
            return L10n.string("Pausing after current step — click again to stop immediately (esc)")
        case .stop(draining: false):
            return L10n.string("Stop Pi and put anything queued back in the box (esc; ⌘. aborts without restoring)")
        case .resume:
            return resumeHelp
        case .send, .disabled:
            return L10n.string("Send (⏎)")
        }
    }

    var body: some View {
        let _ = appearanceRevision
        Button {
            switch mode {
            case .pause: onPause()
            case .stop: onStop()
            case .resume: onResume()
            case .send: onSend()
            case .disabled: break
            }
        } label: {
            ZStack {
                switch mode {
                case .pause:
                    Image(systemName: "pause.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.primary)
                case .stop(let draining):
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(draining ? Color.red : Color.primary)
                        .frame(width: 9, height: 9)
                case .resume:
                    Image(systemName: "play.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary)
                        .offset(x: 1)
                case .send:
                    Image(systemName: "arrow.up")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(.primary)
                case .disabled:
                    Image(systemName: "arrow.up")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(AppTheme.composerSendDisabledForeground)
                }
            }
            .frame(width: 28, height: 28)
            .piGlassSurface(
                in: Circle(),
                interactive: isEnabled,
                fallbackFill: fallbackFill,
                fallbackStroke: fallbackStroke
            )
            .opacity(isEnabled ? 1.0 : 0.65)
            .scaleEffect(!reduceMotion && isEnabled && isHovered ? 1.045 : 1.0)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { isHovered = $0 }
        .pointerStyle(isEnabled ? .link : .default)
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.8), value: mode)
        .animation(reduceMotion ? nil : .spring(response: 0.20, dampingFraction: 0.78), value: isHovered)
        .help(helpText)
    }
}

/// Double-bezel composer card: a crisp porcelain/graphite inner writing card
/// cradled inside a whisper-delicate 5pt matte outer frame that softly blooms
/// with accent light when focused — clean, legible, and free of Liquid Glass
/// bubble distortion or vibrancy washout.
private struct ComposerGlassBoxChrome: ViewModifier {
    var isFocused: Bool
    var isStreaming: Bool
    var isDropTargeted: Bool
    var reduceTransparency: Bool

    @Environment(\.piAppearanceRevision) private var appearanceRevision

    private static let outerBezelInset: CGFloat = 4

    func body(content: Content) -> some View {
        let _ = appearanceRevision
        let shape = RoundedRectangle(cornerRadius: ComposerMetrics.cornerRadius, style: .continuous)
        let outerShape = RoundedRectangle(
            cornerRadius: ComposerMetrics.cornerRadius + Self.outerBezelInset,
            style: .continuous
        )

        content
            .background(
                AppTheme.composerFill,
                in: RoundedRectangle(cornerRadius: ComposerMetrics.cornerRadius, style: .continuous)
            )
            .overlay {
                if isDropTargeted {
                    shape
                        .fill(AppTheme.composerOuterCradleFocusedFill)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if !isDropTargeted {
                    shape
                        .strokeBorder(
                            LinearGradient(
                                stops: [
                                    .init(color: AppTheme.composerTopHighlight, location: 0),
                                    .init(color: AppTheme.composerTopHighlight.opacity(0.28), location: 0.14),
                                    .init(color: .clear, location: 0.34)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                innerCardBorder(in: shape)
                    .allowsHitTesting(false)
            }
            .padding(Self.outerBezelInset)
            .background(outerCradleFill, in: outerShape)
            .overlay {
                outerShape
                    .strokeBorder(outerCradleStroke, lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .shadow(color: AppTheme.composerShadow.opacity(0.55), radius: 2, y: 1)
            .shadow(
                color: isFocused ? AppTheme.composerFocusedShadow : AppTheme.composerShadow,
                radius: isFocused ? 16 : 12,
                y: isFocused ? 5 : 4
            )
            .animation(.easeOut(duration: 0.18), value: isFocused)
            .animation(.easeOut(duration: 0.18), value: isStreaming)
            .animation(.easeOut(duration: 0.15), value: isDropTargeted)
    }

    private var outerCradleFill: Color {
        if isDropTargeted || isFocused {
            return AppTheme.composerOuterCradleFocusedFill
        }
        return AppTheme.composerOuterCradleFill
    }

    private var outerCradleStroke: Color {
        if isDropTargeted || isFocused {
            return AppTheme.composerOuterCradleFocusedStroke
        }
        return AppTheme.composerOuterCradleStroke
    }

    @ViewBuilder
    private func innerCardBorder(in shape: RoundedRectangle) -> some View {
        if isDropTargeted {
            shape.strokeBorder(AppTheme.composerFocusedStroke, lineWidth: 1.5)
        } else if isFocused {
            shape.strokeBorder(AppTheme.composerFocusedStroke, lineWidth: 1)
        } else {
            shape.strokeBorder(AppTheme.composerStroke, lineWidth: 0.85)
        }
    }
}

// MARK: - Attachment loading

enum AttachmentLoader {
    struct Failure: Error {
        var message: String
    }

    static let maxImageBytes = 12 * 1024 * 1024
    static let maxTextBytes = 400 * 1024

    static func load(url: URL) -> Result<Attachment, Failure> {
        let path = url.path
        let name = url.lastPathComponent
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        let mime = FileClassification.mimeType(for: path)

        if FileClassification.isImage(path: path) {
            guard size <= maxImageBytes else {
                let limit = ByteCountFormatter.string(fromByteCount: Int64(maxImageBytes), countStyle: .file)
                return .failure(Failure(message: L10n.string("\(name) is larger than \(limit).")))
            }
            guard let data = try? Data(contentsOf: url) else {
                return .failure(Failure(message: L10n.string("Could not read \(name).")))
            }
            return .success(Attachment(
                kind: .image,
                fileName: name,
                mimeType: mime,
                byteSize: size,
                path: path,
                imageData: data.base64EncodedString(),
                textContent: nil,
                error: nil
            ))
        }

        if FileClassification.isTextLike(path: path) {
            guard size <= maxTextBytes else {
                let limit = ByteCountFormatter.string(fromByteCount: Int64(maxTextBytes), countStyle: .file)
                return .failure(Failure(message: L10n.string("\(name) is larger than \(limit). Use an @path reference instead.")))
            }
            let preview = FilePreviewLoader.load(path: path)
            if let error = preview.error {
                return .failure(Failure(message: L10n.string("Could not read \(name): \(error)")))
            }
            return .success(Attachment(
                kind: .text,
                fileName: name,
                mimeType: mime,
                byteSize: preview.byteSize,
                path: path,
                imageData: nil,
                textContent: preview.text,
                error: nil
            ))
        }

        return .failure(Failure(message: L10n.string("\(name) is not an image or a text file.")))
    }
}

// MARK: - Composer Image Attachment Preview

struct ComposerDecodedImage: @unchecked Sendable {
    let image: NSImage
    let pixelWidth: Int
    let pixelHeight: Int

    var dimensionsLabel: String? {
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        return "\(pixelWidth) × \(pixelHeight)"
    }
}

enum ComposerImagePreviewDecoder {
    static func decode(attachment: Attachment) -> ComposerDecodedImage? {
        guard attachment.kind == .image else { return nil }
        let data: Data?
        if let base64 = attachment.imageData, !base64.isEmpty {
            data = decodeBase64(base64)
        } else if let path = attachment.path, !path.isEmpty {
            data = try? Data(contentsOf: URL(fileURLWithPath: path))
        } else {
            data = nil
        }
        guard let data, !data.isEmpty, let image = NSImage(data: data) else { return nil }
        let bestRep = image.representations.max { lhs, rhs in
            (lhs.pixelsWide * lhs.pixelsHigh) < (rhs.pixelsWide * rhs.pixelsHigh)
        }
        let width: Int
        let height: Int
        if let bestRep, bestRep.pixelsWide > 0, bestRep.pixelsHigh > 0 {
            width = bestRep.pixelsWide
            height = bestRep.pixelsHigh
        } else {
            width = Int(image.size.width.rounded())
            height = Int(image.size.height.rounded())
        }
        return ComposerDecodedImage(
            image: image,
            pixelWidth: max(0, width),
            pixelHeight: max(0, height)
        )
    }

    private static func decodeBase64(_ raw: String) -> Data? {
        if raw.hasPrefix("data:"), let comma = raw.firstIndex(of: ",") {
            let slice = String(raw[raw.index(after: comma)...])
            return Data(base64Encoded: slice, options: .ignoreUnknownCharacters)
        }
        return Data(base64Encoded: raw, options: .ignoreUnknownCharacters)
    }
}

struct ComposerImagePreviewPopover: View {
    var attachment: Attachment
    var decoded: ComposerDecodedImage?
    var onRemove: () -> Void

    private var metadataLine: String {
        if let dimensions = decoded?.dimensionsLabel {
            return "\(dimensions) · \(attachment.displaySize)"
        }
        return attachment.displaySize
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: attachment.fileName)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: metadataLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Button("Remove") {
                    onRemove()
                }
            }
            Divider()
            Group {
                if let decoded {
                    Image(nsImage: decoded.image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 560, maxHeight: 420)
                        .padding(8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 6) {
                        HugeIcon(name: "image-01", size: 22)
                            .foregroundStyle(.tertiary)
                        Text("Unable to preview image")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(24)
                }
            }
            .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
        }
        .padding(12)
        .frame(minWidth: 320, idealWidth: 460, maxWidth: 600, minHeight: 200, idealHeight: 340, maxHeight: 500)
    }
}
