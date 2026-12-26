import Foundation
import Testing
@testable import GroundLoop

@Test func glmSeparatesWeeklyTokenQuotaFromSession() throws {
    let data = Data("""
    {"data":{"limits":[
        {"type":"TOKENS_LIMIT","unit":6,"number":1,"percentage":21,"nextResetTime":1800000000000},
        {"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":2,"nextResetTime":1799820000000}
    ]}}
    """.utf8)
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let rows = GLMClient().parseQuota(json)
    #expect(rows.map(\.label) == ["Session", "Weekly"])
    #expect(rows.map(\.usedPercent) == [2, 21])
    #expect(rows.map { $0.period?.durationMs } == [18_000_000, 604_800_000])
    #expect(rows.last?.windowStart() == Date(timeIntervalSince1970: 1_799_395_200))
}

@Test func glmHandlesAlternateAndLegacyWindows() {
    let limits: [[String: Any]] = [
        ["type": "TOKENS_LIMIT", "unit": 1, "number": 7, "percentage": 15.0],
        ["type": "TOKENS_LIMIT", "percentage": 2.0],
        ["type": "TOKENS_LIMIT", "unit": 99, "number": 1, "percentage": 23.0],
        ["type": "TIME_LIMIT", "percentage": 3.0]
    ]
    let rows = GLMClient().parseQuota(["data": ["limits": limits]])
    #expect(rows.map(\.label) == ["Session", "Weekly", "Tokens", "MCP"])
    #expect(rows.map { $0.period?.durationMs } == [18_000_000, 604_800_000, nil, 2_592_000_000])
}
