//
//  RemoteSessionStore.swift
//  PieCore
//
//  Observable cross-platform controller for a single live remote session backed
//  by `RemoteConnectionSupervisor` and `RemoteTranscriptReducer`.
//

import Foundation
import Observation

@Observable
@MainActor
public final class RemoteSessionStore {
    public let host: HostDescriptor
    public let sessionID: String
    public let supervisor: RemoteConnectionSupervisor

    public private(set) var transcript = RemoteTranscriptState()
    public private(set) var connectionState: RuntimeConnectionState = .disconnected
    public private(set) var isSending = false
    public private(set) var actionError: String?
    public private(set) var isClosedRemotely = false

    private var subscriptionToken: UUID?

    public init(
        host: HostDescriptor,
        sessionID: String,
        cwd: String = "",
        profile: RemoteSessionProfile = .interactive,
        title: String? = nil,
        supervisor: RemoteConnectionSupervisor
    ) {
        self.host = host
        self.sessionID = sessionID
        self.supervisor = supervisor
        self.transcript.cwd = cwd
        self.transcript.profile = profile
        self.transcript.sessionTitle = title
    }

    public var canWriteSession: Bool {
        host.scopes.contains(.sessionWrite)
    }

    public var canDecideApprovals: Bool {
        host.scopes.contains(.approvalDecide)
    }

    public var canChangePermissionMode: Bool {
        host.scopes.contains(.permissionMode)
    }

