//
//  ContextBudgetPresentation.swift
//  PiCode
//
//  Shared visual tokens, macOS 27 segmented progress bar (with trailing hatched
//  autocompact reserve zone and bidirectional hover linking), and category
//  breakdown table used by both the Composer hover popover and the Context
//  inspector pane so both surfaces stay 100% consistent.
//

import AppKit
import SwiftUI

enum ContextBudgetPalette {
    static let systemPrompt = adaptive(dark: 0x9CA3AF, light: 0x6B7280)
    static let tools = adaptive(dark: 0x8BA3C7, light: 0x4A6B99)
    static let mcpTools = adaptive(dark: 0x62B6A5, light: 0x2B7F6E)
    static let skills = adaptive(dark: 0xE6AD6E, light: 0xC67A2C)
    static let memoryFiles = adaptive(dark: 0xA894DE, light: 0x6D52B5)
    static let messages = adaptive(dark: 0xE59A73, light: 0xC8663B)
    static let used = adaptive(dark: 0xDFA06F, light: 0xBD6D32)
    static let reserve = adaptive(dark: 0x737882, light: 0x8A909B)
    static let freeSpace = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.22)
            : NSColor(white: 0, alpha: 0.20)
    })
    static let barTrack = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.10)
            : NSColor(white: 0, alpha: 0.085)
    })
    static let barTrackHighlighted = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.18)
            : NSColor(white: 0, alpha: 0.15)
    })
    static let barStroke = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.10)
            : NSColor(white: 0, alpha: 0.08)
    })

    static func headlineTint(for snapshot: ContextBudgetSnapshot) -> Color {
        if snapshot.isCritical { return .red }
        if snapshot.isWarning { return .orange }
        return messages
    }

    private static func adaptive(dark: UInt32, light: UInt32) -> Color {
        AppTheme.adaptive(dark: dark, light: NSColor(rgb: light))
    }
}

extension ContextBudgetSegmentKind {
    var symbolName: String {
        switch self {
        case .systemPrompt: return "gearshape.fill"
        case .tools: return "wrench.fill"
        case .mcpTools: return "cube.fill"
        case .skills: return "puzzlepiece.extension.fill"
        case .memoryFiles: return "doc.text.fill"
        case .messages: return "bubble.left.fill"
        case .used: return "circle.fill"
        case .reserve: return "circle.dashed"
        case .freeSpace: return "circle"
        }
    }

    var tintColor: Color {
        switch self {
        case .systemPrompt: return ContextBudgetPalette.systemPrompt
        case .tools: return ContextBudgetPalette.tools
        case .mcpTools: return ContextBudgetPalette.mcpTools
        case .skills: return ContextBudgetPalette.skills
        case .memoryFiles: return ContextBudgetPalette.memoryFiles
        case .messages: return ContextBudgetPalette.messages
        case .used: return ContextBudgetPalette.used
        case .reserve: return ContextBudgetPalette.reserve
        case .freeSpace: return ContextBudgetPalette.freeSpace
        }
    }

    var localizedLabel: LocalizedStringKey {
        switch self {
        case .systemPrompt: return "System prompt"
        case .tools: return "Tools"
        case .mcpTools: return "MCP tools"
        case .skills: return "Skills"
        case .memoryFiles: return "Memory files"
        case .messages: return "Messages"
        case .used: return "Context used"
        case .reserve: return "Autocompact buffer"
        case .freeSpace: return "Free space"
        }
    }
}

struct ContextBudgetSegmentGlyph: View {
    var kind: ContextBudgetSegmentKind
    var size: CGFloat

    var body: some View {
        Image(systemName: kind.symbolName)
            .font(.system(size: size, weight: kind == .freeSpace ? .light : .regular))
            .foregroundStyle(kind.tintColor)
    }
}

