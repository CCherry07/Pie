//
//  QuickAnnotationOverlayView.swift
//  PiCode
//
//  macOS 27 Liquid Glass quick-annotation popover for any text selection across
//  Code Editor, Transcript/Markdown, Tool Artifacts, and Embedded Terminal.
//  Lets the user save the annotation to the session's global pool (⌘↩) or route
//  it directly to Sidecar Chat or Main Chat.
//

import SwiftUI

struct QuickAnnotationOverlayView: View {
    @Bindable var state: AppState
    var snapshot: TextSelectionSnapshot

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var note = ""
    @State private var editorHeight: CGFloat = 56
    @State private var isEditorFocused = false
    @State private var dictationTargetID = "quick-annotation-\(UUID().uuidString)"

    private var canAddToPool: Bool {
        !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var accentColor: Color {
        switch snapshot.source {
        case .diff(_, _, let side, _, _):
            return DiffCommentVisuals.accentColor(for: side)
        case .file:
            return AppTheme.accent
        case .transcript(_, let role, _):
            return role == .assistant ? AppTheme.accent : .secondary
        case .toolOutput:
            return .orange
        case .terminal:
            return AppTheme.diffAddedAccent
        case .browser:
            return AppTheme.accent
        case .selection:
            return AppTheme.accent
        }
    }

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        ZStack {
            Color.black.opacity(0.14)
                .ignoresSafeArea()
                .onTapGesture {
                    state.dismissQuickAnnotation()
                }

            card
                .frame(maxWidth: 460)
                .padding(24)
                .transition(.scale(scale: 0.96).combined(with: .opacity))
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                sourceIcon

                Text(verbatim: snapshot.source.displayTitle)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(verbatim: snapshot.source.compactBadgeText)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(accentColor)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 2.5)
                    .background(accentColor.opacity(0.12), in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(accentColor.opacity(0.28), lineWidth: 0.5)
                    )

                Spacer(minLength: 4)

                DiffCircularIconButton(
                    iconName: "cancel-circle",
                    iconSize: 13,
                    diameter: 24,
                    help: "Cancel"
                ) {
                    state.dismissQuickAnnotation()
                }
            }

            quotePreview

            DiffCommentTextView(
                text: $note,
                measuredHeight: $editorHeight,
                isFocused: $isEditorFocused,
                placeholder: L10n.string("Write a review comment…"),
                onSubmit: {
                    if canAddToPool { addToPool() }
                },
                onCancel: {
                    state.dismissQuickAnnotation()
                }
            )
            .frame(height: editorHeight)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(reduceTransparency ? AppTheme.background : AppTheme.background.opacity(0.62))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(
                        isEditorFocused
                            ? accentColor.opacity(0.55)
                            : (reduceTransparency ? AppTheme.cardStroke : Color.primary.opacity(0.10)),
                        lineWidth: isEditorFocused ? 1 : 0.65
                    )
            )

            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    DiffKeycapBadge(label: "⌘↩")
                    DiffKeycapBadge(label: "Esc")
                }

                DictationMicButton(
                    targetID: dictationTargetID,
                    controller: state.speechDictation,
                    text: $note,
                    preferOnDevice: state.preferences.speechDictationPreferOnDevice,
                    localeIdentifier: state.preferences.speechDictationLocale,
                    iconSize: 13,
                    controlSize: 22,
                    compactPill: true,
                    registerShortcut: true,
                    onError: { message in
                        state.showToast(message, duration: 3.5)
                    }
                )

                Spacer(minLength: 4)

                Button {
                    routeDirectly(to: .main)
                } label: {
                    Text("Main")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(AppTheme.sidebarRowHighlight.opacity(0.75), in: Capsule())
                        .overlay(
                            Capsule()
                                .stroke(AppTheme.cardStroke.opacity(0.55), lineWidth: 0.5)
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Insert into main composer")

                Button {
                    routeDirectly(to: .sidecar)
                } label: {
                    HStack(spacing: 4) {
                        HugeIcon(name: "message-multiple-01", size: 11)
                        Text("Ask Sidecar")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(AppTheme.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(AppTheme.accent.opacity(0.12), in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(AppTheme.accent.opacity(0.28), lineWidth: 0.5)
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Send this selection and note to Sidecar Chat")

                DiffCommentPrimaryPill(
                    title: "Add to Pool",
                    isEnabled: canAddToPool
                ) {
                    if canAddToPool { addToPool() }
                }
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .padding(.vertical, 14)
        .overlay(alignment: .leading) {
            Capsule()
                .fill(accentColor.opacity(0.85))
                .frame(width: 2.5)
                .padding(.vertical, 12)
                .padding(.leading, 4.5)
        }
        .piGlassSurface(
            in: RoundedRectangle(cornerRadius: 18, style: .continuous),
            interactive: false,
            fallbackFill: AppTheme.elevated,
            fallbackStroke: AppTheme.cardStroke,
            fallbackShadow: AppTheme.composerShadow
        )
        .shadow(color: AppTheme.composerShadow.opacity(0.6), radius: 18, y: 8)
    }

    private var sourceIcon: some View {
        AnnotationSourceIconView(
            source: snapshot.source,
            projectPath: state.activeController?.projectPath,
            fileIconSize: 14,
            fallbackIconSize: 13
        )
    }

    private var quotePreview: some View {
        let lines = snapshot.trimmedText.split(separator: "\n", omittingEmptySubsequences: false)
        let shown = lines.prefix(4).joined(separator: "\n")
        let overflow = max(0, lines.count - 4)
        return VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: shown)
                .font(snapshot.source.filePath != nil || snapshot.source == .terminal(workingDirectory: nil)
                    ? .system(size: 11, design: .monospaced)
                    : .caption)
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading)
            if overflow > 0 {
                Text(L10n.string("+\(overflow) more lines"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.leading, 11)
        .padding(.trailing, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(reduceTransparency ? AppTheme.background.opacity(0.85) : Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(
                    reduceTransparency ? AppTheme.cardStroke.opacity(0.6) : Color.primary.opacity(0.07),
                    lineWidth: 0.5
                )
        )
        .overlay(alignment: .leading) {
            Capsule()
                .fill(accentColor.opacity(0.75))
                .frame(width: 2)
                .padding(.vertical, 5)
                .padding(.leading, 3.5)
        }
    }

    private func addToPool() {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let controller = state.activeController else { return }
        controller.addAnnotation(
            source: snapshot.source,
            linePreview: snapshot.trimmedText,
            quote: snapshot.selectedText,
            body: trimmed
        )
        state.dismissQuickAnnotation()
        state.showToast(L10n.string("Added annotation to pool"), duration: 2.2)
    }

    private func routeDirectly(to target: AnnotationRouteTarget) {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = snapshot
        state.dismissQuickAnnotation()
        Task {
            await state.sendSelection(
                current,
                note: trimmed.isEmpty ? nil : trimmed,
                to: target
            )
        }
    }
}
