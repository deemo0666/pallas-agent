import SwiftUI
import UserNotifications

/// 关键步骤先问我: opening an app, and sending, deleting or paying, wait for the person's answer.
/// The first open of a turn happens with Pallas Agent in front and asks there; later steps ask by notification or
/// the Live Activity. Coming back to Pallas Agent while one waits asks it again inside, and the turn waits for that answer.
@MainActor
final class PhoneConfirmation: ObservableObject {
    static let shared = PhoneConfirmation()

    static let category = "phone-confirm"
    private static let allowAction = "allow"
    private static let tokenKey = "phoneConfirm"
    private static let limit: Duration = .seconds(120)
    /// A second banner goes out this long after the first, for a person who missed it.
    private static let remindAfter: TimeInterval = 90
    /// The island opens for the question and folds up again after about six seconds. It does not always: once a turn had given
    /// the phone back and taken it again, iOS 18 showed none of 7 questions (iPhone 15, 2026-12-26), and iOS does not say so.
    /// Whoever has not answered by then gets the banner too.
    private static let bannerAfter: TimeInterval = 7

    enum Outcome { case allowed, denied, timedOut, unavailable }

    struct Question: Identifiable {
        let id: UUID
        let step: String
        /// 「这一轮都允许」 is offered next to 允许.
        var all = false
        /// Times its alert did not come up.
        var tries = 0
    }

    private struct Pending {
        let owner: UUID
        let reply: AsyncStream<(outcome: Outcome, all: Bool)>.Continuation
        var hasBanners = false
        /// The question's text and whether it offers 「这一轮都允许」, to ask again inside Pallas Agent.
        var step = ""
        var offerAll = false
        var asked = Date.now
    }

    /// The question shown inside Pallas Agent.
    @Published private(set) var question: Question?
    private var waiting: [UUID: Pending] = [:] {
        didSet { if oldValue.keys != waiting.keys { NotificationCenter.default.post(name: Self.changed, object: nil) } }
    }
    /// Posted when a question starts waiting and when one is answered.
    static let changed = Notification.Name("PhoneConfirmationChanged")
    /// A step waits for the person's answer on this device.
    var isAsking: Bool { !waiting.isEmpty }
    /// The questions that wait, the oldest first: a room shows them on the person's other devices.
    var asked: [Question] {
        waiting.sorted { $0.value.asked < $1.value.asked }.map { Question(id: $0.key, step: $0.value.step, all: $0.value.offerAll) }
    }
    func isWaiting(_ owner: UUID) -> Bool { waiting.values.contains { $0.owner == owner } }
    func hasQuestion(_ token: UUID) -> Bool { waiting[token] != nil }
    private var pendingQuestions: [Question] = []
    private var promptWindow: UIWindow?
    private weak var previousWindow: UIWindow?
    private var closingPrompt = false
    private let bannerCleanup = DispatchQueue(label: "Pallas.confirmation.bannerCleanup", qos: .utility)

    private var foregroundObservers: [NSObjectProtocol] = []

