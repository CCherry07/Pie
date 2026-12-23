//
//  UXPolishTests.swift
//  PiCodeTests
//
//  Unit tests covering:
//   - PermissionApproval inline previews (shell risk highlighting + compact file diffs)
//   - SystemNotificationService interactive permission category/action identifiers
//   - MenuBarSummary pending permission preservation during merge
//   - ComposerTrayCollapsePolicy priority folding
//   - PlanExecutePolicy eligibility & banner visibility
//   - AttentionNavigationResolver active ordering & cyclic next-attention jump
//   - QueueSnapshot.count and new PaletteCommand metadata
//

import Foundation
import XCTest
@testable import Pie

final class UXPolishTests: XCTestCase {

    // MARK: - Permission Inline Previews

    func testShellPreviewHighlightsDestructiveSegments() {
        let cmd = "git status && rm -rf ./build && git push origin main --force"
        let req = PiPermissionApprovalRequest(
            id: "req-1",
            toolCallId: "tc-1",
            toolName: "bash",
            args: .object(["command": .string(cmd)]),
            summary: "Run shell command",
            risk: .high,
            mode: .default
        )

        guard case .shellCommand(let rendered, let segments, let hasRisky) = req.inlinePreview else {
            XCTFail("Expected shellCommand inline preview")
            return
        }
        XCTAssertEqual(rendered, cmd)
        XCTAssertTrue(hasRisky)
        XCTAssertEqual(segments.map(\.text).joined(), cmd)
        let riskyTexts = segments.filter(\.isRisky).map(\.text)
        XCTAssertTrue(riskyTexts.contains { $0.contains("rm -rf") })
        XCTAssertTrue(riskyTexts.contains { $0.contains("git push") && $0.contains("--force") })
    }

