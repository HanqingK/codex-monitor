public import Foundation

// Pure presentation and status-bar rules. No AppKit or network state here.
public struct TurnInfo: Decodable {
    let status: String?
    let start: Double?
    let end: Double?
    let duration: Double?
}

public struct EtaInfo: Decodable {
    public let low: Double
    public let high: Double
    public let mid: Double
    public let n: Int
    public let same: Bool
    public let at: Double?
}

public struct StageInfo: Decodable {
    let seconds: Double?
    let kinds: [String]?
    let hint: String?
}

public struct OperationInfo: Decodable {
    public let kind: String?
    public let name: String?
    public let seconds: Double?
    public let target: String?
    public let title: String?
}

public struct TaskRow: Decodable, Identifiable {
    public let id: String
    public let project: String?
    public let projectId: String?
    public let projectPath: String?
    public let parentProjectId: String?
    public let parentProject: String?
    public let parentThreadId: String?
    public let sideTabOpen: Bool?
    public let title: String
    public let model: String?
    public let effort: String?
    public let createdAt: Double?
    public let attached: Bool?
    public let turns: [TurnInfo]?
    public let last: Double?
    public let state: String?
    public let quiet: Bool?
    public let phaseStart: Double?
    public let phaseAge: Double?
    public let label: String?
    public let detail: String?
    public let turnState: String?
    public let note: String?
    public let stage: StageInfo?
    public let operation: OperationInfo?
    public let eta: EtaInfo?
    public let attentionKind: String?
    public let unread: Bool?
    public let manualUnread: Bool?
    public let source: String?

    public enum CodingKeys: String, CodingKey {
        case id, project, title, model, effort, attached, turns, last, state, quiet
        case projectId = "project_id"
        case projectPath = "project_path"
        case parentProjectId = "parent_project_id"
        case parentProject = "parent_project"
        case parentThreadId = "parent_thread_id"
        case sideTabOpen = "side_tab_open"
        case createdAt = "created"
        case phaseStart = "phase_start"
        case phaseAge = "phase_age"
        case label, detail, turnState, note, stage, operation, eta, attentionKind, source, unread
        case manualUnread = "manual_unread"
    }

    public var displayProjectId: String? {
        isSide && parentProject?.nonempty != nil ? parentProjectId ?? projectId : projectId
    }

    public var displayProject: String {
        if isSide {
            if let p = parentProject?.nonempty { return p }
            if let dir = projectPath?.nonempty {
                let base = (dir as NSString).lastPathComponent
                if !base.isEmpty { return base }
            }
        }
        return project?.nonempty ?? "未归入项目"
    }
    public var isSubtask: Bool { (source ?? "user") != "user" }
    public var isSide: Bool { attached ?? false }
    public var sideTabClosed: Bool { isSide && sideTabOpen == false }
    public var sideTabLabel: String {
        guard let sideTabOpen else { return "未知" }
        return sideTabOpen ? "已保留" : "已关闭"
    }
    public var canOpenInCodex: Bool { !isSubtask }
    public var displayNote: String? { note?.nonempty }
    public var isLive: Bool { last != nil }

    /// Most recent completed turn for a conversation that is no longer live.
    /// A trailing interrupted/failed abort does not override an earlier completion;
    /// only conversations with no completed turn fall back to their latest terminal turn.
    public var completedTurn: TurnInfo? {
        guard !isLive, let turns, !turns.isEmpty else { return nil }
        let terminal = turns.filter { $0.status != "inProgress" && $0.end != nil }
        guard !terminal.isEmpty else { return nil }
        return terminal.first(where: { $0.status == "completed" }) ?? terminal.first
    }
    public var completedEnd: Double? { completedTurn?.end }

    public var kind: TaskKind {
        guard last != nil else { return .other }
        if quiet == true { return .quiet }
        if state == "attention" {
            return attentionKind == "finishing" ? .finishing : .waitingForYou
        }
        if state == "working" { return .working }
        return .other
    }

    public var startTime: Double? { turns?.first?.start ?? createdAt }

