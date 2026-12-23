import Foundation

public struct TranscriptMessageIdentity: Hashable, Sendable {
    public var role: String
    /// Rounded UTC epoch milliseconds so ISO-8601 strings parsed from `.jsonl`
    /// entries and numeric millisecond timestamps returned by RPC `get_messages`
    /// compare equal without IEEE-754 floating-point ULP drift.
    public var timestampMillis: Int64?
    public var text: String

    public init(role: String, timestamp: Date?, text: String) {
        self.role = role
        self.timestampMillis = timestamp.map { Int64(($0.timeIntervalSince1970 * 1000.0).rounded()) }
        self.text = text
    }
}
