#if os(iOS)
import SwiftUI
import UIKit

/// Present only inside a chat message. Other Markdown previews keep their own rendering.
struct ChatTextActions {
    var quote: ((String) -> Void)?
    var selectMessage: (() -> Void)?
}

extension EnvironmentValues {
    @Entry var chatTextActions: ChatTextActions? = nil
    @Entry var chatHistoryFollowing: Binding<Bool>? = nil
}

/// One TextKit selection across adjacent paragraphs, headings and list items.
struct ChatSelectionText: UIViewRepresentable {
    struct Line: Equatable {
        enum Style: Equatable { case literal, body, heading(Int), item(String, Int), code, tableHeader }
        let text: String
        var style: Style = .body
    }

    let lines: [Line]
    var color = ChatColors.ink
    var scrolls = false
    var insets = UIEdgeInsets.zero
    var fadingTail = 0.0
    @Environment(\.chatTextActions) private var actions
    @Environment(\.chatHistoryFollowing) private var following
    @Environment(\.openURL) private var openURL
    @AppStorage("chatTypeSize") private var typeSize = ChatTypeSize.standard
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 16

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.backgroundColor = .clear
        view.isEditable = false
        view.isSelectable = true
        view.dataDetectorTypes = []
        view.isScrollEnabled = scrolls
        view.textContainerInset = scrolls ? UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16) : insets
        view.textContainer.lineFragmentPadding = 0
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.delegate = context.coordinator
        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.trackPress(_:)))
        press.minimumPressDuration = 0.25
        press.cancelsTouchesInView = false
        press.delegate = context.coordinator
        view.addGestureRecognizer(press)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.actions = actions
        coordinator.following = following
        coordinator.openURL = openURL
        coordinator.update(view, lines: lines, size: bodySize * typeSize.factor, color: color, fade: fadingTail)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard !scrolls else { return nil }
        let coordinator = context.coordinator
        let width: CGFloat
        if let proposed = proposal.width, let saturated = coordinator.saturatedWidth, proposed <= saturated {
            // Monotonic growth already exceeded this column width; skip full single-line CoreText measurement.
            width = proposed
        } else {
            // Short questions hug their text. Code and table cells also ask for an unwrapped width.
            let ideal = coordinator.idealWidth ?? ceil(uiView.attributedText.size().width + insets.left + insets.right)
            coordinator.idealWidth = ideal
            if let proposed = proposal.width, ideal >= proposed {
                coordinator.saturatedWidth = max(coordinator.saturatedWidth ?? 0, proposed)
            }
            width = min(proposal.width ?? ideal, max(1, ideal))
        }
        guard width > 0 else { return .zero }
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: ceil(height))
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate, UIEditMenuInteractionDelegate {
        var actions: ChatTextActions?
        var following: Binding<Bool>?
        var openURL: OpenURLAction?
        var idealWidth: CGFloat?
        var saturatedWidth: CGFloat?
        private var lines: [Line] = []
        private var ends: [Int] = []
        private var size: CGFloat = 0
        private var color: Color?
        private var fade = 0.0
        private var pressedWord: NSRange?
        private var pressOrigin = CGPoint.zero
        private var handle: (anchor: Int, offset: CGPoint)?
        private lazy var handleMenu = UIEditMenuInteraction(delegate: self)

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            pressedWord = nil
            handle = nil
            guard let press = gestureRecognizer as? UILongPressGestureRecognizer, let view = press.view as? UITextView else { return false }
            pressOrigin = touch.location(in: view)
            press.minimumPressDuration = 0.25
            guard let range = view.selectedTextRange, !range.isEmpty else { return true }
            // A grip can sit in the padding between lines. Track its offset from the caret so
            // the outer scroll view and the text view agree about the character under the handle.
            let start = view.caretRect(for: range.start), end = view.caretRect(for: range.end)
            let fromStart = hypot(pressOrigin.x - start.midX, pressOrigin.y - (start.minY - 5))
            let fromEnd = hypot(pressOrigin.x - end.midX, pressOrigin.y - (end.maxY + 5))
            guard min(fromStart, fromEnd) <= 16 else {
                // A second long press outside the selection starts from the new word.
                guard let position = view.closestPosition(to: pressOrigin) else { return false }
                return view.compare(position, to: range.start) == .orderedAscending ||
                    view.compare(position, to: range.end) != .orderedAscending
            }
            let leading = fromStart < fromEnd
            let caret = leading ? start : end
            handle = (view.offset(from: view.beginningOfDocument, to: leading ? range.end : range.start),
                      CGPoint(x: pressOrigin.x - caret.midX, y: pressOrigin.y - caret.midY))
            press.minimumPressDuration = 0
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            handle == nil
        }

        // While this press moves a handle, UIKit's own selection gestures stand aside. Otherwise both set
        // the range, each from its own touch point, and the selection jumps between the two.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard handle != nil, let view = gestureRecognizer.view, let otherView = other.view else { return false }
            UITrace.note("SELDBG yield \(type(of: other)) on \(type(of: otherView)) inside=\(otherView.isDescendant(of: view))")
            return otherView.isDescendant(of: view)
        }

        @objc func trackPress(_ press: UILongPressGestureRecognizer) {
            guard let view = press.view as? UITextView else { return }
            let point = press.location(in: view)
            if let handle {
                if press.state == .changed || press.state == .ended, hypot(point.x - pressOrigin.x, point.y - pressOrigin.y) > 3,
                   let position = view.closestPosition(to: CGPoint(x: point.x - handle.offset.x, y: point.y - handle.offset.y)) {
                    let moving = view.offset(from: view.beginningOfDocument, to: position)
                    let range = NSRange(location: min(handle.anchor, moving), length: abs(handle.anchor - moving))
                    if range.length > 0, range != view.selectedRange { UITrace.note("SELDBG ours \(view.selectedRange) -> \(range) \(press.state.rawValue)"); view.selectedRange = range }
                    if press.state == .ended, range.length > 0 {
                        let caret = view.caretRect(for: position)
                        let location = CGPoint(x: caret.midX, y: caret.midY)
                        // Setting a range by hand dismisses UIKit's original edit menu.
                        // Present it again once the handle has finished its gesture.
                        DispatchQueue.main.async { [weak self, weak view] in
                            guard let self, let view, view.window != nil, view.selectedRange == range else { return }
                            if handleMenu.view == nil { view.addInteraction(handleMenu) }
                            handleMenu.presentEditMenu(with: .init(identifier: nil, sourcePoint: location))
                        }
                    }
                }
                if press.state == .ended || press.state == .cancelled || press.state == .failed { self.handle = nil }
                return
            }
            switch press.state {
            case .began:
                if following?.wrappedValue == true { following?.wrappedValue = false }
                pressOrigin = point
                guard let character = view.characterRange(at: point) else { return }
                let unit = view.tokenizer.rangeEnclosingPosition(character.start, with: .word, inDirection: .storage(.forward)) ?? character
                pressedWord = NSRange(location: view.offset(from: view.beginningOfDocument, to: unit.start),
                                      length: view.offset(from: unit.start, to: unit.end))
                adjustInitialSelection(in: view)
            case .changed:
                if hypot(point.x - pressOrigin.x, point.y - pressOrigin.y) > 6 { pressedWord = nil }
            case .cancelled, .failed: pressedWord = nil
            default: break
            }
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            UITrace.note("SELDBG change \(textView.selectedRange) handle=\(handle != nil) word=\(String(describing: pressedWord))")
            adjustInitialSelection(in: textView)
        }

        private func adjustInitialSelection(in view: UITextView) {
            // UIKit sometimes selects a whole name. Narrow just the initial selection, before
            // the edit menu opens. Changing the range while UIKit builds its menu dismisses it.
            guard let word = pressedWord, word.length > 0, NSMaxRange(word) <= view.textStorage.length,
                  view.selectedRange != word, NSIntersectionRange(view.selectedRange, word) == word else { return }
            UITrace.note("SELDBG narrow \(view.selectedRange) -> \(word)")
            view.selectedRange = word
        }

        func update(_ view: UITextView, lines next: [Line], size: CGFloat, color: Color, fade: Double) {
            let styled = self.size == size && self.color == color
            guard !styled || lines != next || self.fade != fade else { return }
            var common = styled ? zip(lines, next).prefix { $0 == $1 }.count : 0
            // The last line alone has streaming opacity. Rebuild it when it settles or moves.
            if self.fade > 0 || fade > 0 { common = min(common, max(0, min(lines.count, next.count) - 1)) }
            let start = common == 0 ? 0 : ends[common - 1]
            ends.removeLast(ends.count - common)
            let grewMonotonically = styled && next.count >= lines.count && (common == lines.count || (common == lines.count - 1 && next[common].text.hasPrefix(lines[common].text)))
            let suffix = NSMutableAttributedString()
            for index in common..<next.count {
                if index > 0 {
                    // Keep the blank line when the person copies across paragraphs.
                    suffix.append(NSAttributedString(string: "\n\n", attributes: [.font: UIFont.systemFont(ofSize: 6)]))
                }
                let streamingTail = index == next.count - 1 && fade > 0
                let line = Self.render(next[index], size: size, color: UIColor(color), cache: !streamingTail)
                if streamingTail { Self.fadeTail(line, count: fade, color: UIColor(color)) }
                suffix.append(line)
                ends.append(start + suffix.length)
            }
            let storage = view.textStorage
            let selected = view.selectedRange
            let kept = selected.length > 0 && NSMaxRange(selected) <= storage.length
                ? (storage.string as NSString).substring(with: selected) : nil
            UITrace.note("SELDBG rebuild from \(start) sel=\(selected)")
            storage.replaceCharacters(in: NSRange(location: start, length: storage.length - start), with: suffix)
            if let kept, NSMaxRange(selected) <= storage.length,
               (storage.string as NSString).substring(with: selected) == kept, view.selectedRange != selected {
                view.selectedRange = selected
            }
            self.lines = next
            self.size = size
            self.color = color
            self.fade = fade
            idealWidth = nil
            if !grewMonotonically { saturatedWidth = nil }
            view.invalidateIntrinsicContentSize()
        }

        private static func render(_ line: Line, size: CGFloat, color: UIColor, cache: Bool = true) -> NSMutableAttributedString {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = line.style == .literal ? 3 : 6
            var font = UIFont.systemFont(ofSize: size)
            var prefix = ""
            switch line.style {
            case .heading(let level):
                let scale: CGFloat = level == 1 ? 22 / 16 : level == 2 ? 19 / 16 : 1
                font = .systemFont(ofSize: size * scale, weight: .semibold)
            case .tableHeader: font = .systemFont(ofSize: size, weight: .semibold)
            case .item(let marker, let depth):
                paragraph.firstLineHeadIndent = 4 + CGFloat(depth) * 16
                prefix = marker + " "
                paragraph.headIndent = paragraph.firstLineHeadIndent + (prefix as NSString).size(withAttributes: [.font: font]).width
            case .code: font = .monospacedSystemFont(ofSize: size, weight: .regular)
            default: break
            }
            let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
            guard line.style != .literal, line.style != .code, let parsed = AnswerInline.parse(line.text, cache: cache) else {
                return NSMutableAttributedString(string: prefix + line.text, attributes: base)
            }
            let result = NSMutableAttributedString(string: prefix, attributes: base)
            for run in parsed.runs {
                var attributes = base
                let intent = run.inlinePresentationIntent
                var runFont = font
                if intent?.contains(.code) == true {
                    runFont = .monospacedSystemFont(ofSize: size * 0.875, weight: .regular)
                    attributes[.backgroundColor] = UIColor(ChatColors.codeWell)
                }
                var traits = runFont.fontDescriptor.symbolicTraits
                if intent?.contains(.stronglyEmphasized) == true { traits.insert(.traitBold) }
                if intent?.contains(.emphasized) == true { traits.insert(.traitItalic) }
                if traits != runFont.fontDescriptor.symbolicTraits, let descriptor = runFont.fontDescriptor.withSymbolicTraits(traits) {
                    runFont = UIFont(descriptor: descriptor, size: runFont.pointSize)
                }
                attributes[.font] = runFont
                if intent?.contains(.strikethrough) == true { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if let link = run.link {
                    attributes[.link] = link
                    attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                result.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes))
            }
            return result
        }

        private static func fadeTail(_ text: NSMutableAttributedString, count: Double, color: UIColor) {
            let string = text.string as NSString
            var end = string.length
            var distance = 1.0
            while end > 0, distance < count {
                let range = string.rangeOfComposedCharacterSequence(at: end - 1)
                text.addAttribute(.foregroundColor, value: color.withAlphaComponent(distance / count), range: range)
                end = range.location
                distance += 1
            }
        }

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case .link(let url) = textItem.content, let openURL else { return defaultAction }
            return UIAction { _ in openURL(url) }
        }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            selectionMenu(in: textView, ranges: [range], suggested: suggestedActions)
        }

        func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                                 suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let view = interaction.view as? UITextView else { return nil }
            return selectionMenu(in: view, ranges: [view.selectedRange], suggested: suggestedActions)
        }

        @available(iOS 26.0, *)
        func textView(_ textView: UITextView, editMenuForTextInRanges ranges: [NSValue], suggestedActions: [UIMenuElement]) -> UIMenu? {
            selectionMenu(in: textView, ranges: ranges.map(\.rangeValue), suggested: suggestedActions)
        }

        private func selectionMenu(in view: UITextView, ranges: [NSRange], suggested: [UIMenuElement]) -> UIMenu? {
            pressedWord = nil
            guard ranges.contains(where: { $0.length > 0 }), let actions else { return nil }
            var items: [UIMenuElement] = []
            if let quote = actions.quote {
                items.append(UIAction(title: String(localized: "引用回复"), image: UIImage(systemName: "quote.opening")) { [weak view] _ in
                    guard let view else { return }
                    // UIKit can reuse an open menu after a handle moves.
                    let current: [NSRange]
                    if #available(iOS 26, *) { current = view.selectedRanges } else { current = [view.selectedRange] }
                    let source = view.textStorage.string as NSString
                    let selected = current.filter { $0.length > 0 && $0.location != NSNotFound && NSMaxRange($0) <= source.length }
                        .map { source.substring(with: $0) }.joined(separator: "\n")
                    guard !selected.isEmpty else { return }
                    view.selectedTextRange = nil
                    view.resignFirstResponder()
                    quote(selected)
                })
            }
            items += suggested
            if let selectMessage = actions.selectMessage {
                items.append(UIAction(title: String(localized: "选择文字"), image: UIImage(systemName: "selection.pin.in.out")) { _ in selectMessage() })
            }
            return UIMenu(children: items)
        }
    }
}
#endif
