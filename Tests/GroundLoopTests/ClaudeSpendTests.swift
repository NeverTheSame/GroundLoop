import Foundation
import Testing
@testable import GroundLoop

private func claudeMetrics(_ text: String) throws -> [UsageMetric] {
    let json = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    let account = LLMAccount(service: .claude, label: "Default")
    return ClaudeClient().parseUsage(json: json, account: account).metrics
}

@Test func enterpriseSpendLimitIsShownInDollars() throws {
    let metrics = try claudeMetrics("""
    {"five_hour":null,"seven_day":null,"limits":[],"extra_usage":{"is_enabled":true,
     "monthly_limit":25000,"used_credits":8449.0,"utilization":33.796,"currency":"USD","decimal_places":2}}
    """)
    let metric = try #require(metrics.first)
    #expect(metrics.count == 1)
    #expect(metric.label == "Monthly spend")
    #expect(abs(metric.usedPercent - 33.796) < 0.001)
    guard case .dollars(let used, let limit) = metric.format else {
        Issue.record("expected dollars")
        return
    }
    #expect(used == 84.49)
    #expect(limit == 250)
}

@Test(arguments: [
    #"{"is_enabled":false,"monthly_limit":25000,"used_credits":0}"#,
    #"{"is_enabled":true,"monthly_limit":null,"used_credits":10}"#,
    #"{"is_enabled":true,"monthly_limit":0,"used_credits":0}"#,
    "null",
])
func noSpendRowWithoutAnEnabledLimit(extra: String) throws {
    #expect(try claudeMetrics(#"{"extra_usage":\#(extra)}"#).isEmpty)
}
