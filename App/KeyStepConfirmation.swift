import ActivityKit
import LocalAuthentication
import SwiftUI
import UserNotifications

/// 关键步骤先问我: opening an app, and sending, deleting or paying, wait for the person's answer.
/// The first open of a turn happens with Pallas Agent in front and asks there; later steps ask by notification,
/// because bringing Pallas Agent to the front stops the turn's control.
@MainActor
final class PhoneConfirmation: ObservableObject {
    static let shared = PhoneConfirmation()

    /// Whether a step asks is PermissionCenter's call. `faceID`: 付款和发送要刷脸 is on, so allowing a
    /// paying, sending, deleting or ordering step also needs Face ID (or the passcode).
    enum Mode: String { case ask, faceID }
    static var mode: Mode { PermissionSettings.ownerForSerious ? .faceID : .ask }

    /// The name of the `faceID` choice, after what this iPhone unlocks with.
    static var faceIDTitle: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .touchID: return String(localized: "付款和发送要按指纹")
        case .faceID: return String(localized: "付款和发送要刷脸")
        default: return String(localized: "付款和发送要输密码")
        }
    }

    static let category = "phone-confirm"
    private static let allowAction = "allow"
    private static let tokenKey = "phoneConfirm"
    private static let limit: Duration = .seconds(120)
    /// A second banner goes out this long after the first, for a person who missed it.
    private static let remindAfter: TimeInterval = 90

    enum Outcome { case allowed, denied, timedOut, unavailable }

    struct Question: Identifiable {
        let id: UUID
        let step: String
        /// Allowing needs the device owner: Face ID, else the passcode.
        let owner: Bool
        /// 「这一轮都允许」 is offered next to 允许.
        var all = false
    }

    private struct Pending {
        let owner: UUID
        let requiresOwner: Bool
        let reply: AsyncStream<(outcome: Outcome, all: Bool)>.Continuation
        var hasBanners = false
        /// The question's text and whether it offers 「这一轮都允许」, to ask again inside Pallas Agent.
        var step = ""
        var offerAll = false
    }

    /// The question shown inside Pallas Agent.
    @Published private(set) var question: Question?
    private var waiting: [UUID: Pending] = [:]
    func isWaiting(_ owner: UUID) -> Bool { waiting.values.contains { $0.owner == owner } }
    func hasQuestion(_ token: UUID) -> Bool { waiting[token] != nil }
    private var pendingQuestions: [Question] = []
    private var promptWindow: UIWindow?
    private weak var previousWindow: UIWindow?
    private var closingPrompt = false
    private let bannerCleanup = DispatchQueue(label: "Pallas.confirmation.bannerCleanup", qos: .utility)
    /// Face ID or passcode checks still on screen, by question.
    private var checking: [UUID: LAContext] = [:]

    private var foregroundObserver: NSObjectProtocol?

    /// A question asked while the person was in another app (by banner or the Live Activity) is asked
    /// again inside Pallas Agent when they come back to it, so it does not sit unseen until it times out.
    private func watchForeground() {
        guard foregroundObserver == nil else { return }
        foregroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                                    object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PhoneConfirmation.shared.askAgainInside() }
        }
    }

    private func askAgainInside() {
        for (token, entry) in waiting where question?.id != token && checking[token] == nil
            && !pendingQuestions.contains(where: { $0.id == token }) {
            pendingQuestions.append(Question(id: token, step: entry.step, owner: entry.requiresOwner, all: entry.offerAll && !entry.requiresOwner))
        }
        showNextQuestion()
    }

    static func registerCategory() {
        // On the Lock Screen, 允许 asks for Face ID or the passcode first.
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

    /// `serious`: the step pays, sends, deletes or orders; in the `faceID` mode allowing it in Pallas Agent needs the device owner.
    /// A notification cannot ask for Face ID while another app is in front; its 允许 needs the iPhone unlocked.
    func ask(_ step: String, owner: UUID, serious: Bool = false) async -> Outcome {
        await ask(step, owner: owner, serious: serious, offerAll: false).outcome
    }

    /// `offerAll`: the question inside Pallas Agent also offers 「这一轮都允许」, and `all` says it was picked.
    /// Banners and the Live Activity keep 允许 / 不允许, which allow this step only.
    func ask(_ step: String, owner: UUID, serious: Bool = false, offerAll: Bool, persistentLowRisk: Bool = false) async -> (outcome: Outcome, all: Bool) {
        guard !Task.isCancelled else { return (.denied, false) }
        cancel(owner)
        let token = UUID()
        let requiresOwner = serious && Self.mode == .faceID
        let (answers, reply) = AsyncStream<(outcome: Outcome, all: Bool)>.makeStream(bufferingPolicy: .bufferingOldest(1))
        waiting[token] = Pending(owner: owner, requiresOwner: requiresOwner, reply: reply, step: step, offerAll: offerAll)
        watchForeground()
        // A reply, cancellation or timeout can arrive while iOS is still scheduling the banner.
        let presentation = Task {
            guard !Task.isCancelled, waiting[token] != nil else { return }
            if !(await present(step, token: token, requiresOwner: requiresOwner, offerAll: offerAll)) {
                finish(token, with: .unavailable)
            }
        }
        let timeout = Task {
            do { try await Task.sleep(for: Self.limit) } catch { return }
            // Do not abort an in-progress Face ID / passcode prompt right at the 2-minute mark.
            guard checking[token] == nil else { return }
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

    private func present(_ step: String, token: UUID, requiresOwner: Bool, offerAll: Bool) async -> Bool {
        if UIApplication.shared.applicationState == .active {
            pendingQuestions.append(Question(id: token, step: step, owner: requiresOwner, all: offerAll && !requiresOwner))
            showNextQuestion()
            return true
        }
        if await TaskActivity.shared.ask(step, token: token, owner: requiresOwner) {
            if waiting[token] != nil { await remind(step, token: token, buttons: !requiresOwner) }
            return true
        }
        guard !requiresOwner, waiting[token] != nil else { return false }
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard waiting[token] != nil, status == .authorized || status == .ephemeral else { return false }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "要继续这一步吗？")
        content.body = step + "\n" + String(localized: "长按这条通知来回答。")
        content.categoryIdentifier = Self.category
        content.sound = .default
        content.userInfo = [Self.tokenKey: token.uuidString]
        content.interruptionLevel = .timeSensitive
        do { try await post(UNNotificationRequest(identifier: Self.identifier(token), content: content, trigger: nil), for: token) }
        catch { return false }
        if waiting[token] != nil { await remind(step, token: token) }
        return true
    }

    private func showNextQuestion() {
        guard !closingPrompt, question == nil, checking.isEmpty, !pendingQuestions.isEmpty else { return }
        let next = pendingQuestions.removeFirst()
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }) else {
            // App moved to background while queued: fall back to Live Activity / notification instead of failing immediately.
            Task {
                guard waiting[next.id] != nil else { return }
                if !(await present(next.step, token: next.id, requiresOwner: next.owner, offerAll: next.all)) {
                    finish(next.id, with: .unavailable)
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
        alert.addAction(UIAlertAction(title: String(localized: "允许"), style: .default) { _ in self.allow(next) })
        if next.all {
            alert.addAction(UIAlertAction(title: String(localized: "这一轮都允许"), style: .default) { _ in self.answer(next.id, allowed: true, all: true) })
        }
        presenter.present(alert, animated: true)
    }

    private func closePrompt() {
        question = nil
        guard let window = promptWindow, !closingPrompt else { return }
        closingPrompt = true
        let finish = {
            let wasKey = window.isKeyWindow
            window.isHidden = true
            if wasKey { self.previousWindow?.makeKey() }
            self.previousWindow = nil; self.promptWindow = nil; self.closingPrompt = false
            self.showNextQuestion()
        }
        if let alert = window.rootViewController?.presentedViewController {
            if let transition = alert.transitionCoordinator, alert.isBeingDismissed {
                transition.animate(alongsideTransition: nil) { _ in finish() }
            } else { alert.dismiss(animated: true, completion: finish) }
        } else { finish() }
    }

    /// The banner that says the wait is about to end, `remindAfter` from now.
    private func remind(_ step: String, token: UUID, buttons: Bool = true) async {
        let reminder = UNMutableNotificationContent()
        reminder.title = String(localized: "还在等你回答")
        reminder.body = step + "\n" + String(localized: "30 秒后就不再等了，这一步不会执行。")
        if buttons { reminder.categoryIdentifier = Self.category }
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
        // Timed out or cancelled while iOS was asking: take its sheet away.
        checking.removeValue(forKey: token)?.invalidate()
        entry.reply.yield((outcome, all && outcome == .allowed && !entry.requiresOwner))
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

    /// 允许 in Pallas Agent: a step that needs the device owner runs only after Face ID or the passcode.
    func allow(_ question: Question) {
        guard self.question?.id == question.id, waiting[question.id] != nil else { return }
        guard question.owner else { return answer(question.id, allowed: true) }
        // Hidden while iOS asks; a failed or cancelled check does not allow the step.
        let context = LAContext()
        checking[question.id] = context
        closePrompt()
        Task {
            let allowed = (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: question.step)) ?? false
            guard checking.removeValue(forKey: question.id) != nil else { return }
            answer(question.id, allowed: allowed)
        }
    }

    /// The turn lost the phone while it waited: the step is not allowed.
    func cancel(_ owner: UUID) {
        for (token, entry) in waiting where entry.owner == owner { answer(token, allowed: false) }
    }

    /// A notification's buttons. Tapping the banner opens Pallas Agent, which stops the turn anyway
    /// (phone control stops on `willEnterForeground`), so its question is already answered "no" by then.
    func respond(token raw: String?, action: String) {
        guard let raw else { return }
        // Swiping away a reminder banner should not silently deny the pending Live Activity prompt.
        if action == UNNotificationDismissActionIdentifier { return }
        respond(token: raw, allowed: action == Self.allowAction)
    }

    /// The Live Activity's buttons.
    func respond(token raw: String, allowed: Bool, authenticated: Bool = false) {
        guard let token = UUID(uuidString: raw) else { return }
        if let entry = waiting[token] {
            guard !allowed || !entry.requiresOwner || authenticated else { return }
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
        if status != .authorized && status != .ephemeral { return true }
        if mode == .faceID && !ActivityAuthorizationInfo().areActivitiesEnabled { return true }
        return false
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
