import SwiftUI

private struct FirstMessageFrame: PreferenceKey {
    static let defaultValue = CGRect.null
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isNull { value = next }
    }
}

private struct HistoryEnd: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = nextValue() ?? value
    }
}

/// One row of the host message stream.
private indirect enum StreamItem: Identifiable {
    case user(Message)
    /// A reply; [thinking] / [text] say which half is shown (a folded turn keeps the thinking in its process).
    case assistant(Message, thinking: Bool, text: Bool, actions: Bool, footnote: TurnTrace?)
    case tool(ToolEntry)
    case group([ToolEntry], live: Bool)
    case notice(Message)
    case process(TurnTrace, [StreamItem], label: String, failed: Bool, cut: Int?)
    case footnote(TurnTrace)
    case changes([TurnFileChange], anchor: String)
    /// [key] is the turn and its session (`HostDeliverable.turnKey`).
    case files([HostDeliverable], key: String)
    case browser(BrowserPage, anchor: String, latest: Bool)
    case interaction(Object)
    /// Where a new segment of the main conversation begins (a line, then what it carried over).
    case segment(String)
    /// The time over a turn that opens the page or comes a while after the one before: 「昨天 18:20」.
    case stamp(Date, anchor: String)
    /// Main: a step you allowed or turned down, where its card stood: 正在做 → 办好了 / 没办成, or 你没允许.
    case decided(ToolEntry, outcome: String)
    /// Main: a step that left something behind you should know of, as one line (an automation made or changed).
    case event(ToolEntry)

    var id: String {
        switch self {
        case .user(let m): "u" + m.id.uuidString
        case .assistant(let m, let thinking, let text, _, _): "a" + m.id.uuidString + (thinking && !text ? "#r" : "")
        case .tool(let entry): "t" + entry.id.uuidString
        case .group(let entries, _): "g" + (entries.first?.id.uuidString ?? "")
        case .notice(let m): "n" + m.id.uuidString
        case .process(let trace, _, _, _, let cut): "p\(trace.startSeq)" + (cut.map { "@\($0)" } ?? "")
        case .footnote(let trace): "f\(trace.startSeq)"
        case .changes(_, let anchor): "c" + anchor
        case .files(_, let key): "d" + key
        case .browser(_, let anchor, _): "b" + anchor
        case .interaction(let event): "i" + (event["eventId"] as? String ?? "")
        case .segment(let segment): "s" + segment
        case .stamp(_, let anchor): "ts" + anchor
        case .decided(let entry, _): "dc" + entry.id.uuidString
        case .event(let entry): "ev" + entry.id.uuidString
        }
    }

    var isUser: Bool { if case .user = self { return true }; return false }

    /// Quiet process rows sit flush against each other.
    var isProcess: Bool {
        switch self {
        case .tool, .group: return true
        case .assistant(let m, let thinking, let text, _, _):
            return thinking && (!text || m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        case .notice(let m): return !["error", "late", "outbox"].contains(m.notice?.kind ?? "")
        default: return false
        }
    }

    var isCard: Bool {
        switch self {
        case .changes, .files, .browser, .interaction, .decided: true
        default: false
        }
    }

    /// 换轮 24、同一轮 8、相邻过程行 0、卡片 12、脚注 4.
    func gap(after previous: StreamItem?) -> CGFloat {
        guard let previous else { return 0 }
        if case .segment = self { return 24 }
        if case .stamp = self { return 24 }
        if isUser {
            if case .segment = previous { return 16 }
            if case .stamp = previous { return 8 }
            return previous.isUser ? 8 : 24
        }
        if isProcess && previous.isProcess { return 0 }
        if isCard { return 12 }
        if case .footnote = self { return 4 }
        return 8
    }
}

/// One file changed in a turn: every successful edit of it, merged.
struct TurnFileChange: Identifiable {
    let path: String
    var created: Bool
    var added = 0
    var removed = 0
    var edits = 0
    var changes: [ToolFileChange] = []
    /// Written whole by an Office tool: no lines to count or compare.
    var whole = false
    var id: String { path }

    static func collect(_ entries: [ToolEntry]) -> [TurnFileChange] {
        var order: [String] = [], files: [String: TurnFileChange] = [:]
        for entry in entries where entry.status == .succeeded && entry.step.kind == .edit {
            var touched = Set<String>()
            for change in entry.step.fileChanges {
                let key = change.path
                if files[key] == nil {
                    order.append(key)
                    files[key] = TurnFileChange(path: key, created: change.before == nil && (entry.step.name == "write" || entry.step.arg("command") == "create"))
                }
                let stats = change.stats
                files[key]?.changes.append(change)
                files[key]?.added += stats.added
                files[key]?.removed += stats.removed
                if touched.insert(key).inserted { files[key]?.edits += 1 }
            }
        }
        // Office documents are written whole by their own tools, with no text diff: listed as new or changed, no line counts.
        for entry in entries where entry.status == .succeeded {
            guard let kind = officeTools[entry.step.name], let path = entry.step.arg("path"), !path.isEmpty else { continue }
            if files[path] == nil {
                order.append(path)
                files[path] = TurnFileChange(path: path, created: kind == .created && entry.step.args?["overwrite"] as? Bool != true, whole: true)
            }
            files[path]?.edits += 1
        }
        return order.compactMap { files[$0] }
    }

    private enum OfficeWrite { case created, updated }
    private static let officeTools: [String: OfficeWrite] = [
        "word_create": .created, "excel_create": .created, "ppt_create": .created,
        "word_update": .updated, "excel_update": .updated, "ppt_update": .updated,
    ]

    func shownPath(_ workspace: String) -> String { ChatStep.displayPath(path, workspace: workspace) }
    func fileName(_ workspace: String) -> String { (shownPath(workspace) as NSString).lastPathComponent }
    func directory(_ workspace: String) -> String {
        let shown = shownPath(workspace)
        guard let slash = shown.lastIndex(of: "/"), slash > shown.startIndex else { return "" }
        return String(shown[..<slash])
    }

    /// Unified diff for 复制补丁 (unknown line numbers start at 1).
    func patch(_ workspace: String) -> String {
        let shown = shownPath(workspace)
        if whole { return "Binary files " + (created ? "/dev/null" : "a/" + shown) + " and b/" + shown + " differ\n" }
        var out = [created ? "--- /dev/null" : "--- a/" + shown, "+++ b/" + shown]
        for change in changes {
            let lines = change.displayLines
            let old = lines.filter { $0.prefix != "+" }.count, new = lines.filter { $0.prefix != "−" }.count
            out.append("@@ -\(old == 0 ? 0 : 1),\(old) +\(new == 0 ? 0 : 1),\(new) @@")
            out += lines.map { ($0.prefix == "−" ? "-" : $0.prefix) + $0.text }
        }
        return out.joined(separator: "\n") + "\n"
    }
}

private struct SheetTarget: Identifiable { let id: Int }

/// Where a failed turn's button leads: the DeepSeek account (top up, sign in) or the saved API keys.
#if os(iOS)
private enum NoticeDestination: String, Identifiable {
    case account, chatGPT, apiKeys
    var id: String { rawValue }
}
#endif

struct HostMessageHistory: View {
    @ObservedObject var chat: Conversation
    let font: Font
    let share: (UUID) -> Void
    let quote: (String) -> Void
    @AppStorage("collapseChatSteps") private var foldTurns = true

    @State private var anchor: (id: String, point: UnitPoint)?
    @State private var following = true
    @State private var openedTools = Set<UUID>()
    @State private var nearEnd = true
    @State private var unseen = false
    @State private var topVisible = false
    @State private var trajectory: SheetTarget?
    #if os(iOS)
    @State private var destination: NoticeDestination?
    #endif
    /// 哪些行是打开后才来的：只有它们播进场动画。
    @State private var ledger = EntranceLedger()
    @State private var projection = Projection()
    @Environment(\.locale) private var locale
    private final class Projection {
        var revision = -1
        var fold = false
        var main = false
        var locale = ""
        var rows: [StreamItem] = []
        var placed: [Placed] = []
        var ids: [String] = []
        var pending: Set<String> = []
    }
    @State private var probe = ScrollProbe()
    /// 哪些行真画出来了；回到前台时列表空着就换一个 epoch，让懒加载列表整个重建。
    @State private var presence = RowPresence()
    @State private var listEpoch = 0
    /// 前台的空白检查：行变了之后等布局稳下来再看，连续两次都空才重建。
    @State private var blankCheck: Task<Void, Never>?
    /// What takes 回到底部 the rest of the way after its glide.
    @State private var landing: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase
    /// 逐字显现推进时跟随到底部用。
    @State private var proxy: ScrollViewProxy?

    private func action(_ kind: Conversation.BranchAction, _ row: Message) -> (() -> Void)? {
        guard chat.canBranch(kind, at: row) else { return nil }
        return { Task { await chat.branch(kind, at: row) } }
    }

    /// The long-press menu's emoji row: for a message the conversation has saved (it has its place in the record).
    private func reactAction(_ row: Message) -> ((String) -> Void)? {
        return nil
    }

    /// The emoji the person put on [row].
    private func reaction(_ row: Message) -> String? {
        return nil
    }

    /// 带回主对话: a finished reply of a side conversation on 本机.
    private func bringBack(_ row: Message) -> (() -> Void)? {
        guard chat.canBringBack(row) else { return nil }
        return { Task { await chat.bringBack(row) } }
    }

    // MARK: Rows

    /// A conversation shows Pallas's words, the cards that need you and what came of the work. How it worked (steps,
    /// thinking, changes, the turn's time) is in the pill under the title while it works and in 对话详情 › 过程.
    /// Every conversation now, side chats and another device's too (the AI team's bots keep their old rows).
    private var showsWorkElsewhere: Bool { !chat.botSession }

    /// What the main conversation keeps of a row: every word Pallas says (also between steps, so nothing it said
    /// disappears when the turn ends), the cards that need you or show a result, errors, segment lines.
    private func mainRows(_ row: StreamItem) -> [StreamItem] {
        switch row {
        case .user, .segment, .stamp, .files, .interaction: return [row]
        case .assistant(let m, _, let text, let actions, _):
            guard text, m.text.contains(where: { !$0.isWhitespace }) || !m.images.isEmpty else { return [] }
            return [.assistant(m, thinking: false, text: true, actions: actions, footnote: nil)]
        case .notice: return row.isProcess ? [] : [row]
        case .tool(let entry): return mainStep(entry)
        case .group(let entries, _): return entries.flatMap(mainStep)
        // The page Pallas is using, live, as Muse keeps its browser card: only the latest one, to watch or take over.
        case .browser(_, _, let latest): return latest ? [row] : []
        default: return []
        }
    }

    /// What the main conversation keeps of a step: the card of a decision you made on it, or one line for what it
    /// left behind; nothing for the rest.
    private func mainStep(_ entry: ToolEntry) -> [StreamItem] {
        if let outcome = chat.approvalOutcomes[Conversation.callID(of: entry.step)] { return [.decided(entry, outcome: outcome)] }
        if entry.status == .succeeded, ["schedule_create", "schedule_edit"].contains(entry.step.name) { return [.event(entry)] }
        return []
    }

    /// Rows from events: turns, tool groups, folded processes, footnotes, change cards, cards.
    private func derive() -> [StreamItem] {
        let main = showsWorkElsewhere
        let traces = chat.traces
        let messages = chat.messages
        let running = chat.phase == .replying
        let approvals = chat.interactions.filter { $0["event"] as? String == "approval/request" }
        var byCall: [String: Object] = [:]
        for item in approvals { if let call = (item["request"] as? Object)?["callId"] as? String { byCall[call] = item } }
        let deliverables = Dictionary(grouping: chat.deliverables, by: \.turnKey)
        var attached = Set<String>(), shownFiles = Set<String>()
        // The session the chat follows: the turn records (traces) are its own. Rows of an earlier segment of the main
        // conversation carry their own session, whose turn and sequence numbers overlap with this one's.
        let following = chat.connection?.sessionID ?? ""

        var rows: [StreamItem] = []
        var tools: [ToolEntry] = []
        var pieceStart: Int?
        var pieceEnd = 0
        var lastText: Int?
        var turn: TurnTrace?
        var turnNumber: Int?
        var turnSegment: String?
        var turnTools: [ToolEntry] = []
        var cursor = 0

        func turnAt(_ seq: Int) -> TurnTrace? {
            guard !traces.isEmpty else { return nil }
            while cursor + 1 < traces.count && traces[cursor + 1].startSeq <= seq { cursor += 1 }
            while cursor > 0 && traces[cursor].startSeq > seq { cursor -= 1 }
            let trace = traces[cursor]
            return trace.contains(seq) ? trace : nil
        }

        func flushTools(live: Bool = false) {
            guard !tools.isEmpty else { return }
            if pieceStart == nil { pieceStart = rows.count }
            if tools.count >= 3 { rows.append(.group(tools, live: live)) } else { rows += tools.map { .tool($0) } }
            tools = []
            pieceEnd = rows.count
        }

        func fold(_ trace: TurnTrace, reply: Int?, cut: Int?) -> Int? {
            guard let start = pieceStart else { return reply }
            func text(_ m: Message) -> Bool { !m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let hasFinal = rows[start..<pieceEnd].contains { row in
                if case .assistant(let m, _, _, _, _) = row { return m.finalAnswer && text(m) }
                return false
            }
            var answer = hasFinal ? nil : reply
            if let a = answer, a + 1 < pieceEnd {
                for i in (a + 1)..<pieceEnd {
                    switch rows[i] { case .tool, .group, .assistant: answer = nil; default: break }
                    if answer == nil { break }
                }
            }
            let end = answer ?? pieceEnd
            var process: [StreamItem] = [], kept: [StreamItem] = []
            var keptAnswer: Int?
            var toolCalls = 0, replies = 0
            var worked: [ToolEntry] = []
            for i in start..<end {
                switch rows[i] {
                case .tool(let entry): toolCalls += 1; worked.append(entry); process.append(rows[i])
                case .group(let entries, _): toolCalls += entries.count; worked += entries; process.append(rows[i])
                case .assistant(let m, _, _, _, _) where m.finalAnswer && text(m):
                    if !m.thinking.isEmpty { process.append(.assistant(m, thinking: true, text: false, actions: false, footnote: nil)) }
                    keptAnswer = kept.count
                    kept.append(.assistant(m, thinking: false, text: true, actions: false, footnote: nil))
                case .assistant(let m, _, _, _, _):
                    if text(m) { replies += 1 }
                    process.append(rows[i])
                case .notice: process.append(rows[i])
                default: kept.append(rows[i])
                }
            }
            var answerRow: StreamItem? = answer.map { rows[$0] }
            if case .assistant(let m, _, _, _, _)? = answerRow, !m.thinking.isEmpty {
                process.append(.assistant(m, thinking: true, text: false, actions: false, footnote: nil))
                answerRow = .assistant(m, thinking: false, text: true, actions: false, footnote: nil)
            }
            if toolCalls == 0 && replies == 0 && process.count <= 1 { return reply }
            let thoughts = process.filter { if case .assistant(let m, true, _, _, _) = $0 { return !m.thinking.isEmpty }; return false }.count
            // What was done, not how many calls it took: 「已完成 · 操作手机 6 步 · 改了 2 个文件」.
            let failures = worked.filter { $0.status == .failed || $0.status == .denied }.count
            var parts = [failures == 0 ? String(localized: "已完成") : String(localized: "有步骤未完成")]
            if toolCalls > 0 {
                let done = ToolSummary.parts(worked)
                parts += done.isEmpty ? [String(localized: "做了 \(toolCalls) 步操作")] : Array(done.prefix(3))
            } else if replies > 0 { parts.append(String(localized: "说明了 \(replies) 次")) }
            else if thoughts > 0 { parts.append(String(localized: "思考了 \(thoughts) 次")) }
            var replacement: [StreamItem] = [.process(trace, process, label: parts.joined(separator: " · "), failed: failures > 0, cut: cut)] + kept
            if let answerRow { replacement.append(answerRow) }
            let removed = (answer.map { $0 + 1 } ?? end) - start
            rows.replaceSubrange(start..<(start + removed), with: replacement)
            pieceEnd += replacement.count - removed
            if answerRow != nil { return start + replacement.count - 1 }
            return keptAnswer.map { start + 1 + $0 }
        }

        func close(cut: Int? = nil) {
            flushTools()
            let last = cut == nil
            let done = turn.flatMap { !$0.running && $0.endSeq != nil ? $0 : nil }
            var index = lastText
            if foldTurns && !main, let done, pieceStart != nil, done.completed { index = fold(done, reply: index, cut: cut) }
            let footnote = last ? done : nil
            if let index, case .assistant(let m, let thinking, let text, _, _) = rows[index] {
                rows[index] = .assistant(m, thinking: thinking, text: text, actions: true, footnote: footnote)
            } else if let footnote, !rows.isEmpty {
                rows.insert(.footnote(footnote), at: pieceEnd); pieceEnd += 1
            }
            lastText = nil
            pieceStart = nil
            guard last else { return }
            let files = TurnFileChange.collect(turnTools)
            if !files.isEmpty {
                let anchor = turnTools.first { $0.step.kind == .edit }?.step.id ?? "\(pieceEnd)"
                rows.insert(.changes(files, anchor: anchor), at: pieceEnd); pieceEnd += 1
            }
            if let (page, anchor) = BrowserPage.last(in: turnTools.map(\.step)) {
                rows.insert(.browser(page, anchor: anchor, latest: false), at: pieceEnd); pieceEnd += 1
            }
            let key = turn.map { HostDeliverable.turnKey(following, $0.turn) } ?? turnNumber.map { HostDeliverable.turnKey(turnSegment ?? following, $0) }
            if let key, !shownFiles.contains(key), let cards = deliverables[key], !cards.isEmpty {
                shownFiles.insert(key)
                rows.insert(.files(cards, key: key), at: pieceEnd); pieceEnd += 1
            }
            turnTools = []
            turnNumber = nil
            turnSegment = nil
            pieceEnd = rows.count
        }

        // The main conversation's segments: a line where the segment changes between two of the person's messages,
        // and above the first one when nothing older is left to read and that segment did not open the conversation.
        var lastSegment: String?
        var lastStamp: Date?
        for (i, m) in messages.enumerated() {
            let segment = chat.segmentKey(of: m)
            if let seq = m.sequence {
                let owner = segment == following ? turnAt(seq) : nil
                if owner?.startSeq != turn?.startSeq {
                    close()
                    turn = owner
                }
            }
            if let number = m.turn {
                // A turn of another session starts here: what the last one left is closed first.
                if turn == nil, let open = turnNumber, turnSegment != segment || (open != number && segment != following) { close() }
                turnNumber = number; turnSegment = segment
            }
            if let step = m.tool {
                var approval: Object?
                // In the main conversation the step is not drawn, so its approval stands as a card of its own.
                if !main, let pending = byCall[Conversation.callID(of: step)] {
                    approval = pending
                    if let id = pending["eventId"] as? String { attached.insert(id) }
                }
                let entry = ToolEntry(id: m.id, step: step, status: chat.toolStatus(step, turn: m.turn, segment: segment), approval: approval)
                tools.append(entry)
                turnTools.append(entry)
            } else if m.outgoing {
                if let current = turn, m.sequence != nil || current.running {
                    close(cut: m.sequence ?? Int.max)
                } else {
                    close()
                    if m.sequence == nil { turn = nil }
                }
                if let segment = chat.segment(of: m) {
                    // What another device handed over gets no line above it: the line under it says where it came from.
                    if segment.hasPrefix(Conversation.carriedPrefix) {}
                    else if let lastSegment, lastSegment != segment { rows.append(.segment(segment)) }
                    else if lastSegment == nil, !chat.hasOlder, (PAKernel.segmentReason(segment) ?? "start") != "start" { rows.append(.segment(segment)) }
                    lastSegment = segment
                }
                // A time over the first turn on the page and over one that comes half an hour or more after the last;
                // not under a segment line, which says its own time. A message still on its way is now.
                let sent = m.time ?? (m.sequence == nil ? Date() : nil)
                if let sent {
                    let underLine: Bool = { if case .segment? = rows.last { return true }; return false }()
                    if !underLine, lastStamp.map({ sent.timeIntervalSince($0) >= 30 * 60 }) ?? true {
                        rows.append(.stamp(sent, anchor: m.id.uuidString))
                    }
                    lastStamp = sent
                }
                rows.append(.user(m))
                pieceEnd = rows.count
            } else if let notice = m.notice {
                flushTools()
                // Stands where the person's message would: before the turn, outside what folds.
                if notice.kind == "late" { rows.append(.notice(m)); pieceEnd = rows.count; continue }
                if notice.kind == "aborted", i > 0, messages[i - 1].interrupted { continue }
                if pieceStart == nil { pieceStart = rows.count }
                rows.append(.notice(m))
                pieceEnd = rows.count
            } else {
                // A saved reply with nothing to show (some models write "\n\n" before every tool call) gets no
                // row: it would stand as an empty bubble and split the tool calls around it into single rows.
                // The streaming reply keeps its row, since its words land without the rows being derived again.
                if m.sequence != nil, m.thinking.isEmpty, m.images.isEmpty, !m.text.contains(where: { !$0.isWhitespace }) { continue }
                flushTools()
                if pieceStart == nil { pieceStart = rows.count }
                rows.append(.assistant(m, thinking: true, text: true, actions: false, footnote: nil))
                if !m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lastText = rows.count - 1 }
                pieceEnd = rows.count
            }
        }
        // The segment the chat follows has nothing on screen yet (a new day, or just taken over): its line goes under
        // what came before, so the page reads as the same conversation going on.
        if let lastSegment, let current = chat.currentSegment, lastSegment != current,
           !messages.contains(where: { chat.segment(of: $0) == current }) { rows.append(.segment(current)) }
        if running {
            flushTools(live: true)
            // The browser the running turn is using, live, at the bottom.
            if let (page, anchor) = BrowserPage.last(in: turnTools.map(\.step)) { rows.append(.browser(page, anchor: anchor, latest: false)) }
        } else { close() }
        // Only the last browser card shows the live page.
        if let last = rows.lastIndex(where: { if case .browser = $0 { return true }; return false }),
           case .browser(let page, let anchor, _) = rows[last] { rows[last] = .browser(page, anchor: anchor, latest: true) }
        if main { rows = rows.flatMap(mainRows) }
        // The icon row and the turn's time stand under the latest reply only; earlier replies open the same menu on a
        // long press, and 对话详情 › 过程 keeps every turn's time.
        if let latest = rows.lastIndex(where: { if case .assistant(_, _, _, true, _) = $0 { return true }; return false }) {
            for i in rows.indices where i != latest {
                if case .assistant(let m, let thinking, let text, true, _) = rows[i] {
                    rows[i] = .assistant(m, thinking: thinking, text: text, actions: false, footnote: nil)
                }
            }
            rows = rows.enumerated().filter { index, row in
                if case .footnote = row { return index > latest }
                return true
            }.map(\.element)
        }
        for item in approvals where !attached.contains(item["eventId"] as? String ?? "") { rows.append(.interaction(item)) }
        for item in chat.interactions where item["event"] as? String == "user-questions/request" { rows.append(.interaction(item)) }
        return rows
    }

    // MARK: Body

    private struct Placed: Identifiable {
        let item: StreamItem
        let gap: CGFloat
        let first: Bool
        let index: Int
        var id: String { item.id }
    }

    private static func positioned(_ rows: [StreamItem]) -> [Placed] {
        rows.indices.map { Placed(item: rows[$0], gap: rows[$0].gap(after: $0 > 0 ? rows[$0 - 1] : nil), first: $0 == 0, index: $0) }
    }

    /// Streaming text updates only the assistant row. Rebuild turn groups for structural changes.
    private func projectedRows() -> [StreamItem] {
        if projection.revision != chat.historyRevision || projection.fold != foldTurns || projection.main != showsWorkElsewhere
            || projection.locale != locale.identifier {
            let rows = derive()
            projection.rows = rows
            projection.placed = Self.positioned(rows)
            projection.ids = rows.map(\.id)
            projection.pending = Set(rows.compactMap { row in
                if case .user(let message) = row, message.sequence == nil, !message.carried { return row.id }
                return nil
            })
            projection.revision = chat.historyRevision
            projection.fold = foldTurns
            projection.main = showsWorkElsewhere
            projection.locale = locale.identifier
        }
        return projection.rows
    }

    /// 回复还没来第一个字：最后一行是刚发出的提问。
    private func waiting(_ rows: [StreamItem]) -> Bool {
        guard chat.phase == .replying, !chat.preparingPhoneCommand, case .user? = rows.last else { return false }
        return true
    }

    /// To the end of the list, unless it all fits on screen: scrolling short content to the bottom pulls it
    /// past the top bar and it springs back, so every streamed word made a new conversation shake.
    private func isBlank() -> Bool {
        presence.blank(derive().map { "\(listEpoch):\($0.id)" }, atEnd: following || nearEnd)
    }

    /// Gives the list a new identity so every row is built again, and lands at the end when following.
    private func rebuild(_ reader: ScrollViewProxy, why: String) async {
        UITrace.note("history blank \(why): rows=\(derive().count) drawn=\(presence.onScreen.count) \(probe.summary); rebuilt")
        listEpoch += 1
        try? await Task.sleep(for: .milliseconds(150))
        if following { toLatest(reader) }
    }

    /// In front: once rows settle, a list with rows but none drawn is rebuilt (two looks 0.5 s apart, so a row
    /// that is only about to appear does not count).
    private func checkBlankSoon(_ reader: ScrollViewProxy, why: String) {
        blankCheck?.cancel()
        blankCheck = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, scenePhase == .active, isBlank() else { return }
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, scenePhase == .active, isBlank() else { return }
            await rebuild(reader, why: why)
        }
    }

    private func toLatest(_ reader: ScrollViewProxy) {
        guard !probe.fits else { return }
        reader.scrollTo("latest", anchor: .bottom)
    }

    /// 回到底部. A lazy list aims the glide by the guessed heights of rows it has not drawn yet, so a glide from far up
    /// can stop short of the end; once it stops, the list goes the rest of the way without one.
    private func jumpToEnd(_ reader: ScrollViewProxy) {
        following = true
        unseen = false
        if Motion.reduced { reader.scrollTo("latest", anchor: .bottom) }
        else { withAnimation(Motion.std(Motion.emphasized)) { reader.scrollTo("latest", anchor: .bottom) } }
        landing?.cancel()
        landing = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Motion.emphasized + 0.1))
            guard !Task.isCancelled else { return }
            UITrace.note("history jump landed toEnd=\(Int(probe.toEnd)) \(probe.summary)")
            var tries = 0
            while !Task.isCancelled, following, probe.toEnd > 1, tries < 6 {
                reader.scrollTo("latest", anchor: .bottom)
                tries += 1
                try? await Task.sleep(for: .milliseconds(100))
            }
            if tries > 0 { UITrace.note("history jump settled toEnd=\(Int(probe.toEnd)) after \(tries) \(probe.summary)") }
        }
    }

    private func follow(animated: Bool) {
        guard following, let proxy, !probe.fits else { return }
        if animated && !Motion.reduced {
            withAnimation(Motion.std(Motion.standard)) { proxy.scrollTo("latest", anchor: .bottom) }
        } else {
            proxy.scrollTo("latest", anchor: .bottom)
        }
    }

    var body: some View {
        let rows = projectedRows()
        // A reload (reconnect, back from the background) rebuilds every row with new ids: count it as a fresh open.
        let reloaded = ledger.prime(projection.ids, pending: projection.pending,
                                    session: chat.connection.map { $0.sessionID + "#" + $0.sessionGeneration.uuidString })
        let _ = reloaded ? UITrace.note("history baseline rows=\(rows.count) messages=\(chat.messages.count) session=\(Log.session(chat.connection?.sessionID)) generation=\(chat.connection?.sessionGeneration.uuidString.prefix(8) ?? "-")") : ()
        let waitingForReply = waiting(rows)
        let liveReply = chat.streamingReply
        GeometryReader { viewport in
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if chat.hasOlder || chat.loadingOlder {
                            Group {
                                if chat.loadingOlder { ProgressView().controlSize(.small) }
                                else if chat.olderLoadFailed { Button("重试") { autoLoad(rows, viewport: viewport.size, retry: true) } }
                                // Another device: its older messages come only when asked for, a page at a time.
                                else if chat.olderOnRequest {
                                    Button("加载更早的") { autoLoad(rows, viewport: viewport.size, retry: true) }
                                        .font(.footnote.weight(.semibold)).foregroundStyle(ChatColors.muted)
                                        .accessibilityIdentifier("loadOlderMessages")
                                }
                                else { Color.clear }
                            }
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .onAppear { topVisible = true; if !chat.olderOnRequest { autoLoad(rows, viewport: viewport.size) } }
                            .onDisappear { topVisible = false }
                            .accessibilityLabel(chat.loadingOlder ? "正在加载更早消息" : "")
                        }
                        // 无痕旁聊: said once at the top, where the conversation begins.
                        if !chat.hasOlder, PAKernel.isIncognito(chat.connection?.sessionID) {
                            IncognitoNote().frame(maxWidth: .infinity).padding(.bottom, 16)
                        }
                        ForEach(projection.placed) { placed in
                            rowView(placed.item, liveReply: liveReply)
                                .modifier(StreamEntrance(play: ledger.play(placed.id, index: placed.index, count: rows.count),
                                                         rise: placed.item.isUser))
                                .padding(.top, placed.gap)
                                .background {
                                    if placed.first {
                                        GeometryReader { geometry in
                                            Color.clear.preference(key: FirstMessageFrame.self, value: geometry.frame(in: .named("hostHistory")))
                                        }
                                    }
                                }
                                .id(placed.id)
                                .onAppear { [listEpoch] in presence.appeared("\(listEpoch):\(placed.id)") }
                                .onDisappear { [listEpoch] in presence.disappeared("\(listEpoch):\(placed.id)") }
                        }
                        if waitingForReply {
                            TypingDots().padding(.top, 14).frame(maxWidth: .infinity, alignment: .leading)
                                .transition(.asymmetric(insertion: .opacity.animation(Motion.std(Motion.quick)),
                                                        removal: .opacity.animation(.linear(duration: 0.09))))
                        }
                        // The list's very end, its bottom margin included: scrolled to, nothing is left below.
                        Color.clear.frame(height: 1).padding(.bottom).id("latest")
                    }
                    .animation(.linear(duration: 0.09), value: waitingForReply)
                    .padding(.horizontal).padding(.top)
                    // One readable column on a wide iPad, the composer's width.
                    .frame(maxWidth: 692).frame(maxWidth: .infinity)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: HistoryEnd.self, value: geometry.frame(in: .named("hostHistory")).maxY)
                        }
                    }
                }
                // A new identity builds the whole list again and, like opening the conversation, starts at the end.
                .id(listEpoch)
                .coordinateSpace(name: "hostHistory")
                #if os(iOS)
                .environment(\.chatHistoryFollowing, $following)
                #endif
                .accessibilityIdentifier("hostHistory")
                .modifier(StartAtEnd())
                .onAppear {
                    proxy = reader
                    // A lazy list settles its row heights after the first scroll: follow once more.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(350))
                        if following { toLatest(reader) }
                    }
                }
                .modifier(HistoryTracking(following: $following, nearEnd: $nearEnd, height: viewport.size.height) { anchor = nil })
                .modifier(ScrollProbing(probe: probe) {
                    if following, anchor == nil, !chat.loadingOlder { toLatest(reader) }
                })
                .onChange(of: scenePhase) { _, phase in
                    guard phase == .active else { return }
                    Task { @MainActor in
                        // Rows replaced in the background can leave the lazy list laid out but with no row drawn:
                        // give it a new identity so every row is built again.
                        try? await Task.sleep(for: .milliseconds(400))
                        if scenePhase == .active, isBlank() {
                            await rebuild(reader, why: "on return")
                        }
                        // Once layout has settled after coming back: what the list holds and where it is scrolled.
                        try? await Task.sleep(for: .milliseconds(600))
                        UITrace.note("history on return rows=\(derive().count) drawn=\(presence.onScreen.count) messages=\(chat.messages.count) chat=\(chat.phase) following=\(following) nearEnd=\(nearEnd) \(probe.summary) viewport \(Int(viewport.size.height))")
                    }
                }
                .onPreferenceChange(FirstMessageFrame.self) { probe.firstFrame = $0 }
                .onChange(of: rows.first?.id) { _, _ in
                    if let anchor {
                        reader.scrollTo(anchor.id, anchor: anchor.point)
                        self.anchor = nil
                    } else if following { toLatest(reader) }
                }
                .onChange(of: chat.messages.last?.id, initial: true) { old, id in
                    // A new row glides into view; the first layout just lands at the end.
                    if old != nil, chat.messages.last?.outgoing == true { following = true; unseen = false }
                    if following && id != nil {
                        if old == nil { toLatest(reader) } else { follow(animated: true) }
                    } else if id != nil { unseen = true }
                }
                .onChange(of: chat.messages.last?.text) { _, _ in
                    if following { toLatest(reader) } else { unseen = true }
                }
                .onChange(of: chat.phase) { _, _ in
                    if following { toLatest(reader) }
                    checkBlankSoon(reader, why: "after phase \(chat.phase)")
                }
                // The list can also lose every drawn row in front, e.g. when a finished turn reshapes its rows.
                .onChange(of: rows.count) { _, _ in checkBlankSoon(reader, why: "after rows changed") }
                .onChange(of: chat.interactions.count) { _, _ in
                    if following { toLatest(reader) }
                }
                // Rotation and the keyboard resize the list; the latest reply must not end up behind the composer.
                .onChange(of: viewport.size) { _, _ in
                    guard following || nearEnd else { return }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(120))
                        if following { toLatest(reader) }
                    }
                }
                .onChange(of: following) { _, value in
                    if value { unseen = false } else { autoLoad(rows, viewport: viewport.size) }
                }
                .onChange(of: chat.loadingOlder) { _, loading in
                    if !loading { autoLoad(rows, viewport: viewport.size) }
                }
                .overlay(alignment: .bottomTrailing) {
                    // Pops in from 0.6× on a spring, leaves in 160ms.
                    ZStack {
                        if !following && !nearEnd {
                            JumpToBottom(waiting: chat.interactions.count, unseen: unseen) { jumpToEnd(reader) }.padding(12)
                            .transition(.asymmetric(insertion: .scale(scale: 0.6).combined(with: .opacity),
                                                    removal: .scale(scale: 0.8).combined(with: .opacity).animation(Motion.enter(Motion.quick))))
                        }
                    }.animation(Motion.popSpring, value: !following && !nearEnd)
                }
                .overlay(alignment: .bottom) {
                    if let toast = chat.forkToast {
                        ForkToast(text: toast, parent: chat.forkParent, chat: chat).padding(.bottom, !following && !nearEnd ? 64 : 12).padding(.horizontal, 16)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.easeInOut(duration: 0.25), value: chat.forkToast)
                .sheet(item: $trajectory) { target in
                    TrajectorySheet(chat: chat, startSeq: target.id)
                        .presentationDetents([.medium, .large])
                        .desktopSheet(width: 540, height: 460)
                }
                #if os(iOS)
                .sheet(item: $destination) { target in
                    NavigationStack {
                        Group {
                            switch target {
                            case .account: DeepSeekAccountPage()
                            case .chatGPT: ChatGPTAccountPage()
                            case .apiKeys: ThirdPartyListPage()
                            }
                        }
                        .inlineNavigationTitle()
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { destination = nil } } }
                    }
                }
                #endif
            }
        }
    }

    /// Older messages load when the top comes into view (after the person scrolled, or when everything fits).
    private func autoLoad(_ rows: [StreamItem], viewport: CGSize, retry: Bool = false) {
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard topVisible, retry || !chat.olderLoadFailed, retry || !following || nearEnd, chat.hasOlder, !chat.loadingOlder else { return }
            let firstFrame = probe.firstFrame
            if let first = rows.first, !firstFrame.isNull {
                let span = viewport.height - firstFrame.height
                let y = abs(span) > 1 ? firstFrame.minY / span : 0
                anchor = (first.id, UnitPoint(x: 0.5, y: y))
            }
            let first = chat.messages.first?.id
            await chat.loadOlder()
            if first == chat.messages.first?.id { anchor = nil }
        }
    }

    // MARK: Row views

    @ViewBuilder private func rowView(_ row: StreamItem, liveReply: Message?) -> some View {
        switch row {
        case .user(let m): userRow(m)
        case .assistant(let m, let thinking, let text, let actions, let footnote):
            let current = liveReply.flatMap { $0.id == m.id ? $0 : nil } ?? m
            assistantRow(current, thinking: thinking, text: text, actions: actions, footnote: footnote)
        case .tool(let entry):
            ToolRowView(step: entry.step, status: entry.status, workspace: chat.workspace, host: chat.connection, chat: chat, approval: entry.approval, disclosure: entry.disclosure(in: $openedTools))
        case .group(let entries, let live):
            ToolGroupView(entries: entries, live: live, workspace: chat.workspace, host: chat.connection, chat: chat, opened: $openedTools)
        case .notice(let m):
            NoticeRowView(notice: m.notice ?? TurnNotice(kind: "error"), action: noticeAction(m))
        case .process(_, let items, let label, let failed, _):
            AnyView(TurnProcessView(label: label, failed: failed) {
                ForEach(items.indices, id: \.self) { i in
                    rowView(items[i], liveReply: liveReply).padding(.top, items[i].gap(after: i > 0 ? items[i - 1] : nil))
                }
            })
        case .footnote(let trace):
            HStack { Spacer(); TurnFootnote(trace: trace) { trajectory = SheetTarget(id: trace.startSeq) } }
        case .changes(let files, _):
            ChangeCardView(files: files, workspace: chat.workspace)
        case .files(let files, _):
            if let host = chat.connection { HostTurnFiles(host: host, files: files) }
        case .browser(let page, _, let latest):
            BrowserCard(page: page, latest: latest)
        case .interaction(let event):
            HostInteractionView(event: event, chat: chat).id(event["eventId"] as? String)
        case .segment(let segment):
            EmptyView().id(segment)
        case .decided(let entry, let outcome):
            DecisionCard(entry: entry, outcome: outcome, workspace: chat.workspace)
        case .event(let entry):
            HStack(spacing: 8) {
                Image(systemName: ChatStep.symbol(for: entry.step.name)).font(.system(size: 14)).foregroundStyle(ChatColors.muted)
                Text(verbatim: [entry.step.verb, entry.step.summary(in: chat.workspace)].filter { !$0.isEmpty }.joined(separator: String(localized: "：")))
                    .font(.subheadline).foregroundStyle(ChatColors.secondary).lineLimit(2)
                Spacer(minLength: 0)
            }.padding(.horizontal, 4).accessibilityElement(children: .combine)
        case .stamp(let date, _):
            Text(verbatim: Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened) : ChatTime.when(date))
                .font(.caption).foregroundStyle(ChatColors.muted)
                .frame(maxWidth: .infinity).accessibilityAddTraits(.isStaticText)
        }
    }

    @ViewBuilder private func userRow(_ m: Message) -> some View {
        // A message sent while Pallas works is delivered and read before its next step: no 「插话中」, no dimming.
        let pending = m.sequence == nil && !m.carried && !chat.botSession && !m.steering
        VStack(alignment: .trailing, spacing: 6) {
            if let host = chat.connection, !m.images.isEmpty {
                if m.images.count > 1 {
                    AttachmentGrid(count: m.images.count) { side in
                        HostImageGallery(host: host, images: m.images, square: side)
                    }
                } else { HostImageGallery(host: host, images: m.images) }
            } else if !m.drafts.isEmpty {
                DraftImageStack(images: m.drafts.filter(\.isImage))
            }
            let pickedFiles = m.pickedFileSources.isEmpty ? m.drafts.filter { !$0.isImage } : m.pickedFileSources
            ForEach(m.files.indices, id: \.self) { index in
                FileAttachmentCard(name: m.files[index], draft: pickedFiles.indices.contains(index) && pickedFiles[index].name == m.files[index] ? pickedFiles[index] : nil,
                                   source: m.fileSources.indices.contains(index) ? m.fileSources[index] : nil, host: chat.connection)
            }
            if !m.bubbleText.isEmpty {
                MessageBubble(text: m.bubbleText, outgoing: true, font: font,
                              share: { share(m.id) }, quote: quote,
                              edit: action(.edit, m),
                              forget: chat.canForget(m) ? { Task { await chat.forget(m) } } : nil,
                              broughtFrom: AppPrompts.sideChatNote(in: m.prompt ?? m.text)?.title,
                              reaction: reaction(m),
                              react: reactAction(m))
            }
            if m.failed {
                HStack(spacing: 4) {
                    Label("未送达 · 已保留", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(ChatColors.muted)
                    if let held = chat.heldForModel, held.requestID == m.requestID {
                        Button("选择模型") { chat.askForModel() }.font(.caption.weight(.semibold))
                            .accessibilityIdentifier("heldPickModel")
                    }
                    Button("编辑后重发") { chat.editFailed(m.id) }.font(.caption.weight(.semibold))
                }.padding(.trailing, 8)
            } else if pending {
                Label("发送中", systemImage: "clock").font(.caption).foregroundStyle(ChatColors.muted)
                    .padding(.trailing, 8)
                    .transition(.reveal(Motion.standard))
            }
        }
        .opacity(pending && !m.failed ? 0.72 : 1)
        .animation(Motion.std(Motion.quick), value: pending)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    @ViewBuilder private func assistantRow(_ m: Message, thinking: Bool, text: Bool, actions: Bool, footnote: TurnTrace?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if thinking && !m.thinking.isEmpty {
                ThinkingRow(text: m.thinking, active: m.sequence == nil && chat.phase == .replying && !m.text.contains(where: { !$0.isWhitespace }))
            }
            if text {
                if let host = chat.connection, !m.images.isEmpty {
                    HostImageGallery(host: host, images: m.images).frame(maxWidth: .infinity, alignment: .leading)
                }
                // Only line breaks or spaces so far (the streaming reply before its first word): no bubble, so no lone ⋯.
                if m.text.contains(where: { !$0.isWhitespace }) {
                    MessageBubble(text: m.text, outgoing: false, font: font,
                                  share: { share(m.id) }, quote: quote,
                                  fork: action(.fork, m), retry: action(.retry, m),
                                  bring: bringBack(m), retryInPlace: chat.isMainThread,
                                  showActions: actions,
                                  footnote: footnote.map { trace in AnyView(TurnFootnote(trace: trace) { trajectory = SheetTarget(id: trace.startSeq) }) },
                                  interrupted: m.interrupted, busy: chat.forking,
                                  live: m.sequence == nil && !m.carried && chat.phase == .replying,
                                  reaction: reaction(m),
                                  react: reactAction(m),
                                  onReveal: { follow(animated: false) })
                }
            }
        }
    }

    /// The next step on the last notice of a finished turn: 「压缩对话」「去充值」「去登录」「去设置」, else 「重试」 or 「继续」.
    private func noticeAction(_ notice: Message) -> (label: String, run: () -> Void)? {
        guard chat.phase == .ready, !chat.forking, let kind = notice.notice?.kind else { return nil }
        let code = notice.notice?.code ?? ""
        let messages = chat.messages
        guard let at = messages.lastIndex(where: { $0.id == notice.id }),
              messages[(at + 1)...].allSatisfy({ $0.notice?.kind == "retry" }) else { return nil }
        // The account and the saved keys are this iPhone's; a computer keeps its own.
        if kind == "error" {
            switch code {
            case "CONTEXT_WINDOW_EXCEEDED":
                return (String(localized: "压缩对话"), { compact() })
            #if os(iOS)
            case "QUOTA", "ACCOUNT_QUOTA":
                guard let host = chat.connection, EmbeddedEngine.shared.owns(host), DeepSeekAccount.shared.signedIn else { return nil }
                return (String(localized: "去充值"), { destination = .account })
            case "AUTH", "INVALID_CREDENTIAL", "MISSING_CREDENTIAL":
                guard let host = chat.connection, EmbeddedEngine.shared.owns(host) else { return nil }
                if chat.modelProvider == ChatGPTChannel.route {
                    return (ChatGPTAccount.shared.signedIn ? String(localized: "去设置") : String(localized: "去登录"), { destination = .chatGPT })
                }
                let ownKey = notice.notice?.message?.hasPrefix("llm-pi-ai") == true
                    || (!DeepSeekAccount.shared.signedIn && !ThirdPartyProviders.load().isEmpty)
                if ownKey { return (String(localized: "去设置"), { destination = .apiKeys }) }
                return (DeepSeekAccount.shared.signedIn ? String(localized: "去设置") : String(localized: "去登录"), { destination = .account })
            #endif
            default: break
            }
        }
        let repeatable: Bool
        switch kind {
        case "error":
            repeatable = !["AUTH", "INVALID_CREDENTIAL", "QUOTA", "CLIENT_UPGRADE_REQUIRED", "MODEL_UNSUPPORTED", "UNSUPPORTED_REASONING_EFFORT", "MISSING_CREDENTIAL"].contains(code)
                && !code.hasPrefix("ACCOUNT_")
        case "interrupted", "max-tokens": repeatable = true
        default: repeatable = false
        }
        guard repeatable, !messages.suffix(from: at).contains(where: { $0.outgoing && !$0.failed && $0.sequence == nil && !chat.botSession }) else { return nil }
        var prompt: Message?
        var worked = false
        var i = at - 1
        while i >= 0 && prompt == nil {
            let item = messages[i]
            if let other = item.notice, other.kind != "retry" { break }
            if item.outgoing { prompt = item } else if item.tool != nil || !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { worked = true }
            i -= 1
        }
        guard let prompt else { return nil }
        if kind == "error", !worked, !prompt.hasAttachment, let text = prompt.prompt, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (String(localized: "重试"), { Task { await chat.send(text) } })
        }
        return (String(localized: "继续"), { Task { await chat.send(AppPrompts.continueChat) } })
    }

    /// 「压缩对话」: the engine's own compaction, so the person never types a command.
    private func compact() {
        guard let host = chat.connection, !host.sessionID.isEmpty else { return }
        Task {
            do {
                let reply = try await host.rpc("commands/execute", args: ["agentId": host.sessionID, "line": "/compact",
                                                                          "submittedAttachments": [] as [Any]])
                let result = reply["result"] as? Object
                if result?["kind"] as? String == "success" {
                    chat.notice = String(localized: "对话已压缩，可以接着聊。")
                } else {
                    chat.notice = String(localized: "没能压缩对话。可以新开一个对话接着聊。")
                }
            } catch { chat.notice = String(localized: "没能压缩对话。可以新开一个对话接着聊。") }
        }
    }
}

