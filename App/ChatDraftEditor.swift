import SwiftUI
import UIKit

/// Keep one UITextView (including its selection and IME marked range) as the draft changes.
struct ChatDraftEditor: UIViewRepresentable {
    private static let textInsets = UIEdgeInsets(top: 9, left: 8, bottom: 9, right: 8)
    @Binding var text: String
    @Binding var composing: Bool
    @Environment(\.isEnabled) private var enabled
    @AppStorage("hardwareEnterSends") private var enterSends = false
    let identifier: String
    var revision = 0
    var font = UIFont.preferredFont(forTextStyle: .body)
    /// Changes with the conversation's state (正在同步对话 …).
    var placeholder = String(localized: "给 Pallas 发消息…")
    /// Lets the `/` and `@` palette edit the text at the caret.
    var handle: DraftEditorHandle? = nil
    /// The text and caret (UTF-16) after each edit or caret move, delivered after the current update.
    var onCaret: ((String, Int) -> Void)? = nil
    var onPasteImages: (([NSItemProvider]) -> Void)? = nil
    var onSend: (() -> Void)? = nil
    /// On a single-step backspace (nothing selected, no IME composition), returns a wider UTF-16 range to delete as one
    /// unit (such as an `@name ` mention), or nil for normal single-character deletion.
    var onDeleteUnit: ((String, NSRange) -> NSRange?)? = nil
    /// Dictating into the field: how much of the text's end is the recognizer's guess. Nil when not dictating.
    var dictationTail: Int? = nil

