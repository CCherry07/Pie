import Foundation

struct TranscriptResponseMetadata: Equatable {
    var text: String
    var entryID: String?
    var hoverID: String?
    var timestamp: Date?
    var endsTurn: Bool
    var isLastTurn: Bool
    var modelName: String? = nil
    var usage: PiUsage? = nil
    var turnDuration: TimeInterval? = nil
    /// Non-read file changes (created / modified / deleted) produced during this turn.
    var modifiedFiles: [FileChange] = []
    /// Cleaned single-line preview of the user prompt that triggered this turn.
    var turnPrompt: String? = nil
}
