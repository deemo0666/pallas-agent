import Combine
import SwiftUI

/// One end-of-turn or retry notice shown in the stream.
struct TurnNotice: Equatable {
    /// `aborted`, `error`, `max-tokens`, `blocked`, `interrupted`, `retry`, `late`.
    let kind: String
    var code: String?
    var message: String?
    var retry: Int?
    var maxRetries: Int?

    /// What the person reads for a failed turn: 「余额不足，充值后再试」「对话太长，压缩后再试」…; nil for a code with no words of its own.
    static func knownFailureText(_ code: String?) -> String? {
        switch code {
        case "AUTH", "INVALID_CREDENTIAL": return String(localized: "API Key 无效或已过期")
        case "QUOTA": return String(localized: "余额不足，充值后再试")
        case "ACCOUNT_QUOTA": return String(localized: "账号额度已用完，充值后再试")
        case "RATE_LIMIT": return String(localized: "请求太频繁，稍后再试")
        case "CONTEXT_WINDOW_EXCEEDED": return String(localized: "对话太长，压缩后再试")
        case "SERVER": return String(localized: "模型服务暂时不可用，稍后再试")
        case "TIMEOUT": return String(localized: "模型太久没有回应，稍后再试")
        case "TRANSPORT": return String(localized: "没能连上模型服务，检查网络后再试")
        case "EMPTY_RESPONSE": return String(localized: "模型没有返回内容")
        case "CLIENT_UPGRADE_REQUIRED": return String(localized: "这个模型需要更新后才能用")
        case "MODEL_UNSUPPORTED": return String(localized: "当前模型不可用，换一个模型再试")
        case "APPLE_CLOUD_QUOTA": return String(localized: "Apple 云端模型今天的额度用完了，换个模型再试")
        case "APPLE_CLOUD_UNAVAILABLE": return String(localized: "Apple 云端模型现在用不了，换个模型再试")
        case "CONTENT_REFUSED": return String(localized: "模型拒绝回答，换个说法或换个模型再试")
        case "UNSUPPORTED_REASONING_EFFORT": return String(localized: "当前模型不支持这个思考深度，调低一档或换个模型")
        // 手机操控 stopped the turn itself: say why.
        case "PHONE_REPEATED_INVALID_OPEN": return String(localized: "两次都没认出要打开哪个 App，已停止操作手机。说出 App 的名字再试")
        case "PHONE_INVALID_ARGUMENT_STREAM": return String(localized: "这一步手机操作没有生成好，没有执行。再试一次")
        case let value? where value.range(of: #"^HTTP_5\d\d$"#, options: .regularExpression) != nil: return String(localized: "模型服务暂时不可用，稍后再试")
        default: return nil
        }
    }

    /// 「出错了，没有完成」 when the code has no words of its own.
    static func failureText(_ code: String?) -> String {
        knownFailureText(code) ?? String(localized: "出错了，没有完成")
    }

    static func turnEnd(_ data: Object) -> TurnNotice? {
        guard let reason = data["reason"] as? Object, let kind = reason["kind"] as? String else { return nil }
        switch kind {
        case "aborted", "max-tokens", "blocked", "interrupted": return TurnNotice(kind: kind)
        case "error":
            let error = reason["error"] as? Object
            return TurnNotice(kind: kind, code: error?["code"] as? String, message: (error?["message"] as? String).map { ShareText.redacted($0.hostLocalized) })
        default: return nil
        }
    }

    /// An 自动化任务 delivered a minute or more after its time (the app was not running then):
    /// 「原定 今天 20:51，晚了 7 分钟」. The engine's message carries the run time as `occurrence_at`.
    static func late(_ data: Object, deliveredAt: Date?) -> TurnNotice? {
        guard (data["source"] as? Object)?["kind"] as? String == "schedule", let deliveredAt,
              let text = (data["content"] as? [Object])?.compactMap({ $0["text"] as? String }).joined(separator: "\n"),
              let pattern = try? NSRegularExpression(pattern: #"occurrence_at\\?"?:\s*\\?"?([0-9T:.+\-Z]+)"#) else { return nil }
        let times = pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: 1), in: text).flatMap { ScheduleText.parseDate(String(text[$0])) }
        }
        guard let planned = times.min() else { return nil }
        let minutes = Int(deliveredAt.timeIntervalSince(planned) / 60)
        guard minutes >= 1 else { return nil }
        let span = minutes < 60 ? String(localized: "\(minutes) 分钟") : String(localized: "\(minutes / 60) 小时 \(minutes % 60) 分钟")
        return TurnNotice(kind: "late", message: String(localized: "原定 \(ScheduleText.when(planned, now: deliveredAt))，晚了 \(span)"))
    }
}

/// One item of the session's current todo list.
struct TodoItem: Identifiable, Equatable {
    let id: String
    let text: String
    /// `pending`, `in_progress` or `completed`.
    let status: String

    static func list(_ value: Any?) -> [TodoItem]? {
        guard let items = value as? [Object] else { return nil }
        return items.enumerated().compactMap { index, item in
            guard let text = item["content"] as? String else { return nil }
            let status = item["status"] as? String ?? "pending"
            return TodoItem(id: "\(index):" + text, text: text, status: ["pending", "in_progress", "completed"].contains(status) ? status : "pending")
        }
    }
}

struct Message: Identifiable {
    /// A call ended by a stop (`ABORTED`) or by the engine going away mid-call (outcome unknown) was not a failure of the tool.
    static func stoppedTool(_ data: Object) -> Bool {
        let code = (data["error"] as? Object)?["code"] as? String
        return code == "ABORTED" || code == "TOOL_OUTCOME_UNKNOWN"
    }

    var id = UUID()
    let outgoing: Bool
    var text: String
    var sequence: Int?
    var turn: Int?
    var requestID: UUID?
    var prompt: String?
    var hasAttachment = false
    var thinking = ""
    var images: [HostImage] = []
    var tool: ChatStep?
    var time: Date?
    var step: Int?
    /// Explicit final answer (pi-ai v2 `final_answer` text signature).
    var finalAnswer = false
    var isProgressReply = false
    /// The reply was cut off by a stop.
    var interrupted = false
    var notice: TurnNotice?
    /// Names of files attached to a user message.
    var files: [String] = []
    var fileSources: [SentFileSource] = []
    var pickedFileSources: [DraftAttachment] = []
    /// What was picked on this phone, shown until the host echoes the message (and given back by 编辑后重发).
    var drafts: [DraftAttachment] = []
    /// Sent with `mode: steer` and not yet echoed by the host.
    var steering = false
    /// A steer the host did not accept: kept on screen (「未送达 · 已保留」) until edited and resent.
    var failed = false
    /// The host's `message.id` of a saved reply (plugin message actions name it).
    var hostID: String?
    /// Main conversation: said before this device took the conversation over (on the other device), shown
    /// above the segment that carried it in. Not a message of this session: no actions, never pending.
    var carried = false

    /// Nothing a row of words is drawn from differs: every field but `tool` (a step has its own row). The chat list
    /// builds such a row again only when this says no, so a new field above belongs here too.
    func sameWords(as other: Message) -> Bool {
        id == other.id && text == other.text && sequence == other.sequence && turn == other.turn
            && requestID == other.requestID && prompt == other.prompt && hasAttachment == other.hasAttachment
            && thinking == other.thinking && images == other.images && time == other.time && step == other.step
            && finalAnswer == other.finalAnswer && isProgressReply == other.isProgressReply && interrupted == other.interrupted && notice == other.notice
            && files == other.files && fileSources == other.fileSources && pickedFileSources == other.pickedFileSources
            && drafts == other.drafts && steering == other.steering && failed == other.failed && hostID == other.hostID
            && carried == other.carried && outgoing == other.outgoing
    }

    static func eventTime(_ event: Object) -> Date? {
        if let ms = event["time"] as? Double { return Date(timeIntervalSince1970: ms / 1000) }
        if let ms = event["time"] as? Int { return Date(timeIntervalSince1970: Double(ms) / 1000) }
        return nil
    }

    static func toolRecord(_ event: Object) -> Message? {
        guard let data = event["data"] as? Object, let seq = event["seq"] as? Int,
              let turn = data["turn"] as? Int, let step = data["step"] as? Int else { return nil }
        // Internal tool selection remains visible in the request trace.
        if data["name"] as? String == "load_tools" { return nil }
        let record: ChatStep
        switch event["type"] as? String {
        case "tool/call":
            guard let id = data["callId"] as? String, let name = data["name"] as? String else { return nil }
            record = ChatStep(id: "\(turn)/\(step)/" + id, name: name,
                              arguments: ShareText.redacted(Bounded.arguments(data["arguments"] as? String ?? "")), result: "", state: "running")
        case "tool/result":
            let message = data["message"] as? Object ?? data
            guard let id = message["toolCallId"] as? String ?? data["callId"] as? String else { return nil }
            var lines = (message["content"] as? [Object] ?? []).compactMap { block -> String? in
                if let text = block["text"] as? String { return text }
                return block["type"] as? String == "image" ? String(localized: "图片结果") : nil
            }
            let images = HostImage.references(message["content"] as? [Object] ?? [])
            let failed = message["isError"] as? Bool == true
            if failed, let error = data["error"] as? Object, let reason = error["reason"] as? String ?? error["code"] as? String,
               !lines.contains(reason) { lines.append(reason) }
            let meta = data["meta"] as? Object
            let files = (meta?["diffs"] as? [Object])?.compactMap(ToolFileChange.init)
            record = ChatStep(id: "\(turn)/\(step)/" + id, name: data["name"] as? String ?? id, arguments: "",
                              result: ShareText.redacted(Bounded.text(lines.joined(separator: "\n"))), state: failed ? (Self.stoppedTool(data) ? "cancelled" : "error") : "ok", files: files, images: images.isEmpty ? nil : images)
        default: return nil
        }
        return Message(outgoing: false, text: "", sequence: seq, turn: turn, tool: record, time: eventTime(event), step: step)
    }

    mutating func mergeTool(_ other: Message) {
        guard var record = tool, let incoming = other.tool, record.id == incoming.id else { return }
        if incoming.state == "running" {
            record.name = incoming.name; record.arguments = incoming.arguments
        } else {
            record.state = incoming.state; record.result = incoming.result; record.files = incoming.files; record.images = incoming.images
        }
        tool = record
        if let seq = other.sequence {
            if sequence.map({ seq < $0 }) ?? true { time = other.time ?? time }
            sequence = min(sequence ?? seq, seq)
        }
    }

    /// The message that starts a scheduled run over: its first try found no model (the device was locked or
    /// offline) and the engine sent it again once one could be reached, marking the message `rerun`.
    static func startsRunOver(_ event: Object) -> Bool {
        guard let data = event["data"] as? Object else { return false }
        let sources: [Object]
        switch event["type"] as? String {
        case "user/message": sources = [data["source"] as? Object].compactMap { $0 }
        case "agent/inbox/spliced": sources = (data["inserted"] as? [Object])?.compactMap { $0["source"] as? Object } ?? []
        default: return false
        }
        return sources.contains { $0["kind"] as? String == "pallas-task" && $0["rerun"] as? Bool == true }
    }

    /// Takes the first try's 「出错了，没有完成」 out of [rows] when the run went again: nothing was said or done in
    /// that try, and the run reads as the one run it was. Left in place when anything follows it.
    static func dropFailureBeforeRerun(in rows: inout [Message]) {
        guard let index = rows.lastIndex(where: { $0.notice?.kind == "error" }),
              !rows[(index + 1)...].contains(where: { $0.outgoing || $0.tool != nil || !$0.text.isEmpty }) else { return }
        rows.remove(at: index)
    }

    static func notice(_ event: Object) -> Message? {
        guard let data = event["data"] as? Object, let seq = event["seq"] as? Int else { return nil }
        let notice: TurnNotice
        switch event["type"] as? String {
        case "turn/end":
            guard let value = TurnNotice.turnEnd(data) else { return nil }
            notice = value
        case "user/message", "agent/inbox/spliced":
            let spliced = event["type"] as? String == "agent/inbox/spliced"
            let source: Object?
            if spliced {
                source = (data["inserted"] as? [Object])?.compactMap { $0["source"] as? Object }
                    .first { $0["kind"] as? String == "pallas-outbox-queued" }
            } else {
                let messageSource = data["source"] as? Object
                source = messageSource?["kind"] as? String == "pallas-outbox" ? messageSource : nil
            }
            if let card = source?["card"] as? Object {
                var value = TurnNotice(kind: "outbox", code: card["title"] as? String, message: card["body"] as? String)
                notice = value
            } else {
                guard !spliced, let value = TurnNotice.late(data, deliveredAt: eventTime(event)) else { return nil }
                notice = value
            }
        case "llm/retry":
            let failure = data["failure"] as? Object
            notice = TurnNotice(kind: "retry", code: failure?["code"] as? String, message: (failure?["message"] as? String).map(ShareText.redacted),
                                retry: data["retry"] as? Int, maxRetries: data["maxRetries"] as? Int)
        default: return nil
        }
        return Message(outgoing: false, text: "", sequence: seq, turn: data["turn"] as? Int, time: eventTime(event), notice: notice)
    }

    /// pi-ai v2 replay blocks mark a text block as the turn's final answer.
    private static func isFinalAnswer(_ message: Object, blocks: [Object]) -> Bool {
        guard let source = message["source"] as? Object, source["kind"] as? String == "model",
              let replay = source["replayState"] as? Object, let response = replay["response"] as? Object,
              response["kind"] as? String == "pi-ai", response["version"] as? Int == 2,
              let marks = replay["blocks"] as? [Object], marks.count == blocks.count else { return false }
        for (block, mark) in zip(blocks, marks) {
            guard block["type"] as? String == "text", let text = block["text"] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, mark["type"] as? String == "text",
                  let signature = mark["textSignature"] as? String,
                  let meta = try? JSONSerialization.jsonObject(with: Data(signature.utf8)) as? Object else { continue }
            if meta["v"] as? Int == 1, meta["phase"] as? String == "final_answer", (meta["id"] as? String)?.isEmpty == false { return true }
        }
        return false
    }

    static func assistant(_ event: Object) -> Message? {
        guard event["type"] as? String == "assistant/message",
              let data = event["data"] as? Object, let message = data["message"] as? Object,
              let blocks = message["content"] as? [Object] else { return nil }
        func content(_ type: String) -> String {
            blocks.filter { $0["type"] as? String == type }.compactMap { $0["text"] as? String }.joined()
        }
        let text = content("text"), thinking = content("reasoning")
        let images = HostImage.references(blocks)
        guard !text.isEmpty || !thinking.isEmpty || !images.isEmpty else { return nil }
        var reply = Message(outgoing: false, text: text, sequence: event["seq"] as? Int, turn: data["turn"] as? Int, thinking: thinking, images: images,
                       time: eventTime(event), step: data["step"] as? Int, finalAnswer: isFinalAnswer(message, blocks: blocks),
                       interrupted: data["interrupted"] as? Bool == true)
        reply.hostID = message["id"] as? String
        return reply
    }

    static func progressReply(_ event: Object) -> Message? {
        guard event["type"] as? String == "user/message", let data = event["data"] as? Object,
              let source = data["source"] as? Object, source["kind"] as? String == "pallas-progress",
              let text = source["reply"] as? String, !text.isEmpty, let seq = event["seq"] as? Int else { return nil }
        return Message(outgoing: false, text: text, sequence: seq, turn: source["turn"] as? Int, time: eventTime(event), isProgressReply: true)
    }

    static func user(_ event: Object) -> Message? {
        guard event["type"] as? String == "user/message", let data = event["data"] as? Object,
              let source = data["source"] as? Object, let kind = source["kind"] as? String,
              ["user", "user-rpc"].contains(kind), let blocks = data["content"] as? [Object] else { return nil }
        let texts = blocks.compactMap { $0["text"] as? String }
        let paths = texts.reversed().prefix { $0.hasPrefix("工作区文件：./") }.count
        let path = paths > 0
        let prompt = (path && texts.count > paths ? Array(texts.dropLast(paths)) : texts).joined()
        let attachment = path || blocks.contains { $0["type"] as? String != "text" }
        guard attachment || !prompt.isEmpty else { return nil }
        var sources = blocks.compactMap { block -> SentFileSource? in
            guard block["type"] as? String == "file" else { return nil }
            let wire = block["attachment"] as? Object ?? block
            let name = wire["name"] as? String ?? String(localized: "文件")
            return SentFileSource(name: name, id: wire["attachmentId"] as? String, workspacePath: nil)
        }
        for line in texts.suffix(paths) {
            let relative = String(line.dropFirst("工作区文件：".count))
            sources.append(SentFileSource(name: (relative as NSString).lastPathComponent, id: nil, workspacePath: relative))
        }
        return Message(outgoing: true, text: texts.isEmpty ? String(localized: "附件") : texts.joined(), sequence: event["seq"] as? Int,
                       requestID: (source["rpcId"] as? String).flatMap(UUID.init(uuidString:)), prompt: path ? prompt : texts.joined(),
                       hasAttachment: attachment, images: HostImage.references(blocks), time: eventTime(event), files: sources.map(\.name), fileSources: sources)
    }

