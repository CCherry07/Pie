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

    @State private var isExpanded = false

    private var annotations: [ReviewAnnotation] {
        controller.reviewAnnotations
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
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
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        HugeIcon(
                            name: isExpanded ? "arrow-down-01" : "arrow-up-01",
                            size: 10
                        )
                        .foregroundStyle(.secondary)
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(isExpanded ? "Hide pending comments" : "Show pending comments")

                Spacer(minLength: 4)

                Button("Clear") {
                    controller.clearAnnotations()
                    isExpanded = false
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)

                Button {
                    Task {
                        _ = await state.routePendingAnnotations(to: .sidecar, from: controller)
                        isExpanded = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        HugeIcon(name: "message-multiple-01", size: 11)
                        Text("Sidecar")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Send all pending annotations to Sidecar Chat")

                Button {
                    Task {
                        _ = await state.routePendingAnnotations(to: .main, from: controller)
                        isExpanded = false
                    }
                } label: {
                    Text("Insert")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.prominentPillText)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(AppTheme.prominentPillFill, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Insert all pending annotations into main composer")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)

            if isExpanded {
                Rectangle()
                    .fill(Color.primary.opacity(0.065))
                    .frame(height: 0.5)
                    .padding(.horizontal, 10)

                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(annotations) { annotation in
                            PendingAnnotationQueueRow(
                                annotation: annotation,
                                projectPath: controller.projectPath,
                                onSelect: {
                                    isExpanded = false
                                    state.jumpToAnnotation(annotation)
                                },
                                onDelete: {
                                    controller.deleteAnnotation(id: annotation.id)
                                }
                            )
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 168)
            }
        }
    }

    private var summaryLabel: String {
        let count = annotations.count
        return count == 1
            ? L10n.string("1 comment ready")
            : L10n.string("\(count) comments ready")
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
            return .accentColor
        case .transcript:
            return .accentColor
        case .toolOutput:
            return .orange
        case .terminal:
            return AppTheme.diffAddedAccent
        case .browser:
            return .accentColor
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

    @ViewBuilder
    private var rowIcon: some View {
        if let filePath = annotation.source.filePath {
            FileTypeIcon(
                path: InspectorPathHelper.absolutePath(for: filePath, projectPath: projectPath),
                size: 13
            )
        } else {
            let name: String = switch annotation.source {
            case .transcript: "message-01"
            case .toolOutput: "wrench-01"
            case .terminal: "terminal"
            case .browser: "globe"
            default: "edit-02"
            }
            HugeIcon(name: name, size: 12)
                .foregroundStyle(.secondary)
        }
    }
}
