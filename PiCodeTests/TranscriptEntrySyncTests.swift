//
//  TranscriptEntrySyncTests.swift
//  PiCodeTests
//
//  Regression tests covering the broken-entry-chain bug where a startup race
//  between `beginLocalHistoryLoad()` and `entry_appended` (or an out-of-order
//  `entry_appended` advancing `lastEntryId` past unfetched ancestors) detached
//  the active branch, causing `TranscriptHistory` to place newly settled turns
//  ahead of older history and clip them out of `TranscriptStore`'s tail window.
//

import Foundation
import PieCore
import XCTest
@testable import Pie

@MainActor
final class TranscriptEntrySyncTests: XCTestCase {

    // MARK: - Mock Runtime

    private final class MockAgentRuntime: AgentRuntime, @unchecked Sendable {
        let descriptor: HarnessDescriptor = .descriptor(for: .pi)
        var onEvent: ((PiEvent, JSONValue) -> Void)?
        var onDisconnect: ((RuntimeDisconnectReason) -> Void)?
        var onConnectionStateChanged: ((RuntimeConnectionState) -> Void)?
        var onStderr: ((String) -> Void)?
        var onProtocolError: ((String) -> Void)?
        var onResponseWithoutID: ((RPCResponse) -> Void)?
        var onPayloadRecord: ((String) -> Void)?
        var recordsPayloads = false

        private let lock = NSLock()
        private var _entries: [JSONValue] = []
        private var _leafId: String?
        private var _messages: [JSONValue] = []
        private var _recordedGetEntriesSince: [String?] = []

        func setJournal(entries: [JSONValue], leafId: String?, messages: [JSONValue]) {
            lock.lock()
            _entries = entries
            _leafId = leafId
            _messages = messages
            lock.unlock()
        }

        var recordedGetEntriesSince: [String?] {
            lock.lock()
            defer { lock.unlock() }
            return _recordedGetEntriesSince
        }

        func start() throws {}
        func stop() {}
        func sendRaw(_ payload: JSONValue) {}

        func send(_ command: RPCCommand, timeout: TimeInterval) async throws -> RPCResponse {
            switch command {
            case .getEntries(let since):
                let (all, leaf): ([JSONValue], String?) = lock.withLock {
                    _recordedGetEntriesSince.append(since)
                    return (_entries, _leafId)
                }

                let slice: [JSONValue]
                if let since {
                    guard let idx = all.firstIndex(where: { $0.string("id") == since }) else {
                        return RPCResponse(json: .object([
                            "type": .string("response"),
                            "command": .string("get_entries"),
                            "success": .bool(false),
                            "error": .string("Entry not found: \(since)")
                        ]))
                    }
                    slice = Array(all.dropFirst(idx + 1))
                } else {
                    slice = all
                }
                return RPCResponse(json: .object([
                    "type": .string("response"),
                    "command": .string("get_entries"),
                    "success": .bool(true),
                    "data": .object([
                        "entries": .array(slice),
                        "leafId": leaf.map(JSONValue.string) ?? .null
                    ])
                ]))

            case .getMessages:
                let msgs: [JSONValue] = lock.withLock { _messages }
                return RPCResponse(json: .object([
                    "type": .string("response"),
                    "command": .string("get_messages"),
                    "success": .bool(true),
                    "data": .object(["messages": .array(msgs)])
                ]))

            default:
                return RPCResponse(json: .object([
                    "type": .string("response"),
                    "command": .string(command.name),
                    "success": .bool(true),
                    "data": .object([:])
                ]))
            }
        }
    }

    // MARK: - Helpers

    private func makeTempController(
        sessionFile: String? = nil
    ) -> (controller: PiSessionController, cleanup: () -> Void) {
        let suiteName = "app.picode.entrysynctests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-entrysync-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let preferences = PreferencesStore(defaults: defaults)
        let drafts = DraftStore(fileURL: tempDir.appendingPathComponent("drafts.json"))
        let installation = HarnessInstallation(
            harnessID: .pi,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/pi"),
            version: "1.0.3",
            origin: "test"
        )
        let controller = PiSessionController(
            projectPath: tempDir.path,
            sessionFile: sessionFile,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )
        return (controller, {
            controller.stop()
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        })
    }

