//
//  BrowserMCPModels.swift
//  PiCode
//
//  Zero-dependency core protocol, HTTP/1.1 framing, constant-time Bearer Token
//  verification, Streamable HTTP JSON-RPC 2.0 router, tool definitions, and
//  `PI_EPHEMERAL_MCP_SERVERS` environment serializer for Pie's local browser
//  MCP bridge (`pie_browser`).
//

import CryptoKit
import Foundation
import Security

// MARK: - Ephemeral server descriptor

/// Connection metadata for one session-scoped loopback `pie_browser` MCP bridge.
struct BrowserMCPServerDescriptor: Equatable, Sendable {
    static let serverName = "pie_browser"
    static let endpointPath = "/mcp"
    static let envVariableName = "PI_EPHEMERAL_MCP_SERVERS"

    var port: UInt16
    var bearerToken: String
    var mcpSessionID: String

    var endpointURL: URL {
        URL(string: "http://127.0.0.1:\(port)\(Self.endpointPath)")!
    }

    /// Generates a cryptographically secure 256-bit hex bearer token.
    static func generateBearerToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
        // Fallback using CryptoKit SymmetricKey if SecRandomCopyBytes fails unexpectedly.
        let key = SymmetricKey(size: .bits256)
        return key.withUnsafeBytes { raw in
            raw.map { String(format: "%02x", $0) }.joined()
        }
    }

    /// Serializes `PI_EPHEMERAL_MCP_SERVERS` JSON, preserving any existing entries
    /// already present in `existingEnvJSON` while setting/updating `pie_browser`.
    func mergedEphemeralEnvJSON(existingEnvJSON: String? = nil) -> String {
        var servers: [String: JSONValue] = [:]
        if let existing = existingEnvJSON?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty,
           let data = existing.data(using: .utf8),
           let decoded = try? JSONCoding.decode(data),
           case .object(let root) = decoded {
            if let nested = root["mcpServers"], case .object(let inner) = nested, root.count == 1 {
                servers = inner
            } else {
                servers = root
            }
        }
        servers[Self.serverName] = .object([
            "url": .string(endpointURL.absoluteString),
            "headers": .object([
                "Authorization": .string("Bearer \(bearerToken)")
            ]),
            "exposure": .string("direct")
        ])
        let payload = JSONValue.object(servers)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        if let data = try? encoder.encode(payload),
           let string = String(data: data, encoding: .utf8) {
            return string
        }
        return "{}"
    }
}

// MARK: - Tool executor seam (decoupled from WebKit / Features)

/// One content block returned inside an MCP `tools/call` result.
enum BrowserMCPContentBlock: Equatable, Sendable {
    case text(String)
    case image(base64: String, mimeType: String)

    var json: JSONValue {
        switch self {
        case .text(let text):
            return .object([
                "type": .string("text"),
                "text": .string(text)
            ])
        case .image(let base64, let mimeType):
            return .object([
                "type": .string("image"),
                "data": .string(base64),
                "mimeType": .string(mimeType)
            ])
        }
    }
}

struct BrowserMCPToolResult: Equatable, Sendable {
    var content: [BrowserMCPContentBlock]
    var isError: Bool = false

    static func text(_ text: String, isError: Bool = false) -> BrowserMCPToolResult {
        BrowserMCPToolResult(content: [.text(text)], isError: isError)
    }

    static func error(_ message: String) -> BrowserMCPToolResult {
        BrowserMCPToolResult(content: [.text(message)], isError: true)
    }

    var json: JSONValue {
        var object: [String: JSONValue] = [
            "content": .array(content.map(\.json))
        ]
        if isError {
            object["isError"] = .bool(true)
        }
        return .object(object)
    }
}

/// Async tool execution backend implemented by the UI browser host.
protocol BrowserMCPToolExecutor: Sendable {
    func executeBrowserTool(name: String, arguments: JSONValue) async -> BrowserMCPToolResult
}

// MARK: - HTTP/1.1 framing

struct BrowserMCPHTTPRequest: Equatable, Sendable {
    var method: String
    var path: String
    var headers: [String: String] // lowercased header names
    var body: Data

    func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }
}

struct BrowserMCPHTTPResponse: Equatable, Sendable {
    var statusCode: Int
    var reasonPhrase: String
    var headers: [(String, String)] = []
    var body: Data = Data()

    static func == (lhs: BrowserMCPHTTPResponse, rhs: BrowserMCPHTTPResponse) -> Bool {
        lhs.statusCode == rhs.statusCode
            && lhs.reasonPhrase == rhs.reasonPhrase
            && lhs.body == rhs.body
            && lhs.headers.count == rhs.headers.count
            && zip(lhs.headers, rhs.headers).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
    }

