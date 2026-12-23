//
//  RemoteGatewayClient.swift
//  PieCore
//
//  Typed HTTPS REST client for `pi-daemon` Remote Gateway v1.
//

import Foundation

public enum RemoteGatewayError: LocalizedError, Equatable, Sendable {
    case unauthorized(code: String, message: String)
    case forbidden(code: String, message: String)
    case httpError(statusCode: Int, code: String, message: String)
    case invalidURL(String)
    case networkError(String)
    case decodingError(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized(_, let message): return message
        case .forbidden(_, let message): return message
        case .httpError(let status, _, let message): return "HTTP \(status): \(message)"
        case .invalidURL(let raw): return "Invalid URL: \(raw)"
        case .networkError(let detail): return detail
        case .decodingError(let detail): return "Failed decoding remote response: \(detail)"
        }
    }

    public var isAuthFailure: Bool {
        if case .unauthorized = self { return true }
        return false
    }
}

public final class RemoteGatewayClient: Sendable {
    public let baseURL: URL
    private let bearerToken: String?
    private let session: URLSession
    private let delegate: PinnedTLSSessionDelegate?

    public init(
        baseURL: URL,
        bearerToken: String? = nil,
        certSPKIFingerprint: String? = nil,
        timeoutInterval: TimeInterval = 20,
        sessionConfiguration: URLSessionConfiguration? = nil
    ) {
        self.baseURL = baseURL
        self.bearerToken = bearerToken
        let config = sessionConfiguration ?? URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutInterval
        config.timeoutIntervalForResource = max(timeoutInterval, 60)
        if let pin = certSPKIFingerprint, !pin.isEmpty {
            let del = PinnedTLSSessionDelegate(expectedFingerprint: pin)
            self.delegate = del
            self.session = URLSession(configuration: config, delegate: del, delegateQueue: nil)
        } else {
            self.delegate = nil
            self.session = URLSession(configuration: config)
        }
    }

    deinit {
        session.invalidateAndCancel()
    }

    // MARK: - Auth & Health

    public func health() async throws -> Bool {
        let data = try await request(method: "GET", path: "/v1/health", authenticated: false)
        let json = try RemoteJSONValue.decode(from: data)
        return json.bool("ok") == true
    }

    public func redeemPairingCode(
        code: String,
        deviceName: String,
        platform: RemoteDevicePlatform = .current
    ) async throws -> RedeemPairResponse {
        let body = RedeemPairRequest(code: code, deviceName: deviceName, platform: platform)
        let data = try await requestJSON(
            method: "POST",
            path: "/v1/auth/pair/redeem",
            body: body,
            authenticated: false
        )
        return try decode(RedeemPairResponse.self, from: data)
    }

    public func hostInfo() async throws -> RemoteHostInfo {
        let data = try await request(method: "GET", path: "/v1/host/info")
        return try decode(RemoteHostInfo.self, from: data)
    }

    public func mintWsTicket() async throws -> WsTicketResponse {
        let data = try await request(method: "POST", path: "/v1/auth/ws-ticket")
        return try decode(WsTicketResponse.self, from: data)
    }

    public func listDevices(includeRevoked: Bool = false) async throws -> [RemoteDeviceRecord] {
        let query = includeRevoked ? [URLQueryItem(name: "include_revoked", value: "true")] : []
        let data = try await request(method: "GET", path: "/v1/auth/devices", queryItems: query)
        return try decode(RemoteDevicesListResponse.self, from: data).devices
    }

    public func revokeDevice(_ deviceID: String) async throws -> Bool {
        let encoded = Self.encodePathSegment(deviceID)
        let data = try await request(method: "DELETE", path: "/v1/auth/devices/\(encoded)")
        let json = try RemoteJSONValue.decode(from: data)
        return json.bool("revoked") == true
    }

    // MARK: - Projects & Sessions

    public func listProjects() async throws -> [RemoteProjectSummary] {
        let data = try await request(method: "GET", path: "/v1/projects")
        return try decode(RemoteProjectsResponse.self, from: data).projects
    }

    public func listSessions() async throws -> [RemoteUnifiedSessionSummary] {
        let data = try await request(method: "GET", path: "/v1/sessions")
        return try decode(RemoteSessionsResponse.self, from: data).sessions
    }

    public func createSession(_ payload: CreateRemoteSessionRequest) async throws -> OpenRemoteSessionResponse {
        let data = try await requestJSON(method: "POST", path: "/v1/sessions", body: payload)
        do {
            return try OpenRemoteSessionResponse.decodeIteratively(from: data)
        } catch {
            throw RemoteGatewayError.decodingError(error.localizedDescription)
        }
    }