    private func userMessageJSON(text: String, tsMs: Double) -> JSONValue {
        .object([
            "role": .string("user"),
            "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
            "timestamp": .number(tsMs)
        ])
    }

    private func assistantMessageJSON(text: String, tsMs: Double) -> JSONValue {
        .object([
            "role": .string("assistant"),
            "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
            "timestamp": .number(tsMs),
            "stopReason": .string("stop")
        ])
    }

    private func messageEntryJSON(
        id: String,
        parentId: String?,
        iso: String,
        message: JSONValue
    ) -> JSONValue {
        .object([
            "id": .string(id),
            "parentId": parentId.map(JSONValue.string) ?? .null,
            "timestamp": .string(iso),
            "type": .string("message"),
            "message": message
        ])
    }

    private func customEntryJSON(
        id: String,
        parentId: String?,
        iso: String,
        customType: String = "pi.subagents.agent"
    ) -> JSONValue {
        .object([
            "id": .string(id),
            "parentId": parentId.map(JSONValue.string) ?? .null,
            "timestamp": .string(iso),
            "type": .string("custom"),
            "customType": .string(customType),
            "data": .object(["version": .number(2)])
        ])
    }

    private func v4JSONLLine(from entry: JSONValue, seq: Int) throws -> String {
        guard var obj = entry.objectValue else {
            throw NSError(domain: "TranscriptEntrySyncTests", code: 1)
        }
        obj["kind"] = .string("entry")
        obj["lane"] = .string("main")
        obj["seq"] = .number(Double(seq))
        let data = try JSONCoding.line(.object(obj))
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Tests

    func testTranscriptHistoryFallsBackToContextWhenActiveBranchIsDisconnected() {
        let baseTs: Double = 1_797_700_000_000
        var fullContext: [PiMessage] = []
        for turn in 1...100 {
            let uTs = baseTs + Double(turn * 10_000)
            let aTs = uTs + 1_000
            fullContext.append(PiMessage(raw: userMessageJSON(text: "Old question \(turn)", tsMs: uTs)))
            fullContext.append(PiMessage(raw: assistantMessageJSON(text: "Old answer \(turn)", tsMs: aTs)))
        }
        let u101 = PiMessage(raw: userMessageJSON(text: "<pie-context kind=\"quote\" preview=\"Todo\">Regarding assistant reply:\n> Todo\n</pie-context>\n\nhi", tsMs: baseTs + 2_000_000))
        let a101 = PiMessage(raw: assistantMessageJSON(text: "嗨！👋 想继续聊待办项目，还是聊点别的？", tsMs: baseTs + 2_005_000))
        let u102 = PiMessage(raw: userMessageJSON(text: "？？", tsMs: baseTs + 2_030_000))
        let a102 = PiMessage(raw: assistantMessageJSON(text: "我刚才把「hi」当成单纯打招呼了。", tsMs: baseTs + 2_040_000))
        fullContext.append(contentsOf: [u101, a101, u102, a102])

        // Disconnected tail whose oldest entry references a missing parent (`missing-649`),
        // reproducing the exact state when a gap breaks `activeBranchEntries`.
        let orphanCustom = PiSessionEntry(json: customEntryJSON(
            id: "e-650",
            parentId: "missing-649",
            iso: "2026-12-20T15:25:15.504Z"
        ))
        let e652 = PiSessionEntry(json: messageEntryJSON(
            id: "e-652",
            parentId: "e-650",
            iso: "2026-12-20T15:26:25.132Z",
            message: u101.raw
        ))
        let e654 = PiSessionEntry(json: messageEntryJSON(
            id: "e-654",
            parentId: "e-652",
            iso: "2026-12-20T15:26:45.694Z",
            message: a101.raw
        ))
        let e657 = PiSessionEntry(json: messageEntryJSON(
            id: "e-657",
            parentId: "e-654",
            iso: "2026-12-20T15:27:10.410Z",
            message: u102.raw
        ))
        let e659 = PiSessionEntry(json: messageEntryJSON(
            id: "e-659",
            parentId: "e-657",
            iso: "2026-12-20T15:27:28.158Z",
            message: a102.raw
        ))

        let entries = [orphanCustom, e652, e654, e657, e659]
        XCTAssertFalse(TranscriptBuilder.hasCompleteActiveBranch(entries: entries, leafId: "e-659"))

        let merged = TranscriptHistory.messages(entries: entries, leafId: "e-659", context: fullContext)
        XCTAssertEqual(merged.count, fullContext.count)
        XCTAssertEqual(merged.suffix(4).map(\.textContent), [
            u101.textContent,
            a101.textContent,
            u102.textContent,
            a102.textContent
        ], "Newest turns must stay at the end of history rather than teleporting ahead of older turns")

        let builtItems = TranscriptBuilder.items(messages: merged)
        let store = TranscriptStore(initialPageItemCount: 160, earlierPageItemCount: 80)
        store.updateBaseItems(builtItems, optimisticUserItems: [], liveItems: [], isStreaming: false)
        XCTAssertTrue(store.hasEarlierTranscript)
        XCTAssertEqual(store.turns.last?.prompt?.text, "？？")
        XCTAssertEqual(store.turns.dropLast().last?.prompt?.text, u101.textContent)
    }

    func testStartupEntryAppendedRaceWithLocalHistoryPreservesChainAndNewTurns() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-startup-race-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sessionURL = tempDir.appendingPathComponent("session.jsonl")
        let baseTs: Double = 1_797_700_000_000
        var jsonl = "{\"kind\":\"header\",\"version\":4,\"id\":\"sess-1\",\"createdAt\":1797700000000,\"cwd\":\"\(tempDir.path)\"}\n"

        var diskEntries: [JSONValue] = []
        var contextMessages: [JSONValue] = []
        var prevID: String? = nil
        var seq = 1

        // 100 turns (200 messages > TranscriptStore's 160-item initial window)
        for turn in 1...100 {
            let uTs = baseTs + Double(turn * 10_000)
            let aTs = uTs + 1_000
            let uID = "u-\(turn)"
            let aID = "a-\(turn)"
            let uMsg = userMessageJSON(text: "Turn \(turn) prompt", tsMs: uTs)
            let aMsg = assistantMessageJSON(text: "Turn \(turn) reply", tsMs: aTs)
            let uEntry = messageEntryJSON(id: uID, parentId: prevID, iso: "2026-12-20T11:38:13.916Z", message: uMsg)
            let aEntry = messageEntryJSON(id: aID, parentId: uID, iso: "2026-12-20T11:39:00.118Z", message: aMsg)
            diskEntries.append(uEntry)
            diskEntries.append(aEntry)
            contextMessages.append(uMsg)
            contextMessages.append(aMsg)
            jsonl += try v4JSONLLine(from: uEntry, seq: seq); seq += 1
            jsonl += try v4JSONLLine(from: aEntry, seq: seq); seq += 1
            prevID = aID
        }
        try Data(jsonl.utf8).write(to: sessionURL)

        let (controller, cleanup) = makeTempController(sessionFile: sessionURL.path)
        defer { cleanup() }

        let mock = MockAgentRuntime()
        let sub1 = customEntryJSON(id: "sub-649", parentId: prevID, iso: "2026-12-20T15:25:15.480Z")
        let sub2 = customEntryJSON(id: "sub-650", parentId: "sub-649", iso: "2026-12-20T15:25:15.504Z")
        mock.setJournal(entries: diskEntries + [sub1, sub2], leafId: "sub-650", messages: contextMessages)
        controller.debugAttachMockRuntime(mock)

        // Race: `sub-649` arrives over RPC stdout BEFORE `beginLocalHistoryLoad()` commits!
        controller.debugHandleEvent(.entryAppended(PiSessionEntry(json: sub1)))
        await controller.debugWaitForLocalHistoryLoad()

        // `sub-650` arrives right after `beginLocalHistoryLoad()` finishes.
        controller.debugHandleEvent(.entryAppended(PiSessionEntry(json: sub2)))
        await controller.refreshMessages()
        await controller.refreshEntries()

        XCTAssertTrue(
            TranscriptBuilder.hasCompleteActiveBranch(entries: controller.entries, leafId: controller.leafId),
            "Startup entry_appended race must never leave a missing parent in the active branch"
        )
        XCTAssertEqual(controller.leafId, "sub-650")

        // Now settle Turn 101 and Turn 102 and confirm both remain visible at the bottom.
        let u101Msg = userMessageJSON(text: "<pie-context kind=\"quote\" preview=\"Todo\">> Todo</pie-context>\n\nhi", tsMs: baseTs + 2_000_000)
        let a101Msg = assistantMessageJSON(text: "嗨！👋", tsMs: baseTs + 2_005_000)
        let e652 = messageEntryJSON(id: "e-652", parentId: "sub-650", iso: "2026-12-20T15:26:25.132Z", message: u101Msg)
        let e654 = messageEntryJSON(id: "e-654", parentId: "e-652", iso: "2026-12-20T15:26:45.694Z", message: a101Msg)

        let u102Msg = userMessageJSON(text: "？？", tsMs: baseTs + 2_030_000)
        let a102Msg = assistantMessageJSON(text: "解释一下刚才的引用。", tsMs: baseTs + 2_040_000)
        let e657 = messageEntryJSON(id: "e-657", parentId: "e-654", iso: "2026-12-20T15:27:10.410Z", message: u102Msg)
        let e659 = messageEntryJSON(id: "e-659", parentId: "e-657", iso: "2026-12-20T15:27:28.158Z", message: a102Msg)

        mock.setJournal(
            entries: diskEntries + [sub1, sub2, e652, e654, e657, e659],
            leafId: "e-659",
            messages: contextMessages + [u101Msg, a101Msg, u102Msg, a102Msg]
        )

        await controller.refreshMessages()
        await controller.refreshEntries()

        XCTAssertTrue(TranscriptBuilder.hasCompleteActiveBranch(entries: controller.entries, leafId: controller.leafId))
        XCTAssertEqual(controller.turns.last?.prompt?.text, "？？")
        XCTAssertEqual(controller.turns.dropLast().last?.prompt?.text, PiMessage(raw: u101Msg).textContent)
    }