    static func json(
        _ value: JSONValue,
        statusCode: Int = 200,
        reasonPhrase: String = "OK",
        sessionID: String? = nil
    ) -> BrowserMCPHTTPResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let encoded = (try? encoder.encode(value)) ?? Data("{}".utf8)
        var headers: [(String, String)] = [
            ("Content-Type", "application/json; charset=utf-8")
        ]
        if let sessionID {
            headers.append(("Mcp-Session-Id", sessionID))
        }
        return BrowserMCPHTTPResponse(
            statusCode: statusCode,
            reasonPhrase: reasonPhrase,
            headers: headers,
            body: encoded
        )
    }

    static func empty(
        statusCode: Int,
        reasonPhrase: String,
        headers: [(String, String)] = []
    ) -> BrowserMCPHTTPResponse {
        BrowserMCPHTTPResponse(
            statusCode: statusCode,
            reasonPhrase: reasonPhrase,
            headers: headers,
            body: Data()
        )
    }

    func serialize() -> Data {
        var head = "HTTP/1.1 \(statusCode) \(reasonPhrase)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Connection: close\r\n"
        head += "Cache-Control: no-store\r\n"
        for (name, value) in headers {
            head += "\(name): \(value)\r\n"
        }
        head += "\r\n"
        var data = Data(head.utf8)
        data.append(body)
        return data
    }
}

enum BrowserMCPHTTPParseResult: Equatable, Sendable {
    case incomplete
    case parsed(BrowserMCPHTTPRequest)
    case malformed(String)
    case payloadTooLarge
}

enum BrowserMCPHTTPParser {
    static let maxHeaderBytes = 16 * 1024
    static let maxBodyBytes = 2 * 1024 * 1024
    private static let headerTerminator = Data("\r\n\r\n".utf8)

    static func parse(_ buffer: Data) -> BrowserMCPHTTPParseResult {
        guard let range = buffer.range(of: headerTerminator) else {
            return buffer.count > maxHeaderBytes ? .malformed("HTTP headers exceed maximum size") : .incomplete
        }
        let headerData = buffer[..<range.lowerBound]
        guard headerData.count <= maxHeaderBytes else {
            return .malformed("HTTP headers exceed maximum size")
        }
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            return .malformed("HTTP headers are not valid UTF-8")
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return .malformed("Missing HTTP request line")
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            return .malformed("Invalid HTTP request line")
        }
        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let path = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawTarget

        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                headers[key] = value
            }
        }

        let contentLength: Int
        if let rawLength = headers["content-length"] {
            guard let parsed = Int(rawLength), parsed >= 0 else {
                return .malformed("Invalid Content-Length header")
            }
            if parsed > maxBodyBytes {
                return .payloadTooLarge
            }
            contentLength = parsed
        } else {
            contentLength = 0
        }

        let bodyStart = range.upperBound
        let availableBody = buffer.count - bodyStart
        guard availableBody >= contentLength else {
            return .incomplete
        }
        let body = contentLength > 0
            ? Data(buffer[bodyStart..<(bodyStart + contentLength)])
            : Data()
        return .parsed(BrowserMCPHTTPRequest(
            method: method,
            path: path,
            headers: headers,
            body: body
        ))
    }
}

// MARK: - Streamable HTTP MCP Protocol Router

enum BrowserMCPProtocol {
    static let serverInfoName = "pie-browser"
    static let serverInfoVersion = "1.0.0"
    static let supportedProtocolVersions = [
        "2025-11-25",
        "2025-06-18",
        "2025-03-26",
        "2024-11-05"
    ]

