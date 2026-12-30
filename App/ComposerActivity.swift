import SwiftUI

enum SendHow { case normal, steer, interrupt, queue }

/// The modes the host reports for the current session.
struct SessionModes: Equatable {
    var preset: String?
    var plan: Bool

    init(_ values: Object? = nil) {
        preset = (values?["permissions"] as? Object)?["currentValue"] as? String
        plan = (values?["plan"] as? Object)?["active"] as? Bool == true
    }

    /// 跳过权限.
    var skips: Bool { preset == "danger-full-access" }
    var risky: Bool { skips || preset == "auto" }
}

struct ComposerQueuedMessage: View {
    let text: String
    var starting = false
    var cancel: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "clock")
            Text(starting ? "排队中 · 准备好就发送" : "排队中 · 本轮结束后发送")
                .font(.caption.weight(.medium))
            Text(verbatim: text).font(.caption).foregroundStyle(ChatColors.muted).lineLimit(1)
            Spacer(minLength: 0)
            if let cancel {
                Button(action: cancel) { Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel("取消排队").accessibilityIdentifier("cancelQueuedMessage")
            }
        }.padding(.horizontal, 14).frame(minHeight: 44).chatCapsule()
            .accessibilityElement(children: .contain).accessibilityIdentifier("queuedMessage")
    }
}
