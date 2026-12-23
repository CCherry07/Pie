//
//  PiDiagnosticsLog.swift
//  PiCode
//
//  Optional, user-enabled record of raw RPC payloads.
//
//  This exists so protocol problems can be diagnosed without a terminal. It is
//  off unless the user turns on "Record RPC payloads" in Settings, it lives only
//  in memory, and it is capped so a long session cannot grow without bound.
//

import Foundation

public final class PiDiagnosticsLog: @unchecked Sendable {
    public static let shared = PiDiagnosticsLog()

    private let lock = NSLock()
    private var entries: [String] = []
    private var entryByteCounts: [Int] = []
    private var totalBytes: Int = 0
    public let limit: Int
    public let maxEntryBytes: Int
    public let maxTotalBytes: Int

    public init(
        limit: Int = 2_000,
        maxEntryBytes: Int = 8 * 1024,
        maxTotalBytes: Int = 8 * 1024 * 1024
    ) {
        self.limit = limit
        self.maxEntryBytes = maxEntryBytes
        self.maxTotalBytes = maxTotalBytes
    }

    public func append(_ line: String) {
        let bounded: String
        if line.utf8.count > maxEntryBytes {
            let utf8 = line.utf8
            var cut = utf8.index(utf8.startIndex, offsetBy: maxEntryBytes)
            while cut > line.startIndex, cut.samePosition(in: line.unicodeScalars) == nil {
                cut = utf8.index(before: cut)
            }
            bounded = String(line[..<cut]) + "… [truncated \(line.utf8.count) B]"
        } else {
            bounded = line
        }
        let byteCount = bounded.utf8.count

        lock.lock()
        entries.append(bounded)
        entryByteCounts.append(byteCount)
        totalBytes += byteCount

        var dropCount = 0
        while (entries.count - dropCount) > limit || (totalBytes > maxTotalBytes && (entries.count - dropCount) > 1) {
            totalBytes -= entryByteCounts[dropCount]
            dropCount += 1
        }
        if dropCount > 0 {
            entries.removeFirst(dropCount)
            entryByteCounts.removeFirst(dropCount)
        }
        lock.unlock()
    }

    public func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    public func text() -> String {
        snapshot().joined(separator: "\n\n")
    }

    public func clear() {
        lock.lock()
        entries.removeAll()
        entryByteCounts.removeAll()
        totalBytes = 0
        lock.unlock()
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    public var currentByteSize: Int {
        lock.lock()
        defer { lock.unlock() }
        return totalBytes
    }
}
