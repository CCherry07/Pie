//
//  Stage7Tests.swift
//  PiCodeTests
//
//  Integration & regression tests for Stage 7 Interactive Permissions & Plan Mode:
//  - Wire protocol round-trips (`get_state` capability flag, old-`pi` degradation,
//    `permission_request`, `permission_mode_changed`, `permission_response`, RPC commands).
//  - `PiSessionController` `.needsInput` attention linkage on pending approval cards.
//  - `PiPermissionsService` exclusive-lock atomic persistence in `settings.json`.
//  - `SettingsTab.permissions` and `PaletteCommand.cyclePermissionMode` (`⇧⌘A`) wiring.
//

import AppKit
import Foundation
import XCTest
@testable import Pie

final class Stage7Tests: XCTestCase {

    func testPermissionModeWireParsingAndCycling() {
        XCTAssertEqual(PiPermissionMode(wireValue: "plan"), .plan)
        XCTAssertEqual(PiPermissionMode(wireValue: "default"), .default)
        XCTAssertEqual(PiPermissionMode(wireValue: "accept-edits"), .acceptEdits)
        XCTAssertEqual(PiPermissionMode(wireValue: "acceptEdits"), .acceptEdits)
        XCTAssertEqual(PiPermissionMode(wireValue: "auto"), .auto)
        XCTAssertEqual(PiPermissionMode(wireValue: "dont-ask"), .dontAsk)
        XCTAssertEqual(PiPermissionMode(wireValue: "dontAsk"), .dontAsk)
        XCTAssertEqual(PiPermissionMode(wireValue: "bypass"), .bypass)
        XCTAssertEqual(PiPermissionMode(wireValue: "bypassPermissions"), .bypass)
        XCTAssertNil(PiPermissionMode(wireValue: "invalid"))

        var mode = PiPermissionMode.plan
        var visited: [PiPermissionMode] = []
        for _ in PiPermissionMode.allCases {
            visited.append(mode)
            mode = mode.nextCycledMode
        }
        XCTAssertEqual(visited, PiPermissionMode.allCases)
        XCTAssertEqual(mode, .plan)

        for candidate in PiPermissionMode.allCases {
            XCTAssertNotNil(
                NSImage(named: "Hugeicons/\(candidate.systemImage)"),
                "Missing vendored Hugeicons asset for permission mode \(candidate.rawValue): \(candidate.systemImage)"
            )
        }
    }

    func testSessionStateCapabilityDetectionAndLegacyPiDegradation() {
        let legacy = PiSessionState(json: .object([
            "sessionId": .string("old-pi"),
            "isStreaming": .bool(false)
        ]))
        XCTAssertFalse(legacy.supportsPermissions)
        XCTAssertNil(legacy.permissionMode)
        XCTAssertNil(legacy.permissionRules)

        let modern = PiSessionState(json: .object([
            "sessionId": .string("new-pi"),
            "permissionMode": .string("plan"),
            "permissionRules": .object([
                "allow": .array([.string("Bash(git status:*)")]),
                "ask": .array([.string("Bash(git push:*)")]),
                "deny": .array([.string("Bash(rm -rf /:*)")])
            ]),
            "capabilities": .object(["permissions": .bool(true)])
        ]))
        XCTAssertTrue(modern.supportsPermissions)
        XCTAssertEqual(modern.permissionMode, .plan)
        XCTAssertEqual(modern.permissionRules?.allow, ["Bash(git status:*)"])
        XCTAssertEqual(modern.permissionRules?.ask, ["Bash(git push:*)"])
        XCTAssertEqual(modern.permissionRules?.deny, ["Bash(rm -rf /:*)"])
    }

    func testPermissionEventDecodingAndResponseEncoding() {
        let event = PiEvent(json: .object([
            "type": .string("permission_request"),
            "id": .string("perm-100"),
            "toolCallId": .string("tc-100"),
            "toolName": .string("write"),
            "args": .object(["path": .string("src/main.rs"), "content": .string("fn main() {}")]),
            "summary": .string("File modification via `write` (`src/main.rs`) requires approval."),
            "risk": .string("medium"),
            "mode": .string("default"),
            "suggestedRule": .string("Write"),
            "isSubagent": .bool(true),
            "sourceSessionId": .string("sub-1")
        ]))

        guard case .permissionRequest(let request) = event else {
            return XCTFail("Expected .permissionRequest event")
        }
        XCTAssertEqual(request.id, "perm-100")
        XCTAssertEqual(request.toolCallId, "tc-100")
        XCTAssertEqual(request.toolName, "write")
        XCTAssertEqual(request.risk, .medium)
        XCTAssertEqual(request.mode, .default)
        XCTAssertEqual(request.suggestedRule, "Write")
        XCTAssertTrue(request.isSubagent)
        XCTAssertEqual(request.sourceSessionId, "sub-1")
        XCTAssertEqual(request.primaryDetail, "src/main.rs")

        let onceJSON = PiPermissionDecision.allowOnce.responseJSON(requestId: request.id)
        XCTAssertEqual(onceJSON.string("type"), "permission_response")
        XCTAssertEqual(onceJSON.string("id"), "perm-100")
        XCTAssertEqual(onceJSON.string("decision"), "allow_once")

        let alwaysJSON = PiPermissionDecision.allowAlways(rule: "Write").responseJSON(requestId: request.id)
        XCTAssertEqual(alwaysJSON.string("decision"), "allow_always")
        XCTAssertEqual(alwaysJSON.string("rule"), "Write")

        let rejectJSON = PiPermissionDecision.reject(reason: "Keep read-only").responseJSON(requestId: request.id)
        XCTAssertEqual(rejectJSON.string("decision"), "reject")
        XCTAssertEqual(rejectJSON.string("reason"), "Keep read-only")
    }