    func testShellPreviewLeavesSafeCommandUnhighlighted() {
        let cmd = "swift test --filter UXPolishTests"
        let segments = PiPermissionInlinePreview.highlightShellRiskSegments(in: cmd)
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments[0].text, cmd)
        XCTAssertFalse(segments[0].isRisky)
    }

    func testEditPreviewProducesCompactDiffAndTruncationCount() {
        let oldLines = (1...12).map { "old line \($0)" }.joined(separator: "\n")
        let newLines = (1...12).map { "new line \($0)" }.joined(separator: "\n")
        let req = PiPermissionApprovalRequest(
            id: "req-2",
            toolCallId: "tc-2",
            toolName: "edit",
            args: .object([
                "path": .string("Sources/App.swift"),
                "oldText": .string(oldLines),
                "newText": .string(newLines)
            ]),
            summary: "Edit Sources/App.swift",
            risk: .medium,
            mode: .default
        )

        guard case .fileDiff(let path, let lines, let truncated) = req.inlinePreview else {
            XCTFail("Expected fileDiff inline preview")
            return
        }
        XCTAssertEqual(path, "Sources/App.swift")
        XCTAssertEqual(lines.count, 8)
        XCTAssertEqual(truncated, 16)
        XCTAssertEqual(lines.first?.kind, .removed)
    }

    func testWritePreviewMarksLinesAsAdded() {
        let req = PiPermissionApprovalRequest(
            id: "req-3",
            toolCallId: "tc-3",
            toolName: "write",
            args: .object([
                "path": .string("README.md"),
                "content": .string("# Title\nBody line")
            ]),
            summary: "Write README.md",
            risk: .medium,
            mode: .default
        )

        guard case .fileDiff(let path, let lines, let truncated) = req.inlinePreview else {
            XCTFail("Expected fileDiff inline preview for write")
            return
        }
        XCTAssertEqual(path, "README.md")
        XCTAssertEqual(truncated, 0)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines.allSatisfy { $0.kind == .added })
    }

    // MARK: - Notification Action Constants

    func testNotificationPermissionActionConstantsAreDistinct() {
        XCTAssertFalse(SystemNotificationService.permissionRequestCategoryID.isEmpty)
        XCTAssertFalse(SystemNotificationService.allowOnceActionID.isEmpty)
        XCTAssertFalse(SystemNotificationService.rejectActionID.isEmpty)
        XCTAssertNotEqual(SystemNotificationService.allowOnceActionID, SystemNotificationService.rejectActionID)
    }

    // MARK: - MenuBar Pending Permission Merge

    func testMenuBarSummaryPreservesPendingPermissionAcrossMerge() {
        let now = Date()
        let preview = MenuBarPermissionPreview(
            requestID: "perm-42",
            toolName: "bash",
            summary: "npm run deploy",
            risk: .high
        )
        let liveItem = MenuBarSessionItem(
            controllerKey: "session-a",
            title: "Deploy fix",
            projectName: "Pie",
            attention: .needsInput,
            isRunning: true,
            updatedAt: now,
            isEphemeral: false,
            pendingPermission: preview
        )
        let diskItem = MenuBarSessionItem(
            controllerKey: "session-a",
            title: "Deploy fix",
            projectName: "Pie",
            attention: .needsInput,
            isRunning: true,
            updatedAt: now.addingTimeInterval(5),
            isEphemeral: false,
            pendingPermission: nil
        )

        let summary = MenuBarSummary.build(from: [diskItem, liveItem])
        XCTAssertEqual(summary.attentionItems.count, 1)
        XCTAssertEqual(summary.attentionItems.first?.pendingPermission, preview)
    }

    // MARK: - Composer Tray Priority Collapse

    func testTrayCollapsesSecondaryContentDuringUrgentPrompt() {
        let collapsed = ComposerTrayCollapsePolicy(
            hasUrgentPrompt: true,
            pendingAnnotationCount: 2,
            queuedMessageCount: 1,
            showsPlanExecute: false,
            userExpandedSecondary: false
        )
        XCTAssertTrue(collapsed.shouldCollapseSecondary)
        XCTAssertEqual(collapsed.collapsedSummaryParts.count, 2)

        let expanded = ComposerTrayCollapsePolicy(
            hasUrgentPrompt: true,
            pendingAnnotationCount: 2,
            queuedMessageCount: 1,
            showsPlanExecute: false,
            userExpandedSecondary: true
        )
        XCTAssertFalse(expanded.shouldCollapseSecondary)

        let quiet = ComposerTrayCollapsePolicy(
            hasUrgentPrompt: false,
            pendingAnnotationCount: 2,
            queuedMessageCount: 1,
            showsPlanExecute: false,
            userExpandedSecondary: false
        )
        XCTAssertFalse(quiet.shouldCollapseSecondary)
    }

    // MARK: - Plan Mode → Execute Policy

    func testPlanExecutePolicyGatesEligibilityStrictly() {
        XCTAssertTrue(PlanExecutePolicy.shouldOfferExecutionAfterTurn(
            isSidecar: false,
            isReadOnlySubagent: false,
            supportsPermissions: true,
            permissionMode: .plan,
            willRetry: false,
            endedWithAssistantMessage: true
        ))
        XCTAssertFalse(PlanExecutePolicy.shouldOfferExecutionAfterTurn(
            isSidecar: false,
            isReadOnlySubagent: false,
            supportsPermissions: true,
            permissionMode: .acceptEdits,
            willRetry: false,
            endedWithAssistantMessage: true
        ))
        XCTAssertFalse(PlanExecutePolicy.shouldOfferExecutionAfterTurn(
            isSidecar: true,
            isReadOnlySubagent: false,
            supportsPermissions: true,
            permissionMode: .plan,
            willRetry: false,
            endedWithAssistantMessage: true
        ))
        XCTAssertFalse(PlanExecutePolicy.shouldDisplayBanner(
            hasCompletedPlanTurn: true,
            isMainRole: true,
            supportsPermissions: true,
            permissionMode: .plan,
            hasPendingWork: true,
            hasPendingPermissionRequest: false
        ))
        XCTAssertTrue(PlanExecutePolicy.shouldDisplayBanner(
            hasCompletedPlanTurn: true,
            isMainRole: true,
            supportsPermissions: true,
            permissionMode: .plan,
            hasPendingWork: false,
            hasPendingPermissionRequest: false
        ))
    }

    // MARK: - Active Ordering & Cyclic Next-Attention Jump

    func testAttentionResolverOrdersByUrgencyAndCyclesTarget() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let candidates: [AttentionCandidate] = [
            .init(controllerKey: "idle", attention: .none, isRunning: false, updatedAt: base.addingTimeInterval(100)),
            .init(controllerKey: "done", attention: .unreadDone, isRunning: false, updatedAt: base.addingTimeInterval(30)),
            .init(controllerKey: "running", attention: .none, isRunning: true, updatedAt: base.addingTimeInterval(20)),
            .init(controllerKey: "failed", attention: .failed, isRunning: false, updatedAt: base.addingTimeInterval(10)),
            .init(controllerKey: "approval", attention: .needsInput, isRunning: true, updatedAt: base)
        ]

        let prioritized = AttentionNavigationResolver.prioritizedActive(candidates)
        XCTAssertEqual(prioritized.map(\.controllerKey), ["approval", "running", "failed", "done"])

        // Next-attention jump prioritizes explicit attention items (`needsInput > failed > unreadDone`).
        XCTAssertEqual(AttentionNavigationResolver.nextTargetKey(from: candidates, currentSessionKey: nil), "approval")
        XCTAssertEqual(AttentionNavigationResolver.nextTargetKey(from: candidates, currentSessionKey: "approval"), "failed")
        XCTAssertEqual(AttentionNavigationResolver.nextTargetKey(from: candidates, currentSessionKey: "failed"), "done")
        XCTAssertEqual(AttentionNavigationResolver.nextTargetKey(from: candidates, currentSessionKey: "done"), "approval")

        // When only running sessions exist, falls back to running sessions.
        let runningOnly: [AttentionCandidate] = [
            .init(controllerKey: "run-1", attention: .none, isRunning: true, updatedAt: base.addingTimeInterval(10)),
            .init(controllerKey: "run-2", attention: .none, isRunning: true, updatedAt: base)
        ]
        XCTAssertEqual(AttentionNavigationResolver.nextTargetKey(from: runningOnly, currentSessionKey: "run-1"), "run-2")
    }

    // MARK: - Queue Count & Palette Commands

    func testQueueSnapshotCountCombinesSteeringAndFollowUp() {
        var snapshot = QueueSnapshot()
        snapshot.update(steering: ["steer 1"], followUp: ["follow 1", "follow 2"])
        XCTAssertEqual(snapshot.count, 3)
        XCTAssertFalse(snapshot.isEmpty)
    }

    func testNewPaletteCommandsExposeExpectedShortcuts() {
        XCTAssertEqual(PaletteCommand.findInConversation.shortcutHint, "⌘F")
        XCTAssertEqual(PaletteCommand.jumpToNextAttentionSession.shortcutHint, "⌥⌘J")
        XCTAssertTrue(PaletteCommand.findInConversation.matches(query: "find"))
        XCTAssertTrue(PaletteCommand.jumpToNextAttentionSession.matches(query: "attention"))
    }
}
