//
//  StoreUtilities.swift
//  PieCore
//
//  Shared JSON coder presets and cross-process POSIX file locking / atomic writers.
//

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public extension JSONEncoder {
    /// Encoder used for PiCode's own stores (drafts, pins, diagnostics, worktree groups).
    static var piCode: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

public extension JSONDecoder {
    static var piCode: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

// MARK: - Cross-process POSIX File Locking & Safe Atomic Writers

/// Calls libc `flock(2)` directly because `Darwin.flock` resolves to the
/// `struct flock` type in Swift on Darwin platforms. Declared once at top level
/// as a free function so Whole Module Optimization (Release) never sees
/// conflicting `@convention(method)` receiver types for the same C symbol.
@_silgen_name("flock")
public func piPosixFlock(_ fd: Int32, _ operation: Int32) -> Int32

public enum PiFileLock {
    /// Holds an exclusive POSIX `flock(2)` on `lockURL` (a regular `0600` file
    /// that is never unlinked, matching `pi-rs`'s `fs2::FileExt::lock_exclusive`
    /// protocol).
    public static func withExclusiveLock<T>(
        lockURL: URL,
        domain: String = "PiCode.FileLock",
        _ body: () throws -> T
    ) throws -> T {
        let lockPath = lockURL.path
        try FileManager.default.createDirectory(
            at: lockURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let fd = open(lockPath, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            let code = errno
            let message = String(cString: strerror(code))
            throw NSError(
                domain: domain,
                code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: "Could not open lock file at \(lockPath): \(message)"]
            )
        }

        while piPosixFlock(fd, LOCK_EX) != 0 {
            let code = errno
            if code == EINTR { continue }
            _ = close(fd)
            let message = String(cString: strerror(code))
            throw NSError(
                domain: domain,
                code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: "Could not lock \(lockPath): \(message)"]
            )
        }

        defer {
            _ = piPosixFlock(fd, LOCK_UN)
            _ = close(fd)
        }
        return try body()
    }

    /// Atomically writes `data` to `url` via a sibling temporary file created
    /// directly with `permissions` (eliminating any `0644` TOCTOU exposure window
    /// for secret files), `fsync`s the file before atomic rename, and re-asserts
    /// `permissions` on the final path.
    public static func writeAtomically(
        _ data: Data,
        to url: URL,
        permissions: mode_t = 0o600,
        directoryPermissions: Int? = nil,
        fsync: Bool = true
    ) throws {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        if let directoryPermissions {
            try fm.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: directoryPermissions]
            )
        } else {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).pie-\(UUID().uuidString)")
        let fd = open(temporary.path, O_CREAT | O_EXCL | O_WRONLY, permissions)
        guard fd >= 0 else {
            let code = errno
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(code))]
            )
        }
        var closed = false
        defer {
            if !closed { _ = close(fd) }
        }

        do {
            try data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                var offset = 0
                let count = rawBuffer.count
                while offset < count {
                    let written = write(fd, base.advanced(by: offset), count - offset)
                    if written < 0 {
                        let code = errno
                        if code == EINTR { continue }
                        throw NSError(
                            domain: NSPOSIXErrorDomain,
                            code: Int(code),
                            userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(code))]
                        )
                    }
                    offset += written
                }
            }
            _ = fchmod(fd, permissions)
            if fsync {
                _ = Foundation.fsync(fd)
            }
            _ = close(fd)
            closed = true

            if rename(temporary.path, url.path) != 0 {
                let code = errno
                throw NSError(
                    domain: NSPOSIXErrorDomain,
                    code: Int(code),
                    userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(code))]
                )
            }
            _ = chmod(url.path, permissions)
        } catch {
            try? fm.removeItem(at: temporary)
            throw error
        }
    }
}

// MARK: - Core Display Formatting

public enum PieCoreFormat {
    public static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        if seconds < 1 { return "\(Int((seconds * 1000).rounded()))ms" }
        if seconds < 60 { return String(format: "%.1fs", seconds) }
        let minutes = Int(seconds) / 60
        let remainder = Int(seconds) % 60
        return "\(minutes)m \(remainder)s"
    }

    public static func byteSize(_ bytes: Int) -> String {
        Int64(bytes).formatted(.byteCount(style: .file).locale(PieCoreL10n.effectiveLocale))
    }

    public static func lineCount(_ count: Int) -> String {
        let formatted = count.formatted(.number.locale(PieCoreL10n.effectiveLocale))
        return count == 1 ? PieCoreL10n.string("1 line") : PieCoreL10n.string("\(formatted) lines")
    }

    public static func tokens(_ count: Int) -> String {
        let value = Double(count)
        if count < 1000 { return "\(count)" }
        if count < 1_000_000 { return String(format: "%.1fk", value / 1000).replacingOccurrences(of: ".0k", with: "k") }
        return String(format: "%.2fM", value / 1_000_000)
    }

    public static func cost(_ value: Double) -> String {
        if value == 0 { return "$0.00" }
        if value < 0.01 { return String(format: "$%.4f", value) }
        if value < 1 { return String(format: "$%.3f", value) }
        return String(format: "$%.2f", value)
    }

    public static func signed(_ value: Int) -> String {
        value > 0 ? "+\(value)" : "\(value)"
    }

    public static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }
}

