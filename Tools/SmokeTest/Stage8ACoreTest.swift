//
//  Stage8ACoreTest.swift
//  Tools/SmokeTest
//
//  Standalone zero-dependency verification for Stage 8A Browser Phase 3
//  (`LocalBrowserMCPBridge`, Streamable HTTP MCP protocol, Bearer auth,
//  `PI_EPHEMERAL_MCP_SERVERS` serialization, and live loopback TCP round-trip).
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

private final class MockBrowserExecutor: BrowserMCPToolExecutor, Sendable {
    let calls = Mutex<[(String, JSONValue)]>([])

    func executeBrowserTool(name: String, arguments: JSONValue) async -> BrowserMCPToolResult {
        calls.withLock { $0.append((name, arguments)) }
        switch name {
        case "browser_snapshot":
            return .text("URL: http://localhost:5173/\n@e1 [button] \"Sign In\"")
        case "browser_screenshot":
            return BrowserMCPToolResult(
                content: [
                    .image(base64: "iVBORw0KGgo=", mimeType: "image/png"),
                    .text("Captured screenshot")
                ],
                isError: false
            )
        default:
            return .text("executed \(name)")
        }
    }
}

@main
struct Stage8ACoreTest {
    static func main() async {
        print("== Stage 8A Browser MCP core tests ==")

        // 1. Bearer token generation & PI_EPHEMERAL_MCP_SERVERS merging
        let t1 = BrowserMCPServerDescriptor.generateBearerToken()
        let t2 = BrowserMCPServerDescriptor.generateBearerToken()
        check(t1.count == 64 && t2.count == 64 && t1 != t2, "generates unique 256-bit hex bearer tokens")

        let desc = BrowserMCPServerDescriptor(port: 43210, bearerToken: t1, mcpSessionID: "sess-1")
        let envJSON = desc.mergedEphemeralEnvJSON(
            existingEnvJSON: #"{"other":{"url":"http://127.0.0.1:9000/mcp"}}"#
        )
        if let decoded = try? JSONCoding.decode(Data(envJSON.utf8)) {
            check(decoded.object("other")?.string("url") == "http://127.0.0.1:9000/mcp", "preserves existing ephemeral MCP server entries")
            check(decoded.object("pie_browser")?.string("url") == "http://127.0.0.1:43210/mcp", "writes pie_browser loopback URL")
            check(decoded.object("pie_browser")?.object("headers")?.string("Authorization") == "Bearer \(t1)", "writes Bearer Authorization header")
            check(decoded.object("pie_browser")?.string("exposure") == "direct", "sets pie_browser exposure to direct")
        } else {
            check(false, "mergedEphemeralEnvJSON decodes cleanly")
        }

        // 2. Constant-time bearer verification
        check(BrowserMCPProtocol.verifyBearerAuthorization("Bearer \(t1)", expectedToken: t1), "accepts matching Bearer token")
        check(BrowserMCPProtocol.verifyBearerAuthorization("bearer \(t1)", expectedToken: t1), "accepts case-insensitive Bearer scheme")
        check(!BrowserMCPProtocol.verifyBearerAuthorization("Bearer wrong", expectedToken: t1), "rejects wrong Bearer token")
        check(!BrowserMCPProtocol.verifyBearerAuthorization(nil, expectedToken: t1), "rejects missing Authorization header")
        check(!BrowserMCPProtocol.verifyBearerAuthorization("Basic abc", expectedToken: t1), "rejects non-Bearer scheme")

        // 3. HTTP/1.1 framing parser
        let rawPost = "POST /mcp?foo=1 HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 17\r\nAuthorization: Bearer abc\r\n\r\n{\"method\":\"ping\"}"
        if case .parsed(let req) = BrowserMCPHTTPParser.parse(Data(rawPost.utf8)) {
            check(req.method == "POST" && req.path == "/mcp", "parses HTTP method and strips query string")
            check(req.header("authorization") == "Bearer abc", "lowercases header keys")
            check(String(data: req.body, encoding: .utf8) == "{\"method\":\"ping\"}", "extracts exact Content-Length body")
        } else {
            check(false, "parses valid HTTP POST frame")
        }
        check(BrowserMCPHTTPParser.parse(Data("POST /mcp HTTP/1.1\r\nContent-Length: 50\r\n\r\nshort".utf8)) == .incomplete, "detects incomplete HTTP body")

        // 4. Tool schema annotations (readOnlyHint aligns with Stage 7 permissions!)
        let toolsByName: [String: JSONValue] = Dictionary(
            uniqueKeysWithValues: BrowserMCPProtocol.toolDefinitionsJSON.compactMap { tool in
                tool.string("name").map { ($0, tool) }
            }
        )
        check(toolsByName.count == 7, "exposes all 7 browser MCP tools")
        check(toolsByName["browser_snapshot"]?.object("annotations")?.bool("readOnlyHint") == true, "browser_snapshot marked readOnlyHint=true")
        check(toolsByName["browser_screenshot"]?.object("annotations")?.bool("readOnlyHint") == true, "browser_screenshot marked readOnlyHint=true")
        check(toolsByName["browser_console"]?.object("annotations")?.bool("readOnlyHint") == true, "browser_console marked readOnlyHint=true")
        check(toolsByName["browser_network"]?.object("annotations")?.bool("readOnlyHint") == true, "browser_network marked readOnlyHint=true")
        check(toolsByName["browser_navigate"]?.object("annotations")?.bool("readOnlyHint") == false, "browser_navigate marked readOnlyHint=false")
        check(toolsByName["browser_click"]?.object("annotations")?.bool("readOnlyHint") == false, "browser_click marked readOnlyHint=false")
        check(toolsByName["browser_type"]?.object("annotations")?.bool("readOnlyHint") == false, "browser_type marked readOnlyHint=false")

        // 5. PiSessionState capabilities.ephemeralMcp parsing
        let modernState = PiSessionState(json: .object(["capabilities": .object(["ephemeralMcp": .bool(true)])]))
        let legacyState = PiSessionState(json: .object(["sessionId": .string("old")]))
        check(modernState.supportsEphemeralMCP, "PiSessionState decodes capabilities.ephemeralMcp=true")
        check(!legacyState.supportsEphemeralMCP, "legacy PiSessionState defaults supportsEphemeralMCP=false")

        // 6. Live loopback NWListener end-to-end HTTP + JSON-RPC 2.0 round-trip
        let mock = MockBrowserExecutor()
        let bridge = LocalBrowserMCPBridge(executor: mock)
        do {
            let live = try await bridge.start()
            defer { bridge.stop() }
            check(live.port > 0, "LocalBrowserMCPBridge binds ephemeral loopback port \(live.port)")

            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }

            // 6a. Unauthenticated POST -> 401
            var unauthReq = URLRequest(url: live.endpointURL)
            unauthReq.httpMethod = "POST"
            unauthReq.httpBody = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}".utf8)
            let (_, unauthResp) = try await session.data(for: unauthReq)
            check((unauthResp as? HTTPURLResponse)?.statusCode == 401, "rejects unauthenticated loopback POST with 401")

