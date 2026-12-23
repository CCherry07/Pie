//
//  RemoteRuntimeFactory.swift
//  PieCore
//
//  `SessionRuntimeFactory` that constructs a `RemotePiRPCClient` bound to a
//  `PieCore.RemoteSessionTarget`.
//

import Foundation

public final class RemoteRuntimeFactory: SessionRuntimeFactory, @unchecked Sendable {
    public let target: RemoteSessionTarget

    public init(target: RemoteSessionTarget) {
        self.target = target
    }

    public var remoteTarget: RemoteSessionTarget? { target }

    @MainActor
    public func makeRuntime(context: SessionRuntimeLaunchContext) throws -> any AgentRuntime {
        let client = RemotePiRPCClient(
            sessionID: target.sessionID,
            supervisor: target.supervisor,
            descriptor: context.descriptor
        )
        client.recordsPayloads = context.recordRPCPayloads
        return client
    }
}
