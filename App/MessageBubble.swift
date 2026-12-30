import SwiftUI

/// A reply cut into the messages it is shown as: one per paragraph, as a person sends a few short messages rather
/// than one long one. Underneath it stays one message (copy, another answer, reactions act on all of it).
/// A fenced block is never cut; the lines of a list stay together; a heading, a line that ends in a colon and a
/// very short paragraph go with what follows them. A table stands by itself, with the heading right above it.
enum AnswerPieces {
    /// `live`: the reply is still being written. A table's first line, and a heading, wait for what follows them, so a
    /// row of bars or a title is not a bubble for a moment before it is a table.
    static func split(_ text: String, live: Bool = false) -> [String] {
        var paragraphs: [String] = [], current: [Substring] = [], fenced = false, next = 0
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        while next < lines.count {
            let line = lines[next]
            if !fenced, let end = ChatTable.end(lines, at: next) {
                var title: String?
                if let above = current.last ?? paragraphs.last.flatMap({ isTool($0) ? nil : $0.split(separator: "\n").last }), ChatTable.title(above) != nil {
                    title = String(above)
                    if current.isEmpty {
                        let rest = paragraphs.removeLast().split(separator: "\n", omittingEmptySubsequences: false).dropLast().joined(separator: "\n")
                        if !rest.isEmpty { paragraphs.append(rest) }
                    } else { current.removeLast() }
                }
                if !current.isEmpty { paragraphs.append(current.joined(separator: "\n")); current = [] }
                paragraphs.append(((title.map { [$0] } ?? []) + lines[next..<end].map(String.init)).joined(separator: "\n"))
                next = end
                continue
            }
            next += 1
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { fenced.toggle() }
            if !fenced, trimmed.isEmpty {
                if !current.isEmpty { paragraphs.append(current.joined(separator: "\n")); current = [] }
            } else { current.append(line) }
        }
        if !current.isEmpty { paragraphs.append(current.joined(separator: "\n")) }
        if live, !fenced { paragraphs = settled(paragraphs) }
        var pieces: [String] = []
        for paragraph in paragraphs {
            if let previous = pieces.last, !alone(paragraph), !alone(previous), joins(previous, paragraph) {
                pieces[pieces.count - 1] = previous + "\n\n" + paragraph
            } else { pieces.append(paragraph) }
        }
        return pieces.isEmpty ? [text] : pieces
    }


    /// A card or an app: it stands by itself across the chat, not in a bubble with the words around it.
    static func isTool(_ piece: String) -> Bool {
        return false
    }

    /// Without what may yet be a table at the end: its first lines, and the title above them. What is there already stays
    /// when nothing else would.
    private static func settled(_ paragraphs: [String]) -> [String] {
        guard let last = paragraphs.last, !alone(last) else { return paragraphs }
        var kept = paragraphs, lines = last.components(separatedBy: "\n"), bars = 0
        while bars < 2, let line = lines.last, line.drop(while: { $0 == " " }).hasPrefix("|") { lines.removeLast(); bars += 1 }
        kept.removeLast()
        if lines.isEmpty, let above = kept.last, !alone(above) { lines = above.components(separatedBy: "\n"); kept.removeLast() }
        if let line = lines.last, ChatTable.title(line) != nil || ChatTable.titleBegins(line) { lines.removeLast() }
        if !lines.isEmpty { kept.append(lines.joined(separator: "\n")) }
        return kept.isEmpty ? paragraphs : kept
    }

    /// Out of the bubbles: a card, an app or a table.
    private static func alone(_ piece: String) -> Bool { isTool(piece) || ChatTable.read(piece) != nil }

    private static func joins(_ previous: String, _ next: String) -> Bool {
        let lastLine = previous.split(separator: "\n").last.map(String.init) ?? ""
        let firstLine = next.split(separator: "\n").first.map(String.init) ?? ""
        let ending = lastLine.trimmingCharacters(in: .whitespaces)
        if previous.count < 20 || ending.hasSuffix(":") || ending.hasSuffix("：") || ending.hasPrefix("#") { return true }
        // A list with empty lines between its items, an item's indented continuation, a quote that goes on.
        if firstLine.hasPrefix("  ") || firstLine.hasPrefix("\t") { return true }
        if listed(lastLine) && listed(firstLine) { return true }
        return ending.hasPrefix(">") && firstLine.hasPrefix(">")
    }

    private static func listed(_ line: String) -> Bool {
        line.range(of: #"^\s*([-*+•]|\d+[.)、])\s"#, options: .regularExpression) != nil
    }

    /// The emoji when a whole reply is one emoji and nothing else (Pallas's reaction to the message before it).
    static func loneEmoji(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 1, let first = trimmed.unicodeScalars.first else { return nil }
        let scalars = trimmed.unicodeScalars
        // A plain digit, # or * is an emoji scalar too; it counts only with the emoji style or a keycap after it.
        let pictured = first.properties.isEmojiPresentation
            || (first.properties.isEmoji && (scalars.count > 1 || first.value > 0x238C))
        return pictured ? trimmed : nil
    }
}

struct MessageBubble: View {
    let text: String
    let outgoing: Bool
    let font: Font
    let share: () -> Void
    var quote: ((String) -> Void)?
    var fork: (() -> Void)?
    var retry: (() -> Void)?
    var edit: (() -> Void)?
    /// 带回主对话 (a side conversation's reply).
    var bring: (() -> Void)?
    /// 别记这段 (the person's own message).
    var forget: (() -> Void)?
    /// 重新回答 stays in this conversation (the main conversation) instead of opening a new one.
    var retryInPlace = false
    /// Whether 重新回答 / 另开对话 / 编辑后重发 / 别记这段 can be done right now, asked when the menu opens: the closures
    /// above stay while a reply runs, so a reply starting or ending does not draw every message again.
    var offered: ((Offer) -> Bool)? = nil
    enum Offer { case retry, fork, edit, forget }
    /// No longer drawn: every message's actions are in the edit menu of a long press (the Mac's right-click menu).
    var showActions = true
    var readOnly = false
    /// The turn footnote at the action row's right end.
    var footnote: AnyView?
    /// The reply was cut off by a stop: 「已中断」 after it.
    var interrupted = false
    /// A fork is being prepared: the branch keys spin.
    var busy = false
    /// 正在流式写出的回复：逐字显现。
    var live = false
    /// It has just come, whole, where someone was answering (a room): it opens from the three dots.
    var arrives = false
    /// The side conversation this message was brought back from (带回主对话): a line above its text.
    var broughtFrom: String? = nil
    /// What this message answers, in one line above it; a tap goes to the message it is from.
    var answers: String? = nil
    var openAnswered: (() -> Void)? = nil
    /// The emoji the person put on this message, on its corner; and how to put one on (表情 in the long-press edit menu).
    var reaction: String? = nil
    /// The reaction is Pallas's (a reply that was one emoji), not the person's own.
    var reactionByPallas = false
    var react: ((String) -> Void)? = nil
    @Environment(\.showChatBrowser) private var showBrowser
    private struct SelectionPage: Identifiable {
        let id = UUID()
        let text: String
    }
    @State private var selectionPage: SelectionPage?
    @State private var quoteFromPage: String?

