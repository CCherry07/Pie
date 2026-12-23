//
//  UsageBudgetSettingsView.swift
//  PiCode
//
//  Settings panel for cross-session token consumption and spend budget gate
//  (`~/.pi/agent/budget.json` + read-only `~/.pi/agent/budget.db`).
//

import Charts
import Observation
import SwiftUI

// MARK: - View Model

@Observable
@MainActor
final class UsageBudgetModel {
    private(set) var configState: UsageBudgetConfigState = .absent
    private(set) var ledgerData = UsageBudgetLedgerData()
    private(set) var ledgerError: String?
    private(set) var snapshot = UsageBudgetSnapshot.empty(range: .currentCycle)
    private(set) var oauthSubscriptionProviders: Set<String> = []
    private(set) var availableProviderSuggestions: [String] = []
    private(set) var isSyncing = false

    @ObservationIgnored private var reloadGeneration: UInt64 = 0

    var selectedRange: UsageBudgetRange = .currentCycle {
        didSet { rebuildSnapshot() }
    }
    var selectedDimension: UsageBudgetBreakdownDimension = .provider
    var selectedMetric: UsageBudgetMetricMode = .cost

    var statusMessage: String?
    var lastError: String?

    private let configStore: UsageBudgetConfigStore
    private let ledgerReader: UsageBudgetLedgerReader
    private let authFileURL: URL

    init(
        configStore: UsageBudgetConfigStore = UsageBudgetConfigStore(),
        ledgerReader: UsageBudgetLedgerReader = UsageBudgetLedgerReader(),
        authFileURL: URL = PiPaths.authFile
    ) {
        self.configStore = configStore
        self.ledgerReader = ledgerReader
        self.authFileURL = authFileURL
    }

    var config: UsageBudgetConfig? { configState.config }

    var isMalformed: Bool {
        if case .malformed = configState { return true }
        return false
    }

    var malformedDetail: String? {
        if case .malformed(let detail) = configState { return detail }
        return nil
    }

    var configURL: URL { configStore.url }
    var databaseURL: URL { ledgerReader.url }

    var statusKind: BudgetStatusKind {
        if isMalformed { return .error }
        guard let config else { return .inactive }
        if config.isGateActive { return .gateActive }
        if config.trackUsage { return .trackingOnly }
        return .inactive
    }

    enum BudgetStatusKind: Equatable {
        case inactive
        case trackingOnly
        case gateActive
        case error

        var label: LocalizedStringKey {
            switch self {
            case .inactive: return "Inactive"
            case .trackingOnly: return "Tracking Only"
            case .gateActive: return "Gate Active"
            case .error: return "Config Error"
            }
        }

        var symbol: String {
            switch self {
            case .inactive: return "clock-01"
            case .trackingOnly: return "chart-01"
            case .gateActive: return "checkmark-circle-01"
            case .error: return "alert-01"
            }
        }

        var tint: Color {
            switch self {
            case .inactive: return .secondary
            case .trackingOnly: return .blue
            case .gateActive: return .green
            case .error: return .red
            }
        }
    }

    func reload() {
        configState = configStore.loadState()
        oauthSubscriptionProviders = UsageBudgetSubscriptionDetector.oauthProviders(authFileURL: authFileURL)
        do {
            ledgerData = try ledgerReader.readAll()
            ledgerError = nil
        } catch {
            ledgerData = UsageBudgetLedgerData()
            ledgerError = error.localizedDescription
        }
        rebuildSnapshot()
    }

    /// Loads `budget.json`, OAuth provider state, `budget.db`, and aggregates
    /// the initial snapshot off `@MainActor` so opening Settings → Usage never
    /// blocks the UI thread on SQLite scans.
    func reloadAsync() async {
        reloadGeneration &+= 1
        let expectedGen = reloadGeneration
        let configStore = self.configStore
        let ledgerReader = self.ledgerReader
        let authFileURL = self.authFileURL
        let range = self.selectedRange
        let nowMs = Int64((Date().timeIntervalSince1970 * 1000.0).rounded())

        let loaded = await Task.detached(priority: .userInitiated) {
            let configState = configStore.loadState()
            let oauthProviders = UsageBudgetSubscriptionDetector.oauthProviders(authFileURL: authFileURL)
            let ledgerData: UsageBudgetLedgerData
            let ledgerError: String?
            do {
                ledgerData = try ledgerReader.readAll()
                ledgerError = nil
            } catch {
                ledgerData = UsageBudgetLedgerData()
                ledgerError = error.localizedDescription
            }
            let snapshot = UsageBudgetSnapshot.build(
                config: configState.config,
                events: ledgerData.events,
                calibrations: ledgerData.calibrations,
                alertLatches: ledgerData.alertLatches,
                range: range,
                nowMs: nowMs
            )
            let suggestions = Self.computeProviderSuggestions(
                knownProviders: snapshot.knownProviders,
                configuredProviders: configState.config?.providers.keys.map { $0 } ?? [],
                oauthProviders: oauthProviders
            )
            return (configState, oauthProviders, ledgerData, ledgerError, snapshot, suggestions)
        }.value

        guard reloadGeneration == expectedGen else { return }
        configState = loaded.0
        oauthSubscriptionProviders = loaded.1
        ledgerData = loaded.2
        ledgerError = loaded.3
        snapshot = loaded.4
        availableProviderSuggestions = loaded.5
    }

    func rebuildSnapshot(nowMs: Int64 = Int64((Date().timeIntervalSince1970 * 1000.0).rounded())) {
        snapshot = UsageBudgetSnapshot.build(
            config: config,
            events: ledgerData.events,
            calibrations: ledgerData.calibrations,
            alertLatches: ledgerData.alertLatches,
            range: selectedRange,
            nowMs: nowMs
        )
        availableProviderSuggestions = Self.computeProviderSuggestions(
            knownProviders: snapshot.knownProviders,
            configuredProviders: config?.providers.keys.map { $0 } ?? [],
            oauthProviders: oauthSubscriptionProviders
        )
    }

