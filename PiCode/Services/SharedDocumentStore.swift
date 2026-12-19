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

struct DocumentBuffer: Equatable, Sendable {
    let canonicalPath: String
    var text: String
    var savedSnapshot: String
    var diskMtime: Date?
    var diskContentHash: String?
    var hasExternalConflict: Bool
    var isReadOnly: Bool
    var readOnlyReason: String?
    var referrerKeys: Set<String>

    var isDirty: Bool {
        text != savedSnapshot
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
        try data.write(to: url, options: .atomic)

        let attributes = try? FileManager.default.attributesOfItem(atPath: canonical)
        buffer.savedSnapshot = buffer.text
        buffer.diskMtime = attributes?[.modificationDate] as? Date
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

        guard let snapshot = try? loadSnapshot(canonicalPath: canonical) else {
            buffer.hasExternalConflict = true
            buffer.readOnlyReason = Self.removedReadOnlyReason
            if !buffer.isDirty {
                buffer.isReadOnly = true
            }
            buffers[canonical] = buffer
            return
        }

        guard snapshot.hash != buffer.diskContentHash else {
            var didChange = false
            if buffer.diskMtime != snapshot.mtime {
                buffer.diskMtime = snapshot.mtime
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
                buffers[canonical] = buffer
            }
            return
        }

        if buffer.isDirty {
            buffer.hasExternalConflict = true
            if buffer.readOnlyReason == Self.removedReadOnlyReason {
                buffer.readOnlyReason = nil
            }
        } else {
            buffer.text = snapshot.text
            buffer.savedSnapshot = snapshot.text
            buffer.diskMtime = snapshot.mtime
            buffer.diskContentHash = snapshot.hash
            buffer.isReadOnly = snapshot.isReadOnly
            buffer.readOnlyReason = snapshot.readOnlyReason
            buffer.hasExternalConflict = false
        }
        buffers[canonical] = buffer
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

    // MARK: - Disk snapshots

    private struct DiskSnapshot {
        let text: String
        let mtime: Date?
        let hash: String
        let isReadOnly: Bool
        let readOnlyReason: String?
    }

    private func loadSnapshot(canonicalPath: String) throws -> DiskSnapshot {
        let url = URL(fileURLWithPath: canonicalPath)
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: canonicalPath)
        } catch {
            throw DocumentStoreError.unreadable(path: canonicalPath, reason: error.localizedDescription)
        }

        let mtime = attributes[.modificationDate] as? Date
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        if size > maxEditableBytes {
            return DiskSnapshot(
                text: "",
                mtime: mtime,
                hash: "oversized:\(size):\(mtime?.timeIntervalSince1970 ?? 0)",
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
        if data.contains(0) {
            return DiskSnapshot(
                text: "",
                mtime: mtime,
                hash: hash,
                isReadOnly: true,
                readOnlyReason: "Binary files cannot be edited."
            )
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return DiskSnapshot(
                text: "",
                mtime: mtime,
                hash: hash,
                isReadOnly: true,
                readOnlyReason: "Non-UTF-8 files cannot be edited."
            )
        }

        let isWritable = FileManager.default.isWritableFile(atPath: canonicalPath)
        return DiskSnapshot(
            text: text,
            mtime: mtime,
            hash: hash,
            isReadOnly: !isWritable,
            readOnlyReason: isWritable ? nil : "File is read-only on disk."
        )
    }

    private static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