    /// What follows the last piece of an answer.
    @ViewBuilder private var ending: some View {
        if interrupted {
            Label("已中断", systemImage: "stop.circle").font(.caption).foregroundStyle(ChatColors.muted)
        }
        // A page of this phone's own (a plugin's install page) is what the reply asks
        // the person to open: a button they can see, not a run of digits mid-sentence.
        if !live, let showBrowser {
            let pages = BrowserRoute.localPages(in: text)
            ForEach(pages.indices, id: \.self) { index in
                Button { showBrowser(pages[index]) } label: {
                    Label(pages.count > 1 ? String(localized: "打开页面 \(index + 1)") : String(localized: "打开页面"),
                          systemImage: "safari")
                        .font(.subheadline.weight(.semibold)).padding(.horizontal, 14).padding(.vertical, 6).frame(minHeight: 40)
                        .background(ChatColors.chip, in: Capsule())
                }.buttonStyle(.pressable).foregroundStyle(Color.accentColor)
                    .accessibilityIdentifier("openLocalPage-\(index)")
            }
        }
    }

    var body: some View {
        let _ = FrameTiming.count("bubble.body")
        VStack(alignment: .leading, spacing: 3) {
            Group {
                if outgoing {
                    VStack(alignment: .trailing, spacing: 4) {
                        if let answers { AnsweredLine(text: answers, open: openAnswered) }
                        ChatQuestion(text: text, font: font, broughtFrom: broughtFrom, flies: true)
                    }
                } else {
                    // Pallas's words sit in a bubble too: the card colour, the user bubble's radius.
                    // Each paragraph Pallas writes is a message of its own; the one being written grows in the last.
                    let pieces = AnswerPieces.split(text, live: live)
                    let lines = arrives ? pieces.map { max(1, $0.count / 20) } : []
                    VStack(alignment: .leading, spacing: 4) {
                    ForEach(pieces.indices, id: \.self) { index in
                    let last = index == pieces.count - 1
                    let delay = arrives ? 0.045 * Double(lines[..<index].reduce(0, +)) + (index > 0 ? 0.12 : 0) : 0
                    if AnswerPieces.isTool(pieces[index]) {
                        ChatAnswer(text: pieces[index], font: font).padding(.trailing, -28)
                        if last { ending.padding(.horizontal, 14) }
                    } else if let table = ChatTable.read(pieces[index]) {
                        AnswerTable(title: table.title, rows: table.rows).font(font).padding(.trailing, -28)
                            .modifier(ArrivingPiece(.bubble, plays: arrives, first: index == 0, delay: delay, lines: 1))
                        if last { ending.padding(.horizontal, 14) }
                    } else {
                    VStack(alignment: .leading, spacing: 6) {
                        StreamingAnswer(text: pieces[index], font: font, live: live && last, opening: index == 0)
                        if last { ending }
                    }
                    .modifier(ArrivingPiece(.words, plays: arrives, first: index == 0, delay: delay, lines: arrives ? lines[index] : 1))
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(ChatColors.said, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    // The whole bubble takes the swipe, not only its words: beside them it went to the sidebar.
                    .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .modifier(ArrivingPiece(.bubble, plays: arrives, first: index == 0, delay: delay, lines: 1))
                    .modifier(PressShrink())
                    .accessibilityIdentifier("answerPiece-\(index)")
                    }
                    }
                    }
                    .padding(.trailing, 28)
                    .environment(\.openURL, OpenURLAction { url in
                        if InAppPluginLinks.shared.take(url) { return .handled }
                        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return .systemAction }
                        guard BrowserRoute.accepts(url), let showBrowser else { return .discarded }
                        showBrowser(BrowserRoute.destination(url, in: text))
                        return .handled
                    })
                }
            }.foregroundStyle(ChatColors.ink)
                // The person's emoji sits on the bubble's lower corner, the outer one.
                .overlay(alignment: outgoing ? .bottomLeading : .bottomTrailing) {
                }
                .padding(.bottom, reaction == nil ? 0 : 10)
                .animation(Motion.std(Motion.quick), value: reaction)
        }
        // As Muse's: a long press selects the words where they are and the system's edit menu opens beside them
        // (拷贝, 全选 …); nothing lifts or zooms. What the old long-press menu held follows in that edit menu.
        .environment(\.chatTextActions, textActions)
        .modifier(SwipeToReply(reply: readOnly || quote == nil ? nil : { quote?(text) }))
        .frame(maxWidth: .infinity, alignment: outgoing ? .trailing : .leading)
        // A ❤️ put on the message here and now (by the person, or Pallas's own) beats, as Telegram's does.
        .onChange(of: reaction) { _, now in if now == "❤️" { Heartbeat.play() } }
        .sheet(item: $selectionPage, onDismiss: {
            if let excerpt = quoteFromPage { quoteFromPage = nil; quote?(excerpt) }
        }) { page in
            NavigationStack {
                Group {
                    ChatSelectionText(lines: [.init(text: page.text, style: .literal)], scrolls: true)
                        .environment(\.chatTextActions, ChatTextActions(quote: readOnly || quote == nil ? nil : {
                            quoteFromPage = $0
                            selectionPage = nil
                        }))
                }
                .navigationTitle("选择文字").inlineNavigationTitle()
                .toolbar { Button("完成") { selectionPage = nil } }
            }
        }
    }

    private func selectMessage() { selectionPage = SelectionPage(text: text) }

    private var textActions: ChatTextActions {
        ChatTextActions(quote: readOnly ? nil : quote, selectMessage: selectMessage) { context in
            AnyView(menuCard(context))
        }
    }

