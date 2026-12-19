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
        let id: String
        let method: String
        let path: String
        let authorization: String?
        let isCompaction: Bool
        let isSlowTurn: Bool
        let userTexts: [String]
        let allText: String
        let rawBody: Data
        let receivedAt: Date
        var emittedChunks: Int
        var completed: Bool
    }

    enum ServerError: Error, CustomStringConvertible {
        case socketFailed(Int32)
        case pipeFailed(Int32)
        case setsockoptFailed(Int32)
        case bindFailed(Int32)
        case listenFailed(Int32)
        case getsocknameFailed(Int32)

        var description: String {
            switch self {
            case .socketFailed(let err): return "socket() failed: \(String(cString: strerror(err)))"
            case .pipeFailed(let err): return "pipe() failed: \(String(cString: strerror(err)))"
            case .setsockoptFailed(let err): return "setsockopt() failed: \(String(cString: strerror(err)))"
            case .bindFailed(let err): return "bind() failed: \(String(cString: strerror(err)))"
            case .listenFailed(let err): return "listen() failed: \(String(cString: strerror(err)))"
            case .getsocknameFailed(let err): return "getsockname() failed: \(String(cString: strerror(err)))"
            }
        }
    }

    private static let maxHeaderBytes = 4 * 1024 * 1024
    private static let maxBodyBytes = 16 * 1024 * 1024
    private static let maxChunkLineBytes = 16 * 1024
    private static let clientIOTimeoutSeconds = 5

    let slowChunkCount: Int
    let slowChunkDelayMilliseconds: Int

    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var wakeReadFD: Int32 = -1
    private var wakeWriteFD: Int32 = -1
    private var boundPort: UInt16 = 0
    private var stopped = true
    private var requestSequence = 0
    private var recordedRequests: [RecordedRequest] = []
    private var activeClientFDs: Set<Int32> = []
    private let acceptQueue = DispatchQueue(label: "dev.picode.mock-openai.accept")
    private let workerQueue = DispatchQueue(label: "dev.picode.mock-openai.worker", attributes: .concurrent)
    private let acceptGroup = DispatchGroup()
    private let workerGroup = DispatchGroup()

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

        var wakeFDs: [Int32] = [-1, -1]
        guard Darwin.pipe(&wakeFDs) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw ServerError.pipeFailed(err)
        }
        setNonBlocking(wakeFDs[0])
        setNonBlocking(wakeFDs[1])

        lock.lock()
        listenFD = fd
        wakeReadFD = wakeFDs[0]
        wakeWriteFD = wakeFDs[1]
        boundPort = UInt16(bigEndian: actual.sin_port)
        stopped = false
        lock.unlock()

        let acceptWakeReadFD = wakeFDs[0]
        let acceptGroup = self.acceptGroup
        acceptGroup.enter()
        acceptQueue.async { [weak self] in
            defer { acceptGroup.leave() }
            self?.acceptLoop(listenFD: fd, wakeReadFD: acceptWakeReadFD)
        }
    }

    /// Signals the accept loop via the self-pipe, shuts down active client sockets,
    /// joins accept and worker threads, and only then closes the listener/pipe FDs
    /// so no `accept()` or `recv()` ever runs concurrently with `close()`.
    func stop() {
        lock.lock()
        guard !stopped else {
            lock.unlock()
            return
        }
        stopped = true
        let lfd = listenFD
        let rfd = wakeReadFD
        let wfd = wakeWriteFD
        listenFD = -1
        wakeReadFD = -1
        wakeWriteFD = -1
        let clients = Array(activeClientFDs)
        lock.unlock()

        if wfd >= 0 {
            var byte: UInt8 = 1
            _ = Darwin.write(wfd, &byte, 1)
        }
        for clientFD in clients {
            _ = Darwin.shutdown(clientFD, SHUT_RDWR)
        }

        acceptGroup.wait()
        workerGroup.wait()

        if lfd >= 0 { Darwin.close(lfd) }
        if rfd >= 0 { Darwin.close(rfd) }
        if wfd >= 0 { Darwin.close(wfd) }
    }

    private func setNonBlocking(_ fd: Int32) {
        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
    }

    private func configureClientSocket(_ fd: Int32) {
        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: Self.clientIOTimeoutSeconds, tv_usec: 0)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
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

    private func record(_ request: RecordedRequest) -> Int {
        lock.lock()
        defer { lock.unlock() }
        recordedRequests.append(request)
        return recordedRequests.count - 1
    }

    private func updateProgress(id: String, emittedChunks: Int? = nil, completed: Bool? = nil) {
        lock.lock()
        defer { lock.unlock() }
        guard let index = recordedRequests.lastIndex(where: { $0.id == id }) else { return }
        if let emittedChunks { recordedRequests[index].emittedChunks = emittedChunks }
        if let completed { recordedRequests[index].completed = completed }
    }

    private func acceptLoop(listenFD: Int32, wakeReadFD: Int32) {
        var pollFDs = [
            pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0),
            pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0)
        ]
        while !isStopped() {
            pollFDs[0].revents = 0
            pollFDs[1].revents = 0
            let ready = Darwin.poll(&pollFDs, 2, -1)
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if ready == 0 { continue }
            if (pollFDs[1].revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 || isStopped() {
                break
            }
            guard (pollFDs[0].revents & Int16(POLLIN)) != 0 else { continue }

            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                    Darwin.accept(listenFD, sockaddrPtr, &clientLen)
                }
            }
            if clientFD < 0 {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                break
            }

            configureClientSocket(clientFD)

            lock.lock()
            let shouldDrop = stopped
            if !shouldDrop {
                activeClientFDs.insert(clientFD)
                workerGroup.enter()
            }
            lock.unlock()

            if shouldDrop {
                Darwin.close(clientFD)
                break
            }

            let workerGroup = self.workerGroup
            workerQueue.async { [weak self] in
                defer {
                    Darwin.close(clientFD)
                    workerGroup.leave()
                }
                guard let self else { return }
                defer {
                    self.lock.lock()
                    self.activeClientFDs.remove(clientFD)
                    self.lock.unlock()
                }
                self.handleConnection(clientFD)
            }
        }
    }

    private func handleConnection(_ fd: Int32) {
        let httpRequest: RawHTTPRequest
        switch readHTTPRequest(fd: fd) {
        case .closed:
            return
        case .error(let status, let message):
            sendErrorResponse(fd: fd, status: status, message: message)
            return
        case .request(let request):
            httpRequest = request
        }

        let cleanPath = httpRequest.target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? httpRequest.target
        if httpRequest.method == "GET", cleanPath == "/v1/models" || cleanPath == "/models" {
            let body = Data(#"{"object":"list","data":[{"id":"mock-model","object":"model","owned_by":"mock"}]}"#.utf8)
            sendSimpleResponse(fd: fd, status: "200 OK", contentType: "application/json", body: body)
            return
        }

        guard httpRequest.method == "POST", cleanPath == "/v1/chat/completions" || cleanPath == "/chat/completions" else {
            sendErrorResponse(fd: fd, status: "404 Not Found", message: "not found")
            return
        }

        guard let parsedJSON = try? JSONSerialization.jsonObject(with: httpRequest.body),
              let json = parsedJSON as? [String: Any]
        else {
            sendErrorResponse(fd: fd, status: "400 Bad Request", message: "invalid JSON body")
            return
        }

        let rawMessages = (json["messages"] as? [[String: Any]]) ?? []
        let parsed = parseMessages(rawMessages)
        let isCompaction = parsed.allText.localizedCaseInsensitiveContains("context summarization assistant")
            || parsed.allText.localizedCaseInsensitiveContains("structured context checkpoint summary")
        let isSlowTurn = !isCompaction && (parsed.userTexts.last?.contains("SLOW_TURN") ?? false)
        let wantsStream = (json["stream"] as? Bool) ?? true

        let completionID = nextCompletionID()
        _ = record(RecordedRequest(
            id: completionID,
            method: httpRequest.method,
            path: cleanPath,
            authorization: httpRequest.headers["authorization"],
            isCompaction: isCompaction,
            isSlowTurn: isSlowTurn,
            userTexts: parsed.userTexts,
            allText: parsed.allText,
            rawBody: httpRequest.body,
            receivedAt: Date(),
            emittedChunks: 0,
            completed: false
        ))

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
                updateProgress(id: completionID, emittedChunks: chunks.count, completed: true)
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
            updateProgress(id: completionID, emittedChunks: index + 1)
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
        if writeAll(fd: fd, data: Data("data: [DONE]\n\n".utf8)) {
            updateProgress(id: completionID, completed: true)
        }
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

    private enum HTTPReadResult {
        case closed
        case request(RawHTTPRequest)
        case error(status: String, message: String)
    }

    private enum BodyReadError: Error {
        case badRequest(String)
        case payloadTooLarge(String)
    }

    private func recvWithEINTR(fd: Int32, buffer: inout [UInt8]) -> Int {
        while true {
            let count = Darwin.recv(fd, &buffer, buffer.count, 0)
            if count < 0 && errno == EINTR { continue }
            return count
        }
    }

    private func readHTTPRequest(fd: Int32) -> HTTPReadResult {
        var buffer = Data()
        let delimiter = Data("\r\n\r\n".utf8)
        var scratch = [UInt8](repeating: 0, count: 8192)

        var headerEndRange: Range<Data.Index>?
        while headerEndRange == nil {
            let count = recvWithEINTR(fd: fd, buffer: &scratch)
            if count <= 0 { return .closed }
            buffer.append(contentsOf: scratch[0..<count])
            if buffer.count > Self.maxHeaderBytes {
                return .error(status: "431 Request Header Fields Too Large", message: "request headers exceed limit")
            }
            headerEndRange = buffer.range(of: delimiter)
        }

        guard let range = headerEndRange,
              let headerString = String(data: buffer.subdata(in: 0..<range.lowerBound), encoding: .utf8)
        else {
            return .error(status: "400 Bad Request", message: "malformed HTTP headers")
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return .error(status: "400 Bad Request", message: "missing request line")
        }
        let requestParts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard requestParts.count >= 2 else {
            return .error(status: "400 Bad Request", message: "malformed request line")
        }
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
            switch readChunkedBody(fd: fd, initialData: bodyData, scratch: &scratch, maxBytes: Self.maxBodyBytes) {
            case .success(let decoded):
                bodyData = decoded
            case .failure(.badRequest(let message)):
                return .error(status: "400 Bad Request", message: message)
            case .failure(.payloadTooLarge(let message)):
                return .error(status: "413 Payload Too Large", message: message)
            }
        } else if let contentLengthRaw = headers["content-length"] {
            guard !contentLengthRaw.isEmpty,
                  contentLengthRaw.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
                  let contentLength = Int(contentLengthRaw),
                  contentLength >= 0
            else {
                return .error(status: "400 Bad Request", message: "invalid Content-Length")
            }
            guard contentLength <= Self.maxBodyBytes else {
                return .error(status: "413 Payload Too Large", message: "request body exceeds limit")
            }
            while bodyData.count < contentLength {
                let count = recvWithEINTR(fd: fd, buffer: &scratch)
                if count <= 0 {
                    return .error(status: "400 Bad Request", message: "truncated request body")
                }
                bodyData.append(contentsOf: scratch[0..<count])
            }
            if bodyData.count > contentLength {
                bodyData = bodyData.subdata(in: 0..<contentLength)
            }
        }

        return .request(RawHTTPRequest(method: method, target: target, headers: headers, body: bodyData))
    }

    private enum ChunkState {
        case readingSizeLine
        case readingChunkData(remaining: Int)
        case readingTrailers
    }

    /// Incremental RFC 9112 chunked transfer-coding decoder. Rejects malformed
    /// sizes, missing CRLF terminators, truncated streams, and oversized bodies.
    private func readChunkedBody(
        fd: Int32,
        initialData: Data,
        scratch: inout [UInt8],
        maxBytes: Int
    ) -> Result<Data, BodyReadError> {
        let crlf = Data("\r\n".utf8)
        var raw = initialData
        var cursor = raw.startIndex
        var decoded = Data()
        var state: ChunkState = .readingSizeLine
        var trailerBytes = 0

        func ensureMoreData() -> Bool {
            let count = recvWithEINTR(fd: fd, buffer: &scratch)
            guard count > 0 else { return false }
            raw.append(contentsOf: scratch[0..<count])
            return true
        }

        while true {
            switch state {
            case .readingSizeLine:
                guard let lineEnd = raw[cursor...].range(of: crlf) else {
                    if raw.distance(from: cursor, to: raw.endIndex) > Self.maxChunkLineBytes {
                        return .failure(.badRequest("chunk size line too long"))
                    }
                    if !ensureMoreData() {
                        return .failure(.badRequest("truncated chunk size line"))
                    }
                    continue
                }
                let sizeSlice = raw[cursor..<lineEnd.lowerBound]
                guard let sizeLine = String(data: sizeSlice, encoding: .ascii) else {
                    return .failure(.badRequest("non-ASCII chunk size line"))
                }
                let hexPart = sizeLine.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)[0]
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
                guard !hexPart.isEmpty,
                      hexPart.utf8.allSatisfy({
                          ($0 >= 0x30 && $0 <= 0x39)
                              || ($0 >= 0x41 && $0 <= 0x46)
                              || ($0 >= 0x61 && $0 <= 0x66)
                      }),
                      let chunkSize = Int(hexPart, radix: 16),
                      chunkSize >= 0
                else {
                    return .failure(.badRequest("invalid chunk size"))
                }
                cursor = lineEnd.upperBound
                if chunkSize == 0 {
                    state = .readingTrailers
                } else {
                    guard chunkSize <= maxBytes - decoded.count else {
                        return .failure(.payloadTooLarge("chunked request body exceeds limit"))
                    }
                    state = .readingChunkData(remaining: chunkSize)
                }

            case .readingChunkData(let remaining):
                let available = raw.distance(from: cursor, to: raw.endIndex)
                guard available >= remaining + 2 else {
                    if !ensureMoreData() {
                        return .failure(.badRequest("truncated chunk payload"))
                    }
                    continue
                }
                let payloadEnd = raw.index(cursor, offsetBy: remaining)
                let crIndex = payloadEnd
                let lfIndex = raw.index(after: payloadEnd)
                guard raw[crIndex] == 0x0D, raw[lfIndex] == 0x0A else {
                    return .failure(.badRequest("missing CRLF after chunk payload"))
                }
                decoded.append(raw[cursor..<payloadEnd])
                cursor = raw.index(after: lfIndex)
                state = .readingSizeLine

            case .readingTrailers:
                guard let lineEnd = raw[cursor...].range(of: crlf) else {
                    if raw.distance(from: cursor, to: raw.endIndex) > Self.maxChunkLineBytes {
                        return .failure(.badRequest("chunk trailer too long"))
                    }
                    if !ensureMoreData() {
                        return .failure(.badRequest("truncated chunk trailer"))
                    }
                    continue
                }
                let lineLength = raw.distance(from: cursor, to: lineEnd.lowerBound)
                cursor = lineEnd.upperBound
                if lineLength == 0 {
                    return .success(decoded)
                }
                trailerBytes += lineLength + 2
                if trailerBytes > Self.maxHeaderBytes {
                    return .failure(.badRequest("chunk trailers exceed limit"))
                }
            }
        }
    }

    private func sendSSEJSON(fd: Int32, object: [String: Any]) -> Bool {
        guard let jsonData = try? JSONSerialization.data(withJSONObject: object),
              let jsonText = String(data: jsonData, encoding: .utf8)
        else { return false }
        return writeAll(fd: fd, data: Data("data: \(jsonText)\n\n".utf8))
    }

    private func sendErrorResponse(fd: Int32, status: String, message: String) {
        let payload: [String: Any] = ["error": ["message": message]]
        let body = (try? JSONSerialization.data(withJSONObject: payload))
            ?? Data(#"{"error":{"message":"bad request"}}"#.utf8)
        sendSimpleResponse(fd: fd, status: status, contentType: "application/json", body: body)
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
