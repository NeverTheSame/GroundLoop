import Testing
@testable import GroundLoop
import Foundation

private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
// Saturday 26 December 2026.
private let now = date("2026-12-26T12:00:00Z")
private let week = PeerWeek(containing: now)

private func event(_ member: String, _ input: Int, _ output: Int, model: String = "m1",
                   provider: LLMService = .codex, at: Date = now, id: String = UUID().uuidString) -> UsageEvent {
    UsageEvent(id: id, memberID: member, provider: provider, model: model,
               inputTokens: input, outputTokens: output, occurredAt: at)
}

private func member(_ id: String, shares: Bool = true, updated: Date? = now) -> PeerMember {
    PeerMember(id: id, alias: id, sharesTotals: shares, updatedAt: updated)
}

private func board(_ members: [PeerMember], _ events: [UsageEvent], model: String? = "m1") -> [LeaderboardRow] {
    Leaderboard.rows(members: members, events: events, week: week,
                     provider: .codex, model: model, now: now)
}

@Test func peerWeekStartsMondayUTC() {
    #expect(week.start == date("2026-12-21T00:00:00Z"))
    #expect(week.end == date("2026-12-28T00:00:00Z"))
    #expect(week.contains(date("2026-12-21T00:00:00Z")))
    #expect(!week.contains(date("2026-12-28T00:00:00Z")))
    #expect(PeerWeek(containing: date("2026-12-27T23:59:59Z")).start == week.start)
    #expect(week.previous.start == date("2026-12-14T00:00:00Z"))
}

@Test func ranksByInputPlusOutputAndLeavesPrivateUnranked() {
    let rows = board(
        [member("You"), member("Sam", shares: false), member("Jules")],
        [event("You", 70_000, 20_000), event("Jules", 100_000, 20_000), event("Sam", 999_999, 1)]
    )
    #expect(rows.map(\.member.id) == ["Jules", "You", "Sam"])
    #expect(rows.map(\.rank) == [1, 2, nil])
    #expect(rows.map(\.totalTokens) == [120_000, 90_000, nil])
    #expect(rows[2].standing == .privateData)
    #expect(rows[2].inputTokens == nil)
}

@Test func tiesShareARank() {
    let rows = board([member("b"), member("a"), member("c")],
                     [event("a", 10, 0), event("b", 5, 5), event("c", 1, 0)])
    #expect(rows.map(\.member.id) == ["a", "b", "c"])
    #expect(rows.map(\.rank) == [1, 1, 3])
}

@Test func missingDataStaysUnknownNotZero() {
    let rows = board([member("You")], [])
    #expect(rows[0].totalTokens == nil)
    #expect(rows[0].rank == nil)
    #expect(rows[0].standing == .noData)
}

@Test func staleUploadsAreExcludedFromLiveRank() {
    let rows = board(
        [member("old", updated: now.addingTimeInterval(-25 * 3600)), member("new")],
        [event("old", 500, 0), event("new", 1, 0)]
    )
    #expect(rows.map(\.member.id) == ["new", "old"])
    #expect(rows[1].rank == nil)
    #expect(rows[1].standing == .stale)
}

@Test func finishedWeekIgnoresStaleness() {
    let last = week.previous
    let rows = Leaderboard.rows(
        members: [member("a", updated: last.end)],
        events: [event("a", 3, 4, at: last.start)],
        week: last, provider: .codex, model: "m1", now: now
    )
    #expect(rows[0].rank == 1)
}

@Test func filtersByProviderModelAndWeekAndDeduplicates() {
    let rows = board([member("a")], [
        event("a", 10, 1, id: "x"),
        event("a", 10, 1, id: "x"),
        event("a", 100, 0, model: "m2"),
        event("a", 100, 0, provider: .claude),
        event("a", 100, 0, at: week.start.addingTimeInterval(-1)),
    ])
    #expect(rows[0].totalTokens == 11)
}

@Test func allModelTotalsAreNotRanked() {
    let rows = board([member("a")], [event("a", 10, 0), event("a", 5, 0, model: "m2")], model: nil)
    #expect(rows[0].totalTokens == 15)
    #expect(rows[0].rank == nil)
}

@Test func sharePreviewDefaultsToSharingNothing() {
    #expect(SharePreview.json(consent: ShareConsent(), alias: "me", row: nil, status: "OK") == nil)
}

@Test func sharePreviewContainsOnlyConsentedFields() throws {
    let row = board([member("You")], [event("You", 7, 2)])[0]
    let statusOnly = try #require(SharePreview.json(
        consent: ShareConsent(status: true), alias: "me", row: row, status: "OK"))
    #expect(statusOnly.contains("\"status\""))
    #expect(!statusOnly.contains("Tokens"))
    let totals = try #require(SharePreview.json(
        consent: ShareConsent(weeklyTotals: true), alias: "me", row: row, status: "OK"))
    #expect(totals.contains("\"inputTokens\" : 7"))
    #expect(!totals.contains("\"status\""))
}

@Test func pastWeekHasNoLiveStatus() {
    #expect(PeerStatus.coarse(usedPercents: [90, 10], week: week, now: now) == "Near limit")
    #expect(PeerStatus.coarse(usedPercents: [10], week: week, now: now) == "OK")
    #expect(PeerStatus.coarse(usedPercents: [90], week: week.previous, now: now) == nil)
    #expect(PeerStatus.coarse(usedPercents: [], week: week, now: now) == nil)
}

@Test func advancingTheClockRollsTheWeekOver() {
    let nextMonday = date("2026-12-28T00:00:00Z")
    #expect(PeerWeek(containing: nextMonday).previous == week)
}

@Test func weekLabelShowsMondayToSundayInUTC() {
    #expect(week.label == "Mon 21 Dec 2026 – Sun 27 Dec 2026 (UTC)")
    #expect(week.previous.label == "Mon 14 Dec 2026 – Sun 20 Dec 2026 (UTC)")
    #expect(PeerWeek(containing: date("2026-12-31T12:00:00Z")).label
            == "Mon 28 Dec 2026 – Sun 3 Jan 2027 (UTC)")
}

@Test func previewNeverContainsOnlyTheAlias() {
    let noData = board([member("You")], [])[0]
    for consent in [ShareConsent(weeklyTotals: true), ShareConsent(status: true),
                    ShareConsent(weeklyTotals: true, status: true)] {
        #expect(SharePreview.json(consent: consent, alias: "me", row: noData, status: nil) == nil)
    }
}

@Test func previewExplainsUnavailableFields() {
    let noData = board([member("You")], [])[0]
    let both = ShareConsent(weeklyTotals: true, status: true)
    func reasons(_ consent: ShareConsent, status: String?, week: PeerWeek) -> [String] {
        SharePreview.unavailable(consent: consent, row: noData, status: status, week: week, now: now)
    }
    #expect(reasons(ShareConsent(), status: nil, week: week).isEmpty)
    #expect(reasons(both, status: "OK", week: week)
            == ["Token totals: GroundLoop can't count your tokens yet."])
    #expect(reasons(ShareConsent(status: true), status: nil, week: week)
            == ["Quota status: no reading for this provider yet."])
    #expect(reasons(ShareConsent(status: true), status: nil, week: week.previous)
            == ["Quota status: only known for the current week."])
    let full = board([member("You")], [event("You", 7, 2)])[0]
    #expect(SharePreview.unavailable(consent: ShareConsent(weeklyTotals: true), row: full,
                                     status: nil, week: week, now: now).isEmpty)
}