    /// The long-press menu beside the finger, as Muse's: the emoji row, then 回复 / 复制 (the whole message) /
    /// 选择文字 (pick words out where they are) / 分享, then what only some messages have.
    private func menuCard(_ context: ChatTextActions.MenuContext) -> MessageMenuCard {
        typealias Item = MessageMenuCard.Item
        let text = text
        var first: [Item] = []
        if !readOnly, let quote { first.append(Item(id: "messageReply", title: String(localized: "回复"), symbol: "arrowshape.turn.up.left") { context.run { quote(text) } }) }
        let copied = outgoing ? text : ChatAnswer.plainText(text)
        first.append(Item(id: "复制", title: String(localized: "复制"), symbol: "doc.on.doc") { context.run { PlatformPasteboard.copy(copied) } })
        first.append(Item(id: "messageSelect", title: String(localized: "选择文字"), symbol: "selection.pin.in.out", run: context.selectHere))
        if !outgoing && !readOnly { first.append(Item(id: "分享", title: String(localized: "分享"), symbol: "square.and.arrow.up") { context.run(share) }) }
        var second: [Item] = []
        if let bring, !outgoing { second.append(Item(id: "带回主对话", title: String(localized: "带回主对话"), symbol: "arrow.uturn.backward") { context.run(bring) }) }
        let now = { (offer: Offer) in offered?(offer) ?? true }
        if let retry, !outgoing, now(.retry) {
            let title = retryInPlace ? String(localized: "重新回答") : String(localized: "在新对话里重新回答")
            second.append(Item(id: title, title: title, symbol: "arrow.clockwise") { context.run(retry) })
        }
        if let fork, !outgoing, now(.fork) { second.append(Item(id: "从这里另开对话", title: String(localized: "从这里另开对话"), symbol: "arrow.triangle.branch") { context.run(fork) }) }
        if let edit, outgoing, now(.edit) { second.append(Item(id: "编辑后重发", title: String(localized: "编辑后重发"), symbol: "square.and.pencil") { context.run(edit) }) }
        if let forget, outgoing, now(.forget) { second.append(Item(id: "别记这段", title: String(localized: "别记这段"), symbol: "brain") { context.run(forget) }) }
        var emoji: [String] = []
        var react: ((String) -> Void)?
        return MessageMenuCard(emoji: emoji, current: reaction, react: react, sections: [first, second].filter { !$0.isEmpty })
    }

    /// The Mac's right-click menu. On iOS the same actions are in the edit menu of a long press.
    @ViewBuilder private var menu: some View {
        // A row of emoji first, as Muse's: one tap puts it on the message's corner (again takes it off).
        // A long press is the one way to act on a message: 回复, 复制, 选择文字, 分享, then what only some messages have.
        Section {
            if !readOnly, let quote {
                Button { quote(text) } label: { Label("回复", systemImage: "arrowshape.turn.up.left") }
                    .accessibilityIdentifier("messageReply")
            }
            Button { PlatformPasteboard.copy(text) } label: { Label("复制", systemImage: "doc.on.doc") }
                .accessibilityIdentifier("复制")
            Button(action: selectMessage) { Label("选择文字", systemImage: "selection.pin.in.out") }
            if !outgoing && !readOnly {
                Button(action: share) { Label("分享", systemImage: "square.and.arrow.up") }
            }
        }
        Section {
            if let bring, !outgoing { Button(action: bring) { Label("带回主对话", systemImage: "arrow.uturn.backward") } }
            if let retry, !outgoing, offered?(.retry) ?? true { Button(action: retry) { Label(retryInPlace ? "重新回答" : "在新对话里重新回答", systemImage: "arrow.clockwise") } }
            if let fork, !outgoing, offered?(.fork) ?? true { Button(action: fork) { Label("从这里另开对话", systemImage: "arrow.triangle.branch") } }
            if let edit, outgoing, offered?(.edit) ?? true { Button(action: edit) { Label("编辑后重发", systemImage: "square.and.pencil") } }
            if let forget, outgoing, offered?(.forget) ?? true { Button(action: forget) { Label("别记这段", systemImage: "brain") } }
        }
    }
}

/// A message's long-press menu, in a popover beside the finger: nothing lifts, zooms or dims behind it.
struct MessageMenuCard: View {
    struct Item: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let run: () -> Void
    }

    let emoji: [String]
    let current: String?
    let react: ((String) -> Void)?
    let sections: [[Item]]
    @ScaledMetric(relativeTo: .body) private var width: CGFloat = 280

    private struct RowStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.background(configuration.isPressed ? ChatColors.ink.opacity(0.08) : .clear)
        }
    }

    var body: some View {
        // Large text can make it taller than the screen: it scrolls then.
        ScrollView { rows }.scrollBounceBehavior(.basedOnSize).frame(width: min(340, max(280, width)))
            .foregroundStyle(ChatColors.ink)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            if let react, !emoji.isEmpty {
                HStack(spacing: 2) {
                    ForEach(emoji, id: \.self) { choice in
                        Button { react(choice) } label: {
                            Text(verbatim: choice).font(.system(size: 26))
                                .frame(width: 42, height: 46)
                                .background(choice == current ? ChatColors.chip : .clear, in: Circle())
                        }
                        .buttonStyle(.pressable)
                        .accessibilityLabel(choice).accessibilityIdentifier("react-" + choice)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                if !sections.isEmpty { Divider() }
            }
            ForEach(sections.indices, id: \.self) { index in
                if index > 0 { ChatColors.ink.opacity(0.06).frame(height: 8) }
                ForEach(sections[index]) { item in
                    Button(action: item.run) {
                        HStack {
                            Text(verbatim: item.title)
                            Spacer(minLength: 16)
                            Image(systemName: item.symbol).frame(minWidth: 24)
                        }
                        .font(.body).multilineTextAlignment(.leading).padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 46)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowStyle())
                    .accessibilityIdentifier(item.id)
                    if item.id != sections[index].last?.id { Divider().padding(.leading, 16) }
                }
            }
        }
    }
}

/// 「这句回的是哪句」: its first line, tied to the bubble under it by a small bend.
private struct AnsweredLine: View {
    let text: String
    let open: (() -> Void)?

    var body: some View {
        Button { open?() } label: {
            HStack(alignment: .bottom, spacing: 5) {
                Text(verbatim: text).font(.footnote).foregroundStyle(ChatColors.muted).lineLimit(1)
                Bend().stroke(ChatColors.muted.opacity(0.5), style: StrokeStyle(lineWidth: 1.8, lineCap: .round)).frame(width: 9, height: 9)
            }
            .frame(minHeight: 26).contentShape(Rectangle())
        }
        .buttonStyle(.pressable).disabled(open == nil)
        .padding(.leading, 72).padding(.trailing, 14)
        .accessibilityLabel("引用").accessibilityValue(Text(verbatim: text)).accessibilityIdentifier("answeredLine")
    }

