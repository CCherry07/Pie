//
//  IOSComposerView.swift
//  PiCodeIOS
//
//  Desktop-matched double-bezel prompt composer for iOS / iPadOS:
//  porcelain/graphite inner writing card cradled inside a subtle matte bezel,
//  detached tucked tray for inline permission approvals / extension UI / queues,
//  inline attachment chips, model + 4-bar reasoning effort trigger, risk-tinted
//  permission mode pill, and obsidian/ivory circular send/stop anchor.
//

import PhotosUI
import PieCore
import SwiftUI
import UIKit

enum IOSComposerMetrics {
    static let cornerRadius: CGFloat = 22
    static let outerBezelInset: CGFloat = 4
    static let boxHorizontalPadding: CGFloat = 14
    static let boxBottomPadding: CGFloat = 10
    static let editorControlGap: CGFloat = 6
    static let attachmentGap: CGFloat = 8
    static let traySpacing: CGFloat = 8
    static let trayInset: CGFloat = 10
    static let controlRowHeight: CGFloat = 30
    static let maxContentWidth: CGFloat = 736
}

struct IOSPendingImageAttachment: Identifiable {
    let id = UUID()
    let fileName: String
    let data: Data
    let mimeType: String
    let previewImage: UIImage?

    var byteSize: Int64 { Int64(data.count) }
}

// MARK: - Double-Bezel Composer Chrome (Matched to Desktop ComposerGlassBoxChrome)