    public var statusText: String {
        switch kind {
        case .working: return "运行中"
        case .waitingForYou: return "等待你"
        case .finishing: return "收尾中"
        case .quiet: return "待核实"
        case .other: return "未确认"
        }
    }

    public func elapsed(now: Double) -> Double {
        guard let startTime else { return 0 }
        return max(0, now - startTime)
    }

    public func phaseElapsed(now: Double) -> Double {
        guard let observed = last else { return 0 }
        if let seconds = stage?.seconds { return max(0, seconds + (now - observed)) }
        if let phaseStart { return max(0, now - phaseStart) }
        return 0
    }

    public func phaseTitle(now: Double) -> String {
        if kind == .quiet { return "长时间未确认进展" }
        if kind == .waitingForYou { return "等待你处理" }
        if kind == .finishing { return "正在收尾" }
        if let operation, kind == .working {
            switch operation.kind {
            case "shell": return "执行命令或工具"
            case "browser": return "浏览器操作"
            case "sleep": return "定时等待"
            case "ask_user": return "正在向你提问"
            case "agent": return "委派协作"
            case "wait_cell": return "等待输出"
            default: return "运行工具"
            }
        }
        switch turnState {
        case "received": return "等待模型开始响应"
        case "returned": return "等待模型继续"
        case "commentary", "message": return "模型已发进度，等待下一步"
        default: return label?.nonempty ?? "等待新的会话记录"
        }
    }

    public func phaseDetail() -> String {
        switch kind {
        case .quiet: return "超过 6 分钟没有新记录，可能在排队、处理或已暂停。"
        case .waitingForYou: return "需要你处理或确认，时间情况请以原对话为准。"
        case .finishing: return "已生成内容，等待本轮完成记录与索引更新。"
        case .working:
            if let operation {
                if let title = operation.title?.nonempty { return "《\(title)》· 尚未收到返回记录" }
                return "尚未收到返回记录" + (operation.target?.nonempty.map { " · " + $0 } ?? "")
            }
            switch turnState {
            case "received": return "已收到你的消息，尚未观察到回复或工具调用。"
            case "returned": return "上一项操作已返回，可能在思考、排队或准备上下文。"
            case "commentary", "message": return "尚未产生新的工具动作，接下来可能继续处理或整理回复。"
            default: return detail?.nonempty ?? "等待新的记录。"
            }
        default: return detail?.nonempty ?? "等待新的会话记录。"
        }
    }

    public var modelLabel: String {
        guard let model = model?.nonempty else { return "未知模型" }
        let name = model.split(separator: "/").last.map(String.init) ?? model
        guard let effort = effort?.nonempty else { return name }
        return "\(name) · \(effort)"
    }

    public var hasUsableEta: Bool {
        kind == .working && (eta?.mid ?? 0) > 0
    }

    public func etaRemaining(now: Double) -> Double? {
        guard hasUsableEta, let eta else { return nil }
        let shift = max(0, now - (eta.at ?? observedForEta))
        return max(0, eta.mid - shift)
    }

    public func etaRange(now: Double) -> (Date, Date)? {
        // `low`/`high` are remaining seconds at the sample. Keep the absolute
        // end bounds fixed as the clock advances; only the remaining offsets
        // decrease. Legacy snapshots (no `at`) fall back to their last event.
        guard hasUsableEta, let eta else { return nil }
        let shift = max(0, now - (eta.at ?? observedForEta))
        let low = optimizerBound(eta.low, shift), high = optimizerBound(eta.high, shift)
        return (Date(timeIntervalSince1970: now + low), Date(timeIntervalSince1970: now + high))
    }

    private var observedForEta: Double { last ?? 0 }

    private func optimizerBound(_ bound: Double, _ shift: Double) -> Double { max(0, bound - shift) }

    /// Median countdown starts at the server's sample time (or last event for
    /// older snapshots). End bounds are projected from the caller's clock.
    public func etaSummary(now: Double) -> String? {
        guard let remaining = etaRemaining(now: now), let range = etaRange(now: now) else { return nil }
        return MonitorRules.remainingPhrase(remaining) + " · " + MonitorRules.timeRange(range)
    }
}