    private struct Bend: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.minY))
            return path
        }
    }
}

struct ChatQuestion: View {
    let text: String
    let font: Font
    var broughtFrom: String? = nil
    /// Just sent, it comes out of the composer.
    var flies = false
    @Environment(\.chatTextActions) private var selection
    private var label: some View { Text(verbatim: text).font(font).lineSpacing(3).padding(.horizontal, 16).padding(.vertical, 9) }
    @ViewBuilder private var content: some View {
        if selection != nil {
            ChatSelectionText(lines: [.init(text: text, style: .literal)], insets: .init(top: 9, left: 16, bottom: 9, right: 16))
        } else { label }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let broughtFrom {
                Label(String(localized: "从对话「\(broughtFrom)」带回"), systemImage: "arrow.uturn.backward")
                    .font(.caption.weight(.semibold)).foregroundStyle(ChatColors.muted).lineLimit(1)
                    .padding(.horizontal, 16).padding(.top, 9).padding(.bottom, -5)
            }
            content
        }
        .background(ChatColors.user.opacity(0.9), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .modifier(FlightIfSent(text: text, font: font, on: flies && broughtFrom == nil))
        .modifier(PressShrink())
        .padding(.leading, 44)
    }
}

private struct FlightIfSent: ViewModifier {
    let text: String
    let font: Font
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.modifier(SendFlightEffect(text: text, font: font)) } else { content }
    }
}

struct ChatAnswer: View {
    let text: String
    let font: Font
    var textColor = ChatColors.ink
    @Environment(\.chatTextActions) private var selection
    @Environment(\.answerTailFade) private var tailFade
    @Environment(\.answerReveal) private var reveal

    @State private var document = ParsedDocument()
    @AppStorage("chatTypeSize") private var chatSize = ChatTypeSize.standard
    @ScaledMetric(relativeTo: .body) private var headerPoint: CGFloat = 1

    // A blank line outside a fenced block finishes the preceding blocks. While the answer
    // grows, only the unfinished suffix needs parsing. Replacements also occur on replay.
    private final class ParsedDocument {
        private var source: String?
        private var result: [Block] = []
        private var prefix = ""
        private var complete: [Block] = []

        func blocks(for text: String) -> [Block] {
            if text == source { return result }
            if !text.utf8.starts(with: prefix.utf8) { prefix = ""; complete = [] }
            let tail = String(decoding: text.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
            var checkpoint: (String, Int)?
            let parsed = ChatAnswer.parse(tail) { checkpoint = ($0, $1) }
            result = complete + parsed
            if let (closed, count) = checkpoint {
                prefix += closed
                complete += parsed.prefix(count)
            }
            source = text
            return result
        }
    }

    fileprivate enum Callout: String {
        case note = "NOTE", tip = "TIP", important = "IMPORTANT", warning = "WARNING", caution = "CAUTION"
        var title: String {
            switch self { case .note: String(localized: "注意"); case .tip: String(localized: "提示"); case .important: String(localized: "重要"); case .warning: String(localized: "警告"); case .caution: String(localized: "小心") }
        }
        var color: Color {
            switch self { case .note: .blue; case .tip: .green; case .important: .purple; case .warning: .orange; case .caution: .red }
        }
        var symbol: String {
            switch self {
            case .note: "info.circle"; case .tip: "lightbulb"; case .important: "exclamationmark.bubble"
            case .warning: "exclamationmark.triangle"; case .caution: "exclamationmark.octagon"
            }
        }
    }

    /// What 复制 puts on the clipboard: the words as they read, without Markdown's marks (**, #, link targets);
    /// code as written, list markers kept, table cells split by tabs.
    static func plainText(_ text: String) -> String {
        func inline(_ value: String) -> String {
            AnswerInline.parse(value).map { String($0.characters) } ?? value
        }
        var out = ""
        var previousWasItem = false
        for block in parse(text) {
            var piece: String?
            var isItem = false
            switch block {
            case .paragraph(let value), .quote(let value, _): piece = inline(value)
            case .heading(_, let value): piece = inline(value)
            case .item(let marker, let value, let depth):
                piece = String(repeating: "  ", count: depth) + marker + " " + inline(value)
                isItem = true
            case .code(let value, _), .math(let value): piece = value
            case .table(let rows): piece = rows.map { $0.map(inline).joined(separator: "\t") }.joined(separator: "\n")
            case .image(_, let caption): piece = caption.isEmpty ? nil : caption
            case .visual(let value, _), .app(_, let value, _): piece = value
            case .card: continue
            case .rule: piece = nil
            }
            guard let piece, !piece.isEmpty else { continue }
            if !out.isEmpty { out += isItem && previousWasItem ? "\n" : "\n\n" }
            out += piece
            previousWasItem = isItem
        }
        return out.isEmpty ? text : out
    }

    fileprivate enum Block {
        case paragraph(String), heading(Int, String), item(String, String, Int), code(String, String?), table([[String]])
        case quote(String, Callout?), rule, math(String), image(ReplyPictureSource, String)
        /// A ```visual block, and whether its closing fence has arrived.
        case visual(String, Bool)
        /// A ```app block: the app's name (after the tag), its page, and whether its closing fence has arrived.
        case app(String, String, Bool)
        /// A ```card block: its JSON, and whether its closing fence has arrived.
        case card(String, Bool)
    }

