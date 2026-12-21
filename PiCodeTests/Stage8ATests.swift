//
//  Stage8ATests.swift
//  PiCodeTests
//
//  Integration & regression tests for Stage 8A Browser Phase 3:
//  - Loopback `LocalBrowserMCPBridge` Bearer Token auth + Streamable HTTP MCP round-trip.
//  - `BrowserSessionMCPExecutor` URL scheme enforcement, Pause / Take Over lock,
//    and Isolated-World `@eN` snapshot / click / type execution on a live `ManagedBrowserTab`.
//  - `PreferencesStore.browserAgentAutomationEnabled` & `PiSessionState.supportsEphemeralMCP`.
//

import Foundation
import XCTest
@testable import Pie

final class Stage8ATests: XCTestCase {

    private final class StubExecutor: BrowserMCPToolExecutor, Sendable {
        func executeBrowserTool(name: String, arguments: JSONValue) async -> BrowserMCPToolResult {
            .text("stub:\(name)")
        }
    }

    func testLocalBrowserMCPBridgeAuthAndProtocolRoundTrip() async throws {
        let bridge = LocalBrowserMCPBridge(executor: StubExecutor())
        let desc = try await bridge.start()
        defer { bridge.stop() }

        XCTAssertGreaterThan(desc.port, 0)
        XCTAssertEqual(desc.bearerToken.count, 64)

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        // Missing Authorization header must return 401.
        var badReq = URLRequest(url: desc.endpointURL)
        badReq.httpMethod = "POST"
        badReq.httpBody = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}".utf8)
        let (_, badResp) = try await session.data(for: badReq)
        XCTAssertEqual((badResp as? HTTPURLResponse)?.statusCode, 401)

        // GET /mcp returns 405 Method Not Allowed (Streamable HTTP no-SSE signal).
        var getReq = URLRequest(url: desc.endpointURL)
        getReq.httpMethod = "GET"
        getReq.setValue("Bearer \(desc.bearerToken)", forHTTPHeaderField: "Authorization")
        let (_, getResp) = try await session.data(for: getReq)
        XCTAssertEqual((getResp as? HTTPURLResponse)?.statusCode, 405)

