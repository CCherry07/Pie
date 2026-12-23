//
//  DraftStore.swift
//  PiCode
//
//  Per-session drafts live in PiCode's own app storage and are never injected
//  into the Pi session until the user sends them. Losing the Pi process must not
//  lose a draft.
//

import Foundation
import Observation

@Observable
@MainActor
public final class DraftStore {
    public struct Draft: Codable, Equatable, Sendable {
        public var text: String
        public var updatedAt: Date
        /// Attachment descriptors. Image bytes are intentionally not persisted;
        /// images are re-attached by the user after a relaunch.
        public var attachmentNames: [String] = []
        /// Carried prompt contexts (selection quotes, annotations, conclusions) attached to the composer.
        public var contexts: [PromptContext] = []

        public enum CodingKeys: String, CodingKey {
            case text, updatedAt, attachmentNames, contexts
        }

        public init(
            text: String,
            updatedAt: Date,
            attachmentNames: [String] = [],
            contexts: [PromptContext] = []
        ) {
            self.text = text
            self.updatedAt = updatedAt
            self.attachmentNames = attachmentNames
            self.contexts = contexts
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.text = try container.decode(String.self, forKey: .text)
            self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
            self.attachmentNames = try container.decodeIfPresent([String].self, forKey: .attachmentNames) ?? []
            self.contexts = try container.decodeIfPresent([PromptContext].self, forKey: .contexts) ?? []
        }
    }

    private var drafts: [String: Draft] = [:]
    private let fileURL: URL
    private var saveTask: Task<Void, Never>?

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? DraftStore.defaultURL()
        load()
    }

    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("PiCode", isDirectory: true)
            .appendingPathComponent("drafts.json")
    }

    public func draft(for key: String) -> Draft? {
        drafts[key]
    }

    public func text(for key: String) -> String {
        drafts[key]?.text ?? ""
    }

    public func contexts(for key: String) -> [PromptContext] {
        drafts[key]?.contexts ?? []
    }

    public func setText(
        _ text: String,
        for key: String,
        attachments: [Attachment] = [],
        contexts: [PromptContext]? = nil
    ) {
        let resolvedContexts = contexts ?? drafts[key]?.contexts ?? []
        if text.isEmpty, attachments.isEmpty, resolvedContexts.isEmpty {
            drafts.removeValue(forKey: key)
        } else {
            drafts[key] = Draft(
                text: text,
                updatedAt: Date(),
                attachmentNames: attachments.map(\.fileName),
                contexts: resolvedContexts
            )
        }
        scheduleSave()
    }

    public func setTextPreservingAttachments(_ text: String, for key: String) {
        let existingAttachments = drafts[key]?.attachmentNames ?? []
        let existingContexts = drafts[key]?.contexts ?? []
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           existingAttachments.isEmpty,
           existingContexts.isEmpty {
            drafts.removeValue(forKey: key)
        } else {
            drafts[key] = Draft(
                text: text,
                updatedAt: Date(),
                attachmentNames: existingAttachments,
                contexts: existingContexts
            )
        }
        scheduleSave()
    }

    public func setContexts(_ contexts: [PromptContext], for key: String) {
        let existingText = drafts[key]?.text ?? ""
        let existingAttachments = drafts[key]?.attachmentNames ?? []
        if existingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           existingAttachments.isEmpty,
           contexts.isEmpty {
            drafts.removeValue(forKey: key)
        } else {
            drafts[key] = Draft(
                text: existingText,
                updatedAt: Date(),
                attachmentNames: existingAttachments,
                contexts: contexts
            )
        }
        scheduleSave()
    }

    public func clear(for key: String) {
        guard drafts.removeValue(forKey: key) != nil else { return }
        scheduleSave()
    }

    public func removeAll() {
        drafts.removeAll()
        scheduleSave()
    }

    // MARK: - Persistence

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private static let persistenceQueue = DispatchQueue(label: "dev.picode.draft-store", qos: .utility)

    public func saveNow() {
        let snapshot = drafts
        let url = fileURL
        Self.persistenceQueue.async {
            Self.writeSnapshot(snapshot, to: url)
        }
    }

    /// Synchronously flushes any debounced or queued draft writes (used on app termination).
    public func flush() {
        let hadPending = saveTask != nil
        saveTask?.cancel()
        saveTask = nil
        let snapshot = drafts
        let url = fileURL
        Self.persistenceQueue.sync {
            if hadPending {
                Self.writeSnapshot(snapshot, to: url)
            }
        }
    }

    private nonisolated static func writeSnapshot(_ snapshot: [String: Draft], to url: URL) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(snapshot)
            try data.write(to: url, options: .atomic)
        } catch {
            // Draft persistence is best effort; the draft stays in memory.
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        drafts = (try? JSONDecoder.piCode.decode([String: Draft].self, from: data)) ?? [:]
    }
}