// MARK: - Stream pieces

/// 「回到底部」: a round button with a dot when something new arrived; 「N 项待确认」 while approvals wait.
private struct JumpToBottom: View {
    let waiting: Int
    let unseen: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            if waiting > 0 {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.shield").foregroundStyle(Color.orange)
                    Text("\(waiting) 项待确认").font(.subheadline.weight(.medium)).monospacedDigit().foregroundStyle(ChatColors.ink)
                    Image(systemName: "arrow.down").font(.system(size: 14, weight: .semibold)).foregroundStyle(ChatColors.muted)
                }.padding(.horizontal, 16).frame(height: 44).chatCapsule()
            } else {
                Image(systemName: "arrow.down").font(.system(size: 18, weight: .semibold)).foregroundStyle(ChatColors.ink)
                    .frame(width: 44, height: 44).chatCapsule()
                    .overlay(alignment: .topTrailing) {
                        ZStack {
                            if unseen {
                                Circle().fill(Color.accentColor).frame(width: 9, height: 9)
                                    .overlay(Circle().stroke(ChatColors.chip, lineWidth: 1.5)).offset(x: -2, y: 2)
                                    .transition(.scale(scale: 0.2).combined(with: .opacity))
                            }
                        }.animation(Motion.popSpring, value: unseen)
                    }
            }
        }.buttonStyle(.pressable)
            .animation(Motion.std(Motion.quick), value: waiting > 0)
            .accessibilityLabel(waiting > 0 ? "\(waiting) 项待确认，回到底部" : "回到底部")
            .accessibilityIdentifier("回到底部")
    }
}

