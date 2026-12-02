import SwiftUI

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
    /// No longer drawn: every message's actions are in its long-press menu (回复, 复制, 选择文字, 分享 first).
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
    /// The side conversation this message was brought back from (带回主对话): a line above its text.
    var broughtFrom: String? = nil
    /// The emoji the person put on this message, on its corner; and how to put one on (the long-press menu's row).
    var reaction: String? = nil
    var react: ((String) -> Void)? = nil
    /// 逐字显现推进时（列表跟随到底部）。
    var onReveal: (() -> Void)?
    @Environment(\.showChatBrowser) private var showBrowser
    private struct SelectionPage: Identifiable {
        let id = UUID()
        let text: String
    }
    @State private var selectionPage: SelectionPage?
    @State private var quoteFromPage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Group {
                if outgoing {
                    ChatQuestion(text: text, font: font, broughtFrom: broughtFrom)
                } else {
                    // Pallas's words sit in a bubble too: the card colour, the user bubble's radius.
                    VStack(alignment: .leading, spacing: 6) {
                        StreamingAnswer(text: text, font: font, live: live, onReveal: onReveal)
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
                                        .font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(height: 40)
                                        .background(ChatColors.chip, in: Capsule())
                                }.buttonStyle(.pressable).foregroundStyle(Color.accentColor)
                                    .accessibilityIdentifier("openLocalPage-\(index)")
                            }
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(ChatColors.chip, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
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
                // A long press opens the message's menu (复制, 选择文字, 引用 …), as people expect; picking words out is
                // 选择文字 in that menu, not the press itself.
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 20, style: .continuous))
                .contextMenu { menu }
                // The person's emoji sits on the bubble's lower corner, the outer one.
                .overlay(alignment: outgoing ? .bottomLeading : .bottomTrailing) {
                }
                .padding(.bottom, reaction == nil ? 0 : 10)
                .animation(Motion.std(Motion.quick), value: reaction)
        }
        #if os(iOS)
        // No in-place text selection in the bubble: it would take the long press before the menu.
        .environment(\.chatTextActions, nil)
        #endif
        .frame(maxWidth: .infinity, alignment: outgoing ? .trailing : .leading)
        .sheet(item: $selectionPage, onDismiss: {
            if let excerpt = quoteFromPage { quoteFromPage = nil; quote?(excerpt) }
        }) { page in
            NavigationStack {
                Group {
                    #if os(iOS)
                    ChatSelectionText(lines: [.init(text: page.text, style: .literal)], scrolls: true)
                        .environment(\.chatTextActions, ChatTextActions(quote: readOnly || quote == nil ? nil : {
                            quoteFromPage = $0
                            selectionPage = nil
                        }))
                    #else
                    SelectableMessage(text: page.text)
                    #endif
                }
                .navigationTitle("选择文字").inlineNavigationTitle()
                .toolbar { Button("完成") { selectionPage = nil } }
            }
        }
    }

    private func selectMessage() { selectionPage = SelectionPage(text: text) }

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
            if let retry, !outgoing { Button(action: retry) { Label(retryInPlace ? "重新回答" : "在新对话里重新回答", systemImage: "arrow.clockwise") } }
            if let fork, !outgoing { Button(action: fork) { Label("从这里另开对话", systemImage: "arrow.triangle.branch") } }
            if let edit, outgoing { Button(action: edit) { Label("编辑后重发", systemImage: "square.and.pencil") } }
            if let forget, outgoing { Button(action: forget) { Label("别记这段", systemImage: "brain") } }
        }
    }
}

#if os(macOS)
private struct SelectableMessage: View {
    let text: String
    var body: some View {
        ScrollView {
            Text(verbatim: text).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .frame(minWidth: 460, minHeight: 320)
    }
}
#endif

struct ChatQuestion: View {
    let text: String
    let font: Font
    var broughtFrom: String? = nil
    #if os(iOS)
    @Environment(\.chatTextActions) private var selection
    #endif
    private var label: some View { Text(verbatim: text).font(font).lineSpacing(3).padding(.horizontal, 16).padding(.vertical, 9) }
    @ViewBuilder private var content: some View {
        #if os(iOS)
        if selection != nil {
            ChatSelectionText(lines: [.init(text: text, style: .literal)], insets: .init(top: 9, left: 16, bottom: 9, right: 16))
        } else { label }
        #else
        label
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let broughtFrom {
                Label(String(localized: "从旁聊「\(broughtFrom)」带回"), systemImage: "arrow.uturn.backward")
                    .font(.caption.weight(.semibold)).foregroundStyle(ChatColors.muted).lineLimit(1)
                    .padding(.horizontal, 16).padding(.top, 9).padding(.bottom, -5)
            }
            content
        }
        .background(ChatColors.user.opacity(0.9), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.leading, 44)
    }
}

struct ChatAnswer: View {
    let text: String
    let font: Font
    var textColor = ChatColors.ink
    #if os(iOS)
    @Environment(\.chatTextActions) private var selection
    @Environment(\.answerTailFade) private var tailFade
    #endif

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

