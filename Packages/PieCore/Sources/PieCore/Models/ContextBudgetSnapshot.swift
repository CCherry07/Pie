//
//  ContextBudgetSnapshot.swift
//  PiCode
//
//  Pure, zero-dependency presentation model for the composer context budget
//  hover popover and its 10×8 (80-cell) visual allocation grid.
//

import Foundation

public enum ContextBudgetSegmentKind: String, CaseIterable, Equatable, Hashable, Sendable {
    case systemPrompt
    case tools
    case mcpTools
    case skills
    case memoryFiles
    case messages
    case used
    case reserve
    case freeSpace

    public var isOccupied: Bool {
        self != .freeSpace
    }
}

public struct ContextBudgetSegment: Identifiable, Equatable, Sendable {
    public var id: String { kind.rawValue }
    public var kind: ContextBudgetSegmentKind
    public var tokens: Int
    public var percent: Double
    public var itemCount: Int

    public init(kind: ContextBudgetSegmentKind, tokens: Int, percent: Double, itemCount: Int = 0) {
        self.kind = kind
        self.tokens = max(0, tokens)
        self.percent = percent.isFinite ? min(max(percent, 0), 100) : 0
        self.itemCount = max(0, itemCount)
    }
}

public struct ContextBudgetSessionSummary: Equatable, Sendable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var cost: Double
    public var cacheHitPercent: Int?

    public var hasActivity: Bool {
        inputTokens > 0 || outputTokens > 0 || cost > 0
    }

    public init(tokens: PiUsage, cost: Double) {
        let uncachedInput = max(0, tokens.input)
        let cacheRead = max(0, tokens.cacheRead)
        let cacheWrite = max(0, tokens.cacheWrite)
        let totalInput = uncachedInput + cacheRead + cacheWrite

        self.inputTokens = totalInput
        self.outputTokens = max(0, tokens.output)
        self.cost = (cost.isFinite && cost > 0) ? cost : 0

        if totalInput > 0, cacheRead > 0 {
            let ratio = Double(cacheRead) / Double(totalInput) * 100.0
            self.cacheHitPercent = min(max(Int(ratio.rounded()), 0), 100)
        } else {
            self.cacheHitPercent = nil
        }
    }
}

public struct ContextBudgetSnapshot: Equatable, Sendable {
    public static let gridColumns = 10
    public static let gridRows = 8
    public static let gridCellCount = gridColumns * gridRows

    public var usedTokens: Int
    public var contextWindow: Int
    public var percent: Double
    public var hasCategoryBreakdown: Bool
    public var undeclaredMcpToolCount: Int
    public var segments: [ContextBudgetSegment]
    public var gridCells: [ContextBudgetSegmentKind]
    public var sessionSummary: ContextBudgetSessionSummary?

    public init(
        usedTokens: Int,
        contextWindow: Int,
        percent: Double,
        hasCategoryBreakdown: Bool,
        undeclaredMcpToolCount: Int,
        segments: [ContextBudgetSegment],
        gridCells: [ContextBudgetSegmentKind],
        sessionSummary: ContextBudgetSessionSummary? = nil
    ) {
        self.usedTokens = usedTokens
        self.contextWindow = contextWindow
        self.percent = percent
        self.hasCategoryBreakdown = hasCategoryBreakdown
        self.undeclaredMcpToolCount = undeclaredMcpToolCount
        self.segments = segments
        self.gridCells = gridCells
        self.sessionSummary = sessionSummary
    }

    public var roundedPercent: Int {
        Int(percent.rounded())
    }

    public var isWarning: Bool {
        percent >= 80
    }

    public var isCritical: Bool {
        percent >= 92
    }

    public static func resolve(
        stats: PiSessionStats?,
        modelContextWindow: Int?
    ) -> ContextBudgetSnapshot? {
        let usage = stats?.contextUsage
        let budget = stats?.contextBudget

        guard let window = positive(usage?.contextWindow)
            ?? positive(budget?.contextWindow)
            ?? positive(modelContextWindow) else {
            return nil
        }

        let measuredTokens = positive(usage?.tokens)
        let usedTokens: Int = {
            if let measuredTokens { return measuredTokens }
            if let estimated = budget?.request.estimatedTokens, estimated > 0 { return estimated }
            return max(0, usage?.tokens ?? 0)
        }()

        let percent: Double = {
            if measuredTokens != nil, let raw = usage?.percent, raw.isFinite {
                return min(max(raw, 0), 100)
            }
            return Self.percentage(tokens: usedTokens, window: window)
        }()

        let segments: [ContextBudgetSegment]
        let hasCategoryBreakdown: Bool
        let undeclaredMcpToolCount: Int

        if let budget {
            hasCategoryBreakdown = true
            undeclaredMcpToolCount = budget.request.undeclaredMcpTools.count
            segments = buildBreakdownSegments(
                budget: budget,
                measuredTokens: measuredTokens,
                window: window
            )
        } else {
            hasCategoryBreakdown = false
            undeclaredMcpToolCount = 0
            segments = buildFallbackSegments(usedTokens: usedTokens, window: window)
        }

        let gridCells = allocateGridCells(segments: segments, contextWindow: window)

        let sessionSummary: ContextBudgetSessionSummary? = stats.flatMap { stats in
            let summary = ContextBudgetSessionSummary(tokens: stats.tokens, cost: stats.cost)
            return summary.hasActivity ? summary : nil
        }

        return ContextBudgetSnapshot(
            usedTokens: usedTokens,
            contextWindow: window,
            percent: percent,
            hasCategoryBreakdown: hasCategoryBreakdown,
            undeclaredMcpToolCount: undeclaredMcpToolCount,
            segments: segments,
            gridCells: gridCells,
            sessionSummary: sessionSummary
        )
    }

