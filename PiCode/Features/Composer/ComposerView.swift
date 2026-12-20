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
    static let traySpacing: CGFloat = 6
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
    @State private var suggestionIndex = 0
    @State private var fileMatches: [FileNode] = []
    @State private var fileSearchTask: Task<Void, Never>?
    @State private var caretContext: ComposerCaretContext?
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
    @State private var isModelPickerPresented = false
    @State private var previewingSnippetID: UUID?
    @State private var pasteImageCounter = 0
    @State private var pasteSnippetCounter = 0
    @State private var measuredWidth: CGFloat = 0
    @State private var localFocusTick = 0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.composerLayoutTier) private var inheritedLayoutTier

    private var layoutTier: ComposerLayoutTier {
        if measuredWidth > 0 {
            return ComposerLayoutTier.resolve(availableWidth: measuredWidth, isSidecar: role == .sidecar)
        }
        return inheritedLayoutTier
    }

    private struct DismissedTriggerSignature: Equatable {
        var text: String
        var utf16Offset: Int
    }

    private struct FileQueryKey: Equatable {
        var projectPath: String
        var query: String
    }

    private struct TriggerIdentity: Equatable {
        enum Kind: Equatable { case command, file }
        var kind: Kind
        var location: Int
        var query: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let attachmentError {
                BannerView(level: .warning, title: "Attachment not added", verbatimMessage: attachmentError, onDismiss: { self.attachmentError = nil })
            }

            GlassEffectContainer(spacing: 8) {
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
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            if newWidth.isFinite, newWidth > 0, abs(newWidth - measuredWidth) > 0.5 {
                measuredWidth = newWidth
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
            let key = controller.draftKey
            if loadedDraftKey == key, newValue != controller.drafts.text(for: key) || !attachments.isEmpty {
                controller.drafts.setText(newValue, for: key, attachments: attachments)
            }
            if let dismissedTriggerSignature, dismissedTriggerSignature.text != newValue {
                self.dismissedTriggerSignature = nil
            }
            refreshFileMatchesIfNeeded()
            updateCompletionPanel()
        }
        .onChange(of: caretContext) { _, newContext in
            handleCaretContextChange(newContext)
        }
        .onChange(of: visibleSuggestions) { _, _ in
            updateCompletionPanel()
        }
        .onChange(of: suggestionIndex) { _, _ in
            updateCompletionPanel()
        }
        .onChange(of: controller.connection.isConnected) { _, _ in
            updateCompletionPanel()
        }
        .onDisappear {
            fileSearchTask?.cancel()
            completionPanel.onDidHide = nil
            completionPanel.hide()
            isCompletionPanelVisible = false
            previewingSnippetID = nil
        }
    }

    /// Whether a band sits behind the top of the box: the context strip of an
    /// empty chat, the agent's tray, or both.
    private var isTucked: Bool {
        (role == .main && controller.items.isEmpty) || tray != nil
    }

    // MARK: - Editor

    /// One rounded box: the editor on top, every control on one row beneath it.
    /// The box is the only filled shape in the composer — there is no second
    /// container behind it, so the whole thing reads as one object instead of a
    /// card sitting inside a bar. It is also deliberately short: two lines of
    /// text, then the controls (§6).
    private var composerBox: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The placeholder is drawn inside the text view, at the same origin
            // as real text, so the two cannot sit on different lines.
            ComposerTextView(
                text: $text,
                placeholder: placeholder,
                focusTick: focusTick &+ localFocusTick,
                sendKey: state.preferences.sendKey,
                suggestionsActive: isCompletionPanelVisible && !visibleSuggestions.isEmpty,
                isEnabled: controller.connection.isConnected,
                onSend: { send() },
                onFollowUp: { send(delivery: .followUp) },
                onEscape: handleEscape,
                onDismissSuggestions: dismissSuggestions,
                onMoveSuggestion: moveSuggestion,
                onAcceptSuggestion: acceptCurrentSuggestion,
                onCaretContextChange: { caretContext = $0 },
                onPastePayload: handlePastePayload,
                pendingReplacement: $pendingReplacement,
                plugins: [tokenHighlightPlugin]
            )
            .frame(minWidth: 0, maxWidth: .infinity)
            .frame(minHeight: ComposerMetrics.editorMinHeight, maxHeight: ComposerMetrics.editorMaxHeight)
            .padding(.top, 8)
            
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

            controlRow.padding(.top, ComposerMetrics.editorControlGap)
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
        .modifier(ComposerGlassBoxChrome(isDropTargeted: isDropTargeted, reduceTransparency: reduceTransparency))
        .dropDestination(for: URL.self) { urls, _ in
            addAttachments(urls)
            return true
        } isTargeted: { isDropTargeted = $0 }
    }

    private func focusEditor() {
        guard controller.connection.isConnected else { return }
        localFocusTick &+= 1
    }

    private var placeholder: String {
        if !controller.connection.isConnected { return L10n.string("Pi is not running…") }
        if controller.runtime.isBusy { return L10n.string("Steer Pi, or queue a follow-up…") }
        return L10n.string("Do anything")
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
                .accessibilityLabel("Remove \(title)")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 7))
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
                .accessibilityLabel("Remove \(attachment.fileName)")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 7))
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
                    previewingSnippetID = id
                } else if previewingSnippetID == id {
                    previewingSnippetID = nil
                }
            }
        )
    }

    private func removeAttachment(id: UUID) {
        if previewingSnippetID == id {
            previewingSnippetID = nil
        }
        attachments.removeAll { $0.id == id }
    }

    private func expandSnippetIntoEditor(_ attachment: Attachment) {
        let snippet = attachment.textContent ?? ""
        let utf16Length = (text as NSString).length
        let caretOffset: Int
        if let caretContext, caretContext.text == text {
            caretOffset = max(0, min(caretContext.utf16Offset, utf16Length))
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

    // MARK: - Controls

    /// Left: what goes into the prompt. Right: how Pi will run it. One row, and
    /// no more: everything that used to sit here (a queue counter, a separate
    /// interrupt, a steering/follow-up dropdown) is either redundant with Return
    /// or lives on the stop button's own shortcut.
    private var controlRow: some View {
        let outerSpacing: CGFloat = layoutTier == .regular ? 10 : (layoutTier == .compact ? 6 : 4)
        let trailingSpacing: CGFloat = layoutTier == .regular ? 12 : (layoutTier == .compact ? 8 : 6)

        return HStack(spacing: outerSpacing) {
            iconButton("add-01", size: 16, help: "Attach images or text files — drag and drop works too") {
                chooseAttachments()
            }
            .fixedSize()

            ComposerAccessControl(controller: controller)

            Spacer(minLength: layoutTier == .regular ? 8 : 4)

            // The model/reasoning control and the send button are the two ends of
            // one action — choose how, then do it — so they sit apart from the
            // attachment controls and with a clear gap between them.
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
                modelThinkingMenu
                if layoutTier != .tight {
                    iconButton("mic-01", size: 15, help: "Dictate (uses macOS Dictation)") {
                        startDictation()
                    }
                    .fixedSize()
                }
                primaryActionButton
                    .fixedSize()
            }
            .frame(minWidth: 0)
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .frame(height: ComposerMetrics.controlRowHeight)
        .font(.system(size: 13))
    }

    /// Asks the focused composer to start macOS Dictation, the same action
    /// Edit ▸ Start Dictation sends.
    private func startDictation() {
        state.run(.focusComposer)
        DispatchQueue.main.async {
            NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
        }
    }

    private func iconButton(_ systemImage: String, size: CGFloat = 12.5, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HugeIcon(name: systemImage)
                .font(.system(size: size, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// Idle it sends; working it stops. Both are one button, in the place the
    /// hand already is.
    @ViewBuilder
    private var primaryActionButton: some View {
        if isStreamingRun {
            Button {
                Task {
                    // The documented Stop: clear the queue, put what was queued
                    // back in the box, then abort. `⌘.` in the menu is the
                    // hard stop that leaves the queue to Pi.
                    await controller.interrupt()
                    text = controller.drafts.text(for: controller.draftKey)
                }
            } label: {
                HugeIcon(name: "stop")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.accentColor))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Stop Pi and put anything queued back in the box (esc; ⌘. aborts without restoring)")
        } else {
            Button {
                send(delivery: .automatic)
            } label: {
                HugeIcon(name: "arrow-up-01")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(canSend ? Color.white : Color.primary)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(canSend ? Color.accentColor : AppTheme.composerSendDisabledFill))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .help("Send (⏎)")
        }
    }

    /// Model and reasoning effort remain one control, but the catalog opens in a
    /// popover rather than a native menu so provider and model names are
    /// searchable. The popover also names the harness that supplied the catalog.
    private var modelThinkingMenu: some View {
        Button {
            isModelPickerPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: controller.model?.displayName ?? L10n.string("Model"))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(0)
                if let effort {
                    Text(verbatim: effort.localizedReasoningEffort)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                }
                HugeIcon(name: "arrow-down-01")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 1)
                    .fixedSize()
                    .layoutPriority(1)
            }
            .font(.system(size: layoutTier == .regular ? 13.5 : 12.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(minWidth: 0, alignment: .trailing)
        .layoutPriority(-1)
        .foregroundStyle(.secondary)
        .help("Model and reasoning effort used for new prompts")
        .popover(isPresented: $isModelPickerPresented, arrowEdge: .bottom) {
            ComposerModelPicker(
                controller: controller,
                state: state,
                onDismiss: { isModelPickerPresented = false }
            )
        }
    }

    /// The reasoning effort to draw beside the model, or `nil` when the model is
    /// not reasoning: an "off" level is not a second word to read, it is silence.
    private var effort: String? {
        guard let level = controller.thinkingLevel?.trimmingCharacters(in: .whitespaces),
              !level.isEmpty,
              level.lowercased() != "off"
        else { return nil }
        return level
    }

    // MARK: - Send

    private var isStreamingRun: Bool { controller.runtime.isBusy }

    private var canSend: Bool {
        let hasContent = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || attachments.contains { $0.imagePayload != nil || $0.kind == .text }
        return hasContent && controller.connection.isConnected && !isSending
    }

    private func send(delivery: PiSessionController.PromptDelivery = .automatic) {
        guard canSend else { return }
        let outgoing = text
        let outgoingAttachments = attachments
        isSending = true
        // Cleared now rather than once Pi answers, so the prompt leaves the box
        // the moment it appears in the transcript (a new chat's first prompt
        // visibly flies out of it). A failed send puts it back, unless the user
        // has started typing something else meanwhile.
        text = ""
        attachments = []
        previewingSnippetID = nil
        fileSearchTask?.cancel()
        fileMatches = []
        lastFileQuery = nil
        lastTriggerIdentity = nil
        dismissedTriggerSignature = nil
        suggestionIndex = 0
        completionPanel.hide()
        isCompletionPanelVisible = false
        Task {
            let delivered = await controller.send(text: outgoing, attachments: outgoingAttachments, delivery: delivery)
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
        suggestionIndex = 0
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
        let nextText = controller.drafts.text(for: key)
        loadedDraftKey = key

        fileSearchTask?.cancel()
        fileSearchTask = nil
        fileMatches = []
        lastFileQuery = nil
        lastTriggerIdentity = nil
        dismissedTriggerSignature = nil
        pendingReplacement = nil
        caretContext = nil
        suggestionIndex = 0
        previewingSnippetID = nil
        attachmentError = nil
        attachments = []
        applyInjectedComposerAttachments()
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
        attachmentError = nil
        var failures: [String] = []
        for url in urls {
            switch AttachmentLoader.load(url: url) {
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
            attachments.append(Attachment(
                kind: .image,
                fileName: fileName,
                mimeType: mimeType,
                byteSize: pngData.count,
                path: nil,
                imageData: pngData.base64EncodedString(),
                textContent: nil,
                error: nil
            ))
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
            let lowered = query.lowercased()
            let matches = controller.commands.filter { command in
                lowered.isEmpty
                    || command.name.lowercased().contains(lowered)
                    || command.description.lowercased().contains(lowered)
            }
            return matches.prefix(200).map(ComposerSuggestion.init(command:))
        case .file:
            return fileMatches.prefix(40).compactMap { node in
                ComposerSuggestion(node: node, root: controller.projectPath)
            }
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
        if identity != lastTriggerIdentity {
            lastTriggerIdentity = identity
            suggestionIndex = 0
        }
        refreshFileMatchesIfNeeded()
        updateCompletionPanel()
    }

    private func triggerIdentity(for trigger: ComposerActiveTrigger?) -> TriggerIdentity? {
        guard let trigger else { return nil }
        switch trigger {
        case .command(let query, let range):
            return TriggerIdentity(kind: .command, location: range.location, query: query)
        case .file(let query, let range):
            return TriggerIdentity(kind: .file, location: range.location, query: query)
        }
    }

    private func refreshFileMatchesIfNeeded() {
        let currentFileQuery: FileQueryKey?
        if let trigger = activeTrigger, case .file(let query, _) = trigger {
            currentFileQuery = FileQueryKey(projectPath: controller.projectPath, query: query)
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

        let root = fileQuery.projectPath
        let query = fileQuery.query
        fileSearchTask?.cancel()
        fileSearchTask = Task {
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            let matches = await Task.detached(priority: .userInitiated) {
                ProjectFileTree.search(root: root, query: query, limit: 60)
            }.value
            guard !Task.isCancelled else { return }
            fileMatches = matches
        }
    }

    private func updateCompletionPanel() {
        completionPanel.onDidHide = handleCompletionPanelAutoHide
        let currentSuggestions = visibleSuggestions
        guard controller.connection.isConnected,
              pendingReplacement == nil,
              !currentSuggestions.isEmpty,
              let caretContext else {
            completionPanel.hide()
            isCompletionPanelVisible = false
            return
        }

        let clampedIndex = min(max(suggestionIndex, 0), currentSuggestions.count - 1)
        if clampedIndex != suggestionIndex {
            suggestionIndex = clampedIndex
        }

        completionPanel.update(
            suggestions: currentSuggestions,
            selectedIndex: clampedIndex,
            caretScreenRect: caretContext.caretScreenRect,
            parentWindow: caretContext.window,
            onSelect: accept(suggestion:),
            onHover: { index in
                if suggestionIndex != index {
                    suggestionIndex = index
                }
            }
        )
        isCompletionPanelVisible = completionPanel.isVisible
    }

    private func accept(suggestion: ComposerSuggestion) {
        guard let trigger = activeTrigger else { return }
        let replaceRange: NSRange
        switch trigger {
        case .command(_, let range), .file(_, let range):
            replaceRange = range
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
        suggestionIndex = 0
        completionPanel.hide()
        isCompletionPanelVisible = false
    }

    private func acceptCurrentSuggestion() {
        guard isCompletionPanelVisible else { return }
        let list = visibleSuggestions
        guard !list.isEmpty else { return }
        accept(suggestion: list[min(suggestionIndex, list.count - 1)])
    }

    private func moveSuggestion(_ delta: Int) {
        guard isCompletionPanelVisible else { return }
        let count = visibleSuggestions.count
        guard count > 0 else { return }
        suggestionIndex = (suggestionIndex + delta + count) % count
    }

}

// MARK: - Suggestions list

struct ComposerSuggestion: Identifiable, Equatable {
    enum Kind: Equatable { case command, file }

    var id: String
    var kind: Kind
    var title: String
    var subtitle: String?
    var insertion: String
    var systemImage: String
    var filePath: String? = nil

    init(command: PiCommand) {
        id = "command-\(command.name)"
        kind = .command
        title = command.invocation
        subtitle = command.description.isEmpty ? command.sourceLabel : command.description
        insertion = command.invocation + " "
        systemImage = command.source == .skill ? "magic-wand-01" : "slash"
        filePath = nil
    }

    init?(node: FileNode, root: String) {
        guard !node.isDirectory else { return nil }
        let relative = ProjectFileTree.relativePath(of: node.path, from: root)
        id = "file-\(node.path)"
        kind = .file
        title = relative
        subtitle = node.byteSize > 0 ? ByteCountFormatter.string(fromByteCount: Int64(node.byteSize), countStyle: .file) : nil
        insertion = "@" + relative + " "
        systemImage = "note-01"
        filePath = node.path
    }
}

struct ComposerSuggestionList: View {
    var suggestions: [ComposerSuggestion]
    var selectedIndex: Int
    var drawsShadow: Bool = true
    var drawsBackground: Bool = true
    var onSelect: (ComposerSuggestion) -> Void
    var onHover: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                Button {
                    onSelect(suggestion)
                } label: {
                    HStack(spacing: 8) {
                        if let filePath = suggestion.filePath {
                            FileTypeIcon(path: filePath, size: 15)
                                .frame(width: 16)
                        } else {
                            HugeIcon(name: suggestion.systemImage)
                                .imageScale(.small)
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                        }
                        Text(suggestion.title)
                            .font(.callout.monospaced())
                            .lineLimit(1)
                        if let subtitle = suggestion.subtitle {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(index == selectedIndex ? Color.accentColor.opacity(0.14) : .clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .id(index)
                .onHover { hovering in
                    if hovering { onHover(index) }
                }
            }
        }
        .padding(.vertical, 4)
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
}

/// Applies macOS 27 interactive Liquid Glass to `composerBox` while falling back
/// to the high-contrast solid composer tokens when Reduce Transparency is on.
private struct ComposerGlassBoxChrome: ViewModifier {
    var isDropTargeted: Bool
    var reduceTransparency: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: ComposerMetrics.cornerRadius, style: .continuous)
        if reduceTransparency {
            content
                .background(AppTheme.composerFill, in: RoundedRectangle(cornerRadius: ComposerMetrics.cornerRadius, style: .continuous))
                .overlay {
                    if !isDropTargeted {
                        shape
                            .strokeBorder(
                                LinearGradient(
                                    stops: [
                                        .init(color: AppTheme.composerTopHighlight, location: 0),
                                        .init(color: AppTheme.composerTopHighlight.opacity(0.35), location: 0.12),
                                        .init(color: .clear, location: 0.32)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1
                            )
                            .allowsHitTesting(false)
                    }
                }
                .overlay(
                    shape.stroke(isDropTargeted ? Color.accentColor : AppTheme.composerStroke, lineWidth: isDropTargeted ? 2 : 1)
                )
                .shadow(color: AppTheme.composerShadow, radius: 10, y: 4)
        } else {
            content
                .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: ComposerMetrics.cornerRadius, style: .continuous))
                .overlay {
                    if isDropTargeted {
                        shape.stroke(Color.accentColor, lineWidth: 2)
                    }
                }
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
