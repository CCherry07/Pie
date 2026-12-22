//
//  RemoteHostDashboardStore.swift
//  PieCore
//
//  Observable per-host dashboard state for iOS/iPadOS (and macOS) remote views:
//  projects, unified interactive+background sessions, unified approvals queue,
//  paired devices, and host model catalog.
//

import Foundation
import Observation

public struct RemoteModelOption: Identifiable, Equatable, Hashable, Sendable {
    public var provider: String
    public var modelID: String
    public var name: String

    public var id: String { "\(provider)/\(modelID)" }

    public init(provider: String, modelID: String, name: String) {
        self.provider = provider
        self.modelID = modelID
        self.name = name
    }
}

@Observable
@MainActor
public final class RemoteHostDashboardStore {
    public let host: HostDescriptor
    public let supervisor: RemoteConnectionSupervisor

    public private(set) var projects: [RemoteProjectSummary] = []
    public private(set) var sessions: [RemoteUnifiedSessionSummary] = []
    public private(set) var approvals: [RemoteUnifiedApprovalItem] = []
    public private(set) var devices: [RemoteDeviceRecord] = []
    public private(set) var models: [RemoteModelOption] = []

    public private(set) var isRefreshing = false
    public private(set) var lastError: String?
    public private(set) var lastRefreshedAt: Date?

    public init(host: HostDescriptor, supervisor: RemoteConnectionSupervisor) {
        self.host = host
        self.supervisor = supervisor
    }

    public func refreshAll() async {
        isRefreshing = true
        lastError = nil
        defer { isRefreshing = false }

        await supervisor.start()
        do {
            let client = try await supervisor.makeRestClient()
            async let projectsReq = client.listProjects()
            async let sessionsReq = client.listSessions()
            async let approvalsReq = client.listApprovals()

            let (p, s, a) = try await (projectsReq, sessionsReq, approvalsReq)
            self.projects = p
            self.sessions = s.sorted { $0.updatedAtMs > $1.updatedAtMs }
            self.approvals = a
            self.lastRefreshedAt = Date()

            // Optional secondary fetches (best-effort based on scopes).
            if let devs = try? await client.listDevices() {
                self.devices = devs
            }
            if let rawModels = try? await client.listModels() {
                self.models = Self.parseModels(rawModels)
            }
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    public func refreshApprovals() async {
        do {
            let client = try await supervisor.makeRestClient()
            self.approvals = try await client.listApprovals()
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    @discardableResult
    public func createSession(cwd: String, permissionMode: String? = nil, model: String? = nil) async throws -> OpenRemoteSessionResponse {
        let client = try await supervisor.makeRestClient()
        let created = try await client.createSession(
            CreateRemoteSessionRequest(cwd: cwd, permissionMode: permissionMode, model: model)
        )
        await refreshAll()
        return created
    }

    public func deleteSession(id: String) async {
        do {
            let client = try await supervisor.makeRestClient()
            _ = try await client.deleteSession(id)
            sessions.removeAll { $0.sessionId == id }
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func takeoverSession(id: String) async throws -> OpenRemoteSessionResponse {
        let client = try await supervisor.makeRestClient()
        let opened = try await client.takeoverSession(id)
        await refreshAll()
        return opened
    }

    public func resolveApproval(_ item: RemoteUnifiedApprovalItem, action: String, note: String? = nil) async {
        lastError = nil
        do {
            if item.profile == .interactive {
                let decision: RemotePermissionDecision
                switch action {
                case "approve": decision = .allowOnce
                case "approve_session": decision = .allowSession
                case "reject": decision = .reject(reason: note)
                default: decision = .reject(reason: note)
                }
                try await supervisor.sendRPCRaw(
                    sessionID: item.sessionId,
                    payload: decision.wirePayload(requestID: item.id)
                )
            } else {
                _ = try await supervisor.resolveDaemonApproval(
                    approvalID: item.id,
                    action: action,
                    note: note
                )
            }
            approvals.removeAll { $0.id == item.id }
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func revokeDevice(id: String) async {
        do {
            let client = try await supervisor.makeRestClient()
            _ = try await client.revokeDevice(id)
            devices.removeAll { $0.deviceId == id }
        } catch {
            lastError = error.localizedDescription
        }
    }

    private static func parseModels(_ value: RemoteJSONValue) -> [RemoteModelOption] {
        guard let list = value.arrayValue else { return [] }
        return list.compactMap { entry in
            guard let modelID = entry.string("id"), !modelID.isEmpty else { return nil }
            let provider = entry.string("provider") ?? "default"
            let name = entry.string("name") ?? modelID
            return RemoteModelOption(provider: provider, modelID: modelID, name: name)
        }
    }
}