    /// Allocates exactly `totalCells` (80) cells across the ordered segments.
    ///
    /// Every non-zero occupied segment gets at least 1 cell so small categories
    /// such as System prompt (0.1%) stay visible in the 10×8 waffle grid, while
    /// remaining cells reflect proportional window usage and free space.
    public static func allocateGridCells(
        segments: [ContextBudgetSegment],
        contextWindow: Int,
        totalCells: Int = gridCellCount
    ) -> [ContextBudgetSegmentKind] {
        guard totalCells > 0 else { return [] }
        guard contextWindow > 0 else {
            return Array(repeating: .freeSpace, count: totalCells)
        }

        let occupied = segments.filter { $0.kind.isOccupied && $0.tokens > 0 }
        guard !occupied.isEmpty else {
            return Array(repeating: .freeSpace, count: totalCells)
        }

        let freeTokens = segments.first(where: { $0.kind == .freeSpace })?.tokens ?? 0
        let freeRatio = Double(freeTokens) / Double(contextWindow)
        let keepFreeCell = freeTokens > 0 && freeRatio >= 0.005 && totalCells > occupied.count
        let maxOccupiedCells = keepFreeCell ? (totalCells - 1) : totalCells

        let rawCells = occupied.map { segment in
            Double(segment.tokens) / Double(contextWindow) * Double(totalCells)
        }

        var counts = rawCells.map { max(1, Int($0.rounded())) }
        var sum = counts.reduce(0, +)

        if sum > maxOccupiedCells {
            // Trim cells from segments that sit furthest above their raw share,
            // preserving at least 1 cell per non-zero occupied segment when possible.
            while sum > maxOccupiedCells {
                var bestIndex: Int?
                var bestExcess = -Double.infinity
                for index in counts.indices where counts[index] > 1 {
                    let excess = Double(counts[index]) - rawCells[index]
                    if excess > bestExcess {
                        bestExcess = excess
                        bestIndex = index
                    }
                }
                guard let index = bestIndex else { break }
                counts[index] -= 1
                sum -= 1
            }

            // Extreme edge case: more occupied segments than available cells.
            while sum > maxOccupiedCells {
                guard let index = counts.indices.last(where: { counts[$0] > 0 }) else { break }
                counts[index] -= 1
                sum -= 1
            }
        } else if freeTokens == 0, sum < totalCells {
            // Window is 100% full: fill remaining cells using largest-remainder order.
            while sum < totalCells {
                var bestIndex = 0
                var bestDeficit = -Double.infinity
                for index in counts.indices {
                    let deficit = rawCells[index] - Double(counts[index])
                    if deficit > bestDeficit {
                        bestDeficit = deficit
                        bestIndex = index
                    }
                }
                counts[bestIndex] += 1
                sum += 1
            }
        }

        var cells: [ContextBudgetSegmentKind] = []
        cells.reserveCapacity(totalCells)
        for (segment, count) in zip(occupied, counts) where count > 0 {
            cells.append(contentsOf: repeatElement(segment.kind, count: count))
        }
        if cells.count < totalCells {
            cells.append(contentsOf: repeatElement(.freeSpace, count: totalCells - cells.count))
        } else if cells.count > totalCells {
            cells = Array(cells.prefix(totalCells))
        }
        return cells
    }

    /// Compact token display matching the context budget table:
    /// `420`, `1.1k`, `3.9k`, `12k`, `54k`, `994k`, `1.0M`.
    public static func formatCompactTokens(_ count: Int) -> String {
        let clamped = max(0, count)
        if clamped < 1_000 {
            return "\(clamped)"
        }
        if clamped < 10_000 {
            return String(format: "%.1fk", Double(clamped) / 1_000)
                .replacingOccurrences(of: ".0k", with: "k")
        }
        if clamped < 999_500 {
            return "\(Int((Double(clamped) / 1_000).rounded()))k"
        }
        return String(format: "%.1fM", Double(clamped) / 1_000_000)
    }

    /// Single-decimal percentage with aligned tabular digits: `0.1%`, `3.6%`, `94.8%`, `100%`.
    public static func formatPercent(_ value: Double) -> String {
        guard value.isFinite else { return "0.0%" }
        let clamped = min(max(value, 0), 100)
        if clamped >= 99.95 {
            return "100%"
        }
        return String(format: "%.1f%%", clamped)
    }

