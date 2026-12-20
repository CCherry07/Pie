//
//  SharedDocumentStore.swift
//  PiCode
//
//  App-wide shared editor buffers keyed by canonical absolute path so multiple
//  sessions opening the same file share one buffer, dirty state, and external
//  conflict detection. Uses only system frameworks (Foundation, Observation,
//  CryptoKit).
//

import CryptoKit
import Darwin
import Foundation
import Observation

enum DocumentStoreError: LocalizedError, Equatable {
    case notOpen(path: String)
    case readOnly(reason: String)
    case unreadable(path: String, reason: String)

    var errorDescription: String? {
        switch self {
        case .notOpen(let path):
            return "Document is not open: \(path)"
        case .readOnly(let reason):
            return reason
        case .unreadable(let path, let reason):
            return "Could not read \(path): \(reason)"
        }
    }
}

struct DocumentStatSignature: Equatable, Sendable {
    var mtimeSec: Int
    var mtimeNsec: Int
    var size: Int64
    var inode: UInt64
}

struct DocumentBuffer: Equatable, Sendable {
    let canonicalPath: String
    var text: String {
        didSet { isDirty = (text != savedSnapshot) }
    }
    var savedSnapshot: String {
        didSet { isDirty = (text != savedSnapshot) }
    }
    var diskMtime: Date?
    var diskStat: DocumentStatSignature? = nil
    var diskContentHash: String?
    var hasExternalConflict: Bool
    var isReadOnly: Bool
    var readOnlyReason: String?
    var referrerKeys: Set<String>
    private(set) var isDirty: Bool

    init(
        canonicalPath: String,
        text: String,
        savedSnapshot: String,
        diskMtime: Date?,
        diskStat: DocumentStatSignature? = nil,
        diskContentHash: String?,
        hasExternalConflict: Bool,
        isReadOnly: Bool,
        readOnlyReason: String?,
        referrerKeys: Set<String>
    ) {
        self.canonicalPath = canonicalPath
        self.text = text
        self.savedSnapshot = savedSnapshot
        self.diskMtime = diskMtime
        self.diskStat = diskStat
        self.diskContentHash = diskContentHash
        self.hasExternalConflict = hasExternalConflict
        self.isReadOnly = isReadOnly
        self.readOnlyReason = readOnlyReason
        self.referrerKeys = referrerKeys
        self.isDirty = (text != savedSnapshot)
    }
}

@Observable
@MainActor
final class SharedDocumentStore {
    static let defaultMaxEditableBytes = 4 * 1024 * 1024
    static let removedReadOnlyReason = "File was removed or cannot be read from disk."

    private(set) var buffers: [String: DocumentBuffer] = [:]
    let maxEditableBytes: Int

    init(maxEditableBytes: Int = SharedDocumentStore.defaultMaxEditableBytes) {
        self.maxEditableBytes = maxEditableBytes
    }

    func buffer(for path: String) -> DocumentBuffer? {
        buffers[CanonicalPath.of(path)]
    }

    @discardableResult
    func open(path: String, referrerKey: String) throws -> DocumentBuffer {
        let canonical = CanonicalPath.of(path)
        if var existing = buffers[canonical] {
            existing.referrerKeys.insert(referrerKey)
            buffers[canonical] = existing
            return existing
        }

        let snapshot = try loadSnapshot(canonicalPath: canonical)
        let buffer = DocumentBuffer(
            canonicalPath: canonical,
            text: snapshot.text,
            savedSnapshot: snapshot.text,
            diskMtime: snapshot.mtime,
            diskStat: snapshot.stat,
            diskContentHash: snapshot.hash,
            hasExternalConflict: false,
            isReadOnly: snapshot.isReadOnly,
            readOnlyReason: snapshot.readOnlyReason,
            referrerKeys: [referrerKey]
        )
        buffers[canonical] = buffer
        return buffer
    }

