import Foundation

extension QuotaParser {
    static func claude(_ data: JSON) -> [QuotaWindow] {
        let source = (data["rate_limits"] as? JSON) ?? data
        let fields: [(String, String, Double)] = [
            ("five_hour", "5-hour", 18000),
            ("seven_day", "Weekly", 604800),
            ("seven_day_opus", "Opus weekly", 604800),
            ("seven_day_sonnet", "Sonnet weekly", 604800),
        ]
        return fields.compactMap { key, title, period in
            guard let window = source[key] as? JSON else { return nil }
            let used = number(window["used_percentage"] ?? window["utilization"])
            return QuotaWindow(
                id: key,
                title: title,
                remaining: used.map { max(0, min(100, 100 - $0)) },
                reset: date(window["resets_at"]),
                period: period
            )
        }
    }
}

extension AdditionalParsers {
    static func claudeStatusLine(_ raw: JSON, capturedAt: Date? = nil, now: Date = Date()) throws -> Account {
        let windows = QuotaParser.claude(raw)
        let model = raw["model"] as? JSON
        let contextWindow = raw["context_window"] as? JSON
        let cost = raw["cost"] as? JSON
        let version = string(raw["version"])
        let hasRecognizedData = !windows.isEmpty || model != nil || contextWindow != nil
            || cost != nil || version != nil || raw["rate_limits"] != nil
            || raw["workspace"] != nil || raw["session_id"] != nil
        guard hasRecognizedData else {
            throw SubscriptionError.message("The Claude Code statusLine snapshot was empty or unrecognized.")
        }

        var account = SubscriptionClient.placeholder(.claude)
        account.plan = "Claude Code"
        account.windows = windows
        account.updatedAt = date(raw["captured_at"]) ?? capturedAt ?? now

        var facts: [UsageFact] = []
        if let modelName = string(model?["display_name"] ?? model?["id"]) {
            facts.append(UsageFact(label: "Model", value: modelName))
        }
        if let contextUsed = number(contextWindow?["used_percentage"]) {
            let clamped = max(0, min(100, contextUsed))
            facts.append(UsageFact(label: "Context used", value: "\(Int(clamped.rounded()))%"))
        }
        if let totalUSD = number(cost?["total_cost_usd"]), totalUSD > 0 {
            facts.append(UsageFact(label: "Session cost", value: String(format: "$%.2f", totalUSD)))
        }
        if windows.isEmpty {
            facts.append(UsageFact(label: "Rate limits", value: "Waiting for a Pro/Max response in Claude Code"))
        }
        account.facts = facts
        account.details = ProviderDetails(
            source: "Claude Code statusLine",
            version: version,
            dashboardURL: URL(string: AccountOrigin.claude.dashboard)
        )
        return account
    }
}
