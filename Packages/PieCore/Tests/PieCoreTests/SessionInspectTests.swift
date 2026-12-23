//
//  SessionInspectTests.swift
//  PieCoreTests
//

import Foundation
import Testing
@testable import PieCore

@Suite("PieCore SessionInspect & SessionInfoSnapshot")
struct SessionInspectTests {

    @Test("Encodes get_session_inspect RPC command and decodes capabilities.sessionInspect")
    func rpcCommandAndCapability() throws {
        let cmd = RPCCommand.getSessionInspect
        #expect(cmd.name == "get_session_inspect")
        let wire = cmd.json(id: "req-42")
        #expect(wire.string("id") == "req-42")
        #expect(wire.string("type") == "get_session_inspect")

        let state = PiSessionState(json: .object([
            "sessionId": .string("sess-1"),
            "capabilities": .object([
                "sessionInspect": .bool(true),
                "runs": .bool(true),
            ]),
        ]))
        #expect(state.supportsSessionInspect == true)
        #expect(state.supportsRuns == true)
    }

    @Test("Decodes full get_session_inspect payload")
    func decodesSessionInspectPayload() throws {
        let payload: JSONValue = .object([
            "sessionId": .string("s-123"),
            "sessionFile": .string("/tmp/sessions/s-123.jsonl"),
            "sessionName": .string("Debug tab"),
            "cwd": .string("/repo/app"),
            "prompt": .object([
                "text": .string("Base prompt\n\n<skills>\n- git-review\n</skills>"),
                "charCount": .number(45),
                "byteCount": .number(45),
                "estimatedTokens": .number(12),
                "isOverridden": .bool(false),
                "sections": .array([
                    .object(["name": .string("preamble"), "content": .string("Base prompt"), "estimatedTokens": .number(3)]),
                    .object(["name": .string("skills"), "content": .string("<skills>\n- git-review\n</skills>"), "estimatedTokens": .number(9)]),
                ]),
                "contributions": .array([
                    .object(["category": .string("skills"), "name": .string("git-review"), "estimatedTokens": .number(4), "included": .bool(true)]),
                ]),
            ]),
            "tools": .object([
                "active": .array([.string("read"), .string("mcp_search")]),
                "hidden": .array([.string("internal_helper")]),
                "catalog": .array([
                    .object([
                        "name": .string("read"),
                        "description": .string("Read a file"),
                        "origin": .string("local"),
                        "exposure": .string("direct"),
                        "isActive": .bool(true),
                        "isHidden": .bool(false),
                        "schemaEstimatedTokens": .number(80),
                    ]),
                    .object([
                        "name": .string("mcp_search"),
                        "description": .string("Search docs"),
                        "origin": .string("mcp"),
                        "exposure": .string("direct"),
                        "namespace": .string("docs"),
                        "isActive": .bool(true),
                        "isHidden": .bool(false),
                        "schemaEstimatedTokens": .number(120),
                    ]),
                ]),
            ]),
            "inventory": .object([
                "contextFiles": .array([
                    .object(["scope": .string("project"), "source": .string("local"), "name": .string("AGENTS.md"), "path": .string("/repo/app/AGENTS.md")]),
                ]),
                "skills": .array([
                    .object(["scope": .string("project"), "source": .string("local"), "name": .string("git-review"), "path": .string("/repo/app/.pi/skills/git-review/SKILL.md")]),
                ]),
                "prompts": .array([
                    .object(["scope": .string("user"), "name": .string("release"), "path": .string("/home/.pi/prompts/release.md")]),
                ]),
                "jsExtensions": .array([.string("/repo/app/.pi/ext.ts")]),
                "nativePlugins": .array([.string("pi-plugin-skills")]),
                "diagnostics": .array([
                    .object(["category": .string("skills"), "message": .string("Duplicate skill"), "winner": .string("project"), "loser": .string("user")]),
                ]),
            ]),
            "runtime": .object([
                "pluginOrder": .array([.string("pi-plugin-skills"), .string("pi-plugin-mcp")]),
                "pluginDiagnostics": .array([]),
                "resourceDiagnostics": .array([]),
                "cacheWarmingMode": .string("idle"),
                "cacheWarmingState": .string("scheduled"),
            ]),
        ])

        let inspect = try #require(PiSessionInspect(json: payload))
        #expect(inspect.sessionId == "s-123")
        #expect(inspect.cwd == "/repo/app")
        #expect(inspect.prompt.sections.count == 2)
        #expect(inspect.prompt.sections[0].name == "preamble")
        #expect(inspect.prompt.contributions.count == 1)
        #expect(inspect.tools.catalog.count == 2)
        #expect(inspect.tools.catalog[1].origin == .mcp)
        #expect(inspect.tools.catalog[1].namespace == "docs")
        #expect(inspect.inventory.contextFiles.first?.name == "AGENTS.md")
        #expect(inspect.inventory.skills.first?.name == "git-review")
        #expect(inspect.inventory.diagnostics.count == 1)
        #expect(inspect.runtime.cacheWarmingMode == "idle")
    }