    func updateText(path: String, text: String) {
        let canonical = CanonicalPath.of(path)
        guard var buffer = buffers[canonical], !buffer.isReadOnly else { return }
        buffer.text = text
        buffers[canonical] = buffer
    }

    func save(path: String) throws {
        let canonical = CanonicalPath.of(path)
        guard var buffer = buffers[canonical] else {
            throw DocumentStoreError.notOpen(path: canonical)
        }
        guard !buffer.isReadOnly else {
            throw DocumentStoreError.readOnly(reason: buffer.readOnlyReason ?? "File is read-only.")
        }

        let url = URL(fileURLWithPath: canonical)
        let data = Data(buffer.text.utf8)

        // Preserve the existing file's POSIX permissions (e.g. `0755` executable scripts
        // or `0600` secret files) across atomic replacement.
        var existingStat = stat()
        if stat(canonical, &existingStat) == 0 {
            let mode = mode_t(existingStat.st_mode & 0o7777)
            try PiFileLock.writeAtomically(data, to: url, permissions: mode, fsync: false)
        } else {
            try data.write(to: url, options: .atomic)
        }

        let statInfo = Self.statInfo(atPath: canonical)
        buffer.savedSnapshot = buffer.text
        buffer.diskMtime = statInfo?.mtime
        buffer.diskStat = statInfo?.signature
        buffer.diskContentHash = Self.sha256Hex(of: data)
        buffer.hasExternalConflict = false
        buffer.readOnlyReason = nil
        buffers[canonical] = buffer
    }

    func reloadFromDisk(path: String) throws {
        let canonical = CanonicalPath.of(path)
        guard var buffer = buffers[canonical] else {
            throw DocumentStoreError.notOpen(path: canonical)
        }

        let snapshot = try loadSnapshot(canonicalPath: canonical)
        buffer.text = snapshot.text
        buffer.savedSnapshot = snapshot.text
        buffer.diskMtime = snapshot.mtime
        buffer.diskStat = snapshot.stat
        buffer.diskContentHash = snapshot.hash
        buffer.isReadOnly = snapshot.isReadOnly
        buffer.readOnlyReason = snapshot.readOnlyReason
        buffer.hasExternalConflict = false
        buffers[canonical] = buffer
    }

    /// Discards local unsaved edits, reloading from disk when readable or
    /// clearing dirty state when the file is gone/unreadable, and immediately
    /// evicts the buffer if no referrers remain.
    func discardEdits(path: String) {
        let canonical = CanonicalPath.of(path)
        guard var buffer = buffers[canonical] else { return }

        if let snapshot = try? loadSnapshot(canonicalPath: canonical) {
            buffer.text = snapshot.text
            buffer.savedSnapshot = snapshot.text
            buffer.diskMtime = snapshot.mtime
            buffer.diskStat = snapshot.stat
            buffer.diskContentHash = snapshot.hash
            buffer.isReadOnly = snapshot.isReadOnly
            buffer.readOnlyReason = snapshot.readOnlyReason
            buffer.hasExternalConflict = false
        } else {
            buffer.text = buffer.savedSnapshot
            buffer.hasExternalConflict = true
            buffer.isReadOnly = true
            buffer.readOnlyReason = Self.removedReadOnlyReason
        }

        if buffer.referrerKeys.isEmpty {
            buffers.removeValue(forKey: canonical)
        } else {
            buffers[canonical] = buffer
        }
    }

    func keepLocalEdits(path: String) {
        let canonical = CanonicalPath.of(path)
        guard var buffer = buffers[canonical] else { return }

        buffer.hasExternalConflict = false
        if let snapshot = try? loadSnapshot(canonicalPath: canonical) {
            buffer.diskMtime = snapshot.mtime
            buffer.diskStat = snapshot.stat
            buffer.diskContentHash = snapshot.hash
            if !snapshot.isReadOnly {
                buffer.savedSnapshot = snapshot.text
                buffer.readOnlyReason = snapshot.readOnlyReason
            } else if buffer.readOnlyReason == Self.removedReadOnlyReason {
                buffer.readOnlyReason = nil
            }
        } else if !buffer.isReadOnly {
            buffer.readOnlyReason = nil
        }
        buffers[canonical] = buffer
    }