    /// `![说明](https://…)` or `![说明](<文件夹/图 1.png>)` in a line: the text around it and the pictures, in order.
    /// Nil without a picture that can be shown.
    private static let picturePattern = try! NSRegularExpression(
        pattern: #"!\[([^\]]*)\]\((?:<([^<>]+)>|((?:[^\s<>()]|\([^\s<>()]*\))+))(?:\s+"[^"]*")?\)"#)
    private static let codeSpanPattern = try! NSRegularExpression(pattern: #"(?<!`)(`+)(?!`).*?(?<!`)\1(?!`)"#)

    fileprivate static func pictures(in line: String) -> [Block]? {
        guard line.contains("![") else { return nil }
        let whole = line as NSString
        let range = NSRange(location: 0, length: whole.length)
        let code = codeSpanPattern.matches(in: line, range: range)
        let found = picturePattern.matches(in: line, range: range).filter { picture in
            !code.contains { NSIntersectionRange($0.range, picture.range).length > 0 }
                && (picture.range.location == 0 || whole.character(at: picture.range.location - 1) != 92)
        }
        guard !found.isEmpty else { return nil }
        var parts: [Block] = [], from = 0
        func text(upTo end: Int) {
            let piece = whole.substring(with: NSRange(location: from, length: end - from)).trimmingCharacters(in: .whitespaces)
            if !piece.isEmpty { parts.append(.paragraph(piece)) }
        }
        for match in found {
            let place = match.range(at: 2).location == NSNotFound ? match.range(at: 3) : match.range(at: 2)
            guard let source = ReplyPictureSource(whole.substring(with: place)) else { continue }
            text(upTo: match.range.location)
            parts.append(.image(source, whole.substring(with: match.range(at: 1))))
            from = match.range.location + match.range.length
        }
        guard from > 0 else { return nil }
        text(upTo: whole.length)
        // A picture that is a list's item: its bullet or number alone says nothing.
        if case .paragraph(let first)? = parts.first, ["-", "*", "+"].contains(first) || (first.last == "." && Int(first.dropLast()) != nil) {
            parts.removeFirst()
        }
        return parts
    }

    /// The name and the page of a ```app block: the name stands after the tag (`app 五子棋` → 五子棋) or on the line under the fence; nil without
    /// either. A lone line is no name: it is the path of a page. Same rule as the engine's.
    nonisolated static func app(_ info: String, _ body: [String]) -> (name: String, source: String)? {
        let parts = info.split(whereSeparator: \.isWhitespace)
        if parts.count > 1 { return (parts.dropFirst().joined(separator: " "), body.joined(separator: "\n")) }
        func blank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }
        guard let at = body.firstIndex(where: { !blank($0) }) else { return nil }
        let first = body[at].trimmingCharacters(in: .whitespaces), rest = body[(at + 1)...]
        guard first.count <= 60, !first.hasPrefix("<"), rest.contains(where: { !blank($0) }) else { return nil }
        return (first, rest.joined(separator: "\n"))
    }

    fileprivate static func parse(_ text: String, checkpoint: ((String, Int) -> Void)? = nil) -> [Block] {
        var result: [Block] = [], lines: [String] = []
        var fence = "", language: String?, info = ""
        var inCode: Bool { !fence.isEmpty }
        var stable: (line: Int, blocks: Int)?
        var openMath = false
        var quote: [String] = []
        func flush(closed: Bool = false) {
            guard !lines.isEmpty else { return }
            let value = lines.joined(separator: "\n")
            if inCode, language?.lowercased() == "visual" { result.append(.visual(value, closed)) }
            else if inCode, language?.lowercased() == "app", let app = Self.app(info, lines) { result.append(.app(app.name, app.source, closed)) }
            else if inCode, language?.lowercased() == "card" { result.append(.card(value, closed)) }
            else { result.append(inCode ? .code(value, language) : .paragraph(value)) }
            lines.removeAll(keepingCapacity: true)
        }
        func flushQuote() {
            guard !quote.isEmpty else { return }
            var body = quote
            var callout: Callout?
            if let first = body.first?.trimmingCharacters(in: .whitespaces), first.hasPrefix("[!"), first.hasSuffix("]"),
               let kind = Callout(rawValue: String(first.dropFirst(2).dropLast()).uppercased()) {
                callout = kind; body.removeFirst()
            }
            result.append(.quote(body.joined(separator: "\n"), callout))
            quote.removeAll()
        }
        let source = text.components(separatedBy: "\n")
        var index = 0
        while index < source.count {
            let line = source[index]
            index += 1
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let first = trimmed.first, first == "`" || first == "~" {
                let marker = trimmed.prefix { $0 == first }
                let rest = trimmed.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
                if !inCode && marker.count >= 3 {
                    flushQuote(); flush()
                    fence = String(marker); language = rest.split(whereSeparator: \.isWhitespace).first.map(String.init); info = rest
                    continue
                }
                if inCode && first == fence.first && marker.count >= fence.count && rest.isEmpty {
                    flush(closed: true); fence = ""; language = nil; info = ""
                    continue
                }
            }
            if inCode { lines.append(line); continue }
            if trimmed.hasPrefix(">") {
                flush()
                var body = trimmed.dropFirst()
                if body.first == " " { body = body.dropFirst() }
                quote.append(String(body))
                continue
            }
            flushQuote()
            if trimmed.isEmpty {
                flush()
                if !openMath && index < source.count { stable = (index, result.count) }
                continue
            }
            // `$$ … $$` / `\[ … \]` on lines of their own: a display formula.
            if trimmed.hasPrefix("$$") || trimmed.hasPrefix("\\[") {
                let close = trimmed.hasPrefix("$$") ? "$$" : "\\]"
                var body = String(trimmed.dropFirst(2))
                if body.trimmingCharacters(in: .whitespaces).hasSuffix(close), body.trimmingCharacters(in: .whitespaces).count >= 2 {
                    let inner = body.trimmingCharacters(in: .whitespaces).dropLast(2).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !inner.isEmpty, !inner.contains("$$") { flush(); result.append(.math(inner)); continue }
                } else {
                    var end = index
                    while end < source.count, !source[end].trimmingCharacters(in: .whitespaces).hasSuffix(close) { end += 1 }
                    if end < source.count {
                        flush()
                        let last = source[end].trimmingCharacters(in: .whitespaces)
                        body += "\n" + source[index..<end].joined(separator: "\n") + "\n" + last.dropLast(2)
                        let inner = body.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !inner.isEmpty { result.append(.math(inner)) }
                        index = end + 1
                        continue
                    }
                    openMath = true
                }
            }
            let compact = trimmed.replacingOccurrences(of: " ", with: "")
            if compact.count >= 3, let mark = compact.first, "-*_".contains(mark), compact.allSatisfy({ $0 == mark }) {
                flush(); result.append(.rule); continue
            }
            if index < source.count, let header = ChatTable.cells(line), ChatTable.divides(source[index], columns: header.count) {
                flush(); index += 1
                var rows = [header]
                while index < source.count, let cells = ChatTable.cells(source[index]) {
                    rows.append(Array(cells.prefix(header.count)) + Array(repeating: "", count: max(0, header.count - cells.count)))
                    index += 1
                }
                result.append(.table(rows))
                continue
            }
            if let parts = pictures(in: trimmed) { flush(); result += parts; continue }
            let depth = min(3, line.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 2)
            let token = trimmed.prefix(while: { !$0.isWhitespace })
            let body = String(trimmed.dropFirst(token.count).drop(while: { $0.isWhitespace }))
            if !body.isEmpty && ["-", "*", "+"].contains(String(token)) {
                flush()
                if body.hasPrefix("[ ] ") { result.append(.item("☐", String(body.dropFirst(4)), depth)) }
                else if body.lowercased().hasPrefix("[x] ") { result.append(.item("☑", String(body.dropFirst(4)), depth)) }
                else { result.append(.item(depth == 0 ? "•" : "◦", body, depth)) }
            } else if !body.isEmpty, token.last == "." || token.last == ")", Int(token.dropLast()) != nil {
                flush(); result.append(.item(String(token.dropLast()) + ".", body, depth))
            } else if !body.isEmpty && (1...6).contains(token.count) && token.allSatisfy({ $0 == "#" }) {
                flush(); result.append(.heading(token.count, body))
            } else { lines.append(line) }
        }
        flushQuote()
        flush()
        if let stable { checkpoint?(source.prefix(stable.line).joined(separator: "\n") + "\n", stable.blocks) }
        return result
    }

    /// Text with formulas goes through the formula renderer; the rest stays plain Text.
    @ViewBuilder static func inline(_ value: String) -> some View {
        if value.contains("$") || value.contains("\\(") { MathInlineText(markdown: value) } else { AnswerInline.text(value) }
    }

    fileprivate static func hasFormula(_ text: String) -> Bool {
        guard text.contains("$") || text.contains("\\(") else { return false }
        return MathText.pieces(text).contains { if case .math = $0 { return true }; return false }
    }

    private struct SelectionGroup: Identifiable {
        let id: Int
        var lines: [ChatSelectionText.Line]
    }

    private static func selectionGroups(_ blocks: [Block]) -> [SelectionGroup] {
        var groups: [SelectionGroup] = []
        for (index, block) in blocks.enumerated() {
            var line: ChatSelectionText.Line?
            switch block {
            case .paragraph(let text): line = .init(text: text)
            case .heading(let level, let text): line = .init(text: text, style: .heading(level))
            case .item(let marker, let text, let depth): line = .init(text: text, style: .item(marker, depth))
            default: break
            }
            if let line, !hasFormula(line.text) {
                if groups.last?.lines.isEmpty == false { groups[groups.count - 1].lines.append(line) }
                else { groups.append(.init(id: index, lines: [line])) }
            } else {
                groups.append(.init(id: index, lines: []))
            }
        }
        return groups
    }

    var body: some View {
        let _ = FrameTiming.count("answer.body")
        let content = document.blocks(for: text)
        VStack(alignment: .leading, spacing: 8) {
            if let selection {
                ForEach(Self.selectionGroups(content)) { group in
                    if group.lines.isEmpty {
                        let special = content[group.id]
                        switch special {
                        case .paragraph, .heading, .item, .math:
                            // The formula renderer draws images; its source remains selectable in the reader.
                            block(special, at: group.id, last: group.id == content.count - 1)
                                .onLongPressGesture { selection.selectMessage?() }
                        default: block(special, at: group.id, last: group.id == content.count - 1)
                        }
                    } else {
                        let tail = group.id + group.lines.count == content.count
                        RevealedText(sink: tail ? reveal?.sink : nil) {
                            ChatSelectionText(lines: group.lines, color: textColor,
                                              fadingTail: tail ? tailFade : 0,
                                              reveal: tail ? reveal : nil, sole: tail && group.id == 0)
                        }
                    }
                }
            } else {
                ForEach(content.indices, id: \.self) { i in block(content[i], at: i, last: i == content.count - 1) }
            }
        }.font(font).lineSpacing(6)
    }

    @ViewBuilder private func block(_ block: Block, at i: Int, last: Bool) -> some View {
        switch block {
        case .paragraph(let value): Self.inline(value).modifier(TailFade(enabled: last))
        case .heading(let level, let value):
            Self.inline(value).font(level <= 2 ? .system(size: (level == 1 ? 22 : 19) * chatSize.factor * headerPoint, weight: .semibold) : font.weight(.semibold))
                .padding(.top, i > 0 ? 4 : 0).modifier(TailFade(enabled: last))
        case .item(let marker, let value, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker).foregroundStyle(ChatColors.muted).monospacedDigit()
                Self.inline(value).modifier(TailFade(enabled: last))
            }.padding(.leading, 4 + CGFloat(depth) * 16)
        case .visual(let source, _):
            CodeBlockView(code: source, language: "visual", font: font)
        case .app(_, let source, _):
            CodeBlockView(code: source, language: "app", font: font)
        case .card(let source, _):
            CodeBlockView(code: source, language: "json", font: font)
        case .code(let code, let language) where language?.lowercased() == "mermaid":
            DiagramBlockView(source: code, font: font)
        case .code(let code, let language):
            CodeBlockView(code: code, language: language, font: font)
        case .math(let tex):
            MathBlockView(tex: tex, font: font)
        case .table(let rows):
            AnswerTable(rows: rows)
        case .quote(let value, let callout):
            QuoteBlock(text: value, callout: callout, font: font)
        case .rule:
            Divider().overlay(ChatColors.line).padding(.vertical, 4)
        case .image(let source, let label):
            AnswerPicture(source: source, label: label)
        }
    }
}

private struct QuoteBlock: View {
    let text: String
    let callout: ChatAnswer.Callout?
    let font: Font
    var body: some View {
        let tint = callout?.color ?? ChatColors.muted
        VStack(alignment: .leading, spacing: 4) {
            if let callout {
                Label(callout.title, systemImage: callout.symbol).font(.subheadline.weight(.semibold)).foregroundStyle(tint)
            }
            if !text.isEmpty {
                ChatAnswer(text: text, font: font, textColor: callout == nil ? ChatColors.muted : ChatColors.ink)
                    .foregroundStyle(callout == nil ? ChatColors.muted : ChatColors.ink)
            }
        }
        .padding(.leading, 12).padding(.vertical, callout == nil ? 0 : 8).padding(.trailing, callout == nil ? 0 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(callout == nil ? Color.clear : tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 1.5).fill(tint.opacity(callout == nil ? 0.5 : 0.8)).frame(width: 3) }
    }
}

/// A fenced code block: the language (or `text`) on a header bar with 自动换行 / 不换行 and 复制.
struct CodeBlockView: View {
    let code: String
    let language: String?
    let font: Font
    @State private var wrap = false
    @State private var copied = false
    @Environment(\.chatTextActions) private var selection

