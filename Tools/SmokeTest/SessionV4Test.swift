//
//  SessionV4Test.swift
//  PiCode smoke test
//
//  Verifies pi-rs v4 JSONL metadata parsing, PiSessionEntry projection,
//  legacy v3 detection, non-mutation, and SessionCatalogDatabase format_version
//  round-trip & schema migration.
//
//      ./Tools/SmokeTest/run-session-v4.sh
//

import Foundation
import SQLite3

@main
enum SessionV4Test {
    static func main() {
        exit(run())
    }
}

private func run() -> Int32 {
    var failures = 0

    func check(_ name: String, _ condition: Bool, _ detail: String = "") {
        if condition {
            print("  ok   \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        } else {
            failures += 1
            print("  FAIL \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        }
    }

    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("picode-session-v4-test-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    func write(_ name: String, lines: [String]) -> URL {
        let url = tempDir.appendingPathComponent(name)
        let content = lines.joined(separator: "\n") + "\n"
        try! Data(content.utf8).write(to: url)
        return url
    }

    let index = SessionIndex()

    print("== v4 JSONL metadata parsing & entry projection ==")
    let v4URL = write("v4-session.jsonl", lines: [
        #"{"kind":"header","version":4,"id":"v4-sess-1","createdAt":1700000000000,"cwd":"/tmp/proj-v4","parentSessionId":"parent-v4-0","metadata":{"owner":"agent"}}"#,
        #"{"kind":"entry","lane":"main","id":"e1","seq":1,"parentId":null,"timestamp":"2023-11-14T22:13:20.123Z","type":"message","message":{"role":"user","content":"Hello v4 string prompt","timestamp":1700000000123}}"#,
        #"{"kind":"entry","lane":"main","id":"e2","seq":2,"parentId":"e1","timestamp":1700000001000,"type":"message","message":{"role":"assistant","content":[{"type":"text","text":"Hi there!"}],"timestamp":1700000001000}}"#,
        #"{"kind":"record","id":"r1","seq":3,"lane":"main","timestamp":"2023-11-14T22:13:22.000Z","type":"operation_started","sourceLeafId":"e1","intent":{"kind":"run","originalPrompt":[],"initialMessages":[]}}"#,
        #"{"kind":"lane","seq":4,"lane":"main","leafId":"e2"}"#,
        #"{"kind":"fact","seq":5,"fact":"name","name":"First v4 title"}"#,
        #"{"kind":"entry","lane":"main","id":"e3","seq":6,"parentId":"e2","timestamp":"2023-11-14T22:13:23.000Z","type":"custom_message","customType":"notice","content":"Extra context","display":true}"#,
        #"{"kind":"entry","lane":"side-lane","id":"e-side","seq":7,"parentId":null,"timestamp":"2023-11-14T22:13:23.500Z","type":"message","message":{"role":"user","content":"Side lane msg","timestamp":1700000003500}}"#,
        #"{"kind":"fact","seq":8,"fact":"name","name":"Final v4 title"}"#
    ])

    let v4Ref = index.parse(fileURL: v4URL)
    check("v4 file parsed", v4Ref != nil)
    if let ref = v4Ref {
        check("v4 formatVersion is .v4", ref.formatVersion == .v4, "\(ref.formatVersion)")
        check("v4 sessionId extracted", ref.sessionId == "v4-sess-1", ref.sessionId ?? "nil")
        check("v4 cwd extracted", ref.cwd == "/tmp/proj-v4", ref.cwd)
        check("v4 createdAt from epoch ms",
              abs(ref.createdAt.timeIntervalSince1970 - 1_700_000_000.0) < 0.001,
              "\(ref.createdAt.timeIntervalSince1970)")
        check("v4 parentSession from parentSessionId",
              ref.parentSession == "parent-v4-0", ref.parentSession ?? "nil")
        check("v4 messageCount counts message entries", ref.messageCount == 3, "\(ref.messageCount)")
        check("v4 firstUserMessage extracted from string content",
              ref.firstUserMessage == "Hello v4 string prompt", ref.firstUserMessage ?? "nil")
        check("v4 last effective fact name wins",
              ref.name == "Final v4 title", ref.name ?? "nil")
    }
    check("v4 detectFormat returns .v4", PiSessionJSONLDecoder.detectFormat(fileURL: v4URL) == .v4)

    let v4Data = try! Data(contentsOf: v4URL)
    let decodedV4 = PiSessionJSONLDecoder.decodeEntries(from: v4Data)
    check("decodeEntries reports .v4", decodedV4.format == .v4)
    check("decodeEntries filters header/record/lane/fact and non-main lanes",
          decodedV4.entries.count == 3, "\(decodedV4.entries.count)")
    let projectedEntries = decodedV4.entries.map(PiSessionEntry.init(json:))
    if projectedEntries.count == 3 {
        let e1 = projectedEntries[0]
        check("projected e1 id/type/timestamp",
              e1.id == "e1" && e1.type == "message" && e1.timestamp != nil)
        check("projected e1 user role/content/timestamp",
              e1.message?.role == "user"
                  && e1.message?.textContent == "Hello v4 string prompt"
                  && e1.message?.timestamp != nil)

        let e2 = projectedEntries[1]
        check("projected e2 converts numeric ms entry timestamp",
              e2.id == "e2" && e2.timestamp != nil,
              "\(String(describing: e2.timestamp))")
        check("projected e2 assistant role/content/timestamp",
              e2.message?.role == "assistant"
                  && e2.message?.textContent == "Hi there!"
                  && e2.message?.timestamp != nil)

        let e3 = projectedEntries[2]
        check("projected e3 preserves custom_message",
              e3.id == "e3" && e3.type == "custom_message" && e3.customType == "notice" && e3.timestamp != nil)
    }

    let v4ClearedNameURL = write("v4-cleared-name.jsonl", lines: [
        #"{"kind":"header","version":4,"id":"v4-sess-2","createdAt":1700000000000,"cwd":"/tmp/proj-v4"}"#,
        #"{"kind":"entry","lane":"main","id":"u1","seq":1,"parentId":null,"timestamp":1700000000100,"type":"message","message":{"role":"user","content":[{"type":"text","text":"Array content prompt"}]}}"#,
        #"{"kind":"fact","seq":2,"fact":"name","name":"Temp title"}"#,
        #"{"kind":"fact","seq":3,"fact":"name"}"#
    ])
    let clearedRef = index.parse(fileURL: v4ClearedNameURL)
    check("v4 fact name omission clears name", clearedRef?.name == nil, clearedRef?.name ?? "nil")
    check("v4 array user content extracted",
          clearedRef?.firstUserMessage == "Array content prompt", clearedRef?.firstUserMessage ?? "nil")
    let clearedDecoded = PiSessionJSONLDecoder.decodeEntries(from: try! Data(contentsOf: v4ClearedNameURL))
    if let first = clearedDecoded.entries.first.map(PiSessionEntry.init(json:)) {
        check("v4 message inherits entry timestamp when absent on message", first.message?.timestamp != nil)
    } else {
        check("v4 message inherits entry timestamp when absent on message", false, "missing entry")
    }

    // Exercise the head < size <= head + tail boundary so a line crossing headBytes is never dropped.
    let paddingText = String(repeating: "x", count: 400)
    let gapURL = write("v4-gap.jsonl", lines: [
        #"{"kind":"header","version":4,"id":"v4-gap","createdAt":1700000000000,"cwd":"/tmp/proj-gap"}"#,
        #"{"kind":"entry","lane":"main","id":"g1","seq":1,"parentId":null,"timestamp":"2023-11-14T22:13:20.123Z","type":"message","message":{"role":"user","content":"\#(paddingText)","timestamp":1700000000123}}"#,
        #"{"kind":"fact","seq":2,"fact":"name","name":"Tail Title After Head"}"#
    ])
    let gapRef = PiSessionJSONLDecoder.parseMetadata(fileURL: gapURL, headBytes: 256, tailBytes: 1024)
    check("v4 contiguous head+tail preserves formatVersion", gapRef?.formatVersion == .v4)
    check("v4 contiguous head+tail preserves boundary-spanning messageCount",
          gapRef?.messageCount == 1, "\(gapRef?.messageCount ?? -1)")
    check("v4 contiguous head+tail preserves boundary-spanning firstUserMessage",
          gapRef?.firstUserMessage == paddingText, "len=\(gapRef?.firstUserMessage?.count ?? -1)")
    check("v4 contiguous head+tail reads tail name",
          gapRef?.name == "Tail Title After Head", gapRef?.name ?? "nil")

    // Exercise a true middle gap where size > headBytes + tailBytes and tailStart lands mid-line.
    let middlePad = String(repeating: "m", count: 600)
    let trueGapURL = write("v4-true-gap.jsonl", lines: [
        #"{"kind":"header","version":4,"id":"v4-true-gap","createdAt":1700000000000,"cwd":"/tmp/proj-true-gap"}"#,
        #"{"kind":"entry","lane":"main","id":"tg1","seq":1,"parentId":null,"timestamp":"2023-11-14T22:13:20.123Z","type":"message","message":{"role":"user","content":"First gap prompt","timestamp":1700000000123}}"#,
        #"{"kind":"entry","lane":"main","id":"tg-mid","seq":2,"parentId":"tg1","timestamp":"2023-11-14T22:13:21.000Z","type":"message","message":{"role":"assistant","content":[{"type":"text","text":"\#(middlePad)"}],"timestamp":1700000001000}}"#,
        #"{"kind":"entry","lane":"main","id":"tg-end","seq":3,"parentId":"tg-mid","timestamp":"2023-11-14T22:13:22.000Z","type":"message","message":{"role":"assistant","content":[{"type":"text","text":"Final reply"}],"timestamp":1700000002000}}"#,
        #"{"kind":"fact","seq":4,"fact":"name","name":"True Gap Tail Name"}"#
    ])
    let trueGapSize = (try? FileManager.default.attributesOfItem(atPath: trueGapURL.path)[.size] as? NSNumber)?.intValue ?? 0
    check("v4 true-gap fixture exceeds headBytes + tailBytes", trueGapSize > 320 + 400, "size=\(trueGapSize)")
    let trueGapRef = PiSessionJSONLDecoder.parseMetadata(fileURL: trueGapURL, headBytes: 320, tailBytes: 400)
    check("v4 true-gap preserves formatVersion & sessionId",
          trueGapRef?.formatVersion == .v4 && trueGapRef?.sessionId == "v4-true-gap")
    check("v4 true-gap preserves head firstUserMessage",
          trueGapRef?.firstUserMessage == "First gap prompt", trueGapRef?.firstUserMessage ?? "nil")
    check("v4 true-gap reads tail name",
          trueGapRef?.name == "True Gap Tail Name", trueGapRef?.name ?? "nil")
    check("v4 true-gap counts head + tail messages cleanly",
          trueGapRef?.messageCount == 2, "\(trueGapRef?.messageCount ?? -1)")

    print("\n== legacy v3 JSONL detection & non-mutation ==")
    let v3URL = write("v3-session.jsonl", lines: [
        #"{"type":"session","version":3,"id":"v3-sess-1","timestamp":"2026-01-02T03:04:05.000Z","cwd":"/tmp/proj-v3","parentSession":"/tmp/parent.jsonl"}"#,
        #"{"type":"message","id":"m1","parentId":null,"timestamp":"2026-01-02T03:04:06.000Z","message":{"role":"user","content":[{"type":"text","text":"Legacy prompt"}],"timestamp":1767323046000}}"#,
        #"{"type":"session_info","id":"s1","parentId":"m1","timestamp":"2026-01-02T03:04:07.000Z","name":"Legacy title"}"#
    ])
    let v3BytesBefore = try! Data(contentsOf: v3URL)
    let v3Ref = index.parse(fileURL: v3URL)
    check("v3 file parsed", v3Ref != nil)
    if let ref = v3Ref {
        check("v3 formatVersion is .legacyV3", ref.formatVersion == .legacyV3, "\(ref.formatVersion)")
        check("v3 sessionId preserved", ref.sessionId == "v3-sess-1")
        check("v3 cwd preserved", ref.cwd == "/tmp/proj-v3")
        check("v3 name preserved", ref.name == "Legacy title", ref.name ?? "nil")
        check("v3 firstUserMessage preserved", ref.firstUserMessage == "Legacy prompt")
        check("v3 parentSession preserved", ref.parentSession == "/tmp/parent.jsonl")
        check("v3 messageCount preserved", ref.messageCount == 1)
    }
    check("v3 detectFormat returns .legacyV3", PiSessionJSONLDecoder.detectFormat(fileURL: v3URL) == .legacyV3)
    let v3Decoded = PiSessionJSONLDecoder.decodeEntries(from: v3BytesBefore)
    check("v3 decodeEntries reports .legacyV3 and skips session header",
          v3Decoded.format == .legacyV3 && v3Decoded.entries.count == 2,
          "\(v3Decoded.format), count=\(v3Decoded.entries.count)")
    let v3BytesAfter = try! Data(contentsOf: v3URL)
    check("v3 file remains byte-for-byte untouched", v3BytesBefore == v3BytesAfter)

    print("\n== SessionCatalogDatabase format_version round-trip & migration ==")
    let roundTripURL = tempDir.appendingPathComponent("roundtrip.db")
    let rtCatalog = SessionCatalogDatabase(url: roundTripURL)
    let now = Date(timeIntervalSince1970: 1_700_000_100)
    let group = ProjectGroup(
        id: "/tmp/proj-rt",
        path: "/tmp/proj-rt",
        name: "proj-rt",
        sessions: [
            SessionRef(
                id: "rt-v4",
                sessionId: "rt-v4",
                filePath: v4URL.path,
                name: "V4 Chat",
                cwd: "/tmp/proj-rt",
                createdAt: now,
                updatedAt: now,
                messageCount: 3,
                firstUserMessage: "hi",
                parentSession: nil,
                harnessID: .pi,
                formatVersion: .v4
            ),
            SessionRef(
                id: "rt-v3",
                sessionId: "rt-v3",
                filePath: v3URL.path,
                name: "V3 Chat",
                cwd: "/tmp/proj-rt",
                createdAt: now,
                updatedAt: now.addingTimeInterval(-10),
                messageCount: 1,
                firstUserMessage: "old",
                parentSession: nil,
                harnessID: .pi,
                formatVersion: .legacyV3
            )
        ]
    )
    rtCatalog.save(projects: [group])
    // Serialize behind the async save queue before opening a second connection.
    let sameReload = Dictionary(uniqueKeysWithValues: rtCatalog.loadProjects().flatMap(\.sessions).map { ($0.id, $0) })
    check("round-trip preserves .v4 on same instance", sameReload["rt-v4"]?.formatVersion == .v4)
    check("round-trip preserves .legacyV3 on same instance", sameReload["rt-v3"]?.formatVersion == .legacyV3)

    let freshCatalog = SessionCatalogDatabase(url: roundTripURL)
    let freshReload = Dictionary(uniqueKeysWithValues: freshCatalog.loadProjects().flatMap(\.sessions).map { ($0.id, $0) })
    check("round-trip preserves .v4 across reopen", freshReload["rt-v4"]?.formatVersion == .v4)
    check("round-trip preserves .legacyV3 across reopen", freshReload["rt-v3"]?.formatVersion == .legacyV3)

    // Legacy schema table without format_version column (user_version == 0).
    let legacyDBURL = tempDir.appendingPathComponent("legacy-schema.db")
    var dbHandle: OpaquePointer?
    check("opened legacy schema db",
          sqlite3_open_v2(legacyDBURL.path, &dbHandle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
    if let dbHandle {
        let seedSQL = """
            CREATE TABLE sessions (
                id TEXT PRIMARY KEY,
                session_id TEXT,
                file_path TEXT,
                name TEXT,
                cwd TEXT NOT NULL,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                message_count INTEGER NOT NULL,
                first_user_message TEXT,
                parent_session TEXT,
                harness_id TEXT,
                is_pinned INTEGER NOT NULL DEFAULT 0
            );
            INSERT INTO sessions VALUES ('stale-claude', 'c1', '/tmp/claude.jsonl', 'Claude', '/tmp/proj', 1, 4, 1, 'hi', NULL, 'claude-code', 0);
            INSERT INTO sessions VALUES ('pi-row', 'p1', '/tmp/pi.jsonl', 'Pi', '/tmp/proj', 1, 3, 1, 'hi', NULL, 'pi', 0);
            INSERT INTO sessions VALUES ('empty-row', 'e1', '/tmp/empty.jsonl', 'Empty', '/tmp/proj', 1, 2, 1, 'hi', NULL, '', 0);
            INSERT INTO sessions VALUES ('null-row', 'n1', '/tmp/null.jsonl', 'Null', '/tmp/proj', 1, 1, 1, 'hi', NULL, NULL, 0);
            """
        check("seeded legacy schema db", sqlite3_exec(dbHandle, seedSQL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(dbHandle)

        let migrated = SessionCatalogDatabase(url: legacyDBURL)
        let loaded = Dictionary(uniqueKeysWithValues: migrated.loadProjects().flatMap(\.sessions).map { ($0.id, $0) })
        check("migrated db skips stale claude-code row (Task 1 ruling)", loaded["stale-claude"] == nil)
        check("migrated db preserves pi row with .unknown formatVersion",
              loaded["pi-row"]?.harnessID == .pi && loaded["pi-row"]?.formatVersion == .unknown)
        check("migrated db maps empty harness_id to .pi", loaded["empty-row"]?.harnessID == .pi)
        check("migrated db maps NULL harness_id to .pi", loaded["null-row"]?.harnessID == .pi)

        // Verify PRAGMA user_version bumped to >= 2 and format_version column exists.
        var verifyHandle: OpaquePointer?
        if sqlite3_open_v2(legacyDBURL.path, &verifyHandle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
           let verifyHandle {
            defer { sqlite3_close(verifyHandle) }
            var stmt: OpaquePointer?
            var userVersion: Int32 = 0
            if sqlite3_prepare_v2(verifyHandle, "PRAGMA user_version;", -1, &stmt, nil) == SQLITE_OK {
                if sqlite3_step(stmt) == SQLITE_ROW { userVersion = sqlite3_column_int(stmt, 0) }
                sqlite3_finalize(stmt)
            }
            check("migrated db bumped PRAGMA user_version to 2", userVersion == 2, "\(userVersion)")

            var hasFormatColumn = false
            if sqlite3_prepare_v2(verifyHandle, "PRAGMA table_info(sessions);", -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let cName = sqlite3_column_text(stmt, 1), String(cString: cName) == "format_version" {
                        hasFormatColumn = true
                    }
                }
                sqlite3_finalize(stmt)
            }
            check("migrated db has format_version column", hasFormatColumn)
        } else {
            check("reopened migrated db for schema inspection", false)
        }
    }

    // Incompatible legacy schema table missing required columns should rebuild cleanly.
    let brokenDBURL = tempDir.appendingPathComponent("broken-schema.db")
    var brokenHandle: OpaquePointer?
    if sqlite3_open_v2(brokenDBURL.path, &brokenHandle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
       let brokenHandle {
        sqlite3_exec(brokenHandle, "CREATE TABLE sessions (id TEXT PRIMARY KEY);", nil, nil, nil)
        sqlite3_close(brokenHandle)
        let rebuilt = SessionCatalogDatabase(url: brokenDBURL)
        check("incomplete schema loads empty without crashing", rebuilt.loadProjects().isEmpty)
        rebuilt.save(projects: [group])
        let afterSave = rebuilt.loadProjects().flatMap(\.sessions)
        check("incomplete schema accepts saves after rebuild", afterSave.count == 2, "\(afterSave.count)")
    } else {
        check("opened incomplete schema db", false)
    }

    print(failures == 0 ? "\nRESULT: all checks passed" : "\nRESULT: \(failures) check(s) failed")
    return failures == 0 ? 0 : 1
}