        // POST /mcp initialize -> 200 OK with Mcp-Session-Id.
        var initReq = URLRequest(url: desc.endpointURL)
        initReq.httpMethod = "POST"
        initReq.setValue("Bearer \(desc.bearerToken)", forHTTPHeaderField: "Authorization")
        initReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        initReq.httpBody = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-03-26\"}}".utf8)
        let (initData, initResp) = try await session.data(for: initReq)
        XCTAssertEqual((initResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual((initResp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Mcp-Session-Id"), desc.mcpSessionID)
        let initJSON = try JSONCoding.decode(initData)
        XCTAssertEqual(initJSON.object("result")?.string("protocolVersion"), "2025-03-26")

        // POST /mcp tools/call -> dispatches to executor.
        var callReq = URLRequest(url: desc.endpointURL)
        callReq.httpMethod = "POST"
        callReq.setValue("Bearer \(desc.bearerToken)", forHTTPHeaderField: "Authorization")
        callReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        callReq.httpBody = Data("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"browser_snapshot\",\"arguments\":{}}}".utf8)
        let (callData, callResp) = try await session.data(for: callReq)
        XCTAssertEqual((callResp as? HTTPURLResponse)?.statusCode, 200)
        let callJSON = try JSONCoding.decode(callData)
        XCTAssertEqual(callJSON.object("result")?.array("content")?.first?.string("text"), "stub:browser_snapshot")
    }

    @MainActor
    func testBrowserExecutorEnforcesURLSafetyPauseTakeOverAndIsolatedWorldDOM() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-stage8a-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let manager = BrowserSessionManager(historyFileURL: tempDir.appendingPathComponent("history.json"))
        defer { manager.stopAll() }

        let sessionKey = "session-stage8a-test"
        let executor = BrowserSessionMCPExecutor(browserManager: manager) {
            BrowserSessionMCPExecutor.TargetContext(
                sessionKey: sessionKey,
                projectPath: tempDir.path,
                profileMode: .ephemeral
            )
        }

        // Disallowed URL schemes must fail closed.
        let fileResult = await executor.executeBrowserTool(
            name: "browser_navigate",
            arguments: .object(["url": .string("file:///etc/passwd")])
        )
        XCTAssertTrue(fileResult.isError)

        let jsResult = await executor.executeBrowserTool(
            name: "browser_navigate",
            arguments: .object(["url": .string("javascript:alert(1)")])
        )
        XCTAssertTrue(jsResult.isError)

        // Load a deterministic HTML fixture into the live WKWebView tab.
        let tab = manager.ensureActiveTab(
            forSessionKey: sessionKey,
            projectPath: tempDir.path,
            profileMode: .ephemeral
        )
        let html = """
        <!doctype html>
        <html>
        <head><title>Stage 8A Fixture</title></head>
        <body>
          <h1>Fixture Heading</h1>
          <label for="name-input">Your Name</label>
          <input id="name-input" type="text" placeholder="Enter name" />
          <button id="go-btn" onclick="document.getElementById('out').textContent = 'Hello ' + document.getElementById('name-input').value">Submit</button>
          <div id="out"></div>
        </body>
        </html>
        """
        tab.webView.loadHTMLString(html, baseURL: URL(string: "http://127.0.0.1/"))
        await tab.waitForNavigationSettle(timeoutSeconds: 3.0)

        // Snapshot assigns @eN refs in pie.automation isolated world.
        let snapResult = await executor.executeBrowserTool(
            name: "browser_snapshot",
            arguments: .object([:])
        )
        XCTAssertFalse(snapResult.isError)
        let snapText = snapResult.content.compactMap { block -> String? in
            if case .text(let s) = block { return s }
            return nil
        }.joined()
        XCTAssertTrue(snapText.contains("Stage 8A Fixture"))
        XCTAssertTrue(snapText.contains("@e1"))
        XCTAssertTrue(snapText.contains("@e2"))

        // Type into @e1 and click @e2.
        let typeResult = await executor.executeBrowserTool(
            name: "browser_type",
            arguments: .object([
                "ref": .string("@e1"),
                "text": .string("Pie"),
                "clear": .bool(true)
            ])
        )
        XCTAssertFalse(typeResult.isError, "browser_type failed: \(typeResult)")

        let clickResult = await executor.executeBrowserTool(
            name: "browser_click",
            arguments: .object(["ref": .string("@e2")])
        )
        XCTAssertFalse(clickResult.isError, "browser_click failed: \(clickResult)")

        let afterSnap = await executor.executeBrowserTool(
            name: "browser_snapshot",
            arguments: .object([:])
        )
        let afterText = afterSnap.content.compactMap { block -> String? in
            if case .text(let s) = block { return s }
            return nil
        }.joined()
        XCTAssertTrue(afterText.contains("Hello Pie"), "Expected 'Hello Pie' in snapshot: \(afterText)")

        // Pause / Take Over blocks agent automation until Resume Agent is invoked.
        tab.takeOverFromAgent()
        XCTAssertTrue(tab.isAgentControlPaused)
        let blocked = await executor.executeBrowserTool(
            name: "browser_click",
            arguments: .object(["ref": .string("@e2")])
        )
        XCTAssertTrue(blocked.isError)

        tab.resumeAgentControl()
        XCTAssertFalse(tab.isAgentControlPaused)
        let resumed = await executor.executeBrowserTool(
            name: "browser_snapshot",
            arguments: .object([:])
        )
        XCTAssertFalse(resumed.isError)
    }

    @MainActor
    func testPreferencesAndCapabilitiesDefaultCorrectly() {
        let suiteName = "Stage8ATests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = PreferencesStore(defaults: defaults)
        XCTAssertTrue(prefs.browserAgentAutomationEnabled)
        prefs.browserAgentAutomationEnabled = false
        prefs.persist()

        let reloaded = PreferencesStore(defaults: defaults)
        XCTAssertFalse(reloaded.browserAgentAutomationEnabled)

        let stateWithCap = PiSessionState(json: .object(["capabilities": .object(["ephemeralMcp": .bool(true)])]))
        XCTAssertTrue(stateWithCap.supportsEphemeralMCP)
    }
}