    @ViewBuilder private var codeText: some View {
        if selection != nil { ChatSelectionText(lines: [.init(text: code, style: .code)]) }
        else { Text(verbatim: code).font(font.monospaced()).textSelection(.enabled) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text(verbatim: language?.isEmpty == false ? language! : "text")
                    .scaledFont(12, design: .monospaced).foregroundStyle(ChatColors.muted).lineLimit(1)
                Spacer(minLength: 8)
                Button { wrap.toggle() } label: {
                    Image(systemName: "text.word.spacing").font(.system(size: 12))
                        .foregroundStyle(wrap ? Color.accentColor : ChatColors.muted).frame(width: 44, height: 44)
                }.buttonStyle(.plain).accessibilityLabel(wrap ? "不换行" : "自动换行")
                Button {
                    PlatformPasteboard.copy(code)
                    copied = true
                    Task { try? await Task.sleep(for: .milliseconds(1400)); copied = false }
                } label: {
                    Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption).foregroundStyle(copied ? Color.accentColor : ChatColors.muted)
                        .padding(.horizontal, 6).padding(.vertical, 4).frame(minHeight: 28)
                }.buttonStyle(.plain).accessibilityLabel(copied ? "已复制" : "复制代码")
            }
            .padding(.leading, 12).padding(.trailing, 4)
            // One line with the language and its keys: it stops growing before they push each other out.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .background(ChatColors.wash.opacity(0.08))
            Group {
                if wrap {
                    codeText.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                } else {
                    ScrollView(.horizontal) {
                        codeText.fixedSize(horizontal: true, vertical: false).padding(12)
                    }.accessibilityIdentifier("horizontalAnswer")
                }
            }.font(font.monospaced())
        }
        .background(ChatColors.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ChatColors.line, lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

enum ChatTable {
    static func cells(_ input: String) -> [String]? {
        let line = input.trimmingCharacters(in: .whitespaces)
        guard line.contains("|") else { return nil }
        var cells: [String] = [], cell = "", escape = false, codeLength = 0, ticks = 0
        for character in line {
            if character == "`" && !escape { ticks += 1; cell.append(character); continue }
            if ticks > 0 {
                if codeLength == ticks { codeLength = 0 } else if codeLength == 0 { codeLength = ticks }
                ticks = 0
            }
            if escape {
                if character != "|" { cell.append("\\") }
                cell.append(character); escape = false
            } else if character == "\\" { escape = true }
            else if character == "|" && codeLength == 0 { cells.append(cell.trimmingCharacters(in: .whitespaces)); cell = "" }
            else { cell.append(character) }
        }
        if escape { cell.append("\\") }
        guard !cells.isEmpty else { return nil }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        if line.hasPrefix("|") { cells.removeFirst() }
        if cells.last == "" && line.hasSuffix("|") { cells.removeLast() }
        return cells.isEmpty ? nil : cells
    }

    /// Where the table that starts at `start` ends; nil when none does.
    static func end(_ lines: [Substring], at start: Int) -> Int? {
        guard start + 1 < lines.count, let header = cells(String(lines[start])), divides(String(lines[start + 1]), columns: header.count) else { return nil }
        var end = start + 2
        while end < lines.count, cells(String(lines[end])) != nil { end += 1 }
        return end
    }

    /// A line that is a table's title when it stands right above one: a heading, or all of it bold.
    static func title(_ line: some StringProtocol) -> String? {
        let line = line.trimmingCharacters(in: .whitespaces)
        guard line.count <= 48, !line.contains("\n") else { return nil }
        let marks = line.prefix { $0 == "#" }.count
        if (1...6).contains(marks), line.dropFirst(marks).first == " " { return clean(String(line.dropFirst(marks))) }
        guard line.hasPrefix("**") else { return nil }
        let bold = line.hasSuffix(":") || line.hasSuffix("：") ? String(line.dropLast()) : line
        guard bold.hasSuffix("**"), bold.count > 4 else { return nil }
        let inner = bold.dropFirst(2).dropLast(2)
        return inner.contains("**") ? nil : clean(String(inner))
    }

    private static func clean(_ title: String) -> String? {
        let title = title.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: CharacterSet(charactersIn: " :：#"))
        return title.isEmpty ? nil : title
    }

    /// A title still being written: marks without their words, or bold not closed yet.
    static func titleBegins(_ line: String) -> Bool {
        let line = line.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, line.count <= 48 else { return false }
        return line.allSatisfy { $0 == "#" } || line == "*" || (line.hasPrefix("**") && !line.dropFirst(2).contains("**"))
    }

    /// A piece of an answer that is a table, perhaps with its title above.
    static func read(_ piece: String) -> (title: String?, rows: [[String]])? {
        guard piece.contains("|") else { return nil }
        let lines = piece.split(separator: "\n", omittingEmptySubsequences: false)
        var start = 0, heading: String?
        if end(lines, at: 0) == nil {
            guard let first = lines.first, let title = title(first) else { return nil }
            heading = title; start = 1
        }
        guard let end = end(lines, at: start), end == lines.count, let header = cells(String(lines[start])) else { return nil }
        let rows = lines[(start + 2)..<end].compactMap { cells(String($0)) }
        return (heading, [header] + rows.map { Array($0.prefix(header.count)) + Array(repeating: "", count: max(0, header.count - $0.count)) })
    }

    static func divides(_ line: String, columns: Int) -> Bool {
        guard let cells = cells(line), cells.count == columns else { return false }
        return cells.allSatisfy { value in
            var body = value[...]
            if body.first == ":" { body = body.dropFirst() }
            if body.last == ":" { body = body.dropLast() }
            return !body.isEmpty && body.allSatisfy { $0 == "-" }
        }
    }
}

/// A table in an answer, a card of its own: as wide as its words need, the head in small grey, a line between the rows
/// and none under the last. Words that are too long go on a second line; with more columns than fit it scrolls sideways.
struct AnswerTable: View {
    var title: String? = nil
    let rows: [[String]]
    /// On a page rather than in the chat: no card around it, and as wide as the page.
    var plain = false
    @Environment(\.chatTextActions) private var selection
    /// Columns out of sight on the right: the edge fades there.
    @State private var more = true
    private static let gap: CGFloat = 22
    private var edge: CGFloat { plain ? 0 : 16 }