    func testEntryAppendedWithMissingParentDoesNotAdvanceCursorAndRepairsGap() async {
        let (controller, cleanup) = makeTempController()
        defer { cleanup() }

        let u1 = userMessageJSON(text: "First", tsMs: 1_797_700_001_000)
        let a1 = assistantMessageJSON(text: "First reply", tsMs: 1_797_700_002_000)
        let u2 = userMessageJSON(text: "Second", tsMs: 1_797_700_003_000)
        let a2 = assistantMessageJSON(text: "Second reply", tsMs: 1_797_700_004_000)

        let e1 = messageEntryJSON(id: "e1", parentId: nil, iso: "2026-12-20T10:00:01.000Z", message: u1)
        let e2 = messageEntryJSON(id: "e2", parentId: "e1", iso: "2026-12-20T10:00:02.000Z", message: a1)
        let e3 = messageEntryJSON(id: "e3", parentId: "e2", iso: "2026-12-20T10:00:03.000Z", message: u2)
        let e4 = messageEntryJSON(id: "e4", parentId: "e3", iso: "2026-12-20T10:00:04.000Z", message: a2)
        let e5 = customEntryJSON(id: "e5", parentId: "e4", iso: "2026-12-20T10:00:05.000Z")

        let mock = MockAgentRuntime()
        mock.setJournal(entries: [e1, e2, e3, e4, e5], leafId: "e5", messages: [u1, a1, u2, a2])
        controller.debugAttachMockRuntime(mock)
        controller.debugSeedEntries(
            [PiSessionEntry(json: e1), PiSessionEntry(json: e2)],
            leafId: "e2",
            lastEntryId: "e2"
        )

        // Unsolicited explicit `e5` arrives before agent entries `e3, e4` were fetched.
        controller.debugHandleEvent(.entryAppended(PiSessionEntry(json: e5)))
        XCTAssertEqual(controller.debugLastEntryId, "e2", "Cursor must never leap past unfetched ancestors")
        XCTAssertEqual(controller.leafId, "e2", "Leaf must stay on the last verified branch tip until gap is filled")

        await controller.refreshEntries()

        XCTAssertEqual(mock.recordedGetEntriesSince.first ?? nil, "e2")
        XCTAssertEqual(controller.entries.map(\.id), ["e1", "e2", "e3", "e4", "e5"])
        XCTAssertEqual(controller.leafId, "e5")
        XCTAssertEqual(controller.debugLastEntryId, "e5")
        XCTAssertTrue(TranscriptBuilder.hasCompleteActiveBranch(entries: controller.entries, leafId: controller.leafId))
    }