public enum TaskKind: Int, Comparable, Equatable {
    case waitingForYou = 0, working, finishing, quiet, other
    public static func < (a: TaskKind, b: TaskKind) -> Bool { a.rawValue < b.rawValue }
}

public struct ProjectInfo: Decodable, Identifiable {
    public let id: String
    public let name: String
    public let paths: [String]?
}

public struct MonitorFeed: Decodable {
    public let now: Double
    public let rows: [TaskRow]
    public let projects: [ProjectInfo]?
    public let delayed: Int?
    public let version: Int?
    /// Only present in preview fixtures; the live quota comes from `/api/account`
    /// so that its slower refresh never delays task updates.
    public let account: AccountSnapshot?
}

public struct StatusPresentation: Equatable {
    public enum Tone { case working, waiting, quiet, idle, offline }
    public let symbol: String
    public let title: String
    public let tooltip: String
    public let tone: Tone
    public var accessibilityLabel: String { "Codex Monitor，\(title)。\(tooltip)" }
}

public enum MonitorRules {
    public static func liveRows(_ rows: [TaskRow]) -> [TaskRow] {
        rows.filter(\.isLive).sorted { a, b in
            if a.kind != b.kind { return a.kind < b.kind }
            let sa = a.startTime ?? .greatestFiniteMagnitude
            let sb = b.startTime ?? .greatestFiniteMagnitude
            if sa != sb { return sa < sb }
            return a.id < b.id
        }
    }

    public static func filtered(_ rows: [TaskRow], projectId: String?) -> [TaskRow] {
        guard let projectId, !projectId.isEmpty else { return rows }
        if projectId == ProjectFilter.none { return rows.filter { ($0.displayProjectId ?? "").isEmpty } }
        return rows.filter { $0.displayProjectId == projectId }
    }

    public static func recentRows(_ rows: [TaskRow], now: Double) -> [TaskRow] {
        rows.filter { row in
            guard let end = row.completedEnd else { return false }
            return end <= now + 120
        }.sorted { a, b in
            let ea = a.completedEnd ?? 0, eb = b.completedEnd ?? 0
            if ea != eb { return ea > eb }
            return a.id < b.id
        }
    }

    public static func outcomeText(_ status: String?) -> String {
        switch status {
        case "completed": return "已完成"
        case "interrupted", "cancelled", "canceled": return "已中断"
        case "failed", "error": return "失败"
        default: return "已结束"
        }
    }

    public static func agoText(_ seconds: Double) -> String {
        let value = Int(max(0, seconds.rounded(.down)))
        if value < 60 { return "刚刚" }
        let minutes = value / 60
        if minutes < 60 { return "\(minutes) 分钟前" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) 小时前" }
        return "\(hours / 24) 天前"
    }

    public static func shortDuration(_ seconds: Double) -> String {
        let value = Int(max(0, seconds.rounded(.down)))
        if value < 60 { return "\(value)秒" }
        let minutes = value / 60
        if minutes < 60 { return "\(minutes)分钟" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours)小时" : "\(hours)小时\(rest)分"
    }

    /// Compact elapsed/phase text for the dense default row. Seconds remain
    /// visible while a short operation is moving, then round to minutes.
    public static func compactDuration(_ seconds: Double) -> String {
        let value = Int(max(0, seconds.rounded(.down)))
        if value < 60 { return "\(value)秒" }
        let minutes = value / 60
        if minutes < 60 { return "\(minutes)分" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours)小时" : "\(hours)时 \(rest)分"
    }