struct IOSComposerBoxChrome: ViewModifier {
    var isFocused: Bool
    var isStreaming: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: IOSComposerMetrics.cornerRadius, style: .continuous)
        let outerShape = RoundedRectangle(
            cornerRadius: IOSComposerMetrics.cornerRadius + IOSComposerMetrics.outerBezelInset,
            style: .continuous
        )

        content
            .background(IOSTheme.composerFill, in: shape)
            .overlay {
                shape
                    .strokeBorder(
                        LinearGradient(
                            stops: [
                                .init(color: IOSTheme.composerTopHighlight, location: 0),
                                .init(color: IOSTheme.composerTopHighlight.opacity(0.28), location: 0.14),
                                .init(color: .clear, location: 0.34),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
            .overlay {
                shape
                    .strokeBorder(
                        isFocused ? IOSTheme.composerFocusedStroke : IOSTheme.composerStroke,
                        lineWidth: isFocused ? 1 : 0.85
                    )
                    .allowsHitTesting(false)
            }
            .padding(IOSComposerMetrics.outerBezelInset)
            .background(
                isFocused ? IOSTheme.composerOuterCradleFocusedFill : IOSTheme.composerOuterCradleFill,
                in: outerShape
            )
            .overlay {
                outerShape
                    .strokeBorder(
                        isFocused ? IOSTheme.composerOuterCradleFocusedStroke : IOSTheme.composerOuterCradleStroke,
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
            }
            .shadow(color: IOSTheme.composerShadow.opacity(0.55), radius: 2, y: 1)
            .shadow(
                color: isFocused ? IOSTheme.composerFocusedShadow : IOSTheme.composerShadow,
                radius: isFocused ? 16 : 12,
                y: isFocused ? 5 : 4
            )
            .animation(.easeOut(duration: 0.18), value: isFocused)
            .animation(.easeOut(duration: 0.18), value: isStreaming)
    }
}

// MARK: - Composer View

struct IOSComposerView: View {
    @Bindable var sessionStore: RemoteSessionStore
    let models: [RemoteModelOption]
    var speechDictation: IOSSpeechDictationController
    var dictationTargetID: String
    var dictationLocale: IOSSpeechLocaleOption
    var dictationPreferOnDevice: Bool
    @Binding var draftText: String
    @Binding var selectedPhotoItems: [PhotosPickerItem]
    @Binding var pendingAttachments: [IOSPendingImageAttachment]
    var onSend: () -> Void
    var onSteer: (String) -> Void
    var onFollowUp: (String) -> Void
    var onPause: () -> Void
    var onResume: () -> Void
    var onAbandonRecovery: () -> Void
    var onAbort: () -> Void
    var onFocusChange: ((Bool) -> Void)? = nil

    @Environment(\.locale) private var locale
    @FocusState private var isEditorFocused: Bool
    @State private var extensionInputText = ""
    @State private var isModelPickerPresented = false
    @State private var isPermissionPickerPresented = false
    @State private var previewingAttachment: IOSPendingImageAttachment?
    @State private var expandedPermissionID: String?
    @State private var availableWidth: CGFloat = 390

    private var isCompactWidth: Bool { availableWidth < 370 }

    private var currentPermissionMode: IOSPermissionMode {
        IOSPermissionMode(wireValue: sessionStore.transcript.permissionMode)
    }

    private var activeEffort: String? {
        let trimmed = sessionStore.transcript.thinkingLevel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "off" else { return nil }
        return trimmed
    }

    private var shortModelName: String {
        guard let raw = sessionStore.transcript.modelLabel, !raw.isEmpty else {
            return IOSL10n.string("Model")
        }
        if let matched = models.first(where: { $0.id == raw }) {
            return matched.name
        }
        return raw.split(separator: "/").last.map(String.init) ?? raw
    }

    private var trimmedDraft: String {
        draftText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSend: Bool {
        sessionStore.canWriteSession
            && !sessionStore.isSending
            && (!trimmedDraft.isEmpty || !pendingAttachments.isEmpty)
    }

    private var canResumeFromPrimaryButton: Bool {
        !sessionStore.isSending
            && !sessionStore.transcript.isStreaming
            && sessionStore.canWriteSession
            && (sessionStore.transcript.isSuspended
                || sessionStore.transcript.canContinueStopped
                || sessionStore.transcript.pendingRecovery != nil)
    }

    private var showsRunResumeBanner: Bool {
        !sessionStore.isSending
            && !sessionStore.transcript.isStreaming
            && sessionStore.canWriteSession
            && sessionStore.transcript.pendingRecovery != nil
    }

    private var hasTrayContent: Bool {
        !sessionStore.transcript.pendingPermissions.isEmpty
            || !sessionStore.transcript.pendingExtensionUI.isEmpty
            || !sessionStore.transcript.steeringQueue.isEmpty
            || !sessionStore.transcript.followUpQueue.isEmpty
            || showsRunResumeBanner
            || sessionStore.transcript.profile == .background
    }

    private var placeholderText: String {
        if !sessionStore.canWriteSession {
            return IOSL10n.string("Observer mode (read-only)")
        }
        if sessionStore.transcript.isStreaming {
            return IOSL10n.string("Steer Pi, or queue a follow-up…")
        }
        if sessionStore.transcript.isSuspended {
            return IOSL10n.string("Paused — tap ▶ to resume, or type a new message…")
        }
        if isCompactWidth {
            return IOSL10n.string("Do anything")
        }
        return IOSL10n.string("Ask anything, @ to mention, / for actions")
    }

    var body: some View {
        let _ = locale
        VStack(spacing: IOSComposerMetrics.traySpacing) {
            if hasTrayContent {
                tuckedTray
                    .padding(.horizontal, IOSComposerMetrics.trayInset)
            }

            composerBox
        }
        .onChange(of: isEditorFocused) { _, focused in
            onFocusChange?(focused)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            if width.isFinite, width > 0, abs(width - availableWidth) > 4 {
                availableWidth = width
            }
        }
        .sheet(isPresented: $isModelPickerPresented) {
            IOSModelReasoningSheet(
                sessionStore: sessionStore,
                models: models
            )
            .environment(\.locale, locale)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $isPermissionPickerPresented) {
            IOSPermissionModeSheet(
                selectedMode: currentPermissionMode,
                onSelect: { mode in
                    isPermissionPickerPresented = false
                    Task { await sessionStore.setPermissionMode(mode.rawValue) }
                }
            )
            .environment(\.locale, locale)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $previewingAttachment) { item in
            IOSAttachmentPreviewSheet(
                attachment: item,
                onRemove: {
                    pendingAttachments.removeAll { $0.id == item.id }
                    previewingAttachment = nil
                }
            )
            .environment(\.locale, locale)
        }
    }

    // MARK: - Composer Box

    private var composerBox: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Place the tap-to-focus hit target in `.background` (strictly sized to the
            // editor frame, never greedily expanding like a ZStack Color.clear child) so it
            // catches taps in the breathing space around TextField without wrapping TextField
            // in a parent gesture recognizer that steals the first tap.
            TextField(
                "",
                text: $draftText,
                prompt: Text(verbatim: placeholderText).foregroundStyle(IOSTheme.tertiaryForeground),
                axis: .vertical
            )
            .font(.system(size: 15))
            .foregroundStyle(IOSTheme.foreground)
            .lineLimit(1...7)
            .focused($isEditorFocused)
            .disabled(!sessionStore.canWriteSession)
            .padding(.top, 13)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .topLeading)
            .background {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if sessionStore.canWriteSession {
                            isEditorFocused = true
                        }
                    }
            }

            if let dictationError = speechDictation.lastError {
                dictationErrorStrip(
                    message: dictationError,
                    canOpenSettings: speechDictation.lastErrorCanOpenSettings
                )
                .padding(.top, 6)
            }

            if !pendingAttachments.isEmpty {
                attachmentRow
                    .padding(.top, IOSComposerMetrics.attachmentGap)
            }

            controlRow
                .padding(.top, IOSComposerMetrics.editorControlGap)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, IOSComposerMetrics.boxHorizontalPadding)
        .padding(.bottom, IOSComposerMetrics.boxBottomPadding)
        .modifier(
            IOSComposerBoxChrome(
                isFocused: isEditorFocused,
                isStreaming: sessionStore.transcript.isStreaming
            )
        )
    }

    // MARK: - Inline Dictation Error Strip

    private func dictationErrorStrip(message: String, canOpenSettings: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "mic.slash.fill")
                .font(.system(size: 12))
                .foregroundStyle(IOSTheme.errorForeground)

            Text(verbatim: message)
                .font(.caption)
                .foregroundStyle(IOSTheme.errorForeground)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            if canOpenSettings, let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                Button(IOSL10n.string("Open Settings")) {
                    UIApplication.shared.open(settingsURL)
                }
                .font(.caption2.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            Button {
                speechDictation.clearError()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(IOSTheme.tertiaryForeground)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            IOSTheme.errorBackground,
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
    }

    // MARK: - Attachment Strip (Matched to Desktop ComposerView.attachmentChip)

    private var attachmentRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(pendingAttachments) { item in
                    HStack(spacing: 6) {
                        Button {
                            previewingAttachment = item
                        } label: {
                            HStack(spacing: 6) {
                                Group {
                                    if let uiImage = item.previewImage {
                                        Image(uiImage: uiImage)
                                            .resizable()
                                            .scaledToFill()
                                    } else {
                                        Image(systemName: "photo")
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: 26, height: 26)
                                .background(IOSTheme.popoverControlFill)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .strokeBorder(IOSTheme.cardStroke.opacity(0.7), lineWidth: 0.5)
                                }

                                VStack(alignment: .leading, spacing: 0) {
                                    Text(verbatim: item.fileName)
                                        .font(.caption)
                                        .foregroundStyle(IOSTheme.foreground)
                                        .lineLimit(1)
                                    Text(verbatim: IOSL10n.byteSize(item.byteSize))
                                        .font(.caption2)
                                        .foregroundStyle(IOSTheme.tertiaryForeground)
                                }
                            }
                        }
                        .buttonStyle(.plain)

                        Button {
                            pendingAttachments.removeAll { $0.id == item.id }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(IOSTheme.tertiaryForeground)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(IOSL10n.string("Remove \(item.fileName)"))
                    }
                    .padding(.leading, 5)
                    .padding(.trailing, 8)
                    .padding(.vertical, 4)
                    .background(
                        IOSTheme.composerControlFill,
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(IOSTheme.composerControlStroke, lineWidth: 0.5)
                    )
                }
            }
        }
    }

    // MARK: - Control Row (Matched to Desktop ComposerView.controlRow)

    private var controlRow: some View {
        let canWrite = sessionStore.canWriteSession
        return HStack(spacing: isCompactWidth ? 3 : 5) {
            PhotosPicker(selection: $selectedPhotoItems, maxSelectionCount: 4, matching: .images) {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(
                        canWrite
                            ? IOSTheme.composerControlIcon
                            : IOSTheme.composerSendDisabledForeground
                    )
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.clear))
                    .contentShape(Circle())
            }
            .disabled(!canWrite)
            .accessibilityLabel("Attach images")
            .fixedSize()

            IOSComposerModelTrigger(
                modelName: shortModelName,
                effortRaw: activeEffort,
                effortLabel: activeEffort?.iosLocalizedReasoningEffort,
                isCompact: isCompactWidth,
                isPresented: isModelPickerPresented,
                onToggle: {
                    isEditorFocused = false
                    isModelPickerPresented = true
                }
            )
            .frame(minWidth: 0, alignment: .leading)
            .layoutPriority(-1)

            Spacer(minLength: 6)

            HStack(spacing: isCompactWidth ? 4 : 6) {
                IOSPermissionModePill(
                    mode: currentPermissionMode,
                    pendingCount: sessionStore.transcript.pendingPermissions.count,
                    isInteractive: sessionStore.canChangePermissionMode,
                    isPresented: isPermissionPickerPresented,
                    onToggle: {
                        isEditorFocused = false
                        isPermissionPickerPresented = true
                    }
                )
                .fixedSize()

                if sessionStore.transcript.isStreaming && !trimmedDraft.isEmpty && sessionStore.canWriteSession {
                    Menu {
                        Button {
                            let text = draftText
                            draftText = ""
                            onSteer(text)
                        } label: {
                            Label("Steer Now", systemImage: "arrow.up.right")
                        }

                        Button {
                            let text = draftText
                            draftText = ""
                            onFollowUp(text)
                        } label: {
                            Label("Queue Follow-Up", systemImage: "text.append")
                        }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(IOSTheme.composerControlFill)
                                .overlay(
                                    Circle()
                                        .strokeBorder(IOSTheme.composerControlStroke, lineWidth: 0.65)
                                )
                            Image(systemName: "arrow.up")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(IOSTheme.composerControlText)
                        }
                        .frame(width: 30, height: 30)
                    }
                    .accessibilityLabel("Steer or Queue Follow-Up")
                    .fixedSize()
                }

                IOSDictationMicButton(
                    targetID: dictationTargetID,
                    controller: speechDictation,
                    isEnabled: sessionStore.canWriteSession,
                    onToggle: {
                        speechDictation.toggle(
                            targetID: dictationTargetID,
                            currentText: draftText,
                            localeOption: dictationLocale,
                            appLocale: locale,
                            preferOnDevice: dictationPreferOnDevice,
                            onTextUpdate: { updated in
                                draftText = updated
                            }
                        )
                    }
                )
                .fixedSize()

                IOSComposerPrimaryActionButton(
                    isStreaming: sessionStore.transcript.isStreaming || sessionStore.isSending,
                    canPause: (sessionStore.transcript.isStreaming || sessionStore.isSending)
                        && sessionStore.transcript.supportsSuspend
                        && !sessionStore.transcript.isSuspending
                        && sessionStore.canWriteSession,
                    isSuspending: sessionStore.transcript.isSuspending,
                    canSend: canSend,
                    canResume: canResumeFromPrimaryButton,
                    onPause: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onPause()
                    },
                    onStop: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        onAbort()
                    },
                    onResume: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        onResume()
                    },
                    onSend: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onSend()
                    }
                )
                .fixedSize()
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .frame(height: IOSComposerMetrics.controlRowHeight)
    }

    // MARK: - Detached Tucked Tray (Matched to Desktop SessionView.trayContent)

    private var tuckedTray: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let permission = sessionStore.transcript.pendingPermissions.first {
                inlinePermissionCard(
                    permission,
                    totalPending: sessionStore.transcript.pendingPermissions.count
                )
            } else if let extUI = sessionStore.transcript.pendingExtensionUI.first {
                inlineExtensionUICard(extUI)
            }

            if sessionStore.transcript.profile == .background {
                if !sessionStore.transcript.pendingPermissions.isEmpty
                    || !sessionStore.transcript.pendingExtensionUI.isEmpty {
                    Divider().opacity(0.5)
                }
                backgroundTakeoverRow
            }

            if showsRunResumeBanner {
                if !sessionStore.transcript.pendingPermissions.isEmpty
                    || !sessionStore.transcript.pendingExtensionUI.isEmpty
                    || sessionStore.transcript.profile == .background {
                    Divider().opacity(0.5)
                }
                runResumeBannerRow
            }

            let queuedCount = sessionStore.transcript.steeringQueue.count + sessionStore.transcript.followUpQueue.count
            if queuedCount > 0 {
                if !sessionStore.transcript.pendingPermissions.isEmpty
                    || !sessionStore.transcript.pendingExtensionUI.isEmpty
                    || sessionStore.transcript.profile == .background
                    || showsRunResumeBanner {
                    Divider().opacity(0.5)
                }
                queuedPromptsStrip
            }
        }
        .background(
            IOSTheme.composerContextFill,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(IOSTheme.cardStroke.opacity(0.85), lineWidth: 0.75)
        )
    }

    private func inlinePermissionCard(_ prompt: RemotePermissionPrompt, totalPending: Int) -> some View {
        let riskColor = permissionRiskColor(prompt.risk)
        let isExpanded = expandedPermissionID == prompt.id

        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: prompt.risk.lowercased() == "high" ? "exclamationmark.triangle.fill" : "exclamationmark.shield.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(riskColor)

                Text(
                    prompt.isSubagent
                        ? IOSL10n.string("Subagent permission request")
                        : IOSL10n.string("Tool permission request")
                )
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(IOSTheme.foreground)
                .lineLimit(1)

                Text(verbatim: prompt.toolName)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(IOSTheme.foreground)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(IOSTheme.sidebarRowHighlight, in: Capsule())
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(verbatim: IOSL10n.riskLabel(prompt.risk))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(riskColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(riskColor.opacity(0.14), in: Capsule())

                if totalPending > 1 {
                    Text(IOSL10n.string("1 of \(totalPending)"))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(IOSTheme.secondaryForeground)
                }
            }

            Text(verbatim: prompt.summary)
                .font(.system(size: 13))
                .foregroundStyle(IOSTheme.foreground)
                .fixedSize(horizontal: false, vertical: true)

            if let detail = prompt.primaryDetail, detail != prompt.summary {
                Text(verbatim: detail)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(IOSTheme.secondaryForeground)
                    .lineLimit(isExpanded ? 12 : 3)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(IOSTheme.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(IOSTheme.cardStroke.opacity(0.8), lineWidth: 0.75)
                    )
                    .textSelection(.enabled)
            }

            if isExpanded, let args = prompt.formattedArgs {
                ScrollView {
                    Text(verbatim: args)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(IOSTheme.secondaryForeground)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 110)
                .padding(8)
                .background(IOSTheme.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(IOSTheme.cardStroke.opacity(0.8), lineWidth: 0.75)
                )
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        Task { await sessionStore.respondToPermission(id: prompt.id, decision: .allowOnce) }
                    } label: {
                        Text("Allow Once")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(IOSTheme.composerSendActiveForeground)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(IOSTheme.composerSendActiveFill, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task { await sessionStore.respondToPermission(id: prompt.id, decision: .allowSession) }
                    } label: {
                        Text("Allow for Session")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(IOSTheme.composerControlText)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(IOSTheme.composerControlFill, in: Capsule())
                            .overlay(Capsule().strokeBorder(IOSTheme.composerControlStroke, lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)

                    if let rule = prompt.suggestedRule {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            Task { await sessionStore.respondToPermission(id: prompt.id, decision: .allowAlways(rule: rule)) }
                        } label: {
                            Text("Allow Always")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(IOSTheme.composerControlText)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(IOSTheme.composerControlFill, in: Capsule())
                                .overlay(Capsule().strokeBorder(IOSTheme.composerControlStroke, lineWidth: 0.6))
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task {
                            await sessionStore.respondToPermission(
                                id: prompt.id,
                                decision: .reject(reason: "Denied from iOS")
                            )
                        }
                    } label: {
                        Text("Deny")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(IOSTheme.errorForeground)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(IOSTheme.errorBackground, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    if prompt.formattedArgs != nil {
                        Button {
                            withAnimation(.easeOut(duration: 0.16)) {
                                expandedPermissionID = isExpanded ? nil : prompt.id
                            }
                        } label: {
                            Text(isExpanded ? IOSL10n.string("Hide Details") : IOSL10n.string("Details"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(IOSTheme.secondaryForeground)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(IOSTheme.composerFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(riskColor.opacity(0.45), lineWidth: 1)
        )
        .padding(6)
    }

    private func inlineExtensionUICard(_ prompt: RemoteExtensionUIPrompt) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: prompt.title == "Action Required" ? IOSL10n.string("Action Required") : prompt.title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(IOSTheme.foreground)

            if let message = prompt.message, !message.isEmpty {
                Text(verbatim: message)
                    .font(.footnote)
                    .foregroundStyle(IOSTheme.secondaryForeground)
            }

            switch prompt.method {
            case "confirm":
                HStack(spacing: 8) {
                    Button {
                        Task { await sessionStore.respondToExtensionUI(id: prompt.id, confirmed: true) }
                    } label: {
                        Text("Confirm")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(IOSTheme.composerSendActiveForeground)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(IOSTheme.composerSendActiveFill, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        Task { await sessionStore.respondToExtensionUI(id: prompt.id, cancelled: true) }
                    } label: {
                        Text("Cancel")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(IOSTheme.composerControlText)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(IOSTheme.composerControlFill, in: Capsule())
                            .overlay(Capsule().strokeBorder(IOSTheme.composerControlStroke, lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                }

            case "select":
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(prompt.options, id: \.self) { option in
                            Button {
                                Task { await sessionStore.respondToExtensionUI(id: prompt.id, value: option) }
                            } label: {
                                Text(verbatim: option)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(IOSTheme.composerControlText)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(IOSTheme.composerControlFill, in: Capsule())
                                    .overlay(Capsule().strokeBorder(IOSTheme.composerControlStroke, lineWidth: 0.6))
                            }
                            .buttonStyle(.plain)
                        }
                        Button {
                            Task { await sessionStore.respondToExtensionUI(id: prompt.id, cancelled: true) }
                        } label: {
                            Text("Cancel")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(IOSTheme.errorForeground)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(IOSTheme.errorBackground, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }

            default:
                HStack(spacing: 8) {
                    TextField(
                        "",
                        text: $extensionInputText,
                        prompt: Text(verbatim: prompt.placeholder ?? IOSL10n.string("Enter response…"))
                    )
                    .font(.system(size: 13.5))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(IOSTheme.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(IOSTheme.cardStroke, lineWidth: 0.75)
                    )

                    Button {
                        let val = extensionInputText
                        extensionInputText = ""
                        Task { await sessionStore.respondToExtensionUI(id: prompt.id, value: val) }
                    } label: {
                        Text("Submit")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(IOSTheme.composerSendActiveForeground)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(IOSTheme.composerSendActiveFill, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        extensionInputText = ""
                        Task { await sessionStore.respondToExtensionUI(id: prompt.id, cancelled: true) }
                    } label: {
                        Text("Cancel")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(IOSTheme.secondaryForeground)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
    }

    private var runResumeBannerRow: some View {
        let recovery = sessionStore.transcript.pendingRecovery
        let isPaused = sessionStore.transcript.isSuspended
        let iconName = recovery != nil ? "exclamationmark.triangle.fill" : (isPaused ? "pause.circle.fill" : "play.circle.fill")
        let tint: Color = (recovery != nil || isPaused) ? .orange : IOSTheme.accent
        let title: String = {
            if recovery != nil {
                return IOSL10n.string("Run interrupted")
            }
            if isPaused {
                return IOSL10n.string("Paused")
            }
            return IOSL10n.string("Stopped before finishing")
        }()
        let subtitle: String? = {
            if let recovery {
                return recovery.summaryText
            }
            if isPaused {
                return sessionStore.transcript.suspendReason?.summary
            }
            return nil
        }()
        let actionLabel = (recovery != nil || isPaused) ? IOSL10n.string("Resume") : IOSL10n.string("Continue")

        return HStack(spacing: 10) {
            Image(systemName: iconName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(IOSTheme.foreground)
                if let subtitle, !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.caption2)
                        .foregroundStyle(IOSTheme.secondaryForeground)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            if recovery != nil {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onAbandonRecovery()
                } label: {
                    Text("Discard")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(IOSTheme.secondaryForeground)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(IOSTheme.composerControlFill, in: Capsule())
                        .overlay(Capsule().strokeBorder(IOSTheme.composerControlStroke, lineWidth: 0.6))
                }
                .buttonStyle(.plain)
            }

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                onResume()
            } label: {
                Text(verbatim: actionLabel)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(IOSTheme.composerSendActiveForeground)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(IOSTheme.composerSendActiveFill, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
    }

    private var backgroundTakeoverRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(IOSTheme.toolSubagent)

            VStack(alignment: .leading, spacing: 1) {
                Text("Background Daemon Session")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(IOSTheme.foreground)
                Text("Take over to switch into full interactive RPC control.")
                    .font(.caption2)
                    .foregroundStyle(IOSTheme.secondaryForeground)
            }

            Spacer(minLength: 6)

            Button {
                Task { await sessionStore.takeoverBackgroundSession() }
            } label: {
                Text("Take Over")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(IOSTheme.composerSendActiveForeground)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(IOSTheme.composerSendActiveFill, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
    }

    private var queuedPromptsStrip: some View {
        let items: [(text: String, caption: String)] =
            sessionStore.transcript.steeringQueue.map { ($0, IOSL10n.string("steers this turn")) }
            + sessionStore.transcript.followUpQueue.map { ($0, IOSL10n.string("runs after this turn")) }

        return VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, entry in
                if index > 0 {
                    Divider().opacity(0.4).padding(.leading, 22)
                }
                HStack(alignment: .top, spacing: 8) {
                    Text(verbatim: "\(index + 1)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(IOSTheme.tertiaryForeground)
                        .frame(width: 14, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: entry.text)
                            .font(.system(size: 13))
                            .foregroundStyle(IOSTheme.foreground)
                            .lineLimit(2)
                        Text(verbatim: entry.caption)
                            .font(.caption2)
                            .foregroundStyle(IOSTheme.tertiaryForeground)
                    }
                }
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
    }

    private func permissionRiskColor(_ risk: String) -> Color {
        switch risk.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "high": return IOSTheme.composerPermissionBypassTint
        case "low": return IOSTheme.composerPermissionAskTint
        default: return IOSTheme.composerPermissionAutoTint
        }
    }
}

// MARK: - Model & Reasoning Trigger (Matched to Desktop ComposerModelPickerTrigger)

private struct IOSComposerModelTrigger: View {
    var modelName: String
    var effortRaw: String?
    var effortLabel: String?
    var isCompact: Bool
    var isPresented: Bool
    var onToggle: () -> Void

    private var effortStyle: IOSReasoningEffortVisualStyle {
        IOSReasoningEffortVisualStyle.resolve(for: effortRaw)
    }

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: isCompact ? 4 : 5) {
                if !isCompact {
                    Image(systemName: "cpu")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(
                            effortStyle.isPeak
                                ? AnyShapeStyle(effortStyle.gradient)
                                : (effortStyle.isActive
                                    ? AnyShapeStyle(effortStyle.primaryTint)
                                    : AnyShapeStyle(isPresented ? IOSTheme.composerControlText : IOSTheme.composerControlIcon))
                        )
                        .fixedSize()
                }

                Text(verbatim: modelName)
                    .font(.system(size: isCompact ? 12.5 : 13, weight: .medium))
                    .foregroundStyle(IOSTheme.composerControlText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: isCompact ? 68 : 88, alignment: .leading)
                    .layoutPriority(0)

                if let effortLabel, !effortLabel.isEmpty {
                    IOSReasoningEffortBadge(
                        rawLevel: effortRaw,
                        label: effortLabel,
                        showBars: !isCompact,
                        isActive: isPresented,
                        size: .compact
                    )
                    .layoutPriority(1)
                }

                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(isPresented ? IOSTheme.composerControlText : IOSTheme.composerControlIconMuted)
                    .rotationEffect(.degrees(isPresented ? 180 : 0))
                    .fixedSize()
                    .layoutPriority(1)
            }
            .padding(.horizontal, isCompact ? 4 : 6)
            .frame(height: 30)
            .background(
                Capsule()
                    .fill(isPresented ? IOSTheme.composerGhostHoverFill : Color.clear)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(IOSL10n.string("Model and reasoning effort"))
    }
}

// MARK: - Risk-Tinted Permission Pill (Matched to Desktop ComposerPermissionControl)

private struct IOSPermissionModePill: View {
    var mode: IOSPermissionMode
    var pendingCount: Int
    var isInteractive: Bool
    var isPresented: Bool
    var onToggle: () -> Void

    var body: some View {
        let tint = mode.tint
        let topAlpha: Double = isPresented ? 0.44 : (mode == .bypass ? 0.24 : 0.18)
        let bottomAlpha: Double = isPresented ? 0.32 : (mode == .bypass ? 0.16 : 0.12)

        Button(action: onToggle) {
            HStack(spacing: 4) {
                Image(systemName: mode.symbolName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(tint)
                if pendingCount > 0 {
                    Text(verbatim: "\(pendingCount)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.orange))
                }
            }
            .padding(.horizontal, pendingCount > 0 ? 7 : 0)
            .frame(minWidth: 30, minHeight: 30)
            .frame(height: 30)
            .background(
                Capsule()
                    .fill(tint.opacity(isPresented ? 0.15 : 0.085))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [tint.opacity(topAlpha), tint.opacity(bottomAlpha)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: isPresented ? 0.9 : 0.65
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!isInteractive)
        .opacity(isInteractive ? 1.0 : 0.65)
        .accessibilityLabel(IOSL10n.string("Permission mode: \(mode.title)"))
    }
}

// MARK: - Native Dictation Mic Button (Matched to Desktop DictationMicButton)

private struct IOSDictationMicButton: View {
    let targetID: String
    var controller: IOSSpeechDictationController
    let isEnabled: Bool
    let onToggle: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isListening: Bool { controller.isListening(for: targetID) }
    private var isRequesting: Bool { controller.isRequesting(for: targetID) }

    private var activeGradient: LinearGradient {
        LinearGradient(
            colors: colorScheme == .dark
                ? [Color(red: 1.0, green: 0.33, blue: 0.29), Color(red: 0.86, green: 0.16, blue: 0.22)]
                : [Color(red: 1.0, green: 0.30, blue: 0.27), Color(red: 0.89, green: 0.17, blue: 0.23)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: isListening ? .medium : .light).impactOccurred()
            onToggle()
        } label: {
            if isListening {
                listeningPill
            } else if isRequesting {
                ZStack {
                    Circle()
                        .fill(IOSTheme.composerControlFill)
                    ProgressView()
                        .controlSize(.mini)
                }
                .frame(width: 30, height: 30)
            } else {
                Image(systemName: "mic")
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(
                        isEnabled
                            ? IOSTheme.composerControlIcon
                            : IOSTheme.composerSendDisabledForeground
                    )
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled && !isListening)
        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.82), value: isListening)
        .accessibilityLabel(
            isListening
                ? IOSL10n.string("Stop voice input")
                : IOSL10n.string("Start voice input")
        )
    }

    private var listeningPill: some View {
        HStack(spacing: 5) {
            waveformBars
            Image(systemName: "stop.fill")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background(activeGradient, in: Capsule())
        .shadow(
            color: Color(red: 0.95, green: 0.22, blue: 0.27).opacity(colorScheme == .dark ? 0.34 : 0.22),
            radius: 7,
            y: 2
        )
    }

    private var waveformBars: some View {
        let level = CGFloat(max(0.12, min(1.0, controller.audioLevel)))
        let heights: [CGFloat] = [
            max(4, 5 + level * 7),
            max(5, 7 + level * 10),
            max(4, 5 + level * 6.5),
        ]
        return HStack(spacing: 2) {
            ForEach(0..<3, id: \.self) { idx in
                Capsule()
                    .fill(Color.white.opacity(0.95))
                    .frame(width: 2.2, height: heights[idx])
            }
        }
        .frame(height: 17)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: controller.audioLevel)
    }
}

// MARK: - Primary Send / Pause / Stop / Resume Anchor Button (Matched to Desktop ComposerPrimaryActionButton)

private struct IOSComposerPrimaryActionButton: View {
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
    var onPause: () -> Void
    var onStop: () -> Void
    var onResume: () -> Void
    var onSend: () -> Void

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

    private var accessibilityTitle: String {
        switch mode {
        case .pause: return IOSL10n.string("Pause after current step")
        case .stop(draining: true): return IOSL10n.string("Stop immediately")
        case .stop(draining: false): return IOSL10n.string("Stop")
        case .resume: return IOSL10n.string("Resume")
        case .send, .disabled: return IOSL10n.string("Send")
        }
    }

    @ViewBuilder
    private var iconGlyph: some View {
        switch mode {
        case .pause:
            Image(systemName: "pause.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary)
        case .stop(let draining):
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(draining ? Color.red : Color.primary)
                .frame(width: 9.5, height: 9.5)
        case .resume:
            Image(systemName: "play.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.primary)
                .offset(x: 1)
        case .send:
            Image(systemName: "arrow.up")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.primary)
        case .disabled:
            Image(systemName: "arrow.up")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(IOSTheme.composerSendDisabledForeground)
        }
    }

    var body: some View {
        Button {
            switch mode {
            case .pause: onPause()
            case .stop: onStop()
            case .resume: onResume()
            case .send: onSend()
            case .disabled: break
            }
        } label: {
            buttonSurface
                .opacity(isEnabled ? 1.0 : 0.65)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .animation(.spring(response: 0.24, dampingFraction: 0.78), value: mode)
        .accessibilityLabel(accessibilityTitle)
    }

    @ViewBuilder
    private var buttonSurface: some View {
        if #available(iOS 26.0, *) {
            let glass = isEnabled ? Glass.regular.interactive() : Glass.regular
            ZStack { iconGlyph }
                .frame(width: 30, height: 30)
                .glassEffect(glass, in: Circle())
        } else {
            let fill: Color = {
                switch mode {
                case .stop(draining: true): return Color.orange.opacity(0.18)
                case .disabled: return IOSTheme.composerSendDisabledFill
                default: return IOSTheme.composerControlFill
                }
            }()
            let stroke: Color = {
                if case .stop(draining: true) = mode { return Color.orange.opacity(0.55) }
                return isEnabled ? IOSTheme.composerControlHoverStroke : IOSTheme.composerControlStroke
            }()
            ZStack {
                Circle()
                    .fill(fill)
                    .overlay(Circle().strokeBorder(stroke, lineWidth: 0.75))
                iconGlyph
            }
            .frame(width: 30, height: 30)
        }
    }
}

// MARK: - Model & Reasoning Picker Sheet (Matched to Desktop ComposerModelPicker + ReasoningSlider)

struct IOSModelReasoningSheet: View {
    @Bindable var sessionStore: RemoteSessionStore
    let models: [RemoteModelOption]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    @State private var searchQuery = ""
    @State private var selectedProvider: String?
    @State private var sliderIndex: Int = 0
    @State private var isSliding = false

    private let thinkingLevels = ["off", "minimal", "low", "medium", "high", "xhigh"]

    private var providers: [String] {
        Array(Set(models.map(\.provider))).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

    private var filteredModels: [RemoteModelOption] {
        let scoped = selectedProvider.map { p in models.filter { $0.provider == p } } ?? models
        let words = searchQuery.split(whereSeparator: \.isWhitespace)
        let sorted = scoped.sorted {
            if $0.provider != $1.provider {
                return $0.provider.localizedCaseInsensitiveCompare($1.provider) == .orderedAscending
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        guard !words.isEmpty else { return sorted }
        return sorted.filter { option in
            let haystack = "\(option.id) \(option.name)"
            return words.allSatisfy { haystack.localizedCaseInsensitiveContains($0) }
        }
    }

    private var modelGroups: [(provider: String, items: [RemoteModelOption])] {
        let grouped = Dictionary(grouping: filteredModels, by: \.provider)
        return grouped.keys
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { (provider: $0, items: grouped[$0] ?? []) }
    }

    private var activeLevel: String {
        thinkingLevels.indices.contains(sliderIndex) ? thinkingLevels[sliderIndex] : sessionStore.transcript.thinkingLevel
    }

    private var effortStyle: IOSReasoningEffortVisualStyle {
        IOSReasoningEffortVisualStyle.resolve(for: activeLevel)
    }

    var body: some View {
        let _ = locale
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    reasoningCard

                    if !models.isEmpty {
                        modelSelectionSection
                    }
                }
                .padding(16)
            }
            .background(IOSTheme.background)
            .navigationTitle("Model & Reasoning")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                syncSliderFromStore()
            }
            .onChange(of: sessionStore.transcript.thinkingLevel) { _, _ in
                if !isSliding {
                    syncSliderFromStore()
                }
            }
        }
    }

    private var reasoningCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "lightbulb.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(
                        effortStyle.isPeak
                            ? AnyShapeStyle(effortStyle.gradient)
                            : (effortStyle.isActive ? AnyShapeStyle(effortStyle.primaryTint) : AnyShapeStyle(.secondary))
                    )
                    .frame(width: 28, height: 28)
                    .background(
                        Circle()
                            .fill(
                                effortStyle.isActive
                                    ? effortStyle.primaryTint.opacity(0.14)
                                    : IOSTheme.popoverControlFill
                            )
                    )

                Text("Reasoning effort")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(IOSTheme.foreground)

                Spacer(minLength: 8)

                IOSReasoningEffortBadge(
                    rawLevel: activeLevel,
                    label: activeLevel.iosLocalizedReasoningEffort,
                    showBars: true,
                    isActive: true,
                    size: .regular
                )
            }

            Slider(
                value: Binding(
                    get: { Double(sliderIndex) },
                    set: { newValue in
                        let next = min(max(Int(newValue.rounded()), 0), thinkingLevels.count - 1)
                        if next != sliderIndex {
                            sliderIndex = next
                            UISelectionFeedbackGenerator().selectionChanged()
                            if !isSliding {
                                commitThinkingLevel(at: next)
                            }
                        }
                    }
                ),
                in: 0...Double(thinkingLevels.count - 1),
                step: 1,
                onEditingChanged: { editing in
                    isSliding = editing
                    if !editing {
                        commitThinkingLevel(at: sliderIndex)
                    }
                }
            )
            .tint(effortStyle.isActive ? effortStyle.primaryTint : IOSTheme.accent)

            HStack(spacing: 4) {
                ForEach(Array(thinkingLevels.enumerated()), id: \.offset) { idx, level in
                    let isSelected = idx == sliderIndex
                    let tickStyle = IOSReasoningEffortVisualStyle.resolve(for: level)
                    Button {
                        sliderIndex = idx
                        UISelectionFeedbackGenerator().selectionChanged()
                        commitThinkingLevel(at: idx)
                    } label: {
                        Text(verbatim: level.iosLocalizedReasoningEffort)
                            .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(
                                isSelected
                                    ? (tickStyle.isActive ? tickStyle.primaryTint : IOSTheme.foreground)
                                    : IOSTheme.secondaryForeground
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(IOSTheme.popoverCardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(IOSTheme.popoverCardStroke, lineWidth: 0.75)
        )
    }

    private var modelSelectionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Search capsule (matched to Desktop ComposerModelPicker.searchCapsule)
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                TextField("Search models", text: $searchQuery)
                    .font(.system(size: 14))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Capsule(style: .continuous).fill(IOSTheme.popoverControlFill))
            .overlay(Capsule(style: .continuous).strokeBorder(IOSTheme.popoverCardStroke, lineWidth: 0.6))

            if providers.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        providerChip(title: IOSL10n.string("All"), isSelected: selectedProvider == nil) {
                            selectedProvider = nil
                        }
                        ForEach(providers, id: \.self) { provider in
                            providerChip(
                                title: provider.iosPickerCapitalized,
                                isSelected: selectedProvider == provider
                            ) {
                                selectedProvider = (selectedProvider == provider) ? nil : provider
                            }
                        }
                    }
                }
            }

            if filteredModels.isEmpty {
                ContentUnavailableView(
                    searchQuery.isEmpty ? IOSL10n.string("No models available") : IOSL10n.string("No matching models"),
                    systemImage: "magnifyingglass"
                )
                .padding(.vertical, 24)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    let showHeaders = modelGroups.count > 1
                    ForEach(modelGroups, id: \.provider) { group in
                        if showHeaders {
                            Text(verbatim: group.provider.iosPickerCapitalized)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(IOSTheme.secondaryForeground)
                                .padding(.horizontal, 12)
                                .padding(.top, group.provider == modelGroups.first?.provider ? 8 : 14)
                                .padding(.bottom, 4)
                        }

                        ForEach(group.items) { option in
                            let isSelected = sessionStore.transcript.modelLabel == option.id
                            Button {
                                UISelectionFeedbackGenerator().selectionChanged()
                                Task {
                                    await sessionStore.setModel(provider: option.provider, modelID: option.modelID)
                                    dismiss()
                                }
                            } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(IOSTheme.accent)
                                        .opacity(isSelected ? 1 : 0)
                                        .frame(width: 14)

                                    VStack(alignment: .leading, spacing: 1.5) {
                                        Text(verbatim: option.name)
                                            .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                                            .foregroundStyle(IOSTheme.foreground)
                                            .lineLimit(1)
                                        if option.name != option.modelID {
                                            Text(verbatim: option.modelID)
                                                .font(.system(size: 11.5, design: .monospaced))
                                                .foregroundStyle(IOSTheme.secondaryForeground)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                    }

                                    Spacer(minLength: 4)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 9)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(isSelected ? IOSTheme.accentSoft : Color.clear)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(5)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(IOSTheme.popoverCardFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(IOSTheme.popoverCardStroke, lineWidth: 0.75)
                )
            }
        }
    }

    private func providerChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? IOSTheme.composerSendActiveForeground : IOSTheme.secondaryForeground)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    Capsule(style: .continuous)
                        .fill(isSelected ? IOSTheme.composerSendActiveFill : IOSTheme.popoverControlFill)
                )
        }
        .buttonStyle(.plain)
    }

    private func syncSliderFromStore() {
        let normalized = sessionStore.transcript.thinkingLevel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        sliderIndex = thinkingLevels.firstIndex(of: normalized) ?? 0
    }

    private func commitThinkingLevel(at index: Int) {
        guard thinkingLevels.indices.contains(index) else { return }
        let level = thinkingLevels[index]
        guard level != sessionStore.transcript.thinkingLevel else { return }
        Task { await sessionStore.setThinkingLevel(level) }
    }
}

// MARK: - Permission Mode Sheet (Matched to Desktop ComposerPermissionPopover)

struct IOSPermissionModeSheet: View {
    let selectedMode: IOSPermissionMode
    var onSelect: (IOSPermissionMode) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(IOSPermissionMode.popoverRiskOrder.enumerated()), id: \.element.id) { index, mode in
                        if index > 0 {
                            Rectangle()
                                .fill(IOSTheme.popoverDivider)
                                .frame(height: 0.5)
                                .padding(.leading, 50)
                                .padding(.trailing, 10)
                        }
                        permissionRow(mode: mode, isSelected: mode == selectedMode)
                    }
                }
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(IOSTheme.popoverCardFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(IOSTheme.popoverCardStroke, lineWidth: 0.75)
                )
                .padding(16)
            }
            .background(IOSTheme.background)
            .navigationTitle("Permission Mode")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func permissionRow(mode: IOSPermissionMode, isSelected: Bool) -> some View {
        let tint = mode.tint
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            onSelect(mode)
        } label: {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: mode.symbolName)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(tint.opacity(isSelected ? 0.18 : 0.11)))
                    .overlay(
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [tint.opacity(isSelected ? 0.36 : 0.20), tint.opacity(0.08)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.5
                            )
                    )
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(verbatim: mode.title)
                            .font(.system(size: 14, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(IOSTheme.foreground)
                            .lineLimit(1)

                        IOSPermissionRiskMeter(level: mode.riskLevel, tint: tint)

                        Spacer(minLength: 4)

                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(tint)
                        }
                    }

                    Text(verbatim: mode.summary)
                        .font(.system(size: 12))
                        .foregroundStyle(IOSTheme.secondaryForeground)
                        .lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? tint.opacity(0.10) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Attachment Image Preview Sheet

private struct IOSAttachmentPreviewSheet: View {
    let attachment: IOSPendingImageAttachment
    var onRemove: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let image = attachment.previewImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(16)
                } else {
                    ContentUnavailableView("Unable to preview image", systemImage: "photo")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(IOSTheme.background)
            .navigationTitle(attachment.fileName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button("Remove", role: .destructive) {
                        onRemove()
                    }
                }
            }
        }
    }
}
