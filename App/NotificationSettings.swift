import SwiftUI
import UserNotifications

/// What 设置 › 权限 › 通知 lets through. Whoever sends one of these asks here first; the rest go by `allowed` alone.
enum NotificationChoice: String {
    static let enabledKey = "notifyEnabled"
    case done = "notifyDone", failed = "notifyFailed", approval = "notifyApproval", question = "notifyQuestion", bot = "notifyBot"

    /// 允许通知.
    static var allowed: Bool { on(enabledKey) }
    var allowed: Bool { Self.allowed && Self.on(rawValue) }

    /// On until the person turns it off.
    private static func on(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool != false }

    /// A card of the engine's outbox, by its kind.
    static func ofResult(_ kind: String?) -> Self { kind == "failed" ? .failed : .done }

    /// Whether the last reply broke off (出错或被停下) rather than ended. What the person stopped themself is over.
    static func failed(in messages: [Message]) -> Bool {
        messages.last { $0.tool == nil }?.notice.map { ["error", "max-tokens", "blocked", "interrupted"].contains($0.kind) } ?? false
    }
}

/// The master switch, one switch per event kind, and access to system notification settings.
struct NotificationSettingsPage: View {
    @AppStorage(NotificationChoice.enabledKey) private var enabled = true
    @AppStorage(NotificationChoice.done.rawValue) private var done = true
    @AppStorage(NotificationChoice.failed.rawValue) private var failed = true
    @AppStorage(NotificationChoice.approval.rawValue) private var approval = true
    @AppStorage(NotificationChoice.question.rawValue) private var question = true
    @AppStorage(NotificationChoice.bot.rawValue) private var bot = true
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var status: UNAuthorizationStatus?

    var body: some View {
        List {
            if enabled, status == .denied {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("系统通知已关闭", systemImage: "bell.slash").font(.subheadline.weight(.semibold))
                        Text("App 在后台时收不到任何提醒").font(.caption)
                        Button { openSystemSettings() } label: { Label("去开启", systemImage: "chevron.right").labelStyle(.titleOnly) }
                            .font(.subheadline.weight(.medium))
                    }.foregroundStyle(SettingsStyle.warning).padding(.vertical, 4)
                }.listRowBackground(SettingsStyle.warning.opacity(0.12))
            }
            Section {
                SettingsToggleRow(title: String(localized: "允许通知"), isOn: Binding(get: { enabled && !canAsk }, set: { turn($0) }))
                    .accessibilityIdentifier("notifyEnabled")
            }.listRowBackground(ChatColors.chip)
            Section {
                SettingsToggleRow(title: String(localized: "一轮完成"), isOn: $done)
                SettingsToggleRow(title: String(localized: "出错或被停下"), isOn: $failed)
                SettingsToggleRow(title: String(localized: "等你确认"), isOn: $approval)
                SettingsToggleRow(title: String(localized: "向你提问"), isOn: $question)
                SettingsToggleRow(title: String(localized: "AI 团队消息"), isOn: $bot)
            } header: { Text("提醒") }
                .disabled(!enabled || canAsk).listRowBackground(ChatColors.chip)
            Section {
                Button { openSystemSettings() } label: {
                    SettingsRowLabel(title: String(localized: "声音、横幅与锁屏"))
                }.accessibilityIdentifier("notifySystem")
            } header: { Text("系统设置") }
                .listRowBackground(ChatColors.chip)
        }
        .settingsPage(String(localized: "通知"))
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await refresh(ask: false)
        }
    }

    private var canAsk: Bool { status == .notDetermined || status == .provisional }

    private func turn(_ on: Bool) {
        enabled = on
        Task {
            if on { await refresh(ask: true) }
            NotificationCenter.default.post(name: NotificationOffer.authorizationChanged, object: nil)
        }
    }

    private func refresh(ask: Bool) async {
        let center = UNUserNotificationCenter.current()
        var current = await center.notificationSettings().authorizationStatus
        let canAsk = current == .notDetermined || current == .provisional
        if ask, enabled, canAsk {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            current = await center.notificationSettings().authorizationStatus
        }
        status = current
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
    }
}