    // MARK: - Private helpers

    private static func positive(_ value: Int?) -> Int? {
        guard let value, value > 0 else { return nil }
        return value
    }

    private static func percentage(tokens: Int, window: Int) -> Double {
        guard window > 0 else { return 0 }
        return min(max(Double(max(0, tokens)) / Double(window) * 100.0, 0), 100)
    }

    private static func buildBreakdownSegments(
        budget: PiContextBudget,
        measuredTokens: Int?,
        window: Int
    ) -> [ContextBudgetSegment] {
        func usage(for category: PiContextCategory) -> (tokens: Int, itemCount: Int) {
            let matching = budget.request.categories.filter { $0.category == category }
            let tokens = matching.reduce(0) { $0 + max(0, $1.tokens) }
            let items = matching.reduce(0) { $0 + $1.items.count }
            return (tokens, items)
        }

        let sys = usage(for: .systemPrompt)
        let sysTools = usage(for: .systemTools)
        let mcp = usage(for: .mcpTools)
        let skills = usage(for: .skills)
        let memory = usage(for: .memoryFiles)
        let estimatedMessages = usage(for: .messages)

        let staticTokens = sys.tokens + sysTools.tokens + mcp.tokens + skills.tokens + memory.tokens
        let reconciledMessagesTokens: Int
        let reconciledTotalTokens: Int
        if let measuredTokens, measuredTokens > staticTokens {
            // Reconcile Messages against provider-measured context tokens (mirroring
            // pi-plugin-starline) so the category rows sum cleanly to the headline usage.
            reconciledMessagesTokens = measuredTokens - staticTokens
            reconciledTotalTokens = measuredTokens
        } else {
            reconciledMessagesTokens = estimatedMessages.tokens
            reconciledTotalTokens = staticTokens + estimatedMessages.tokens
        }

        var result: [ContextBudgetSegment] = []

        if sys.tokens > 0 {
            result.append(ContextBudgetSegment(
                kind: .systemPrompt,
                tokens: sys.tokens,
                percent: percentage(tokens: sys.tokens, window: window),
                itemCount: sys.itemCount
            ))
        }
        if sysTools.tokens > 0 {
            result.append(ContextBudgetSegment(
                kind: .tools,
                tokens: sysTools.tokens,
                percent: percentage(tokens: sysTools.tokens, window: window),
                itemCount: sysTools.itemCount
            ))
        }
        if mcp.tokens > 0 {
            result.append(ContextBudgetSegment(
                kind: .mcpTools,
                tokens: mcp.tokens,
                percent: percentage(tokens: mcp.tokens, window: window),
                itemCount: mcp.itemCount
            ))
        }
        if skills.tokens > 0 {
            result.append(ContextBudgetSegment(
                kind: .skills,
                tokens: skills.tokens,
                percent: percentage(tokens: skills.tokens, window: window),
                itemCount: skills.itemCount
            ))
        }
        if memory.tokens > 0 {
            result.append(ContextBudgetSegment(
                kind: .memoryFiles,
                tokens: memory.tokens,
                percent: percentage(tokens: memory.tokens, window: window),
                itemCount: memory.itemCount
            ))
        }
        if reconciledMessagesTokens > 0 {
            result.append(ContextBudgetSegment(
                kind: .messages,
                tokens: reconciledMessagesTokens,
                percent: percentage(tokens: reconciledMessagesTokens, window: window),
                itemCount: estimatedMessages.itemCount
            ))
        }
        if budget.reserveTokens > 0 {
            result.append(ContextBudgetSegment(
                kind: .reserve,
                tokens: budget.reserveTokens,
                percent: percentage(tokens: budget.reserveTokens, window: window)
            ))
        }

        let freeTokens: Int
        if let measuredTokens, measuredTokens > staticTokens {
            freeTokens = max(0, window - reconciledTotalTokens - budget.reserveTokens)
        } else {
            freeTokens = budget.freeTokens
                ?? max(0, window - reconciledTotalTokens - budget.reserveTokens)
        }
        result.append(ContextBudgetSegment(
            kind: .freeSpace,
            tokens: freeTokens,
            percent: percentage(tokens: freeTokens, window: window)
        ))
        return result
    }

    private static func buildFallbackSegments(
        usedTokens: Int,
        window: Int
    ) -> [ContextBudgetSegment] {
        var result: [ContextBudgetSegment] = []
        if usedTokens > 0 {
            result.append(ContextBudgetSegment(
                kind: .used,
                tokens: usedTokens,
                percent: percentage(tokens: usedTokens, window: window)
            ))
        }
        let freeTokens = max(0, window - usedTokens)
        result.append(ContextBudgetSegment(
            kind: .freeSpace,
            tokens: freeTokens,
            percent: percentage(tokens: freeTokens, window: window)
        ))
        return result
    }
}