    /// Constant-time comparison of `Authorization: Bearer <token>` against the expected token.
    static func verifyBearerAuthorization(_ headerValue: String?, expectedToken: String) -> Bool {
        guard let headerValue else { return false }
        let trimmed = headerValue.trimmingCharacters(in: .whitespaces)
        let prefix = "Bearer "
        guard trimmed.count > prefix.count,
              trimmed.prefix(prefix.count).caseInsensitiveCompare(prefix) == .orderedSame else {
            return false
        }
        let candidate = String(trimmed.dropFirst(prefix.count))
        return constantTimeEquals(candidate, expectedToken)
    }

    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count, !a.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }

    static func handleHTTPRequest(
        _ request: BrowserMCPHTTPRequest,
        expectedToken: String,
        mcpSessionID: String,
        executor: any BrowserMCPToolExecutor
    ) async -> BrowserMCPHTTPResponse {
        guard verifyBearerAuthorization(request.header("authorization"), expectedToken: expectedToken) else {
            return .empty(
                statusCode: 401,
                reasonPhrase: "Unauthorized",
                headers: [("WWW-Authenticate", "Bearer realm=\"pie-browser\"")]
            )
        }

        guard request.path == BrowserMCPServerDescriptor.endpointPath else {
            return .empty(statusCode: 404, reasonPhrase: "Not Found")
        }

        switch request.method {
        case "GET":
            // Streamable HTTP spec: 405 tells the MCP client this server uses
            // request/response JSON without a standalone server-push SSE channel.
            return .empty(
                statusCode: 405,
                reasonPhrase: "Method Not Allowed",
                headers: [("Allow", "POST, DELETE")]
            )

        case "DELETE":
            return .empty(statusCode: 200, reasonPhrase: "OK")

        case "POST":
            guard let payload = try? JSONCoding.decode(request.body),
                  case .object = payload else {
                return .json(
                    jsonRPCError(id: .null, code: -32700, message: "Parse error: expected JSON object"),
                    statusCode: 400,
                    reasonPhrase: "Bad Request",
                    sessionID: mcpSessionID
                )
            }
            let response = await handleJSONRPC(
                payload,
                mcpSessionID: mcpSessionID,
                executor: executor
            )
            if let response {
                return .json(response, statusCode: 200, reasonPhrase: "OK", sessionID: mcpSessionID)
            }
            // JSON-RPC notifications (no `id`) receive HTTP 202 Accepted per MCP Streamable HTTP spec.
            return .empty(
                statusCode: 202,
                reasonPhrase: "Accepted",
                headers: [("Mcp-Session-Id", mcpSessionID)]
            )

        default:
            return .empty(
                statusCode: 405,
                reasonPhrase: "Method Not Allowed",
                headers: [("Allow", "POST, DELETE")]
            )
        }
    }

    /// Dispatches a single JSON-RPC 2.0 MCP message. Returns `nil` for notifications.
    static func handleJSONRPC(
        _ message: JSONValue,
        mcpSessionID: String,
        executor: any BrowserMCPToolExecutor
    ) async -> JSONValue? {
        let id = message["id"]
        let isNotification = (id == nil)
        guard let method = message.string("method"), !method.isEmpty else {
            return isNotification
                ? nil
                : jsonRPCError(id: id ?? .null, code: -32600, message: "Invalid Request: missing `method`")
        }

        if isNotification {
            // `notifications/initialized`, `notifications/cancelled`, etc.
            return nil
        }

        let requestID = id ?? .null
        let params = message.object("params") ?? .object([:])

        switch method {
        case "initialize":
            let requested = params.string("protocolVersion")
            let selectedVersion: String
            if let requested, supportedProtocolVersions.contains(requested) {
                selectedVersion = requested
            } else {
                selectedVersion = "2025-03-26"
            }
            return jsonRPCResult(id: requestID, result: .object([
                "protocolVersion": .string(selectedVersion),
                "capabilities": .object([
                    "tools": .object(["listChanged": .bool(false)])
                ]),
                "serverInfo": .object([
                    "name": .string(serverInfoName),
                    "version": .string(serverInfoVersion)
                ])
            ]))

        case "ping":
            return jsonRPCResult(id: requestID, result: .object([:]))

        case "tools/list":
            return jsonRPCResult(id: requestID, result: .object([
                "tools": .array(toolDefinitionsJSON)
            ]))

        case "tools/call":
            guard let name = params.string("name"), !name.isEmpty else {
                return jsonRPCError(id: requestID, code: -32602, message: "Missing required parameter `name`")
            }
            guard knownToolNames.contains(name) else {
                return jsonRPCError(id: requestID, code: -32602, message: "Unknown browser tool `\(name)`")
            }
            let arguments = params.object("arguments") ?? .object([:])
            let result = await executor.executeBrowserTool(name: name, arguments: arguments)
            return jsonRPCResult(id: requestID, result: result.json)

        default:
            return jsonRPCError(id: requestID, code: -32601, message: "Method not found: \(method)")
        }
    }

    private static func jsonRPCResult(id: JSONValue, result: JSONValue) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "result": result
        ])
    }

    private static func jsonRPCError(id: JSONValue, code: Int, message: String) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object([
                "code": .number(Double(code)),
                "message": .string(message)
            ])
        ])
    }

    // MARK: - Tool schemas

    static let knownToolNames: Set<String> = [
        "browser_navigate",
        "browser_snapshot",
        "browser_click",
        "browser_type",
        "browser_screenshot",
        "browser_console",
        "browser_network"
    ]

    static let toolDefinitionsJSON: [JSONValue] = [
        toolSchema(
            name: "browser_navigate",
            description: "Navigate Pie's built-in browser tab for this session to an http:// or https:// URL and wait briefly for the page to load.",
            readOnly: false,
            openWorld: true,
            properties: [
                "url": .object([
                    "type": .string("string"),
                    "description": .string("Target http:// or https:// URL (shorthand like `:3000` or `localhost:5173` is accepted).")
                ]),
                "waitUntilLoaded": .object([
                    "type": .string("boolean"),
                    "description": .string("Wait up to 8 seconds for initial navigation to settle (default true).")
                ])
            ],
            required: ["url"]
        ),
        toolSchema(
            name: "browser_snapshot",
            description: "Capture a compact accessibility and interactive element snapshot of the current browser page using isolated-world element refs (@e1, @e2, ...).",
            readOnly: true,
            openWorld: false,
            properties: [
                "maxElements": .object([
                    "type": .string("integer"),
                    "description": .string("Maximum interactive elements to list (default 120, max 250).")
                ])
            ],
            required: []
        ),
        toolSchema(
            name: "browser_click",
            description: "Click an interactive element in the current browser tab by its @eN ref from `browser_snapshot` (or a CSS selector fallback).",
            readOnly: false,
            openWorld: true,
            properties: [
                "ref": .object([
                    "type": .string("string"),
                    "description": .string("Element reference from `browser_snapshot`, e.g. `@e3`.")
                ]),
                "selector": .object([
                    "type": .string("string"),
                    "description": .string("Optional CSS selector fallback when `ref` is not provided.")
                ])
            ],
            required: []
        ),
        toolSchema(
            name: "browser_type",
            description: "Type text into an input, textarea, or contenteditable element by its @eN ref from `browser_snapshot` (or a CSS selector fallback).",
            readOnly: false,
            openWorld: true,
            properties: [
                "ref": .object([
                    "type": .string("string"),
                    "description": .string("Element reference from `browser_snapshot`, e.g. `@e5`.")
                ]),
                "selector": .object([
                    "type": .string("string"),
                    "description": .string("Optional CSS selector fallback when `ref` is not provided.")
                ]),
                "text": .object([
                    "type": .string("string"),
                    "description": .string("Text to enter into the element.")
                ]),
                "clear": .object([
                    "type": .string("boolean"),
                    "description": .string("Clear existing value before typing (default true).")
                ]),
                "submit": .object([
                    "type": .string("boolean"),
                    "description": .string("Press Enter / submit the enclosing form after typing (default false).")
                ])
            ],
            required: ["text"]
        ),
        toolSchema(
            name: "browser_screenshot",
            description: "Capture a PNG screenshot of the current browser viewport and return it as an image content block.",
            readOnly: true,
            openWorld: false,
            properties: [:],
            required: []
        ),
        toolSchema(
            name: "browser_console",
            description: "Read recent browser console logs and uncaught page errors captured in the active tab.",
            readOnly: true,
            openWorld: false,
            properties: [
                "level": .object([
                    "type": .string("string"),
                    "description": .string("Optional filter: `all`, `error`, `warn`, `info`, `log` (default `all`).")
                ]),
                "limit": .object([
                    "type": .string("integer"),
                    "description": .string("Maximum entries to return (default 50, max 200).")
                ])
            ],
            required: []
        ),
        toolSchema(
            name: "browser_network",
            description: "Read recent fetch/XHR network requests captured in the active browser tab.",
            readOnly: true,
            openWorld: false,
            properties: [
                "onlyErrors": .object([
                    "type": .string("boolean"),
                    "description": .string("Return only failed requests or HTTP status >= 400 (default false).")
                ]),
                "limit": .object([
                    "type": .string("integer"),
                    "description": .string("Maximum entries to return (default 50, max 200).")
                ])
            ],
            required: []
        )
    ]

    private static func toolSchema(
        name: String,
        description: String,
        readOnly: Bool,
        openWorld: Bool,
        properties: [String: JSONValue],
        required: [String]
    ) -> JSONValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": .object([
                "type": .string("object"),
                "properties": .object(properties),
                "required": .array(required.map(JSONValue.string))
            ]),
            "annotations": .object([
                "readOnlyHint": .bool(readOnly),
                "destructiveHint": .bool(false),
                "openWorldHint": .bool(openWorld)
            ])
        ])
    }
}
