import SwiftUI

struct InlineCodeSpan: TextAttribute {}

/// 回复正文的绘制：行内代码先画圆角底块和发丝边，再画字；流式时末尾 `fade` 个字
/// 按离末尾的距离从透明到不透明（iOS 18 起）。
@available(iOS 18.0, *)
struct AnswerTextRenderer: TextRenderer {
    var fade: Double

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            var box: CGRect?
            func drawBox(_ rect: CGRect) {
                let shape = RoundedRectangle(cornerRadius: 5, style: .continuous).path(in: rect.insetBy(dx: 0, dy: -1))
                context.fill(shape, with: .color(ChatColors.codeWell))
                context.stroke(shape, with: .color(ChatColors.codeWellBorder), lineWidth: 0.5)
            }
            for run in line {
                if run[InlineCodeSpan.self] != nil {
                    let rect = run.typographicBounds.rect
                    box = box?.union(rect) ?? rect
                } else if let rect = box { drawBox(rect); box = nil }
            }
            if let box { drawBox(box) }
        }
        guard fade > 0 else {
            for line in layout { context.draw(line) }
            return
        }
        var remaining = layout.reduce(0) { $0 + $1.reduce(0) { $0 + $1.count } }
        for line in layout {
            for run in line {
                if Double(remaining - run.count) >= fade {
                    context.draw(run)
                    remaining -= run.count
                } else {
                    for slice in run {
                        var copy = context
                        copy.opacity = min(1, Double(remaining) / fade)
                        copy.draw(slice)
                        remaining -= 1
                    }
                }
            }
        }
    }
}

/// 回复里的一段文字：行内 Markdown，行内代码是等宽 0.875 倍、带底块（iOS 17 是平的底色）。
enum AnswerInline {
    /// 正文字号的 0.875 倍，跟着「对话字号」和系统字号。
    static var codeFont: Font {
        #if os(macOS)
        return .system(size: 13, design: .monospaced)
        #else
        let size = ChatTypeSize(rawValue: UserDefaults.standard.string(forKey: "chatTypeSize") ?? "")?.factor ?? 1
        return Font(UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 14 * size, weight: .regular)))
        #endif
    }

    /// The inline Markdown of a reply. A link written as code is still a link: models often put
    /// the page to open in backticks.
    private final class Parsed: NSObject {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }
    private static let cache: NSCache<NSString, Parsed> = {
        let cache = NSCache<NSString, Parsed>()
        cache.countLimit = 256
        cache.totalCostLimit = 2 * 1024 * 1024
        return cache
    }()

    static func parse(_ markdown: String, cache shouldCache: Bool = true) -> AttributedString? {
        if let hit = cache.object(forKey: markdown as NSString) { return hit.value }
        guard var parsed = try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return nil
        }
        for run in parsed.runs where run.inlinePresentationIntent?.contains(.code) == true && run.link == nil {
            let words = String(parsed[run.range].characters).trimmingCharacters(in: .whitespaces)
            if !words.contains(" "), let url = URL(string: words), BrowserRoute.accepts(url) { parsed[run.range].link = url }
        }
        // Underlined, so a link reads as something to tap and not only as coloured words.
        for run in parsed.runs where run.link != nil { parsed[run.range].underlineStyle = .single }
        if shouldCache {
            cache.setObject(Parsed(parsed), forKey: markdown as NSString, cost: markdown.utf8.count)
        }
        return parsed
    }

    static func text(_ markdown: String) -> Text {
        guard let parsed = parse(markdown) else { return Text(verbatim: markdown) }
        guard parsed.runs.contains(where: { $0.inlinePresentationIntent?.contains(.code) == true }) else { return Text(parsed) }
        var result = Text(verbatim: "")
        for run in parsed.runs {
            var piece = AttributedString(parsed[run.range])
            if run.inlinePresentationIntent?.contains(.code) == true {
                piece.inlinePresentationIntent?.remove(.code)
                let code = Text(piece).font(codeFont)
                if #available(iOS 18.0, *) {
                    result = Text("\(result)\(code.customAttribute(InlineCodeSpan()))")
                } else {
                    piece.backgroundColor = ChatColors.codeWell
                    result = Text("\(result)\(Text(piece).font(codeFont))")
                }
            } else {
                result = Text("\(result)\(Text(piece))")
            }
        }
        return result
    }
}

private struct AnswerTailFadeKey: EnvironmentKey { static let defaultValue: Double = 0 }

extension EnvironmentValues {
    /// 回复末尾还在淡入的字数（0：不淡入）。
    var answerTailFade: Double {
        get { self[AnswerTailFadeKey.self] }
        set { self[AnswerTailFadeKey.self] = newValue }
    }
}

/// 行内代码那一段（iOS 18 起由 [AnswerTextRenderer] 画底块）。
@available(iOS 18.0, *)
struct TailFade: ViewModifier {
    /// 只给回复的最后一块淡入。
    var enabled = true
    @Environment(\.answerTailFade) private var count

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.textRenderer(AnswerTextRenderer(fade: enabled ? count : 0))
        } else {
            content
        }
    }
}
