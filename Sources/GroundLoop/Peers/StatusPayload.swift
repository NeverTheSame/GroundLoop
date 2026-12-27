import CryptoKit
import Foundation

public enum ShareMode: String, Codable, Sendable {
    case status // OK / Near limit / At limit only
    case exact  // rounded percentage and known reset
}

public struct AccountShare: Codable, Sendable, Equatable {
    public var accountID: UUID
    public var windows: Set<QuotaWindow>
    /// The sign-in that was chosen; a different one needs a new choice.
    public var identity: String?
    public init(accountID: UUID, windows: Set<QuotaWindow>, identity: String? = nil) {
        self.identity = identity
        self.accountID = accountID
        self.windows = windows
    }
}

/// What one friend is allowed to receive. Nothing is selected by default, and
/// accounts added later are never included.
public struct ShareSelection: Codable, Sendable, Equatable {
    public var mode: ShareMode
    public var accounts: [LLMService: AccountShare]
    public var fiveMinuteRefresh: Bool

    public init(mode: ShareMode = .status, accounts: [LLMService: AccountShare] = [:],
                fiveMinuteRefresh: Bool = false) {
        self.mode = mode
        self.accounts = accounts
        self.fiveMinuteRefresh = fiveMinuteRefresh
    }

    public var isEmpty: Bool { accounts.values.allSatisfy { $0.windows.isEmpty } }

    /// Exactly what leaves the Mac for these local rows. Also drives the preview.
    public func readings(from rows: [LocalQuotaRow]) -> [QuotaReading] {
        rows.compactMap { row -> QuotaReading? in
            let reading = row.reading
            guard let share = accounts[reading.provider], share.accountID == row.accountID,
                  share.identity == row.identity,
                  share.windows.contains(reading.window) else { return nil }
            let exact = mode == .exact
            return QuotaReading(
                provider: reading.provider, window: reading.window, level: reading.level,
                percent: exact ? reading.percent.map { min(100, max(0, $0)) } : nil,
                resetsAt: exact ? reading.resetsAt.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded()) } : nil,
                observedAt: Date(timeIntervalSince1970: reading.observedAt.timeIntervalSince1970.rounded(.down)))
        }.sorted { ($0.provider.rawValue, $0.window.rawValue) < ($1.provider.rawValue, $1.window.rawValue) }
    }

    /// What an upload would carry now: an older reading keeps its own observation time.
    public func publishable(from rows: [LocalQuotaRow], now: Date) -> [QuotaReading] {
        readings(from: rows).filter { $0.freshness(now: now) != .expired }
    }

    /// Drops choices whose account was removed or now belongs to another provider.
    public func keeping(_ live: [LLMAccount]) -> ShareSelection {
        var next = self
        next.accounts = accounts.filter { service, share in
            live.contains { $0.id == share.accountID && $0.service == service && $0.identityMark == share.identity }
        }
        return next
    }
}

public enum RefreshPolicy {
    public static let fast = 5 * 60

    public static func needsStaleWarning(configured: Int) -> Bool { configured >= 15 * 60 }

    /// Interval for one account; every other account keeps the configured one.
    public static func interval(configured: Int, sharedWithFiveMinutes: Bool) -> Int {
        sharedWithFiveMinutes && configured > fast ? fast : configured
    }
}

/// Strict wire format: a fixed allowlist of keys inside AES-GCM.
enum StatusPayload {
    enum Invalid: Error { case payload }

    static func encode(_ readings: [QuotaReading]) throws -> Data {
        let items: [[String: Any]] = readings.map { reading in
            var item: [String: Any] = [
                "provider": reading.provider.rawValue, "window": reading.window.rawValue,
                "at": Int(reading.observedAt.timeIntervalSince1970),
            ]
            if let percent = reading.percent {
                item["mode"] = ShareMode.exact.rawValue
                item["percent"] = percent
                if let reset = reading.resetsAt { item["reset"] = Int(reset.timeIntervalSince1970) }
            } else {
                item["mode"] = ShareMode.status.rawValue
                item["level"] = reading.level.rawValue
            }
            return item
        }
        return try JSONSerialization.data(withJSONObject: ["v": 1, "items": items], options: [.sortedKeys])
    }

    static func decode(_ data: Data) throws -> [QuotaReading] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(root.keys) == ["v", "items"], root["v"] as? Int == 1,
              let items = root["items"] as? [[String: Any]], items.count <= 12 else { throw Invalid.payload }
        return try items.map { item in
            guard let provider = (item["provider"] as? String).flatMap(LLMService.init(rawValue:)),
                  QuotaStatus.providers.contains(provider),
                  let window = (item["window"] as? String).flatMap(QuotaWindow.init(rawValue:)),
                  let at = item["at"] as? Int,
                  let mode = (item["mode"] as? String).flatMap(ShareMode.init(rawValue:)) else { throw Invalid.payload }
            var keys: Set = ["provider", "window", "at", "mode"]
            let level: QuotaLevel
            var percent: Int?
            var reset: Date?
            switch mode {
            case .status:
                keys.insert("level")
                guard let value = (item["level"] as? String).flatMap(QuotaLevel.init(rawValue:))
                else { throw Invalid.payload }
                level = value
            case .exact:
                keys.insert("percent")
                guard let value = item["percent"] as? Int, (0...100).contains(value) else { throw Invalid.payload }
                percent = value
                level = QuotaLevel(usedPercent: Double(value))
                if item["reset"] != nil {
                    keys.insert("reset")
                    guard let seconds = item["reset"] as? Int else { throw Invalid.payload }
                    reset = Date(timeIntervalSince1970: TimeInterval(seconds))
                }
            }
            guard Set(item.keys) == keys else { throw Invalid.payload }
            return QuotaReading(provider: provider, window: window, level: level, percent: percent,
                                resetsAt: reset, observedAt: Date(timeIntervalSince1970: TimeInterval(at)))
        }
    }

    private static func context(_ channel: String, _ side: String, _ revision: Int) -> Data {
        Data("groundloop-status-v1|\(channel)|\(side)|\(revision)".utf8)
    }

    static func seal(_ readings: [QuotaReading], with secret: ChannelSecret, revision: Int) throws -> String {
        let box = try AES.GCM.seal(encode(readings), using: SymmetricKey(data: secret.sendKey),
                                   authenticating: context(secret.channel, secret.side, revision))
        guard let data = box.combined else { throw Invalid.payload }
        return data.base64EncodedString()
    }

    static func open(_ sealed: String, with secret: ChannelSecret, revision: Int) throws -> [QuotaReading] {
        guard let data = Data(base64Encoded: sealed) else { throw Invalid.payload }
        let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: data),
                                     using: SymmetricKey(data: secret.receiveKey),
                                     authenticating: context(secret.channel, secret.peerSide, revision))
        return try decode(clear)
    }
}