            // 6b. Authenticated GET -> 405 Method Not Allowed
            var getReq = URLRequest(url: live.endpointURL)
            getReq.httpMethod = "GET"
            getReq.setValue("Bearer \(live.bearerToken)", forHTTPHeaderField: "Authorization")
            let (_, getResp) = try await session.data(for: getReq)
            check((getResp as? HTTPURLResponse)?.statusCode == 405, "answers authenticated GET /mcp with 405")

            // 6c. initialize -> 200 JSON + Mcp-Session-Id
            var initReq = URLRequest(url: live.endpointURL)
            initReq.httpMethod = "POST"
            initReq.setValue("Bearer \(live.bearerToken)", forHTTPHeaderField: "Authorization")
            initReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            initReq.httpBody = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\"}}".utf8)
            let (initData, initResp) = try await session.data(for: initReq)
            let initHTTP = initResp as? HTTPURLResponse
            let initJSON = try JSONCoding.decode(initData)
            check(initHTTP?.statusCode == 200, "initialize returns HTTP 200")
            check(initHTTP?.value(forHTTPHeaderField: "Mcp-Session-Id") == live.mcpSessionID, "initialize includes Mcp-Session-Id header")
            check(initJSON.object("result")?.string("protocolVersion") == "2025-11-25", "initialize negotiates protocolVersion")

            // 6d. notifications/initialized -> 202 Accepted
            var notifyReq = URLRequest(url: live.endpointURL)
            notifyReq.httpMethod = "POST"
            notifyReq.setValue("Bearer \(live.bearerToken)", forHTTPHeaderField: "Authorization")
            notifyReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            notifyReq.httpBody = Data("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}".utf8)
            let (_, notifyResp) = try await session.data(for: notifyReq)
            check((notifyResp as? HTTPURLResponse)?.statusCode == 202, "notifications/initialized returns HTTP 202")

            // 6e. tools/list -> 7 tools
            var listReq = URLRequest(url: live.endpointURL)
            listReq.httpMethod = "POST"
            listReq.setValue("Bearer \(live.bearerToken)", forHTTPHeaderField: "Authorization")
            listReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            listReq.httpBody = Data("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}".utf8)
            let (listData, _) = try await session.data(for: listReq)
            let listJSON = try JSONCoding.decode(listData)
            check(listJSON.object("result")?.array("tools")?.count == 7, "tools/list returns 7 browser tools over loopback HTTP")

            // 6f. tools/call -> dispatches to executor and returns image + text
            var callReq = URLRequest(url: live.endpointURL)
            callReq.httpMethod = "POST"
            callReq.setValue("Bearer \(live.bearerToken)", forHTTPHeaderField: "Authorization")
            callReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            callReq.httpBody = Data("{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"browser_screenshot\",\"arguments\":{}}}".utf8)
            let (callData, _) = try await session.data(for: callReq)
            let callJSON = try JSONCoding.decode(callData)
            let blocks = callJSON.object("result")?.array("content") ?? []
            check(blocks.count == 2 && blocks[0].string("type") == "image", "tools/call browser_screenshot returns image content block")
            check(mock.calls.withLock { $0.first?.0 } == "browser_screenshot", "executor received browser_screenshot tool call")
        } catch {
            check(false, "Live LocalBrowserMCPBridge threw unexpected error: \(error)")
        }

        let totalFailures = failures.withLock { $0 }
        if totalFailures > 0 {
            print("\nRESULT: \(totalFailures) Stage 8A core check(s) failed")
            exit(1)
        }
        print("\nRESULT: all Stage 8A core checks passed")
    }
}
