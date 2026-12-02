import SwiftUI
import UIKit

extension VerticalAlignment {
    private enum ComposerFirstLine: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat { dimensions[VerticalAlignment.center] }
    }

    static let composerFirstLine = VerticalAlignment(ComposerFirstLine.self)
}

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

    func alignedToFirstLine() -> some View {
        let center = Self.textInsets.top + font.lineHeight / 2
        return alignmentGuide(.composerFirstLine) { _ in center }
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
    }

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
            editing = true
            placeholder.isHidden = !textView.text.isEmpty
            parent.composing = true
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            editing = false
            placeholder.isHidden = !textView.text.isEmpty
            parent.composing = false
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !applyingDraft else { return }
            placeholder.isHidden = !textView.text.isEmpty
            lastDraft = textView.text
            if parent.text != lastDraft { parent.text = lastDraft }
            measured = nil
            textView.invalidateIntrinsicContentSize()
            reportCaret(textView)
        }

        func textViewDidChangeSelection(_ textView: UITextView) { reportCaret(textView) }

        /// Never while the keyboard is composing (pinyin): the marked letters are not the query yet.
        /// Always after this run-loop turn: a caret moved by an update must not publish inside it.
        private func reportCaret(_ textView: UITextView) {
            guard let report = parent.onCaret, textView.markedTextRange == nil else { return }
            let text = textView.text ?? "", caret = textView.selectedRange.length == 0 ? textView.selectedRange.location : -1
            DispatchQueue.main.async { report(text, caret) }
        }
    }
}
