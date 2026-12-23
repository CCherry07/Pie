//
//  RemoteRuntimeFactory.swift
//  PiCode
//
//  `SessionRuntimeFactory` that constructs a `RemotePiRPCClient` bound to a
//  `PieCore.RemoteSessionTarget`. Moves into `PieCore/Runtime/` alongside
//  `RemotePiRPCClient` in Phase 3A.
//

import Foundation
import PieCore

final class RemoteRuntimeFactory: SessionRuntimeFactory, @unchecked Sendable {
    let target: RemoteSessionTarget

    init(target: RemoteSessionTarget) {
        self.target = target
    }

    var remoteTarget: RemoteSessionTarget? { target }

    @MainActor
    func makeRuntime(context: SessionRuntimeLaunchContext) throws -> any AgentRuntime {
        let client = RemotePiRPCClient(
            sessionID: target.sessionID,
            supervisor: target.supervisor,
            descriptor: context.descriptor
        )
        client.recordsPayloads = context.recordRPCPayloads
        return client
    }
}