    private final class PastingTextView: UITextView {
        var pasteImages: (([NSItemProvider]) -> Void)?
        var enterSends = false
        var sendAction: (() -> Void)?
        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)), isEditable, pasteImages != nil, UIPasteboard.general.hasImages { return true }
            return super.canPerformAction(action, withSender: sender)
        }
        override func paste(_ sender: Any?) {
            if let pasteImages, UIPasteboard.general.hasImages, !UIPasteboard.general.hasStrings {
                pasteImages(UIPasteboard.general.itemProviders)
            } else { super.paste(sender) }
        }
        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if enterSends, isEditable, markedTextRange == nil, let sendAction,
               presses.count == 1, let key = presses.first?.key,
               key.keyCode == .keyboardReturnOrEnter,
               key.modifierFlags.intersection([.shift, .alternate, .control, .command]).isEmpty {
                sendAction()
                return
            }
            super.pressesBegan(presses, with: event)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let editor = PastingTextView()
        editor.backgroundColor = .clear
        editor.font = font
        editor.adjustsFontForContentSizeCategory = true
        editor.textContainer.lineFragmentPadding = 0
        editor.textContainerInset = Self.textInsets
        editor.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        editor.accessibilityIdentifier = identifier
        editor.accessibilityLabel = placeholder
        editor.delegate = context.coordinator
        let placeholder = context.coordinator.placeholder
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        placeholder.text = editor.accessibilityLabel
        placeholder.font = editor.font
        placeholder.adjustsFontForContentSizeCategory = true
        placeholder.textColor = .placeholderText
        placeholder.textAlignment = .natural
        placeholder.lineBreakMode = .byTruncatingTail
        placeholder.isAccessibilityElement = false
        editor.addSubview(placeholder)
        handle?.view = editor
        handle?.changed = { [weak coordinator = context.coordinator] view in coordinator?.textViewDidChange(view) }
        NSLayoutConstraint.activate([
            placeholder.leadingAnchor.constraint(equalTo: editor.frameLayoutGuide.leadingAnchor, constant: Self.textInsets.left),
            placeholder.topAnchor.constraint(equalTo: editor.frameLayoutGuide.topAnchor, constant: Self.textInsets.top),
            placeholder.trailingAnchor.constraint(equalTo: editor.frameLayoutGuide.trailingAnchor, constant: -Self.textInsets.right)
        ])
        return editor
    }

    func updateUIView(_ editor: UITextView, context: Context) {
        editor.isEditable = enabled
        if let pasting = editor as? PastingTextView {
            pasting.pasteImages = onPasteImages
            pasting.enterSends = enterSends
            pasting.sendAction = onSend
        }
        let coordinator = context.coordinator
        coordinator.parent = self
        if editor.font != font { editor.font = font; coordinator.placeholder.font = font; coordinator.measured = nil }
        // Ordinary draft updates must never toggle the keyboard. A real focus change waits until
        // this update is over: becoming or resigning first responder inside it makes UIKit ask
        // SwiftUI's focus bridge about the very graph being updated — an AttributeGraph cycle that
        // hung the app until the watchdog killed it (sending a message folds the keyboard this way).
        if composing != coordinator.editing { coordinator.syncFocus(editor) }
        // The keyboard can own provisional text before reporting a marked range or
        // calling didChange. An unrelated render must not write the old draft back.
        let replacement = coordinator.revision != revision || text != coordinator.lastDraft
        if replacement {
            let value = text
            coordinator.revision = revision
            coordinator.applyingDraft = true
            if editor.markedTextRange != nil { editor.unmarkText() }
            if editor.text != value { editor.text = value; coordinator.measured = nil }
            coordinator.lastDraft = value
            coordinator.applyingDraft = false
        }
        if coordinator.placeholder.text != placeholder { coordinator.placeholder.text = placeholder; editor.accessibilityLabel = placeholder }
        coordinator.placeholder.isHidden = !editor.text.isEmpty
        coordinator.dictate(editor, tail: dictationTail, replaced: replacement)
    }

    static func dismantleUIView(_ editor: UITextView, coordinator: Coordinator) { coordinator.stopInk() }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, let font = uiView.font else { return nil }
        let limit = ceil(font.lineHeight * 5) + Self.textInsets.top + Self.textInsets.bottom
        if let measured = context.coordinator.measured, measured.width == width { return measured }
        let height = uiView.sizeThatFits(CGSize(width: width, height: limit)).height
        let size = CGSize(width: width, height: max(40, min(height, limit)))
        context.coordinator.measured = size
        return size
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ChatDraftEditor
        var revision: Int
        var measured: CGSize?
        var applyingDraft = false
        var lastDraft = ""
        var editing = false
        let placeholder = UILabel()
        private var focusQueued = false
        init(_ parent: ChatDraftEditor) { self.parent = parent; revision = parent.revision }

        /// Moves the keyboard to match `composing` on the next turn of the run loop, once.
        /// If the editor cannot take focus, `composing` goes back to false instead of retrying.
        func syncFocus(_ editor: UITextView) {
            guard !focusQueued else { return }
            focusQueued = true
            DispatchQueue.main.async { [weak self, weak editor] in
                guard let self else { return }
                self.focusQueued = false
                guard let editor, editor.window != nil else { return }
                if self.parent.composing {
                    if !editor.isFirstResponder, !editor.becomeFirstResponder() { self.parent.composing = false }
                } else if editor.isFirstResponder {
                    editor.resignFirstResponder()
                }
            }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            noteKeyboard(textView)
            if keyboardWatch == nil {
                keyboardWatch = NotificationCenter.default.addObserver(forName: UITextInputMode.currentInputModeDidChangeNotification,
                                                                       object: nil, queue: .main) { [weak self, weak textView] _ in
                    MainActor.assumeIsolated { if let textView, self?.editing == true { self?.noteKeyboard(textView) } }
                }
            }
            editing = true
            placeholder.isHidden = !textView.text.isEmpty
            parent.composing = true
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            editing = false
            placeholder.isHidden = !textView.text.isEmpty
            parent.composing = false
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard !applyingDraft, text.isEmpty, textView.markedTextRange == nil, textView.selectedRange.length == 0,
                  range.length > 0, let expand = parent.onDeleteUnit else { return true }
            let current = textView.text ?? ""
            guard let full = expand(current, range),
                  full.location >= 0, full.length > range.length,
                  NSMaxRange(full) <= (current as NSString).length,
                  let start = textView.position(from: textView.beginningOfDocument, offset: full.location),
                  let end = textView.position(from: start, offset: full.length),
                  let span = textView.textRange(from: start, to: end) else { return true }
            applyingDraft = true
            textView.replace(span, withText: "")
            textView.selectedRange = NSRange(location: full.location, length: 0)
            applyingDraft = false
            textViewDidChange(textView)
            return false
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !applyingDraft else { return }
            // Typed into: the field is the person's again, in plain ink.
            if inking { finishInk(textView) }
            placeholder.isHidden = !textView.text.isEmpty
            lastDraft = textView.text
            if parent.text != lastDraft { parent.text = lastDraft }
            measured = nil
            textView.invalidateIntrinsicContentSize()
            reportCaret(textView)
        }

        func textViewDidChangeSelection(_ textView: UITextView) { reportCaret(textView) }

        // MARK: Keyboard language

        private var keyboardWatch: NSObjectProtocol?
        deinit { if let keyboardWatch { NotificationCenter.default.removeObserver(keyboardWatch) } }

        /// The keyboard up is the language dictation starts from (emoji and dictation keyboards say nothing).
        private func noteKeyboard(_ textView: UITextView) {
            guard let language = textView.textInputMode?.primaryLanguage, !["emoji", "dictation", "mul"].contains(language),
                  language.first?.isLetter == true else { return }
            VoiceRecorder.keyboardLanguage = language
        }

        // MARK: Dictation ink

        private var ink = DictationInk()
        private var inkText = ""
        private var inking = false
        private var guessTail = 0
        private var dictating = false
        /// Below this every unit is in plain ink already.
        private var styledFrom = 0
        private var inkLink: CADisplayLink?

        private final class InkTarget: NSObject {
            weak var owner: Coordinator?
            weak var editor: UITextView?
            init(_ owner: Coordinator, _ editor: UITextView) { self.owner = owner; self.editor = editor }
            @objc func step(_ link: CADisplayLink) {
                guard let owner, let editor else { link.invalidate(); return }
                owner.stepInk(editor)
            }
        }

        /// Words written by dictation come in as Telegram's do ([DictationInk]); the guess at the end stays dim.
        func dictate(_ editor: UITextView, tail: Int?, replaced: Bool) {
            dictating = tail != nil
            guard dictating || inking else { return }
            let text = editor.text ?? ""
            if !inking {
                inking = true
                ink = DictationInk(settled: text)
                inkText = text
                styledFrom = text.utf16.count
            }
            // Setting the text put all of it back in plain ink.
            if replaced { styledFrom = text.utf16.count }
            if text != inkText {
                ink.update(from: inkText, to: text, at: CACurrentMediaTime())
                inkText = text
            }
            guessTail = tail ?? 0
            stepInk(editor)
        }

        fileprivate func stepInk(_ editor: UITextView) {
            let now = CACurrentMediaTime()
            let storage = editor.textStorage
            let length = storage.length
            guard ink.births.count == length, editor.markedTextRange == nil else { finishInk(editor); return }
            let fresh = ink.fresh(at: now)
            if !fresh && !dictating { finishInk(editor); return }
            let plain = editor.textColor ?? .label, warm = editor.tintColor ?? plain
            let start = min(ink.firstFresh(at: now), max(0, length - guessTail))
            storage.beginEditing()
            if styledFrom < start { storage.addAttribute(.foregroundColor, value: plain, range: NSRange(location: styledFrom, length: start - styledFrom)) }
            for run in ink.runs(length: length, guessTail: guessTail, from: start) {
                let look = DictationInk.look(run.birth, at: now)
                let color = Self.mix(plain, warm, look.heat, traits: editor.traitCollection)
                    .withAlphaComponent(look.alpha * (run.guess ? DictationInk.guessAlpha : 1))
                storage.addAttribute(.foregroundColor, value: color, range: NSRange(location: run.range.lowerBound, length: run.range.count))
            }
            storage.endEditing()
            styledFrom = start
            editor.typingAttributes[.foregroundColor] = plain
            if fresh, inkLink == nil {
                let link = CADisplayLink(target: InkTarget(self, editor), selector: #selector(InkTarget.step(_:)))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
                link.add(to: .main, forMode: .common)
                inkLink = link
            } else if !fresh {
                inkLink?.invalidate(); inkLink = nil
            }
        }

        /// Plain ink everywhere; dictation's look is over.
        fileprivate func finishInk(_ editor: UITextView) {
            stopInk()
            inking = false
            let storage = editor.textStorage
            guard storage.length > 0, editor.markedTextRange == nil else { return }
            let plain = editor.textColor ?? .label
            storage.addAttribute(.foregroundColor, value: plain, range: NSRange(location: 0, length: storage.length))
            editor.typingAttributes[.foregroundColor] = plain
        }

        func stopInk() { inkLink?.invalidate(); inkLink = nil }

        private static func mix(_ a: UIColor, _ b: UIColor, _ t: CGFloat, traits: UITraitCollection) -> UIColor {
            var (r1, g1, b1, a1) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
            var (r2, g2, b2, a2) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
            a.resolvedColor(with: traits).getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
            b.resolvedColor(with: traits).getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
            return UIColor(red: r1 + (r2 - r1) * t, green: g1 + (g2 - g1) * t, blue: b1 + (b2 - b1) * t, alpha: a1 + (a2 - a1) * t)
        }

        /// Never while the keyboard is composing (pinyin): the marked letters are not the query yet.
        /// Always after this run-loop turn: a caret moved by an update must not publish inside it.
        private func reportCaret(_ textView: UITextView) {
            guard let report = parent.onCaret, textView.markedTextRange == nil else { return }
            let text = textView.text ?? "", caret = textView.selectedRange.length == 0 ? textView.selectedRange.location : -1
            DispatchQueue.main.async { report(text, caret) }
        }
    }
}