    func checkExternalChange(path: String) {
        let canonical = CanonicalPath.of(path)
        guard var buffer = buffers[canonical] else { return }

        // Fast-path POSIX `stat()` check with nanosecond mtime + size + inode.
        // Avoids reading up to 4 MB and computing SHA-256 on `@MainActor` when
        // the file on disk has not changed (e.g. on every Cmd-Tab activation).
        if let currentStat = Self.statInfo(atPath: canonical),
           let recordedStat = buffer.diskStat,
           currentStat.signature == recordedStat,
           !buffer.hasExternalConflict {
            // Still detect permission-only changes (`chmod`) on editable files.
            let isPermissionReadOnly = buffer.readOnlyReason == "File is read-only on disk."
            if !buffer.isReadOnly || isPermissionReadOnly {
                let isWritable = FileManager.default.isWritableFile(atPath: canonical)
                let nextReadOnly = !isWritable
                let nextReason: String? = isWritable ? nil : "File is read-only on disk."
                if buffer.isReadOnly != nextReadOnly || buffer.readOnlyReason != nextReason {
                    buffer.isReadOnly = nextReadOnly
                    buffer.readOnlyReason = nextReason
                    buffers[canonical] = buffer
                }
            }
            return
        }

        guard let snapshot = try? loadSnapshot(canonicalPath: canonical) else {
            buffer.hasExternalConflict = true
            buffer.readOnlyReason = Self.removedReadOnlyReason
            buffer.diskStat = nil
            if !buffer.isDirty {
                buffer.isReadOnly = true
            }
            buffers[canonical] = buffer
            return
        }

        applySnapshot(snapshot, to: &buffer, canonicalPath: canonical)
    }

    /// Runs `stat()` + disk read + SHA-256 checks for `paths` off `@MainActor`
    /// and applies only actual state changes back on `@MainActor`.
    func checkExternalChangesAsync(paths: [String]) async {
        guard !paths.isEmpty else { return }
        struct ProbeInput: Sendable {
            let canonicalPath: String
            let recordedStat: DocumentStatSignature?
            let hasExternalConflict: Bool
            let isReadOnly: Bool
            let readOnlyReason: String?
            let diskContentHash: String?
        }
        enum ProbeOutcome: Sendable {
            case unchanged
            case permissionsChanged(isReadOnly: Bool, readOnlyReason: String?)
            case removed
            case snapshot(DiskSnapshot)
        }

        let inputs: [ProbeInput] = paths.compactMap { rawPath in
            let canonical = CanonicalPath.of(rawPath)
            guard let buffer = buffers[canonical] else { return nil }
            return ProbeInput(
                canonicalPath: canonical,
                recordedStat: buffer.diskStat,
                hasExternalConflict: buffer.hasExternalConflict,
                isReadOnly: buffer.isReadOnly,
                readOnlyReason: buffer.readOnlyReason,
                diskContentHash: buffer.diskContentHash
            )
        }
        guard !inputs.isEmpty else { return }

        let limitBytes = maxEditableBytes
        let results = await Task.detached(priority: .utility) { () -> [(String, ProbeOutcome)] in
            var outcomes: [(String, ProbeOutcome)] = []
            outcomes.reserveCapacity(inputs.count)
            for input in inputs {
                if Task.isCancelled { break }
                if let currentStat = Self.statInfo(atPath: input.canonicalPath),
                   let recordedStat = input.recordedStat,
                   currentStat.signature == recordedStat,
                   !input.hasExternalConflict {
                    let isPermissionReadOnly = input.readOnlyReason == "File is read-only on disk."
                    if !input.isReadOnly || isPermissionReadOnly {
                        let isWritable = FileManager.default.isWritableFile(atPath: input.canonicalPath)
                        let nextReadOnly = !isWritable
                        let nextReason: String? = isWritable ? nil : "File is read-only on disk."
                        if input.isReadOnly != nextReadOnly || input.readOnlyReason != nextReason {
                            outcomes.append((input.canonicalPath, .permissionsChanged(isReadOnly: nextReadOnly, readOnlyReason: nextReason)))
                            continue
                        }
                    }
                    outcomes.append((input.canonicalPath, .unchanged))
                    continue
                }
                if let snapshot = try? Self.loadSnapshot(canonicalPath: input.canonicalPath, maxEditableBytes: limitBytes) {
                    outcomes.append((input.canonicalPath, .snapshot(snapshot)))
                } else {
                    outcomes.append((input.canonicalPath, .removed))
                }
            }
            return outcomes
        }.value

        guard !Task.isCancelled else { return }
        for (canonical, outcome) in results {
            guard var buffer = buffers[canonical] else { continue }
            switch outcome {
            case .unchanged:
                continue
            case .permissionsChanged(let nextReadOnly, let nextReason):
                if buffer.isReadOnly != nextReadOnly || buffer.readOnlyReason != nextReason {
                    buffer.isReadOnly = nextReadOnly
                    buffer.readOnlyReason = nextReason
                    buffers[canonical] = buffer
                }
            case .removed:
                buffer.hasExternalConflict = true
                buffer.readOnlyReason = Self.removedReadOnlyReason
                buffer.diskStat = nil
                if !buffer.isDirty {
                    buffer.isReadOnly = true
                }
                buffers[canonical] = buffer
            case .snapshot(let snapshot):
                applySnapshot(snapshot, to: &buffer, canonicalPath: canonical)
            }
        }
    }

