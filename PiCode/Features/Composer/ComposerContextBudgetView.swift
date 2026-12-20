//
//  ComposerContextBudgetView.swift
//  PiCode
//
//  Compact progress-bar context usage chip in the composer control row and its
//  macOS 27 hover context budget popover (multi-segment category progress bar
//  + hover-linked per-category token breakdown + session telemetry footer).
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

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        let rounded = snapshot.roundedPercent
        let progress = min(max(snapshot.percent / 100, 0), 1)
        let tint = chipTint
        let isActive = isHoveringChip || isPopoverPresented
        let isCompact = layoutTier != .regular
        let barWidth: CGFloat = isCompact ? 22 : 28
        let barHeight: CGFloat = isCompact ? 4 : 4.5

        Button {
            hoverTask?.cancel()
            isPopoverPresented = false
            onOpenContext?()
        } label: {
            HStack(spacing: isCompact ? 5 : 6) {
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(tint.opacity(0.18))
                    if snapshot.usedTokens > 0 {
                        Capsule(style: .continuous)
                            .fill(isActive ? activeLabelTint : tint)
                            .frame(width: max(barHeight + 1.5, barWidth * progress))
                    }
                }
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(tint.opacity(0.14), lineWidth: 0.5)
                )
                .frame(width: barWidth, height: barHeight)

                Group {
                    if isCompact {
                        Text(verbatim: "\(rounded)%")
                    } else {
                        Text("ctx \(rounded)%")
                    }
                }
                .font(.system(size: 12, weight: .regular).monospacedDigit())
                .foregroundStyle(isActive ? activeLabelTint : tint)
                .lineLimit(1)
            }
            .padding(.horizontal, isCompact ? 5 : 7)
            .frame(height: 24)
            .background(
                Capsule(style: .continuous)
                    .fill(isActive ? AppTheme.sidebarRowHighlight : .clear)
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .animation(.easeOut(duration: 0.12), value: isActive)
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

struct ComposerContextBudgetPopover: View {
    var snapshot: ContextBudgetSnapshot
    var modelName: String?
    var spendBudgetStatus: String? = nil
    var onOpenContext: (() -> Void)?
    var onOpenBudgetSettings: (() -> Void)? = nil

    @State private var hoveredKind: ContextBudgetSegmentKind?
    @State private var isHoveringOpenContext = false
    @State private var isHoveringBudgetButton = false

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 10) {
            header
            progressCard
            footer
        }
        .padding(14)
        .frame(width: 344)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 6) {
            Text("Context")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)

            Spacer(minLength: 8)

            if let modelName, !modelName.isEmpty {
                Text(verbatim: modelName)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if let onOpenContext {
                Button(action: onOpenContext) {
                    HugeIcon(name: "arrow-up-right-01", size: 11.5)
                        .foregroundStyle(isHoveringOpenContext ? .primary : .secondary)
                        .frame(width: 24, height: 24)
                        .background(
                            Circle()
                                .fill(isHoveringOpenContext ? AppTheme.popoverRowHover : AppTheme.popoverControlFill)
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .onHover { isHoveringOpenContext = $0 }
                .animation(.easeOut(duration: 0.12), value: isHoveringOpenContext)
                .accessibilityLabel(L10n.string("Open Session Settings"))
            }
        }
    }

    // MARK: Progress & Breakdown Card

    private var progressCard: some View {
        let usedText = ContextBudgetSnapshot.formatCompactTokens(snapshot.usedTokens)
        let windowText = ContextBudgetSnapshot.formatCompactTokens(snapshot.contextWindow)
        let pctText = ContextBudgetSnapshot.formatPercent(snapshot.percent)

        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 8) {
                    Text(verbatim: L10n.string("\(usedText) of \(windowText)"))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 6)

                    Text(verbatim: pctText)
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(headerPercentTint)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(headerPercentTint.opacity(0.13))
                        )
                        .lineLimit(1)
                        .fixedSize()
                }

                ContextBudgetSegmentedBar(
                    snapshot: snapshot,
                    hoveredKind: hoveredKind,
                    barHeight: 11,
                    onHoverKind: { hoveredKind = $0 }
                )
            }
            .padding(.horizontal, 12)
            .padding(.top, 11)
            .padding(.bottom, 11)

            Rectangle()
                .fill(AppTheme.popoverDivider)
                .frame(height: 0.5)
                .padding(.horizontal, 12)

            ContextBudgetBreakdownList(
                segments: snapshot.segments,
                hoveredKind: $hoveredKind
            )
            .padding(.horizontal, 6)
            .padding(.vertical, 7)

            if !snapshot.hasCategoryBreakdown {
                Text(snapshot.usedTokens == 0
                     ? "Category breakdown appears after the first reply."
                     : "Category breakdown appears after the next reply.")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(AppTheme.popoverCardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(AppTheme.popoverCardStroke, lineWidth: 0.5)
        )
    }

    // MARK: Footer

    @ViewBuilder
    private var footer: some View {
        let hasSessionRow = snapshot.sessionSummary != nil || snapshot.undeclaredMcpToolCount > 0
        let hasBudgetRow = (spendBudgetStatus != nil && !(spendBudgetStatus?.isEmpty ?? true)) || onOpenBudgetSettings != nil

        if hasSessionRow || hasBudgetRow {
            VStack(alignment: .leading, spacing: 8) {
                if hasSessionRow {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let session = snapshot.sessionSummary {
                            Text(verbatim: sessionSummaryLine(session))
                                .font(.system(size: 11, weight: .regular, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        Spacer(minLength: 4)

                        if snapshot.undeclaredMcpToolCount > 0 {
                            Text("+\(snapshot.undeclaredMcpToolCount) deferred MCP")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 2)
                }

                if hasBudgetRow {
                    if hasSessionRow {
                        Rectangle()
                            .fill(AppTheme.popoverDivider)
                            .frame(height: 0.5)
                    }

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
                            Button(action: onOpenBudgetSettings) {
                                Text("Usage & Budget…")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(isHoveringBudgetButton ? Color.accentColor.opacity(0.12) : .clear)
                                    )
                                    .contentShape(Capsule(style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .onHover { isHoveringBudgetButton = $0 }
                            .animation(.easeOut(duration: 0.12), value: isHoveringBudgetButton)
                        }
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
