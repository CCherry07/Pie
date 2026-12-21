//
//  Stage7CoreTest.swift
//  Tools/SmokeTest
//
//  Standalone zero-dependency verification for Stage 7 Interactive Permissions.
//

import Foundation
import Synchronization

private let failures = Mutex<Int>(0)

private func check(_ condition: Bool, _ label: String) {
    if condition {
        print("  ok   \(label)")
    } else {
        print("  FAIL \(label)")
        failures.withLock { $0 += 1 }
    }
}

@main
struct Stage7CoreTest {
    static func main() {
        runAll()
    }
}

private func runAll() {
    print("== Stage 7 Interactive Permissions core tests ==")

    // 1. Mode wire parsing (kebab-case + camelCase + snake_case aliases) & cycle order
    check(PiPermissionMode(wireValue: "plan") == .plan, "mode wire parses plan")
    check(PiPermissionMode(wireValue: "default") == .default, "mode wire parses default")
    check(PiPermissionMode(wireValue: "accept-edits") == .acceptEdits, "mode wire parses accept-edits")
    check(PiPermissionMode(wireValue: "acceptEdits") == .acceptEdits, "mode wire parses acceptEdits alias")
    check(PiPermissionMode(wireValue: "auto") == .auto, "mode wire parses auto")
    check(PiPermissionMode(wireValue: "dont-ask") == .dontAsk, "mode wire parses dont-ask")
    check(PiPermissionMode(wireValue: "dontAsk") == .dontAsk, "mode wire parses dontAsk alias")
    check(PiPermissionMode(wireValue: "bypass") == .bypass, "mode wire parses bypass")
    check(PiPermissionMode(wireValue: "bypassPermissions") == .bypass, "mode wire parses bypassPermissions alias")
    check(PiPermissionMode(wireValue: "unknown-mode") == nil, "mode wire rejects unknown mode")
    check(PiPermissionMode.plan.nextCycledMode == .default, "cycle plan -> default")
    check(PiPermissionMode.bypass.nextCycledMode == .plan, "cycle bypass wraps to plan")

    // 2. get_state capability detection & old-pi graceful degradation
    let legacyState = PiSessionState(json: .object([
        "isStreaming": .bool(false),
        "sessionId": .string("legacy-1")
    ]))
    check(!legacyState.supportsPermissions, "legacy get_state reports supportsPermissions == false")
    check(legacyState.permissionMode == nil, "legacy get_state keeps permissionMode == nil")

    let modernState = PiSessionState(json: .object([
        "isStreaming": .bool(false),
        "permissionMode": .string("accept-edits"),
        "permissionRules": .object([
            "allow": .array([.string("Bash(cargo test:*)")]),
            "deny": .array([.string("Bash(rm -rf /:*)")])
        ]),
        "capabilities": .object([
            "permissions": .bool(true)
        ])
    ]))
    check(modernState.supportsPermissions, "modern get_state advertises supportsPermissions == true")
    check(modernState.permissionMode == .acceptEdits, "modern get_state decodes accept-edits mode")
    check(modernState.permissionRules?.allow == ["Bash(cargo test:*)"], "modern get_state decodes allow rules")
    check(modernState.permissionRules?.ask == [], "modern get_state defaults omitted ask bucket to empty")
    check(modernState.permissionRules?.deny == ["Bash(rm -rf /:*)"], "modern get_state decodes deny rules")

    // 3. Outgoing RPCCommand JSON wire formatting
    let setModeJSON = RPCCommand.setPermissionMode(mode: .plan).json(id: "req-1")
    check(setModeJSON.string("type") == "set_permission_mode", "setPermissionMode wire type")
    check(setModeJSON.string("mode") == "plan", "setPermissionMode wire mode")

    let addRuleJSON = RPCCommand.addPermissionRule(bucket: .deny, rule: "Bash(git push:*)", persist: true).json(id: "req-2")
    check(addRuleJSON.string("type") == "add_permission_rule", "addPermissionRule wire type")
    check(addRuleJSON.string("bucket") == "deny", "addPermissionRule wire bucket")
    check(addRuleJSON.string("rule") == "Bash(git push:*)", "addPermissionRule wire rule")
    check(addRuleJSON.bool("persist") == true, "addPermissionRule wire persist")

    // 4. Inbound permission_request & permission_mode_changed event decoding
    let reqEvent = PiEvent(json: .object([
        "type": .string("permission_request"),
        "id": .string("perm-42"),
        "toolCallId": .string("call-42"),
        "toolName": .string("bash"),
        "args": .object(["command": .string("git push origin main")]),
        "summary": .string("Shell command `git push origin main` requires approval."),
        "risk": .string("high"),
        "mode": .string("default"),
        "suggestedRule": .string("Bash(git push:*)"),
        "isSubagent": .bool(true),
        "sourceSessionId": .string("child-9")
    ]))
    if case .permissionRequest(let req) = reqEvent {
        check(req.id == "perm-42", "permission_request decodes id")
        check(req.toolName == "bash", "permission_request decodes toolName")
        check(req.risk == .high, "permission_request decodes high risk")
        check(req.mode == .default, "permission_request decodes mode")
        check(req.suggestedRule == "Bash(git push:*)", "permission_request decodes suggestedRule")
        check(req.isSubagent, "permission_request decodes isSubagent")
        check(req.sourceSessionId == "child-9", "permission_request decodes sourceSessionId")
        check(req.primaryDetail == "git push origin main", "permission_request extracts bash primaryDetail")
    } else {
        check(false, "permission_request decoded as .permissionRequest")
    }

    let modeEvent = PiEvent(json: .object([
        "type": .string("permission_mode_changed"),
        "mode": .string("plan"),
        "previousMode": .string("default")
    ]))
    check(
        modeEvent == .permissionModeChanged(mode: .plan, previousMode: .default),
        "permission_mode_changed decodes mode and previousMode"
    )

    // 5. 4-way permission_response encoding
    let allowAlwaysJSON = PiPermissionDecision.allowAlways(rule: "Bash(cargo test:*)").responseJSON(requestId: "perm-42")
    check(allowAlwaysJSON.string("type") == "permission_response", "allowAlways wire type")
    check(allowAlwaysJSON.string("id") == "perm-42", "allowAlways wire id")
    check(allowAlwaysJSON.string("decision") == "allow_always", "allowAlways wire decision")
    check(allowAlwaysJSON.string("rule") == "Bash(cargo test:*)", "allowAlways wire rule")

    let rejectJSON = PiPermissionDecision.reject(reason: "use dry-run first").responseJSON(requestId: "perm-42")
    check(rejectJSON.string("decision") == "reject", "reject wire decision")
    check(rejectJSON.string("reason") == "use dry-run first", "reject wire reason")

    // 6. NotificationPolicy treats permissionRequest as urgent when backgrounded
    check(
        NotificationPolicy.shouldDeliver(
            event: .permissionRequest,
            enabled: true,
            isAppActive: false,
            isSelectedSession: true,
            turnDuration: nil
        ),
        "permissionRequest triggers system notification when app is inactive"
    )
    check(
        !NotificationPolicy.shouldDeliver(
            event: .permissionRequest,
            enabled: true,
            isAppActive: true,
            isSelectedSession: true,
            turnDuration: nil
        ),
        "permissionRequest suppresses system notification when active and selected"
    )

    // 7. PiPermissionsService atomic persistence preserves unrelated settings
    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("picode-stage7-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }
    do {
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let settingsURL = tmpDir.appendingPathComponent("settings.json")
        try Data("{\"theme\":\"dark\",\"steeringMode\":\"all\"}\n".utf8).write(to: settingsURL)

        let afterMode = try PiPermissionsService.setDefaultMode(.default, agentDirectory: tmpDir)
        check(afterMode.defaultMode == .default, "PiPermissionsService persists defaultMode")

        let (afterAdd, added) = try PiPermissionsService.addRule("Bash(cargo test:*)", to: .allow, agentDirectory: tmpDir)
        check(added && afterAdd.rules.allow == ["Bash(cargo test:*)"], "PiPermissionsService adds allow rule")

        let (_, dupAdded) = try PiPermissionsService.addRule("Bash(cargo test:*)", to: .allow, agentDirectory: tmpDir)
        check(!dupAdded, "PiPermissionsService deduplicates existing rule")

        let (afterDeny, denyAdded) = try PiPermissionsService.addRule("Bash(rm -rf /:*)", to: .deny, agentDirectory: tmpDir)
        check(denyAdded && afterDeny.rules.deny == ["Bash(rm -rf /:*)"], "PiPermissionsService adds deny rule")

        let (afterRemove, removed) = try PiPermissionsService.removeRule("Bash(cargo test:*)", from: .allow, agentDirectory: tmpDir)
        check(removed && afterRemove.rules.allow.isEmpty, "PiPermissionsService removes allow rule")

        let reloaded = PiPermissionsService.load(agentDirectory: tmpDir)
        check(reloaded.defaultMode == .default && reloaded.rules.deny == ["Bash(rm -rf /:*)"], "PiPermissionsService reloads persisted config")

        let rawData = try Data(contentsOf: settingsURL)
        let rawJSON = try JSONCoding.decode(rawData)
        check(rawJSON.string("theme") == "dark" && rawJSON.string("steeringMode") == "all", "PiPermissionsService preserves unrelated settings keys")
    } catch {
        check(false, "PiPermissionsService threw unexpected error: \(error)")
    }

    let totalFailures = failures.withLock { $0 }
    if totalFailures > 0 {
        print("\nRESULT: \(totalFailures) Stage 7 core check(s) failed")
        exit(1)
    }
    print("\nRESULT: all Stage 7 core checks passed")
}
