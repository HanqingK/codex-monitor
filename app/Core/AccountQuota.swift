import Foundation

public struct AccountIdentity: Decodable, Equatable {
    public let email: String
    public let plan: String
}

public struct AccountQuotaWindow: Decodable, Equatable {
    public let slot: String
    public let usedPercent: Int
    public let durationMinutes: Int?
    public let resetsAt: Double?

    public enum CodingKeys: String, CodingKey {
        case slot
        case usedPercent = "used_percent"
        case durationMinutes = "duration_minutes"
        case resetsAt = "resets_at"
    }

    /// The official backend uses generic primary/secondary slots. Derive the
    /// name from the reported duration so other plan window sizes are accurate.
    public var title: String {
        guard let minutes = durationMinutes else {
            return slot == "primary" ? "短周期额度" : "长周期额度"
        }
        if minutes == 300 { return "5 小时额度" }
        if minutes == 10080 { return "周额度" }
        if minutes % 1440 == 0 { return "\(minutes / 1440) 天额度" }
        if minutes % 60 == 0 { return "\(minutes / 60) 小时额度" }
        return "\(minutes) 分钟额度"
    }
}

public struct AccountQuotaLimits: Decodable, Equatable {
    public let windows: [AccountQuotaWindow]
    public let limited: Bool?
}

public struct AccountSnapshot: Decodable, Equatable {
    public let state: String
    public let account: AccountIdentity?
    public let quota: AccountQuotaLimits?
    public let message: String?
    public let code: String?
    public let observedAt: Double?
    public let fetchedAt: Double?
    public let stale: Bool?
    public let refreshing: Bool?

    public enum CodingKeys: String, CodingKey {
        case state, account, quota, message, code, stale, refreshing
        case observedAt = "observed_at"
        case fetchedAt = "fetched_at"
    }

    public var isReady: Bool { state == "ready" && account != nil && !(quota?.windows.isEmpty ?? true) }
    public var isStale: Bool { isReady && stale == true }
    public var isRefreshing: Bool { refreshing == true }
}

public enum QuotaUsageLevel: Equatable {
    case low, medium, high
}

/// Pure display wording for the signed-in ChatGPT account. Usage thresholds
/// choose a color only; they never infer that the account is blocked.
public enum AccountRules {
    public static func usageCaption(percent: Int, limited: Bool) -> String {
        if limited { return "已用 \(percent)% · 官方 Codex 报告当前受额度限制" }
        return "已用 \(percent)%"
    }

    public static func planName(_ plan: String) -> String? {
        switch plan.lowercased() {
        case "free": return "Free"
        case "go": return "Go"
        case "plus": return "Plus"
        case "pro": return "Pro"
        case "prolite": return "Pro Lite"
        case "team": return "Team"
        case "business": return "Business"
        case "self_serve_business_prolite": return "Business"
        case "self_serve_business_usage_based": return "Business"
        case "enterprise": return "Enterprise"
        case "enterprise_cbp_automation": return "Enterprise"
        case "enterprise_cbp_usage_based": return "Enterprise"
        case "edu", "edu_plus", "edu_pro": return "Edu"
        case "", "unknown": return nil
        default: return plan
        }
    }

    public static func usageLevel(_ percent: Int) -> QuotaUsageLevel {
        if percent >= 90 { return .high }
        if percent >= 70 { return .medium }
        return .low
    }

    public static func clampedPercent(_ percent: Int) -> Double {
        Double(min(100, max(0, percent)))
    }

    public static func resetRemaining(resetsAt: Double?, now: Double, stale: Bool) -> String {
        guard let resetsAt else { return "重置未知" }
        if resetsAt <= now { return stale ? "等待确认" : "即将重置" }
        let minutes = Int((resetsAt - now).rounded(.down)) / 60
        if minutes < 1 { return "<1m" }
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60, mins = minutes % 60
        if hours < 24 { return mins == 0 ? "\(hours)h" : "\(hours)h \(mins)m" }
        let days = hours / 24, rest = hours % 24
        return rest == 0 ? "\(days)d" : "\(days)d \(rest)h"
    }

    public static func resetDateText(_ resetsAt: Double?, locale: Locale = .current) -> String {
        guard let resetsAt else { return "重置时间暂未提供" }
        let fmt = DateFormatter()
        fmt.locale = locale
        fmt.dateFormat = "M月d日 HH:mm"
        return "重置时间：" + fmt.string(from: Date(timeIntervalSince1970: resetsAt))
    }

}
