import SwiftUI

#if os(macOS)
import AppKit
typealias PlatformImage = NSImage
#else
import UIKit
typealias PlatformImage = UIImage
#endif

/// What kind of device this app is running on, accounting for iOS apps running on Apple Silicon Macs.
enum DeviceKind {
    static var isMac: Bool {
        #if os(macOS)
        true
        #else
        ProcessInfo.processInfo.isiOSAppOnMac
        #endif
    }

    static var isPad: Bool {
        #if os(iOS)
        !isMac && UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }

    static var name: String {
        isMac ? "Mac" : isPad ? "iPad" : "iPhone"
    }

    static var icon: String {
        isMac ? "laptopcomputer" : isPad ? "ipad" : "iphone"
    }
}

extension Image {
    init(platformImage: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: platformImage)
        #else
        self.init(uiImage: platformImage)
        #endif
    }
}

enum PlatformPasteboard {
    /// Whether there is text to paste, without reading it (reading shows the paste prompt).
    static var hasText: Bool {
        #if os(macOS)
        NSPasteboard.general.canReadObject(forClasses: [NSString.self], options: nil)
        #else
        UIPasteboard.general.hasStrings
        #endif
    }

    static var text: String? {
        #if os(macOS)
        NSPasteboard.general.string(forType: .string)
        #else
        UIPasteboard.general.string
        #endif
    }

    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    static func copy(_ url: URL) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([url as NSURL])
        #else
        UIPasteboard.general.url = url
        #endif
    }
}

#if os(iOS)
@MainActor enum ActionNotice {
    private static weak var current: UIButton?

    static func show(_ message: String) {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow else { return }
        current?.removeFromSuperview()
        var style = UIButton.Configuration.tinted()
        style.title = message
        style.baseBackgroundColor = .secondarySystemBackground
        style.baseForegroundColor = .label
        style.background.backgroundColor = .secondarySystemBackground
        style.cornerStyle = .capsule
        let notice = UIButton(configuration: style)
        notice.isUserInteractionEnabled = false
        notice.isAccessibilityElement = false
        notice.translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(notice)
        current = notice
        NSLayoutConstraint.activate([
            notice.centerXAnchor.constraint(equalTo: window.centerXAnchor),
            notice.bottomAnchor.constraint(equalTo: window.keyboardLayoutGuide.topAnchor, constant: -12),
            notice.widthAnchor.constraint(lessThanOrEqualTo: window.safeAreaLayoutGuide.widthAnchor, constant: -24)
        ])
        UIAccessibility.post(notification: .announcement, argument: message)
        UIView.animate(withDuration: 0.2, delay: 1.5, options: [.allowUserInteraction]) {
            notice.alpha = 0
        } completion: { _ in notice.removeFromSuperview() }
    }
}
#endif

#if os(macOS)
@MainActor
enum MacFileExport {
    static func save(_ source: URL) async throws -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = source.lastPathComponent
        guard await panel.begin() == .OK, let destination = panel.url else { return nil }
        try await Task.detached {
            try Data(contentsOf: source, options: .mappedIfSafe).write(to: destination, options: .atomic)
        }.value
        return destination
    }
}
#endif

private struct ConfirmFormExit: ViewModifier {
    let dirty: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = false

    func body(content: Content) -> some View {
        #if os(iOS)
        content.navigationBarBackButtonHidden(dirty)
            .interactiveDismissDisabled(dirty)
            .toolbar {
                if dirty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { confirming = true } label: { Label("返回", systemImage: "chevron.backward") }
                    }
                }
            }
            .confirmationDialog("放弃更改？", isPresented: $confirming, titleVisibility: .visible) {
                Button("放弃更改", role: .destructive) { dismiss() }
                Button("取消", role: .cancel) {}
            }
        #else
        content
        #endif
    }
}

extension View {
    func confirmFormExit(when dirty: Bool) -> some View { modifier(ConfirmFormExit(dirty: dirty)) }

    @ViewBuilder func formKeyboard() -> some View {
        #if os(iOS)
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
            }
        }
        #else
        self
        #endif
    }

    @ViewBuilder func inlineNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    @ViewBuilder func desktopSheet(width: CGFloat, height: CGFloat) -> some View {
        #if os(macOS)
        frame(minWidth: width, minHeight: height)
        #else
        self
        #endif
    }

    @ViewBuilder func numericKeyboard() -> some View {
        #if os(iOS)
        keyboardType(.numberPad)
        #else
        self
        #endif
    }

    @ViewBuilder func decimalKeyboard() -> some View {
        #if os(iOS)
        keyboardType(.decimalPad)
        #else
        self
        #endif
    }

    @ViewBuilder func urlKeyboard() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never).keyboardType(.URL)
        #else
        self
        #endif
    }

    @ViewBuilder func noAutomaticCapitalization() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never)
        #else
        self
        #endif
    }

    @ViewBuilder func groupedList() -> some View {
        #if os(iOS)
        listStyle(.insetGrouped)
        #else
        listStyle(.inset)
        #endif
    }
}

extension ToolbarItemPlacement {
    static var screenLeading: Self {
        #if os(iOS)
        .topBarLeading
        #else
        .cancellationAction
        #endif
    }

    static var screenTrailing: Self {
        #if os(iOS)
        .topBarTrailing
        #else
        .primaryAction
        #endif
    }
}