    fileprivate enum Block {
        case paragraph(String), heading(Int, String), item(String, String, Int), code(String, String?), table([[String]])
        case quote(String, Callout?), rule, math(String), image(URL, String)
        /// A ```visual block, and whether its closing fence has arrived.
        case visual(String, Bool)
        /// A ```app block: the app's name (after the tag), its page, and whether its closing fence has arrived.
        case app(String, String, Bool)
    }

    /// `![说明](https://…)` in a line: the text around it and the pictures, in order. Nil without a web picture.
    private static let picturePattern = try! NSRegularExpression(pattern: #"(!\[([^\]]*)\]\(<?(https?://[^\s)>]+)>?(?:\s+"[^"]*")?\))"#)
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
            guard let url = URL(string: whole.substring(with: match.range(at: 3))) else { continue }
            text(upTo: match.range.location)
            parts.append(.image(url, whole.substring(with: match.range(at: 2))))
            from = match.range.location + match.range.length
        }
        text(upTo: whole.length)
        return parts
    }

    /// The name after the tag of a ```app fence (`app 五子棋` → 五子棋); nil without one. Same rule as the engine's.
    fileprivate static func appName(_ info: String) -> String? {
        let parts = info.split(whereSeparator: \.isWhitespace)
        guard parts.count > 1 else { return nil }
        return parts.dropFirst().joined(separator: " ")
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
            else if inCode, language?.lowercased() == "app", let name = Self.appName(info) { result.append(.app(name, value, closed)) }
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
    @ViewBuilder fileprivate static func inline(_ value: String) -> some View {
        if value.contains("$") || value.contains("\\(") { MathInlineText(markdown: value) } else { AnswerInline.text(value) }
    }

    #if os(iOS)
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
    #endif

    var body: some View {
        let content = document.blocks(for: text)
        VStack(alignment: .leading, spacing: 8) {
            #if os(iOS)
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
                        ChatSelectionText(lines: group.lines, color: textColor,
                                          fadingTail: group.id + group.lines.count == content.count ? tailFade : 0)
                    }
                }
            } else {
                ForEach(content.indices, id: \.self) { i in block(content[i], at: i, last: i == content.count - 1) }
            }
            #else
            ForEach(content.indices, id: \.self) { i in block(content[i], at: i, last: i == content.count - 1) }
            #endif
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
        case .image(let url, let label):
            AnswerPicture(url: url, label: label)
        }
    }
}

/// A picture the reply links to: loaded from the web; tapped, it opens full screen out of its place.
private struct AnswerPicture: View {
    let url: URL
    let label: String
    @State private var image: PlatformImage?
    @State private var failed = false
    @State private var open = false
    @State private var place = CGRect.zero
    @State private var id = UUID()
    @Environment(\.openURL) private var openURL
    #if os(iOS)
    @ObservedObject private var viewer = PictureViewer.shared
    #endif

    private var title: String { label.isEmpty ? String(localized: "图片") : label }

