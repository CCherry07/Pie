//
//  MockOpenAIServer.swift
//  Pie Smoke Tests
//
//  Zero-dependency POSIX loopback HTTP/SSE server implementing OpenAI's
//  `POST /v1/chat/completions` streaming contract for offline `pi-rs` RPC
//  end-to-end smoke testing.
//
//  Response rules (driven deterministically by request messages):
//    - Compaction prompt (matches `pi-rs` SUMMARIZATION_SYSTEM_PROMPT /
//      SUMMARIZATION_PROMPT): streams a fixed structured checkpoint summary.
//    - Latest user message containing `SLOW_TURN`: streams multiple chunks
//      spaced by `slowChunkDelayMilliseconds` (default 120ms) so tests can
//      exercise mid-turn `steer`, `follow_up`, and `abort`.
//    - Otherwise: streams "Mock reply ok" with `usage` and `[DONE]`.
//

import Darwin
import Foundation

final class MockOpenAIServer: @unchecked Sendable {
    struct RecordedRequest: Sendable {
        let method: String
        let path: String
        let authorization: String?
        let isCompaction: Bool
        let isSlowTurn: Bool
        let userTexts: [String]
        let allText: String
        let rawBody: Data
        let receivedAt: Date
    }

    enum ServerError: Error, CustomStringConvertible {
        case socketFailed(Int32)
        case setsockoptFailed(Int32)
        case bindFailed(Int32)
        case listenFailed(Int32)
        case getsocknameFailed(Int32)

        var description: String {
            switch self {
            case .socketFailed(let err): return "socket() failed: \(String(cString: strerror(err)))"
            case .setsockoptFailed(let err): return "setsockopt() failed: \(String(cString: strerror(err)))"
            case .bindFailed(let err): return "bind() failed: \(String(cString: strerror(err)))"
            case .listenFailed(let err): return "listen() failed: \(String(cString: strerror(err)))"
            case .getsocknameFailed(let err): return "getsockname() failed: \(String(cString: strerror(err)))"
            }
        }
    }

    let slowChunkCount: Int
    let slowChunkDelayMilliseconds: Int

    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var boundPort: UInt16 = 0
    private var stopped = false
    private var requestSequence = 0
    private var recordedRequests: [RecordedRequest] = []
    private let acceptQueue = DispatchQueue(label: "dev.picode.mock-openai.accept")
    private let workerQueue = DispatchQueue(label: "dev.picode.mock-openai.worker", attributes: .concurrent)

    init(slowChunkCount: Int = 18, slowChunkDelayMilliseconds: Int = 120) {
        self.slowChunkCount = max(2, slowChunkCount)
        self.slowChunkDelayMilliseconds = max(10, slowChunkDelayMilliseconds)
    }

    deinit {
        stop()
    }

    var port: UInt16 {
        lock.lock()
        defer { lock.unlock() }
        return boundPort
    }

    var baseURL: URL {
        URL(string: "http://127.0.0.1:\(port)/v1")!
    }

    func snapshotRequests() -> [RecordedRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    func resetRequests() {
        lock.lock()
        recordedRequests.removeAll()
        lock.unlock()
    }

    func start() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw ServerError.socketFailed(errno)
        }

