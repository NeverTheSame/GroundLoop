import Foundation

public enum QuotaLevel: String, Codable, Sendable {
    case ok
    case nearLimit = "near_limit"
    case atLimit = "at_limit"

    public init(usedPercent: Double) {
        self = usedPercent >= 100 ? .atLimit : usedPercent >= 80 ? .nearLimit : .ok
    }

    public var displayName: String {
        switch self {
        case .ok: "OK"
        case .nearLimit: "Near limit"
        case .atLimit: "At limit"
        }
    }
}

public enum QuotaFreshness: Sendable {
    case current, stale, expired
}

/// One quota window as observed by its owner. `percent` is nil when only the level was shared.
public struct QuotaReading: Codable, Sendable, Equatable {
    public static let staleAfter: TimeInterval = 15 * 60
    public static let hideAfter: TimeInterval = 60 * 60

    public let provider: LLMService
    public let window: QuotaWindow
    public let level: QuotaLevel
    public let percent: Int?
    public let resetsAt: Date?
    public let observedAt: Date

    public init(provider: LLMService, window: QuotaWindow, level: QuotaLevel, percent: Int?,
                resetsAt: Date?, observedAt: Date) {
        self.provider = provider
        self.window = window
        self.level = level
        self.percent = percent
        self.resetsAt = resetsAt
        self.observedAt = observedAt
    }

    /// Readings dated more than five minutes ahead are treated as invalid.
    public func freshness(now: Date) -> QuotaFreshness {
        let age = now.timeIntervalSince(observedAt)
        if age < -300 || age >= Self.hideAfter { return .expired }
        if let resetsAt, resetsAt <= now { return .expired }
        return age >= Self.staleAfter ? .stale : .current
    }
}

/// A reading of one of this Mac's accounts. The account label never leaves the Mac.
public struct LocalQuotaRow: Identifiable, Sendable {
    public let accountID: UUID
    public let accountLabel: String
    public let identity: String?
    public let reading: QuotaReading
    public var id: String { "\(accountID.uuidString)-\(reading.window.rawValue)" }
}

public enum QuotaStatus {
    public static let providers: [LLMService] = [.codex, .claude]

    public static func rows(usage: [UsageData], now: Date) -> [LocalQuotaRow] {
        usage.filter { providers.contains($0.account.service) }.flatMap { data in
            data.metrics.compactMap { metric -> LocalQuotaRow? in
                guard let window = metric.window else { return nil }
                let reading = QuotaReading(
                    provider: data.account.service, window: window,
                    level: QuotaLevel(usedPercent: metric.usedPercent),
                    percent: Int(metric.usedPercent.rounded()),
                    resetsAt: metric.period?.resetsAt, observedAt: data.fetchedAt)
                guard reading.freshness(now: now) != .expired else { return nil }
                return LocalQuotaRow(accountID: data.account.id, accountLabel: data.account.label,
                                     identity: data.account.identityMark, reading: reading)
            }
        }
    }

    /// The Friends button indicator: some friend has a current shared reading that is
    /// not at its limit. It implies no transfer of quota.
    public static func friendHasQuotaLeft(_ friends: [[QuotaReading]], enabled: Bool, now: Date) -> Bool {
        enabled && friends.joined().contains { $0.freshness(now: now) == .current && $0.level != .atLimit }
    }
}