/// 「已在新对话中继续」 with 返回原对话, after a fork.
private struct ForkToast: View {
    let text: String
    let parent: String?
    @ObservedObject var chat: Conversation
    var body: some View {
        HStack(spacing: 10) {
            Text(text).font(.subheadline).foregroundStyle(ChatColors.ink).lineLimit(1)
            Spacer(minLength: 4)
            if let parent {
                Button("返回原对话") {
                    chat.dismissForkToast()
                    Task { await chat.openSession(parent) }
                }.font(.subheadline.weight(.semibold))
            }
        }
        .padding(.leading, 16).padding(.trailing, 12).frame(minHeight: 44)
        .chatCapsule()
        .task(id: text) {
            try? await Task.sleep(for: .seconds(5))
            if chat.forkToast == text { chat.dismissForkToast() }
        }
    }
}

/// 「已停止」「余额不足」「对话太长」「出错了，没有完成」… with the next step as a button (重试 / 继续 / 压缩对话 / 去充值 / 去设置).
/// The error code and the service's own wording only show when the row is tapped open.
private struct NoticeRowView: View {
    let notice: TurnNotice
    let action: (label: String, run: () -> Void)?
    @State private var expanded = false

    private static func failureText(_ code: String?) -> String {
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
        case "UNSUPPORTED_REASONING_EFFORT": return String(localized: "当前模型不支持这个思考深度，调低一档或换个模型")
        // 手机操控 stopped the turn itself: say why.
        case "PHONE_REPEATED_INVALID_OPEN": return String(localized: "两次都没认出要打开哪个 App，已停止操作手机。说出 App 的名字再试")
        case "PHONE_INVALID_ARGUMENT_STREAM": return String(localized: "这一步手机操作没有生成好，没有执行。再试一次")
        case let value? where value.range(of: #"^HTTP_5\d\d$"#, options: .regularExpression) != nil: return String(localized: "模型服务暂时不可用，稍后再试")
        default: return String(localized: "出错了，没有完成")
        }
    }

