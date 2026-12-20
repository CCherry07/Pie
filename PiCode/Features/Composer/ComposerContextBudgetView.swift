//
//  ComposerContextBudgetView.swift
//  PiCode
//
//  Compact context usage chip in the composer control row and its hover
//  context budget breakdown popover (10×8 visual allocation grid + per-category
//  token table + session usage footer).
//

import AppKit
import SwiftUI

struct ComposerContextBudgetChip: View {
    var snapshot: ContextBudgetSnapshot
    var modelName: String?
    var spendBudgetStatus: String? = nil
    var onOpenContext: (() -> Void)?
    var onOpenBudgetSettings: (() -> Void)? = nil

    @State private var isPopoverPresented = false
    @State private var isHoveringChip = false
    @State private var isHoveringPopover = false
    @State private var hoverTask: Task<Void, Never>?
    @Environment(\.composerLayoutTier) private var layoutTier

    var body: some View {
        let rounded = snapshot.roundedPercent
        let progress = snapshot.percent / 100
        let tint = chipTint
        let isCompact = layoutTier != .regular

        Button {
            hoverTask?.cancel()
            isPopoverPresented = false
            onOpenContext?()
        } label: {
            HStack(spacing: isCompact ? 4 : 5) {
                ZStack {
                    Circle()
                        .stroke(tint.opacity(0.22), lineWidth: 1.75)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(tint, style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 12, height: 12)

                Group {
                    if isCompact {
                        Text(verbatim: "\(rounded)%")
                    } else {
                        Text("ctx \(rounded)%")
                    }
                }
                .font(.system(size: 12, weight: .regular).monospacedDigit())
                .foregroundStyle(isHoveringChip || isPopoverPresented ? activeLabelTint : tint)
                .lineLimit(1)
            }
            .padding(.horizontal, isCompact ? 3 : 5)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHoveringChip || isPopoverPresented ? AppTheme.sidebarRowHighlight : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(L10n.string("Context window usage: \(rounded)%"))
        .onHover { hovering in
            isHoveringChip = hovering
            schedulePopoverUpdate()
        }
        .popover(isPresented: $isPopoverPresented, arrowEdge: .top) {
            ComposerContextBudgetPopover(
                snapshot: snapshot,
                modelName: modelName,
                spendBudgetStatus: spendBudgetStatus,
                onOpenContext: onOpenContext.map { action in
                    {
                        hoverTask?.cancel()
                        isPopoverPresented = false
                        action()
                    }
                },
                onOpenBudgetSettings: onOpenBudgetSettings.map { action in
                    {
                        hoverTask?.cancel()
                        isPopoverPresented = false
                        action()
                    }
                }
            )
            .onHover { hovering in
                isHoveringPopover = hovering
                schedulePopoverUpdate()
            }
        }
        .onChange(of: isPopoverPresented) { _, presented in
            if !presented {
                isHoveringPopover = false
            }
        }
        .onDisappear {
            hoverTask?.cancel()
            hoverTask = nil
        }
    }

    private var chipTint: Color {
        if snapshot.isCritical { return .red }
        if snapshot.isWarning { return .orange }
        return .secondary
    }

    private var activeLabelTint: Color {
        if snapshot.isCritical { return .red }
        if snapshot.isWarning { return .orange }
        return .primary
    }

    private func schedulePopoverUpdate() {
        hoverTask?.cancel()
        let shouldShow = isHoveringChip || isHoveringPopover

        if shouldShow {
            guard !isPopoverPresented else { return }
            hoverTask = Task {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, isHoveringChip || isHoveringPopover else { return }
                isPopoverPresented = true
            }
        } else {
            guard isPopoverPresented else { return }
            hoverTask = Task {
                try? await Task.sleep(for: .milliseconds(240))
                guard !Task.isCancelled, !isHoveringChip, !isHoveringPopover else { return }
                isPopoverPresented = false
            }
        }
    }
}

// MARK: - Popover Content

private struct ComposerContextBudgetPopover: View {
    var snapshot: ContextBudgetSnapshot
    var modelName: String?
    var spendBudgetStatus: String? = nil
    var onOpenContext: (() -> Void)?
    var onOpenBudgetSettings: (() -> Void)? = nil

    @State private var hoveredKind: ContextBudgetSegmentKind?

    private static let gridColumns = Array(
        repeating: GridItem(.fixed(11), spacing: 3),
        count: ContextBudgetSnapshot.gridColumns
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            HStack(alignment: .center, spacing: 16) {
                waffleGrid
                breakdownList
            }

            if !snapshot.hasCategoryBreakdown {
                Text(snapshot.usedTokens == 0
                     ? "Category breakdown appears after the first reply."
                     : "Category breakdown appears after the next reply.")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
                .opacity(0.6)

            footer
        }
        .padding(14)
        .frame(width: 368)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 6) {
            HStack(spacing: 5) {
                Text("Context")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)

                Text(verbatim: "·")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.tertiary)

                Text(verbatim: "\(snapshot.roundedPercent)%")
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(headerPercentTint)
            }

            Spacer(minLength: 8)

            if let modelName, !modelName.isEmpty {
                Text(verbatim: modelName)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if let onOpenContext {
                Button(action: onOpenContext) {
                    HugeIcon(name: "arrow-up-right-01", size: 12)
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityLabel(L10n.string("Open Session Settings"))
            }
        }
    }

    // MARK: 10×8 Waffle Grid

    private var waffleGrid: some View {
        LazyVGrid(columns: Self.gridColumns, spacing: 3) {
            ForEach(Array(snapshot.gridCells.enumerated()), id: \.offset) { _, kind in
                ContextBudgetSegmentGlyph(kind: kind, size: kind == .freeSpace ? 9.5 : 10)
                    .frame(width: 11, height: 11)
                    .opacity(cellOpacity(for: kind))
            }
        }
        .fixedSize()
        .animation(.easeOut(duration: 0.12), value: hoveredKind)
        .accessibilityHidden(true)
    }

    private func cellOpacity(for kind: ContextBudgetSegmentKind) -> Double {
        guard let hoveredKind else { return 1 }
        return hoveredKind == kind ? 1 : 0.24
    }

    // MARK: Breakdown Table

    private var breakdownList: some View {
        ContextBudgetBreakdownList(
            segments: snapshot.segments,
            hoveredKind: $hoveredKind
        )
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                let usedText = ContextBudgetSnapshot.formatCompactTokens(snapshot.usedTokens)
                let windowText = ContextBudgetSnapshot.formatCompactTokens(snapshot.contextWindow)
                let pctText = ContextBudgetSnapshot.formatPercent(snapshot.percent)

                Text(verbatim: "\(L10n.string("\(usedText) of \(windowText)")) · \(pctText)")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if snapshot.undeclaredMcpToolCount > 0 {
                    Text("+\(snapshot.undeclaredMcpToolCount) deferred MCP")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            if let session = snapshot.sessionSummary {
                Text(verbatim: sessionSummaryLine(session))
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            if (spendBudgetStatus != nil && !(spendBudgetStatus?.isEmpty ?? true)) || onOpenBudgetSettings != nil {
                Divider()
                    .padding(.vertical, 2)
                HStack(spacing: 6) {
                    if let status = spendBudgetStatus, !status.isEmpty {
                        Text(verbatim: status)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(status.contains("[BLOCKED]") ? .red : (status.contains("[!]") ? .orange : .secondary))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    if let onOpenBudgetSettings {
                        Button("Usage & Budget…") {
                            onOpenBudgetSettings()
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 10.5, weight: .medium))
                    }
                }
            }
        }
    }

    private func sessionSummaryLine(_ session: ContextBudgetSessionSummary) -> String {
        let up = ContextBudgetSnapshot.formatCompactTokens(session.inputTokens)
        let down = ContextBudgetSnapshot.formatCompactTokens(session.outputTokens)
        var parts = ["\(L10n.string("Session")): ↑\(up) ↓\(down)"]
        if session.cost > 0 {
            parts.append(Format.cost(session.cost))
        }
        if let cache = session.cacheHitPercent {
            parts.append(L10n.string("cache \(cache)%"))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Visual Tokens

    private var headerPercentTint: Color {
        ContextBudgetPalette.headlineTint(for: snapshot)
    }
}