    /// What the user bubble shows: the prompt without the attached file's path line. Of a reply, its words.
    var bubbleText: String {
        guard outgoing else { return text }
        let sent = prompt ?? text
        // 带回主对话 shows its text without the marks around it (the design draws it as a card later).
        return AppPrompts.sideChatNote(in: sent)?.text ?? sent
    }
}

// MARK: - Turn traces

/// Token use summed over model requests.
struct TraceUsage: Equatable {
    var uncached = 0, cacheRead = 0, cacheWrite = 0, output = 0, reasoning = 0, requests = 0
    var input: Int { uncached + cacheRead + cacheWrite }
    var total: Int { input + output }
    var isEmpty: Bool { requests == 0 }
    var cacheHitRate: Double? { input == 0 ? nil : Double(cacheRead) / Double(input) }

    init() {}
    init?(_ value: Any?) {
        guard let usage = value as? Object else { return nil }
        uncached = usage["inputTokens"] as? Int ?? 0
        output = usage["outputTokens"] as? Int ?? 0
        cacheRead = usage["cacheReadTokens"] as? Int ?? 0
        cacheWrite = usage["cacheWriteTokens"] as? Int ?? 0
        reasoning = usage["reasoningTokens"] as? Int ?? 0
        requests = 1
    }

    static func + (a: TraceUsage, b: TraceUsage) -> TraceUsage {
        var sum = a
        sum.uncached += b.uncached; sum.cacheRead += b.cacheRead; sum.cacheWrite += b.cacheWrite
        sum.output += b.output; sum.reasoning += b.reasoning; sum.requests += b.requests
        return sum
    }
}

/// One timed span of a turn (model request, tool call, approval wait, question).
struct TraceSpan: Identifiable {
    enum Kind { case model, tool, approval, question }
    let kind: Kind
    let step: Int
    /// `assistant/message` / `tool/call` / `approval/asked` seq; -1 for a model request in flight.
    let seq: Int
    let start: Date
    var end: Date?
    var cutShort = false
    var usage: TraceUsage?
    var model: String?
    var hasText = false
    var hasReasoning = false
    var toolCalls = 0
    var interrupted = false
    var callID: String?
    var toolName: String?
    var arguments: String?
    var failed = false
    var outcome: String?
    /// First streamed token of a model request (the host's chunk times).
    var firstToken: Date?
    var provider: String?

    var id: String { "\(kind)-\(seq)-\(callID ?? "")-\(start.timeIntervalSince1970)" }
    var open: Bool { end == nil }
    var duration: TimeInterval? { end.map { $0.timeIntervalSince(start) } }
    var waiting: Bool { kind == .approval || kind == .question }
}

/// One turn (`turn/start` … `turn/end`) folded into timed spans.
struct TurnTrace: Identifiable {
    let turn: Int
    let startSeq: Int
    let start: Date
    var endSeq: Int?
    var end: Date?
    /// `completed`, `aborted`, `error`, `max-tokens`, `blocked`, `interrupted`, `forked`.
    var reason: String?
    var spans: [TraceSpan]

    var id: Int { startSeq }
    var running: Bool { end == nil }
    var completed: Bool { reason == "completed" }
    var duration: TimeInterval? { end.map { $0.timeIntervalSince(start) } }
    var steps: Int { spans.filter { $0.kind == .model && $0.seq >= 0 }.count }
    var usage: TraceUsage { spans.compactMap(\.usage).reduce(TraceUsage(), +) }
    func time(_ test: (TraceSpan) -> Bool) -> TimeInterval {
        spans.filter { test($0) && !$0.open }.compactMap(\.duration).reduce(0, +)
    }
    var modelTime: TimeInterval { time { $0.kind == .model } }
    var toolTime: TimeInterval { time { $0.kind == .tool } }
    var waitTime: TimeInterval { time { $0.waiting } }

    func contains(_ seq: Int) -> Bool { seq >= startSeq && (endSeq.map { seq <= $0 } ?? true) }
}

/// The parts of a durable event a turn trace needs (full messages are not kept).
private struct TraceEvent {
    let seq: Int
    let time: Date
    let type: String
    var turn: Int?
    var step: Int?
    var callID: String?
    var name: String?
    var arguments: String?
    var usage: TraceUsage?
    var model: String?
    var hasText = false, hasReasoning = false, toolCalls = 0, interrupted = false, failed = false
    var reason: String?
    var approvalID: String?
    var outcome: String?
    var firstToken: Date?
    var provider: String?

    static let kinds: Set<String> = ["turn/start", "turn/end", "step/start", "step/end", "assistant/message", "assistant/attempt", "tool/call",
                                     "tool/result", "approval/asked", "approval/decided", "user/message"]