    var body: some View {
        Group {
            if let image {
                Button { show(image) } label: {
                    // Rounded on the picture itself, which may be narrower than the column.
                    Image(platformImage: image).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { place = $0 }
                        #if os(iOS)
                        .opacity(viewer.shown?.id == id ? 0 : 1)
                        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .contextMenu { PictureMenuItems(image: image, title: title, load: { try await Self.bytes(url) }) } preview: { Image(platformImage: image).resizable().scaledToFit() }
                        #endif
                        .frame(maxWidth: .infinity, maxHeight: 360, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看图片").accessibilityValue(label)
            } else if failed {
                Button { openURL(url) } label: {
                    Label(label.isEmpty ? url.host() ?? url.absoluteString : label, systemImage: "photo")
                        .font(.subheadline).foregroundStyle(Color.accentColor)
                }.buttonStyle(.plain)
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ChatColors.chip)
                    .frame(width: 240, height: 180)
                    .overlay { ProgressView() }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("读取图片")
            }
        }
        .task(id: url) {
            image = nil; failed = false
            do {
                let bytes = try await Self.bytes(url)
                guard let picture = await HostImage.thumbnail(bytes, maxPixels: 1200), !Task.isCancelled else { throw CancellationError() }
                withAnimation(Motion.std(Motion.standard)) { image = picture }
            } catch { if !Task.isCancelled { failed = true } }
        }
        #if os(macOS)
        .sheet(isPresented: $open) {
            AttachmentPreview(title: title, dimensions: "", thumbnail: image) {
                try await Self.bytes(url)
            }.frame(minWidth: 460, minHeight: 340)
        }
        #endif
    }

    private static func bytes(_ url: URL) async throws -> Data {
        let (data, result) = try await Harness.boundedResponse(.shared, URLRequest(url: url), limit: 32 * 1024 * 1024)
        guard let response = result as? HTTPURLResponse, (200..<300).contains(response.statusCode) else { throw URLError(.badServerResponse) }
        return data
    }

    private func show(_ image: PlatformImage) {
        #if os(iOS)
        PictureViewer.shared.show(image, title: title, from: place, id: id) { try await Self.bytes(url) }
        #else
        open = true
        #endif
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
    #if os(iOS)
    @Environment(\.chatTextActions) private var selection
    #endif

    @ViewBuilder private var codeText: some View {
        #if os(iOS)
        if selection != nil { ChatSelectionText(lines: [.init(text: code, style: .code)]) }
        else { Text(verbatim: code).font(font.monospaced()).textSelection(.enabled) }
        #else
        Text(verbatim: code).font(font.monospaced()).textSelection(.enabled)
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text(verbatim: language?.isEmpty == false ? language! : "text")
                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(ChatColors.muted).lineLimit(1)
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
                        .padding(.horizontal, 6).frame(height: 28)
                }.buttonStyle(.plain).accessibilityLabel(copied ? "已复制" : "复制代码")
            }
            .padding(.leading, 12).padding(.trailing, 4)
            .background(ChatColors.muted.opacity(0.08))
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
        .background(ChatColors.chip, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ChatColors.line, lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// How chat tables are tinted, stored by raw value in tableTint.
enum ChatTableTint: String, CaseIterable, Identifiable {
    case follow, fill, none
    var id: Self { self }

    var title: String {
        switch self {
        case .follow: String(localized: "跟随主题")
        case .fill: String(localized: "淡底整表")
        case .none: String(localized: "无底色")
        }
    }

    var surface: Color {
        switch self {
        case .follow: ChatColors.chip
        case .fill: ChatColors.muted.opacity(0.09)
        case .none: .clear
        }
    }

    var header: Color {
        switch self {
        case .follow: Color.accentColor.opacity(0.12)
        case .fill: ChatColors.muted.opacity(0.12)
        case .none: .clear
        }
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

private struct AnswerTable: View {
    let rows: [[String]]
    @AppStorage("tableTint") private var tint = ChatTableTint.follow
    #if os(iOS)
    @Environment(\.chatTextActions) private var selection
    #endif

    @ViewBuilder private func cell(_ text: String, header: Bool) -> some View {
        #if os(iOS)
        if let selection {
            if ChatAnswer.hasFormula(text) {
                ChatAnswer.inline(text).fontWeight(header ? .semibold : .regular)
                    .onLongPressGesture { selection.selectMessage?() }
            } else {
                ChatSelectionText(lines: [.init(text: text, style: header ? .tableHeader : .body)])
            }
        } else {
            ChatAnswer.inline(text).fontWeight(header ? .semibold : .regular).textSelection(.enabled)
        }
        #else
        ChatAnswer.inline(text).fontWeight(header ? .semibold : .regular).textSelection(.enabled)
        #endif
    }

    var body: some View {
        ScrollView(.horizontal) {
            AnswerTableLayout(columns: rows.first?.count ?? 1) {
                ForEach(rows.indices, id: \.self) { row in
                    ForEach(rows[row].indices, id: \.self) { column in
                        cell(rows[row][column], header: row == 0)
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .clipped()
                            .background(row == 0 ? tint.header : .clear)
                            .overlay(alignment: .bottom) {
                                if row < rows.count - 1 { Rectangle().fill(ChatColors.line).frame(height: 0.5) }
                            }
                    }
                }
            }
        }
        .background(tint.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ChatColors.line, lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityIdentifier("horizontalAnswer")
    }
}

/// With an unconstrained horizontal scroll view, measure at the final column widths
/// before laying out the rows. A cell's single-line ideal height can be much too small.
private struct AnswerTableLayout: Layout {
    let columns: Int

    struct Cache {
        var widths: [CGFloat]
        var heights: [CGFloat]
    }

    func makeCache(subviews: Subviews) -> Cache {
        var widths = Array(repeating: CGFloat.zero, count: columns)
        for (index, cell) in subviews.enumerated() {
            let column = index % columns
            widths[column] = max(widths[column], min(320, cell.sizeThatFits(.unspecified).width))
        }
        var heights = Array(repeating: CGFloat.zero, count: (subviews.count + columns - 1) / columns)
        for (index, cell) in subviews.enumerated() {
            let row = index / columns
            let size = cell.sizeThatFits(ProposedViewSize(width: widths[index % columns], height: nil))
            heights[row] = max(heights[row], size.height)
        }
        return Cache(widths: widths, heights: heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        CGSize(width: cache.widths.reduce(0, +), height: cache.heights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        var x = bounds.minX, y = bounds.minY
        for (index, cell) in subviews.enumerated() {
            let column = index % columns, row = index / columns
            let width = cache.widths[column], height = cache.heights[row]
            cell.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(width: width, height: height))
            x += width
            if column == columns - 1 { x = bounds.minX; y += height }
        }
    }
}