    private nonisolated static func computeProviderSuggestions(
        knownProviders: [String],
        configuredProviders: [String],
        oauthProviders: Set<String>
    ) -> [String] {
        var ids = Set(knownProviders)
        for p in ProviderRegistry.providers() where !p.id.isEmpty {
            ids.insert(p.id)
        }
        ids.formUnion(configuredProviders)
        ids.formUnion(UsageBudgetSubscriptionDetector.staticProviders)
        ids.formUnion(oauthProviders)
        return ids.sorted()
    }

    func isSubscriptionProvider(_ providerId: String) -> Bool {
        UsageBudgetSubscriptionDetector.staticProviders.contains(providerId)
            || oauthSubscriptionProviders.contains(providerId)
    }

    // MARK: - Config Mutations

    func updateConfig(_ mutate: (inout UsageBudgetConfig) throws -> Void, successMessage: String? = nil) {
        lastError = nil
        statusMessage = nil
        do {
            let updated = try configStore.update(mutate)
            configState = .valid(updated)
            rebuildSnapshot()
            if let successMessage {
                statusMessage = successMessage
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func replaceMalformedConfig(with config: UsageBudgetConfig) {
        lastError = nil
        statusMessage = nil
        do {
            let saved = try configStore.replaceConfig(config)
            configState = .valid(saved)
            rebuildSnapshot()
            statusMessage = L10n.string("Replaced budget.json with a fresh configuration.")
        } catch {
            lastError = error.localizedDescription
        }
    }

    func setTrackUsage(_ enabled: Bool) {
        updateConfig { cfg in
            cfg.trackUsage = enabled
        }
    }

    func setGateEnabled(_ enabled: Bool) {
        updateConfig { cfg in
            if enabled && !cfg.hasRules {
                throw UsageBudgetServiceError.syncFailed(
                    L10n.string("Add a global or provider budget rule before enabling the budget gate.")
                )
            }
            cfg.enabled = enabled
            if enabled {
                cfg.trackUsage = true
            }
        }
    }

    func saveRule(_ rule: UsageBudgetRule, providerId: String?) {
        let trimmedProvider = providerId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let message: String
        if let trimmedProvider, !trimmedProvider.isEmpty {
            message = L10n.string("Saved budget rule for \(trimmedProvider).")
        } else {
            message = L10n.string("Saved global budget rule.")
        }
        updateConfig({ cfg in
            cfg.enabled = true
            cfg.trackUsage = true
            if let trimmedProvider, !trimmedProvider.isEmpty {
                cfg.providers[trimmedProvider] = rule
            } else {
                cfg.global = rule
            }
        }, successMessage: message)
    }

    func removeRule(providerId: String?) {
        updateConfig { cfg in
            if let providerId {
                cfg.providers.removeValue(forKey: providerId)
            } else {
                cfg.global = nil
            }
            if !cfg.hasRules {
                cfg.enabled = false
            }
        }
    }

    func setWarnAt(_ value: Double) {
        updateConfig { cfg in
            cfg.warnAt = value
        }
    }

    func setTimezone(_ identifier: String?) {
        updateConfig { cfg in
            cfg.timezone = identifier
        }
    }

    func setUnpricedPolicy(_ policy: UsageBudgetUnpricedPolicy) {
        updateConfig { cfg in
            cfg.unpricedModels = policy
        }
    }

    // MARK: - Sync via `pi-rs` (Decision 3B)

    func syncCycleSpend(
        actualUsd: Double,
        providerId: String?,
        activeController: PiSessionController?,
        installation: PiInstallation?
    ) async -> Bool {
        isSyncing = true
        lastError = nil
        statusMessage = nil
        defer { isSyncing = false }

        do {
            let message = try await UsageBudgetSyncService.syncViaPi(
                actualUsd: actualUsd,
                providerId: providerId,
                activeController: activeController,
                installation: installation
            )
            statusMessage = message
            await reloadAsync()
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }
}

// MARK: - Settings View

struct UsageBudgetSettingsView: View {
    @Bindable var state: AppState
    @Environment(\.locale) private var locale
    @State private var model = UsageBudgetModel()
    @State private var editingRuleTarget: RuleSheetTarget?
    @State private var isSyncSheetPresented = false
    @State private var confirmReplaceMalformed = false
    @State private var pendingRuleDeletion: RuleDeletionTarget?

    struct RuleSheetTarget: Identifiable {
        var id: String { providerId ?? "__global__" }
        var providerId: String?
        var existingRule: UsageBudgetRule?
        var isNewProvider: Bool
    }

    struct RuleDeletionTarget: Identifiable {
        var id: String { providerId ?? "__global__" }
        var providerId: String?
        var label: String
    }

    private var liveBudgetStatusText: String? {
        state.activeController?.extensionStatuses["budget"]
    }

    var body: some View {
        let _ = locale
        SettingsPage {
            headerToolbar
            alertsSection
            overviewSection
            breakdownSection
            rulesSection
            policyAndStorageSection
        }
        .task {
            await model.reloadAsync()
        }
        .sheet(item: $editingRuleTarget) { target in
            BudgetRuleSheet(
                target: target,
                timeZoneID: model.config?.timezone,
                providerSuggestions: model.availableProviderSuggestions,
                isSubscription: { model.isSubscriptionProvider($0) },
                onSave: { rule, providerId in
                    model.saveRule(rule, providerId: providerId)
                }
            )
        }
        .sheet(isPresented: $isSyncSheetPresented) {
            BudgetSyncSheet(
                evaluatedRules: model.snapshot.evaluatedRules,
                isSyncing: model.isSyncing,
                onSync: { actualUsd, providerId in
                    await model.syncCycleSpend(
                        actualUsd: actualUsd,
                        providerId: providerId,
                        activeController: state.activeController,
                        installation: state.installation
                    )
                }
            )
        }
        .confirmationDialog(
            "Replace malformed budget.json?",
            isPresented: $confirmReplaceMalformed,
            titleVisibility: .visible
        ) {
            Button("Replace with Fresh Config", role: .destructive) {
                model.replaceMalformedConfig(with: UsageBudgetConfig(enabled: false, trackUsage: true))
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The existing budget.json cannot be parsed. Replacing it will overwrite its contents with a clean tracking-only config.")
        }
        .confirmationDialog(
            "Remove budget rule?",
            isPresented: Binding(
                get: { pendingRuleDeletion != nil },
                set: { if !$0 { pendingRuleDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = pendingRuleDeletion {
                Button("Remove", role: .destructive) {
                    model.removeRule(providerId: target.providerId)
                    pendingRuleDeletion = nil
                }
            }
            Button("Cancel", role: .cancel) { pendingRuleDeletion = nil }
        } message: {
            if let target = pendingRuleDeletion {
                Text("Remove the spend limit rule for \(target.label). Recorded ledger history will be kept.")
            }
        }
    }

    // MARK: - Header

    private var headerToolbar: some View {
        SettingsAdaptiveBar(horizontalSpacing: 12, verticalSpacing: 8) {
            SettingsGlassSegmentedControl(
                selection: $model.selectedRange,
                options: UsageBudgetRange.allCases
            ) { range in
                switch range {
                case .currentCycle: return L10n.string("Current Cycle")
                case .last7Days: return L10n.string("7d")
                case .last30Days: return L10n.string("30d")
                case .allTime: return L10n.string("All")
                }
            }
        } trailing: {
            HStack(spacing: 8) {
                StatusPill(
                    text: model.statusKind.label,
                    systemImage: model.statusKind.symbol,
                    tint: model.statusKind.tint
                )

                Button {
                    Task { await model.reloadAsync() }
                } label: {
                    HugeIcon(name: "refresh")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.settingsPill)
                .help(L10n.string("Reload budget.json and budget.db"))
            }
        }
    }

    // MARK: - Conditional Banners

    @ViewBuilder
    private var alertsSection: some View {
        if let detail = model.malformedDetail {
            SettingsGlassBar(tint: .red) {
                HStack(spacing: 12) {
                    HugeIcon(name: "alert-01")
                        .foregroundStyle(.red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("budget.json has errors (fail-closed)")
                            .font(.system(size: 13, weight: .semibold))
                        Text(verbatim: detail)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                    Spacer(minLength: 8)
                    Button("Reveal") { WorkspaceLauncher.reveal(model.configURL.path) }
                        .buttonStyle(.settingsPill)
                    Button("Replace…") { confirmReplaceMalformed = true }
                        .buttonStyle(.settingsPillDestructive)
                }
            }
        }

        if let ledgerError = model.ledgerError {
            SettingsGlassBar(tint: .orange) {
                HStack(spacing: 12) {
                    HugeIcon(name: "alert-01")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Could not read budget.db")
                            .font(.system(size: 13, weight: .semibold))
                        Text(verbatim: ledgerError)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    Button("Reveal") { WorkspaceLauncher.reveal(model.databaseURL.path) }
                        .buttonStyle(.settingsPill)
                }
            }
        }

        if !model.snapshot.unpricedModels.isEmpty {
            SettingsGlassBar(tint: .orange) {
                HStack(spacing: 10) {
                    HugeIcon(name: "alert-01")
                        .foregroundStyle(.orange)
                    Text(
                        verbatim: L10n.string(
                            "Unpriced model(s) reported $0.00 (tokens recorded, spend not deducted): \(model.snapshot.unpricedModels.joined(separator: ", "))"
                        )
                    )
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }

        if let error = model.lastError {
            SettingsGlassBar(tint: .red) {
                Label(verbatim: error, huge: "alert-01")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }
        } else if let status = model.statusMessage {
            SettingsGlassBar(tint: .green) {
                Label(verbatim: status, huge: "checkmark-circle-01")
                    .font(.system(size: 12))
                    .foregroundStyle(.green)
            }
        }
    }

    // MARK: - Overview Section

    private var overviewSection: some View {
        SettingsSection("Overview") {
            if model.statusKind == .inactive && !model.snapshot.hasAnyActivity {
                emptyOverviewBlock
            } else {
                if let config = model.config, config.isGateActive, !model.snapshot.evaluatedRules.isEmpty {
                    ForEach(model.snapshot.evaluatedRules) { evaluated in
                        ruleProgressBlock(evaluated, warnAt: config.warnAt)
                    }
                } else {
                    trackingSummaryBlock
                }

                if model.snapshot.subscriptionCalls > 0 || model.snapshot.subscriptionTokens.totalTokens > 0 {
                    subscriptionStripBlock
                }
            }
        }
    }

    private var emptyOverviewBlock: some View {
        SettingsBlock {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    HugeIcon(name: "chart-01")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Usage & budget tracking is off")
                            .font(.system(size: 14, weight: .semibold))
                        Text("Enable tracking to record cross-session tokens and API spend across Pie, CLI, subagents, compactions, and Daemon — with optional dollar spend caps.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 10) {
                    Button("Set Monthly Budget…") {
                        editingRuleTarget = RuleSheetTarget(
                            providerId: nil,
                            existingRule: defaultMonthlyRule(),
                            isNewProvider: false
                        )
                    }
                    .buttonStyle(.settingsPillProminent)
                    .disabled(model.isMalformed)

                    Button("Enable Tracking Only") {
                        model.setTrackUsage(true)
                    }
                    .buttonStyle(.settingsPill)
                    .disabled(model.isMalformed)
                }
            }
        }
    }

    private func ruleProgressBlock(_ evaluated: UsageBudgetEvaluatedRule, warnAt: Double) -> some View {
        let nowMs = Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
        let isGlobal = evaluated.providerId == nil
        let barTint = utilizationColor(evaluated.cycleUtilization, warnAt: warnAt)

        return SettingsBlock {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: evaluated.label)
                        .font(.system(size: 14, weight: .semibold))
                    cycleBadge(for: evaluated.resolvedCycle, nowMs: nowMs)
                    Spacer(minLength: 8)
                    if isGlobal, let liveText = liveBudgetStatusText, !liveText.isEmpty {
                        Text(verbatim: liveText)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(AppTheme.sidebarRowHighlight))
                    }
                    Button("Sync…") {
                        isSyncSheetPresented = true
                    }
                    .buttonStyle(.settingsPill)
                    .disabled(model.isMalformed || !isActiveCycle(evaluated.resolvedCycle))

                    Button("Edit") {
                        editingRuleTarget = RuleSheetTarget(
                            providerId: evaluated.providerId,
                            existingRule: evaluated.rule,
                            isNewProvider: false
                        )
                    }
                    .buttonStyle(.settingsPill)
                    .disabled(model.isMalformed)
                }

                // Primary USD headline
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: UsageBudgetFormatting.formatUSD(evaluated.cycleSpend))
                        .font(.system(size: 24, weight: .semibold).monospacedDigit())
                        .foregroundStyle(barTint == .green ? Color.primary : barTint)
                    Text(verbatim: "/ \(UsageBudgetFormatting.formatUSD(evaluated.rule.limitUsd))")
                        .font(.system(size: 14, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(verbatim: "(\(String(format: "%.1f%%", min(999, evaluated.cycleUtilization * 100))))")
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(
                        verbatim: evaluated.isCappedByWindow
                            ? L10n.string("Remaining \(UsageBudgetFormatting.formatUSD(evaluated.effectiveRemaining)) (capped by window)")
                            : L10n.string("Remaining \(UsageBudgetFormatting.formatUSD(evaluated.effectiveRemaining))")
                    )
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
                }

                BudgetThresholdProgressBar(
                    ratio: evaluated.cycleUtilization,
                    warnAt: warnAt,
                    tint: barTint
                )

                // Optional sliding pacing window bar
                if let window = evaluated.rule.window,
                   let wSpend = evaluated.windowSpend,
                   let wUtil = evaluated.windowUtilization {
                    let wTint = utilizationColor(wUtil, warnAt: warnAt)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(verbatim: L10n.string("Sliding \(window.length.description) window"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(
                                verbatim: "\(UsageBudgetFormatting.formatUSD(wSpend)) / \(UsageBudgetFormatting.formatUSD(window.limitUsd)) (\(String(format: "%.1f%%", min(999, wUtil * 100))))"
                            )
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(wTint == .green ? Color.secondary : wTint)
                        }
                        BudgetThresholdProgressBar(ratio: wUtil, warnAt: warnAt, tint: wTint, height: 6)
                    }
                    .padding(.top, 2)
                }

                // Secondary prominent Token line (Decision 2)
                tokenSummaryLine(tokens: evaluated.tokens, calls: evaluated.calls, calibrationDelta: evaluated.calibrationDelta)
            }
        }
    }

    private var trackingSummaryBlock: some View {
        SettingsBlock {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(rangeHeadline)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(verbatim: UsageBudgetFormatting.formatUSD(model.snapshot.meteredCostUsd))
                                .font(.system(size: 26, weight: .semibold).monospacedDigit())
                            Text(verbatim: L10n.string("\(UsageBudgetFormatting.formatCompactTokens(model.snapshot.meteredTokens.totalTokens)) tokens"))
                                .font(.system(size: 14, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Add Budget Limit…") {
                        editingRuleTarget = RuleSheetTarget(
                            providerId: nil,
                            existingRule: defaultMonthlyRule(),
                            isNewProvider: false
                        )
                    }
                    .buttonStyle(.settingsPillProminent)
                    .disabled(model.isMalformed)
                }

                tokenSummaryLine(
                    tokens: model.snapshot.meteredTokens,
                    calls: model.snapshot.meteredCalls,
                    calibrationDelta: 0
                )
            }
        }
    }

    private var subscriptionStripBlock: some View {
        SettingsBlock {
            HStack(spacing: 10) {
                StatusPill(text: "Subscription / OAuth", systemImage: "shield-01", tint: .secondary)
                Text(
                    verbatim: "\(model.snapshot.subscriptionCalls) calls · \(UsageBudgetFormatting.formatCompactTokens(model.snapshot.subscriptionTokens.totalTokens)) tok (↑ \(UsageBudgetFormatting.formatCompactTokens(model.snapshot.subscriptionTokens.totalInput)) ↓ \(UsageBudgetFormatting.formatCompactTokens(model.snapshot.subscriptionTokens.output)))"
                )
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text("Excluded from global cap")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func tokenSummaryLine(
        tokens: UsageBudgetTokenSummary,
        calls: Int,
        calibrationDelta: Double
    ) -> some View {
        HStack(spacing: 14) {
            HStack(spacing: 4) {
                Text("Tokens:")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(verbatim: UsageBudgetFormatting.formatCompactTokens(tokens.totalTokens))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
            }
            Text(verbatim: "↑ \(UsageBudgetFormatting.formatCompactTokens(tokens.totalInput))")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
                .help(
                    L10n.string(
                        "Input: \(UsageBudgetFormatting.formatCompactTokens(tokens.uncachedInput)) uncached · \(UsageBudgetFormatting.formatCompactTokens(tokens.cacheRead)) cache read · \(UsageBudgetFormatting.formatCompactTokens(tokens.cacheWrite)) cache write"
                    )
                )
            Text(verbatim: "↓ \(UsageBudgetFormatting.formatCompactTokens(tokens.output))")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
            if let hit = tokens.cacheHitPercent {
                Text(verbatim: L10n.string("Cache hit \(hit)%"))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if abs(calibrationDelta) >= 0.005 {
                Text(verbatim: L10n.string("Calibrated \(UsageBudgetFormatting.formatSignedUSD(calibrationDelta))"))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(verbatim: L10n.string("\(calls) calls"))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: - Breakdown Section

    private var breakdownSection: some View {
        SettingsSection("Consumption Breakdown") {
            SettingsBlock {
                SettingsAdaptiveBar(horizontalSpacing: 12, verticalSpacing: 8) {
                    SettingsGlassSegmentedControl(
                        selection: $model.selectedDimension,
                        options: UsageBudgetBreakdownDimension.allCases
                    ) { dim in
                        switch dim {
                        case .provider: return L10n.string("Provider")
                        case .model: return L10n.string("Model")
                        case .origin: return L10n.string("Origin")
                        case .daily: return L10n.string("Daily")
                        }
                    }
                } trailing: {
                    SettingsGlassSegmentedControl(
                        selection: $model.selectedMetric,
                        options: UsageBudgetMetricMode.allCases
                    ) { mode in
                        switch mode {
                        case .cost: return "$"
                        case .tokens: return L10n.string("Tokens")
                        }
                    }
                }
            }

            switch model.selectedDimension {
            case .provider:
                breakdownList(rows: model.snapshot.byProvider)
            case .model:
                breakdownList(rows: model.snapshot.byModel)
            case .origin:
                breakdownList(rows: model.snapshot.byOrigin)
            case .daily:
                dailyTrendBlock
            }
        }
    }

    @ViewBuilder
    private func breakdownList(rows: [UsageBudgetBreakdownRow]) -> some View {
        if rows.isEmpty {
            SettingsRow("No recorded usage in this range", detail: "Send a prompt while tracking or a budget rule is enabled to see usage here.")
        } else {
            let maxMetric: Double = rows.map { metricValue(for: $0) }.max() ?? 1
            SettingsBlock {
                VStack(alignment: .leading, spacing: 11) {
                    ForEach(rows) { row in
                        let value = metricValue(for: row)
                        let fraction = maxMetric > 0 ? min(1, max(0, value / maxMetric)) : 0
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                if let originKey = row.originKey {
                                    Image(systemName: UsageBudgetFormatting.originSymbolName(originKey))
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 14)
                                }
                                Text(verbatim: row.label)
                                    .font(.system(size: 13, weight: .medium))
                                    .lineLimit(1)
                                if let sub = row.subtitle, !sub.isEmpty {
                                    Text(verbatim: sub)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.tertiary)
                                }
                                if row.isSubscription {
                                    StatusPill(text: "Sub", systemImage: "shield-01", tint: .secondary)
                                }
                                if row.isUnpriced {
                                    StatusPill(text: "Unpriced", systemImage: "alert-01", tint: .orange)
                                }
                                Spacer(minLength: 8)
                                Text(verbatim: L10n.string("\(row.calls) calls"))
                                    .font(.system(size: 11.5).monospacedDigit())
                                    .foregroundStyle(.tertiary)
                                Text(
                                    verbatim: "↑ \(UsageBudgetFormatting.formatCompactTokens(row.tokens.totalInput)) ↓ \(UsageBudgetFormatting.formatCompactTokens(row.tokens.output))"
                                        + (row.tokens.cacheHitPercent.map { " · \($0)% cache" } ?? "")
                                )
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                                Text(verbatim: primaryMetricText(for: row))
                                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                                    .frame(minWidth: 64, alignment: .trailing)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(ContextBudgetPalette.barTrack)
                                    Capsule()
                                        .fill(row.isSubscription ? Color.secondary.opacity(0.45) : (row.isUnpriced ? Color.orange.opacity(0.75) : AppTheme.accent.opacity(0.8)))
                                        .frame(width: max(value > 0 ? 4 : 0, geo.size.width * fraction))
                                }
                            }
                            .frame(height: 5)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var dailyTrendBlock: some View {
        if model.snapshot.dailyTrend.isEmpty {
            SettingsRow("No daily activity in this range")
        } else {
            SettingsBlock {
                Chart(model.snapshot.dailyTrend) { point in
                    BarMark(
                        x: .value("Day", point.label),
                        y: .value(
                            model.selectedMetric == .cost ? "USD" : "Tokens",
                            model.selectedMetric == .cost ? point.costUsd : Double(point.totalTokens)
                        )
                    )
                    .foregroundStyle(AppTheme.accent.opacity(0.82))
                    .cornerRadius(4)
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(AppTheme.cardStroke)
                        AxisValueLabel {
                            if let raw = value.as(Double.self) {
                                if model.selectedMetric == .cost {
                                    Text(verbatim: UsageBudgetFormatting.formatUSD(raw))
                                        .font(.system(size: 10).monospacedDigit())
                                } else {
                                    Text(verbatim: UsageBudgetFormatting.formatCompactTokens(Int64(raw)))
                                        .font(.system(size: 10).monospacedDigit())
                                }
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks { value in
                        AxisValueLabel {
                            if let label = value.as(String.self) {
                                Text(verbatim: label)
                                    .font(.system(size: 10).monospacedDigit())
                            }
                        }
                    }
                }
                .frame(height: 170)
            }
        }
    }

    // MARK: - Rules Section

    private var rulesSection: some View {
        SettingsSection(
            "Budget Rules",
            caption: "Saved in budget.json and shared across Pie, CLI, subagents, compactions, and Daemon. Changes apply before the next turn."
        ) {
            SettingsRow(
                "Track token & spend usage",
                detail: "Record usage into budget.db even when no spend limit gate is enforced."
            ) {
                Toggle("", isOn: Binding(
                    get: { model.config?.isTrackingActive ?? false },
                    set: { model.setTrackUsage($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(model.isMalformed || (model.config?.isGateActive == true))
            }

            SettingsRow(
                "Enforce budget gate",
                detail: "Block new turns before sending when a cycle or sliding window limit reaches 100%."
            ) {
                Toggle("", isOn: Binding(
                    get: { model.config?.isGateActive ?? false },
                    set: { model.setGateEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(model.isMalformed || !(model.config?.hasRules ?? false))
            }

            if let globalRule = model.config?.global {
                SettingsRow(
                    "Global (paid APIs)",
                    verbatimDetail: ruleSummaryText(globalRule)
                ) {
                    HStack(spacing: 8) {
                        Button("Edit…") {
                            editingRuleTarget = RuleSheetTarget(providerId: nil, existingRule: globalRule, isNewProvider: false)
                        }
                        .buttonStyle(.settingsPill)
                        .disabled(model.isMalformed)

                        Button("Remove") {
                            pendingRuleDeletion = RuleDeletionTarget(providerId: nil, label: L10n.string("Global (paid APIs)"))
                        }
                        .buttonStyle(.settingsPill)
                        .disabled(model.isMalformed)
                    }
                }
            } else {
                SettingsRow(
                    "Global (paid APIs)",
                    detail: "One shared cap across all paid API providers (flat-rate subscriptions excluded)."
                ) {
                    Button("Set Global Rule…") {
                        editingRuleTarget = RuleSheetTarget(providerId: nil, existingRule: defaultMonthlyRule(), isNewProvider: false)
                    }
                    .buttonStyle(.settingsPillProminent)
                    .disabled(model.isMalformed)
                }
            }

            if let providers = model.config?.providers, !providers.isEmpty {
                ForEach(providers.keys.sorted(), id: \.self) { providerId in
                    if let rule = providers[providerId] {
                        SettingsRow(
                            verbatim: providerId,
                            verbatimDetail: ruleSummaryText(rule)
                        ) {
                            HStack(spacing: 8) {
                                if model.isSubscriptionProvider(providerId) {
                                    StatusPill(text: "Sub", systemImage: "shield-01", tint: .secondary)
                                }
                                Button("Edit…") {
                                    editingRuleTarget = RuleSheetTarget(providerId: providerId, existingRule: rule, isNewProvider: false)
                                }
                                .buttonStyle(.settingsPill)
                                .disabled(model.isMalformed)

                                Button("Remove") {
                                    pendingRuleDeletion = RuleDeletionTarget(providerId: providerId, label: providerId)
                                }
                                .buttonStyle(.settingsPill)
                                .disabled(model.isMalformed)
                            }
                        }
                    }
                }
            }

            SettingsRow("Provider-specific rule", detail: "Override or cap an individual provider (including subscription providers if desired).") {
                Button("Add Provider Rule…") {
                    editingRuleTarget = RuleSheetTarget(providerId: nil, existingRule: defaultMonthlyRule(), isNewProvider: true)
                }
                .buttonStyle(.settingsPill)
                .disabled(model.isMalformed)
            }
        }
    }

    // MARK: - Policy, Calibration & Storage Section

    private var policyAndStorageSection: some View {
        SettingsSection("Alerts, Calibration & Ledger") {
            SettingsRow(
                "Warning threshold",
                detail: "Highlight progress bars and fire one-time warnings at this share of the cap."
            ) {
                Dropdown(
                    selection: Binding(
                        get: { nearestWarnPercent(model.config?.warnAt ?? UsageBudgetConfig.defaultWarnAt) },
                        set: { model.setWarnAt(Double($0) / 100.0) }
                    ),
                    values: [50, 60, 70, 80, 90, 95],
                    label: { "\($0)%" }
                )
                .disabled(model.isMalformed)
            }

            SettingsRow(
                "Timezone",
                detail: "Used when converting YYYY-MM-DD cycle dates to local midnight boundaries."
            ) {
                Dropdown(
                    selection: Binding(
                        get: { model.config?.timezone ?? "" },
                        set: { model.setTimezone($0.isEmpty ? nil : $0) }
                    ),
                    options: timezoneOptions
                )
                .disabled(model.isMalformed)
            }

            SettingsRow(
                "Unpriced models",
                detail: "How to handle paid API models without configured pricing when a budget gate is active."
            ) {
                Dropdown(
                    selection: Binding(
                        get: { model.config?.unpricedModels ?? .warn },
                        set: { model.setUnpricedPolicy($0) }
                    ),
                    values: UsageBudgetUnpricedPolicy.allCases,
                    label: { policy in
                        switch policy {
                        case .warn: return L10n.string("Warn")
                        case .ignore: return L10n.string("Ignore")
                        case .block: return L10n.string("Block")
                        }
                    }
                )
                .disabled(model.isMalformed)
            }

            SettingsRow(
                "Invoice calibration",
                detail: "Reconcile the active cycle's ledger estimate with your provider billing portal via `/budget sync`."
            ) {
                Button("Sync to Invoice…") {
                    isSyncSheetPresented = true
                }
                .buttonStyle(.settingsPill)
                .disabled(model.isMalformed || !hasAnyActiveRule)
            }

            if !model.snapshot.calibrations.isEmpty {
                SettingsBlock {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Recent calibrations")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        ForEach(model.snapshot.calibrations.prefix(5)) { entry in
                            HStack(spacing: 8) {
                                Text(verbatim: entry.scopeKey)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                if let note = entry.note, !note.isEmpty {
                                    Text(verbatim: note)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(verbatim: UsageBudgetFormatting.formatSignedUSD(entry.deltaUsd))
                                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                                Text(verbatim: formatShortTimestamp(entry.timestampMs))
                                    .font(.system(size: 11.5).monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }

            SettingsRow(
                verbatim: "budget.json",
                verbatimDetail: model.configURL.path.abbreviatingHomeDirectory
            ) {
                Button("Reveal") { WorkspaceLauncher.reveal(model.configURL.path) }
                    .buttonStyle(.settingsPill)
            }

            SettingsRow(
                verbatim: "budget.db",
                verbatimDetail: model.databaseURL.path.abbreviatingHomeDirectory
            ) {
                Button("Reveal") { WorkspaceLauncher.reveal(model.databaseURL.path) }
                    .buttonStyle(.settingsPill)
            }
        }
    }

    // MARK: - Helpers

    private var hasAnyActiveRule: Bool {
        model.snapshot.evaluatedRules.contains { isActiveCycle($0.resolvedCycle) }
    }

    private func isActiveCycle(_ resolved: UsageBudgetResolvedCycle) -> Bool {
        if case .active = resolved { return true }
        return false
    }

    private var rangeHeadline: String {
        switch model.selectedRange {
        case .currentCycle:
            if let s = model.snapshot.rangeStartLabel, let e = model.snapshot.rangeEndLabel {
                return "\(s) ~ \(e)"
            }
            return L10n.string("Current Cycle")
        case .last7Days: return L10n.string("Last 7 days")
        case .last30Days: return L10n.string("Last 30 days")
        case .allTime: return L10n.string("All recorded time")
        }
    }

    private func defaultMonthlyRule() -> UsageBudgetRule {
        let tz = (try? UsageBudgetCycleResolver.resolveTimeZone(model.config?.timezone)) ?? .current
        let bounds = UsageBudgetCycleResolver.currentCalendarMonthBounds(timeZone: tz)
        return UsageBudgetRule(start: bounds.start, end: bounds.end, autoRenew: true, limitUsd: 200)
    }

    private func ruleSummaryText(_ rule: UsageBudgetRule) -> String {
        var parts = [
            "\(UsageBudgetFormatting.formatUSD(rule.limitUsd))",
            "\(rule.start) ~ \(rule.end)"
        ]
        if let window = rule.window {
            parts.append("\(window.length.description): \(UsageBudgetFormatting.formatUSD(window.limitUsd))")
        }
        parts.append(rule.autoRenew ? L10n.string("Auto-renew") : L10n.string("One-shot"))
        return parts.joined(separator: " · ")
    }

    private func metricValue(for row: UsageBudgetBreakdownRow) -> Double {
        model.selectedMetric == .cost ? row.costUsd : Double(row.tokens.totalTokens)
    }

    private func primaryMetricText(for row: UsageBudgetBreakdownRow) -> String {
        if model.selectedMetric == .cost {
            return UsageBudgetFormatting.formatUSD(row.costUsd)
        }
        return "\(UsageBudgetFormatting.formatCompactTokens(row.tokens.totalTokens)) tok"
    }

    private func utilizationColor(_ ratio: Double, warnAt: Double) -> Color {
        if ratio >= 1.0 { return .red }
        if ratio >= warnAt { return .orange }
        return .green
    }

    private func nearestWarnPercent(_ value: Double) -> Int {
        let pct = Int((value * 100.0).rounded())
        let options = [50, 60, 70, 80, 90, 95]
        return options.min(by: { abs($0 - pct) < abs($1 - pct) }) ?? 80
    }

    private var timezoneOptions: [Dropdown<String>.Option] {
        var presets = [
            Dropdown<String>.Option(label: L10n.string("System local"), value: ""),
            .init(label: "UTC", value: "UTC"),
            .init(label: "Asia/Shanghai", value: "Asia/Shanghai"),
            .init(label: "Asia/Tokyo", value: "Asia/Tokyo"),
            .init(label: "America/Los_Angeles", value: "America/Los_Angeles"),
            .init(label: "America/New_York", value: "America/New_York"),
            .init(label: "Europe/London", value: "Europe/London")
        ]
        if let current = model.config?.timezone,
           !current.isEmpty,
           !presets.contains(where: { $0.value == current }) {
            presets.append(.init(label: current, value: current))
        }
        return presets
    }

    @ViewBuilder
    private func cycleBadge(for resolved: UsageBudgetResolvedCycle, nowMs: Int64) -> some View {
        switch resolved {
        case .active(let cycle):
            let daysLeft = cycle.daysLeft(from: nowMs)
            Text(verbatim: L10n.string("\(cycle.startLabel) ~ \(cycle.endLabel) · \(daysLeft)d left"))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
        case .scheduled(_, let startLabel):
            StatusPill(text: "Starts \(startLabel)", systemImage: "clock-01", tint: .secondary)
        case .expired(_, let endedLabel):
            StatusPill(text: "Ended \(endedLabel)", systemImage: "alert-01", tint: .red)
        }
    }

    private func formatShortTimestamp(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let fmt = DateFormatter()
        fmt.dateFormat = "MM/dd HH:mm"
        return fmt.string(from: date)
    }
}

// MARK: - Progress Bar with Warning Threshold Tick

private struct BudgetThresholdProgressBar: View {
    var ratio: Double
    var warnAt: Double
    var tint: Color
    var height: CGFloat = 8

    var body: some View {
        let clampedFill = min(1.0, max(0.0, ratio.isFinite ? ratio : 0))
        let clampedTick = min(0.99, max(0.01, warnAt.isFinite ? warnAt : 0.8))

        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(ContextBudgetPalette.barTrack)
                Capsule()
                    .fill(tint.opacity(0.88))
                    .frame(width: max(clampedFill > 0 ? height : 0, geo.size.width * clampedFill))
                Rectangle()
                    .fill(Color.primary.opacity(0.28))
                    .frame(width: 1.5, height: height + 4)
                    .offset(x: geo.size.width * clampedTick - 0.75)
            }
        }
        .frame(height: height)
    }
}

// MARK: - Rule Editor Sheet

private struct BudgetRuleSheet: View {
    var target: UsageBudgetSettingsView.RuleSheetTarget
    var timeZoneID: String?
    var providerSuggestions: [String]
    var isSubscription: (String) -> Bool
    var onSave: (UsageBudgetRule, String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    @State private var providerIdText: String = ""
    @State private var startDate: String = ""
    @State private var endDate: String = ""
    @State private var autoRenew: Bool = true
    @State private var limitUsdText: String = "200"
    @State private var useWindow: Bool = false
    @State private var windowLengthText: String = "7d"
    @State private var windowLimitText: String = "50"
    @State private var validationError: String?

    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(sheetTitle)
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
            }

            VStack(alignment: .leading, spacing: 12) {
                if target.isNewProvider {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Provider ID")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            TextField("e.g. anthropic, openai", text: $providerIdText)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.callout, design: .monospaced))
                            if !providerSuggestions.isEmpty {
                                Menu("Pick…") {
                                    ForEach(providerSuggestions, id: \.self) { id in
                                        Button {
                                            providerIdText = id
                                        } label: {
                                            Text(verbatim: isSubscription(id) ? "\(id) (sub)" : id)
                                        }
                                    }
                                }
                                .fixedSize()
                            }
                        }
                    }
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Start (YYYY-MM-DD)")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField(text: $startDate, prompt: Text(verbatim: "2026-12-01")) { EmptyView() }
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.callout, design: .monospaced))
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("End (inclusive)")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField(text: $endDate, prompt: Text(verbatim: "2026-12-31")) { EmptyView() }
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.callout, design: .monospaced))
                    }
                }

                HStack(spacing: 8) {
                    Button("Current Month") {
                        let tz = (try? UsageBudgetCycleResolver.resolveTimeZone(timeZoneID)) ?? .current
                        let bounds = UsageBudgetCycleResolver.currentCalendarMonthBounds(timeZone: tz)
                        startDate = bounds.start
                        endDate = bounds.end
                        autoRenew = true
                    }
                    .buttonStyle(.settingsPill)

                    Toggle("Auto-renew cycle", isOn: $autoRenew)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 12.5))
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("Cycle limit (USD)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField(text: $limitUsdText, prompt: Text(verbatim: "200")) { EmptyView() }
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.callout, design: .monospaced))
                }

                Divider()

                Toggle("Enable sliding pacing window", isOn: $useWindow)
                    .toggleStyle(.switch)
                    .font(.system(size: 13, weight: .medium))

                if useWindow {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Window length (<N>h or <N>d)")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            HStack(spacing: 6) {
                                TextField(text: $windowLengthText, prompt: Text(verbatim: "7d")) { EmptyView() }
                                    .labelsHidden()
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(.callout, design: .monospaced))
                                Menu("Preset") {
                                    ForEach(["24h", "3d", "5d", "7d", "14d"], id: \.self) { preset in
                                        Button(preset) { windowLengthText = preset }
                                    }
                                }
                                .fixedSize()
                            }
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Window limit (USD)")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            TextField(text: $windowLimitText, prompt: Text(verbatim: "50")) { EmptyView() }
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.callout, design: .monospaced))
                        }
                    }
                }
            }

            if let validationError {
                Label(verbatim: validationError, huge: "alert-01")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.settingsPill)
                    .keyboardShortcut(.cancelAction)
                Button("Save Rule") { commit() }
                    .buttonStyle(.settingsPillProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 440)
        .onAppear {
            providerIdText = target.providerId ?? ""
            if let existing = target.existingRule {
                startDate = existing.start
                endDate = existing.end
                autoRenew = existing.autoRenew
                limitUsdText = formatNumberForInput(existing.limitUsd)
                if let win = existing.window {
                    useWindow = true
                    windowLengthText = win.length.description
                    windowLimitText = formatNumberForInput(win.limitUsd)
                }
            } else {
                let tz = (try? UsageBudgetCycleResolver.resolveTimeZone(timeZoneID)) ?? .current
                let bounds = UsageBudgetCycleResolver.currentCalendarMonthBounds(timeZone: tz)
                startDate = bounds.start
                endDate = bounds.end
            }
        }
    }

    private var sheetTitle: LocalizedStringKey {
        if target.isNewProvider { return "Add Provider Budget Rule" }
        if let providerId = target.providerId {
            return "Edit Budget Rule (\(providerId))"
        }
        return "Global Budget Rule"
    }

    private func formatNumberForInput(_ value: Double) -> String {
        if value == value.rounded() {
            return String(Int(value))
        }
        return String(format: "%.2f", value)
    }

    private func commit() {
        validationError = nil
        let targetProvider: String? = target.isNewProvider
            ? providerIdText.trimmingCharacters(in: .whitespacesAndNewlines)
            : target.providerId
        if target.isNewProvider && (targetProvider?.isEmpty ?? true) {
            validationError = L10n.string("Enter a provider ID.")
            return
        }
        guard let limitUsd = Double(limitUsdText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "$", with: "")),
              limitUsd.isFinite, limitUsd >= 0 else {
            validationError = L10n.string("Cycle limit must be a non-negative USD number.")
            return
        }

        var windowRule: UsageBudgetWindowRule?
        if useWindow {
            guard let length = UsageBudgetWindowDuration(parsing: windowLengthText) else {
                validationError = L10n.string("Window length must look like 24h, 3d, 7d, or 14d.")
                return
            }
            guard let winLimit = Double(windowLimitText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "$", with: "")),
                  winLimit.isFinite, winLimit >= 0 else {
                validationError = L10n.string("Window limit must be a non-negative USD number.")
                return
            }
            windowRule = UsageBudgetWindowRule(length: length, limitUsd: winLimit)
        }

        let rule = UsageBudgetRule(
            start: startDate.trimmingCharacters(in: .whitespacesAndNewlines),
            end: endDate.trimmingCharacters(in: .whitespacesAndNewlines),
            autoRenew: autoRenew,
            limitUsd: limitUsd,
            window: windowRule
        )
        do {
            let tz = try UsageBudgetCycleResolver.resolveTimeZone(timeZoneID)
            _ = try UsageBudgetCycleResolver.resolve(rule: rule, timeZone: tz, nowMs: 0)
        } catch {
            validationError = error.localizedDescription
            return
        }
        onSave(rule, targetProvider)
        dismiss()
    }
}

// MARK: - Invoice Calibration Sheet (`pi-rs` `/budget sync`)

private struct BudgetSyncSheet: View {
    var evaluatedRules: [UsageBudgetEvaluatedRule]
    var isSyncing: Bool
    var onSync: (Double, String?) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    @State private var selectedScopeKey: String = ""
    @State private var actualUsdText: String = ""
    @State private var localError: String?

    private var activeRules: [UsageBudgetEvaluatedRule] {
        evaluatedRules.filter {
            if case .active = $0.resolvedCycle { return true }
            return false
        }
    }

    private var selectedRule: UsageBudgetEvaluatedRule? {
        activeRules.first { $0.scopeKey == selectedScopeKey } ?? activeRules.first
    }

    private var parsedActualUsd: Double? {
        let cleaned = actualUsdText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "$", with: "")
        guard let value = Double(cleaned), value.isFinite, value >= 0 else { return nil }
        return value
    }

    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 16) {
            Text("Sync Cycle Spend to Invoice")
                .font(.system(size: 16, weight: .semibold))
            Text("Aligns the active cycle total in budget.db with your provider billing portal by recording a calibration delta through Pi (`/budget sync`).")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if activeRules.count > 1 {
                HStack {
                    Text("Scope")
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    Dropdown(
                        selection: $selectedScopeKey,
                        options: activeRules.map { .init(label: $0.label, value: $0.scopeKey) }
                    )
                }
            }

            if let rule = selectedRule {
                HStack {
                    Text("Current ledger total")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(verbatim: UsageBudgetFormatting.formatUSD(rule.cycleSpend))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("Actual billing portal spend (USD)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("e.g. 85.50", text: $actualUsdText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.callout, design: .monospaced))
                }

                if let actual = parsedActualUsd {
                    let delta = actual - rule.cycleSpend
                    HStack {
                        Text("Adjustment delta")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(verbatim: UsageBudgetFormatting.formatSignedUSD(delta))
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(delta > 0 ? .orange : .green)
                    }
                }
            }

            if let localError {
                Label(verbatim: localError, huge: "alert-01")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.settingsPill)
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSyncing)
                Button(isSyncing ? "Syncing…" : "Sync via Pi") {
                    Task { await submit() }
                }
                .buttonStyle(.settingsPillProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isSyncing || selectedRule == nil || parsedActualUsd == nil)
            }
        }
        .padding(22)
        .frame(width: 400)
        .onAppear {
            if let first = activeRules.first {
                selectedScopeKey = first.scopeKey
                actualUsdText = String(format: "%.2f", first.cycleSpend)
            }
        }
    }

    private func submit() async {
        localError = nil
        guard let rule = selectedRule, let actual = parsedActualUsd else {
            localError = L10n.string("Enter a valid non-negative USD amount.")
            return
        }
        let ok = await onSync(actual, rule.providerId)
        if ok {
            dismiss()
        }
    }
}