    public static func elapsedClock(_ seconds: Double) -> String {
        let value = Int(max(0, seconds))
        let h = value / 3600, m = (value % 3600) / 60, s = value % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    public static func remainingPhrase(_ seconds: Double) -> String {
        let value = max(0, seconds)
        if value < 60 { return "不到 1 分钟" }
        let minutes = Int((value / 60).rounded())
        if minutes < 60 { return "约 \(minutes) 分钟" }
        return "约 " + shortDuration(value)
    }

    public static func timeRange(_ range: (Date, Date)) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "HH:mm"
        return "\(fmt.string(from: range.0))–\(fmt.string(from: range.1))"
    }

    public static func completedToday(rows: [TaskRow], now: Double) -> (count: Int, average: Double?) {
        let cal = Calendar.current
        let today = cal.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: now))
        let durations = rows.compactMap { row -> Double? in
            guard let turn = row.turns?.first, turn.status == "completed",
                  let end = turn.end, let duration = turn.duration else { return nil }
            let day = cal.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: end))
            return day == today ? duration : nil
        }
        return (durations.count, durations.isEmpty ? nil : durations.reduce(0, +) / Double(durations.count))
    }

    public static func compactElapsed(_ seconds: Double) -> String {
        let value = Int(max(0, seconds))
        if value < 60 { return "\(value)s" }
        let m = value / 60
        if m < 60 { return "\(m)m" }
        return "\(m / 60)h \(m % 60)m"
    }

    public static func status(feed: MonitorFeed?, connected: Bool, starting: Bool,
                       failedAttempts: Int, now: Double) -> StatusPresentation {
        guard connected else {
            if starting || failedAttempts < 3 {
                return StatusPresentation(symbol: "waveform.path.ecg", title: "正在连接", tooltip: "正在启动本机监控", tone: .working)
            }
            return StatusPresentation(symbol: "exclamationmark.triangle", title: "监控离线", tooltip: "无法连接本机监控服务，点击查看详情", tone: .offline)
        }
        guard let feed else {
            return StatusPresentation(symbol: "ellipsis.circle", title: "正在加载", tooltip: "等待本机任务快照", tone: .working)
        }
        // A brief pause in local I/O is not an outage. Allow 30s of legitimate
        // quiet before surfacing a stale-data warning, and 60s before offline.
        if feed.delayed ?? 0 >= 30 || now - feed.now > 60 {
            return StatusPresentation(symbol: "clock.badge.exclamationmark", title: "数据延迟", tooltip: "本机任务数据已陈旧，点击查看详情", tone: .offline)
        }
        let live = liveRows(feed.rows)
        let waiting = live.filter { $0.kind == .waitingForYou }
        if let task = waiting.first {
            return StatusPresentation(symbol: "exclamationmark.circle.fill", title: "\(waiting.count) 待处理",
                tooltip: "\(waiting.count) 个任务等待你处理，例如 \(task.displayProject)：\(task.title)", tone: .waiting)
        }
        let active = live.filter { $0.kind == .working || $0.kind == .finishing }
        if let task = active.first {
            let longest = active.map { $0.elapsed(now: now) }.max() ?? 0
            return StatusPresentation(symbol: "waveform.path.ecg", title: "\(active.count) 运行 · \(compactElapsed(longest))",
                tooltip: "\(active.count) 个任务运行中，最久 \(shortDuration(longest))。\(task.displayProject)：\(task.phaseTitle(now: now))", tone: .working)
        }
        let quiet = live.filter { $0.kind == .quiet }
        let unknown = live.filter { $0.kind == .other }
        let uncertain = quiet.count + unknown.count
        if uncertain > 0 {
            let detail = !quiet.isEmpty ? "\(quiet.count) 个任务长时间没有新记录" : "\(unknown.count) 个任务的状态暂时无法确认"
            return StatusPresentation(symbol: "pause.circle", title: "\(uncertain) 待核实", tooltip: detail + "，点击核实", tone: .quiet)
        }
        return StatusPresentation(symbol: "checkmark.circle", title: "空闲", tooltip: "本机当前没有运行中的 Codex 任务", tone: .idle)
    }
}

public enum ProjectFilter {
    public static let all = ""
    public static let none = "__none__"
}

extension String {
    var nonempty: String? { trimmed.isEmpty ? nil : trimmed }
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