    func testPerformEntriesRefreshSelfHealsCorruptedGapViaFullReload() async {
        let (controller, cleanup) = makeTempController()
        defer { cleanup() }

        let u1 = userMessageJSON(text: "First", tsMs: 1_797_700_001_000)
        let a1 = assistantMessageJSON(text: "First reply", tsMs: 1_797_700_002_000)
        let e1 = messageEntryJSON(id: "e1", parentId: nil, iso: "2026-12-20T10:00:01.000Z", message: u1)
        let e2 = messageEntryJSON(id: "e2", parentId: "e1", iso: "2026-12-20T10:00:02.000Z", message: a1)
        let e3 = customEntryJSON(id: "e3", parentId: "e2", iso: "2026-12-20T10:00:03.000Z")
        let e4 = customEntryJSON(id: "e4", parentId: "e3", iso: "2026-12-20T10:00:04.000Z")

        let mock = MockAgentRuntime()
        mock.setJournal(entries: [e1, e2, e3, e4], leafId: "e4", messages: [u1, a1])
        controller.debugAttachMockRuntime(mock)

        // Simulate a corrupted cache where `e3` is missing and cursor already reached `e4`.
        controller.debugSeedEntries(
            [PiSessionEntry(json: e1), PiSessionEntry(json: e2), PiSessionEntry(json: e4)],
            leafId: "e4",
            lastEntryId: "e4"
        )
        XCTAssertFalse(TranscriptBuilder.hasCompleteActiveBranch(entries: controller.entries, leafId: controller.leafId))

        await controller.refreshEntries()

        XCTAssertEqual(mock.recordedGetEntriesSince, ["e4", nil], "Broken active branch must trigger a full get_entries reload")
        XCTAssertEqual(controller.entries.map(\.id), ["e1", "e2", "e3", "e4"])
        XCTAssertTrue(TranscriptBuilder.hasCompleteActiveBranch(entries: controller.entries, leafId: controller.leafId))
    }