    public func deleteSession(_ sessionID: String) async throws -> DeleteRemoteSessionResponse {
        let encoded = Self.encodePathSegment(sessionID)
        let data = try await request(method: "DELETE", path: "/v1/sessions/\(encoded)")
        return try decode(DeleteRemoteSessionResponse.self, from: data)
    }

    public func takeoverSession(_ sessionID: String) async throws -> OpenRemoteSessionResponse {
        let encoded = Self.encodePathSegment(sessionID)
        let data = try await request(method: "POST", path: "/v1/sessions/\(encoded)/takeover")
        do {
            return try OpenRemoteSessionResponse.decodeIteratively(from: data)
        } catch {
            throw RemoteGatewayError.decodingError(error.localizedDescription)
        }
    }

    public func promoteSession(_ sessionID: String) async throws -> RemotePromoteSessionResponse {
        let encoded = Self.encodePathSegment(sessionID)
        let data = try await request(method: "POST", path: "/v1/sessions/\(encoded)/promote")
        return try decode(RemotePromoteSessionResponse.self, from: data)
    }

    // MARK: - Workspace Git & Files

    public func gitStatus(workspaceID: String) async throws -> RemoteGitStatusResponse {
        let ws = Self.encodePathSegment(workspaceID)
        let data = try await request(method: "GET", path: "/v1/workspaces/\(ws)/git/status")
        return try decode(RemoteGitStatusResponse.self, from: data)
    }

    public func gitBranches(workspaceID: String) async throws -> RemoteGitBranchesResponse {
        let ws = Self.encodePathSegment(workspaceID)
        let data = try await request(method: "GET", path: "/v1/workspaces/\(ws)/git/branches")
        return try decode(RemoteGitBranchesResponse.self, from: data)
    }

    public func gitBranchChanges(
        workspaceID: String,
        base: String? = nil
    ) async throws -> RemoteGitBranchChangesResponse {
        let ws = Self.encodePathSegment(workspaceID)
        var query: [URLQueryItem] = []
        if let base, !base.isEmpty {
            query.append(URLQueryItem(name: "base", value: base))
        }
        let data = try await request(method: "GET", path: "/v1/workspaces/\(ws)/git/branch-changes", queryItems: query)
        return try decode(RemoteGitBranchChangesResponse.self, from: data)
    }

    public func gitDiff(
        workspaceID: String,
        scope: String = "uncommitted",
        file: String? = nil,
        base: String? = nil,
        maxBytes: Int? = nil
    ) async throws -> RemoteGitDiffResponse {
        let ws = Self.encodePathSegment(workspaceID)
        var query = [URLQueryItem(name: "scope", value: scope)]
        if let file { query.append(URLQueryItem(name: "file", value: file)) }
        if let base { query.append(URLQueryItem(name: "base", value: base)) }
        if let maxBytes { query.append(URLQueryItem(name: "maxBytes", value: String(maxBytes))) }
        let data = try await request(method: "GET", path: "/v1/workspaces/\(ws)/git/diff", queryItems: query)
        return try decode(RemoteGitDiffResponse.self, from: data)
    }

    public func gitApplyHunk(workspaceID: String, action: String, patch: String) async throws {
        struct Body: Codable { let action: String; let patch: String }
        let ws = Self.encodePathSegment(workspaceID)
        _ = try await requestJSON(
            method: "POST",
            path: "/v1/workspaces/\(ws)/git/hunk",
            body: Body(action: action, patch: patch)
        )
    }

    public func gitCommit(
        workspaceID: String,
        message: String,
        stageAll: Bool = false
    ) async throws -> RemoteGitCommitResponse {
        struct Body: Codable { let message: String; let stageAll: Bool }
        let ws = Self.encodePathSegment(workspaceID)
        let data = try await requestJSON(
            method: "POST",
            path: "/v1/workspaces/\(ws)/git/commit",
            body: Body(message: message, stageAll: stageAll)
        )
        return try decode(RemoteGitCommitResponse.self, from: data)
    }

    public func gitWorktrees(workspaceID: String) async throws -> [RemoteGitWorktreeItem] {
        let ws = Self.encodePathSegment(workspaceID)
        let data = try await request(method: "GET", path: "/v1/workspaces/\(ws)/git/worktrees")
        return try decode(RemoteGitWorktreesResponse.self, from: data).worktrees
    }

    public func fileTree(
        workspaceID: String,
        path: String? = nil,
        maxDepth: Int? = nil,
        maxEntries: Int? = nil
    ) async throws -> RemoteFileTreeResponse {
        let ws = Self.encodePathSegment(workspaceID)
        var query: [URLQueryItem] = []
        if let path { query.append(URLQueryItem(name: "path", value: path)) }
        if let maxDepth { query.append(URLQueryItem(name: "maxDepth", value: String(maxDepth))) }
        if let maxEntries { query.append(URLQueryItem(name: "maxEntries", value: String(maxEntries))) }
        let data = try await request(method: "GET", path: "/v1/workspaces/\(ws)/files/tree", queryItems: query)
        return try decode(RemoteFileTreeResponse.self, from: data)
    }

