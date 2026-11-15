import Foundation

/// One entry in the AI tab's transcript. The id is stable while the content grows (streamed text), so two equal
/// entries never collide.
public struct ChatItem: Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        case user(String)
        case assistant(String)
        /// A command the agent ran and what it returned; a nil outcome means it hasn't finished.
        case command(String, CommandOutcome?)
        case notice(String)
    }

    public let id = UUID()
    public var kind: Kind

    public init(_ kind: Kind) {
        self.kind = kind
    }
}

extension [ChatItem] {
    /// Adds what `update` shows in the transcript: consecutive text deltas grow one assistant entry. The approval card
    /// and `.finished` are the caller's.
    public mutating func apply(_ update: AgentUpdate) {
        switch update {
        case .assistantText(let text):
            if case .assistant(let sofar)? = last?.kind {
                self[endIndex - 1].kind = .assistant(sofar + text)
            } else {
                append(ChatItem(.assistant(text)))
            }
        case .ran(let command, let outcome): append(ChatItem(.command(command, outcome)))
        case .rejected(let reason): append(ChatItem(.notice("Command refused: \(reason)")))
        case .error(let message): append(ChatItem(.notice(message)))
        case .awaitingApproval, .finished: break
        }
    }
}
