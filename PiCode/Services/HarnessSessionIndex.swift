import Foundation

/// Read-only adapter over an external harness's native session store.
/// Pi sessions are scanned directly by `SessionIndex`; future harnesses can
/// register a provider with `HarnessSessionIndex.register(_:)`.
protocol HarnessSessionProvider: Sendable {
    var harnessID: HarnessID { get }
    func loadSessions() -> [SessionRef]
}

/// Extensible registry of external session providers. Empty by default so
/// Pie only scans Pi's session store unless additional harnesses register.
enum HarnessSessionIndex {
    private final class ProviderRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var providers: [any HarnessSessionProvider] = []

        func register(_ provider: any HarnessSessionProvider) {
            lock.lock()
            providers.removeAll { $0.harnessID == provider.harnessID }
            providers.append(provider)
            lock.unlock()
        }

        func snapshot() -> [any HarnessSessionProvider] {
            lock.lock()
            defer { lock.unlock() }
            return providers
        }
    }

    private static let registry = ProviderRegistry()

    static func register(_ provider: any HarnessSessionProvider) {
        registry.register(provider)
    }

    static func load() -> [SessionRef] {
        registry.snapshot().flatMap { $0.loadSessions() }
    }
}