    private var content: (icon: String, text: String) {
        switch notice.kind {
        case "error":
            if notice.code == "MISSING_CREDENTIAL" {
                return ("key", notice.message?.hasPrefix("llm-pi-ai") == true ? String(localized: "这个模型服务还没有填 API Key") : String(localized: "还没有登录 DeepSeek 账号"))
            }
            return ("exclamationmark.triangle", Self.failureText(notice.code))
        case "aborted": return ("stop.circle", String(localized: "已停止"))
        case "max-tokens": return ("text.badge.xmark", String(localized: "一次写不完，已停在这里"))
        case "blocked": return ("hand.raised", String(localized: "被安全规则或插件拦下，没有继续。换个说法再试"))
        case "interrupted": return ("arrow.triangle.2.circlepath", String(localized: "中途重启过，这一轮没有做完"))
        case "late": return ("clock.badge.exclamationmark", notice.message ?? "")
        case "retry":
            if let retry = notice.retry {
                return ("arrow.clockwise", notice.maxRetries.map { String(localized: "请求失败，正在重试（\(retry)/\($0)）") } ?? String(localized: "请求失败，正在重试（第 \(retry) 次）"))
            }
            return ("arrow.clockwise", String(localized: "请求失败，正在重试"))
        default: return ("info.circle", notice.message ?? "")
        }
    }