struct ContextBudgetBreakdownList: View {
    var segments: [ContextBudgetSegment]
    @Binding var hoveredKind: ContextBudgetSegmentKind?
    var showItemCounts: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(segments) { segment in
                let isHovered = hoveredKind == segment.kind
                let isDimmed = hoveredKind != nil && !isHovered

                HStack(spacing: 7) {
                    ContextBudgetSegmentGlyph(
                        kind: segment.kind,
                        size: segment.kind == .freeSpace ? 10 : 10.5
                    )
                    .frame(width: 13, height: 13)

                    HStack(spacing: 4) {
                        Text(segment.kind.localizedLabel)
                            .font(.system(size: 12, weight: isHovered ? .semibold : (segment.kind == .freeSpace ? .regular : .medium)))
                            .foregroundStyle(
                                isHovered
                                    ? .primary
                                    : (segment.kind == .freeSpace || segment.kind == .reserve ? .secondary : .primary)
                            )
                            .lineLimit(1)

                        if showItemCounts, segment.itemCount > 1,
                           segment.kind == .tools || segment.kind == .mcpTools || segment.kind == .skills || segment.kind == .memoryFiles {
                            Text(verbatim: "(\(segment.itemCount))")
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 8)

                    Text(verbatim: ContextBudgetSnapshot.formatCompactTokens(segment.tokens))
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(segment.kind == .freeSpace && !isHovered ? .secondary : .primary)
                        .lineLimit(1)

                    Text(verbatim: ContextBudgetSnapshot.formatPercent(segment.percent))
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundStyle(isHovered ? .primary : .secondary)
                        .frame(width: 42, alignment: .trailing)
                        .lineLimit(1)
                }
                .opacity(isDimmed ? 0.55 : 1)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isHovered ? AppTheme.popoverRowHover : .clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onHover { hovering in
                    if hovering {
                        hoveredKind = segment.kind
                    } else if hoveredKind == segment.kind {
                        hoveredKind = nil
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeOut(duration: 0.12), value: hoveredKind)
    }
}

/// Pure geometry layout computed for `ContextBudgetSegmentedBar`.
/// Used segments stack from the leading edge while the autocompact reserve
/// zone anchors to the trailing ceiling, leaving the remaining free-space
/// track visually clear in between.
struct ContextBudgetBarLayout: Equatable, Sendable {
    struct Slice: Equatable, Sendable {
        var kind: ContextBudgetSegmentKind
        var width: CGFloat
    }

    var usedSlices: [Slice]
    var reserveWidth: CGFloat
    var freeWidth: CGFloat
    var gap: CGFloat

    static func compute(
        snapshot: ContextBudgetSnapshot,
        totalWidth: CGFloat,
        barHeight: CGFloat
    ) -> ContextBudgetBarLayout {
        let gap: CGFloat = barHeight >= 9 ? 1.5 : 1.0
        guard totalWidth > 0, snapshot.contextWindow > 0 else {
            return ContextBudgetBarLayout(usedSlices: [], reserveWidth: 0, freeWidth: max(0, totalWidth), gap: gap)
        }

        let usedSegments = snapshot.segments.filter { $0.kind.isOccupied && $0.kind != .reserve && $0.tokens > 0 }
        let reserveSegment = snapshot.segments.first(where: { $0.kind == .reserve && $0.tokens > 0 })
        guard !usedSegments.isEmpty || reserveSegment != nil else {
            return ContextBudgetBarLayout(usedSlices: [], reserveWidth: 0, freeWidth: totalWidth, gap: gap)
        }

        let freeTokens = snapshot.segments.first(where: { $0.kind == .freeSpace })?.tokens ?? 0
        let minSliver: CGFloat = barHeight >= 9 ? 4.0 : 3.0
        let minFreeGap: CGFloat = barHeight >= 9 ? 6.0 : 3.0

        let usedGapCount = max(0, usedSegments.count - 1)
        let boundaryGapCount = (freeTokens == 0 && !usedSegments.isEmpty && reserveSegment != nil) ? 1 : 0
        let gapTotal = CGFloat(usedGapCount + boundaryGapCount) * gap
        let usableWidth = max(0, totalWidth - gapTotal)
        let window = CGFloat(snapshot.contextWindow)

        var usedWidths = usedSegments.map { segment -> CGFloat in
            max(minSliver, CGFloat(segment.tokens) / window * usableWidth)
        }
        var reserveWidth: CGFloat = reserveSegment.map {
            max(minSliver, CGFloat($0.tokens) / window * usableWidth)
        } ?? 0

        let occupiedSum = usedWidths.reduce(0, +) + reserveWidth
        let maxOccupiedWidth = freeTokens > 0 ? max(0, usableWidth - minFreeGap) : usableWidth

        if occupiedSum > maxOccupiedWidth, occupiedSum > 0 {
            let scale = maxOccupiedWidth / occupiedSum
            usedWidths = usedWidths.map { $0 * scale }
            reserveWidth *= scale
        } else if freeTokens == 0, occupiedSum < usableWidth, occupiedSum > 0 {
            let scale = usableWidth / occupiedSum
            usedWidths = usedWidths.map { $0 * scale }
            reserveWidth *= scale
        }

        let slices = zip(usedSegments, usedWidths).map { Slice(kind: $0.kind, width: $1) }
        let consumed = usedWidths.reduce(0, +) + reserveWidth + gapTotal
        let freeWidth = max(0, totalWidth - consumed)
        return ContextBudgetBarLayout(
            usedSlices: slices,
            reserveWidth: reserveWidth,
            freeWidth: freeWidth,
            gap: gap
        )
    }
}

/// Multi-segment colored progress bar for macOS 27 context surfaces.
/// Used categories stack from the leading edge, free space occupies the open
/// track in the middle, and the autocompact reserve cap anchors to the
/// trailing ceiling with a subtle diagonal hatch.
struct ContextBudgetSegmentedBar: View {
    var snapshot: ContextBudgetSnapshot
    var hoveredKind: ContextBudgetSegmentKind?
    var barHeight: CGFloat = 7
    var onHoverKind: ((ContextBudgetSegmentKind?) -> Void)? = nil

    private var hasFreeSpace: Bool {
        (snapshot.segments.first(where: { $0.kind == .freeSpace })?.tokens ?? 0) > 0
    }

    var body: some View {
        GeometryReader { proxy in
            let totalWidth = max(0, proxy.size.width)
            let layout = ContextBudgetBarLayout.compute(
                snapshot: snapshot,
                totalWidth: totalWidth,
                barHeight: barHeight
            )
            let isHoveringFree = hoveredKind == .freeSpace

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(isHoveringFree ? ContextBudgetPalette.barTrackHighlighted : ContextBudgetPalette.barTrack)

                HStack(spacing: 0) {
                    if !layout.usedSlices.isEmpty {
                        HStack(spacing: layout.gap) {
                            ForEach(Array(layout.usedSlices.enumerated()), id: \.element.kind) { _, slice in
                                Rectangle()
                                    .fill(slice.kind.tintColor)
                                    .overlay(
                                        LinearGradient(
                                            colors: [Color.white.opacity(0.22), Color.clear],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                                    .frame(width: slice.width)
                                    .opacity(barOpacity(for: slice.kind))
                                    .contentShape(Rectangle())
                                    .onHover { hovering in
                                        updateHover(slice.kind, hovering: hovering)
                                    }
                            }
                        }
                    }

                    if layout.freeWidth > 0 {
                        Color.clear
                            .frame(width: layout.freeWidth)
                            .contentShape(Rectangle())
                            .onHover { hovering in
                                if hasFreeSpace {
                                    updateHover(.freeSpace, hovering: hovering)
                                }
                            }
                    } else if !layout.usedSlices.isEmpty && layout.reserveWidth > 0 {
                        Color.clear
                            .frame(width: layout.gap)
                    }

                    if layout.reserveWidth > 0 {
                        ContextBudgetReserveHatch(tint: ContextBudgetPalette.reserve)
                            .frame(width: layout.reserveWidth)
                            .opacity(barOpacity(for: .reserve))
                            .contentShape(Rectangle())
                            .onHover { hovering in
                                updateHover(.reserve, hovering: hovering)
                            }
                    }
                }
                .clipShape(Capsule(style: .continuous))

                Capsule(style: .continuous)
                    .stroke(
                        isHoveringFree ? Color.primary.opacity(0.22) : ContextBudgetPalette.barStroke,
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            }
        }
        .frame(height: barHeight)
        .animation(.easeOut(duration: 0.14), value: hoveredKind)
        .accessibilityHidden(true)
    }

    private func updateHover(_ kind: ContextBudgetSegmentKind, hovering: Bool) {
        guard let onHoverKind else { return }
        if hovering {
            onHoverKind(kind)
        } else if hoveredKind == kind {
            onHoverKind(nil)
        }
    }

    private func barOpacity(for kind: ContextBudgetSegmentKind) -> Double {
        guard let hoveredKind else { return 1 }
        if hoveredKind == .freeSpace { return 0.28 }
        return hoveredKind == kind ? 1 : 0.24
    }
}

/// Diagonal hatched fill representing the reserved autocompact buffer at the
/// trailing end of the context window bar.
private struct ContextBudgetReserveHatch: View {
    var tint: Color

    var body: some View {
        ZStack {
            tint.opacity(0.32)
            Canvas { context, size in
                let step: CGFloat = 5
                var path = Path()
                var x = -size.height
                while x < size.width + size.height {
                    path.move(to: CGPoint(x: x, y: size.height))
                    path.addLine(to: CGPoint(x: x + size.height, y: 0))
                    x += step
                }
                context.stroke(path, with: .color(tint.opacity(0.72)), lineWidth: 1.35)
            }
        }
    }
}

/// Inspector-adapted context budget card: header summary, multi-segment bar,
/// and hover-linked per-category breakdown rows driven by the exact same
/// `ContextBudgetSnapshot` as the composer hover popover.
struct ContextBudgetInspectorView: View {
    var snapshot: ContextBudgetSnapshot

    @State private var hoveredKind: ContextBudgetSegmentKind?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Context")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                Spacer(minLength: 4)

                let usedText = ContextBudgetSnapshot.formatCompactTokens(snapshot.usedTokens)
                let windowText = ContextBudgetSnapshot.formatCompactTokens(snapshot.contextWindow)
                let pctText = ContextBudgetSnapshot.formatPercent(snapshot.percent)

                HStack(spacing: 4) {
                    Text(verbatim: L10n.string("\(usedText) of \(windowText)"))
                        .font(.caption.monospaced())
                        .foregroundStyle(.primary)
                    Text(verbatim: "·")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Text(verbatim: pctText)
                        .font(.caption.weight(.medium).monospaced())
                        .foregroundStyle(
                            snapshot.isWarning
                                ? ContextBudgetPalette.headlineTint(for: snapshot)
                                : .secondary
                        )
                }
                .lineLimit(1)
            }

            ContextBudgetSegmentedBar(
                snapshot: snapshot,
                hoveredKind: hoveredKind,
                barHeight: 7,
                onHoverKind: { hoveredKind = $0 }
            )

            ContextBudgetBreakdownList(
                segments: snapshot.segments,
                hoveredKind: $hoveredKind,
                showItemCounts: true
            )
            .padding(.horizontal, -7)

            if !snapshot.hasCategoryBreakdown {
                Text(snapshot.usedTokens == 0
                     ? "Category breakdown appears after the first reply."
                     : "Category breakdown appears after the next reply.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if snapshot.undeclaredMcpToolCount > 0 {
                Text("+\(snapshot.undeclaredMcpToolCount) deferred MCP")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}
