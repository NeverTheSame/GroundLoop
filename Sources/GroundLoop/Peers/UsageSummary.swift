import Foundation

/// A Monday-to-Monday week in UTC.
public struct PeerWeek: Sendable, Hashable {
    public let start: Date
    public let end: Date

    private static let length: TimeInterval = 7 * 24 * 3600

    public init(containing date: Date) {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        start = calendar.dateInterval(of: .weekOfYear, for: date)!.start
        end = start.addingTimeInterval(Self.length)
    }

    public var previous: PeerWeek { PeerWeek(containing: start.addingTimeInterval(-1)) }

    public func contains(_ date: Date) -> Bool { date >= start && date < end }

    /// The first and last day of the week, e.g. "Mon 21 Dec 2026 – Sun 27 Dec 2026 (UTC)".
    public var label: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE d MMM yyyy"
        return "\(formatter.string(from: start)) – \(formatter.string(from: end.addingTimeInterval(-1))) (UTC)"
    }
}

/// What the user has agreed to share with a group. Nothing by default.
public struct ShareConsent: Sendable, Hashable {
    public var weeklyTotals: Bool
    public var status: Bool

    public init(weeklyTotals: Bool = false, status: Bool = false) {
        self.weeklyTotals = weeklyTotals
        self.status = status
    }

    public var sharesNothing: Bool { !weeklyTotals && !status }
}

/// The exact data a future sync would send. Shown to the user; never sent.
public enum SharePreview {
    private struct Payload: Encodable {
        let alias: String
        let inputTokens: Int?
        let outputTokens: Int?
        let status: String?
    }

    public static func json(consent: ShareConsent, alias: String,
                            row: LeaderboardRow?, status: String?) -> String? {
        let inputTokens = consent.weeklyTotals ? row?.inputTokens : nil
        let outputTokens = consent.weeklyTotals ? row?.outputTokens : nil
        let sharedStatus = consent.status ? status : nil
        // An alias on its own says nothing, so there is nothing to send.
        guard inputTokens != nil || outputTokens != nil || sharedStatus != nil else { return nil }
        let payload = Payload(
            alias: alias,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            status: sharedStatus
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(payload) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Why something the user agreed to share is missing from the preview.
    public static func unavailable(consent: ShareConsent, row: LeaderboardRow?, status: String?,
                                   week: PeerWeek, now: Date) -> [String] {
        var reasons: [String] = []
        if consent.weeklyTotals, row?.totalTokens == nil {
            reasons.append("Token totals: GroundLoop can't count your tokens yet.")
        }
        if consent.status, status == nil {
            reasons.append(week.contains(now)
                ? "Quota status: no reading for this provider yet."
                : "Quota status: only known for the current week.")
        }
        return reasons
    }
}

/// Your own quota status. Only the live week has one: there's no status
/// history, so a past week is unknown (nil).
public enum PeerStatus {
    public static func coarse(usedPercents: [Double], week: PeerWeek, now: Date) -> String? {
        guard week.contains(now), let highest = usedPercents.max() else { return nil }
        return highest >= 80 ? "Near limit" : "OK"
    }
}