    var body: some View {
        let error = notice.kind == "error"
        let details = error ? [notice.code, notice.message].compactMap { $0 }.joined(separator: "\n") : ""
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: StreamRow.gap) {
                Image(systemName: content.icon).font(.system(size: error ? 12 : 15, weight: error ? .semibold : .regular))
                    .foregroundStyle(error ? Color.red : ChatColors.muted)
                    .frame(width: error ? 22 : 24, height: error ? 22 : 24)
                    .background(error ? Color.red.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .frame(width: StreamRow.lead, height: StreamRow.lead)
                Text(content.text).font(.footnote).foregroundStyle(error ? Color.red : ChatColors.muted)
                    .padding(.top, 3).frame(maxWidth: .infinity, alignment: .leading)
                if let action {
                    Button(action.label, action: action.run).font(.footnote.weight(.semibold))
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                        .buttonStyle(.plain).foregroundStyle(Color.accentColor)
                }
            }
            .padding(.vertical, 4).frame(minHeight: StreamRow.minHeight)
            .contentShape(Rectangle())
            .onTapGesture { if !details.isEmpty { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } } }
            if expanded && !details.isEmpty {
                Text(verbatim: details).font(.footnote).foregroundStyle(ChatColors.muted).textSelection(.enabled)
                    .padding(.leading, StreamRow.indent).padding(.bottom, 8)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// The quiet per-turn footnote 「47 秒 ›」 (and the spend when a price is known) that opens 本轮过程; steps and usage are in there.
private struct TurnFootnote: View {
    let trace: TurnTrace
    let open: () -> Void
    @AppStorage(ModelPricing.storageKey) private var prices = Data()
    var body: some View {
        let time = trace.duration.map(ChatFormat.span) ?? String(localized: "进行中")
        // Only at a price the person entered; the host reports no spend.
        let cost = trace.cost(ModelPricing.decode(prices)).map { ModelPricing.label($0.amount, currency: $0.currency) }
        let full = [time, cost].compactMap { $0 }.joined(separator: " · ")
        Button(action: open) {
            HStack(spacing: 2) {
                ViewThatFits(in: .horizontal) {
                    Text(full)
                    Text(time)
                }.lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
            }
            .font(.caption).monospacedDigit().foregroundStyle(ChatColors.muted)
            .padding(.leading, 8).frame(minHeight: 36).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(String(localized: "本轮 ") + full + String(localized: "，查看本轮过程"))
    }
}

// MARK: - Change card and diff page

/// 「改了 N 个文件」, up to three file rows, 「看看改了什么 / 还有 N 个文件 ›」. Line counts and the line-by-line view are on the page behind it.
private struct ChangeCardView: View {
    let files: [TurnFileChange]
    let workspace: String
    @State private var open: SheetTarget?

    var body: some View {
        let shown = Array(files.prefix(3))
        let hidden = files.count - shown.count
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "pencil").font(.system(size: 14, weight: .semibold)).foregroundStyle(ChatColors.muted)
                Text("改了 \(files.count) 个文件").font(.subheadline.weight(.semibold)).foregroundStyle(ChatColors.ink)
                Spacer(minLength: 8)
            }.padding(.horizontal, 14).frame(minHeight: 44)
            ForEach(shown.indices, id: \.self) { index in
                let file = shown[index]
                Button { open = SheetTarget(id: index) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: file.created ? "doc.badge.plus" : "doc.text").font(.system(size: 16))
                            .foregroundStyle(file.created ? Color.green : ChatColors.muted).frame(width: 22)
                        (Text(verbatim: file.fileName(workspace)).foregroundStyle(ChatColors.ink)
                         + Text(file.created ? "  新建" : "").font(.caption).foregroundStyle(Color.green))
                            .font(.subheadline).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                    }.padding(.horizontal, 14).frame(minHeight: 40).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .contextMenu { Button { PlatformPasteboard.copy(file.path) } label: { Label("复制文件位置", systemImage: "link") } }
                    .accessibilityLabel(file.created ? String(localized: "\(file.fileName(workspace))，新建") : file.fileName(workspace))
            }
            Divider().overlay(ChatColors.line)
            Button { open = SheetTarget(id: 0) } label: {
                HStack(spacing: 6) {
                    Text("看看改了什么").font(.subheadline.weight(.medium)).foregroundStyle(Color.accentColor)
                    Spacer(minLength: 8)
                    if hidden > 0 { Text("还有 \(hidden) 个文件").font(.footnote).foregroundStyle(ChatColors.muted) }
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(ChatColors.muted)
                }.padding(.horizontal, 14).frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel(hidden > 0 ? "看看改了什么，还有 \(hidden) 个文件" : "看看改了什么")
        }
        .background(ChatColors.chip.opacity(0.92), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(ChatColors.line, lineWidth: 0.55))
        .sheet(item: $open) { target in
            ChangeDiffPage(files: files, workspace: workspace, index: target.id)
        }
    }
}

