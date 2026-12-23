import Foundation

public struct TranscriptResponseMetadata: Equatable, Sendable {
    public var text: String
    public var entryID: String?
    public var hoverID: String?
    public var timestamp: Date?
    public var endsTurn: Bool
    public var isLastTurn: Bool
    public var modelName: String? = nil
    public var usage: PiUsage? = nil
    public var turnDuration: TimeInterval? = nil
    /// Non-read file changes (created / modified / deleted) produced during this turn.
    public var modifiedFiles: [FileChange] = []
    /// Cleaned single-line preview of the user prompt that triggered this turn.
    public var turnPrompt: String? = nil

    public init(
        text: String,
        entryID: String? = nil,
        hoverID: String? = nil,
        timestamp: Date? = nil,
        endsTurn: Bool,
        isLastTurn: Bool,
        modelName: String? = nil,
        usage: PiUsage? = nil,
        turnDuration: TimeInterval? = nil,
        modifiedFiles: [FileChange] = [],
        turnPrompt: String? = nil
    ) {
        self.text = text
        self.entryID = entryID
        self.hoverID = hoverID
        self.timestamp = timestamp
        self.endsTurn = endsTurn
        self.isLastTurn = isLastTurn
        self.modelName = modelName
        self.usage = usage
        self.turnDuration = turnDuration
        self.modifiedFiles = modifiedFiles
        self.turnPrompt = turnPrompt
    }
}
