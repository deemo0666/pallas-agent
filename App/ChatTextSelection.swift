import SwiftUI
import UIKit

/// Present only inside a chat message. Other Markdown previews keep their own rendering.
struct ChatTextActions {
    /// What the message's menu can do from where it was opened.
    struct MenuContext {
        /// Closes the menu, then runs the action (a sheet it opens comes after the menu has gone).
        let run: (@escaping () -> Void) -> Void
        /// 选择文字: closes the menu and selects the pressed word where it is, with the system's handles and edit menu.
        let selectHere: () -> Void
    }

    var quote: ((String) -> Void)?
    /// The message's source in a page of its own (a formula drawn as an image has no text to select in place).
    var selectMessage: (() -> Void)?
    /// The message's own menu (表情, 回复, 复制, 选择文字 …). A long press opens it beside the finger and nothing lifts or
    /// zooms, as Muse's. Without it a long press selects a word straight away (the 选择文字 page).
    var menu: ((MenuContext) -> AnyView)?
    /// How the long press is going, for the bubble to give under the finger (`PressShrink`).
    var press: ((MenuPress) -> Void)?

    enum MenuPress {
        /// The finger has held 0.12 s: the bubble starts to give.
        case holding
        /// Lifted or scrolled away before the menu opened.
        case released
        /// The menu opened.
        case opened
    }
}

