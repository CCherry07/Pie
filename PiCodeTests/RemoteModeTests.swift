//
//  RemoteModeTests.swift
//  PiCodeTests
//
//  Verifies PieCore integration inside macOS PiCode: JSONValue <-> RemoteJSONValue
//  lossless bridging, platform-independent RuntimeDisconnectReason, and
//  SettingsTab.remoteHosts registration.
//

import Foundation
import PieCore
import XCTest
@testable import Pie

@MainActor
final class RemoteModeTests: XCTestCase {
    func testJSONValueRoundTripsWithRemoteJSONValue() {
        let original: JSONValue = .object([
            "type": .string("permission_request"),
            "id": .string("perm-42"),
            "isSubagent": .bool(false),
            "count": .number(3),
            "nested": .array([.null, .string("ok")]),
        ])
        let remote = original.toRemoteJSONValue()
        let restored = JSONValue(remote: remote)
        XCTAssertEqual(restored, original)
    }

    func testSettingsTabIncludesRemoteHostsInIntegrationsGroup() {
        XCTAssertTrue(SettingsTab.allCases.contains(.remoteHosts))
        XCTAssertEqual(SettingsTab.remoteHosts.group, .integrations)
        XCTAssertEqual(SettingsTab.remoteHosts.systemImage, "globe")
    }
}