        var reuse: Int32 = 1
        guard Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw ServerError.setsockoptFailed(err)
        }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)

        let bindResult = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                Darwin.bind(fd, sockaddrPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw ServerError.bindFailed(err)
        }

        guard Darwin.listen(fd, 32) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw ServerError.listenFailed(err)
        }

        var actual = sockaddr_in()
        var actualLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &actual) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                Darwin.getsockname(fd, sockaddrPtr, &actualLen)
            }
        }
        guard nameResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw ServerError.getsocknameFailed(err)
        }

        lock.lock()
        listenFD = fd
        boundPort = UInt16(bigEndian: actual.sin_port)
        stopped = false
        lock.unlock()

        acceptQueue.async { [weak self] in
            self?.acceptLoop(listenFD: fd)
        }
    }

    func stop() {
        lock.lock()
        guard !stopped else {
            lock.unlock()
            return
        }
        stopped = true
        let fd = listenFD
        listenFD = -1
        lock.unlock()

        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    private func isStopped() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    private func nextCompletionID() -> String {
        lock.lock()
        defer { lock.unlock() }
        requestSequence += 1
        return "chatcmpl-mock-\(requestSequence)"
    }

    private func record(_ request: RecordedRequest) {
        lock.lock()
        recordedRequests.append(request)
        lock.unlock()
    }

    private func acceptLoop(listenFD: Int32) {
        while !isStopped() {
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                    Darwin.accept(listenFD, sockaddrPtr, &clientLen)
                }
            }
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }
            var noSigPipe: Int32 = 1
            _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            workerQueue.async { [weak self] in
                self?.handleConnection(clientFD)
            }
        }
    }

    private func handleConnection(_ fd: Int32) {
        defer { Darwin.close(fd) }

        guard let httpRequest = readHTTPRequest(fd: fd) else {
            return
        }

        let cleanPath = httpRequest.target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? httpRequest.target
        if httpRequest.method == "GET", cleanPath == "/v1/models" || cleanPath == "/models" {
            let body = Data(#"{"object":"list","data":[{"id":"mock-model","object":"model","owned_by":"mock"}]}"#.utf8)
            sendSimpleResponse(fd: fd, status: "200 OK", contentType: "application/json", body: body)
            return
        }

        guard httpRequest.method == "POST", cleanPath == "/v1/chat/completions" || cleanPath == "/chat/completions" else {
            sendSimpleResponse(fd: fd, status: "404 Not Found", contentType: "application/json",
                               body: Data(#"{"error":{"message":"not found"}}"#.utf8))
            return
        }

        let json = (try? JSONSerialization.jsonObject(with: httpRequest.body)) as? [String: Any] ?? [:]
        let rawMessages = (json["messages"] as? [[String: Any]]) ?? []
        let parsed = parseMessages(rawMessages)
        let isCompaction = parsed.allText.localizedCaseInsensitiveContains("context summarization assistant")
            || parsed.allText.localizedCaseInsensitiveContains("structured context checkpoint summary")
        let isSlowTurn = !isCompaction && (parsed.userTexts.last?.contains("SLOW_TURN") ?? false)
        let wantsStream = (json["stream"] as? Bool) ?? true

        record(RecordedRequest(
            method: httpRequest.method,
            path: cleanPath,
            authorization: httpRequest.headers["authorization"],
            isCompaction: isCompaction,
            isSlowTurn: isSlowTurn,
            userTexts: parsed.userTexts,
            allText: parsed.allText,
            rawBody: httpRequest.body,
            receivedAt: Date()
        ))

        let completionID = nextCompletionID()
        let modelName = (json["model"] as? String) ?? "mock-model"

        let chunks: [String]
        let delayMs: Int
        if isCompaction {
            chunks = [
                "## Goal\nMock compaction summary ok\n\n",
                "## Constraints & Preferences\n- Deterministic smoke test summary\n\n",
                "## Progress\n### Done\n- Verified streaming and session persistence"
            ]
            delayMs = 0
        } else if isSlowTurn {
            chunks = (1...slowChunkCount).map { "slow-\($0) " }
            delayMs = slowChunkDelayMilliseconds
        } else {
            chunks = ["Mock ", "reply ", "ok"]
            delayMs = 0
        }

        if !wantsStream {
            let fullText = chunks.joined()
            let payload: [String: Any] = [
                "id": completionID,
                "object": "chat.completion",
                "model": modelName,
                "choices": [[
                    "index": 0,
                    "message": ["role": "assistant", "content": fullText],
                    "finish_reason": "stop"
                ]],
                "usage": ["prompt_tokens": 12, "completion_tokens": 6, "total_tokens": 18]
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload) {
                sendSimpleResponse(fd: fd, status: "200 OK", contentType: "application/json", body: data)
            }
            return
        }

        let headers = [
            "HTTP/1.1 200 OK",
            "Content-Type: text/event-stream",
            "Cache-Control: no-cache",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        guard writeAll(fd: fd, data: Data(headers.utf8)) else { return }

        for (index, chunk) in chunks.enumerated() {
            if isStopped() { return }
            let delta: [String: Any] = index == 0
                ? ["role": "assistant", "content": chunk]
                : ["content": chunk]
            let frame: [String: Any] = [
                "id": completionID,
                "object": "chat.completion.chunk",
                "model": modelName,
                "choices": [[
                    "index": 0,
                    "delta": delta,
                    "finish_reason": NSNull()
                ]]
            ]
            guard sendSSEJSON(fd: fd, object: frame) else { return }
            if delayMs > 0 && index + 1 < chunks.count {
                if !sleepInterruptible(milliseconds: delayMs) { return }
            }
        }

        let finalFrame: [String: Any] = [
            "id": completionID,
            "object": "chat.completion.chunk",
            "model": modelName,
            "choices": [[
                "index": 0,
                "delta": [String: Any](),
                "finish_reason": "stop"
            ]],
            "usage": [
                "prompt_tokens": 12,
                "completion_tokens": chunks.count,
                "total_tokens": 12 + chunks.count
            ]
        ]
        guard sendSSEJSON(fd: fd, object: finalFrame) else { return }
        _ = writeAll(fd: fd, data: Data("data: [DONE]\n\n".utf8))
    }

    private func sleepInterruptible(milliseconds: Int) -> Bool {
        var remaining = milliseconds
        while remaining > 0 {
            if isStopped() { return false }
            let step = min(remaining, 20)
            Darwin.usleep(useconds_t(step * 1000))
            remaining -= step
        }
        return !isStopped()
    }

    private func parseMessages(_ messages: [[String: Any]]) -> (userTexts: [String], allText: String) {
        var userTexts: [String] = []
        var parts: [String] = []
        for message in messages {
            let role = (message["role"] as? String) ?? ""
            let text = extractText(from: message["content"])
            if !text.isEmpty {
                parts.append(text)
                if role == "user" {
                    userTexts.append(text)
                }
            }
        }
        return (userTexts, parts.joined(separator: "\n"))
    }

    private func extractText(from content: Any?) -> String {
        if let string = content as? String {
            return string
        }
        if let array = content as? [[String: Any]] {
            return array.compactMap { item -> String? in
                if let text = item["text"] as? String { return text }
                return nil
            }.joined(separator: "\n")
        }
        return ""
    }

    private struct RawHTTPRequest {
        let method: String
        let target: String
        let headers: [String: String]
        let body: Data
    }

    private func readHTTPRequest(fd: Int32) -> RawHTTPRequest? {
        var buffer = Data()
        let delimiter = Data("\r\n\r\n".utf8)
        var scratch = [UInt8](repeating: 0, count: 8192)

        var headerEndRange: Range<Data.Index>?
        while headerEndRange == nil {
            let count = Darwin.recv(fd, &scratch, scratch.count, 0)
            if count <= 0 { return nil }
            buffer.append(contentsOf: scratch[0..<count])
            if buffer.count > 4 * 1024 * 1024 { return nil }
            headerEndRange = buffer.range(of: delimiter)
        }

        guard let range = headerEndRange,
              let headerString = String(data: buffer.subdata(in: 0..<range.lowerBound), encoding: .utf8)
        else {
            return nil
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let requestParts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard requestParts.count >= 2 else { return nil }
        let method = String(requestParts[0])
        let target = String(requestParts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        var bodyData = buffer.subdata(in: range.upperBound..<buffer.count)
        if let transferEncoding = headers["transfer-encoding"],
           transferEncoding.lowercased().contains("chunked") {
            while !isChunkedBodyComplete(bodyData) {
                let count = Darwin.recv(fd, &scratch, scratch.count, 0)
                if count <= 0 { break }
                bodyData.append(contentsOf: scratch[0..<count])
                if bodyData.count > 16 * 1024 * 1024 { return nil }
            }
            bodyData = decodeChunkedBody(bodyData) ?? Data()
        } else if let contentLengthRaw = headers["content-length"],
                  let contentLength = Int(contentLengthRaw), contentLength >= 0 {
            while bodyData.count < contentLength {
                let count = Darwin.recv(fd, &scratch, scratch.count, 0)
                if count <= 0 { return nil }
                bodyData.append(contentsOf: scratch[0..<count])
            }
            if bodyData.count > contentLength {
                bodyData = bodyData.subdata(in: 0..<contentLength)
            }
        }

        return RawHTTPRequest(method: method, target: target, headers: headers, body: bodyData)
    }

    private func isChunkedBodyComplete(_ data: Data) -> Bool {
        let terminator = Data("0\r\n\r\n".utf8)
        return data.range(of: terminator) != nil
    }

    private func decodeChunkedBody(_ data: Data) -> Data? {
        var result = Data()
        let crlf = Data("\r\n".utf8)
        var cursor = data.startIndex
        while cursor < data.endIndex {
            guard let sizeEnd = data[cursor...].range(of: crlf) else { return nil }
            let sizeLine = String(data: data[cursor..<sizeEnd.lowerBound], encoding: .ascii)?
                .split(separator: ";", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespaces) ?? ""
            guard let chunkSize = Int(sizeLine, radix: 16) else { return nil }
            cursor = sizeEnd.upperBound
            if chunkSize == 0 {
                return result
            }
            guard let nextCursor = data.index(cursor, offsetBy: chunkSize, limitedBy: data.endIndex) else {
                return nil
            }
            result.append(data[cursor..<nextCursor])
            guard let afterChunk = data.index(nextCursor, offsetBy: 2, limitedBy: data.endIndex) else {
                return nil
            }
            cursor = afterChunk
        }
        return result
    }

    private func sendSSEJSON(fd: Int32, object: [String: Any]) -> Bool {
        guard let jsonData = try? JSONSerialization.data(withJSONObject: object),
              let jsonText = String(data: jsonData, encoding: .utf8)
        else { return false }
        return writeAll(fd: fd, data: Data("data: \(jsonText)\n\n".utf8))
    }

    private func sendSimpleResponse(fd: Int32, status: String, contentType: String, body: Data) {
        let headers = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        _ = writeAll(fd: fd, data: Data(headers.utf8))
        if !body.isEmpty {
            _ = writeAll(fd: fd, data: body)
        }
    }

    private func writeAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return true }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.send(fd, baseAddress.advanced(by: totalWritten), rawBuffer.count - totalWritten, 0)
                if written <= 0 {
                    if written < 0 && errno == EINTR { continue }
                    return false
                }
                totalWritten += written
            }
            return true
        }
    }
}
