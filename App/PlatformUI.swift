import SwiftUI

import UIKit
typealias PlatformImage = UIImage

/// What kind of device this app is running on, accounting for iOS apps running on Apple Silicon Macs.
enum DeviceKind {
    static var isMac: Bool {
        ProcessInfo.processInfo.isiOSAppOnMac
    }

    static var isPad: Bool {
        !isMac && UIDevice.current.userInterfaceIdiom == .pad
    }

    static var name: String {
        isMac ? "Mac" : isPad ? "iPad" : "iPhone"
    }

    static var icon: String {
        isMac ? "laptopcomputer" : isPad ? "ipad" : "iphone"
    }
}

/// A size the system's text styles do not have: [points] at the usual text size, growing and shrinking with the person's
/// text size as the system style nearest to it does. `.font(.system(size:))` stays as it is whatever they chose.
private struct ScaledFont: ViewModifier {
    @ScaledMetric private var points: CGFloat
    private let weight: Font.Weight?
    private let design: Font.Design?

    init(points: CGFloat, weight: Font.Weight?, design: Font.Design?) {
        let near: Font.TextStyle = switch points {
        case ..<11.75: .caption2
        case ..<12.75: .caption
        case ..<14: .footnote
        case ..<15.5: .subheadline
        case ..<16.5: .callout
        case ..<18.5: .body
        case ..<21: .title3
        case ..<25: .title2
        case ..<31: .title
        default: .largeTitle
        }
        _points = ScaledMetric(wrappedValue: points, relativeTo: near)
        self.weight = weight
        self.design = design
    }

    func body(content: Content) -> some View { content.font(.system(size: points, weight: weight, design: design)) }
}

extension View {
    func scaledFont(_ points: CGFloat, weight: Font.Weight? = nil, design: Font.Design? = nil) -> some View {
        modifier(ScaledFont(points: points, weight: weight, design: design))
    }
}

extension Image {
    init(platformImage: PlatformImage) {
        self.init(uiImage: platformImage)
    }
}

enum PlatformPasteboard {
    /// Whether there is text to paste, without reading it (reading shows the paste prompt).
    static var hasText: Bool {
        UIPasteboard.general.hasStrings
    }

    static var text: String? {
        UIPasteboard.general.string
    }

    static func copy(_ text: String) {
        UIPasteboard.general.string = text
    }

    static func copy(_ url: URL) {
        UIPasteboard.general.url = url
    }
}

@MainActor enum ActionNotice {
    private static weak var current: UIButton?

    static func show(_ message: String) {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow else { return }
        current?.removeFromSuperview()
        var style = UIButton.Configuration.tinted()
        style.title = message
        style.baseBackgroundColor = UIColor(ChatColors.tile)
        style.baseForegroundColor = .label
        style.background.backgroundColor = UIColor(ChatColors.tile)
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

private struct ConfirmFormExit: ViewModifier {
    let dirty: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = false

    func body(content: Content) -> some View {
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
    }
}

extension View {
    func confirmFormExit(when dirty: Bool) -> some View { modifier(ConfirmFormExit(dirty: dirty)) }

    @ViewBuilder func formKeyboard() -> some View {
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
            }
        }
    }

    @ViewBuilder func inlineNavigationTitle() -> some View {
        navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder func desktopSheet(width: CGFloat, height: CGFloat) -> some View {
        self
    }

    @ViewBuilder func numericKeyboard() -> some View {
        keyboardType(.numberPad)
    }

    @ViewBuilder func urlKeyboard() -> some View {
        textInputAutocapitalization(.never).keyboardType(.URL)
    }

    @ViewBuilder func noAutomaticCapitalization() -> some View {
        textInputAutocapitalization(.never)
    }

    @ViewBuilder func groupedList() -> some View {
        listStyle(.insetGrouped)
    }
}

extension ToolbarItemPlacement {
    static var screenLeading: Self {
        .topBarLeading
    }

    static var screenTrailing: Self {
        .topBarTrailing
    }
}
