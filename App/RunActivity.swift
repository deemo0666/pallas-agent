// 生成中这一刻在做什么（猫头下面的胶囊、猫头页）。优先级：正在停止 > 等你回答 / 确认 > 正在跑的工具 >
// 写回复 / 思考 > 等首字。

import Foundation

/// 这一刻在做什么。
struct RunActivity: Equatable {
    enum Kind { case waiting, thinking, writing, tool, approval, question, stopping }

    var kind: Kind
    var title: String
    var detail = ""
    /// The same in words for a glance (the pill under Pallas's portrait): no raw command or path, no count.
    var plain: String?
    /// The step's picture (an SF Symbol).
    var symbol: String?
    /// Waiting for something worth saying (a retry, the next step on the phone), not only for words.
    var noted = false

    /// 在等你：图形和标题换成警示色。
    var waitingOnUser: Bool { kind == .approval || kind == .question }

    /// 主机对话。
    @MainActor static func of(_ chat: Conversation) -> RunActivity? {
        guard chat.phase == .replying else { return nil }
        if chat.stopRequest != nil { return RunActivity(kind: .stopping, title: String(localized: "正在停止")) }
        if let ask = chat.interactions.first(where: { $0["event"] as? String == "user-questions/request" }) {
            let questions = (ask["request"] as? Object)?["questions"] as? [Object] ?? []
            return RunActivity(kind: .question, title: String(localized: "等你回答"), detail: oneLine(questions.first?["question"] as? String ?? ""))
        }
        if let ask = chat.interactions.first(where: { $0["event"] as? String == "approval/request" }) {
            let request = ask["request"] as? Object ?? [:]
            let call = request["callId"] as? String
            let step = chat.messages.last { message in message.tool.map { Conversation.callID(of: $0) } == call }?.tool
            let named = step ?? (request["toolName"] as? String).map { ChatStep(id: "", name: $0, arguments: "", result: "", state: "running") }
            let detail = named.map { [$0.verb, $0.summary(in: chat.workspace)].filter { !$0.isEmpty }.joined(separator: " ") } ?? ""
            return RunActivity(kind: .approval, title: String(localized: "等你确认"), detail: detail)
        }
        if chat.preparingPhoneCommand { return RunActivity(kind: .waiting, title: String(localized: "正在想下一步怎么操作手机"), noted: true) }
        for message in chat.messages.reversed() {
            if message.outgoing { break }
            if let step = message.tool {
                let status = chat.toolStatus(step, turn: message.turn)
                guard status == .running || status == .awaitingApproval else { break }
                let running = chat.messages.reversed().prefix { !$0.outgoing }
                    .filter { $0.tool.map { chat.toolStatus($0, turn: nil) == .running } ?? false }.count
                let more = running > 1 ? String(localized: "等 \(running) 项") : ""
                var plain = step.plainLine(in: chat.workspace)
                return RunActivity(kind: .tool, title: step.name == "memory" ? String(localized: "正在整理记忆") : step.verb,
                                   detail: [step.summary(in: chat.workspace), more].filter { !$0.isEmpty }.joined(separator: "  "),
                                   plain: plain, symbol: ChatStep.symbol(for: step.name))
            }
            if let notice = message.notice {
                // The request failed and the engine is trying again: say so instead of "waiting".
                if notice.kind == "retry" {
                    let count = notice.retry.map { retry in notice.maxRetries.map { "\(retry)/\($0)" } ?? "\(retry)" } ?? ""
                    return RunActivity(kind: .waiting, title: String(localized: "请求失败，正在重试"), detail: count, noted: true)
                }
                break
            }
            if message.sequence == nil {
                if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return RunActivity(kind: .writing, title: String(localized: "写回复中"))
                }
                if !message.thinking.isEmpty { return RunActivity(kind: .thinking, title: String(localized: "思考中")) }
            }
            break
        }
        return RunActivity(kind: .waiting, title: String(localized: "正在等回复"))
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// 用时：0:07、12:30、1:02:09。
    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}