/// 「本轮改动」: file chips, swipe between files, wrap toggle, 复制改动内容.
private struct ChangeDiffPage: View {
    let files: [TurnFileChange]
    let workspace: String
    @State var index: Int
    @State private var wrap = ChangeDiffPage.wrapPreference
    @State private var toast: String?
    @Environment(\.dismiss) private var dismiss
    @MainActor private static var wrapPreference = true

    var body: some View {
        let added = files.reduce(0) { $0 + $1.added }, removed = files.reduce(0) { $0 + $1.removed }
        NavigationStack {
            VStack(spacing: 0) {
                if files.count > 1 {
                    ScrollViewReader { chips in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(files.indices, id: \.self) { i in
                                    Button { withAnimation { index = i } } label: {
                                        HStack(spacing: 6) {
                                            Text(verbatim: files[i].fileName(workspace)).lineLimit(1)
                                            if !files[i].whole { DiffCountsText(added: files[i].added, removed: files[i].removed) }
                                        }
                                        .font(.footnote).padding(.horizontal, 12).frame(height: 32)
                                        .background(i == index ? Color.accentColor.opacity(0.14) : ChatColors.chip, in: Capsule())
                                        .overlay(Capsule().strokeBorder(i == index ? Color.accentColor.opacity(0.5) : ChatColors.line, lineWidth: 0.6))
                                        .foregroundStyle(ChatColors.ink)
                                    }.buttonStyle(.plain).id(i)
                                }
                            }.padding(.horizontal, 16).padding(.vertical, 8)
                        }.onChange(of: index) { _, value in withAnimation { chips.scrollTo(value, anchor: .center) } }
                    }
                }
                #if os(macOS)
                if files.indices.contains(index) {
                    FileDiffPane(file: files[index], workspace: workspace, wrap: wrap) { copied in show(copied) }
                        .id(index)
                }
                #else
                TabView(selection: $index) {
                    ForEach(files.indices, id: \.self) { i in
                        FileDiffPane(file: files[i], workspace: workspace, wrap: wrap) { copied in show(copied) }.tag(i)
                    }
                }.tabViewStyle(.page(indexDisplayMode: .never))
                #endif
            }
            .background(ChatColors.canvas.ignoresSafeArea())
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .screenLeading) {
                    Button { dismiss() } label: { Image(systemName: "chevron.left") }.accessibilityLabel("返回")
                }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text("本轮改动").font(.headline)
                        HStack(spacing: 6) {
                            Text("\(files.count) 个文件").font(.caption).foregroundStyle(ChatColors.muted)
                            if files.contains(where: { !$0.whole }) { DiffCountsText(added: added, removed: removed) }
                        }
                    }
                }
                ToolbarItemGroup(placement: .screenTrailing) {
                    Button { wrap.toggle(); Self.wrapPreference = wrap } label: {
                        Image(systemName: "text.word.spacing").foregroundStyle(wrap ? Color.accentColor : ChatColors.muted)
                    }.accessibilityLabel(wrap ? "不换行" : "自动换行")
                    Button {
                        PlatformPasteboard.copy(files[min(index, files.count - 1)].patch(workspace))
                        show(String(localized: "已复制改动内容"))
                    } label: { Image(systemName: "doc.on.doc") }.accessibilityLabel("复制改动内容")
                }
            }
            .overlay(alignment: .bottom) {
                if let toast {
                    Text(toast).font(.subheadline).padding(.horizontal, 16).frame(height: 40).chatCapsule().padding(.bottom, 24)
                        .transition(.opacity)
                }
            }
        }.desktopSheet(width: 620, height: 460)
    }

    private func show(_ text: String) {
        withAnimation { toast = text }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            if toast == text { withAnimation { toast = nil } }
        }
    }
}

private struct FileDiffPane: View {
    let file: TurnFileChange
    let workspace: String
    let wrap: Bool
    let notify: (String) -> Void

    private var facts: [String] {
        var facts: [String] = []
        if file.created { facts.append(String(localized: "新建文件")) } else if file.edits > 1 { facts.append(String(localized: "修改 \(file.edits) 次")) }
        return facts
    }

    var body: some View {
        let directory = file.directory(workspace)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: file.fileName(workspace)).font(.headline)
                        if !directory.isEmpty {
                            Text(verbatim: directory).font(.system(size: 12, design: .monospaced)).foregroundStyle(ChatColors.muted)
                        }
                        HStack(spacing: 8) {
                            if !file.whole { DiffCountsText(added: file.added, removed: file.removed) }
                            ForEach(facts, id: \.self) { Text($0).font(.caption).foregroundStyle(ChatColors.muted) }
                        }.padding(.top, 2)
                    }
                    Spacer(minLength: 8)
                    Button {
                        PlatformPasteboard.copy(file.path)
                        notify(String(localized: "已复制文件位置"))
                    } label: { Label("复制文件位置", systemImage: "link").font(.footnote) }
                }
                if file.whole {
                    Text("整份文档重新写过，没有逐行对比").font(.subheadline).foregroundStyle(ChatColors.muted)
                } else if file.changes.allSatisfy({ $0.after.isEmpty && ($0.before ?? "").isEmpty }) {
                    Text("空文件，没有可显示的改动").font(.subheadline).foregroundStyle(ChatColors.muted)
                } else {
                    Group {
                        if wrap {
                            diff
                        } else {
                            ScrollView(.horizontal) { diff }
                        }
                    }
                    .background(ChatColors.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }.padding(16)
        }
    }

    private var diff: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(file.changes.indices, id: \.self) { i in
                if file.changes.count > 1 {
                    Text("第 \(i + 1) 次修改（共 \(file.changes.count) 次）").font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(ChatColors.muted).padding(.horizontal, 10).padding(.vertical, 5)
                        .frame(maxWidth: wrap ? .infinity : nil, alignment: .leading)
                        .background(ChatColors.muted.opacity(0.08))
                }
                DiffLinesView(changes: [file.changes[i]], wrap: wrap).padding(.vertical, 6)
            }
        }
    }
}

// MARK: - Turn trajectory

@MainActor private extension TraceSpan {
    /// The tool call this span describes, from the stream when loaded.
    func toolStep(in chat: Conversation) -> ChatStep {
        if let callID, let real = chat.messages.last(where: { $0.tool.map(Conversation.callID) == callID })?.tool { return real }
        return ChatStep(id: "0/\(step)/" + (callID ?? "span\(seq)"), name: toolName ?? "", arguments: arguments ?? "", result: "",
                        state: open ? "running" : failed ? "error" : "ok")
    }

    func label(in chat: Conversation) -> (title: String, detail: String, code: Bool) {
        switch kind {
        case .model:
            let title = open ? String(localized: "思考") : toolCalls == 0 && hasText ? (interrupted ? String(localized: "回复（已中断）") : String(localized: "回复")) : String(localized: "思考")
            return (title, !open && toolCalls > 0 ? String(localized: "接着做 \(toolCalls) 步操作") : "", false)
        case .approval:
            let call = toolStep(in: chat)
            return (open ? String(localized: "等你确认") : String(localized: "等待确认"), (call.verb + " " + call.summary(in: chat.workspace)).trimmingCharacters(in: .whitespaces), false)
        case .question:
            return (open ? String(localized: "等你回答") : String(localized: "等待回答"), toolStep(in: chat).summary(in: chat.workspace), false)
        case .tool:
            let call = toolStep(in: chat)
            return (call.verb, call.summary(in: chat.workspace), call.summaryIsCode)
        }
    }
}

private struct SpanGlyph: View {
    let span: TraceSpan
    var body: some View {
        switch span.kind {
        case .model:
            Image(systemName: span.toolCalls == 0 && span.hasText && !span.open ? "text.bubble" : "atom")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(StreamRow.brand)
                .frame(width: 22, height: 22).background(StreamRow.brand.opacity(0.11), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        case .approval, .question:
            Image(systemName: span.kind == .approval ? "checkmark.shield" : "questionmark.bubble")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.orange)
                .frame(width: 22, height: 22).background(Color.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        case .tool: ToolGlyph(name: span.toolName ?? "")
        }
    }
}

/// 「本轮过程」: every span of the turn on a real-time axis, then the turn's token use.
private struct TrajectorySheet: View {
    @ObservedObject var chat: Conversation
    let startSeq: Int
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ModelPricing.storageKey) private var prices = Data()