    @MainActor
    func testSessionControllerAttentionEscalatesToNeedsInputForPendingPermissionRequest() {
        let suiteName = "Stage7Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-stage7-controller-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let controller = PiSessionController(
            projectPath: "/tmp/stage7-attention",
            sessionFile: nil,
            installation: PiInstallation(
                executableURL: URL(fileURLWithPath: "/usr/bin/true"),
                resolvedExecutableURL: URL(fileURLWithPath: "/usr/bin/true"),
                version: "1.0.4",
                shellPath: "/usr/bin",
                origin: "test"
            ),
            preferences: PreferencesStore(defaults: defaults),
            drafts: DraftStore(fileURL: tempDir.appendingPathComponent("drafts.json"))
        )

        let pending = PiPermissionApprovalRequest(
            id: "perm-1",
            toolCallId: "tc-1",
            toolName: "bash",
            args: .object(["command": .string("cargo build")]),
            summary: "Run `cargo build`",
            risk: .medium,
            mode: .default,
            suggestedRule: "Bash(cargo build:*)"
        )
        controller.configureForPreview(
            supportsPermissions: true,
            permissionMode: .default,
            pendingPermissionRequests: [pending]
        )

        XCTAssertEqual(controller.sessionAttention, .needsInput)
        XCTAssertEqual(controller.activePermissionRequest?.id, "perm-1")

        controller.respondToPermission(pending, decision: .allowOnce)
        XCTAssertTrue(controller.pendingPermissionRequests.isEmpty)
        XCTAssertEqual(controller.sessionAttention, .none)
    }

    func testPermissionsServiceRoundTripPreservesUnrelatedSettings() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-stage7-xctest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let settingsURL = dir.appendingPathComponent("settings.json")
        try Data("{\"theme\":\"paper\",\"hideThinkingBlock\":true}\n".utf8).write(to: settingsURL)

        let modeUpdated = try PiPermissionsService.setDefaultMode(.acceptEdits, agentDirectory: dir)
        XCTAssertEqual(modeUpdated.defaultMode, .acceptEdits)

        let addedAllow = try PiPermissionsService.addRule("Bash(swift test:*)", to: .allow, agentDirectory: dir)
        XCTAssertTrue(addedAllow.added)
        let addedAsk = try PiPermissionsService.addRule("Bash(git push:*)", to: .ask, agentDirectory: dir)
        XCTAssertTrue(addedAsk.added)
        let addedDeny = try PiPermissionsService.addRule("Bash(rm -rf /:*)", to: .deny, agentDirectory: dir)
        XCTAssertTrue(addedDeny.added)

        let reloaded = PiPermissionsService.load(agentDirectory: dir)
        XCTAssertEqual(reloaded.defaultMode, .acceptEdits)
        XCTAssertEqual(reloaded.rules.allow, ["Bash(swift test:*)"])
        XCTAssertEqual(reloaded.rules.ask, ["Bash(git push:*)"])
        XCTAssertEqual(reloaded.rules.deny, ["Bash(rm -rf /:*)"])

        let removedAsk = try PiPermissionsService.removeRule("Bash(git push:*)", from: .ask, agentDirectory: dir)
        XCTAssertTrue(removedAsk.removed)
        XCTAssertTrue(removedAsk.config.rules.ask.isEmpty)

        let rawJSON = try JSONCoding.decode(Data(contentsOf: settingsURL))
        XCTAssertEqual(rawJSON.string("theme"), "paper")
        XCTAssertEqual(rawJSON.bool("hideThinkingBlock"), true)
    }

    func testSettingsTabAndPaletteCommandsWireStage7Permissions() {
        XCTAssertTrue(SettingsTab.allCases.contains(.permissions))
        XCTAssertEqual(SettingsTab.permissions.group, .coding)
        XCTAssertEqual(SettingsTab.permissions.systemImage, "shield-01")

        XCTAssertEqual(PaletteCommand.cyclePermissionMode.shortcutHint, "⇧⌘A")
        XCTAssertTrue(PaletteCommand.cyclePermissionMode.requiresSession)
        XCTAssertTrue(PaletteCommand.cyclePermissionMode.matches(query: "permission"))

        XCTAssertFalse(PaletteCommand.permissionsSettings.requiresSession)
        XCTAssertTrue(PaletteCommand.permissionsSettings.matches(query: "permission"))
    }
}
