import Foundation

/// A snapshot of OmniRoute's per-key USD caps. These are independent of plan quotas.
public struct OmniBudget: Decodable, Sendable {
    let enabled: Bool
    let dailyLimitUsd, weeklyLimitUsd: Decimal?
    let dailySpentUsd, weeklySpentUsd: Decimal
    let dailyResetAtIso, weeklyResetAtIso: String?
    let dailyExceeded, weeklyExceeded: Bool
    let dailyHasUnpricedUsage, weeklyHasUnpricedUsage: Bool?

    public struct Snapshot: Decodable, Sendable {
        public let allowed: Bool
        public let personal: OmniBudget?
    }

    public struct Choice: Sendable {
        public let name: String
        public let available: Decimal
        public let reset: Date
    }

    public static func choose(_ snapshots: [String: Snapshot], now: Date,
                              reserve: Decimal, request: Decimal) -> Choice? {
        guard reserve >= 0, request > 0 else { return nil }
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var choices = [Choice]()
        for (name, snapshot) in snapshots {
            guard snapshot.allowed, let b = snapshot.personal, b.enabled,
                  !b.dailyExceeded, !b.weeklyExceeded,
                  b.dailyHasUnpricedUsage != true, b.weeklyHasUnpricedUsage != true else { continue }
            let windows = [(b.dailyLimitUsd, b.dailySpentUsd, b.dailyResetAtIso),
                           (b.weeklyLimitUsd, b.weeklySpentUsd, b.weeklyResetAtIso)]
            var limits = [(Decimal, Date)]()
            for (limit, spent, timestamp) in windows {
                guard let limit else { continue }
                guard let timestamp, let reset = fractional.date(from: timestamp) ?? iso.date(from: timestamp),
                      reset > now, spent >= 0, limit - spent >= reserve + request else {
                    limits.removeAll()
                    break
                }
                limits.append((limit - spent - reserve, reset))
            }
            guard let reset = limits.map(\.1).min(), reset.timeIntervalSince(now) <= 48 * 3600,
                  let available = limits.map(\.0).min() else { continue }
            choices.append(Choice(name: name, available: available, reset: reset))
        }
        return choices.min {
            if $0.reset != $1.reset { return $0.reset < $1.reset }
            if $0.available != $1.available { return $0.available > $1.available }
            return $0.name < $1.name
        }
    }
}
