import Foundation
import Testing
@testable import GroundLoop

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func snapshot(hours: Int, spent: Int = 1, weekly: Int = 5,
                      unpriced: Bool = false, allowed: Bool = true) throws -> OmniBudget.Snapshot {
    let reset = start.addingTimeInterval(Double(hours) * 3600).ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true)) + "Z"
    let json = """
    {"allowed":\(allowed),"personal":{"enabled":true,"dailyLimitUsd":10,"dailySpentUsd":\(spent),
    "weeklyLimitUsd":\(weekly),"weeklySpentUsd":2,"dailyExceeded":false,"weeklyExceeded":false,
    "dailyResetAtIso":"\(reset)","weeklyResetAtIso":"2027-01-20T08:00:00Z",
    "dailyHasUnpricedUsage":\(unpriced),"weeklyHasUnpricedUsage":false}}
    """
    return try JSONDecoder().decode(OmniBudget.Snapshot.self, from: Data(json.utf8))
}

@Test func omniPicksEarliestResetAndProtectsBothWindows() throws {
    let options = try ["later": snapshot(hours: 35), "first": snapshot(hours: 12),
                       "empty": snapshot(hours: 2, weekly: 4), "low": snapshot(hours: 1, spent: 8)]
    let choice = OmniBudget.choose(options, now: start, reserve: 2, request: 1)
    #expect(choice?.name == "first")
    #expect(choice?.available == 1)
}

@Test func omniRejectsStaleUnpricedAndRefusedKeys() throws {
    let options = try ["stale": snapshot(hours: 0), "late": snapshot(hours: 49),
                       "unknown": snapshot(hours: 2, unpriced: true), "denied": snapshot(hours: 1, allowed: false)]
    #expect(OmniBudget.choose(options, now: start, reserve: 0, request: 1) == nil)
}

@Test func omniBoundaryAndTieBreak() throws {
    let options = try ["B": snapshot(hours: 48), "A": snapshot(hours: 48)]
    #expect(OmniBudget.choose(options, now: start, reserve: 0, request: 3)?.name == "A")
    #expect(OmniBudget.choose(options, now: start, reserve: 0, request: 3.01) == nil)
}
