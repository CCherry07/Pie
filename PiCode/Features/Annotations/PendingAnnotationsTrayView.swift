//
//  PendingAnnotationsTrayView.swift
//  PiCode
//
//  Compact global pending-annotations strip mounted inside Main Composer's
//  detached Liquid Glass tray whenever the session holds annotations across any
//  text surface (Diff, Code Editor, Transcript, Tool Output, or Terminal).
//

import SwiftUI

struct PendingAnnotationsTrayView: View {
    @Bindable var state: AppState
    var controller: PiSessionController
    var origin: SidecarTriggerOrigin = .mainSession
    var usesFloatingGlassChrome: Bool = false
    var onSelectAnnotation: ((ReviewAnnotation) -> Void)? = nil
    var onDeleteAnnotation: ((ReviewAnnotation) -> Void)? = nil
    var onBeforeRouteOrClear: (() -> Void)? = nil

    @State private var isExpanded = false

    private var annotations: [ReviewAnnotation] {
        controller.reviewAnnotations
    }

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        if usesFloatingGlassChrome {
            GlassEffectContainer(spacing: 6) {
                VStack(spacing: 6) {
                    if isExpanded {
                        queueList(maxHeight: 210)
                            .piGlassSurface(
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous),
                                interactive: false,
                                fallbackFill: AppTheme.elevated,
                                fallbackStroke: AppTheme.cardStroke,
                                fallbackShadow: AppTheme.composerShadow
                            )
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    floatingBar
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                compactHeaderRow
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)

                if isExpanded {
                    Rectangle()
                        .fill(Color.primary.opacity(0.065))
                        .frame(height: 0.5)
                        .padding(.horizontal, 10)
                    queueList(maxHeight: 168)
                }
            }
        }
    }

    private var floatingBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                togglePill
                Spacer(minLength: 6)
                clearButton
                sidecarButton
                insertButton(fullLabel: true)
            }
            .padding(.leading, 8)
            .padding(.trailing, 7)
            .padding(.vertical, 6)
            .piGlassSurface(
                in: Capsule(),
                interactive: true,
                fallbackFill: AppTheme.elevated,
                fallbackStroke: AppTheme.cardStroke,
                fallbackShadow: AppTheme.composerShadow
            )

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    togglePill
                    Spacer(minLength: 4)
                    clearButton
                }
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    sidecarButton
                    insertButton(fullLabel: true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .piGlassSurface(
                in: RoundedRectangle(cornerRadius: 18, style: .continuous),
                interactive: true,
                fallbackFill: AppTheme.elevated,
                fallbackStroke: AppTheme.cardStroke,
                fallbackShadow: AppTheme.composerShadow
            )
        }
    }

    private var compactHeaderRow: some View {
        HStack(spacing: 8) {
            togglePill
            Spacer(minLength: 4)
            clearButton
            sidecarButton
            insertButton(fullLabel: false)
        }
    }

    private var togglePill: some View {
        Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                Text(verbatim: "\(annotations.count)")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(AppTheme.prominentPillText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(AppTheme.prominentPillFill, in: Capsule())

                Text(summaryLabel)
                    .font(usesFloatingGlassChrome ? .callout.weight(.medium).monospacedDigit() : .caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HugeIcon(
                    name: isExpanded ? "arrow-down-01" : "arrow-up-01",
                    size: usesFloatingGlassChrome ? 11 : 10
                )
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, usesFloatingGlassChrome ? 6 : 0)
            .padding(.vertical, usesFloatingGlassChrome ? 3 : 0)
            .background(
                Capsule()
                    .fill(usesFloatingGlassChrome && isExpanded ? AppTheme.sidebarRowHighlight.opacity(0.85) : Color.clear)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .help(isExpanded ? "Hide pending comments" : "Show pending comments")
        .accessibilityLabel(isExpanded ? "Hide pending comments" : "Show pending comments")
    }

    private var clearButton: some View {
        Button("Clear") {
            isExpanded = false
            onBeforeRouteOrClear?()
            controller.clearAnnotations()
        }
        .buttonStyle(.plain)
        .font(usesFloatingGlassChrome ? .callout : .caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, usesFloatingGlassChrome ? 10 : 0)
        .padding(.vertical, usesFloatingGlassChrome ? 4.5 : 0)
        .background {
            if usesFloatingGlassChrome {
                Capsule()
                    .fill(AppTheme.sidebarRowHighlight.opacity(0.55))
                    .overlay(Capsule().stroke(AppTheme.cardStroke.opacity(0.45), lineWidth: 0.5))
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var sidecarButton: some View {
        Button {
            isExpanded = false
            onBeforeRouteOrClear?()
            Task {
                _ = await state.routePendingAnnotations(to: .sidecar, from: controller, origin: origin)
            }
        } label: {
            HStack(spacing: 4) {
                HugeIcon(name: "message-multiple-01", size: usesFloatingGlassChrome ? 12 : 11)
                Text("Sidecar")
                    .font(usesFloatingGlassChrome ? .callout.weight(.medium) : .caption.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundStyle(AppTheme.accent)
            .padding(.horizontal, usesFloatingGlassChrome ? 10 : 8)
            .padding(.vertical, usesFloatingGlassChrome ? 4.5 : 3)
            .background(AppTheme.accent.opacity(0.12), in: Capsule())
            .overlay(
                Capsule()
                    .stroke(AppTheme.accent.opacity(0.28), lineWidth: usesFloatingGlassChrome ? 0.5 : 0)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .help("Send all pending annotations to Sidecar Chat")
    }

    private func insertButton(fullLabel: Bool) -> some View {
        Button {
            isExpanded = false
            onBeforeRouteOrClear?()
            Task {
                _ = await state.routePendingAnnotations(to: .main, from: controller)
            }
        } label: {
            HStack(spacing: 5) {
                Text(fullLabel ? "Insert into Composer" : "Insert")
                    .font(fullLabel ? .callout.weight(.medium) : .caption.weight(.medium))
                    .lineLimit(1)
                if fullLabel {
                    HugeIcon(name: "arrow-up-right-01", size: 12)
                }
            }
            .foregroundStyle(AppTheme.prominentPillText)
            .padding(.leading, fullLabel ? 12 : 9)
            .padding(.trailing, fullLabel ? 10 : 9)
            .padding(.vertical, fullLabel ? 5 : 3)
            .background(AppTheme.prominentPillFill, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .help("Insert all pending annotations into main composer")
    }

    private func queueList(maxHeight: CGFloat) -> some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(annotations) { annotation in
                    PendingAnnotationQueueRow(
                        annotation: annotation,
                        projectPath: controller.projectPath,
                        onSelect: {
                            isExpanded = false
                            if let onSelectAnnotation {
                                onSelectAnnotation(annotation)
                            } else {
                                state.jumpToAnnotation(annotation)
                            }
                        },
                        onDelete: {
                            if let onDeleteAnnotation {
                                onDeleteAnnotation(annotation)
                            } else {
                                controller.deleteAnnotation(id: annotation.id)
                            }
                        }
                    )
                }
            }
            .padding(6)
        }
        .frame(maxHeight: maxHeight)
    }

    private var summaryLabel: String {
        let count = annotations.count
        return count == 1
            ? L10n.string("1 comment ready")
            : L10n.string("\(count) comments ready")
    }
}

/// Shared icon view for an `AnnotationSource` used by both `PendingAnnotationQueueRow`
/// and `QuickAnnotationOverlayView`.
struct AnnotationSourceIconView: View {
    var source: AnnotationSource
    var projectPath: String?
    var fileIconSize: CGFloat = 13
    var fallbackIconSize: CGFloat = 12

    var body: some View {
        if let filePath = source.filePath, let projectPath {
            FileTypeIcon(
                path: InspectorPathHelper.absolutePath(for: filePath, projectPath: projectPath),
                size: fileIconSize
            )
        } else {
            let name: String = switch source {
            case .transcript: "message-01"
            case .toolOutput: "wrench-01"
            case .terminal: "terminal"
            case .browser: "globe"
            default: "edit-02"
            }
            HugeIcon(name: name, size: fallbackIconSize)
                .foregroundStyle(.secondary)
        }
    }
}

struct PendingAnnotationQueueRow: View {
    var annotation: ReviewAnnotation
    var projectPath: String
    var onSelect: () -> Void
    var onDelete: () -> Void

    @State private var isHovered = false

    private var badgeTint: Color {
        switch annotation.source {
        case .diff(_, _, let side, _, _):
            return DiffCommentVisuals.accentColor(for: side)
        case .file:
            return AppTheme.accent
        case .transcript:
            return AppTheme.accent
        case .toolOutput:
            return .orange
        case .terminal:
            return AppTheme.diffAddedAccent
        case .browser:
            return AppTheme.accent
        case .selection:
            return .secondary
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onSelect) {
                HStack(spacing: 7) {
                    rowIcon

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(verbatim: annotation.source.displayTitle)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            Text(verbatim: annotation.source.compactBadgeText)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(badgeTint)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(badgeTint.opacity(0.12), in: Capsule())
                        }

                        Text(verbatim: annotation.body)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            DiffCircularIconButton(
                iconName: "delete-01",
                iconSize: 11,
                diameter: 22,
                hoverTint: AppTheme.diffRemovedAccent,
                help: "Delete",
                accessibilityLabel: "Delete comment",
                action: onDelete
            )
            .opacity(isHovered ? 1 : 0.35)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovered ? AppTheme.sidebarRowHighlight.opacity(0.8) : Color.clear)
        )
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }

    private var rowIcon: some View {
        AnnotationSourceIconView(
            source: annotation.source,
            projectPath: projectPath,
            fileIconSize: 13,
            fallbackIconSize: 12
        )
    }
}
