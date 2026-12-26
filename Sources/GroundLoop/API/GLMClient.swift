import Foundation

/// Z.AI GLM Coding Plan usage API client.
///
/// Endpoints (derived from the official zai-coding-plugins source):
///   - quota/limit  → 5-hour and weekly token usage %, monthly MCP usage
///   - model-usage  → per-model call breakdown (with time range)
///   - tool-usage   → MCP tool call breakdown (with time range)
public struct GLMClient: UsageClient {
    public let service = LLMService.glm

    private static let zaiBase = "https://api.z.ai"
    private static let zhipuBase = "https://open.bigmodel.cn"

    public var settingURL: URL? = URL(string: "https://z.ai/manage-apikey/subscription")

    public init() {}

    public func fetchUsage(account: LLMAccount) async throws -> UsageData {
        guard let token = account.primaryToken else {
            throw UsageClientError.noToken
        }

        let baseURL = resolveBaseURL(for: account)

        let quotaData = try await fetchQuotaLimit(baseURL: baseURL, token: token.accessToken)
        let metrics = parseQuota(quotaData)

        let plan = parsePlan(quotaData)

        return UsageData(account: account, plan: plan, metrics: metrics, settingURL: settingURL)
    }

    // MARK: - API Calls

    private func fetchQuotaLimit(baseURL: String, token: String) async throws -> [String: Any] {
        guard let url = URL(string: "\(baseURL)/api/monitor/usage/quota/limit") else {
            throw UsageClientError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(token, forHTTPHeaderField: "Authorization")
        request.setValue("en-US,en", forHTTPHeaderField: "Accept-Language")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw UsageClientError.invalidResponse
        }

        if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
            throw UsageClientError.tokenExpired
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            throw UsageClientError.httpError(httpResponse.statusCode)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UsageClientError.invalidResponse
        }

        return json
    }

    // MARK: - Parsing

    func parseQuota(_ json: [String: Any]) -> [UsageMetric] {
        guard let payload = json["data"] as? [String: Any],
              let limits = payload["limits"] as? [[String: Any]] else {
            return []
        }

        var metrics: [UsageMetric] = []

        for limit in limits {
            guard let type = limit["type"] as? String,
                  let percentage = limit["percentage"] as? Double else {
                continue
            }

            let resetsAt = parseResetTime(limit["nextResetTime"])

            switch type {
            case "TOKENS_LIMIT":
                let window = Self.tokenWindow(limit)
                let usedTokens = limit["currentValue"] as? Int
                let tokenCap = limit["usage"] as? Int
                let format: UsageFormat
                if let used = usedTokens, let cap = tokenCap, cap > 0 {
                    format = .count(used: used, limit: cap, suffix: "tokens")
                } else {
                    format = .percent
                }
                metrics.append(UsageMetric(
                    label: window.label,
                    usedPercent: percentage,
                    format: format,
                    period: UsagePeriod(
                        label: window.period,
                        resetsAt: resetsAt,
                        durationMs: window.durationMs
                    )
                ))

            case "TIME_LIMIT":
                let currentValue = limit["currentValue"] as? Int
                let total = limit["usage"] as? Int
                let format: UsageFormat
                if let used = currentValue, let cap = total, cap > 0 {
                    format = .count(used: used, limit: cap, suffix: "calls")
                } else {
                    format = .percent
                }

                metrics.append(UsageMetric(
                    label: "MCP",
                    usedPercent: percentage,
                    format: format,
                    period: UsagePeriod(
                        label: "Monthly",
                        resetsAt: resetsAt,
                        durationMs: 30 * 24 * 60 * 60 * 1000
                    )
                ))

            case "WEEKLY_LIMIT":
                metrics.append(UsageMetric(
                    label: "Weekly",
                    usedPercent: percentage,
                    format: .percent,
                    period: UsagePeriod(
                        label: "7 days",
                        resetsAt: resetsAt,
                        durationMs: 7 * 24 * 60 * 60 * 1000
                    )
                ))

            default:
                metrics.append(UsageMetric(
                    label: type,
                    usedPercent: percentage,
                    format: .percent,
                    period: nil
                ))
            }
        }

        // The API returns `limits` in whatever order it feels like, which
        // puts "Session" (the metric users actually watch) behind longer,
        // less urgent quotas like the monthly MCP call budget. Claude and
        // Codex always report Session first; match that here too.
        let session = metrics.filter { $0.label == "Session" }
        let rest = metrics.filter { $0.label != "Session" }
        return session + rest
    }

    // Z.AI can return both quotas as TOKENS_LIMIT. Only legacy responses
    // without a unit default to hours. Unknown units can't support projections.
    private static func tokenWindow(_ limit: [String: Any]) -> (label: String, period: String, durationMs: Int?) {
        let unknown: (String, String, Int?) = ("Tokens", "Unknown", nil)
        let legacy = limit["unit"] == nil
        let unit = limit["unit"] as? Int ?? (legacy ? 3 : -1)
        let count = limit["number"] as? Int ?? (legacy ? 5 : 0)
        guard count > 0 else { return unknown }

        let minutes: Int
        switch unit {
        case 1: minutes = 1_440
        case 3: minutes = 60
        case 5: minutes = 1
        case 6: minutes = 10_080
        default: return unknown
        }

        let (ms, overflow) = count.multipliedReportingOverflow(by: minutes * 60_000)
        guard !overflow else { return unknown }
        switch ms {
        case 18_000_000: return ("Session", "5 hours", ms)
        case 604_800_000: return ("Weekly", "7 days", ms)
        case 86_400_000: return ("Daily", "1 day", ms)
        default:
            let duration = ms.isMultiple(of: 3_600_000) ? "\(ms / 3_600_000)h" : "\(ms / 60_000)m"
            return ("Tokens (\(duration))", duration, ms)
        }
    }

    private func parsePlan(_ json: [String: Any]) -> PlanInfo? {
        guard let payload = json["data"] as? [String: Any] else { return nil }

        if let level = payload["level"] as? String {
            return PlanInfo(name: "GLM \(level.capitalized)")
        }
        if let planName = payload["planName"] as? String {
            return PlanInfo(name: "GLM \(planName)")
        }
        return PlanInfo(name: "GLM Coding Plan")
    }

    private func parseResetTime(_ value: Any?) -> Date? {
        guard let ms = value as? Double else { return nil }
        return Date(timeIntervalSince1970: ms / 1000)
    }

    // MARK: - Helpers

    /// The account label set during discovery tells us which platform to target.
    private func resolveBaseURL(for account: LLMAccount) -> String {
        switch account.label.lowercased() {
        case "zhipu":
            return Self.zhipuBase
        default:
            return Self.zaiBase
        }
    }
}