    private func applySnapshot(_ snapshot: DiskSnapshot, to buffer: inout DocumentBuffer, canonicalPath: String) {
        guard snapshot.hash != buffer.diskContentHash else {
            var didChange = false
            if buffer.diskMtime != snapshot.mtime {
                buffer.diskMtime = snapshot.mtime
                didChange = true
            }
            if buffer.diskStat != snapshot.stat {
                buffer.diskStat = snapshot.stat
                didChange = true
            }
            if !buffer.isDirty, buffer.hasExternalConflict {
                buffer.hasExternalConflict = false
                didChange = true
            }
            if buffer.isReadOnly != snapshot.isReadOnly {
                buffer.isReadOnly = snapshot.isReadOnly
                didChange = true
            }
            if buffer.readOnlyReason != snapshot.readOnlyReason {
                buffer.readOnlyReason = snapshot.readOnlyReason
                didChange = true
            }
            if didChange {
                buffers[canonicalPath] = buffer
            }
            return
        }

        if buffer.isDirty {
            buffer.hasExternalConflict = true
            buffer.diskStat = snapshot.stat
            if buffer.readOnlyReason == Self.removedReadOnlyReason {
                buffer.readOnlyReason = nil
            }
        } else {
            buffer.text = snapshot.text
            buffer.savedSnapshot = snapshot.text
            buffer.diskMtime = snapshot.mtime
            buffer.diskStat = snapshot.stat
            buffer.diskContentHash = snapshot.hash
            buffer.isReadOnly = snapshot.isReadOnly
            buffer.readOnlyReason = snapshot.readOnlyReason
            buffer.hasExternalConflict = false
        }
        buffers[canonicalPath] = buffer
    }

    func release(path: String, referrerKey: String) {
        let canonical = CanonicalPath.of(path)
        guard var buffer = buffers[canonical] else { return }
        buffer.referrerKeys.remove(referrerKey)
        if buffer.referrerKeys.isEmpty && !buffer.isDirty {
            buffers.removeValue(forKey: canonical)
        } else {
            buffers[canonical] = buffer
        }
    }

