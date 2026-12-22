//
//  PiCodeIOSTests.swift
//  PiCodeIOSTests
//
//  Verifies iOS app model deep-link handling, host/session route state, and
//  PieCore integration running inside the iOS Simulator host app.
//

import Foundation
import PieCore
import XCTest
@testable import PieIOS

@MainActor
final class PiCodeIOSTests: XCTestCase {
    func testIncomingPiePairDeepLinkOpensPairingSheet() {
        let model = IOSAppModel()
        let url = URL(string: "pie-pair://v1?host=h1&code=654321&route=https%3A%2F%2Fmac.local%3A7432")!
        model.handleIncomingURL(url)
        XCTAssertTrue(model.isPairSheetPresented)
        XCTAssertEqual(model.pendingPairingURI, url.absoluteString)
    }

    func testUnrelatedURLSchemeIsIgnored() {
        let model = IOSAppModel()
        let url = URL(string: "https://example.com")!
        model.handleIncomingURL(url)
        XCTAssertFalse(model.isPairSheetPresented)
        XCTAssertNil(model.pendingPairingURI)
    }

    func testActiveSessionRouteIdentityUniquelyCombinesHostAndSession() {
        let routeA = ActiveRemoteSessionRoute(
            hostID: "host-a",
            sessionID: "sess-1",
            cwd: "/repo",
            profile: .interactive,
            title: "Demo"
        )
        let routeB = ActiveRemoteSessionRoute(
            hostID: "host-b",
            sessionID: "sess-1",
            cwd: "/repo",
            profile: .interactive,
            title: "Demo"
        )
        XCTAssertNotEqual(routeA.id, routeB.id)
    }
}