    @ViewBuilder private func cell(_ text: String, header: Bool) -> some View {
        if let parts = ChatAnswer.pictures(in: text) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(parts.indices, id: \.self) { index in
                    switch parts[index] {
                    case .image(let source, let label): AnswerPicture(source: source, label: label, small: true)
                    case .paragraph(let value): words(value, header: header)
                    default: EmptyView()
                    }
                }
            }
        } else { words(text, header: header) }
    }

    @ViewBuilder private func words(_ text: String, header: Bool) -> some View {
        if let selection {
            if ChatAnswer.hasFormula(text) {
                ChatAnswer.inline(text).foregroundStyle(header ? ChatColors.muted : ChatColors.ink)
                    .onLongPressGesture { selection.selectMessage?() }
            } else {
                ChatSelectionText(lines: [.init(text: text, style: header ? .tableHeader : .body)])
            }
        } else {
            ChatAnswer.inline(text).font(header ? .subheadline : nil).foregroundStyle(header ? ChatColors.muted : ChatColors.ink).textSelection(.enabled)
        }
    }

    private func grid(scrolls: Bool) -> some View {
        let columns = rows.first?.count ?? 1
        return AnswerTableLayout(columns: columns, scrolls: scrolls, fills: plain) {
            ForEach(rows.indices, id: \.self) { row in
                ForEach(rows[row].indices, id: \.self) { column in
                    cell(rows[row][column], header: row == 0)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, column == 0 ? edge : Self.gap / 2)
                        .padding(.trailing, column == columns - 1 ? edge : Self.gap / 2)
                        .padding(.top, row == 0 ? (title == nil ? 14 : 8) : row == 1 ? 9 : 11)
                        .padding(.bottom, row == rows.count - 1 ? 14 : row == 0 ? 0 : 11)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .overlay(alignment: .top) {
                            if row > 1 { Rectangle().fill(ChatColors.line).frame(height: 0.5) }
                        }
                }
            }
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Group {
                    if selection != nil, !ChatAnswer.hasFormula(title) { ChatSelectionText(lines: [.init(text: title, style: .heading(3))]) }
                    else { ChatAnswer.inline(title).fontWeight(.semibold) }
                }.padding(.horizontal, edge).padding(.top, 13).accessibilityAddTraits(.isHeader)
            }
            ViewThatFits(in: .horizontal) {
                grid(scrolls: false)
                ScrollView(.horizontal) { grid(scrolls: true) }
                    .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.x + $0.containerSize.width < $0.contentSize.width - 8 } action: { more = $1 }
                    .mask {
                        HStack(spacing: 0) {
                            Rectangle()
                            LinearGradient(colors: [.black, .black.opacity(more ? 0 : 1)], startPoint: .leading, endPoint: .trailing).frame(width: 32)
                        }
                    }
                    .accessibilityIdentifier("horizontalAnswer")
            }
        }
        .background(plain ? .clear : ChatColors.chip, in: shape)
        .overlay(shape.strokeBorder(plain ? .clear : ChatColors.line, lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: plain ? 0 : 20, style: .continuous)).contentShape(shape)
    }
}

