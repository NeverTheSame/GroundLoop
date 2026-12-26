import Foundation

public struct LeaderboardRow: Sendable, Hashable, Identifiable {
    public enum Standing: Sendable, Hashable {
        case current, stale, privateData, noData
    }

    public let member: PeerMember
    public internal(set) var rank: Int?
    /// nil means unknown or private, never zero.
    public let inputTokens: Int?
    public let outputTokens: Int?
    public let standing: Standing

    public var id: String { member.id }

    public var totalTokens: Int? {
        guard let inputTokens, let outputTokens else { return nil }
        return inputTokens + outputTokens
    }
}

public enum Leaderboard {
    public static let staleAfter: TimeInterval = 24 * 3600

    /// Ranks members by input plus output tokens in one week. Ties share a
    /// rank. Totals across all models (`model == nil`) are descriptive only
    /// and get no rank.
    public static func rows(members: [PeerMember], events: [UsageEvent], week: PeerWeek,
                            provider: LLMService, model: String?, now: Date) -> [LeaderboardRow] {
        var seen = Set<String>()
        let scoped = events.filter {
            $0.provider == provider
                && (model == nil || $0.model == model)
                && week.contains($0.occurredAt)
                && seen.insert("\($0.memberID)|\($0.id)").inserted
        }
        let byMember = Dictionary(grouping: scoped, by: \.memberID)
        let isLive = week.contains(now)

        var rows = members.map { member -> LeaderboardRow in
            guard member.sharesTotals else {
                return LeaderboardRow(member: member, rank: nil, inputTokens: nil,
                                      outputTokens: nil, standing: .privateData)
            }
            guard let own = byMember[member.id] else {
                return LeaderboardRow(member: member, rank: nil, inputTokens: nil,
                                      outputTokens: nil, standing: .noData)
            }
            let stale = isLive && now.timeIntervalSince(member.updatedAt ?? .distantPast) > staleAfter
            return LeaderboardRow(
                member: member, rank: nil,
                inputTokens: own.reduce(0) { $0 + $1.inputTokens },
                outputTokens: own.reduce(0) { $0 + $1.outputTokens },
                standing: stale ? .stale : .current
            )
        }

        // Current rows first by total, then everyone else by alias.
        rows.sort { a, b in
            let left = a.standing == .current ? a.totalTokens ?? 0 : -1
            let right = b.standing == .current ? b.totalTokens ?? 0 : -1
            return left != right ? left > right : a.member.alias < b.member.alias
        }

        guard model != nil else { return rows }
        for index in rows.indices where rows[index].standing == .current {
            if index > 0, rows[index - 1].totalTokens == rows[index].totalTokens {
                rows[index].rank = rows[index - 1].rank
            } else {
                rows[index].rank = index + 1
            }
        }
        return rows
    }
}
