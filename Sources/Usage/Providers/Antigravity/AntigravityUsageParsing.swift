import Foundation

extension AdditionalParsers {
    static func antigravityACP(initialization: JSON, session: JSON, now: Date = Date()) throws -> Account {
        let agentInfo = initialization["agentInfo"] as? JSON ?? [:]
        let meta = session["_meta"] as? JSON ?? [:]
        let agMeta = meta["antigravity"] as? JSON ?? [:]
        let tier = agMeta["tier"] as? JSON ?? [:]
        let models = session["models"] as? JSON ?? [:]
        let availableModels = models["availableModels"] as? [JSON] ?? []
        let currentModelID = string(models["currentModelId"])

        let tierName = string(tier["name"] ?? tier["id"])
        let sessionID = string(session["sessionId"])
        guard tierName != nil || !availableModels.isEmpty || sessionID != nil else {
            throw SubscriptionError.message("Antigravity ACP did not return session metadata. Run `agy acp --login` and click Refresh.")
        }

        let currentModelName = availableModels.first { string($0["modelId"]) == currentModelID }
            .flatMap { string($0["name"]) } ?? currentModelID

        var account = SubscriptionClient.placeholder(.antigravity)
        account = withIdentity(account, email: "Antigravity CLI")
        account.plan = tierName ?? "Antigravity"
        account.windows = []
        account.facts = []
        if let currentModelName {
            account.facts.append(UsageFact(label: "Default model", value: currentModelName))
        }
        account.facts.append(UsageFact(label: "Quotas", value: "Run /usage in agy"))
        if !availableModels.isEmpty {
            account.facts.append(UsageFact(label: "Available models", value: "\(availableModels.count)"))
        }
        account.facts.append(UsageFact(label: "Refresh mode", value: "On-demand ACP"))

        let dashboard = string(tier["upgradeUri"]) ?? AccountOrigin.antigravity.dashboard
        account.details = ProviderDetails(
            source: "Antigravity ACP (on-demand)",
            version: string(agentInfo["version"]),
            warning: "Antigravity ACP does not expose quota balances or reset times. Run /usage in the agy CLI to check quotas. Refreshes only when you click Refresh.",
            dashboardURL: URL(string: dashboard)
        )
        account.updatedAt = now
        return account
    }
}