    @Test("Aggregates used skills (slash + model read), tool calls, and fallback catalog")
    func aggregatesSessionInfoSnapshot() throws {
        let now = Date()
        let inspect = PiSessionInspect(
            sessionId: "sess-9",
            cwd: "/repo/app",
            prompt: .init(
                text: "Hello",
                sections: [.init(index: 0, name: "preamble", content: "Hello")]
            ),
            tools: .init(
                active: ["read", "bash", "mcp_query"],
                hidden: [],
                catalog: [
                    .init(name: "read", description: "Read files", origin: .local, isActive: true, schemaEstimatedTokens: 90),
                    .init(name: "bash", description: "Run shell", origin: .local, isActive: true, schemaEstimatedTokens: 110),
                    .init(name: "mcp_query", description: "Query DB", origin: .mcp, namespace: "db", isActive: true, schemaEstimatedTokens: 150),
                ]
            ),
            inventory: .init(
                contextFiles: [.init(scope: "project", name: "AGENTS.md", path: "/repo/app/AGENTS.md")],
                skills: [
                    .init(scope: "project", name: "grill-me", path: "/repo/app/.pi/skills/grill-me/SKILL.md"),
                    .init(scope: "user", name: "rust-audit", path: "/Users/dev/.pi/skills/rust-audit/SKILL.md"),
                    .init(scope: "user", name: "unused-skill", path: "/Users/dev/.pi/skills/unused-skill/SKILL.md"),
                ]
            )
        )

        // User invokes /skill:grill-me (rendered as <skill name="..." location="...">)
        let userSkillItem = TranscriptItem(
            id: "u1",
            kind: .user,
            text: "<skill name=\"grill-me\" location=\"/repo/app/.pi/skills/grill-me/SKILL.md\">\nAsk hard questions.\n</skill>\n\nReview my plan.",
            timestamp: now
        )
        // Agent reads rust-audit SKILL.md via read tool
        let readSkillCall = TranscriptItem(
            id: "t1",
            kind: .toolCall,
            timestamp: now.addingTimeInterval(1),
            toolName: "read",
            toolArguments: .object(["path": .string("/Users/dev/.pi/skills/rust-audit/SKILL.md")]),
            toolStatus: .success,
            toolDurationMs: 120
        )
        // Agent calls bash (failed) and mcp_query (ok)
        let failedBash = TranscriptItem(
            id: "t2",
            kind: .toolCall,
            timestamp: now.addingTimeInterval(2),
            toolName: "bash",
            toolArguments: .object(["command": .string("cargo test")]),
            toolStatus: .failure,
            toolDurationMs: 2500
        )
        let mcpCall = TranscriptItem(
            id: "t3",
            kind: .toolCall,
            timestamp: now.addingTimeInterval(3),
            toolName: "mcp_query",
            toolStatus: .success,
            toolDurationMs: 400
        )
        let compaction = TranscriptItem(
            id: "c1",
            kind: .compaction,
            timestamp: now.addingTimeInterval(4),
            summaryKind: .compaction,
            summaryTokensBefore: 64_000
        )

        let snapshot = SessionInfoSnapshot.build(
            inspect: inspect,
            state: nil,
            stats: nil,
            budget: nil,
            commands: [],
            items: [userSkillItem, readSkillCall, failedBash, mcpCall, compaction],
            subagents: [],
            projectPath: "/repo/app"
        )

        #expect(snapshot.usedSkills.count == 2)
        let grill = try #require(snapshot.usedSkills.first { $0.name == "grill-me" })
        #expect(grill.triggers == [.slashCommand])
        #expect(grill.invocationCount == 1)

        let audit = try #require(snapshot.usedSkills.first { $0.name == "rust-audit" })
        #expect(audit.triggers == [.modelRead])
        #expect(audit.invocationCount == 1)

        #expect(snapshot.loadedSkills.count == 3)
        #expect(snapshot.loadedSkills.filter(\.isUsed).count == 2)

        #expect(snapshot.totalToolCallCount == 3)
        #expect(snapshot.failedToolCallCount == 1)
        let mcpRow = try #require(snapshot.toolUsage.first { $0.name == "mcp_query" })
        #expect(mcpRow.origin == .mcp)
        #expect(mcpRow.namespace == "db")
        #expect(snapshot.compactions.count == 1)
        #expect(snapshot.compactions.first?.tokensBefore == 64_000)

        let readRow = try #require(snapshot.toolUsage.first { $0.name == "read" })
        #expect(readRow.calls.first?.filePath == "/Users/dev/.pi/skills/rust-audit/SKILL.md")
        #expect(readRow.calls.first?.hasDiffCandidate == false)

        let longText = (1...65).map { "line \($0)" }.joined(separator: "\n")
        let chunks = PiSessionInspect.chunkLines(longText, maxLinesPerChunk: 28)
        #expect(chunks.count == 3)
        #expect(chunks.joined(separator: "\n") == longText)
    }
}
