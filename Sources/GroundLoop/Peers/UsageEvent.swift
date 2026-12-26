import Foundation

/// Token usage for one request. Local only: nothing in `Peers` does networking.
public struct UsageEvent: Sendable, Hashable {
    /// Stable request ID, used to drop repeated imports.
    public let id: String
    public let memberID: String
    public let provider: LLMService
    public let model: String
    public let inputTokens: Int
    public let outputTokens: Int
    public let occurredAt: Date

    public init(id: String, memberID: String, provider: LLMService, model: String,
                inputTokens: Int, outputTokens: Int, occurredAt: Date) {
        self.id = id
        self.memberID = memberID
        self.provider = provider
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.occurredAt = occurredAt
    }
}

public struct PeerMember: Sendable, Hashable, Identifiable {
    public let id: String
    public let alias: String
    public let sharesTotals: Bool
    public let updatedAt: Date?

    public init(id: String, alias: String, sharesTotals: Bool, updatedAt: Date?) {
        self.id = id
        self.alias = alias
        self.sharesTotals = sharesTotals
        self.updatedAt = updatedAt
    }
}