    init?(_ event: Object) {
        guard let type = event["type"] as? String, Self.kinds.contains(type), let seq = event["seq"] as? Int,
              let time = Message.eventTime(event) else { return nil }
        let data = event["data"] as? Object ?? [:]
        self.seq = seq; self.time = time; self.type = type
        turn = data["turn"] as? Int; step = data["step"] as? Int
        func filled(_ block: Object, _ kind: String) -> Bool {
            block["type"] as? String == kind && !((block["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        switch type {
        case "turn/end": reason = (data["reason"] as? Object)?["kind"] as? String ?? "unknown"
        case "assistant/message":
            let message = data["message"] as? Object
            let blocks = message?["content"] as? [Object] ?? []
            usage = TraceUsage(data["usage"])
            model = (message?["source"] as? Object)?["model"] as? String
            provider = (message?["source"] as? Object)?["provider"] as? String
            firstToken = StreamTiming.bounds(data["stream"]).first
            hasText = blocks.contains { filled($0, "text") }
            hasReasoning = blocks.contains { filled($0, "reasoning") }
            toolCalls = blocks.filter { $0["type"] as? String == "tool-call" }.count
            interrupted = data["interrupted"] as? Bool == true
        case "assistant/attempt": firstToken = StreamTiming.bounds(data["stream"]).first
        case "tool/call":
            callID = data["callId"] as? String; name = data["name"] as? String
            arguments = ShareText.redacted(data["arguments"] as? String ?? "")
        case "tool/result":
            let message = data["message"] as? Object ?? data
            callID = message["toolCallId"] as? String ?? data["callId"] as? String
            failed = message["isError"] as? Bool == true
        case "approval/asked":
            approvalID = data["id"] as? String; callID = data["callId"] as? String; name = data["toolName"] as? String
        case "approval/decided":
            approvalID = data["id"] as? String; outcome = data["outcome"] as? String
        default: break
        }
    }

    static func traces(_ log: [TraceEvent]) -> [TurnTrace] {
        var out: [TurnTrace] = []
        var tracer: Tracer?
        for event in log {
            if event.type == "turn/start" {
                if let open = tracer { out.append(open.finish(nil, time: open.lastSeen)) }
                tracer = Tracer(turn: event.turn ?? 0, startSeq: event.seq, start: event.time)
                continue
            }
            guard var current = tracer else { continue }
            if event.type == "turn/end" {
                out.append(current.finish(event, time: event.time))
                tracer = nil
                continue
            }
            current.apply(event)
            tracer = current
        }
        if let tracer { out.append(tracer.running()) }
        return out
    }

    private struct Tracer {
        struct OpenTool { let call: TraceEvent; var start: Date; var outcome: String?; var waiting = false }
        let turn: Int, startSeq: Int, start: Date
        var boundary: Date, lastSeen: Date
        var lastStep = 0
        var spans: [TraceSpan] = []
        var stepStarts: [Int: Date] = [:]
        /// Failed attempts of a step streamed too: its first token is the earliest of them all.
        var attemptFirst: [Int: Date] = [:]
        var tools: [String: OpenTool] = [:]
        var approvals: [String: TraceEvent] = [:]

        init(turn: Int, startSeq: Int, start: Date) {
            self.turn = turn; self.startSeq = startSeq; self.start = start; boundary = start; lastSeen = start
        }

        mutating func apply(_ event: TraceEvent) {
            if event.time > lastSeen { lastSeen = event.time }
            switch event.type {
            case "step/start":
                if let step = event.step { stepStarts[step] = event.time; lastStep = max(lastStep, step) }
            case "assistant/attempt":
                if let step = event.step, let first = event.firstToken, attemptFirst[step].map({ first < $0 }) ?? true { attemptFirst[step] = first }
            case "assistant/message":
                let step = event.step ?? lastStep
                lastStep = max(lastStep, step)
                let first = [event.firstToken, attemptFirst.removeValue(forKey: step)].compactMap { $0 }.min()
                spans.append(TraceSpan(kind: .model, step: step, seq: event.seq, start: stepStarts.removeValue(forKey: step) ?? boundary, end: event.time,
                                       usage: event.usage, model: event.model, hasText: event.hasText, hasReasoning: event.hasReasoning,
                                       toolCalls: event.toolCalls, interrupted: event.interrupted, firstToken: first, provider: event.provider))
                boundary = event.time
            case "tool/call":
                if let id = event.callID { tools[id] = OpenTool(call: event, start: event.time) }
            case "approval/asked":
                if let id = event.approvalID { approvals[id] = event }
                if let call = event.callID { tools[call]?.waiting = true }
            case "approval/decided":
                guard let id = event.approvalID, let asked = approvals.removeValue(forKey: id) else { break }
                spans.append(approvalSpan(asked, end: event.time, outcome: event.outcome))
                if let call = asked.callID, tools[call] != nil {
                    tools[call]?.start = event.time; tools[call]?.outcome = event.outcome; tools[call]?.waiting = false
                }
            case "tool/result":
                guard let id = event.callID, let tool = tools.removeValue(forKey: id) else { break }
                for (key, asked) in approvals where asked.callID == id {
                    spans.append(approvalSpan(asked, end: event.time, cutShort: true)); approvals.removeValue(forKey: key)
                }
                spans.append(toolSpan(tool, end: event.time, failed: event.failed))
                boundary = event.time
            case "step/end", "user/message":
                if event.time > boundary { boundary = event.time }
            default: break
            }
        }

        func approvalSpan(_ asked: TraceEvent, end: Date?, outcome: String? = nil, cutShort: Bool = false) -> TraceSpan {
            let tool = asked.callID.flatMap { tools[$0] }
            return TraceSpan(kind: .approval, step: tool?.call.step ?? lastStep, seq: asked.seq, start: asked.time, end: end, cutShort: cutShort,
                             callID: asked.callID, toolName: asked.name, arguments: tool?.call.arguments, outcome: outcome)
        }

        func toolSpan(_ tool: OpenTool, end: Date?, failed: Bool = false, cutShort: Bool = false) -> TraceSpan {
            TraceSpan(kind: tool.call.name == "ask_user_question" ? .question : .tool, step: tool.call.step ?? lastStep, seq: tool.call.seq,
                      start: tool.start, end: end, cutShort: cutShort, callID: tool.call.callID, toolName: tool.call.name,
                      arguments: tool.call.arguments, failed: failed, outcome: tool.outcome)
        }

        static func ordered(_ spans: [TraceSpan]) -> [TraceSpan] {
            spans.sorted { $0.start != $1.start ? $0.start < $1.start : $0.seq < $1.seq }
        }

        func finish(_ event: TraceEvent?, time: Date) -> TurnTrace {
            var all = spans
            all += approvals.values.map { approvalSpan($0, end: time, cutShort: true) }
            all += tools.values.filter { !$0.waiting }.map { toolSpan($0, end: time, cutShort: true) }
            all += stepStarts.map { TraceSpan(kind: .model, step: $0.key, seq: -1, start: $0.value, end: time, cutShort: true) }
            return TurnTrace(turn: turn, startSeq: startSeq, start: start, endSeq: event?.seq, end: time,
                             reason: event?.reason ?? "interrupted", spans: Self.ordered(all))
        }

        func running() -> TurnTrace {
            var open = approvals.values.map { approvalSpan($0, end: nil) }
            open += tools.values.filter { !$0.waiting }.map { toolSpan($0, end: nil) }
            if !stepStarts.isEmpty {
                open += stepStarts.map { TraceSpan(kind: .model, step: $0.key, seq: -1, start: $0.value) }
            } else if open.isEmpty {
                open.append(TraceSpan(kind: .model, step: lastStep + 1, seq: -1, start: boundary))
            }
            return TurnTrace(turn: turn, startSeq: startSeq, start: start, spans: Self.ordered(spans + open))
        }
    }
}

/// Status of one tool call as the stream shows it.
enum ToolStatus: Equatable {
    case running, awaitingApproval, succeeded, failed, denied, cancelled
    var active: Bool { self == .running || self == .awaitingApproval }
}

/// Says that more of the reply being written has arrived. The words come some 20 times a second; the conversation
/// itself does not announce them, or the whole chat screen (the shell, the bars, the list) would be drawn again each
/// time, which made scrolling older messages stutter while Pallas wrote. Only the row that shows the reply watches
/// this, and reads the words from `Conversation.streamingReply`.
@MainActor
final class LiveReply: ObservableObject {
    @Published fileprivate(set) var landed = 0
    /// For a row whose reply is written: nothing more comes.
    static let still = LiveReply()
}

@MainActor
@Observable
final class Conversation {
    struct CompletedTurn {
        let session: String
        let title: String
        let requests: Set<UUID>
        let reply: String
        let notice: TurnNotice?
        var sequence: Int? = nil
    }

    let completedTurns = PassthroughSubject<CompletedTurn, Never>()
    @ObservationIgnored private var turnRequests: Set<UUID> = []
    private(set) var turnStartSequence: Int?
    /// True while `branch()` disconnects the current session only to immediately attach to its child
    /// over the same transport, so the host shell keeps the SSH tunnel alive across the switch.
    private(set) var branchingSession = false
    // A local prompt can be replying before its turn/start arrives. An end invalidates pending steers in either case.
    @ObservationIgnored private var turnEndRevision = 0
    enum Phase { case offline, connecting, ready, replying }
    /// `phase` without the turn: whether an engine is there to talk to. A view reads only what it shows (the
    /// conversation is `@Observable`), so the shell and the screen around the messages, which show this and not
    /// whether a reply is being written, are not drawn again when a reply starts or ends.
    enum Link { case offline, connecting, online }

    private(set) var historyRevision = 0
    @ObservationIgnored private var updatingLastReply = false
    var streamingReply: Message? {
        guard let partialID else { return nil }
        // Not always the last: the person can send more while it is written, and that stands below it.
        return messages.last { $0.id == partialID }
    }
    private(set) var phase = Phase.offline {
        didSet {
            guard oldValue != phase else { return }
            historyRevision &+= 1
            let next: Link = switch phase { case .offline: .offline; case .connecting: .connecting; case .ready, .replying: .online }
            if next != link { link = next }
        }
    }
    private(set) var link = Link.offline
    var online: Bool { link == .online }
    /// Watched like the other properties, except for the words landing in the reply being written: those go to
    /// `live`, and only the row that shows the reply is drawn again for them.
    @ObservationIgnored private var storedMessages: [Message] = []
    private(set) var messages: [Message] {
        get {
            access(keyPath: \.messages)
            return storedMessages
        }
        set {
            if updatingLastReply { storedMessages = newValue; return }
            withMutation(keyPath: \.messages) { storedMessages = newValue }
            messagesChanged()
        }
        _modify {
            if updatingLastReply { yield &storedMessages; return }
            access(keyPath: \.messages)
            _$observationRegistrar.willSet(self, keyPath: \.messages)
            defer {
                _$observationRegistrar.didSet(self, keyPath: \.messages)
                messagesChanged()
            }
            yield &storedMessages
        }
    }
    #if DEBUG
    /// The chat as if [rows] had been said, for tests that draw it.
    func seed(_ rows: [Message]) { messages = rows }
    #endif
    /// No messages: the screen shows the welcome instead of the list. Changes only when that does, so the screen does
    /// not depend on the messages themselves.
    private(set) var messagesEmpty = true
    private func messagesChanged() {
        historyRevision &+= 1
        if storedMessages.isEmpty != messagesEmpty { messagesEmpty = storedMessages.isEmpty }
    }
    let live = LiveReply()
    /// Updated alongside the published messages and phase, never from transcript replay.
    private(set) var manul = ManulReactions()
    private(set) var deliverables: [HostDeliverable] = [] { didSet { historyRevision &+= 1 } }
    /// The open session's latest todo list (`todo/write`, `todos` projection); cleared by `turn/start`.
    private(set) var todos: [TodoItem] = []
    /// The to-do Pallas is on, for the line under its portrait: 「2/5 整理报价」.
    var todoStep: String? {
        guard let at = todos.firstIndex(where: { $0.status == "in_progress" }) else { return nil }
        return "\(at + 1)/\(todos.count) " + todos[at].text
    }
    private(set) var sessionModes = SessionModes()
    /// Every loaded turn, oldest first.
    private(set) var traces: [TurnTrace] = [] { didSet { historyRevision &+= 1 } }
    /// `approval/decided` outcome by tool call id.
    private(set) var approvalOutcomes: [String: String] = [:] { didSet { historyRevision &+= 1 } }
    /// Brief confirmation after a fork (「已在新对话中继续」…); the stream offers 「返回原对话」 beside it.
    private(set) var forkToast: String?

    @ObservationIgnored private var fileEvents: [HostDeliverable.ID: HostDeliverable] = [:]
    /// Turns with a `turn/end`, as `HostDeliverable.turnKey`: the main conversation shows several sessions, whose turn
    /// numbers overlap.
    private var finishedTurns = Set<String>()
    @ObservationIgnored private var traceLog: [Int: TraceEvent] = [:]
    @ObservationIgnored private var approvalCalls: [String: String] = [:]
    private var todoSeedSeq = -1
    private var todoEvents = false
    @ObservationIgnored private var projectionWatch: HarnessChannel?
    @ObservationIgnored private var projectionTask: Task<Void, Never>?
    @ObservationIgnored private var modesRead = UUID()

    /// Reads the files and the ended turns out of [events] of [segment] (the session the chat follows when nil).
    private func collectFiles(_ events: [Object], segment: String? = nil, historyChanged: Bool = false) {
        let segment = segment ?? connection?.sessionID ?? ""
        var changed = historyChanged
        for event in events {
            if event["type"] as? String == "turn/end", let turn = (event["data"] as? Object)?["turn"] as? Int {
                let key = HostDeliverable.turnKey(segment, turn)
                if finishedTurns.insert(key).inserted {
                    historyRevision &+= 1
                    if fileEvents.values.contains(where: { $0.turnKey == key }) { changed = true }
                }
            }
            for item in HostDeliverable.files(in: event, segment: segment) where fileEvents[item.id] != item {
                fileEvents[item.id] = item; changed = true
            }
        }
        guard changed, !fileEvents.isEmpty else { return }
        refreshDeliverables()
    }

    private func refreshDeliverables() {
        deliverables = HostDeliverable.visible(Array(fileEvents.values), finishedTurns: finishedTurns, workspace: workspace,
                                               steps: messages.compactMap { row in row.tool.map { (segmentKey(of: row), $0) } })
    }

    /// The session [row] came from, for keying it with its turn: an earlier segment of the main conversation, or the
    /// session the chat follows.
    func segmentKey(of row: Message) -> String { rowSegments[row.id] ?? connection?.sessionID ?? "" }

    /// Folds trace-relevant events (and approval outcomes); returns whether the traces need rebuilding.
    @discardableResult
    private func recordTrace(_ event: Object) -> Bool {
        guard let entry = TraceEvent(event) else { return false }
        switch entry.type {
        case "approval/asked":
            if let id = entry.approvalID, let call = entry.callID { approvalCalls[id] = call }
        case "approval/decided":
            if let id = entry.approvalID, let call = approvalCalls[id], let outcome = entry.outcome { approvalOutcomes[call] = outcome }
        default: break
        }
        guard traceLog[entry.seq] == nil else { return false }
        traceLog[entry.seq] = entry
        return true
    }

    /// Durable events folded into turn traces, as the conversation does (tests).
    static func traces(_ events: [Object]) -> [TurnTrace] { TraceEvent.traces(events.compactMap(TraceEvent.init).sorted { $0.seq < $1.seq }) }

    private func rebuildTraces() {
        traces = TraceEvent.traces(traceLog.values.sorted { $0.seq < $1.seq })
    }

    /// The tool call id inside a `ChatStep.id` (`turn/step/callId`).
    static func callID(of step: ChatStep) -> String {
        let parts = step.id.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
        return parts.count == 3 ? String(parts[2]) : step.id
    }

    /// A pending `approval/request` interaction for this tool call.
    func pendingApproval(for step: ChatStep) -> Object? {
        let call = Self.callID(of: step)
        return interactions.first { item in
            item["event"] as? String == "approval/request" && (item["request"] as? Object)?["callId"] as? String == call
        }
    }

    /// Whether the turn of [segment] (the session the chat follows when nil) has a `turn/end` in the loaded history.
    func turnEnded(_ turn: Int?, segment: String? = nil) -> Bool {
        turn.map { finishedTurns.contains(HostDeliverable.turnKey(segment ?? connection?.sessionID ?? "", $0)) } ?? false
    }

    func toolStatus(_ step: ChatStep, turn: Int?, segment: String? = nil) -> ToolStatus {
        switch step.state {
        case "ok", "error":
            if let outcome = approvalOutcomes[Self.callID(of: step)], outcome != "allowed-once" { return .denied }
            return step.state == "ok" ? .succeeded : .failed
        case "denied": return .denied
        case "cancelled": return .cancelled
        default:
            if pendingApproval(for: step) != nil { return .awaitingApproval }
            if turnEnded(turn, segment: segment) || phase == .offline { return .cancelled }
            return .running
        }
    }

    /// Set only when it changes: the shell and the screen show it, and every send clears it.
    var notice: String? {
        get {
            access(keyPath: \.notice)
            return storedNotice
        }
        set {
            guard newValue != storedNotice else { return }
            withMutation(keyPath: \.notice) { storedNotice = newValue }
        }
    }
    @ObservationIgnored private var storedNotice: String?
    private(set) var historySessionID = ""
    /// The conversation the rows on screen were read from, without the engine's address (it changes every launch and
    /// whenever the engine listens again).
    var historySession: String { historySessionID.split(separator: "/").last.map(String.init) ?? "" }
    private var historyFromEmbedded = false
    /// The conversation on this phone's engine the rows on screen come from while the engine's link is not there (the
    /// kept copy, or the link being made again): what draws in them (mini apps) draws as it will once it answers.
    var embeddedRowsSession: String? {
        guard connection?.sessionID.isEmpty ?? true else { return nil }
        if previewing { return PAKernel.storedCurrent }
        return historyFromEmbedded && !historySession.isEmpty ? historySession : nil
    }
    /// The composer's attachments, in order (the tray above the text).
    var attachments: [DraftAttachment] = []
    private(set) var connection: Harness?
    private var login: (address: String, token: String)?
    private(set) var title = "Pallas Agent"
    private(set) var needsModelSetup: Bool?
    private(set) var modelCatalog: HostModelCatalog?
    /// A message held because its model left the host's list (`unusableModel`). The chat opens the model sheet
    /// for it, and once a model the host offers is picked, the message goes with that model.
    struct HeldForModel: Equatable {
        let requestID: UUID
        let session: String
        let generation: UUID
        /// The conversation had no model of its own: it followed the default, which is the one gone.
        let followedDefault: Bool
        /// The gone model's short name, for the sheet.
        let model: String
    }
    private(set) var heldForModel: HeldForModel?
    /// Bumped to have the chat open the model sheet.
    private(set) var modelSheetRequest = 0
    @ObservationIgnored private var channelSync: (task: Task<Void, Error>, refreshesModels: Bool)?
    @ObservationIgnored private var catalogRead = 0
    @ObservationIgnored private var appliedCatalogRead = 0
    private var followsDefaultModel = true
    private(set) var modelName = ""
    private(set) var modelProvider = ""
    private(set) var modelEffort: String?
    /// The catalog's names (`provider/model` → `DeepSeek-V4.1-Flash`) on this connection.
    private(set) var modelNames: [String: String] = [:]
    /// What the composer pill shows: the catalog's name when known, as DSH's does.
    var modelLabel: String {
        needsModelSetup == true ? "" : ModelName.display(modelNames[modelProvider + "/" + modelName] ?? modelName, provider: modelProvider)
    }

    /// The model a conversation's next request goes to; nil while it follows the default. A choice made before the
    /// first message is `pending` until a request uses it.
    static func model(in projection: Any?) -> Object? {
        let selection = projection as? Object
        return selection?["pending"] as? Object ?? selection?["next"] as? Object ?? selection?["lastUsed"] as? Object
    }

    private func applyModel(_ selection: Object?, isDefault: Bool = false) {
        followsDefaultModel = isDefault || selection == nil
        modelName = selection?["model"] as? String ?? ""
        modelProvider = selection?["provider"] as? String ?? ""
        modelEffort = ModelPick.clientEffort(selection?["reasoningEffort"] as? String, for: modelProvider)
    }

    private func readModelCatalog(on host: Harness) async throws {
        guard connection === host else { throw CancellationError() }
        catalogRead += 1
        let read = catalogRead
        let data = try await host.rpc("session/modelCatalog", args: [:])
        try Task.checkCancellation()
        guard connection === host else { throw CancellationError() }
        guard read > appliedCatalogRead else { return }
        appliedCatalogRead = read
        let catalog = HostModelCatalog(data)
        modelCatalog = catalog
        needsModelSetup = catalog.channels.allSatisfy { $0.models.isEmpty }
        modelNames = Dictionary(catalog.channels.flatMap(\.models).map { ($0.channel + "/" + $0.model, $0.name) },
                                uniquingKeysWith: { first, _ in first })
        guard followsDefaultModel, messages.isEmpty, let fallback = catalog.fallback,
              catalog.channels.flatMap(\.models).contains(where: { $0.channel == fallback.channel && $0.model == fallback.model }) else { return }
        applyModel(data["default"] as? Object, isDefault: true)
    }

    func refreshModelCatalog(on host: Harness) async {
        try? await readModelCatalog(on: host)
    }

    /// The local routes write the same settings revision. Finish an earlier sync before
    /// applying the current credentials and model lists, including changes saved mid-refresh.
    /// False when nothing was synced. With the device locked the keychain gives no answer about any sign-in
    /// or key, so the routes stay as the engine has them until it is unlocked.
    @discardableResult
    func syncModelChannels(on host: Harness, refreshModels: Bool = false) async throws -> Bool {
        guard host.usesEmbeddedEngine, connection === host else { return false }
        guard UIApplication.shared.isProtectedDataAvailable else { return false }
        if refreshModels, let current = channelSync, current.refreshesModels {
            try await current.task.value
            return true
        }
        let previous = channelSync?.task
        let task = Task {
            _ = await previous?.result
            guard connection === host, !Task.isCancelled else { throw CancellationError() }
            var accountError: Error?
            var described = try? await host.rpc("settings/describe", args: [:])
            do {
                if try await ChatGPTChannel.sync(to: host, refreshModels: refreshModels, described: described) {
                    described = nil
                }
            }
            catch { accountError = error }
            guard connection === host, !Task.isCancelled else { throw CancellationError() }
            do { if try await LocalModelChannel.sync(to: host, described: described) { described = nil } }
            catch { if accountError == nil { accountError = error } }
            guard connection === host, !Task.isCancelled else { throw CancellationError() }
            do { if try await AppleCloudChannel.sync(to: host, described: described) { described = nil } }
            catch { if accountError == nil { accountError = error } }
            guard connection === host, !Task.isCancelled else { throw CancellationError() }
            try await ThirdPartyChannel.sync(ThirdPartyProviders.load(), to: host, refreshModels: refreshModels, described: described)
            if let accountError { throw accountError }
        }
        channelSync = (task, refreshModels)
        defer { if channelSync?.task == task { channelSync = nil } }
        try await task.value
        return true
    }

    /// Reload what can actually be selected. A connected computer owns its own catalog.
    func reloadAvailableModels(on host: Harness) async throws {
        if host.usesEmbeddedEngine {
            if modelCatalog == nil { await refreshModelCatalog(on: host) }
            do { try await syncModelChannels(on: host, refreshModels: true) }
            catch {
                // Another provider may have updated successfully.
                await refreshModelCatalog(on: host)
                throw error
            }
        }
        try await readModelCatalog(on: host)
    }

    /// Only an explicit save or an unusable default may change the host default.
    /// The persisted request survives offline saves and partial failures.
    func applyPendingModelActivation(on host: Harness) async throws {
        guard let request = ThirdPartyProviders.pendingActivation else {
            // Repair the old first-provider setup only when there is one unambiguous candidate
            // and the host's existing default is absent from its usable catalog.
            let providers = ThirdPartyProviders.configured()
            if providers.count == 1, let provider = providers.first {
                try await activateConfiguredModel(on: host, provider: provider.id, model: provider.model, explicit: false)
            }
            try await settleAppleCloud(on: host)
            return
        }
        guard ThirdPartyProviders.configured().contains(request.provider) else {
            ThirdPartyProviders.finishActivation(request); return
        }
        try await activateConfiguredModel(on: host, provider: request.provider.id,
                                          model: request.provider.model, explicit: request.explicit)
        guard connection === host, !Task.isCancelled else { return }
        ThirdPartyProviders.finishActivation(request)
    }

    /// Apple's cloud model needs no account, so it answers while nothing else is set up; the first account or key
    /// added after that takes its place as the default. A default the person picked stays as it is.
    func settleAppleCloud(on host: Harness) async throws {
        guard connection === host, host.usesEmbeddedEngine, AppleCloudModel.state == .ready || AppleCloudChannel.automatic else { return }
        let catalog = HostModelCatalog(try await host.rpc("session/modelCatalog", args: [:]))
        guard connection === host, !Task.isCancelled else { return }
        let own = catalog.channels.first { $0.id != AppleCloudChannel.route && !$0.models.isEmpty }
        if let model = own?.models.first {
            guard AppleCloudChannel.automatic else { return }
            if catalog.fallback?.channel == AppleCloudChannel.route {
                try await activateConfiguredModel(on: host, provider: model.channel, model: model.model, explicit: true)
            }
            AppleCloudChannel.automatic = false
        } else if catalog.failedChannels.isEmpty, catalog.channels.contains(where: { $0.id == AppleCloudChannel.route }),
                  catalog.fallback?.channel != AppleCloudChannel.route, UserDefaults.standard.bool(forKey: Onboarding.doneKey),
                  !ChatGPTAccount.shared.signedIn, !DeepSeekAccount.shared.signedIn, ThirdPartyProviders.load().isEmpty {
            try await activateConfiguredModel(on: host, provider: AppleCloudChannel.route, model: AppleCloudChannel.model, explicit: false)
            AppleCloudChannel.automatic = true
        }
    }

    func applyPendingAccountActivations(on host: Harness) async throws {
        guard connection === host, host.usesEmbeddedEngine else { return }
        if AppleCloudChannel.pendingActivation, AppleCloudModel.state == .ready {
            try await activateConfiguredModel(on: host, provider: AppleCloudChannel.route, model: AppleCloudChannel.model, explicit: true)
            AppleCloudChannel.pendingActivation = false
        }
        let chatGPT = ChatGPTAccount.shared
        if chatGPT.signedIn, chatGPT.pendingActivation, let model = chatGPT.preferredModel {
            try await activateConfiguredModel(on: host, provider: ChatGPTChannel.route, model: model, explicit: true)
            chatGPT.pendingActivation = false
        }
    }

    static func shouldActivateModel(explicit: Bool, current: HostModelDefault, catalog: HostModelCatalog) -> Bool {
        explicit || !catalog.channels.flatMap(\.models).contains { $0.channel == current.provider && $0.model == current.model }
    }

    func activateConfiguredModel(on host: Harness, provider: String, model: String, explicit: Bool) async throws {
        let session = host.sessionID
        let generation = host.sessionGeneration
        let catalog = HostModelCatalog(try await host.rpc("session/modelCatalog", args: [:]))
        let settings = try await HostModelDefaultSettings.read(host)
        guard connection === host, !Task.isCancelled else { throw CancellationError() }
        guard Self.shouldActivateModel(explicit: explicit, current: settings.value, catalog: catalog) else { return }
        guard let option = catalog.channels.flatMap(\.models).first(where: { $0.channel == provider && $0.model == model }) else {
            throw HostError(String(localized: "接入已保存，但模型尚不可用。请检查配置后重新保存。"))
        }
        let desired = HostModelDefault(provider: provider, model: model, effort: option.effort(keeping: nil))
        if settings.value != desired { _ = try await settings.save(desired, on: host) }
        guard connection === host, !Task.isCancelled else { throw CancellationError() }
        if host.sessionID == session && host.sessionGeneration == generation, !switchingSession, messages.isEmpty, phase == .ready {
            try await selectModel(on: host, provider: desired.provider, model: desired.model, effort: desired.effort)
        }
        await refreshModelCatalog(on: host)
    }

    func selectModel(on host: Harness, provider: String, model: String, effort requestedEffort: String?) async throws {
        guard connection === host else { throw HostError(String(localized: "对话已经换了，重新打开再试。")) }
        let session = host.sessionID
        let generation = host.sessionGeneration
        let effort = ModelPick.clientEffort(requestedEffort, for: provider)
        var request: Object = ["sessionId": host.sessionID, "provider": provider, "model": model]
        if let effort { request["reasoningEffort"] = effort }
        let reply = try await host.call("session/selectModel", request)
        guard connection === host && host.sessionID == session && host.sessionGeneration == generation, let selected = reply["selected"] as? Object,
              selected["provider"] as? String == provider, selected["model"] as? String == model,
              effort == nil || selected["reasoningEffort"] as? String == effort else {
            throw HostError(String(localized: "没收到确认，模型可能没切换。重新打开看看。"))
        }
        applyModel(selected)
        Task { await refreshModelCatalog(on: host) }
    }
    private(set) var workspace = ""
    private(set) var preparingPhoneCommand = false
    private var pendingTools = Set<String>()
    func isToolRunning(_ step: ChatStep) -> Bool { phase == .replying && pendingTools.contains(step.id) }
    var actions: [ChatStep] { messages.compactMap(\.tool) }

    private(set) var forkParent: String?
    private(set) var forking = false

    private(set) var stopRequest: UUID?
    /// The reply the person stopped, kept as it stood at the tap. Words still on their way then are not added to it.
    private var stoppedReply: UUID?
    /// 「已停止」 put up at the tap when no words were being written; the host's own notice takes its place.
    private var stopNotice: UUID?
    /// Until the stopped turn ends, or this long after the tap, what streams in belongs to the stopped turn: dropped.
    @ObservationIgnored private var dropStreamUntil = Date.distantPast
    /// What the engine said while a message just sent was flying up, waiting for it to land.
    @ObservationIgnored private var landingQueue: [(host: Harness, item: Object)] = []
    /// What the composer holds. Keys typed into the field do not republish the conversation (that redrew
    /// every message on each key); only text set from code, and the field turning empty or not, do.
    var draft: String {
        get { activeDraft.text }
        set { activeDraft.text = newValue; draftEdits &+= 1; noteDraftEmptiness() }
    }
    var replyQuote: String? { didSet { if replyQuote == nil { replyQuoteMine = false } } }
    /// What is being answered is the person's own message.
    var replyQuoteMine = false
    private(set) var deliveryGeneration = UUID()

    @discardableResult
    func changeDeliveryRoute() -> UUID {
        deliveryGeneration = UUID()
        replacedDraft = nil
        return deliveryGeneration
    }

    struct DraftAddress: Hashable {
        let scope: String
        let session: String?

        init(scope: String, session: String?) {
            self.scope = scope
            self.session = session?.isEmpty == false ? session : nil
        }
    }
    private(set) var returnedDraftRevision = 0
    private var returnedDrafts: [DraftAddress: [(text: String, files: [DraftAttachment], submitted: Bool, quote: String?)]] = [:]
    private var replacedDraft: (original: DraftAddress, replacement: DraftAddress)?

    func keepUnsent(_ text: String, _ files: [DraftAttachment], for address: DraftAddress, submitted: Bool = true, quote: String? = nil) {
        guard !text.isEmpty || !files.isEmpty || quote != nil else { return }
        returnedDrafts[address, default: []].append((text, files, submitted, quote))
        returnedDraftRevision &+= 1
    }

    func parkComposer(for address: DraftAddress) {
        keepUnsent(draft, attachments, for: address, submitted: false, quote: replyQuote)
        replyQuote = nil
        draft = ""
        attachments = []
    }

    func restoreUnsent(scope: String) {
        guard let host = connection, phase == .ready || phase == .replying else { return }
        let current = DraftAddress(scope: scope, session: host.sessionID)
        var addresses = [current]
        if let replacedDraft, replacedDraft.replacement == current { addresses.insert(replacedDraft.original, at: 0) }
        if messages.isEmpty { addresses.append(DraftAddress(scope: scope, session: nil)) }
        let pending = addresses.flatMap { returnedDrafts.removeValue(forKey: $0) ?? [] }
        guard !pending.isEmpty else { return }
        for submitted in [false, true] {
            let group = pending.filter { $0.submitted == submitted }
            guard !group.isEmpty else { continue }
            let single = group.count == 1 ? group.first : nil
            let text = single?.text ?? group.map { AppPrompts.reply($0.text, quoting: $0.quote) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
            if submitted { returnToComposer(text, group.flatMap(\.files), quote: single?.quote) }
            else { mergeIntoComposer(text, group.flatMap(\.files), submitted: false, quote: single?.quote) }
        }
    }

    func returnToComposer(_ text: String, _ files: [DraftAttachment], quote: String? = nil) {
        mergeIntoComposer(text, files, quote: quote)
        notice = String(localized: "排队的消息没有发出，已放回输入框。")
    }

    private func mergeIntoComposer(_ incoming: String, _ files: [DraftAttachment], submitted: Bool = true, quote: String? = nil) {
        var text = incoming
        if draft.isEmpty && replyQuote == nil {
            replyQuote = quote
        } else if !incoming.isEmpty || quote != nil {
            // When two independent drafts meet, each excerpt stays with its own reply.
            if let current = replyQuote {
                let prefix = activeDraft.returnedText
                draft = AppPrompts.reply(draft, quoting: current)
                if !prefix.isEmpty { activeDraft.returnedText = AppPrompts.reply(prefix, quoting: current) }
                replyQuote = nil
            }
            text = AppPrompts.reply(incoming, quoting: quote)
        }
        if !text.isEmpty {
            let previous = activeDraft.returnedText
            var newer = draft.dropFirst(previous.count)
            if !previous.isEmpty, newer.hasPrefix("\n\n") { newer = newer.dropFirst(2) }
            let returned = [previous, text].filter { !$0.isEmpty }.joined(separator: "\n\n")
            draft = newer.isEmpty ? returned : returned + "\n\n" + newer
            if submitted { activeDraft.returnedText = returned }
        }
        if !files.isEmpty {
            let previous = attachments.filter { activeDraft.returnedFiles.contains($0.id) }
            var ids = Set(previous.map(\.id))
            let returned = files.filter { ids.insert($0.id).inserted }
            attachments = previous + returned + attachments.filter { !ids.contains($0.id) }
            if submitted { activeDraft.returnedFiles = ids }
        }
    }

    // Queue only within this delivery route. A new host or conversation can send immediately.
    @ObservationIgnored private var composerQueue: (route: UUID, last: UUID, task: Task<Void, Never>)?

    func enqueueComposerSend(_ operation: @escaping @MainActor () async -> Void) {
        let route = deliveryGeneration, id = UUID()
        let previous = composerQueue?.route == route ? composerQueue?.task : nil
        let task = Task { @MainActor in
            await previous?.value
            await operation()
            if composerQueue?.last == id { composerQueue = nil }
        }
        composerQueue = (route, id, task)
    }

    struct QueuedMessage: Identifiable {
        let id = UUID()
        let route: UUID
        let text: String
        let starting: Bool
        let interrupt: Bool
        fileprivate let restore: () -> Void
    }
    private var interruptSending: (id: UUID, route: UUID)?
    private(set) var queuedMessages: [QueuedMessage] = []

    func queueMessage(_ text: String, files: [DraftAttachment], address: DraftAddress, starting: Bool = false, interrupt: Bool = false, quote: String? = nil) -> UUID {
        let route = deliveryGeneration
        let prompt = AppPrompts.reply(text, quoting: quote)
        let item = QueuedMessage(route: route, text: prompt.isEmpty ? String(localized: "附件") : prompt, starting: starting, interrupt: interrupt) { [weak self] in
            guard let self else { return }
            if deliveryGeneration == route { returnToComposer(text, files, quote: quote) } else { keepUnsent(text, files, for: address, quote: quote) }
        }
        if interrupt, let index = queuedMessages.firstIndex(where: { !$0.interrupt }) { queuedMessages.insert(item, at: index) }
        else { queuedMessages.append(item) }
        return item.id
    }

    func dequeue(_ id: UUID) { if isQueued(id) { queuedMessages.removeAll { $0.id == id } } }
    func isQueued(_ id: UUID) -> Bool { queuedMessages.contains { $0.id == id } }
    func cancelQueued(_ id: UUID) {
        guard let item = queuedMessages.first(where: { $0.id == id }) else { return }
        dequeue(id)
        item.restore()
    }

    func enqueueOnlineSend(_ text: String, attachments: [DraftAttachment], how: SendHow,
                           returningTo address: DraftAddress, quote: String? = nil, onDequeue: @escaping () -> Void = {}) {
        let route = deliveryGeneration, host = connection, session = host?.sessionGeneration
        let targetTurn = turnEndRevision
        let id = how == .queue || how == .interrupt ? queueMessage(text, files: attachments, address: address, interrupt: how == .interrupt, quote: quote) : nil
        let operation: @MainActor () async -> Void = { [self] in
            @MainActor func sameConversation() -> Bool { deliveryGeneration == route && connection === host && host?.sessionGeneration == session }
            @MainActor func hasPriorityAhead() -> Bool {
                if let active = interruptSending, active.route == route { return active.id != id }
                guard let first = queuedMessages.first(where: { $0.route == route && $0.interrupt }) else { return false }
                return first.id != id
            }
            var requestedStop = false
            if how != .steer {
                for _ in 0..<1200 {
                    if let id, !isQueued(id) { onDequeue(); return }
                    guard sameConversation(), phase == .replying || hasPriorityAhead() else { break }
                    if how == .interrupt, !hasPriorityAhead(), !requestedStop, targetTurn == turnEndRevision {
                        requestedStop = true
                        await stopTurn()
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            if let id, !isQueued(id) { onDequeue(); return }
            // Keep an interrupt's priority during asynchronous preparation of the new turn.
            if let id {
                if how == .interrupt { interruptSending = (id, route) }
                dequeue(id)
            }
            defer { if let id, interruptSending?.id == id { interruptSending = nil }; onDequeue() }
            guard sameConversation() else { keepUnsent(text, attachments, for: address, quote: quote); return }
            if hasPriorityAhead(), how != .steer { returnToComposer(text, attachments, quote: quote); return }
            await send(text, attachments: attachments, steer: how == .steer && phase == .replying, returningTo: address, quote: quote)
        }
        if how == .interrupt { Task { await operation() } } else { enqueueComposerSend(operation) }
    }

    private final class ComposerDraft {
        // Consecutive returns belong ahead of newer typing, in their original queue order.
        var returnedText = ""
        var returnedFiles: Set<UUID> = []
        var text = "" {
            didSet { if !text.hasPrefix(returnedText) { returnedText = "" } }
        }
    }
    private var activeDraft = ComposerDraft()
    // Each editor owns its draft across the handover, including uncommitted IME input.
    // A refused create leaves the original draft in place and keeps the new draft for retry.
    private var newDraft = ComposerDraft()
    private var editorDraft: ComposerDraft { creatingSession ? newDraft : activeDraft }
    var draftID: ObjectIdentifier { ObjectIdentifier(editorDraft) }
    /// Bumped when code sets the draft, so the field picks the new text up.
    private(set) var draftEdits = 0
    var referencesRequested = false
    /// Nothing but blanks in the field.
    private(set) var draftIsEmpty = true
    /// The field's own binding: typing goes here.
    var typedDraft: Binding<String> {
        let edited = editorDraft
        return Binding(get: { edited.text }, set: { [weak self] value in
            edited.text = value
            if self?.activeDraft === edited { self?.noteDraftEmptiness() }
        })
    }
    private func noteDraftEmptiness() {
        let empty = activeDraft.text.allSatisfy(\.isWhitespace)
        if empty != draftIsEmpty { draftIsEmpty = empty }
    }
    private var turnInputs: Int?

    enum BranchAction { case fork, edit, retry }

    private var retryPrompt: Message? {
        messages.dropLast().last { $0.outgoing || !$0.text.isEmpty }
    }

    /// The chat shows the main conversation (one of its segments) rather than a side conversation.
    var isMainThread: Bool { PAKernel.isSegment(connection?.sessionID) }

    /// The main conversation of the other device the chat is connected to (its own Pallas), as that device said when
    /// the person switched to it; set by the shell.
    var deviceMain: String?
    /// Every segment of it, oldest first: what scrolling up goes on to, as on this phone.
    var deviceSegments: [String] = []
    /// That device's name as it calls itself (「Mac Studio」), for the header.
    var deviceName: String?
    /// The chat shows another device's main conversation: the header draws its Pallas, named after the device.
    var isDeviceMain: Bool {
        guard let host = connection, !host.usesEmbeddedEngine else { return false }
        return isDeviceSegment(host.sessionID)
    }
    private func isDeviceSegment(_ id: String) -> Bool { !id.isEmpty && (id == deviceMain || deviceSegments.contains(id)) }
    /// The same while its link is being made again: the page stays that conversation's.
    var showsDeviceMain: Bool {
        if let session = connection?.sessionID, !session.isEmpty { return isDeviceMain }
        return !historyFromEmbedded && isDeviceSegment(historySession)
    }
    /// A main conversation, this phone's or another device's: one line that goes back through its segments.
    var isMain: Bool { isMainThread || isDeviceMain }

    private func isSegment(_ id: String) -> Bool { PAKernel.isSegment(id) || isDeviceSegment(id) }

    /// The main conversation's segments before [id], newest first.
    private func earlierSegments(than id: String) -> [String] {
        guard isDeviceMain else { return PAKernel.earlierSegments(than: id) }
        guard let index = deviceSegments.firstIndex(of: id) else { return [] }
        return Array(deviceSegments[..<index].reversed())
    }

    /// 别记这段: offered on the person's own sent messages on 本机.
    func canForget(_ row: Message) -> Bool {
        guard mayForget(row) else { return false }
        switch phase {
        case .ready: return true
        // The turn still being answered waits: its reply lands after the stretch that would be forgotten.
        case .replying: return messages.last(where: { $0.outgoing && $0.sequence != nil })?.id != row.id
        case .offline, .connecting: return false
        }
    }

    /// What 别记这段 needs of [row] itself, whatever the conversation is doing now. A reply starting or ending leaves it
    /// alone, so the rows are not drawn again for that; the row's menu asks `canForget` when it opens.
    func mayForget(_ row: Message) -> Bool {
        PAKernel.present && UserDefaults.standard.bool(forKey: "embeddedHostSelected") && row.outgoing && row.sequence != nil
            && !botSession && !previewing && session(of: row) != nil
    }

    /// The conversation [row] was said in: for the main conversation's rows read in from an earlier segment, that
    /// segment; else the one the chat follows. Nil for rows handed over from another device (no place here).
    func session(of row: Message) -> String? {
        if let tagged = rowSegments[row.id] { return tagged.hasPrefix(Self.carriedPrefix) ? nil : tagged }
        return connection?.sessionID
    }

    /// Memory forgets what it learned from [row]'s turn (from that message up to the next one the person
    /// sent) and the review never reads it again; the messages stay on screen.
    func forget(_ row: Message) async {
        guard canForget(row), let session = self.session(of: row), !session.isEmpty, let from = row.sequence else { return }
        // Sequence numbers count within one segment: only rows of [row]'s own segment bound the stretch.
        let own = messages.filter { self.session(of: $0) == session }
        let later = own.drop { $0.id != row.id }.dropFirst().first { $0.outgoing && $0.sequence != nil }?.sequence
        // Up to the next message the person sent, or, for the newest one, up to what is there now: an open
        // range would also keep everything said later in this conversation out of memory.
        guard let through = later.map({ $0 - 1 }) ?? own.compactMap(\.sequence).max() else { return }
        do {
            try await PAKernel.forget(session: session, from: from, to: max(from, through))
            forkToast = String(localized: "这段不会再进记忆")
        } catch { notice = Self.describe(error) }
    }

    /// 带回主对话 is offered on a finished reply of a side conversation on 本机, once the main conversation exists.
    func canBringBack(_ row: Message) -> Bool {
        UserDefaults.standard.bool(forKey: "embeddedHostSelected") && !isMainThread && !botSession && !row.outgoing && !previewing
            && row.sequence != nil && row.text.contains(where: { !$0.isWhitespace }) && PAKernel.hasMainThread
    }

    /// Puts [row]'s text into the main conversation as the person's message, naming this conversation.
    func bringBack(_ row: Message) async {
        do {
            try await PAKernel.bring(AppPrompts.bringBack(title: title, reply: row.text))
            forkToast = String(localized: "已带回主对话")
        } catch { notice = Self.describe(error) }
    }

    func canBranch(_ action: BranchAction, at row: Message) -> Bool {
        !forking && !switchingSession && phase == .ready && mayBranch(action, at: row)
    }

    /// What [action] needs of [row] and the messages around it, whatever the conversation is doing now. A reply starting
    /// or ending leaves it alone, so the rows are not drawn again for that; the row's menu asks `canBranch` when it opens.
    func mayBranch(_ action: BranchAction, at row: Message) -> Bool {
        guard !botSession, let sequence = row.sequence else { return false }
        // The main conversation stays one line: no 另开对话 and no editing in place; 重新回答 sends the
        // same words again in it (without pictures, which only a fork could bring back).
        if isMain, action != .retry { return false }
        switch action {
        case .fork: return !row.outgoing && !row.text.isEmpty
        case .edit: return row.outgoing && sequence > 0 && row.prompt != nil
        case .retry:
            guard messages.last?.id == row.id, !row.outgoing, turnInputs == 1,
                  !row.text.isEmpty, let question = retryPrompt else { return false }
            // Image bytes come back from the host (session/attachment); file contents do not.
            return question.outgoing && question.files.isEmpty && (question.prompt?.isEmpty == false || !question.images.isEmpty) && (question.sequence ?? 0) > 0
        }
    }

    func branch(_ action: BranchAction, at row: Message) async {
        guard canBranch(action, at: row), let host = connection, let login,
              messages.contains(where: { $0.id == row.id }) else { return }
        if isMain {
            guard action == .retry, let question = retryPrompt, let prompt = question.prompt, question.images.isEmpty else { return }
            await send(prompt)
            return
        }
        let session = host.sessionID
        let generation = host.sessionGeneration
        let target = action == .retry ? retryPrompt : row
        guard let target, let sequence = target.sequence else { return }
        forking = true
        do {
            // 重新回答 sends the same images again; 编辑后重发 puts them back in the tray.
            var images: [DraftAttachment] = []
            if action != .fork {
                for (index, ref) in target.images.enumerated() {
                    do { images.append(.echoed(ref, data: try await host.imageData(ref), index: index)) }
                    catch { throw HostError(String(localized: "没能读回原消息的图片。")) }
                }
                guard connection === host && host.sessionID == session && host.sessionGeneration == generation else { return }
            }
            if action != .fork {
                let state = try await host.call("session/state", ["sessionId": host.sessionID])
                guard connection === host && host.sessionID == session && host.sessionGeneration == generation else { return }
                guard state["running"] as? Bool == false,
                      state["queue"] is NSNull || (state["queue"] as? [Object])?.isEmpty == true,
                      action != .retry || (messages.last?.id == row.id && turnInputs == 1) else {
                    throw HostError(String(localized: "这个对话还在进行或有排队的消息，稍后再试。"))
                }
            }
            let boundary = action == .fork ? sequence : sequence - 1
            let result = try await host.call("session/fork", ["sessionId": host.sessionID, "atSeq": boundary])
            guard connection === host && host.sessionID == session && host.sessionGeneration == generation else { return }
            guard let child = result["sessionId"] as? String, !child.isEmpty, child != host.sessionID else {
                throw HostError(String(localized: "没能另开对话，稍后再试。"))
            }
            let parent = host.sessionID
            branchingSession = true
            defer { branchingSession = false }
            disconnect()
            forkParent = parent
            await connect(address: login.address, token: login.token, existing: child) {
                switch action {
                case .fork: self.forkToast = String(localized: "已另开对话，原对话还在")
                case .retry: self.forkToast = String(localized: "已在新对话里重新回答，原对话还在")
                case .edit: self.forkToast = String(localized: "已在新对话里打开，原对话还在")
                }
                if let prompt = target.prompt {
                    if action == .edit {
                        let answer = AppPrompts.replyParts(in: prompt)
                        self.draft = answer?.words ?? prompt; self.attachments = images; self.replyQuote = answer?.quote
                        if !target.files.isEmpty { self.forkToast = String(localized: "已在新对话里打开，文件需重新添加") }
                    }
                    if action == .retry { await self.send(prompt, attachments: images) }
                }
            }
        } catch {
            if connection === host && host.sessionID == session && host.sessionGeneration == generation { forking = false; notice = Self.describe(error) }
        }
    }

    func dismissForkToast() { forkToast = nil }

    private(set) var botSession = false

    /// The page is sliding back from under the sidebar until then: a conversation opened meanwhile is asked for once it is
    /// there. Laying its rows out took the slide's frames.
    @ObservationIgnored var landsAt = Date.distantPast

    private enum SessionSwitch { case creating, opening }
    private var sessionSwitch: SessionSwitch?
    var switchingSession: Bool { sessionSwitch != nil }
    var creatingSession: Bool { sessionSwitch == .creating }

    @discardableResult
    func openSession(_ requested: String?, bot: Bool = false, initialDraft: String? = nil, workspace: String? = nil) async -> Bool {
        guard let host = connection, phase == .ready || phase == .replying, !switchingSession, !forking else { return false }
        // An ended segment of the main conversation (a notification, a remembered id) opens its current one.
        var id = requested
        if let asked = requested, PAKernel.isSegment(asked), let current = PAKernel.currentSegment, current != asked { id = current }
        changeDeliveryRoute()
        if id == nil, let initialDraft { newDraft.text = initialDraft }
        sessionSwitch = id == nil ? .creating : .opening
        notice = nil
        let started = Date()
        defer { if connection === host { sessionSwitch = nil } }
        let landing = landsAt.timeIntervalSinceNow
        if landing > 0 {
            try? await Task.sleep(for: .seconds(landing))
            guard connection === host else { return false }
        }
        do {
            let snapshot = try await host.switchSession(existing: id, workspace: workspace)
            guard connection === host else { return false }
            // The host-wide interaction subscription stays alive. Relinquish approvals owned
            // by the old screen so they can be delivered again when that session is reopened.
            let oldInteractions = interactions.compactMap { $0["eventId"] as? String }
            let client = eventClient
            resetSessionState(draft: id == nil ? newDraft : ComposerDraft())
            if id == nil { newDraft = ComposerDraft() }
            if !client.isEmpty, !oldInteractions.isEmpty {
                Task {
                    for event in oldInteractions {
                        _ = try? await host.rpcValue("$events/result", args: ["clientId": client, "eventId": event,
                                                                          "outcome": ["kind": "next"]])
                    }
                }
            }
            botSession = bot
            applySnapshot(snapshot, on: host)
            if id != nil, let initialDraft { draft = initialDraft }
            Log.connection.notice("session switch ready ms=\(Int(Date().timeIntervalSince(started) * 1000), privacy: .public)")
            return true
        } catch {
            guard connection === host else { return false }
            notice = Self.describe(error)
            return false
        }
    }
    private(set) var interactions: [Object] = [] { didSet { historyRevision &+= 1 } }
    private var eventClient = ""

    /// Answers an event held in the inbox (it belongs to a conversation the chat does not show).
    private func answerHeld(_ id: String, outcome: Object, on host: Harness) async -> Bool {
        do {
            _ = try await host.rpcValue("$events/result", args: ["clientId": eventClient, "eventId": id, "outcome": outcome])
            // The one answering hears no cancel for it: when it is the open conversation's own, its card goes here.
            if connection === host { interactions.removeAll { $0["eventId"] as? String == id } }
            return true
        } catch { notice = Self.describe(error); return false }
    }

    func answer(_ id: String, outcome: Object) async {
        guard let host = connection else { return }
        do {
            _ = try await host.rpcValue("$events/result", args: ["clientId": eventClient, "eventId": id, "outcome": outcome])
            if connection === host { interactions.removeAll { $0["eventId"] as? String == id } }
        } catch { if connection === host { notice = Self.describe(error) } }
    }

    /// 「以后都跳过权限」: 跳过权限 (danger-full-access) as in 设置 › 权限, so the engine and the app's own steps stop
    /// asking as that preset says, and answers what is pending now.
    func skipPermissions() async {
        guard let host = connection, !host.sessionID.isEmpty else { return }
        do {
            try await HostPermissionState.choose("danger-full-access", on: host, session: host.sessionID)
            guard connection === host else { return }
            await refreshSessionModes()
        } catch { if connection === host { notice = Self.describe(error) } }
    }

    /// The modes of this conversation changed while it is open. 跳过权限 turned on (here, or in 设置 › 权限) also allows
    /// what it is already waiting on.
    private func take(_ modes: SessionModes) {
        let turnedOn = modes.skips && sessionModes.preset != nil && !sessionModes.skips
        sessionModes = modes
        guard turnedOn else { return }
        for item in interactions where item["event"] as? String == "approval/request" {
            if let id = item["eventId"] as? String { Task { await answer(id, outcome: ["kind": "result", "value": "allowed-once"]) } }
        }
    }

    private func interaction(_ item: Object, host: Harness) async {
        if item["type"] as? String == "ready" { eventClient = item["clientId"] as? String ?? ""; return }
        guard let id = item["eventId"] as? String else { return }
        switch item["type"] as? String {
        case "cancel":
            interactions.removeAll { $0["eventId"] as? String == id }
        case "waterfall":
            let asks = ["approval/request", "user-questions/request"].contains(item["event"] as? String ?? "")
            if item["agentId"] as? String == host.sessionID, asks {
                interactions.removeAll { $0["eventId"] as? String == id }
                interactions.append(item)
            } else { await answer(id, outcome: ["kind": "next"]) }
        default: break
        }
    }

    private(set) var hasOlder = false
    /// How many older messages scrolling up fetches at a time: fewer from another device, over its link.
    private static func olderPage(_ host: Harness) -> Int { host.usesEmbeddedEngine ? 100 : 30 }
    private(set) var loadingOlder = false
    private var firstSequence = 0
    private var cut = 0
    /// This conversation's own history has more above what is shown.
    private var ownOlder = false
    /// What sharing waits for: this conversation's own history, without the main conversation's earlier segments.
    var hasOwnOlder: Bool { ownOlder }
    /// Main conversation: the segments still to read above this one's history, newest first, and the
    /// one being read (where its next page ends, its cursor, whether it has more).
    private var olderSegments: [String] = []
    private var segmentPage: (session: String, before: Int, cursor: Int, more: Bool)?
    /// Taken-over segments whose handed rows are already on screen (above the segment).
    private var carriedShown: Set<String> = []
    /// Row segment of the rows a segment was handed: "carried:<segment>". No separator is drawn above them.
    static let carriedPrefix = "carried:"
    private func pagePosition(_ data: Object) {
        let events = (data["records"] as? [Object] ?? []).compactMap { $0["event"] as? Object }
        let first = events.compactMap { $0["seq"] as? Int }.min()
        ownOlder = data["hasMore"] as? Bool == true && first != nil
        if let first { firstSequence = first }
        segmentPage = nil
        carriedShown = []
        olderSegments = connection.map { earlierSegments(than: $0.sessionID) } ?? []
        updateHasOlder()
    }

    /// The segment read last (the one the chat follows until paging leaves it) still has the rows it was handed
    /// by another device to show above it.
    private var carriedPending: Bool {
        guard let done = segmentPage?.session ?? connection?.sessionID, segmentPage?.more != true else { return false }
        return !carriedShown.contains(done) && PAKernel.segmentReason(done) == "handover"
    }

    private func updateHasOlder() {
        let older = ownOlder || segmentPage?.more == true || carriedPending || !olderSegments.isEmpty
        if older != hasOlder { hasOlder = older }
    }

    /// One page from the main conversation's earlier segments, once this segment's own history is read. A segment
    /// taken over from another device has the exchanges it was handed above it, before the segments before it.
    private func loadOlderSegment(on host: Harness) async throws {
        if carriedPending, let done = segmentPage?.session ?? connection?.sessionID {
            carriedShown.insert(done)
            keepingEarlier = false
            let rows = try await carriedRows(of: done)
            if !rows.isEmpty { messages = rows + messages }
            updateHasOlder()
            return
        }
        let session: String
        let page: Object
        let cursor: Int
        if let reading = segmentPage, reading.more {
            session = reading.session
            cursor = reading.cursor
            page = try await host.call("session/page", ["address": ["kind": "session", "sessionId": session],
                "beforeSeq": reading.before, "throughSeq": cursor, "maxMessages": Self.olderPage(host)])
        } else {
            guard !olderSegments.isEmpty else { updateHasOlder(); return }
            session = olderSegments.removeFirst()
            page = try await host.snapshot(session: session, maxMessages: Self.olderPage(host))
            cursor = page["cursor"] as? Int ?? 0
        }
        let before = segmentPage?.session == session ? segmentPage?.before ?? Int.max : Int.max
        let (events, more) = try Self.olderEvents(in: page, before: before)
        let known = Set(messages.map(\.id))
        let merged = Self.prepending(events, to: messages)
        for row in merged where !known.contains(row.id) { rowSegments[row.id] = session }
        messages = merged
        collectFiles(events, segment: session, historyChanged: true)
        segmentPage = (session, events.first?["seq"] as? Int ?? 0, cursor, more && !events.isEmpty)
        if keepingEarlier { keepEarlier(session, events: events, cursor: cursor, more: more && !events.isEmpty) }
        updateHasOlder()
    }

    private func keepEarlier(_ session: String, events: [Object], cursor: Int, more: Bool) {
        guard !events.isEmpty else { return }
        if let last = earlierTail.indices.last, earlierTail[last].session == session {
            earlierTail[last].events = events + earlierTail[last].events
            earlierTail[last].more = more
        } else {
            earlierTail.append(KeptSegment(session: session, events: events, cursor: cursor, more: more))
        }
        if earlierTail.reduce(tailEvents.count, { $0 + $1.events.count }) >= Self.tailLimit { keepingEarlier = false }
    }


    /// The exchanges [segment] was handed, as rows of their own segment ("carried:<segment>"). Left out: rows said
    /// in one of this device's own segments (they came back with the conversation and show where they were said),
    /// and rows an earlier taken-over segment already showed (the other device went on in the same segment).
    private func carriedRows(of segment: String) async throws -> [Message] {
        return []
    }


    /// The main conversation opened on a segment with little in it yet (a new day, or one just taken over from
    /// another device): what came before is read in right away, so the page shows the conversation and not the
    /// welcome. The welcome waits while this runs.
    private(set) var fillingMain = false
    @ObservationIgnored private var fillTask: Task<Void, Never>?
    /// follow() is moving the chat to a new segment, keeping the rows on screen above it.
    private var following = false
    private func fillMainThread() {
        guard isMain, fillTask == nil, hasOlder, !following else { if fillTask == nil { fillingMain = false }; return }
        fillingMain = true
        fillTask = Task { [weak self] in
            for _ in 0..<4 {
                guard let self, self.isMain, self.hasOlder, self.spokenRows < 4, !self.olderLoadFailed else { break }
                await self.loadOlder()
            }
            self?.fillingMain = false
            self?.fillTask = nil
            self?.saveMainTail()
        }
    }
    /// Messages of the person and replies with words: what makes the page read as a conversation.
    private var spokenRows: Int { messages.filter { $0.notice == nil && $0.tool == nil && ($0.outgoing || $0.text.contains { !$0.isWhitespace }) }.count }

    // MARK: Opening the main conversation without a jump

    /// The chat is opening the main conversation and the engine is not up yet: the header draws Pallas and
    /// the rows kept from last time show, so the screen before and after the engine starts is the same one.
    private(set) var pendingMain = false
    /// The rows on screen are the kept copy (`previewMainThread`), not yet the engine's: actions that need the
    /// engine wait for the real ones.
    private(set) var previewing = false
    /// The main conversation's newest events, kept for the next launch (Caches/pa-main-tail.json).
    @ObservationIgnored private var tailEvents: [Object] = []
    /// `tailEvents` hold the segment from its first event: what came before can go right above them.
    @ObservationIgnored private var tailWhole = false
    private static let tailLimit = 160
    /// An earlier segment's newest events, kept with the tail when the segment the chat follows has little in it yet
    /// (a new day): the rows of the next launch read on from them. `more`: the segment has events before these.
    struct KeptSegment {
        let session: String
        var events: [Object]
        let cursor: Int
        var more: Bool
        var object: Object { ["session": session, "events": events, "cursor": cursor, "more": more] }
        init(session: String, events: [Object], cursor: Int, more: Bool) {
            self.session = session; self.events = events; self.cursor = cursor; self.more = more
        }
        init?(_ object: Object) {
            guard let session = object["session"] as? String, let events = object["events"] as? [Object], !events.isEmpty,
                  let cursor = object["cursor"] as? Int else { return nil }
            self.init(session: session, events: events, cursor: cursor, more: object["more"] as? Bool ?? true)
        }
    }
    /// The earlier segments read in above the one the chat follows, newest first and each straight on from the one
    /// below it (all but the last from its first event): kept with the tail, and kept on screen when the engine
    /// answers again. Reading stops adding to it once the tail and these make a page.
    private var earlierTail: [KeptSegment] = []
    private var keepingEarlier = false
    private static var tailFile: URL { AppProfile.cache("pa-main-tail.json") }

    /// Before the engine is up: says the main conversation is coming and shows its kept rows, when the kept
    /// copy is of the segment that opens. Does nothing once rows are on screen.
    func previewMainThread() {
        pendingMain = true
        guard messages.isEmpty, let current = PAKernel.storedCurrent,
              let data = try? Data(contentsOf: Self.tailFile),
              let kept = (try? JSONSerialization.jsonObject(with: data)) as? Object,
              kept["session"] as? String == current, let events = kept["events"] as? [Object] else { return }
        let earlier = (kept["earlier"] as? [Object] ?? []).compactMap(KeptSegment.init)
        var rows = Self.prepending(events, to: [])
        var tags: [UUID: String] = [:]
        for segment in earlier {
            let known = Set(rows.map(\.id))
            rows = Self.prepending(segment.events, to: rows)
            for row in rows where !known.contains(row.id) { tags[row.id] = segment.session }
        }
        guard !rows.isEmpty else { return }
        rowSegments = tags
        earlierTail = earlier
        messages = rows
        previewing = true
        hasOlder = true
        UITrace.note("main thread preview rows=\(messages.count) earlier=\(earlier.count)")
    }

    /// Rows of the same event keep the ids they had in the kept copy, matched in order within each event: the
    /// history sees the same rows and does not draw them again.
    static func carryIDs(from kept: [Message], to rows: inout [Message]) {
        var ids: [Int: [UUID]] = [:]
        for row in kept { if let seq = row.sequence { ids[seq, default: []].append(row.id) } }
        var used: [Int: Int] = [:]
        for i in rows.indices {
            guard let seq = rows[i].sequence, let list = ids[seq] else { continue }
            let n = used[seq, default: 0]
            guard n < list.count else { continue }
            rows[i].id = list[n]
            used[seq] = n + 1
        }
    }

    /// The chat is not opening the main conversation after all (a side conversation, another device).
    func notOpeningMain() {
        pendingMain = false
        if previewing { previewing = false; messages = []; earlierTail = []; rowSegments = [:]; hasOlder = false }
    }

    /// Keeps the main conversation's newest events for the next launch: as soon as the conversation is read in (a
    /// launch ended in front before any turn, or a copy an older version left, would otherwise open the next launch
    /// with nothing), at the end of each turn and when the app goes to the background. Written off the main thread,
    /// except with [now] (the app is about to be suspended).
    func saveMainTail(now: Bool = false) {
        guard isMainThread, let session = connection?.sessionID, !tailEvents.isEmpty || !earlierTail.isEmpty else { return }
        var earlier: [Object] = []
        var room = tailWhole ? Self.tailLimit - tailEvents.count : 0
        for segment in earlierTail where room > 0 {
            var part = segment
            part.events = Array(segment.events.suffix(room))
            part.more = segment.more || part.events.count < segment.events.count
            earlier.append(part.object)
            room -= part.events.count
            if part.more { break }
        }
        var kept: Object = ["session": session, "events": Array(tailEvents.suffix(Self.tailLimit)), "earlier": earlier]
        let file = Self.tailFile, value = kept
        let write = {
            guard let data = try? JSONSerialization.data(withJSONObject: value) else { return }
            try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        if now { Self.tailWrites.sync(execute: write) } else { Self.tailWrites.async(execute: write) }
    }
    /// One after another, so an older copy never lands over a newer one.
    private static let tailWrites = DispatchQueue(label: "pallas.main-tail", qos: .utility)

    private func keepTail(_ item: Object) {
        guard isMainThread, let event = item["event"] as? Object else { return }
        tailEvents.append(event)
        if tailEvents.count > Self.tailLimit * 2 { tailEvents.removeFirst(tailEvents.count - Self.tailLimit); tailWhole = false }
    }

    /// Main conversation: the segment each row came from, for rows read from earlier segments (paging up,
    /// or carried over when the engine moved on). Rows not listed belong to the segment the chat follows.
    private var rowSegments: [UUID: String] = [:]

    /// The main-conversation segment [row] belongs to; nil outside the main conversation. Two neighbouring
    /// rows with different segments are where the chat draws a segment separator.
    func segment(of row: Message) -> String? {
        guard let current = currentSegment else { return nil }
        return rowSegments[row.id] ?? current
    }

    /// The main-conversation segment the chat follows (the kept copy's before the engine is up); nil outside the
    /// main conversation.
    var currentSegment: String? {
        if isMain { return connection?.sessionID }
        if previewing { return PAKernel.storedCurrent }
        // The link dropped and is being made again: the rows on screen are still the ones read from this segment.
        if connection?.sessionID.isEmpty ?? true, isSegment(historySession) { return historySession }
        return nil
    }


    /// The engine started a new segment of the main conversation while the chat shows the old one:
    /// open the new one and keep everything on screen above it, with paging carrying on from there.
    private func watchMainThread() {}

    func loadShareHistory() async throws {
        guard let host = connection else { return }
        let session = host.sessionID
        let generation = host.sessionGeneration
        // This conversation's own history; the main conversation's earlier segments are not shared with it.
        while ownOlder {
            try Task.checkCancellation()
            let previous = firstSequence
            if loadingOlder { try await Task.sleep(for: .milliseconds(100)); continue }
            await loadOlder()
            guard connection === host && host.sessionID == session && host.sessionGeneration == generation else { throw HostError(String(localized: "对话连接已改变。")) }
            if ownOlder && previous == firstSequence { throw HostError(notice ?? String(localized: "无法读取完整历史。")) }
        }
    }

    static func shareHistory(on host: Harness, session: String) async throws -> [Message] {
        var page = try await host.snapshot(session: session, maxMessages: 100)
        guard let cursor = page["cursor"] as? Int else { throw HostError(String(localized: "没能读取更早的消息，稍后再试。")) }
        var pages: [[Object]] = []
        var before = Int.max
        while true {
            try Task.checkCancellation()
            let (events, more) = try olderEvents(in: page, before: before)
            pages.append(events)
            guard more, let first = events.first?["seq"] as? Int else { break }
            before = first
            page = try await host.call("session/page", ["address": ["kind": "session", "sessionId": session],
                "beforeSeq": first, "throughSeq": cursor, "maxMessages": 100])
        }
        return prepending(pages.reversed().flatMap { $0 }, to: [])
    }

    static func olderEvents(in page: Object, before: Int) throws -> (events: [Object], more: Bool) {
        guard let records = page["records"] as? [Object], let more = page["hasMore"] as? Bool,
              !more || !records.isEmpty else { throw HostError(String(localized: "没能读取更早的消息，稍后再试。")) }
        var last = -1
        let events = try records.map { record -> Object in
            guard let event = record["event"] as? Object, let seq = event["seq"] as? Int,
                  seq > last, seq < before else { throw HostError(String(localized: "没能读取更早的消息，稍后再试。")) }
            last = seq
            return event
        }
        return (events, more)
    }

    private(set) var olderLoadFailed = false

    func loadOlder() async {
        guard let host = connection, hasOlder, !loadingOlder, !following else { return }
        let session = host.sessionID
        let generation = host.sessionGeneration
        loadingOlder = true
        olderLoadFailed = false
        defer { if connection === host && host.sessionID == session && host.sessionGeneration == generation { loadingOlder = false } }
        if !ownOlder {
            do { try await loadOlderSegment(on: host) }
            catch { if connection === host && host.sessionID == session && host.sessionGeneration == generation { olderLoadFailed = true; notice = Self.describe(error) } }
            return
        }
        do {
            let before = firstSequence
            let page = try await host.call("session/page", ["address": ["kind": "session", "sessionId": host.sessionID],
                "beforeSeq": before, "throughSeq": cut, "maxMessages": Self.olderPage(host)])
            guard connection === host && host.sessionID == session && host.sessionGeneration == generation else { return }
            let (events, more) = try Self.olderEvents(in: page, before: before)
            let merged = Self.prepending(events, to: messages)
            if let first = events.first?["seq"] as? Int { firstSequence = first }
            ownOlder = more
            updateHasOlder()
            var traced = false
            for event in events { traced = recordTrace(event) || traced }
            if traced { rebuildTraces() }
            messages = merged
            collectFiles(events, historyChanged: true)
        } catch { if connection === host && host.sessionID == session && host.sessionGeneration == generation { olderLoadFailed = true; notice = Self.describe(error) } }
    }

    static func prepending(_ events: [Object], to current: [Message]) -> [Message] {
        var older: [Message] = []
        var positions: [String: Int] = [:]
        for event in events {
            if Message.startsRunOver(event) { Message.dropFailureBeforeRerun(in: &older) }
            if let row = Message.toolRecord(event), let id = row.tool?.id {
                if let index = positions[id] { older[index].mergeTool(row) }
                else { positions[id] = older.count; older.append(row) }
            } else if let row = Message.user(event) ?? Message.assistant(event) ?? Message.progressReply(event) ?? Message.notice(event) { older.append(row) }
        }
        var tail: [Message] = []
        for row in current {
            if let id = row.tool?.id, let index = positions[id] {
                older[index].mergeTool(row)
                older[index].id = row.id
            } else { tail.append(row) }
        }
        return older + tail
    }

    private var partialID: UUID?

    /// Internal for the tests, which open a conversation without an engine.
    func applySnapshot(_ snapshot: Object, on host: Harness) {
        watchMainThread()
        // The rows on screen, when they are this conversation's (the kept copy, or the same conversation opened again
        // after the app was away), so the engine's rows of the same events take their identities and nothing is
        // drawn anew: new identities make the list drop every row and draw the page again from blank.
        let keep = previewing || historySession == host.sessionID
        let tags = rowSegments
        let shown = keep ? messages : []
        let kept = keep ? earlierTail : []
        let preview = shown.filter { tags[$0.id] == nil }
        rowSegments = [:]
        earlierTail = []
        pendingMain = false
        previewing = false
        tailEvents = []
        historySessionID = host.origin.absoluteString + "/" + host.sessionID
        historyFromEmbedded = host.usesEmbeddedEngine
        manul = ManulReactions()
        cut = snapshot["cursor"] as? Int ?? 0
        olderLoadFailed = false
        pagePosition(snapshot)
        tailWhole = !ownOlder
        messages = []; deliverables = []; fileEvents = [:]; finishedTurns = []
        turnRequests.removeAll()
        turnStartSequence = nil
        traceLog = [:]; traces = []; approvalCalls = [:]; approvalOutcomes = [:]
        workspace = (snapshot["header"] as? Object)?["cwd"] as? String ?? ""
        let projections = snapshot["projections"] as? Object
        let values = projections?["values"] as? Object
        applyModel(Self.model(in: values?["modelSelection"]))
        title = values?["title"] as? String ?? String(localized: "新对话")
        sessionModes = SessionModes(values)
        modesRead = UUID()
        if let seeded = TodoItem.list(values?["todos"]) {
            todos = seeded; todoSeedSeq = projections?["asOfSeq"] as? Int ?? -1
        } else { todos = []; todoSeedSeq = -1 }
        todoEvents = false
        phase = .ready
        for record in snapshot["records"] as? [Object] ?? [] { update(record, replaying: true) }
        resumeReply(snapshot["assistantStream"] as? Object)
        // What this conversation asked while the chat showed another one waits here now.
        if !preview.isEmpty { Self.carryIDs(from: preview, to: &messages) }
        adoptEarlier(kept, from: shown, tags: tags, on: host)
        rebuildTraces()
        fillMainThread()
        if fillTask == nil { saveMainTail() }
        UITrace.note("snapshot session=\(Log.session(host.sessionID)) generation=\(host.sessionGeneration.uuidString.prefix(8)) records=\((snapshot["records"] as? [Object])?.count ?? 0) messages=\(messages.count) older=\(hasOlder) phase=\(phase)")
        watchProjections(on: host)
        if modelName.isEmpty, let catalog = modelCatalog, let fallback = catalog.fallback,
           catalog.channels.flatMap(\.models).contains(where: { $0.channel == fallback.channel && $0.model == fallback.model }) {
            applyModel(["provider": fallback.channel, "model": fallback.model,
                        "reasoningEffort": fallback.effort as Any], isDefault: true)
        }
    }

    /// The earlier segments on screen above the one just opened (the kept copy, or what was read in before the engine
    /// answered again) stay as they are, and reading on starts above them, when they still go straight on from it:
    /// the segment opened is whole in its snapshot and they are the segments just before it, in order.
    private func adoptEarlier(_ kept: [KeptSegment], from shown: [Message], tags: [UUID: String], on host: Harness) {
        keepingEarlier = isMain && !ownOlder
        let before = earlierSegments(than: host.sessionID)
        guard keepingEarlier, let oldest = kept.last, kept.dropLast().allSatisfy({ !$0.more }),
              kept.map(\.session) == Array(before.prefix(kept.count)) else { return }
        var first: [String: Int] = [:]
        for segment in kept { first[segment.session] = segment.events.compactMap { $0["seq"] as? Int }.min() }
        let rows = shown.filter { row in
            guard let session = tags[row.id], let start = first[session] else { return false }
            return row.sequence.map { $0 >= start } ?? true
        }
        guard !rows.isEmpty else { return }
        for row in rows { rowSegments[row.id] = tags[row.id] }
        messages = rows + messages
        for segment in kept { collectFiles(segment.events, segment: segment.session, historyChanged: true) }
        earlierTail = kept
        if kept.reduce(tailEvents.count, { $0 + $1.events.count }) >= Self.tailLimit { keepingEarlier = false }
        segmentPage = (oldest.session, first[oldest.session] ?? 0, oldest.cursor, oldest.more)
        olderSegments = Array(before.dropFirst(kept.count))
        updateHasOlder()
    }

    /// A missing saved session may be replaced before the first snapshot, within the same delivery route.
    func connectEmbedded(address: String, token: String, resuming session: String?, plan: UUID,
                         beginReplacement: () -> Bool, afterSnapshot: @escaping () -> Void) async {
        await connect(address: address, token: token, resuming: session, scope: "embedded", plan: plan,
                      beginReplacement: beginReplacement, afterSnapshot: afterSnapshot)
    }

    /// Goes back to `session` on the host whose drafts are kept under `scope` (本机 or a computer's profile).
    /// When that conversation does not open at all, a new one opens in its place on the same route.
    func connect(address: String, token: String, resuming session: String?, scope: String, plan: UUID,
                 beginReplacement: () -> Bool, afterSnapshot: @escaping () -> Void) async {
        var opened = false
        let didOpen = { [self] in
            opened = true
            afterSnapshot()
            restoreUnsent(scope: scope)
        }
        await connect(address: address, token: token, existing: session, plan: plan, afterSnapshot: didOpen)
        guard !opened, let session, plan == deliveryGeneration, phase == .offline, connection == nil,
              beginReplacement() else { return }
        Log.connection.error("conversation \(Log.session(session), privacy: .public) did not open; starting a new one")
        parkComposer(for: .init(scope: scope, session: session))
        await connect(address: address, token: token, plan: plan) { [self] in
            if let replacement = connection?.sessionID {
                // Only drafts may follow this fallback. A send still checks its original destination.
                replacedDraft = (.init(scope: scope, session: session), .init(scope: scope, session: replacement))
            }
            didOpen()
        }
    }

    func connect(address: String, token: String, existing: String? = nil, workspaceID: String? = nil,
                 managedEngineHome: URL? = nil, bot: Bool = false, plan: UUID? = nil, afterSnapshot: (() async -> Void)? = nil) async {
        guard phase == .offline, plan == nil || plan == deliveryGeneration else { return }
        let attempt = plan ?? changeDeliveryRoute()
        notice = nil
        let target = URL(string: address).map { $0.host == "127.0.0.1" ? "loopback:" + String($0.port ?? 0) : "host" } ?? "host"
        Log.connection.notice("connect \(target, privacy: .public) session=\(Log.session(existing), privacy: .public)")
        do {
            let host = try Harness(address: address, managedEngineHome: managedEngineHome)
            connection = host
            phase = .connecting
            do {
                let snapshot = try await host.connect(token: token, existing: existing, workspace: workspaceID)
                guard connection === host else {
                    Log.connection.notice("connect superseded before snapshot \(target, privacy: .public)")
                    return
                }
                login = (address, token)
                botSession = bot
                applySnapshot(snapshot, on: host)
                Task { await refreshModelCatalog(on: host) }
                Log.connection.notice("ready \(target, privacy: .public) session=\(Log.session(host.sessionID), privacy: .public)")
                await afterSnapshot?()
                while connection === host {
                    let item = try await host.next()
                    guard connection === host else { return }
                    if let generation = item["_clientSessionGeneration"] as? String, generation != host.sessionGeneration.uuidString { continue }
                    if let incoming = item["interaction"] as? Object { await interaction(incoming, host: host) }
                    else { take(item, from: host) }
                }
            } catch {
                guard connection === host else { return }
                Log.connection.error("stream ended \(target, privacy: .public) session=\(Log.session(host.sessionID), privacy: .public) phase=\(String(describing: self.phase), privacy: .public) reason=\(Log.reason(error), privacy: .public)")
                // The link dropped, not the user: what they were typing stays for the reconnect.
                let unsent = draft, tray = attachments, quote = replyQuote
                disconnect(preserving: phase == .connecting && deliveryGeneration == attempt ? attempt : nil)
                draft = unsent; attachments = tray; replyQuote = quote
                // The engine on this phone, dropped while the app was away (iOS takes a suspended app's sockets):
                // coming back reconnects to the same conversation without a word, so there is nothing to tell.
                if !(host.usesEmbeddedEngine && UIApplication.shared.applicationState != .active) { notice = Self.describe(error) }
            }
        } catch {
            Log.connection.error("connect failed \(target, privacy: .public) reason=\(Log.reason(error), privacy: .public)")
            notice = Self.describe(error)
        }
    }

    /// `session/observeProjections`: live context pressure and todo list. Quietly absent on hosts without it.
    private func watchProjections(on host: Harness) {
        projectionTask?.cancel()
        projectionWatch?.cancel(); projectionWatch = nil
        let session = host.sessionID
        let generation = host.sessionGeneration
        projectionTask = Task { [weak self] in
            guard let channel = try? await host.stream("session/observeProjections", args: ["request": ["sessionId": session]]) else { return }
            guard let self, self.connection === host, host.sessionID == session && host.sessionGeneration == generation, !Task.isCancelled else { channel.cancel(); return }
            self.projectionWatch = channel
            while !Task.isCancelled {
                guard let frame = try? await channel.next(), !Task.isCancelled, self.connection === host, host.sessionID == session && host.sessionGeneration == generation else { break }
                guard frame["type"] as? String == "projection", let changes = frame["changes"] as? [Object] else { continue }
                let seq = frame["seq"] as? Int ?? Int.max
                var modes = self.sessionModes
                for change in changes {
                    switch change["key"] as? String {
                    case "todos":
                        if seq >= self.todoSeedSeq { self.todos = TodoItem.list(change["val"]) ?? []; self.todoSeedSeq = seq }
                    case "permissions": modes.preset = (change["val"] as? Object)?["currentValue"] as? String
                    case "plan": modes.plan = (change["val"] as? Object)?["active"] as? Bool == true
                    // Chosen elsewhere: 设置 › 模型, for the main conversation.
                    case "modelSelection": if let next = Self.model(in: change["val"]) { self.applyModel(next) }
                    default: break
                    }
                }
                if modes != self.sessionModes {
                    self.modesRead = UUID()
                    self.take(modes)
                }
            }
            channel.cancel()
        }
    }

    /// Older hosts may expose the current modes over RPC without streaming the changes.
    func refreshSessionModes() async {
        guard let host = connection, phase == .ready || phase == .replying,
              !switchingSession, !host.sessionID.isEmpty, !Task.isCancelled else { return }
        let generation = host.sessionGeneration
        let read = UUID()
        modesRead = read
        guard let projection = try? await host.call("session/projections", ["sessionId": host.sessionID]),
              connection === host, host.sessionGeneration == generation, modesRead == read, !Task.isCancelled else { return }
        let modes = SessionModes(projection["values"] as? Object)
        if modes != sessionModes { take(modes) }
    }

    /// 「压缩对话」 in 对话详情 › 对话长度: the engine's own compaction.
    @discardableResult func compactConversation() async -> Bool {
        guard phase == .ready else { return false }
        return await runComposerCommand("/compact", failure: String(localized: "没能压缩对话，请稍后再试。"))
    }

    private func runComposerCommand(_ line: String, failure: String) async -> Bool {
        guard let host = connection, !host.sessionID.isEmpty, !switchingSession else { return false }
        let generation = host.sessionGeneration
        let reply = try? await host.rpc("commands/execute", args: ["agentId": host.sessionID, "line": line,
                                                                  "submittedAttachments": [] as [Any]])
        guard connection === host, host.sessionGeneration == generation, !Task.isCancelled else { return false }
        guard (reply?["result"] as? Object)?["kind"] as? String == "success" else {
            notice = failure
            return false
        }
        return true
    }

    /// `replacing`: a held message this one sends again; its 「未送达」 copy leaves once this one is in the chat.
    func send(_ reply: String, attachments: [DraftAttachment] = [], steer: Bool = false, requestID: UUID = UUID(),
              returningTo address: DraftAddress? = nil, quote: String? = nil, replacing held: UUID? = nil) async {
        let text = AppPrompts.reply(reply, quoting: quote)
        let origin = address.map { DraftAddress(scope: $0.scope, session: $0.session ?? connection?.sessionID) }
        let route = deliveryGeneration, originalHost = connection, originalSession = connection?.sessionGeneration
        var recorded = false
        defer {
            if !recorded, let origin {
                if route == deliveryGeneration, connection === originalHost, connection?.sessionGeneration == originalSession {
                    let reason = notice
                    returnToComposer(reply, attachments, quote: quote)
                    if let reason { notice = reason }
                } else {
                    keepUnsent(reply, attachments, for: origin, quote: quote)
                }
            }
        }
        guard !switchingSession, !Task.isCancelled else { return }
        #if APP_STORE
        if let host = connection, !host.usesEmbeddedEngine {
            let recipient = [host.origin.host, modelProvider.isEmpty ? nil : modelProvider, modelName.isEmpty ? nil : ModelName.display(modelName, provider: modelProvider)].compactMap { $0 }.joined(separator: " / ")
            guard await StoreDataConsent.model(recipient),
                  connection === host, host.sessionGeneration == originalSession, !Task.isCancelled else { return }
        }
        #endif
        let fileNames = attachments.filter { !$0.isImage }.map(\.name)
        if steer {
            guard phase == .replying, !forking, !botSession, let host = connection else { return }
            let session = host.sessionID
            let generation = host.sessionGeneration
            let request = requestID
            recorded = true
            messages.append(Message(outgoing: true, text: text, requestID: request, prompt: text,
                                    hasAttachment: !attachments.isEmpty, files: fileNames,
                                    drafts: attachments, steering: true))
            do {
                if try await host.prompt(text, attachments: attachments, requestID: request, mode: "steer") { if connection === host, host.sessionID == session && host.sessionGeneration == generation { notice = Self.imagesAsFiles } }
            } catch {
                guard connection === host && host.sessionID == session && host.sessionGeneration == generation else { recorded = false; return }
                if let index = messages.firstIndex(where: { $0.requestID == request && $0.sequence == nil }) {
                    messages[index].steering = false
                    messages[index].failed = true
                }
                notice = Self.describe(error)
            }
            return
        }
        guard phase == .ready, !forking, let host = connection else { return }
        let session = host.sessionID
        let generation = host.sessionGeneration
        if modelProvider == ChatGPTChannel.route, host.usesEmbeddedEngine {
            await ChatGPTChannel.prepareTurn(on: host)
            guard connection === host, host.sessionGeneration == generation, phase == .ready, !switchingSession, !Task.isCancelled else { return }
        }
        recorded = true
        phase = .replying
        notice = nil
        let request = requestID
        if let held, let index = messages.firstIndex(where: { $0.requestID == held && $0.failed }) { messages.remove(at: index) }
        messages.append(Message(outgoing: true, text: text, requestID: request, prompt: text,
                                hasAttachment: !attachments.isEmpty, files: fileNames, drafts: attachments))
        FrameTiming.mark("sent", frames: 8)
        let unusable = botSession ? nil : await unusableModel(on: host)
        guard connection === host, host.sessionID == session, host.sessionGeneration == generation, !switchingSession else {
            recorded = false
            return
        }
        if let unusable {
            UITrace.note("send held: model \(modelProvider)/\(modelName) not in catalog (empty = host default)")
            if let index = messages.firstIndex(where: { $0.requestID == request && $0.sequence == nil }) { messages[index].failed = true }
            if phase == .replying, !traces.contains(where: \.running) { phase = .ready }
            notice = unusable.notice
            // Where to pick another is not on every screen (on iPad it sits in the title menu): open it now.
            heldForModel = HeldForModel(requestID: request, session: session, generation: generation,
                                        followedDefault: modelName.isEmpty, model: unusable.model)
            modelSheetRequest += 1
            return
        }
        do {
            if botSession {
                _ = try await host.bot("send", ["sessionId": host.sessionID, "text": text])
            // A Pallas reads a message at its next step whether or not a turn is under way: one the engine started
            // meanwhile (a call ended, a task came due) does not make the person wait for all of it.
            } else if try await host.prompt(text, attachments: attachments, requestID: request, mode: host.usesEmbeddedEngine || isDeviceMain ? "steer" : "queue") { if connection === host, host.sessionID == session && host.sessionGeneration == generation { notice = Self.imagesAsFiles } }
        }
        catch {
            guard connection === host && host.sessionID == session && host.sessionGeneration == generation else { recorded = false; return }
            // The host answered and refused (a model without image input, a bad attachment …): the link
            // is fine, so the message stays here, 「未送达 · 已保留」, to edit and resend.
            if let refusal = error as? HostError, botSession || refusal.code?.contains("/") == true,
               let index = messages.firstIndex(where: { $0.requestID == request && $0.sequence == nil }) {
                UITrace.note("send refused code=\(refusal.code ?? "-") detail=\(refusal.detail ?? "-")")
                messages[index].failed = true
                if phase == .replying, !traces.contains(where: \.running) { phase = .ready }
                notice = HostError.explain(error)
                return
            }
            Log.connection.error("send failed session=\(Log.session(host.sessionID), privacy: .public) reason=\(Log.reason(error), privacy: .public)")
            let unsent = draft, tray = self.attachments, pendingQuote = replyQuote
            disconnect()
            draft = unsent; self.attachments = tray; replyQuote = pendingQuote
            mergeIntoComposer(reply, attachments, quote: quote)
            notice = Self.describe(error) + String(localized: " 消息可能没发出去，已放回输入框。")
        }
    }

    /// The conversation's model has left the host's list (its account signed out, its key or route removed):
    /// the engine would refuse the message or fail the turn, so say which model and what to do.
    /// A stale list is read again before deciding. A route that only failed to list this time counts as
    /// offered (`HostModelCatalog.offers`), so a host or provider that is briefly unreachable never lands here.
    private func unusableModel(on host: Harness) async -> (notice: String, model: String)? {
        // A new conversation whose default left the list shows no model, but the engine still sends with that default.
        func effective(_ catalog: HostModelCatalog) -> ModelPick? {
            modelName.isEmpty ? catalog.fallback : ModelPick(channel: modelProvider, model: modelName)
        }
        guard needsModelSetup != true, let cached = modelCatalog, let stale = effective(cached),
              !cached.offers(channel: stale.channel, model: stale.model) else { return nil }
        await refreshModelCatalog(on: host)
        guard connection === host, let catalog = modelCatalog, let pick = effective(catalog),
              !catalog.offers(channel: pick.channel, model: pick.model) else { return nil }
        let name = ModelName.display(ModelName.short(pick.model), provider: pick.channel)
        if pick.channel == ChatGPTChannel.route, !ChatGPTAccount.shared.signedIn {
            return (String(localized: "ChatGPT 已退出登录，消息没发出去。重新登录，或换个模型再发。"), name)
        }
        return (String(localized: "「\(name)」现在用不了，消息没发出去。换个模型再发。"), name)
    }

    /// 「选择模型」 on the held message: the sheet again, after it was closed without a pick.
    func askForModel() {
        guard heldForModel != nil else { return }
        modelSheetRequest += 1
    }

    /// The model sheet closed. If the held message's conversation now has a model the host offers, the message goes
    /// with it. Closed without a pick, the message stays held, 「选择模型」 under it.
    func sendHeldMessage(on host: Harness) async {
        guard let held = heldForModel else { return }
        guard connection === host, host.sessionID == held.session, host.sessionGeneration == held.generation,
              let message = messages.first(where: { $0.requestID == held.requestID && $0.failed }) else {
            heldForModel = nil
            return
        }
        guard !modelName.isEmpty, modelCatalog?.offers(channel: modelProvider, model: modelName) == true,
              phase == .ready, !switchingSession, !forking else { return }
        heldForModel = nil
        if held.followedDefault { await replaceGoneDefault(on: host) }
        guard connection === host, host.sessionID == held.session, host.sessionGeneration == held.generation else { return }
        await send(message.prompt ?? message.text, attachments: message.drafts, replacing: held.requestID)
    }

    /// The pick that sent a message held for a gone default also becomes the default, so the next new conversation
    /// does not stop at the same place.
    private func replaceGoneDefault(on host: Harness) async {
        guard let settings = try? await HostModelDefaultSettings.read(host), connection === host,
              settings.writable, let catalog = modelCatalog,
              !catalog.offers(channel: settings.value.provider, model: settings.value.model) else { return }
        let desired = HostModelDefault(provider: modelProvider, model: modelName, effort: modelEffort)
        do { _ = try await settings.save(desired, on: host) }
        catch { Log.connection.error("gone default not replaced reason=\(Log.reason(error), privacy: .public)") }
    }

    static let imagesAsFiles = String(localized: "当前模型不读图片，图片已作为文件发给对话，工具可以打开它们。")

    /// 「编辑后重发」 on a message the host did not accept: back into the draft.
    func editFailed(_ id: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == id && $0.failed }) else { return }
        let message = messages.remove(at: index)
        if let held = heldForModel, held.requestID == message.requestID { heldForModel = nil }
        let said = message.prompt ?? message.text, answer = AppPrompts.replyParts(in: said)
        mergeIntoComposer(answer?.words ?? said, message.drafts, quote: answer?.quote)
    }

    /// A card's result goes again as it is: there is nothing in it for the person to edit.
    func sendsAgainAsIs(_ message: Message) -> Bool {
        return false
    }

    func sendAgain(_ id: UUID) {
        guard phase == .ready, let message = messages.first(where: { $0.id == id && $0.failed }) else { return }
        Task { await send(message.prompt ?? message.text, attachments: message.drafts, replacing: message.requestID) }
    }

    /// Takes effect at the tap, as Telegram's stop does: the reply stays as written so far, the turn reads as over
    /// (send key, no 「正在停止」), and words still on their way are dropped. The host is told after; nothing waits on it.
    func stopTurn() async {
        guard phase == .replying, stopRequest == nil, let host = connection else { return }
        let request = UUID()
        stopRequest = request
        FrameTiming.mark("stop tapped", frames: 6)
        landHeld()
        var cut = false
        if let id = partialID, let index = messages.lastIndex(where: { $0.id == id }) {
            stoppedReply = id
            cut = messages[index].text.contains { !$0.isWhitespace }
            if cut { messages[index].interrupted = true }
        }
        if !cut {
            let row = Message(outgoing: false, text: "", notice: TurnNotice(kind: "aborted"))
            stopNotice = row.id
            messages.append(row)
        }
        preparingPhoneCommand = false
        dropStreamUntil = Date().addingTimeInterval(5)
        phase = .ready
        do {
            let reply = try await host.call("session/cancel", ["sessionId": host.sessionID])
            guard reply["accepted"] as? Bool == true else { throw HostError(String(localized: "没收到确认，可能还没停下。稍后再看。")) }
            // A message the person sent that Pallas had not read yet stays: the stop keeps the host's inbox, so it is
            // answered next, as any message is.
        } catch {
            // The turn did not end and the host did not stop it: it goes on where it was, with its words.
            guard connection === host, stopRequest == request else { return }
            stopRequest = nil
            notice = Self.describe(error)
            if let id = stoppedReply, let index = messages.firstIndex(where: { $0.id == id }) { messages[index].interrupted = false }
            if let id = stopNotice { messages.removeAll { $0.id == id } }
            stoppedReply = nil; stopNotice = nil
            dropStreamUntil = .distantPast
            if phase == .ready { phase = .replying }
        }
    }

    func disconnect(preserving plan: UUID? = nil) {
        if plan != deliveryGeneration { changeDeliveryRoute() }
        if let connection {
            Log.connection.notice("disconnect session=\(Log.session(connection.sessionID), privacy: .public) phase=\(String(describing: self.phase), privacy: .public)")
        }
        connection?.close()
        connection = nil
        channelSync?.task.cancel(); channelSync = nil
        projectionTask?.cancel(); projectionTask = nil
        projectionWatch?.cancel(); projectionWatch = nil
        needsModelSetup = nil; modelCatalog = nil
        modelNames = [:]
        resetSessionState()
        sessionSwitch = nil; newDraft = ComposerDraft()
        login = nil
        eventClient = ""
        phase = .offline
    }

    private func resetSessionState(draft nextDraft: ComposerDraft = ComposerDraft()) {
        manul = ManulReactions()
        // Row segments stay while the rows do (the link dropped, the kept copy shows): the next snapshot replaces both.
        applyModel(nil); deliverables = []; fileEvents = [:]; finishedTurns = []
        traceLog = [:]; traces = []; approvalCalls = [:]; approvalOutcomes = [:]
        todos = []; todoSeedSeq = -1; todoEvents = false
        sessionModes = SessionModes()
        modesRead = UUID()
        forkToast = nil
        botSession = false
        forkParent = nil
        activeDraft = nextDraft; draftEdits &+= 1; noteDraftEmptiness()
        replyQuote = nil
        attachments = []
        pendingTools.removeAll()
        preparingPhoneCommand = false
        turnInputs = nil
        if !turnRequests.isEmpty {
            let pending = turnRequests
            turnRequests.removeAll()
            completedTurns.send(CompletedTurn(session: connection?.sessionID ?? "", title: title, requests: pending,
                                              reply: "", notice: TurnNotice(kind: "aborted"), sequence: nil))
        }
        turnStartSequence = nil
        stopRequest = nil
        stoppedReply = nil; stopNotice = nil; dropStreamUntil = .distantPast
        landingQueue = []
        forking = false
        hasOlder = previewing
        loadingOlder = false
        interactions = []
        partialID = nil
        heldText = ""; heldThinking = ""
    }

    private static func isWordDelta(_ item: Object) -> Bool {
        guard item["event"] == nil, let frame = item["frame"] as? Object, frame["type"] as? String == "chunk",
              let type = (frame["chunk"] as? Object)?["type"] as? String else { return false }
        return type == "text-delta" || type == "reasoning-delta"
    }

    private static func describe(_ error: Error) -> String {
        (error as? HostError)?.message ?? String(localized: "连接断了。检查网络后再试，一直不行就重新打开 Pallas Agent。")
    }

    /// While a message just sent flies up from the composer (0.3 s), what the engine says (the echo, the turn starting)
    /// waits and then goes in all at once: one page update after the flight, not one per event in the middle of it, as
    /// Telegram holds its list's updates while its send animation runs. None of it changes what is on screen meanwhile.
    private func take(_ item: Object, from host: Harness) {
        if !landingQueue.isEmpty { landingQueue.append((host, item)); return }
        guard SendFlight.shared.inAir else { update(item); return }
        landingQueue = [(host, item)]
        Task { @MainActor [weak self] in
            while SendFlight.shared.inAir { try? await Task.sleep(for: .milliseconds(16)) }
            guard let self else { return }
            let held = landingQueue
            landingQueue = []
            for entry in held where connection === entry.host { update(entry.item) }
        }
    }

    func update(_ item: Object, replaying: Bool = false) {
        FrameTiming.count("chat.event")
        if !Self.isWordDelta(item) { landHeld() }
        keepTail(item)
        if let frame = item["frame"] as? Object, Date() >= dropStreamUntil {
            switch frame["type"] as? String {
            case "start":
                if preparingPhoneCommand { preparingPhoneCommand = false }
                discardPartial()
            case "chunk":
                if let chunk = frame["chunk"] as? Object, let type = chunk["type"] as? String {
                    if type == "tool-call-delta", chunk["name"] as? String == "iphone_screen", !preparingPhoneCommand {
                        preparingPhoneCommand = true
                    } else if ["text-delta", "reasoning-delta"].contains(type), let delta = chunk["text"] as? String {
                        append(delta, reasoning: type == "reasoning-delta")
                    }
                }
            case "end":
                if preparingPhoneCommand { preparingPhoneCommand = false }
                if (frame["outcome"] as? Object)?["kind"] as? String == "abandoned" { discardPartial() }
            default: break
            }
        }
        guard let event = item["event"] as? Object, let data = event["data"] as? Object else { return }
        collectFiles([event])
        if recordTrace(event) && !replaying { rebuildTraces() }
        let seq = event["seq"] as? Int ?? Int.max
        switch event["type"] as? String {
        case "user/message", "agent/inbox/spliced":
            if Message.startsRunOver(event) { Message.dropFailureBeforeRerun(in: &messages) }
            if let row = Message.progressReply(event) ?? Message.notice(event) {
                if !messages.contains(where: { $0.sequence == row.sequence }) { messages.append(row) }
                return
            }
            guard !botSession || replaying, let row = Message.user(event) else { return }
            if let sequence = row.sequence, messages.contains(where: { $0.sequence == sequence }) { return }
            if let request = row.requestID { turnRequests.insert(request) }
            if let count = turnInputs { turnInputs = count + 1 }
            if let request = row.requestID, let i = messages.firstIndex(where: { $0.requestID == request }) {
                let steered = messages[i].steering
                if messages[i].sequence == nil { FrameTiming.mark("echoed \(event["type"] as? String ?? "")", frames: 4) }
                if !replaying { manul.receivedMessage(withImage: !row.images.isEmpty || messages[i].drafts.contains(where: \.isImage)) }
                messages[i].sequence = row.sequence
                HostImage.adopt(messages[i].drafts, as: row.images, scope: historySessionID)
                messages[i].images = row.images
                messages[i].files = row.files
                messages[i].fileSources = row.fileSources
                messages[i].time = row.time
                messages[i].steering = false
                messages[i].pickedFileSources = messages[i].drafts.filter { !$0.isImage }
                messages[i].drafts = []
                // A steer lands when the agent takes it: after everything that arrived before its echo.
                if steered, i < messages.count - 1 { messages.append(messages.remove(at: i)) }
            } else {
                if !replaying { manul.receivedMessage(withImage: !row.images.isEmpty) }
                messages.append(row)
            }
        case "model/selection":
            if !replaying, data["model"] is String { applyModel(data) }
        case "session/title":
            if let value = data["title"] as? String, value != title { title = value }
        case "todo/write":
            if seq > todoSeedSeq { todos = TodoItem.list(data["todos"]) ?? []; todoEvents = true }
        case "tool/call", "tool/result":
            guard let row = Message.toolRecord(event), let id = row.tool?.id else { return }
            if event["type"] as? String == "tool/call" {
                let fresh = pendingTools.insert(id).inserted
                if fresh, !replaying, let step = row.tool, let host = connection {
                    manul.called(step, onHandheld: host.runsOnHandheld)
                }
            } else { pendingTools.remove(id) }
            if let index = messages.lastIndex(where: { $0.tool?.id == id }) { messages[index].mergeTool(row) }
            else { messages.append(row) }
            // Hosts without `todo/write` events: the successful todo_write call's own list.
            if event["type"] as? String == "tool/result", !todoEvents, seq > todoSeedSeq, row.tool?.state == "ok",
               let call = messages.last(where: { $0.tool?.id == id })?.tool, call.name == "todo_write",
               let args = try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8)) as? Object,
               let list = TodoItem.list(args["todos"]) { todos = list }
        case "assistant/message":
            if !replaying { FrameTiming.mark("assistant message", frames: 4) }
            let final = Message.assistant(event)
            if let id = partialID ?? stoppedReply, let index = messages.firstIndex(where: { $0.id == id }) {
                let stopped = id == stoppedReply
                if stopped { stoppedReply = nil }
                if let final {
                    // A stopped reply keeps the words it showed at the tap.
                    if !stopped {
                        messages[index].text = final.text
                        messages[index].thinking = final.thinking
                    }
                    messages[index].images = final.images
                    messages[index].sequence = final.sequence
                    messages[index].turn = final.turn
                    messages[index].time = final.time
                    messages[index].step = final.step
                    messages[index].finalAnswer = final.finalAnswer
                    messages[index].interrupted = final.interrupted || stopped && messages[index].interrupted
                    messages[index].hostID = final.hostID
                } else if !stopped { messages.remove(at: index) }
            } else if let final { messages.append(final) }
            partialID = nil
        case "llm/retry":
            if let row = Message.notice(event), !messages.contains(where: { $0.sequence == row.sequence }) { messages.append(row) }
        case "turn/start":
            if !replaying { FrameTiming.mark("turn start", frames: 4); manul.beginTurn() }
            pendingTools.removeAll()
            turnStartSequence = event["seq"] as? Int
            turnInputs = 0
            phase = .replying
            if seq > todoSeedSeq, !todos.isEmpty { todos = [] }
        case "turn/end":
            FrameTiming.mark("turn end", frames: 4)
            if preparingPhoneCommand { preparingPhoneCommand = false }
            turnEndRevision &+= 1
            pendingTools.removeAll()
            stopRequest = nil
            if let id = stoppedReply, partialID == id { partialID = nil }
            stoppedReply = nil
            dropStreamUntil = .distantPast
            phase = .ready
            if !(replaying && (data["reason"] as? Object)?["kind"] as? String == "forked"), let row = Message.notice(event),
               !messages.contains(where: { $0.sequence == row.sequence }) {
                // The 「已停止」 shown at the tap stays where it stood and becomes the host's.
                if row.notice?.kind == "aborted", let id = stopNotice, let index = messages.firstIndex(where: { $0.id == id }) {
                    messages[index].sequence = row.sequence
                    messages[index].time = row.time
                } else { messages.append(row) }
            }
            stopNotice = nil
            if !replaying, !botSession, let host = connection {
                publishTurnEnd(data, session: host.sessionID, sequence: event["seq"] as? Int)
            }
            turnRequests.removeAll()
            turnStartSequence = nil
        default: break
        }
    }

    private func publishTurnEnd(_ data: Object, session: String, sequence: Int?) {
        saveMainTail()
        let turn = data["turn"] as? Int
        let rows = messages.filter { row in
            guard !row.outgoing, row.tool == nil, row.notice == nil, !row.interrupted, !row.text.isEmpty,
                  let sequence = row.sequence else { return false }
            if let turn { return row.turn == turn }
            return turnStartSequence.map { sequence > $0 } ?? false
        }
        let answers = rows.filter(\.finalAnswer)
        let reply = (answers.isEmpty ? rows : answers).map(\.text).joined(separator: "\n\n")
        completedTurns.send(CompletedTurn(session: session, title: title, requests: turnRequests,
                                         reply: reply, notice: TurnNotice.turnEnd(data), sequence: sequence))
    }

    /// Words of the reply that came in since the screen last changed. Every token used to change
    /// `messages`, and with it redraw the whole chat, dozens of times a second; now they land together
    /// at most every 50 ms (the reply's own reveal smooths the rest).
    @ObservationIgnored private var heldText = ""
    @ObservationIgnored private var heldThinking = ""
    @ObservationIgnored private var landingHeld = false

    private func append(_ delta: String, reasoning: Bool) {
        guard !delta.isEmpty else { return }
        if let id = partialID, id != stoppedReply, messages.last?.id == id || messages.contains(where: { $0.id == id }) {
            if reasoning { heldThinking += delta } else { heldText += delta }
            guard !landingHeld else { return }
            landingHeld = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.landHeld() }
        } else {
            // The first words show at once.
            FrameTiming.mark(reasoning ? "first thought" : "first words")
            let row = Message(outgoing: false, text: reasoning ? "" : delta, thinking: reasoning ? delta : "")
            partialID = row.id
            messages.append(row)
        }
    }

    /// Puts the held words into the reply in one change. Runs before any other event, so order holds.
    private func landHeld() {
        landingHeld = false
        guard !heldText.isEmpty || !heldThinking.isEmpty else { return }
        defer { heldText = ""; heldThinking = "" }
        guard let id = partialID, let index = messages.lastIndex(where: { $0.id == id }) else { return }
        var row = messages[index]
        let spoke = row.text.contains { !$0.isWhitespace }
        row.text += heldText
        row.thinking += heldThinking
        // A reply that began by thinking has no row in the list until it has words: its first words derive the rows
        // once more. Without this the reply stayed out of sight until it was saved, and came all at once.
        let firstWords = !spoke && row.text.contains { !$0.isWhitespace }
        if firstWords { FrameTiming.mark("first words") }
        let quiet = phase == .replying && !firstWords
        updatingLastReply = quiet
        messages[index] = row
        updatingLastReply = false
        if quiet { live.landed &+= 1 }
    }

    private func discardPartial() {
        heldText = ""; heldThinking = ""
        if let partialID, partialID != stoppedReply { messages.removeAll { $0.id == partialID } }
        partialID = nil
    }

    /// A reply still being written when the conversation opens (switched back to, reconnected): its words so far
    /// come once in the snapshot (`assistantStream`), and only later words come as frames. Without them the reply
    /// started where the person came back, mid-sentence or inside a ```app block whose opening line was lost, so
    /// the code showed as text.
    private func resumeReply(_ baseline: Object?) {
        // Held words and the reply row belong to the conversation shown before.
        discardPartial()
        guard phase == .replying, let attempt = baseline?["activeAttempt"] as? Object,
              let records = attempt["stream"] as? [Object] else { return }
        // Already saved (it ended as the snapshot was taken): the saved reply is in the records.
        if let turn = attempt["turn"] as? Int, let step = attempt["step"] as? Int,
           messages.contains(where: { !$0.outgoing && $0.tool == nil && $0.notice == nil && $0.turn == turn && $0.step == step }) { return }
        var text = "", thinking = ""
        for record in records {
            switch record["type"] as? String {
            case "text-chunks": text += (record["texts"] as? [String] ?? []).joined()
            case "reasoning-chunks": thinking += (record["texts"] as? [String] ?? []).joined()
            case "tool-call-chunks" where record["name"] as? String == "iphone_screen": preparingPhoneCommand = true
            default: break
            }
        }
        guard !text.isEmpty || !thinking.isEmpty else { return }
        let row = Message(outgoing: false, text: text, thinking: thinking)
        partialID = row.id
        messages.append(row)
    }
}