    var body: some View {
        NavigationStack {
            Group {
                if let trace = chat.traces.first(where: { $0.startSeq == startSeq }) {
                    if trace.running {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            content(trace, now: context.date)
                        }
                    } else {
                        content(trace, now: trace.end ?? Date())
                    }
                } else {
                    Text("本轮记录尚未加载").foregroundStyle(ChatColors.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(ChatColors.canvas.ignoresSafeArea())
            .toolbar { Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("关闭") }
        }
    }

    private func content(_ trace: TurnTrace, now: Date) -> some View {
        let total = max(0.001, (trace.end ?? now).timeIntervalSince(trace.start))
        let note: (String, Color)?
        if trace.running { note = (String(localized: "进行中"), Color.accentColor) } else {
            switch trace.reason {
            case "aborted": note = (String(localized: "已停止"), ChatColors.muted)
            case "error": note = (String(localized: "出错了，没有完成"), Color.red)
            case "max-tokens": note = (String(localized: "一次写不完，已停在这里"), Color.orange)
            case "interrupted": note = (String(localized: "中途重启过，这一轮没有做完"), Color.orange)
            case "blocked": note = (String(localized: "被安全规则或插件拦下"), Color.orange)
            default: note = nil
            }
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    (Text("本轮过程  ") + Text(ChatFormat.span(total)).foregroundStyle(ChatColors.muted).fontWeight(.regular))
                        .font(.title2.weight(.semibold)).monospacedDigit()
                    if let note { Text(note.0).font(.footnote).foregroundStyle(note.1) }
                    let stepCount: String? = trace.steps > 0 ? String(localized: "\(trace.steps) 步") : nil
                    let wait: String? = trace.ttft.map { String(localized: "开始回复前等了 ") + ChatFormat.span($0) }
                    let spend: String? = trace.cost(ModelPricing.decode(prices)).map { String(localized: "花费 ") + ModelPricing.label($0.amount, currency: $0.currency) }
                    let facts = [stepCount, wait, spend].compactMap { $0 }
                    if !facts.isEmpty {
                        Text(facts.joined(separator: " · ")).font(.footnote).monospacedDigit().foregroundStyle(ChatColors.muted)
                            .accessibilityIdentifier("trajectoryFacts")
                    }
                }
                composition(trace)
                let rows = Self.rows(trace)
                if rows.isEmpty {
                    Text("本轮没有可计时的步骤").font(.subheadline).foregroundStyle(ChatColors.muted)
                } else {
                    VStack(spacing: 0) {
                        ForEach(rows.indices, id: \.self) { i in
                            if i > 0 { Divider().overlay(ChatColors.line).padding(.leading, 44) }
                            if rows[i].count == 1 {
                                spanTile(rows[i][0], trace: trace, total: total, now: now)
                            } else {
                                SpanGroupTile(spans: rows[i], chat: chat) { span in spanTile(span, trace: trace, total: total, now: now, inset: 20) }
                            }
                        }
                    }
                    .background(ChatColors.chip.opacity(0.92), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                usageFooter(trace)
            }.padding(16)
        }
    }

    /// The models this turn asked (and the conversation's current one), for 「单价」.
    static func models(_ trace: TurnTrace, chat: Conversation) -> [(key: String, name: String)] {
        var seen: [(key: String, name: String)] = []
        let pairs = trace.spans.filter { $0.kind == .model }.compactMap { span in span.provider.flatMap { p in span.model.map { (p, $0) } } }
            + (chat.modelProvider.isEmpty || chat.modelName.isEmpty ? [] : [(chat.modelProvider, chat.modelName)])
        for (provider, model) in pairs {
            let key = ModelPricing.key(provider: provider, model: model)
            if !seen.contains(where: { $0.key == key }) { seen.append((key, (chat.modelNames[key] ?? model) + " · " + provider)) }
        }
        return seen
    }

    /// Same step, three or more consecutive finished tool calls fold into one row.
    static func rows(_ trace: TurnTrace) -> [[TraceSpan]] {
        var rows: [[TraceSpan]] = [], run: [TraceSpan] = []
        func flush() { if run.count >= 3 { rows.append(run) } else { rows += run.map { [$0] } }; run = [] }
        for span in trace.spans {
            let groupable = span.kind == .tool && !span.open
            if groupable && (run.isEmpty || run[0].step == span.step) { run.append(span); continue }
            flush()
            if groupable { run.append(span) } else { rows.append([span]) }
        }
        flush()
        return rows
    }

    private func composition(_ trace: TurnTrace) -> some View {
        let parts: [(String, TimeInterval, Color)] = [(String(localized: "模型思考"), trace.modelTime, .accentColor), (String(localized: "执行操作"), trace.toolTime, ToolTone.terminal.color), (String(localized: "等你"), trace.waitTime, .orange)]
        let sum = max(0.001, parts.reduce(0) { $0 + $1.1 })
        return VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geometry in
                HStack(spacing: 2) {
                    ForEach(parts.indices.filter { parts[$0].1 > 0 }, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 3).fill(parts[i].2).frame(width: max(3, geometry.size.width * parts[i].1 / sum))
                    }
                }
            }.frame(height: 8)
            HStack(spacing: 14) {
                ForEach(parts.indices, id: \.self) { i in
                    HStack(spacing: 5) {
                        Circle().fill(parts[i].2).frame(width: 7, height: 7)
                        Text(parts[i].0).foregroundStyle(ChatColors.muted)
                        Text(ChatFormat.span(parts[i].1)).foregroundStyle(ChatColors.ink)
                    }
                }
            }.font(.caption).monospacedDigit()
        }
    }

    private func spanTile(_ span: TraceSpan, trace: TurnTrace, total: TimeInterval, now: Date, inset: CGFloat = 12) -> some View {
        let label = span.label(in: chat)
        let end = span.end ?? now
        let duration = end.timeIntervalSince(span.start)
        let failed = span.failed || (span.cutShort && span.kind == .tool)
        let color: Color = switch span.kind {
        case .model: .accentColor
        case .approval, .question: .orange
        case .tool: ChatStep.tone(for: span.toolName ?? "").color
        }
        return NavigationLink {
            StepDetailView(chat: chat, startSeq: trace.startSeq, spanID: span.id)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                SpanGlyph(span: span).frame(width: StreamRow.lead, height: StreamRow.lead)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        Text(label.title).font(.subheadline).foregroundStyle(span.waiting ? Color.orange : ChatColors.ink)
                        if !label.detail.isEmpty {
                            Text(verbatim: "· " + label.detail)
                                .font(label.code ? .system(size: 12, design: .monospaced) : .caption)
                                .foregroundStyle(failed ? Color.red : ChatColors.muted).lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        Text(ChatFormat.span(duration))
                            .font(.caption).monospacedDigit().foregroundStyle(ChatColors.muted)
                    }
                    GeometryReader { geometry in
                        let x = geometry.size.width * max(0, span.start.timeIntervalSince(trace.start)) / total
                        let width = max(3, geometry.size.width * duration / total)
                        ZStack(alignment: .leading) {
                            Capsule().fill(ChatColors.muted.opacity(0.1))
                            Capsule().fill(color.opacity(span.open ? 0.5 : 0.85)).frame(width: min(width, geometry.size.width - x)).offset(x: min(x, geometry.size.width - 3))
                        }
                    }.frame(height: 4)
                }
            }
            .padding(.horizontal, inset).padding(.vertical, 12)
            .background(span.waiting ? Color.orange.opacity(0.07) : Color.clear)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(String(localized: "\(label.title) \(label.detail)，") + String(localized: "用时 \(ChatFormat.span(duration))"))
    }

    private func usageFooter(_ trace: TurnTrace) -> some View {
        let usage = trace.usage
        let items: [(String, String)] = [
            (String(localized: "输入"), usage.isEmpty ? "—" : ChatFormat.tokens(usage.input)),
            (String(localized: "重复内容"), usage.cacheHitRate.map(ChatFormat.percent) ?? "—"),
            (String(localized: "输出"), usage.isEmpty ? "—" : ChatFormat.tokens(usage.output)),
        ]
        return VStack(alignment: .leading, spacing: 8) {
            Text("用量").font(.subheadline.weight(.semibold)).foregroundStyle(ChatColors.ink)
            HStack {
                ForEach(items.indices, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(items[i].1).font(.title3.weight(.semibold)).monospacedDigit()
                        Text(items[i].0).font(.caption).foregroundStyle(ChatColors.muted)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if usage.reasoning > 0 {
                Text(String(localized: "输出里思考占 ") + ChatFormat.tokens(usage.reasoning))
                    .font(.caption).foregroundStyle(ChatColors.muted)
            }
            Divider().overlay(ChatColors.line)
            NavigationLink {
                ModelPricingPage(models: Self.models(trace, chat: chat))
            } label: {
                HStack {
                    Text("花费").foregroundStyle(ChatColors.ink)
                    Spacer()
                    Text(trace.cost(ModelPricing.decode(prices)).map { ModelPricing.label($0.amount, currency: $0.currency) } ?? String(localized: "填单价后显示"))
                        .foregroundStyle(ChatColors.muted).monospacedDigit()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(ChatColors.muted)
                }.font(.subheadline).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("turnCost")
        }.padding(14).background(ChatColors.chip.opacity(0.92), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private extension Array where Element == String {
    func appending(_ value: String) -> [String] { self + [value] }
}

private struct SpanGroupTile<Tile: View>: View {
    let spans: [TraceSpan]
    @ObservedObject var chat: Conversation
    @ViewBuilder let tile: (TraceSpan) -> Tile
    @State private var expanded = false

    var body: some View {
        let entries = spans.map { span in
            ToolEntry(id: UUID(), step: span.toolStep(in: chat), status: span.failed ? .failed : .succeeded)
        }
        let duration = (spans.compactMap(\.end).max() ?? spans[0].start).timeIntervalSince(spans[0].start)
        VStack(spacing: 0) {
            Button { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } } label: {
                HStack(spacing: 8) {
                    ToolGlyph(name: ToolSummary.leadingTool(entries))
                    Text(ToolSummary.label(entries).label).font(.subheadline).foregroundStyle(ChatColors.ink).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(ChatFormat.span(duration)).font(.caption).monospacedDigit().foregroundStyle(ChatColors.muted)
                    StreamChevron(open: expanded)
                }.padding(.horizontal, 12).padding(.vertical, 12).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if expanded { ForEach(spans) { tile($0) } }
        }
    }
}

/// 「步骤详情」: one model request or tool call of a turn.
private struct StepDetailView: View {
    @ObservedObject var chat: Conversation
    let startSeq: Int
    let spanID: String

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    var body: some View {
        let trace = chat.traces.first { $0.startSeq == startSeq }
        let span = trace?.spans.first { $0.id == spanID }
        Group {
            if let trace, let span {
                if span.kind == .model { model(span, trace: trace) } else { tool(span, trace: trace) }
            } else {
                Text("这一步不在已加载的记录里").foregroundStyle(ChatColors.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .scrollContentBackground(.hidden)
        .background(ChatColors.canvas.ignoresSafeArea())
        .navigationTitle("步骤详情").inlineNavigationTitle()
    }

    private func fact(_ title: String, _ value: String, mono: Bool = false, tint: Color = ChatColors.ink) -> some View {
        LabeledContent(title) {
            Text(verbatim: value).font(mono ? .system(.subheadline, design: .monospaced) : .subheadline).foregroundStyle(tint)
                .monospacedDigit().textSelection(.enabled)
        }
    }

    private func tool(_ span: TraceSpan, trace: TurnTrace) -> some View {
        let step = span.toolStep(in: chat)
        let message = chat.messages.last { $0.tool.map(Conversation.callID) == span.callID }
        let status = message?.tool.map { chat.toolStatus($0, turn: message?.turn) } ?? (span.open ? .running : span.failed ? .failed : .succeeded)
        let state: (String, Color) = switch status {
        case .succeeded: (String(localized: "成功"), .green)
        case .failed: (String(localized: "失败"), .red)
        case .denied: (String(localized: "已拒绝"), .orange)
        case .cancelled: (String(localized: "已取消"), ChatColors.muted)
        case .awaitingApproval: (String(localized: "等你确认"), .orange)
        case .running: (String(localized: "进行中"), .accentColor)
        }
        let wait = trace.spans.first { $0.kind == .approval && $0.callID == span.callID && $0.callID != nil }
        let summary = step.summary(in: chat.workspace)
        return List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(span.kind == .question ? String(localized: "提问") : step.verb).font(.title3.weight(.semibold))
                    if !summary.isEmpty {
                        Text(verbatim: summary).font(step.summaryIsCode ? .system(size: 13, design: .monospaced) : .subheadline)
                            .foregroundStyle(ChatColors.muted).lineLimit(3)
                    }
                }.listRowBackground(Color.clear)
            }
            Section {
                fact(String(localized: "工具"), step.readableName, mono: true)
                fact(String(localized: "状态"), state.0, tint: state.1)
                fact(String(localized: "发出"), Self.clock.string(from: span.start))
                if let wait {
                    let outcome = wait.outcome.map { $0 == "allowed-once" ? String(localized: " · 允许了") : $0 == "rejected" ? String(localized: " · 已拒绝") : String(localized: " · 已答复") } ?? ""
                    fact(wait.open ? String(localized: "等你确认") : String(localized: "等待确认"), ChatFormat.span(wait.duration ?? Date().timeIntervalSince(wait.start)) + outcome, tint: .orange)
                }
                fact(span.kind == .question ? String(localized: "等你回答") : String(localized: "执行"), span.duration.map(ChatFormat.span) ?? String(localized: "进行中"))
                fact(String(localized: "所在"), String(localized: "第 \(trace.turn) 轮 · 第 \(span.step) 步"))
            }.listRowBackground(ChatColors.chip)
            Section {
                ToolDetailWell(step: step, status: status, workspace: chat.workspace, host: chat.connection)
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
        }
    }

    private func model(_ span: TraceSpan, trace: TurnTrace) -> some View {
        let reply = chat.messages.first { $0.sequence == span.seq && span.seq >= 0 && $0.tool == nil }
        let label = span.label(in: chat)
        let calls = trace.spans.filter { $0.step == span.step && $0.kind != .model && $0.kind != .approval }
        return List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(label.title).font(.title3.weight(.semibold))
                    Text(span.open ? String(localized: "模型正在处理") : label.detail.isEmpty ? String(localized: "模型处理了一次") : String(localized: "模型处理了一次 · ") + label.detail)
                        .font(.subheadline).foregroundStyle(ChatColors.muted)
                }.listRowBackground(Color.clear)
            }
            Section("计时") {
                fact(String(localized: "开始"), Self.clock.string(from: span.start))
                fact(String(localized: "用时"), span.duration.map(ChatFormat.span) ?? String(localized: "进行中"))
                if let model = span.model { fact(String(localized: "模型"), model, mono: true) }
                fact(String(localized: "所在"), String(localized: "第 \(trace.turn) 轮 · 第 \(span.step) 步"))
            }.listRowBackground(ChatColors.chip)
            if let usage = span.usage {
                Section("用量") {
                    fact(String(localized: "输入"), ChatFormat.tokens(usage.input))
                    fact(String(localized: "  重复内容"), ChatFormat.tokens(usage.cacheRead))
                    fact(String(localized: "  新内容"), ChatFormat.tokens(usage.uncached))
                    if usage.cacheWrite > 0 { fact(String(localized: "  存下备用"), ChatFormat.tokens(usage.cacheWrite)) }
                    fact(String(localized: "输出"), ChatFormat.tokens(usage.output))
                    if usage.reasoning > 0 {
                        fact(String(localized: "  思考"), ChatFormat.tokens(usage.reasoning))
                        fact(String(localized: "  回答"), ChatFormat.tokens(max(0, usage.output - usage.reasoning)))
                    }
                }.listRowBackground(ChatColors.chip)
            }
            if let thinking = reply?.thinking.trimmingCharacters(in: .whitespacesAndNewlines), !thinking.isEmpty {
                Section("思考过程") {
                    ChatAnswer(text: thinking, font: .subheadline).foregroundStyle(ChatColors.muted).textSelection(.enabled)
                }.listRowBackground(ChatColors.chip)
            }
            if let text = reply?.text.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                Section(span.toolCalls > 0 ? "说明" : "回复") {
                    ChatAnswer(text: text, font: .subheadline).textSelection(.enabled)
                }.listRowBackground(ChatColors.chip)
            }
            if !calls.isEmpty {
                Section("这一步做的操作") {
                    ForEach(calls) { call in
                        let step = call.toolStep(in: chat)
                        NavigationLink {
                            StepDetailView(chat: chat, startSeq: startSeq, spanID: call.id)
                        } label: {
                            HStack(spacing: 8) {
                                SpanGlyph(span: call)
                                Text(step.verb).font(.subheadline)
                                Text(verbatim: step.summary(in: chat.workspace)).font(.caption).foregroundStyle(ChatColors.muted).lineLimit(1)
                                Spacer(minLength: 4)
                                Text(call.duration.map(ChatFormat.span) ?? String(localized: "进行中")).font(.caption).monospacedDigit().foregroundStyle(ChatColors.muted)
                            }
                        }
                    }
                }.listRowBackground(ChatColors.chip)
            }
        }
    }
}

/// Where the chat list's end is. The list runs under the floating top and bottom bars (`safeAreaBar`), so its
/// `containerSize` is only the part between them, while it scrolls by its whole height (`visibleRect`): measured
/// with `containerSize`, the very end looked a bar-height short (265 pt on the test iPhone, 2026-12-01), so the
/// list never counted as at the end, 回到底部 showed at the bottom and new words stopped being followed.
enum HistoryEdge {
    static func toEnd(content: CGFloat, offset: CGFloat, visible: CGFloat, bottomInset: CGFloat) -> CGFloat {
        content + bottomInset - (offset + visible)
    }

    @available(iOS 18, macOS 15, *)
    static func toEnd(_ geometry: ScrollGeometry) -> CGFloat {
        toEnd(content: geometry.contentSize.height, offset: geometry.contentOffset.y,
              visible: geometry.visibleRect.height, bottomInset: geometry.contentInsets.bottom)
    }
}

/// Feeds the list's scroll geometry into a `ScrollProbe` for the UI trace.
private struct ScrollProbing: ViewModifier {
    let probe: ScrollProbe
    let grew: () -> Void

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.onScrollGeometryChange(for: [Int].self) { geometry in
                [Int(geometry.contentSize.height), Int(geometry.contentOffset.y), Int(geometry.visibleRect.height),
                 Int(geometry.contentInsets.top + geometry.contentInsets.bottom), Int(geometry.contentInsets.bottom)]
            } action: { old, value in
                probe.content = CGFloat(value[0]); probe.top = CGFloat(value[1]); probe.visible = CGFloat(value[2]); probe.insets = CGFloat(value[3])
                probe.bottomInset = CGFloat(value[4])
                if value[0] > old[0] && !probe.fits { grew() }
            }
        } else {
            content
        }
    }
}

