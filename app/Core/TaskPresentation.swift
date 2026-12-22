import Foundation

/// Domain wording for the compact desktop interface. Visual style belongs in SwiftUI.
public struct TaskPresentation: Equatable {
    public let kind: TaskKind
    public let heading: String
    public let status: String
    public let phase: String
    public let detail: String
    public let accent: Appearance
    public let canEstimate: Bool
}

public enum Appearance: Equatable {
    case normal, waiting, quiet, finishing, unknown
}

public extension TaskRow {
    /// One-line state phrase for the compact row. Specific, but without
    /// explanatory sentences that repeat across every task.
    func phaseSummary(now: Double) -> String {
        switch kind {
        case .working:
            if let operation {
                switch operation.kind {
                case "shell": return "执行命令或工具"
                case "browser": return "操作内置浏览器"
                case "sleep": return "定时等待"
                case "ask_user": return "等待你回答"
                case "agent": return "委派协作任务"
                case "wait_cell": return "等待任务输出"
                case "edit": return "应用修改"
                default: return "运行工具"
                }
            }
            if turnState == "received" { return "等待模型开始" }
            if turnState == "returned" { return "思考 · 等待继续" }
            if turnState == "commentary" || turnState == "message" { return "已发进度 · 等待下一步" }
            return "等待新的会话记录"
        case .waitingForYou: return "等待你处理"
        case .finishing: return "回复已生成 · 等待确认"
        case .quiet: return "长时间未见新记录"
        case .other: return "会话状态待确认"
        }
    }

    func presentation(now: Double) -> TaskPresentation {
        switch kind {
        case .working:
            let waiting = operation == nil
            let phase = waiting ? (turnState == "received" ? "等待模型开始" : turnState == "commentary" || turnState == "message" ? "模型已发进度" : "思考中") : phaseTitle(now: now)
            let hint: String
            if waiting { hint = "尚未看到新的回复或工具返回；可能正在思考、排队或准备上下文。" }
            else if operation?.kind == "shell" { hint = "若耗时较久，可能在执行命令、访问网络或等待外部服务。" }
            else { hint = "操作尚未返回。阶段计时包含程序运行或等待外部结果的时间。" }
            return TaskPresentation(kind: .working, heading: displayProject, status: statusText, phase: phase,
                                    detail: hint, accent: .normal, canEstimate: hasUsableEta)
        case .waitingForYou:
            return TaskPresentation(kind: .waitingForYou, heading: displayProject, status: statusText, phase: phaseTitle(now: now), detail: "打开原对话处理或回答后继续。", accent: .waiting, canEstimate: false)
        case .quiet:
            return TaskPresentation(kind: .quiet, heading: displayProject, status: statusText, phase: phaseTitle(now: now), detail: "超过 6 分钟没有新记录。无法确认仍在思考、排队或已暂停。", accent: .quiet, canEstimate: false)
        case .finishing:
            return TaskPresentation(kind: .finishing, heading: displayProject, status: statusText, phase: phaseTitle(now: now), detail: "已生成内容，等待明确的结束记录和本地索引。", accent: .finishing, canEstimate: false)
        default:
            return TaskPresentation(kind: .other, heading: displayProject, status: statusText, phase: phaseTitle(now: now), detail: phaseDetail(), accent: .unknown, canEstimate: false)
        }
    }
}
