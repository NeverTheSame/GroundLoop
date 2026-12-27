import Foundation
import Testing
@testable import GroundLoop

private let now = Date(timeIntervalSince1970: 1_798_300_000)

private func usage(_ service: LLMService, _ metrics: [UsageMetric], age: TimeInterval = 0) -> UsageData {
    UsageData(account: LLMAccount(service: service, label: "Work"), metrics: metrics,
              fetchedAt: now.addingTimeInterval(-age))
}

private func metric(_ window: QuotaWindow?, _ percent: Double, resets: TimeInterval? = nil) -> UsageMetric {
    UsageMetric(label: window?.displayName ?? "Credits", usedPercent: percent, format: .percent,
                period: resets.map { UsagePeriod(label: "p", resetsAt: now.addingTimeInterval($0)) },
                window: window)
}

private func reading(_ window: QuotaWindow, _ level: QuotaLevel, age: TimeInterval = 0,
                     provider: LLMService = .codex, resets: TimeInterval? = nil) -> QuotaReading {
    QuotaReading(provider: provider, window: window, level: level, percent: nil,
                 resetsAt: resets.map(now.addingTimeInterval), observedAt: now.addingTimeInterval(-age))
}

@Test func oneRowPerKnownWindowWithFetchTime() {
    let rows = QuotaStatus.rows(usage: [
        usage(.codex, [metric(.session, 81, resets: 600), metric(.weekly, 43), metric(nil, 99)], age: 60),
        usage(.claude, [metric(.monthlySpend, 33.8)]),
        usage(.glm, [metric(.session, 5)]),
    ], now: now)
    #expect(rows.map(\.reading.window) == [.session, .weekly, .monthlySpend])
    #expect(rows.map(\.reading.percent) == [81, 43, 34])
    #expect(rows.map(\.reading.level) == [.nearLimit, .ok, .ok])
    #expect(rows[0].reading.observedAt == now.addingTimeInterval(-60))
    #expect(rows[1].reading.resetsAt == nil)
}

@Test func missingDataGivesNoRowNotZero() {
    #expect(QuotaStatus.rows(usage: [usage(.claude, [])], now: now).isEmpty)
}

@Test func separateAccountsAreNotCombinedAndOverLimitIsAtLimit() {
    let rows = QuotaStatus.rows(usage: [usage(.claude, [metric(.monthlySpend, 130)]),
                                        usage(.claude, [metric(.monthlySpend, 10)])], now: now)
    #expect(rows.map(\.reading.level) == [.atLimit, .ok])
    #expect(Set(rows.map(\.accountID)).count == 2)
}

@Test func expiredWindowsAndOldReadingsAreHidden() {
    #expect(QuotaStatus.rows(usage: [usage(.codex, [metric(.session, 5, resets: -1)])], now: now).isEmpty)
    #expect(QuotaStatus.rows(usage: [usage(.codex, [metric(.session, 5)], age: 3600)], now: now).isEmpty)
}

@Test func freshnessThresholds() {
    #expect(reading(.session, .ok, age: 899).freshness(now: now) == .current)
    #expect(reading(.session, .ok, age: 900).freshness(now: now) == .stale)
    #expect(reading(.session, .ok, age: 3599).freshness(now: now) == .stale)
    #expect(reading(.session, .ok, age: 3600).freshness(now: now) == .expired)
    #expect(reading(.session, .ok, resets: 0).freshness(now: now) == .expired)
    #expect(reading(.session, .ok, age: -301).freshness(now: now) == .expired)
}

@Test func indicatorNeedsACurrentSharedReadingWithQuotaLeft() {
    func shows(_ friends: [[QuotaReading]], enabled: Bool = true) -> Bool {
        QuotaStatus.friendHasQuotaLeft(friends, enabled: enabled, now: now)
    }
    #expect(shows([[reading(.session, .ok)]]))
    #expect(shows([[reading(.session, .nearLimit)]]))
    #expect(!shows([[reading(.session, .ok)]], enabled: false))
    #expect(!shows([]))
    #expect(!shows([[]]))
    #expect(!shows([[reading(.session, .ok, age: 900)]]))
    #expect(!shows([[reading(.session, .atLimit)]]))
    // One current reading below its limit is enough.
    #expect(shows([[reading(.session, .ok), reading(.weekly, .atLimit)]]))
    #expect(shows([[reading(.weekly, .atLimit), reading(.monthlySpend, .ok, provider: .claude)]]))
}