    public func connect() async {
        guard subscriptionToken == nil else { return }
        actionError = nil
        isClosedRemotely = false
        await supervisor.start()

        let subscriber = RemoteSessionSubscriber(
            onSnapshot: { [weak self] profile, epoch, seq, snapshot in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    RemoteTranscriptReducer.applySnapshot(
                        state: &self.transcript,
                        profile: profile,
                        epoch: epoch,
                        seq: seq,
                        snapshot: snapshot
                    )
                    self.connectionState = .live(epoch: epoch, seq: seq)
                }
            },
            onReplayStart: { [weak self] _, _, _ in
                Task { @MainActor [weak self] in
                    self?.connectionState = .syncingSnapshot
                }
            },
            onRPCEvent: { [weak self] epoch, seq, payload in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    RemoteTranscriptReducer.applyRPCEvent(
                        state: &self.transcript,
                        epoch: epoch,
                        seq: seq,
                        payload: payload
                    )
                    self.connectionState = .live(epoch: epoch, seq: seq)
                }
            },
            onDaemonEvent: { [weak self] event in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    RemoteTranscriptReducer.applyDaemonEvent(state: &self.transcript, event: event)
                }
            },
            onInteractionResolved: { [weak self] interactionID, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    RemoteTranscriptReducer.applyInteractionResolved(
                        state: &self.transcript,
                        interactionID: interactionID
                    )
                }
            },
            onSessionClosed: { [weak self] reason in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isClosedRemotely = true
                    self.transcript.isStreaming = false
                    self.actionError = "Session closed (\(reason))"
                }
            },
            onConnectionStateChanged: { [weak self] next in
                Task { @MainActor [weak self] in
                    self?.connectionState = next
                }
            }
        )

        subscriptionToken = await supervisor.subscribe(
            sessionID: sessionID,
            initialEpoch: transcript.lastEpoch > 0 ? transcript.lastEpoch : nil,
            initialLastSeq: transcript.lastSeq > 0 ? transcript.lastSeq : nil,
            subscriber: subscriber
        )
    }

    public func disconnect() async {
        guard let token = subscriptionToken else { return }
        subscriptionToken = nil
        await supervisor.unsubscribe(sessionID: sessionID, token: token)
        connectionState = .disconnected
    }

    public func retryConnection() async {
        await supervisor.retryNow()
    }

    // MARK: - Interactive Commands

    public func sendPrompt(text: String, attachments: [(data: Data, mimeType: String)] = []) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }
        guard canWriteSession else {
            actionError = "This device does not have session:write permission."
            return
        }

        actionError = nil
        isSending = true
        defer { isSending = false }

        let prevSuspended = transcript.isSuspended
        let prevSuspendReason = transcript.suspendReason
        let prevCanContinueStopped = transcript.canContinueStopped
        let prevPendingRecovery = transcript.pendingRecovery
        transcript.isSuspended = false
        transcript.suspendReason = nil
        transcript.canContinueStopped = false
        transcript.pendingRecovery = nil

        do {
            var blobIDs: [String] = []
            if !attachments.isEmpty {
                let client = try await supervisor.makeRestClient()
                for attachment in attachments {
                    let uploaded = try await client.uploadBlob(
                        data: attachment.data,
                        mimeType: attachment.mimeType
                    )
                    blobIDs.append(uploaded.blobId)
                }
            }

            if !trimmed.isEmpty {
                transcript.messages.append(RemoteTranscriptMessage(role: .user, text: trimmed))
            }

            var obj: [String: RemoteJSONValue] = [
                "type": .string("prompt"),
                "message": .string(trimmed),
            ]
            if !blobIDs.isEmpty {
                obj["blobIds"] = .array(blobIDs.map(RemoteJSONValue.string))
            }
            let response = try await supervisor.sendRPCCommand(sessionID: sessionID, command: .object(obj))
            if (response["data"]?.string("disposition") ?? response.string("disposition")) == "started" {
                transcript.isStreaming = true
            }
        } catch {
            transcript.isSuspended = prevSuspended
            transcript.suspendReason = prevSuspendReason
            transcript.canContinueStopped = prevCanContinueStopped
            transcript.pendingRecovery = prevPendingRecovery
            actionError = error.localizedDescription
        }
    }

    public func sendSteer(text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        actionError = nil
        do {
            _ = try await supervisor.sendRPCCommand(
                sessionID: sessionID,
                command: .object(["type": .string("steer"), "message": .string(trimmed)])
            )
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func sendFollowUp(text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        actionError = nil
        do {
            _ = try await supervisor.sendRPCCommand(
                sessionID: sessionID,
                command: .object(["type": .string("follow_up"), "message": .string(trimmed)])
            )
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func abort() async {
        actionError = nil
        do {
            _ = try await supervisor.sendRPCCommand(
                sessionID: sessionID,
                command: .object(["type": .string("abort")])
            )
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func pause(reason: String? = nil) async {
        guard canWriteSession else {
            actionError = "This device does not have session:write permission."
            return
        }
        actionError = nil
        var obj: [String: RemoteJSONValue] = ["type": .string("suspend")]
        if let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            obj["reason"] = .string(reason)
        }
        transcript.isSuspending = true
        do {
            let response = try await supervisor.sendRPCCommand(
                sessionID: sessionID,
                command: .object(obj)
            )
            if response["data"]?.bool("isSuspending") == true
                || response.bool("isSuspending") == true
                || response["data"]?.bool("accepted") == true
            {
                transcript.isSuspending = true
            } else {
                transcript.isSuspending = false
            }
        } catch {
            transcript.isSuspending = false
            actionError = error.localizedDescription
        }
    }

    public func resumeSuspended() async {
        guard canWriteSession else {
            actionError = "This device does not have session:write permission."
            return
        }
        actionError = nil
        do {
            _ = try await supervisor.sendRPCCommand(
                sessionID: sessionID,
                command: .object(["type": .string("continue_suspended")])
            )
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func continueStopped() async {
        guard canWriteSession else {
            actionError = "This device does not have session:write permission."
            return
        }
        actionError = nil
        do {
            _ = try await supervisor.sendRPCCommand(
                sessionID: sessionID,
                command: .object(["type": .string("continue_stopped")])
            )
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func resumeInterrupted() async {
        guard canWriteSession else {
            actionError = "This device does not have session:write permission."
            return
        }
        actionError = nil
        do {
            _ = try await supervisor.sendRPCCommand(
                sessionID: sessionID,
                command: .object(["type": .string("resume_interrupted")])
            )
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func abandonInterrupted() async {
        guard canWriteSession else {
            actionError = "This device does not have session:write permission."
            return
        }
        actionError = nil
        do {
            _ = try await supervisor.sendRPCCommand(
                sessionID: sessionID,
                command: .object(["type": .string("abandon_interrupted")])
            )
            transcript.pendingRecovery = nil
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func resumeOrContinue() async {
        if transcript.pendingRecovery != nil {
            await resumeInterrupted()
        } else if transcript.isSuspended {
            await resumeSuspended()
        } else if transcript.canContinueStopped {
            await continueStopped()
        }
    }

    public func setModel(provider: String, modelID: String) async {
        actionError = nil
        do {
            let response = try await supervisor.sendRPCCommand(
                sessionID: sessionID,
                command: .object([
                    "type": .string("set_model"),
                    "provider": .string(provider),
                    "modelId": .string(modelID),
                ])
            )
            if response.bool("success") != false {
                transcript.modelLabel = "\(provider)/\(modelID)"
            }
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func setThinkingLevel(_ level: String) async {
        actionError = nil
        do {
            let response = try await supervisor.sendRPCCommand(
                sessionID: sessionID,
                command: .object([
                    "type": .string("set_thinking_level"),
                    "level": .string(level),
                ])
            )
            if response.bool("success") != false {
                transcript.thinkingLevel = level
            }
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func setPermissionMode(_ mode: String) async {
        guard canChangePermissionMode else {
            actionError = "This device lacks permission:mode scope."
            return
        }
        actionError = nil
        do {
            let response = try await supervisor.sendRPCCommand(
                sessionID: sessionID,
                command: .object([
                    "type": .string("set_permission_mode"),
                    "mode": .string(mode),
                ])
            )
            if response.bool("success") != false {
                transcript.permissionMode = mode
            }
        } catch {
            actionError = error.localizedDescription
        }
    }

    // MARK: - Interactive Approvals & Extension UI

    public func respondToPermission(id: String, decision: RemotePermissionDecision) async {
        guard canDecideApprovals else {
            actionError = "This device lacks approval:decide scope."
            return
        }
        actionError = nil
        do {
            try await supervisor.sendRPCRaw(
                sessionID: sessionID,
                payload: decision.wirePayload(requestID: id)
            )
            RemoteTranscriptReducer.applyInteractionResolved(state: &transcript, interactionID: id)
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func respondToExtensionUI(
        id: String,
        value: String? = nil,
        confirmed: Bool? = nil,
        cancelled: Bool = false
    ) async {
        actionError = nil
        var obj: [String: RemoteJSONValue] = [
            "type": .string("extension_ui_response"),
            "id": .string(id),
        ]
        if cancelled {
            obj["cancelled"] = .bool(true)
        } else if let confirmed {
            obj["confirmed"] = .bool(confirmed)
        } else if let value {
            obj["value"] = .string(value)
        }
        do {
            try await supervisor.sendRPCRaw(sessionID: sessionID, payload: .object(obj))
            RemoteTranscriptReducer.applyInteractionResolved(state: &transcript, interactionID: id)
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// Promotes a `BackgroundProfile` daemon session into an `InteractiveProfile`
    /// session via `POST /v1/sessions/:id/takeover`, then refreshes the live snapshot.
    public func takeoverBackgroundSession() async {
        actionError = nil
        do {
            let client = try await supervisor.makeRestClient()
            let opened = try await client.takeoverSession(sessionID)
            RemoteTranscriptReducer.applySnapshot(
                state: &transcript,
                profile: opened.snapshot.profile,
                epoch: opened.epoch,
                seq: opened.seq,
                snapshot: try RemoteJSONValue.decode(from: JSONEncoder().encode(opened.snapshot))
            )
        } catch {
            actionError = error.localizedDescription
        }
    }
}