private struct HistoryTracking: ViewModifier {
    @Binding var following: Bool
    @Binding var nearEnd: Bool
    let height: CGFloat
    let started: () -> Void
    @State private var scrolling = false

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.onScrollGeometryChange(for: Bool.self) { geometry in
                HistoryEdge.toEnd(geometry) <= 30
            } action: { _, close in
                nearEnd = close
                if scrolling { following = close }
            }
            .onScrollPhaseChange { _, phase, context in
                if !scrolling && (phase == .interacting || phase == .decelerating) {
                    started()
                    scrolling = true
                    following = false
                } else if phase == .idle && scrolling {
                    let close = HistoryEdge.toEnd(context.geometry) <= 30
                    nearEnd = close; following = close; scrolling = false
                }
            }
        } else {
            content.simultaneousGesture(DragGesture(minimumDistance: 5).onChanged { value in
                started()
                if value.translation.height > 0 || !nearEnd { following = false }
            }.onEnded { value in
                if value.translation.height > 5 { following = false }
                else if nearEnd { following = true }
            })
            .onPreferenceChange(HistoryEnd.self) { end in
                nearEnd = end.map { $0 >= 0 && $0 <= height + 30 } ?? false
                if nearEnd { following = true }
            }
        }
    }
}

/// A step you allowed or turned down, in the main conversation where its card stood: what it does, and where it got
/// to (正在做, 办好了, 没办成) or that you did not allow it. The card stays; it changes in place.
private struct DecisionCard: View {
    let entry: ToolEntry
    let outcome: String
    let workspace: String

    private var allowed: Bool { outcome.hasPrefix("allow") }

    var body: some View {
        HStack(spacing: 12) {
            tile
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: [entry.step.verb, entry.step.summary(in: workspace)].filter { !$0.isEmpty }.joined(separator: " "))
                    .font(.body.weight(.semibold)).foregroundStyle(ChatColors.ink).lineLimit(2)
                Text(verbatim: line).font(.footnote).foregroundStyle(ChatColors.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ChatColors.chip, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .combine)
        .animation(Motion.std(Motion.standard), value: entry.status)
    }

    private var line: String {
        guard allowed else { return String(localized: "你没允许") }
        switch entry.status {
        case .running, .awaitingApproval: return String(localized: "你允许了，正在做")
        case .succeeded: return String(localized: "办好了")
        case .failed: return String(localized: "没办成")
        case .denied: return String(localized: "你没允许")
        case .cancelled: return String(localized: "已取消")
        }
    }

    @ViewBuilder private var tile: some View {
        if allowed, entry.status == .running || entry.status == .awaitingApproval {
            ProgressView().controlSize(.small).frame(width: 30, height: 30)
                .background(ChatColors.tile, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        } else if allowed, entry.status == .succeeded {
            TaskTile(symbol: "checkmark", tone: SettingsStyle.ok)
        } else if allowed, entry.status == .failed {
            TaskTile(symbol: "xmark", tone: .red)
        } else if allowed, entry.status == .cancelled {
            TaskTile(symbol: "minus", tone: nil)
        } else {
            TaskTile(symbol: "xmark", tone: nil)
        }
    }
}