    func dirtyBuffers(forReferrer referrerKey: String) -> [DocumentBuffer] {
        buffers.values
            .filter { $0.referrerKeys.contains(referrerKey) && $0.isDirty }
            .sorted { $0.canonicalPath < $1.canonicalPath }
    }

    func allDirtyBuffers() -> [DocumentBuffer] {
        buffers.values
            .filter(\.isDirty)
            .sorted { $0.canonicalPath < $1.canonicalPath }
    }

    /// Evicts clean (non-dirty) buffers whose referrers are no longer among `activeReferrerKeys`
    /// when total open buffers exceed `limit`. Dirty buffers are NEVER evicted.
    func pruneCleanBuffers(keepingReferrers activeReferrerKeys: Set<String>, limit: Int = 16) {
        guard buffers.count > limit else { return }
        let candidates = buffers.values.filter { buffer in
            !buffer.isDirty && buffer.referrerKeys.isDisjoint(with: activeReferrerKeys)
        }
        var currentCount = buffers.count
        for buffer in candidates {
            if currentCount <= limit { break }
            buffers.removeValue(forKey: buffer.canonicalPath)
            currentCount -= 1
        }
    }

    // MARK: - Disk snapshots

    private struct DiskSnapshot: Sendable {
        let text: String
        let mtime: Date?
        let stat: DocumentStatSignature?
        let hash: String
        let isReadOnly: Bool
        let readOnlyReason: String?
    }

    nonisolated static func statInfo(atPath path: String) -> (mtime: Date, size: Int, signature: DocumentStatSignature)? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        let sec = Int(st.st_mtimespec.tv_sec)
        let nsec = Int(st.st_mtimespec.tv_nsec)
        let mtime = Date(timeIntervalSince1970: Double(sec) + Double(nsec) / 1_000_000_000.0)
        let sig = DocumentStatSignature(
            mtimeSec: sec,
            mtimeNsec: nsec,
            size: st.st_size,
            inode: UInt64(st.st_ino)
        )
        return (mtime, Int(st.st_size), sig)
    }

    private func loadSnapshot(canonicalPath: String) throws -> DiskSnapshot {
        try Self.loadSnapshot(canonicalPath: canonicalPath, maxEditableBytes: maxEditableBytes)
    }

    private nonisolated static func loadSnapshot(canonicalPath: String, maxEditableBytes: Int) throws -> DiskSnapshot {
        let url = URL(fileURLWithPath: canonicalPath)
        guard let statResult = Self.statInfo(atPath: canonicalPath) else {
            let reason = String(cString: strerror(errno))
            throw DocumentStoreError.unreadable(path: canonicalPath, reason: reason)
        }

        let mtime = statResult.mtime
        let size = statResult.size
        let signature = statResult.signature
        if size > maxEditableBytes {
            return DiskSnapshot(
                text: "",
                mtime: mtime,
                stat: signature,
                hash: "oversized:\(size):\(mtime.timeIntervalSince1970)",
                isReadOnly: true,
                readOnlyReason: "File is too large to edit in the inspector."
            )
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw DocumentStoreError.unreadable(path: canonicalPath, reason: error.localizedDescription)
        }

        let hash = Self.sha256Hex(of: data)
        if data.prefix(8192).contains(0) {
            return DiskSnapshot(
                text: "",
                mtime: mtime,
                stat: signature,
                hash: hash,
                isReadOnly: true,
                readOnlyReason: "Binary files cannot be edited."
            )
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return DiskSnapshot(
                text: "",
                mtime: mtime,
                stat: signature,
                hash: hash,
                isReadOnly: true,
                readOnlyReason: "Non-UTF-8 files cannot be edited."
            )
        }

        let isWritable = FileManager.default.isWritableFile(atPath: canonicalPath)
        return DiskSnapshot(
            text: text,
            mtime: mtime,
            stat: signature,
            hash: hash,
            isReadOnly: !isWritable,
            readOnlyReason: isWritable ? nil : "File is read-only on disk."
        )
    }

    private nonisolated static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
