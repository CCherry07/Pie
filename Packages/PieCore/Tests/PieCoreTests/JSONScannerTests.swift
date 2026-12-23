//
//  JSONScannerTests.swift
//  PieCoreTests
//
//  Verifies explicit-stack `JSONValue`/`JSONScanner` decoding for deeply nested
//  session-tree payloads and dynamic runtime `PieCoreL10n` localization.
//

import Foundation
import Testing
@testable import PieCore

@Suite("PieCore Unified JSONValue & Localization")
struct JSONScannerTests {
    @Test("Decodes and round-trips depth-200 nested JSON without recursive stack overflow")
    func decodesDeeplyNestedJSONWithoutOverflow() throws {
        var json = "\"leaf\""
        for i in 0..<200 {
            json = "{\"level_\(i)\":\(json)}"
        }
        let data = Data(json.utf8)
        let decoded = try JSONValue.decode(from: data)
        let reencoded = try decoded.encodedData()
        let reparsed = try JSONCoding.decode(reencoded)
        #expect(reparsed == decoded)

        var cursor: JSONValue? = reparsed
        for i in stride(from: 199, through: 0, by: -1) {
            cursor = cursor?["level_\(i)"]
        }
        #expect(cursor?.stringValue == "leaf")
    }

    @Test("RemoteJSONValue typealias is identical to JSONValue")
    func remoteJSONValueAliasMatchesJSONValue() throws {
        let value: RemoteJSONValue = .object([
            "count": .number(42),
            "flag": .bool(true),
            "name": .string("pie"),
        ])
        let asJSON: JSONValue = value
        #expect(asJSON.int("count") == 42)
        #expect(asJSON.bool("flag") == true)
        #expect(asJSON.string("name") == "pie")
    }

    @Test("PieCoreL10n resolves English and Simplified Chinese dynamically at runtime")
    func runtimeLocalizationSwitchesBetweenEnglishAndChinese() {
        let previous = PieCoreL10n.currentLanguage
        defer { PieCoreL10n.setLanguage(previous) }

        PieCoreL10n.setLanguage(.english)
        let en = PieCoreL10n.string("Connected to remote host \("Devbox")")
        #expect(en == "Connected to remote host Devbox")

        PieCoreL10n.setLanguage(.simplifiedChinese)
        let zh = PieCoreL10n.string("Connected to remote host \("Devbox")")
        #expect(zh == "已连接到远程主机 Devbox")
    }
}