    func testAgentEndMergesNewMessagesWithoutErasingEarlierTurns() {
        let (controller, cleanup) = makeTempController()
        defer { cleanup() }

        let u1 = PiMessage(raw: userMessageJSON(text: "Turn 1", tsMs: 1_797_700_001_000))
        let a1 = PiMessage(raw: assistantMessageJSON(text: "Reply 1", tsMs: 1_797_700_002_000))
        let u2 = PiMessage(raw: userMessageJSON(text: "Turn 2", tsMs: 1_797_700_003_000))
        let a2 = PiMessage(raw: assistantMessageJSON(text: "Reply 2", tsMs: 1_797_700_004_000))

        // Turn 1 folded via message_end before entries have been synced (new session).
        controller.debugHandleEvent(.messageEnd(u1))
        controller.debugHandleEvent(.messageEnd(a1))
        controller.debugHandleEvent(.agentEnd(messages: [u1, a1], willRetry: false))

        // Turn 2 streams and ends; pi-rs reports ONLY Turn 2's new_messages in agent_end.
        controller.debugHandleEvent(.messageEnd(u2))
        controller.debugHandleEvent(.messageEnd(a2))
        controller.debugHandleEvent(.agentEnd(messages: [u2, a2], willRetry: false))

        XCTAssertEqual(controller.turns.count, 2, "agent_end with new_messages must not wipe earlier turns")
        XCTAssertEqual(controller.turns.map { $0.prompt?.text }, ["Turn 1", "Turn 2"])

        // Synthetic error message present only in agent_end (never delivered via message_end) is appended.
        let errAssistant = PiMessage(raw: .object([
            "role": .string("assistant"),
            "content": .array([]),
            "stopReason": .string("error"),
            "errorMessage": .string("Rate limit exceeded"),
            "timestamp": .number(1_797_700_005_000)
        ]))
        controller.debugHandleEvent(.agentEnd(messages: [errAssistant], willRetry: false))
        XCTAssertTrue(controller.items.contains(where: { $0.errorMessage == "Rate limit exceeded" }))
        XCTAssertEqual(controller.turns.count, 2)
    }
}