    public func fileContent(
        workspaceID: String,
        path: String,
        startLine: Int? = nil,
        endLine: Int? = nil,
        maxBytes: Int? = nil
    ) async throws -> RemoteFileContentResponse {
        let ws = Self.encodePathSegment(workspaceID)
        var query = [URLQueryItem(name: "path", value: path)]
        if let startLine { query.append(URLQueryItem(name: "startLine", value: String(startLine))) }
        if let endLine { query.append(URLQueryItem(name: "endLine", value: String(endLine))) }
        if let maxBytes { query.append(URLQueryItem(name: "maxBytes", value: String(maxBytes))) }
        let data = try await request(method: "GET", path: "/v1/workspaces/\(ws)/files/content", queryItems: query)
        return try decode(RemoteFileContentResponse.self, from: data)
    }

    public func searchFiles(workspaceID: String, query: String, limit: Int? = nil) async throws -> [String] {
        let ws = Self.encodePathSegment(workspaceID)
        var items = [URLQueryItem(name: "q", value: query)]
        if let limit { items.append(URLQueryItem(name: "limit", value: String(limit))) }
        let data = try await request(method: "GET", path: "/v1/workspaces/\(ws)/files/search", queryItems: items)
        return try decode(RemoteFileSearchResponse.self, from: data).matches
    }

    // MARK: - Blobs, Approvals, Models

    public func uploadBlob(data rawData: Data, mimeType: String) async throws -> RemoteBlobUploadResponse {
        struct Body: Codable { let mimeType: String; let dataBase64: String }
        let data = try await requestJSON(
            method: "POST",
            path: "/v1/blobs",
            body: Body(mimeType: mimeType, dataBase64: rawData.base64EncodedString())
        )
        return try decode(RemoteBlobUploadResponse.self, from: data)
    }

    public func downloadBlob(_ blobID: String) async throws -> Data {
        let encoded = Self.encodePathSegment(blobID)
        return try await request(method: "GET", path: "/v1/blobs/\(encoded)")
    }

    public func listApprovals() async throws -> [RemoteUnifiedApprovalItem] {
        let data = try await request(method: "GET", path: "/v1/approvals")
        do {
            return try RemoteApprovalsListResponse.decodeIteratively(from: data).approvals
        } catch {
            throw RemoteGatewayError.decodingError(error.localizedDescription)
        }
    }

    public func listModels() async throws -> RemoteJSONValue {
        let data = try await request(method: "GET", path: "/v1/models")
        do {
            return try RemoteModelsResponse.decodeIteratively(from: data).models
        } catch {
            throw RemoteGatewayError.decodingError(error.localizedDescription)
        }
    }

    // MARK: - Internal HTTP Execution

    private func requestJSON<T: Encodable>(
        method: String,
        path: String,
        body: T,
        authenticated: Bool = true
    ) async throws -> Data {
        let encoded = try JSONEncoder().encode(body)
        return try await request(
            method: method,
            path: path,
            bodyData: encoded,
            contentType: "application/json",
            authenticated: authenticated
        )
    }

    private func request(
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        bodyData: Data? = nil,
        contentType: String? = nil,
        authenticated: Bool = true
    ) async throws -> Data {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw RemoteGatewayError.invalidURL(baseURL.absoluteString)
        }
        let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = basePath + path
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw RemoteGatewayError.invalidURL(path)
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = method
        if authenticated, let bearerToken {
            urlRequest.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        if let contentType {
            urlRequest.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        urlRequest.httpBody = bodyData

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: urlRequest)
        } catch {
            throw RemoteGatewayError.networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw RemoteGatewayError.networkError("Non-HTTP response from \(url.absoluteString)")
        }
        guard (200..<300).contains(http.statusCode) else {
            let apiErr = try? JSONDecoder().decode(RemoteAPIErrorBody.self, from: data)
            let code = apiErr?.error.code ?? "http_\(http.statusCode)"
            let message = apiErr?.error.message
                ?? String(data: data, encoding: .utf8)
                ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            if http.statusCode == 401 {
                throw RemoteGatewayError.unauthorized(code: code, message: message)
            }
            if http.statusCode == 403 {
                throw RemoteGatewayError.forbidden(code: code, message: message)
            }
            throw RemoteGatewayError.httpError(statusCode: http.statusCode, code: code, message: message)
        }
        return data
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw RemoteGatewayError.decodingError(error.localizedDescription)
        }
    }

    private static func encodePathSegment(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/")))
            ?? raw
    }
}
