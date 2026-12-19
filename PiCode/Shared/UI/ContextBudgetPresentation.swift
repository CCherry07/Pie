//
//  ContextBudgetPresentation.swift
//  PiCode
//
//  Shared visual tokens, segmented progress bar, and category breakdown table
//  used by both the Composer hover popover and the Context inspector pane so
//  both surfaces stay 100% consistent in metrics, colors, icons, and thresholds.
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
            ? NSColor(white: 1, alpha: 0.09)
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
        VStack(alignment: .leading, spacing: 3) {
            ForEach(segments) { segment in
                HStack(spacing: 6) {
                    ContextBudgetSegmentGlyph(
                        kind: segment.kind,
                        size: segment.kind == .freeSpace ? 10 : 10.5
                    )
                    .frame(width: 12, height: 12)

                    HStack(spacing: 4) {
                        Text(segment.kind.localizedLabel)
                            .font(.system(size: 11.5, weight: segment.kind == .freeSpace ? .regular : .medium))
                            .foregroundStyle(segment.kind == .freeSpace || segment.kind == .reserve ? .secondary : .primary)
                            .lineLimit(1)

                        if showItemCounts, segment.itemCount > 1,
                           segment.kind == .tools || segment.kind == .mcpTools || segment.kind == .skills || segment.kind == .memoryFiles {
                            Text(verbatim: "(\(segment.itemCount))")
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 6)

                    Text(verbatim: ContextBudgetSnapshot.formatCompactTokens(segment.tokens))
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(segment.kind == .freeSpace ? .secondary : .primary)
                        .lineLimit(1)

                    Text(verbatim: ContextBudgetSnapshot.formatPercent(segment.percent))
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 40, alignment: .trailing)
                        .lineLimit(1)
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 2.5)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(hoveredKind == segment.kind ? AppTheme.sidebarRowHighlight : .clear)
                )
                .contentShape(Rectangle())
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
    }
}

/// Multi-segment colored progress bar for narrow inspector surfaces.
/// Each non-zero occupied category receives a minimum visible sliver so tiny
/// slices (such as a 0.1% System prompt) remain legible and hover-linkable.
struct ContextBudgetSegmentedBar: View {
    var snapshot: ContextBudgetSnapshot
    var hoveredKind: ContextBudgetSegmentKind?

    private var occupiedSegments: [ContextBudgetSegment] {
        snapshot.segments.filter { $0.kind.isOccupied && $0.tokens > 0 }
    }

    var body: some View {
        GeometryReader { proxy in
            let totalWidth = max(0, proxy.size.width)
            let widths = segmentWidths(totalWidth: totalWidth)

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(ContextBudgetPalette.barTrack)

                if !occupiedSegments.isEmpty {
                    HStack(spacing: 1) {
                        ForEach(Array(zip(occupiedSegments, widths)), id: \.0.id) { segment, width in
                            Rectangle()
                                .fill(barFill(for: segment.kind))
                                .frame(width: width)
                                .opacity(barOpacity(for: segment.kind))
                        }
                    }
                    .clipShape(Capsule(style: .continuous))
                }
            }
        }
        .frame(height: 7)
        .animation(.easeOut(duration: 0.12), value: hoveredKind)
        .accessibilityHidden(true)
    }

    private func barFill(for kind: ContextBudgetSegmentKind) -> Color {
        if kind == .reserve {
            return kind.tintColor.opacity(0.65)
        }
        return kind.tintColor
    }

    private func barOpacity(for kind: ContextBudgetSegmentKind) -> Double {
        guard let hoveredKind else { return 1 }
        if hoveredKind == .freeSpace { return 0.28 }
        return hoveredKind == kind ? 1 : 0.24
    }

    private func segmentWidths(totalWidth: CGFloat) -> [CGFloat] {
        let occupied = occupiedSegments
        guard totalWidth > 0, !occupied.isEmpty, snapshot.contextWindow > 0 else { return [] }

        let gapTotal = CGFloat(max(0, occupied.count - 1))
        let usableWidth = max(0, totalWidth - gapTotal)
        let minSliver: CGFloat = 3

        var widths = occupied.map { segment -> CGFloat in
            let ratio = CGFloat(segment.tokens) / CGFloat(snapshot.contextWindow)
            return max(minSliver, ratio * usableWidth)
        }

        let sum = widths.reduce(0, +)
        let freeTokens = snapshot.segments.first(where: { $0.kind == .freeSpace })?.tokens ?? 0
        let maxOccupiedWidth = freeTokens > 0 ? max(0, usableWidth - minSliver) : usableWidth

        if sum > maxOccupiedWidth, sum > 0 {
            let scale = maxOccupiedWidth / sum
            widths = widths.map { $0 * scale }
        }
        return widths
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

            ContextBudgetSegmentedBar(snapshot: snapshot, hoveredKind: hoveredKind)

            ContextBudgetBreakdownList(
                segments: snapshot.segments,
                hoveredKind: $hoveredKind,
                showItemCounts: true
            )
            .padding(.horizontal, -5)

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