/// The message's long press, timed as Telegram's: 0.12 s after the finger lands the bubble starts to give (shrinking for
/// 0.2 s), and the menu opens once it has (0.32 s). Lifting the finger or scrolling before then lets it go.
final class MenuPressRecognizer: UILongPressGestureRecognizer {
    static let give: TimeInterval = 0.12
    static let shrink: TimeInterval = 0.2
    var feedback: ((ChatTextActions.MenuPress) -> Void)?
    private var holding: DispatchWorkItem?
    private var gave = false

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        minimumPressDuration = Self.give + Self.shrink
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard holding == nil, state == .possible else { return }
        FrameTiming.mark("press down")
        let work = DispatchWorkItem { [weak self] in
            guard let self, state == .possible else { return }
            gave = true
            FrameTiming.mark("press holding")
            feedback?(.holding)
        }
        holding = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.give, execute: work)
    }

    /// The menu is opening: the bubble springs back as it does.
    func opened() {
        holding?.cancel()
        gave = false
        FrameTiming.mark("press opened")
        feedback?(.opened)
    }

    override func reset() {
        super.reset()
        holding?.cancel()
        holding = nil
        if gave { gave = false; FrameTiming.mark("press released"); feedback?(.released) }
    }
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
    /// The last text of a streamed reply: its words are revealed here (see `RevealPacer`).
    var reveal: AnswerReveal? = nil
    /// That text is all the reply holds so far: while its first line is being revealed the bubble hugs it.
    var sole = false
    @Environment(\.chatTextActions) private var actions
    @Environment(\.chatHistoryFollowing) private var following
    @Environment(\.openURL) private var openURL
    @AppStorage("chatTypeSize") private var typeSize = ChatTypeSize.standard
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 16

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Tells the coordinator when the text stops being the first responder (another field took the focus).
    final class TextView: UITextView {
        var resigned: (() -> Void)?
        override func resignFirstResponder() -> Bool {
            let done = super.resignFirstResponder()
            if done { resigned?() }
            return done
        }
    }

    func makeUIView(context: Context) -> UITextView {
        FrameTiming.count("text.make")
        let view = TextView()
        view.resigned = { [weak coordinator = context.coordinator, weak view] in
            guard let coordinator, let view else { return }
            coordinator.resigned(view)
        }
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
        // The message's menu. UIKit's own long presses (word selection, link preview) wait for it to fail.
        let menuPress = MenuPressRecognizer(target: context.coordinator, action: #selector(Coordinator.openMenu(_:)))
        menuPress.feedback = { [weak coordinator = context.coordinator] press in coordinator?.actions?.press?(press) }
        menuPress.delegate = context.coordinator
        context.coordinator.menuPress = menuPress
        view.addGestureRecognizer(menuPress)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.actions = actions
        coordinator.following = following
        coordinator.openURL = openURL
        FrameTiming.measure("text.update") {
            coordinator.update(view, lines: lines, size: bodySize * typeSize.factor, color: color, fade: fadingTail)
            coordinator.reveal(view, reveal, sole: sole)
        }
    }

    static func dismantleUIView(_ uiView: UITextView, coordinator: Coordinator) {
        coordinator.endReveal()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard !scrolls else { return nil }
        // One layout asks several times over, and a bubble that only moves or grows asks again: the same words at the
        // same width are measured once.
        let coordinator = context.coordinator
        if let known = coordinator.fits[proposal.width] { return known }
        let size = FrameTiming.measure("text.size") { fitted(proposal, uiView: uiView, coordinator: coordinator) }
        coordinator.fits[proposal.width] = size
        return size
    }

    private func fitted(_ proposal: ProposedViewSize, uiView: UITextView, coordinator: Coordinator) -> CGSize {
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

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate, UIEditMenuInteractionDelegate,
                             UIPopoverPresentationControllerDelegate {
        var actions: ChatTextActions?
        var following: Binding<Bool>?
        var openURL: OpenURLAction?
        var idealWidth: CGFloat?
        var saturatedWidth: CGFloat?
        /// What the text measured, by the width it was offered; empty again once it changes.
        var fits: [CGFloat?: CGSize] = [:]
        private var lines: [Line] = []
        private var ends: [Int] = []
        private var size: CGFloat = 0
        private var color: Color?
        private var fade = 0.0
        private var pressedWord: NSRange?
        private var pressOrigin = CGPoint.zero
        private var handle: (anchor: Int, offset: CGPoint)?
        private lazy var handleMenu = UIEditMenuInteraction(delegate: self)
        /// 选择文字 turned this text into a selection; a long press acts on words again until the selection is gone.
        private var selecting = false
        private weak var menuController: UIViewController?
        weak var menuPress: MenuPressRecognizer?
        /// While 选择文字 holds a selection: a tap anywhere outside the text ends it, as people expect.
        private var outsideTap: UITapGestureRecognizer?
        private weak var selectedView: UITextView?

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if gestureRecognizer === outsideTap { return true }
            if gestureRecognizer === menuPress {
                // Only while nothing is selected here: after 选择文字 a long press picks words again.
                guard let view = gestureRecognizer.view as? UITextView else { return false }
                return actions?.menu != nil && !selecting && view.selectedRange.length == 0 && menuController == nil
            }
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
            gestureRecognizer === menuPress || gestureRecognizer === outsideTap || handle == nil
        }

        // While this press moves a handle, UIKit's own selection gestures stand aside. Otherwise both set
        // the range, each from its own touch point, and the selection jumps between the two.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === outsideTap { return false }
            if gestureRecognizer === menuPress {
                // The text's own presses wait; taps (links) and the scroll pans do not.
                guard let view = gestureRecognizer.view, let otherView = other.view, other !== menuPress else { return false }
                return otherView.isDescendant(of: view) && !(other is UITapGestureRecognizer) && !(other is UIPanGestureRecognizer) &&
                    !(other is UIHoverGestureRecognizer)
            }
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
                pressedWord = Self.word(in: view, at: point)
                adjustInitialSelection(in: view)
            case .changed:
                if hypot(point.x - pressOrigin.x, point.y - pressOrigin.y) > 6 { pressedWord = nil }
            case .cancelled, .failed: pressedWord = nil
            default: break
            }
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            UITrace.note("SELDBG change \(textView.selectedRange) handle=\(handle != nil) word=\(String(describing: pressedWord))")
            if textView.selectedRange.length == 0 { endSelecting() }
            adjustInitialSelection(in: textView)
        }

        func resigned(_ view: UITextView) {
            endSelecting()
            if view.selectedRange.length > 0 { view.selectedTextRange = nil }
        }

        private func endSelecting() {
            selecting = false
            if let outsideTap { outsideTap.view?.removeGestureRecognizer(outsideTap) }
            outsideTap = nil
        }

        private func watchOutsideTaps(_ view: UITextView) {
            guard outsideTap == nil, let window = view.window else { return }
            let tap = UITapGestureRecognizer(target: self, action: #selector(tappedOutside(_:)))
            tap.cancelsTouchesInView = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            window.addGestureRecognizer(tap)
            outsideTap = tap
            selectedView = view
        }

        @objc private func tappedOutside(_ tap: UITapGestureRecognizer) {
            guard let view = selectedView else { endSelecting(); return }
            // Inside the text UIKit decides (the edit menu again, or a new caret that ends the selection).
            guard !view.bounds.contains(tap.location(in: view)) else { return }
            // Nor on the edit menu: 拷贝, 全选, 引用回复 act on the selection themselves.
            var hit = tap.view?.hitTest(tap.location(in: tap.view), with: nil)
            while let current = hit {
                if NSStringFromClass(type(of: current)).contains("Menu") { return }
                hit = current.superview
            }
            // After whatever the tap reached has acted.
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, selecting else { return }
                view.selectedTextRange = nil
                endSelecting()
            }
        }

        private static func word(in view: UITextView, at point: CGPoint) -> NSRange? {
            guard let character = view.characterRange(at: point) else { return nil }
            let unit = view.tokenizer.rangeEnclosingPosition(character.start, with: .word, inDirection: .storage(.forward)) ?? character
            return NSRange(location: view.offset(from: view.beginningOfDocument, to: unit.start),
                           length: view.offset(from: unit.start, to: unit.end))
        }

        // MARK: The message's menu

        @objc func openMenu(_ press: UILongPressGestureRecognizer) {
            guard press.state == .began, let view = press.view as? UITextView, let menu = actions?.menu else { return }
            (press as? MenuPressRecognizer)?.opened()
            pressedWord = nil
            if following?.wrappedValue == true { following?.wrappedValue = false }
            presentMenu(menu, in: view, at: press.location(in: view))
        }

        private func presentMenu(_ menu: (ChatTextActions.MenuContext) -> AnyView, in view: UITextView, at point: CGPoint) {
            guard menuController == nil else { return }
            var responder: UIResponder? = view
            while let current = responder, !(current is UIViewController) { responder = current.next }
            guard var presenter = responder as? UIViewController else { return }
            while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
            let word = Self.word(in: view, at: point)
            let context = ChatTextActions.MenuContext(run: { [weak self] action in
                guard let controller = self?.menuController else { action(); return }
                controller.dismiss(animated: true, completion: action)
            }, selectHere: { [weak self, weak view] in
                guard let self, let view else { return }
                let select = { [weak self, weak view] in
                    guard let self, let view else { return }
                    self.select(word, in: view, near: point)
                }
                if let controller = menuController { controller.dismiss(animated: true, completion: select) } else { select() }
            })
            let controller = UIHostingController(rootView: menu(context))
            controller.view.backgroundColor = .clear
            controller.sizingOptions = .preferredContentSize
            controller.modalPresentationStyle = .popover
            if let popover = controller.popoverPresentationController {
                popover.sourceView = view
                // The pressed line: the menu sits above or below it, never over the words the finger was on.
                var line = CGRect(x: point.x - 1, y: point.y - 10, width: 2, height: 20)
                if let character = view.characterRange(at: point) {
                    let rect = view.firstRect(for: character)
                    if !rect.isNull, !rect.isInfinite { line = CGRect(x: point.x - 1, y: rect.minY, width: 2, height: rect.height) }
                }
                popover.sourceRect = line
                popover.permittedArrowDirections = [.up, .down]
                popover.delegate = self
            }
            menuController = controller
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            presenter.present(controller, animated: true)
        }

        /// A popover on the iPhone too: the menu stays beside the message instead of becoming a sheet.
        func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle {
            .none
        }

        /// 选择文字: the pressed word selected where it is, then the person drags the handles as far as they need.
        private func select(_ word: NSRange?, in view: UITextView, near point: CGPoint) {
            let length = view.textStorage.length
            guard view.window != nil, length > 0 else { return }
            var range = word ?? NSRange(location: 0, length: length)
            if range.length == 0 || NSMaxRange(range) > length { range = NSRange(location: 0, length: length) }
            _ = view.becomeFirstResponder()
            view.selectedRange = range
            selecting = true
            watchOutsideTaps(view)
            showEditMenu(in: view, for: range)
        }

        /// The edit menu again after the range was set by hand (setting it closes UIKit's own).
        private func showEditMenu(in view: UITextView, for range: NSRange) {
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, view.window != nil, view.selectedRange == range, let selected = view.selectedTextRange else { return }
                let rect = view.firstRect(for: selected)
                if handleMenu.view == nil { view.addInteraction(handleMenu) }
                handleMenu.presentEditMenu(with: .init(identifier: nil, sourcePoint: CGPoint(x: rect.midX, y: rect.minY)))
            }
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
            FrameTiming.count("text.rebuild")
            storage.replaceCharacters(in: NSRange(location: start, length: storage.length - start), with: suffix)
            pristine.replaceCharacters(in: NSRange(location: min(start, pristine.length), length: pristine.length - min(start, pristine.length)), with: suffix)
            if let kept, NSMaxRange(selected) <= storage.length,
               (storage.string as NSString).substring(with: selected) == kept, view.selectedRange != selected {
                view.selectedRange = selected
            }
            self.lines = next
            self.size = size
            self.color = color
            self.fade = fade
            idealWidth = nil
            fits.removeAll()
            if !grewMonotonically { saturatedWidth = nil }
            view.invalidateIntrinsicContentSize()
        }

        // MARK: Reveal of a streamed reply, after Telegram's: driven by the display link, each new glyph fades in over
        // 0.2 s, the bubble changes size only when the revealed text reaches a new line (or widens its first line).

        /// The text as rendered (full colours); the storage holds it with the reveal's alphas applied.
        private let pristine = NSMutableAttributedString()
        private var pacer: RevealPacer?
        private var link: CADisplayLink?
        private weak var revealView: UITextView?
        private var revealSink: RevealSink?
        private var revealSole = false
        private var revealSeen = false
        /// UTF-16 units revealed so far, and the end of what is fully drawn (every glyph before it done fading).
        private var revealed = 0
        private var opaqueEnd = 0
        /// Where the reveal stood at each frame, while those glyphs fade in.
        private var marks: [(end: Int, time: CFTimeInterval)] = []
        /// The text view's whole size at its width (all that arrived), measured once per text and width.
        private var fullSize = CGSize.zero
        /// How much of the text the bubble shows, nil once it shows all: eases (50 ms) after what is revealed, and never
        /// goes back. Words that arrive do not touch it; they are laid out at a width the view does not have yet.
        private var shown: CGSize?
        private var lastStep: CFTimeInterval?

        func reveal(_ view: UITextView, _ reveal: AnswerReveal?, sole: Bool) {
            let storage = view.textStorage
            let length = storage.length
            let now = CACurrentMediaTime()
            defer { revealSeen = true }
            if let reveal {
                revealSink = reveal.sink
                revealSole = sole
                revealView = view
                if pacer == nil {
                    // Written already: all of it shows, whatever the text before it left in the sink.
                    guard reveal.live else { show(nil); return }
                    // A reply that has just begun shows from its first word; one already long when this view was made
                    // (scrolled back to) shows whole, and only what comes next is revealed.
                    let from = !revealSeen && length < 64 ? 0 : length
                    pacer = RevealPacer(shown: from, length: from)
                    revealed = from
                    opaqueEnd = from
                    marks = []
                    // The first bubble stands where the three dots did, as wide and as tall; a later one opens from nothing.
                    let dots = AnswerSeat.dots - 28
                    shown = from == length ? nil
                        : CGSize(width: sole ? dots : .infinity, height: reveal.opening && sole ? firstLine(view) : 0)
                }
                if reveal.live { pacer?.arrived(length, at: now) } else { pacer?.finish(length) }
            } else if let pacer {
                // No longer the reply's last text: what is left lands, and the bubble no longer waits for it.
                pacer.finish(length)
                revealSink = nil
            }
            guard let pacer else { return }
            if revealed > length {
                revealed = length
                opaqueEnd = min(opaqueEnd, length)
                marks.removeAll { $0.end > length }
                pacer.rebase(shown: length, length: length)
            }
            fullSize = .zero
            // All of it showed until now: the bubble keeps the size it has until the new words are revealed.
            if shown == nil, revealed < length, view.bounds.height > 0 {
                let line = firstLine(view)
                shown = CGSize(width: sole && view.bounds.height < line * 1.5 ? view.bounds.width : .infinity, height: view.bounds.height)
            }
            paint(storage, now: now, hideFrom: revealed)
            show(shown)
            startLink()
        }

        func endReveal() {
            link?.invalidate()
            link = nil
            guard pacer != nil else { return }
            pacer = nil
            marks = []
            if let view = revealView {
                let storage = view.textStorage
                storage.beginEditing()
                apply(storage, NSRange(location: min(opaqueEnd, storage.length), length: storage.length - min(opaqueEnd, storage.length)), alpha: 1)
                storage.endEditing()
                revealed = storage.length
                opaqueEnd = storage.length
            }
            shown = nil
            if show(nil) { revealSink?.relayout?() }
            lastStep = nil
        }

        private final class LinkTarget: NSObject {
            weak var owner: Coordinator?
            init(_ owner: Coordinator) { self.owner = owner }
            @objc func step(_ link: CADisplayLink) { owner?.step() }
        }

        private func startLink() {
            guard link == nil else { return }
            let link = CADisplayLink(target: LinkTarget(self), selector: #selector(LinkTarget.step(_:)))
            let light = PerformanceSettings.shared.lightweight
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: light ? 30 : 120, preferred: light ? 30 : 60)
            link.add(to: .main, forMode: .common)
            self.link = link
            lastStep = nil
        }

        fileprivate func step() {
            guard let view = revealView, let pacer else { endReveal(); return }
            // Off screen (scrolled away, the app left): nothing to watch, show it all.
            guard view.window != nil else { endReveal(); return }
            let storage = view.textStorage
            let now = CACurrentMediaTime()
            FrameTiming.count("reveal.step")
            let done = pacer.tick(now)
            var count = min(Int(pacer.shown), storage.length)
            if count > 0, count < storage.length {
                let glyph = (storage.string as NSString).rangeOfComposedCharacterSequence(at: count - 1)
                if NSMaxRange(glyph) > count { count = glyph.location }
            }
            if count > revealed {
                marks.append((count, now))
                revealed = count
            }
            if !marks.isEmpty { paint(storage, now: now, hideFrom: nil) }
            grow(view, now: now)
            if done, revealed >= storage.length, marks.isEmpty, shown == nil { endReveal() }
        }

        /// Draws what is fading by each glyph's age and hides what is not revealed yet.
        private func paint(_ storage: NSTextStorage, now: CFTimeInterval, hideFrom: Int?) {
            storage.beginEditing()
            var start = min(opaqueEnd, storage.length)
            var fading: [(end: Int, time: CFTimeInterval)] = []
            for mark in marks {
                let end = min(mark.end, storage.length)
                guard end > start else { continue }
                let alpha = min(1, (now - mark.time) / 0.2)
                apply(storage, NSRange(location: start, length: end - start), alpha: alpha)
                if alpha >= 1, fading.isEmpty { opaqueEnd = end } else { fading.append(mark) }
                start = end
            }
            marks = fading
            if let hideFrom, hideFrom < storage.length {
                apply(storage, NSRange(location: hideFrom, length: storage.length - hideFrom), alpha: 0)
            }
            storage.endEditing()
        }

        /// The rendered colours of `range`, at `alpha`.
        private func apply(_ storage: NSTextStorage, _ range: NSRange, alpha: CGFloat) {
            guard range.length > 0, NSMaxRange(range) <= pristine.length, NSMaxRange(range) <= storage.length else { return }
            for key in [NSAttributedString.Key.foregroundColor, .backgroundColor] {
                pristine.enumerateAttribute(key, in: range) { value, run, _ in
                    guard let color = value as? UIColor else { return }
                    storage.addAttribute(key, value: alpha >= 1 ? color : color.withAlphaComponent(color.cgColor.alpha * alpha), range: run)
                }
            }
        }

        private func firstLine(_ view: UITextView) -> CGFloat {
            let font = view.textStorage.length > 0 ? view.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont : nil
            return ceil((font ?? .systemFont(ofSize: size)).lineHeight + view.textContainerInset.top + view.textContainerInset.bottom)
        }

        /// The size that holds what is revealed: down to the line being revealed, and on the reply's only first line as
        /// far across as the words go. Nil before the text is laid out.
        private func revealedPart(_ view: UITextView) -> CGSize? {
            let width = view.bounds.width
            guard width > 0, let position = view.position(from: view.beginningOfDocument, offset: revealed) else { return nil }
            if fullSize.width != width {
                fullSize = CGSize(width: width, height: ceil(view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height))
            }
            guard revealed < view.textStorage.length else { return fullSize }
            let insets = view.textContainerInset
            let caret = view.caretRect(for: position)
            var part = fullSize
            // On the last line the whole height shows (the caret is a little shorter than the line).
            if fullSize.height - insets.bottom - caret.maxY > caret.height * 0.5 { part.height = caret.maxY + insets.bottom }
            if revealSole, caret.midY < view.caretRect(for: view.beginningOfDocument).maxY { part.width = min(width, ceil(caret.minX + insets.right)) }
            return part
        }

        /// The bubble grows after what this frame revealed.
        private func grow(_ view: UITextView, now: CFTimeInterval) {
            let dt = min(0.05, max(0, now - (lastStep ?? now)))
            lastStep = now
            guard var next = shown, let part = revealedPart(view) else { return }
            let k = 1 - exp(-dt / 0.05)
            func follow(_ shown: CGFloat, _ goal: CGFloat) -> CGFloat {
                guard goal > shown else { return shown }
                let next = shown + (goal - shown) * k
                return goal - next < 0.5 ? goal : next
            }
            next = CGSize(width: follow(next.width, part.width), height: follow(next.height, part.height))
            let whole = next.width >= fullSize.width && next.height >= fullSize.height
            // Past its first line the text has the bubble's whole width, whatever comes.
            if next.width >= fullSize.width, next.height > firstLine(view) * 1.5 { next.width = .infinity }
            shown = whole && revealed >= view.textStorage.length ? nil : next
            if show(shown) {
                FrameTiming.count("reveal.relayout")
                revealSink?.relayout?()
            }
        }

        /// Tells the bubble; true when it has to lay out again.
        @discardableResult
        private func show(_ size: CGSize?) -> Bool {
            guard let sink = revealSink else { return false }
            if let size, let old = sink.shown, abs(size.height - old.height) <= 0.5,
               size.width == old.width || abs(size.width - old.width) <= 0.5 { return false }
            guard size != sink.shown else { return false }
            sink.shown = size
            return true
        }

        private static func render(_ line: Line, size: CGFloat, color: UIColor, cache: Bool = true) -> NSMutableAttributedString {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = line.style == .literal ? 3 : 6
            var font = UIFont.systemFont(ofSize: size), color = color
            var prefix = ""
            switch line.style {
            case .heading(let level):
                let scale: CGFloat = level == 1 ? 22 / 16 : level == 2 ? 19 / 16 : 1
                font = .systemFont(ofSize: size * scale, weight: .semibold)
            case .tableHeader: font = .systemFont(ofSize: size * 0.875); color = UIColor(ChatColors.muted)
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

        /// The system's 拷贝 (alone or in the group that holds it).
        private static func isBasicEdit(_ element: UIMenuElement) -> Bool {
            if let command = element as? UICommand { return command.action == #selector(UIResponderStandardEditActions.copy(_:)) }
            if let menu = element as? UIMenu { return menu.identifier == .standardEdit || menu.children.contains(where: isBasicEdit) }
            return false
        }

        /// UIKit's 全选 is left out: ours stands in for it (read-only text never shows UIKit's).
        private static func withoutSelectAll(_ element: UIMenuElement) -> UIMenuElement? {
            if let command = element as? UICommand, command.action == #selector(UIResponderStandardEditActions.selectAll(_:)) { return nil }
            if let menu = element as? UIMenu { return menu.replacingChildren(menu.children.compactMap(withoutSelectAll)) }
            return element
        }

        private func selectionMenu(in view: UITextView, ranges: [NSRange], suggested offered: [UIMenuElement]) -> UIMenu? {
            pressedWord = nil
            guard ranges.contains(where: { $0.length > 0 }), let actions else { return nil }
            let suggested = offered.compactMap(Self.withoutSelectAll)
            // As Muse's: 拷贝 and 全选 lead, then 引用回复, then the rest the system offers (查询, 翻译, 共享 …).
            var items: [UIMenuElement] = suggested.filter(Self.isBasicEdit)
            // Read-only text gets no 全选 from UIKit.
            let all = NSRange(location: 0, length: view.textStorage.length)
            if !ranges.contains(all) {
                items.append(UIAction(title: String(localized: "全选"), image: UIImage(systemName: "selection.pin.in.out")) { [weak self, weak view] _ in
                    guard let self, let view else { return }
                    view.selectedRange = all
                    showEditMenu(in: view, for: all)
                })
            }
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
            items += suggested.filter { !Self.isBasicEdit($0) }
            return UIMenu(children: items)
        }
    }
}
