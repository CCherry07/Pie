//
//  Stage3CoreTest.swift
//  PiCode smoke test — not part of the app target.
//
//  Verifies zero-dependency Stage 3 models and preferences:
//  - MenuBarSummary priority ordering, deduplication, unbounded attention/running
//    retention, recent capping, empty state, and badge projection.
//  - PreferencesStore.showMenuBarExtra default value and UserDefaults persistence.
//

import Foundation

@MainActor private var failures = 0
@MainActor private var checks = 0

@MainActor
private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    if !condition() {
        failures += 1
        fputs("FAIL: \(message)\n", stderr)
    }
}

@MainActor
private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
    checks += 1
    if actual != expected {
        failures += 1
        fputs("FAIL: \(message)\n  expected: \(expected)\n  actual:   \(actual)\n", stderr)
    }
}

private func makeItem(
    key: String,
    title: String = "Chat",
    project: String = "Pie",
    attention: SessionAttention = .none,
    isRunning: Bool = false,
    secondsAgo: TimeInterval = 0,
    isEphemeral: Bool = false
) -> MenuBarSessionItem {
    MenuBarSessionItem(
        controllerKey: key,
        title: title,
        projectName: project,
        attention: attention,
        isRunning: isRunning,
        updatedAt: Date(timeIntervalSince1970: 1_800_000_000 - secondsAgo),
        isEphemeral: isEphemeral
    )
}

@MainActor
private func testMenuBarSummaryPriorityAndDeduplication() {
    let items: [MenuBarSessionItem] = [
        makeItem(key: "k-unread-old", attention: .unreadDone, secondsAgo: 200),
        makeItem(key: "k-unread-new", attention: .unreadDone, secondsAgo: 10),
        makeItem(key: "k-failed", attention: .failed, secondsAgo: 100),
        makeItem(key: "k-input-running", attention: .needsInput, isRunning: true, secondsAgo: 500),
        makeItem(key: "k-running-only", attention: .none, isRunning: true, secondsAgo: 30),
        // Duplicate of k-running-only from disk index (stale idle copy):
        makeItem(key: "k-running-only", title: "Stale disk copy", attention: .none, isRunning: false, secondsAgo: 60),
        makeItem(key: "k-recent-1", secondsAgo: 5),
        makeItem(key: "k-recent-2", secondsAgo: 15),
    ]

    let summary = MenuBarSummary.build(from: items, maxTotalItems: 6)

    expectEqual(
        summary.attentionItems.map(\.controllerKey),
        ["k-input-running", "k-failed", "k-unread-new", "k-unread-old"],
        "attentionItems ordered by needsInput > failed > unreadDone, ties by updatedAt desc"
    )
    expectEqual(
        summary.runningItems.map(\.controllerKey),
        ["k-running-only"],
        "runningItems excludes items already in attentionItems and deduplicates disk copy"
    )
    expectEqual(
        summary.recentItems.map(\.controllerKey),
        ["k-recent-1"],
        "recentItems fills remaining slots up to maxTotalItems (6 - 4 - 1 = 1)"
    )
    expectEqual(summary.attentionCount, 4, "attentionCount matches attentionItems.count")
    expectEqual(summary.runningCount, 1, "runningCount tracks running-only items")
    expectEqual(summary.badgeText, "4", "badgeText shows attentionCount when > 0")
    expect(!summary.isEmpty, "non-empty summary reports isEmpty == false")
}

@MainActor
private func testMenuBarSummaryPreservesAllAttentionAndRunningBeyondCap() {
    var items: [MenuBarSessionItem] = []
    for i in 0..<5 {
        items.append(makeItem(key: "att-\(i)", attention: .needsInput, secondsAgo: TimeInterval(i)))
    }
    for i in 0..<4 {
        items.append(makeItem(key: "run-\(i)", isRunning: true, secondsAgo: TimeInterval(i)))
    }
    items.append(makeItem(key: "recent-0", secondsAgo: 1))

    let summary = MenuBarSummary.build(from: items, maxTotalItems: 6)
    expectEqual(summary.attentionItems.count, 5, "all attention items kept beyond cap")
    expectEqual(summary.runningItems.count, 4, "all running items kept beyond cap")
    expectEqual(summary.recentItems.count, 0, "no recent items added when attention + running >= cap")
}

@MainActor
private func testMenuBarSummaryIdleAndEmpty() {
    let empty = MenuBarSummary.build(from: [], maxTotalItems: 6)
    expect(empty.isEmpty, "empty input produces isEmpty == true")
    expectEqual(empty.badgeText, nil, "empty summary has nil badgeText")

    let idleItems = [
        makeItem(key: "r2", secondsAgo: 20),
        makeItem(key: "r1", secondsAgo: 10),
        makeItem(key: "r1", secondsAgo: 5),
    ]
    let idle = MenuBarSummary.build(from: idleItems, maxTotalItems: 6)
    expectEqual(idle.attentionCount, 0, "idle summary has zero attention")
    expectEqual(idle.runningCount, 0, "idle summary has zero running")
    expectEqual(idle.badgeText, nil, "idle summary has nil badgeText")
    expectEqual(idle.recentItems.map(\.controllerKey), ["r1", "r2"], "idle recent deduplicates and sorts newest-first")
}

@MainActor
private func testPreferencesShowMenuBarExtraDefaultAndPersistence() {
    let suiteName = "picode.stage3.test.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
        expect(false, "could create isolated UserDefaults suite")
        return
    }
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let fresh = PreferencesStore(defaults: defaults)
    expectEqual(fresh.showMenuBarExtra, true, "showMenuBarExtra defaults to true")

    fresh.showMenuBarExtra = false
    fresh.persist()

    let reloaded = PreferencesStore(defaults: defaults)
    expectEqual(reloaded.showMenuBarExtra, false, "showMenuBarExtra persists false across reloads")
}

@main
struct Stage3CoreTestMain {
    @MainActor
    static func main() {
        print("Running Stage 3 core tests...")
        testMenuBarSummaryPriorityAndDeduplication()
        testMenuBarSummaryPreservesAllAttentionAndRunningBeyondCap()
        testMenuBarSummaryIdleAndEmpty()
        testPreferencesShowMenuBarExtraDefaultAndPersistence()

        if failures > 0 {
            fputs("FAILED: \(failures) of \(checks) assertion(s) failed\n", stderr)
            exit(1)
        }
        print("PASS: \(checks) assertion(s) passed")
    }
}
