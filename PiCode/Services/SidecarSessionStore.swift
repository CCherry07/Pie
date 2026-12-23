//
//  SidecarSessionStore.swift
//  PiCode
//
//  Persists per-main-session Sidecar bindings (`mainControllerKey -> SidecarBinding`),
//  handles key migration when an unsaved main session materializes on disk, and
//  promotes isolated Sidecar `.jsonl` files into Pi's main sessions directory.
//

import Foundation

struct SidecarBinding: Codable, Equatable, Sendable {
    var sidecarSessionFile: String?
    var remoteHostID: String?
    var remoteSidecarSessionID: String?
    var includeMainContextSummary: Bool
    var updatedAt: Date

    init(
        sidecarSessionFile: String? = nil,
        remoteHostID: String? = nil,
        remoteSidecarSessionID: String? = nil,
        includeMainContextSummary: Bool = true,
        updatedAt: Date = Date()
    ) {
        self.sidecarSessionFile = sidecarSessionFile
        self.remoteHostID = remoteHostID
        self.remoteSidecarSessionID = remoteSidecarSessionID
        self.includeMainContextSummary = includeMainContextSummary
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.sidecarSessionFile = try container.decodeIfPresent(String.self, forKey: .sidecarSessionFile)
        self.remoteHostID = try container.decodeIfPresent(String.self, forKey: .remoteHostID)
        self.remoteSidecarSessionID = try container.decodeIfPresent(String.self, forKey: .remoteSidecarSessionID)
        self.includeMainContextSummary = try container.decodeIfPresent(Bool.self, forKey: .includeMainContextSummary) ?? true
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

@MainActor
final class SidecarSessionStore {
    private let storageURL: URL
    private let fileManager: FileManager
    private var bindings: [String: SidecarBinding] = [:]

    init(
        storageURL: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        if let storageURL {
            self.storageURL = storageURL
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.storageURL = appSupport
                .appendingPathComponent("PiCode", isDirectory: true)
                .appendingPathComponent("sidecar-bindings.json")
        }
        load()
    }

    func binding(for mainKey: String) -> SidecarBinding? {
        bindings[mainKey]
    }

    func updateSessionFile(_ sidecarFile: String?, for mainKey: String, defaultLinkedContext: Bool = true) {
        var existing = bindings[mainKey] ?? SidecarBinding(
            sidecarSessionFile: sidecarFile,
            includeMainContextSummary: defaultLinkedContext
        )
        existing.sidecarSessionFile = sidecarFile
        existing.updatedAt = Date()
        bindings[mainKey] = existing
        save()
    }

    func updateRemoteSidecar(
        hostID: String,
        sessionID: String,
        for mainKey: String,
        defaultLinkedContext: Bool = true
    ) {
        var existing = bindings[mainKey] ?? SidecarBinding(
            sidecarSessionFile: nil,
            remoteHostID: hostID,
            remoteSidecarSessionID: sessionID,
            includeMainContextSummary: defaultLinkedContext
        )
        existing.remoteHostID = hostID
        existing.remoteSidecarSessionID = sessionID
        existing.updatedAt = Date()
        bindings[mainKey] = existing
        save()
    }

    func setIncludeMainContext(_ include: Bool, for mainKey: String) {
        var existing = bindings[mainKey] ?? SidecarBinding(
            sidecarSessionFile: nil,
            includeMainContextSummary: include
        )
        existing.includeMainContextSummary = include
        existing.updatedAt = Date()
        bindings[mainKey] = existing
        save()
    }

    @discardableResult
    func removeBinding(for mainKey: String) -> SidecarBinding? {
        let removed = bindings.removeValue(forKey: mainKey)
        if removed != nil {
            save()
        }
        return removed
    }

    /// Migrates a Sidecar binding when an unsaved main session saves to disk or forks.
    func migrate(from oldMainKey: String, to newMainKey: String) {
        guard oldMainKey != newMainKey, let existing = bindings.removeValue(forKey: oldMainKey) else {
            return
        }
        if bindings[newMainKey] == nil {
            bindings[newMainKey] = existing
        }
        save()
    }

    /// Deletes an isolated sidecar `.jsonl` file on disk (strictly restricted to
    /// files inside `sidecarSessionsRoot` to prevent accidental main-session deletion).
    func deleteSidecarFile(
        at path: String,
        sidecarSessionsRoot: URL = PiPaths.sidecarSessionsDirectory
    ) {
        let target = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        let root = sidecarSessionsRoot.resolvingSymlinksInPath().standardizedFileURL
        guard target.path.hasPrefix(root.path + "/") else { return }
        try? fileManager.removeItem(at: target)
    }

    /// Promotes a persisted Sidecar `.jsonl` file into Pi's main sessions directory
    /// under the project's canonical workspace bucket, returning the new file URL.
    func promoteSidecarFile(
        at sidecarPath: String,
        projectPath: String,
        sessionsRoot: URL = PiPaths.sessionsDirectory
    ) throws -> URL {
        let sourceURL = URL(fileURLWithPath: sidecarPath).standardizedFileURL
        guard fileManager.fileExists(atPath: sourceURL.path) else {
            throw CocoaError(.fileNoSuchFile)
        }

        let bucketName = PiPaths.workspaceBucketName(for: projectPath)
        let bucketDir = sessionsRoot.appendingPathComponent(bucketName, isDirectory: true)
        try fileManager.createDirectory(at: bucketDir, withIntermediateDirectories: true)

        var destinationURL = bucketDir.appendingPathComponent(sourceURL.lastPathComponent)
        if fileManager.fileExists(atPath: destinationURL.path) {
            let base = sourceURL.deletingPathExtension().lastPathComponent
            let ext = sourceURL.pathExtension
            destinationURL = bucketDir.appendingPathComponent("\(base)-promoted-\(UUID().uuidString.prefix(6)).\(ext)")
        }

        try fileManager.moveItem(at: sourceURL, to: destinationURL)
        return destinationURL
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder.piCode.decode([String: SidecarBinding].self, from: data) else {
            return
        }
        bindings = decoded
    }

    private static let persistenceQueue = DispatchQueue(label: "dev.picode.sidecar-session-store", qos: .utility)

    /// Waits for any queued Sidecar binding writes to complete (used on app termination).
    func flush() {
        Self.persistenceQueue.sync {}
    }

    private func save() {
        let snapshot = bindings
        let url = storageURL
        let directory = url.deletingLastPathComponent()
        Self.persistenceQueue.async {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}