    /// A question asked while the person was in another app (by banner or the Live Activity) is asked
    /// again inside Pallas Agent when they come back to it, so it does not sit unseen until it times out.
    private func watchForeground() {
        guard foregroundObservers.isEmpty else { return }
        foregroundObservers = [UIApplication.didBecomeActiveNotification, UIScene.didActivateNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { PhoneConfirmation.shared.askAgainInside() }
            }
        }
    }

    /// What became of a question, in ui.log; never its words.
    private static func trace(_ token: UUID, _ what: String) {
        UITrace.note("confirm \(token.uuidString.prefix(4)) \(what)")
    }

    private func askAgainInside() {
        for (token, entry) in waiting where question?.id != token
            && !pendingQuestions.contains(where: { $0.id == token }) {
            pendingQuestions.append(Question(id: token, step: entry.step, all: entry.offerAll))
            // Asked here now: the banner that was still to come would lie over it.
            let banner = Self.identifier(token)
            bannerCleanup.async { UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [banner]) }
        }
        showNextQuestion()
    }

    static func registerCategory() {
        // On the Lock Screen, 允许 needs the iPhone unlocked first.
        let allow = UNNotificationAction(identifier: allowAction, title: String(localized: "允许"), options: [.authenticationRequired])
        let deny = UNNotificationAction(identifier: "deny", title: String(localized: "不允许"), options: [.destructive])
        // One call sets every category the app has: the engine's approvals held for the person go with it.
        var categories = [UNNotificationCategory(identifier: category, actions: [allow, deny], intentIdentifiers: [], options: [.customDismissAction])]
        UNUserNotificationCenter.current().setNotificationCategories(Set(categories))
    }

    /// Whether banners can reach the person; asks iOS the first time.
    static func requestNotifications() async -> Bool {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .ephemeral: return true
        case .notDetermined, .provisional: return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        default: return false
        }
    }

    func ask(_ step: String, owner: UUID) async -> Outcome {
        await ask(step, owner: owner, offerAll: false).outcome
    }

    /// `offerAll`: the question inside Pallas Agent also offers 「这一轮都允许」, and `all` says it was picked.
    /// Banners and the Live Activity keep 允许 / 不允许, which allow this step only.
    func ask(_ step: String, owner: UUID, offerAll: Bool, persistentLowRisk: Bool = false) async -> (outcome: Outcome, all: Bool) {
        guard !Task.isCancelled else { return (.denied, false) }
        cancel(owner)
        let token = UUID()
        let (answers, reply) = AsyncStream<(outcome: Outcome, all: Bool)>.makeStream(bufferingPolicy: .bufferingOldest(1))
        waiting[token] = Pending(owner: owner, reply: reply, step: step, offerAll: offerAll)
        watchForeground()
        // A reply, cancellation or timeout can arrive while iOS is still scheduling the banner.
        let presentation = Task {
            guard !Task.isCancelled, waiting[token] != nil else { return }
            if !(await present(step, token: token, offerAll: offerAll)) {
                finish(token, with: .unavailable)
            }
        }
        let timeout = Task {
            do { try await Task.sleep(for: Self.limit) } catch { return }
            answer(token, allowed: nil)
        }
        defer {
            presentation.cancel()
            timeout.cancel()
            if waiting[token] != nil { answer(token, allowed: false) }
        }
        return await withTaskCancellationHandler {
            var iterator = answers.makeAsyncIterator()
            return await iterator.next() ?? (.denied, false)
        } onCancel: {
            Task { @MainActor in self.answer(token, allowed: false) }
        }
    }

    private func present(_ step: String, token: UUID, offerAll: Bool) async -> Bool {
        Self.trace(token, "asked, app \(UIApplication.shared.applicationState.rawValue)")
        if UIApplication.shared.applicationState == .active {
            pendingQuestions.append(Question(id: token, step: step, all: offerAll))
            showNextQuestion()
            return true
        }
        return await askOutside(step, token: token)
    }

    /// The Live Activity's buttons, else a notification. False when neither can carry the question.
    private func askOutside(_ step: String, token: UUID) async -> Bool {
        // 设置 › 通知 › 等你确认 off: no banner, so only the Live Activity can ask.
        let banners = NotificationChoice.approval.allowed
        if await TaskActivity.shared.ask(step, token: token) {
            Self.trace(token, "on the Live Activity, " + (banners ? "a banner to follow" : "banners off"))
            guard banners else { return true }
            if waiting[token] != nil { try? await post(Self.banner(step, token: token, after: Self.bannerAfter), for: token) }
            if waiting[token] != nil { await remind(step, token: token) }
            return true
        }
        guard banners, waiting[token] != nil else { return false }
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard waiting[token] != nil, status == .authorized || status == .ephemeral else { return false }
        do { try await post(Self.banner(step, token: token), for: token) }
        catch { return false }
        if waiting[token] != nil { await remind(step, token: token) }
        return true
    }

    /// The question as a notification. How to answer stands above the step: the step can be long, and a banner cuts off the end.
    private static func banner(_ step: String, token: UUID, after: TimeInterval? = nil) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "要继续这一步吗？")
        content.subtitle = String(localized: "长按这条通知来回答。")
        content.body = step
        content.categoryIdentifier = category
        content.sound = .default
        content.userInfo = [tokenKey: token.uuidString]
        content.interruptionLevel = .timeSensitive
        return UNNotificationRequest(identifier: identifier(token), content: content,
                                     trigger: after.map { UNTimeIntervalNotificationTrigger(timeInterval: $0, repeats: false) })
    }

    private func showNextQuestion() {
        guard !closingPrompt, question == nil, !pendingQuestions.isEmpty else { return }
        let next = pendingQuestions.removeFirst()
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }) else {
            let state = UIApplication.shared.applicationState
            Self.trace(next.id, "no active scene, app \(state.rawValue)")
            // Coming to the front or covered for a moment: it shows once the scene is active (`watchForeground`).
            if state != .background { pendingQuestions.insert(next, at: 0) }
            // App moved to background while queued: fall back to Live Activity / notification instead of failing immediately.
            if state != .active {
                Task {
                    guard waiting[next.id] != nil, question?.id != next.id else { return }
                    if !(await askOutside(next.step, token: next.id)), UIApplication.shared.applicationState == .background {
                        finish(next.id, with: .unavailable)
                    }
                }
            }
            return
        }
        previousWindow = scene.keyWindow
        previousWindow?.endEditing(true)
        let window = UIWindow(windowScene: scene)
        let presenter = UIViewController()
        presenter.view.backgroundColor = .clear
        window.backgroundColor = .clear
        window.windowLevel = .alert + 1
        window.rootViewController = presenter
        promptWindow = window
        window.makeKeyAndVisible()
        question = next
        let alert = UIAlertController(title: String(localized: "要继续这一步吗？"), message: next.step + "\n" + Self.waitNote, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "不允许"), style: .cancel) { _ in self.answer(next.id, allowed: false) })
        alert.addAction(UIAlertAction(title: String(localized: "允许"), style: .default) { _ in self.answer(next.id, allowed: true) })
        if next.all {
            alert.addAction(UIAlertAction(title: String(localized: "这一轮都允许"), style: .default) { _ in self.answer(next.id, allowed: true, all: true) })
        }
        presenter.present(alert, animated: true)
        Self.trace(next.id, "shown inside")
        ensureShown(next, alert, in: window)
    }

    /// UIKit can drop an alert presented while iOS's own question is still closing over the app: the clear window then
    /// covers everything, takes every touch and shows nothing. Not on screen shortly after, it is taken down and asked
    /// again; after a few times it goes to the Live Activity or a notification, and the app stays usable.
    private func ensureShown(_ asked: Question, _ alert: UIAlertController, in window: UIWindow) {
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            // Still coming in: iOS holds touches back until it has, so give it a moment more, not forever.
            if alert.isBeingPresented { try? await Task.sleep(for: .seconds(1)) }
            guard question?.id == asked.id, promptWindow === window, !closingPrompt else { return }
            if window.rootViewController?.presentedViewController === alert, alert.viewIfLoaded?.window != nil, !alert.isBeingPresented { return }
            Self.trace(asked.id, "not on screen (\(asked.tries))")
            if asked.tries < 4 {
                var again = asked
                again.tries += 1
                pendingQuestions.insert(again, at: 0)
                closePrompt()
            } else {
                closePrompt()
                if waiting[asked.id] != nil, !(await askOutside(asked.step, token: asked.id)) { finish(asked.id, with: .unavailable) }
            }
        }
    }

    private func closePrompt() {
        question = nil
        guard let window = promptWindow, !closingPrompt else { return }
        closingPrompt = true
        guard let alert = window.rootViewController?.presentedViewController else { return closed(window) }
        if let transition = alert.transitionCoordinator, alert.isBeingDismissed {
            transition.animate(alongsideTransition: nil) { _ in self.closed(window) }
        } else if let transition = alert.transitionCoordinator, alert.isBeingPresented {
            // UIKit drops a dismiss asked for while the alert is still coming in, and never calls its completion.
            transition.animate(alongsideTransition: nil) { _ in alert.dismiss(animated: true) { self.closed(window) } }
        } else {
            alert.dismiss(animated: true) { self.closed(window) }
        }
        // Whatever UIKit made of the dismiss, the clear window over the app must not stay and take every touch.
        Task {
            try? await Task.sleep(for: .seconds(2))
            closed(window)
        }
    }

    /// Once: the prompt's window is gone and the next question may show.
    private func closed(_ window: UIWindow) {
        guard closingPrompt, promptWindow === window else { return }
        let wasKey = window.isKeyWindow
        window.isHidden = true
        if wasKey { previousWindow?.makeKey() }
        previousWindow = nil; promptWindow = nil; closingPrompt = false
        showNextQuestion()
    }

    /// The banner that says the wait is about to end, `remindAfter` from now.
    private func remind(_ step: String, token: UUID) async {
        let reminder = UNMutableNotificationContent()
        reminder.title = String(localized: "还在等你回答")
        reminder.subtitle = String(localized: "30 秒后就不再等了，这一步不会执行。")
        reminder.body = step
        reminder.categoryIdentifier = Self.category
        reminder.sound = .default
        reminder.userInfo = [Self.tokenKey: token.uuidString]
        reminder.interruptionLevel = .timeSensitive
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: Self.remindAfter, repeats: false)
        try? await post(UNNotificationRequest(identifier: Self.reminderIdentifier(token), content: reminder, trigger: trigger), for: token)
    }

    private func post(_ request: UNNotificationRequest, for token: UUID) async throws {
        guard waiting[token] != nil else { throw CancellationError() }
        try await UNUserNotificationCenter.current().add(request)
        if waiting[token] != nil { waiting[token]?.hasBanners = true }
        else { removeBanners(token) }
    }

    /// `allowed` nil: nobody answered in time. `all`: 「这一轮都允许」.
    func answer(_ token: UUID, allowed: Bool?, all: Bool = false) {
        finish(token, with: allowed.map { $0 ? .allowed : .denied } ?? .timedOut, all: all)
    }

    private func finish(_ token: UUID, with outcome: Outcome, all: Bool = false) {
        guard let entry = waiting.removeValue(forKey: token) else { return }
        pendingQuestions.removeAll { $0.id == token }
        if question?.id == token { closePrompt() }
        TaskActivity.shared.answered(token)
        entry.reply.yield((outcome, all && outcome == .allowed))
        entry.reply.finish()
        if entry.hasBanners { removeBanners(token) }
        showNextQuestion()
    }

    private func removeBanners(_ token: UUID) {
        let banners = [Self.identifier(token), Self.reminderIdentifier(token)]
        // These calls can wait synchronously for the iOS notification service.
        bannerCleanup.async {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: banners)
            center.removeDeliveredNotifications(withIdentifiers: banners)
        }
    }

    /// The turn lost the phone while it waited: the step is not allowed.
    func cancel(_ owner: UUID) {
        for (token, entry) in waiting where entry.owner == owner { answer(token, allowed: false) }
    }

    /// A notification's buttons. Tapping the banner itself opens Pallas Agent, where the question is asked again
    /// (`askAgainInside`): that answers nothing.
    func respond(token raw: String?, action: String) {
        guard let raw else { return }
        // Swiping away a reminder banner should not silently deny the pending Live Activity prompt.
        if action == UNNotificationDismissActionIdentifier || action == UNNotificationDefaultActionIdentifier { return }
        UITrace.note("phone step answered on the banner: \(action == Self.allowAction ? "allowed" : "not allowed")")
        respond(token: raw, allowed: action == Self.allowAction)
    }

    /// The Live Activity's buttons.
    func respond(token raw: String, allowed: Bool) {
        guard let token = UUID(uuidString: raw) else { return }
        if waiting[token] != nil {
            answer(token, allowed: allowed)
            return
        }
    }

    nonisolated static func token(in info: [AnyHashable: Any]) -> String? { info[tokenKey] as? String }

    private static func identifier(_ token: UUID) -> String { "phone-confirm-" + token.uuidString }
    private static func reminderIdentifier(_ token: UUID) -> String { identifier(token) + "-again" }

    /// How long a question waits, as the in-app question says it.
    static var waitNote: String { String(localized: "2 分钟内没有回答，这一步就不执行。") }

    /// True when iOS will not show the banner a key step asks with: the same test `ask` makes, so quiet
    /// (provisional) delivery and a never-answered prompt count too, and the person hears it before a task, not in the middle.
    static func cannotAsk() async -> Bool {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return status != .authorized && status != .ephemeral
    }

    // MARK: - App names

    /// Names of apps people know, by bundle identifier in lower case. iOS gives an app no way to look up another app's name.
    nonisolated private static func knownApp(_ id: String) -> String? {
        switch id {
        case "com.apple.mobilenotes": String(localized: "备忘录")
        case "com.apple.preferences": String(localized: "设置")
        case "com.apple.calculator": String(localized: "计算器")
        case "com.apple.mobilesafari": String(localized: "Safari")
        case "com.apple.mobilesms": String(localized: "信息")
        case "com.apple.mobilemail": String(localized: "邮件")
        case "com.apple.mobilecal": String(localized: "日历")
        case "com.apple.reminders": String(localized: "提醒事项")
        case "com.apple.camera": String(localized: "相机")
        case "com.apple.mobileslideshow": String(localized: "照片")
        case "com.apple.maps": String(localized: "地图")
        case "com.apple.mobiletimer": String(localized: "时钟")
        case "com.apple.weather": String(localized: "天气")
        case "com.apple.music": String(localized: "音乐")
        case "com.apple.appstore": String(localized: "App Store")
        case "com.apple.mobilephone": String(localized: "电话")
        case "com.apple.mobileaddressbook": String(localized: "通讯录")
        case "com.apple.documentsapp": String(localized: "文件")
        case "com.apple.shortcuts": String(localized: "快捷指令")
        case "com.apple.health": String(localized: "健康")
        case "com.apple.passbook": String(localized: "钱包")
        case "com.tencent.xin": String(localized: "微信")
        case "com.tencent.mqq": String(localized: "QQ")
        case "com.alipay.iphoneclient": String(localized: "支付宝")
        case "com.taobao.taobao4iphone": String(localized: "淘宝")
        case "com.ss.iphone.ugc.aweme": String(localized: "抖音")
        case "com.xingin.discover": String(localized: "小红书")
        case "com.sina.weibo": String(localized: "微博")
        case "com.meituan.imeituan": String(localized: "美团")
        case "com.360buy.jdmobile": String(localized: "京东")
        case "com.autonavi.amap": String(localized: "高德地图")
        case "com.xunmeng.pinduoduo": String(localized: "拼多多")
        case "com.laiwang.dingtalk": String(localized: "钉钉")
        default: nil
        }
    }

    /// What to call the app an `open` names: the name itself, a known app's name, or nil for an identifier nobody would recognise.
    nonisolated static func appName(_ app: String) -> String? {
        guard app.contains(".") else { return app }
        return knownApp(app.lowercased())
    }
}