/// The columns side by side, each as wide as its longest cell. When that is wider than there is room for, the short
/// ones keep their width and the long ones share the rest by how much is in them, so none runs on for many more lines
/// than its neighbours. None goes below `least`; what still does not fit is for the one that `scrolls`.
/// One that `fills` shares out what room is left over, too.
/// Asked for its ideal width it says the narrowest it can be, so `ViewThatFits` knows when it cannot fit.
struct AnswerTableLayout: Layout {
    let columns: Int
    let scrolls: Bool
    var fills = false
    /// A column is not made narrower than this for want of room, nor wider than `most` when it scrolls.
    private static let least: CGFloat = 92, most: CGFloat = 260

    struct Cache {
        var natural: [CGFloat]
        var widths: [CGFloat] = []
        var heights: [CGFloat] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        var natural = Array(repeating: CGFloat.zero, count: columns)
        for (index, cell) in subviews.enumerated() {
            natural[index % columns] = max(natural[index % columns], cell.sizeThatFits(.unspecified).width.rounded(.up))
        }
        return Cache(natural: natural)
    }

    static func widths(_ natural: [CGFloat], in room: CGFloat?, scrolls: Bool) -> [CGFloat] {
        if scrolls { return natural.map { min($0, most) } }
        let narrow = natural.map { min($0, least) }
        guard let room, room > narrow.reduce(0, +) else { return narrow }
        guard room < natural.reduce(0, +) else { return natural }
        var widths = natural, open = Array(natural.indices), left = room
        // A column that fits in an even share of what is left keeps its width.
        while case let small = open.filter({ natural[$0] <= left / CGFloat(open.count) }), !small.isEmpty {
            left -= small.reduce(0) { $0 + natural[$1] }
            open.removeAll { small.contains($0) }
        }
        // The rest by their length; one that would get less than `least` takes that, and the others share again.
        while !open.isEmpty {
            let all = open.reduce(0) { $0 + natural[$1] }
            let short = open.filter { left * natural[$0] / all < least }
            guard !short.isEmpty else { open.forEach { widths[$0] = (left * natural[$0] / all).rounded(.down) }; break }
            short.forEach { widths[$0] = least }
            left -= least * CGFloat(short.count)
            open.removeAll { short.contains($0) }
        }
        return widths
    }

    private func measure(_ width: CGFloat?, _ subviews: Subviews, _ cache: inout Cache) {
        var widths = Self.widths(cache.natural, in: width, scrolls: scrolls)
        if fills, !scrolls, let width, width.isFinite, case let left = width - widths.reduce(0, +), left > 0 { widths = widths.map { $0 + (left / CGFloat(widths.count)).rounded(.down) } }
        guard widths != cache.widths else { return }
        cache.widths = widths
        cache.heights = Array(repeating: 0, count: (subviews.count + columns - 1) / columns)
        for (index, cell) in subviews.enumerated() {
            cache.heights[index / columns] = max(cache.heights[index / columns], cell.sizeThatFits(ProposedViewSize(width: widths[index % columns], height: nil)).height.rounded(.up))
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        measure(proposal.width, subviews, &cache)
        return CGSize(width: cache.widths.reduce(0, +), height: cache.heights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        measure(scrolls ? nil : bounds.width, subviews, &cache)
        var x = bounds.minX, y = bounds.minY
        for (index, cell) in subviews.enumerated() {
            let column = index % columns, width = cache.widths[column], height = cache.heights[index / columns]
            cell.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(width: width, height: height))
            x += width
            if column == columns - 1 { x = bounds.minX; y += height }
        }
    }
}
