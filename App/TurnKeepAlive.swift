import BackgroundTasks
import UIKit
import UserNotifications

/// Keeps the on-phone engine running when the person leaves Pallas Agent mid-reply. iOS suspends an
/// app about 30 seconds after it leaves the screen, and the engine runs inside the app, so a turn
/// used to stop until the app came back (an hour, once). Leaving with a turn open asks iOS for a
/// continued-processing task, which shows the reply's progress in the system's own banner; if iOS
/// ends it anyway, a notification says the reply is paused. A reply that finishes in the background
/// says so too.
@MainActor
final class TurnKeepAlive {
    static let shared = TurnKeepAlive()

    /// Sessions with an open turn, as the engine reports them.
    private(set) var active = 0
    private var registered = false
    private var task: BGTask?
    private var submitted = false
    private var bridge = UIBackgroundTaskIdentifier.invalid
    private var heartbeat: Timer?
    private var leftAt: Date?
    private static let units: Int64 = 10_000
    /// Long turns are fine; a turn the engine never closed must not hold the phone forever.
    private static let limit: TimeInterval = 30 * 60
    nonisolated static let doneKind = "turn-done"
    private var identifier: String { (Bundle.main.bundleIdentifier ?? "dsh") + ".turn" }
    /// The newest reply's text, set by the shell that holds the conversation; its first sentence
    /// becomes the body of the "replied" notification.
    var replyPreview: (() -> String?)?
    /// What went wrong when the newest reply broke off, set with `replyPreview`; nil when it ended well.
    var replyFailure: (() -> String?)?
    /// The conversation on screen still shows its turn as going on, set with `replyPreview`: how it ended comes over another
    /// connection than the engine's count of turns, a moment later.
    var replyOpen: (() -> Bool)?
    /// The conversation on screen, set with `replyPreview`; tapping "办好了" opens it again.
    var replySession: (() -> String?)?
    private var leftSession: String?

    private init() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                TurnKeepAlive.shared.leaving()
                TurnKeepAlive.shared.leavingRemote()
            }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { TurnKeepAlive.shared.back() }
        }
    }

    /// At launch, before the app finishes launching, as BGTaskScheduler requires.
    func register() {
        guard #available(iOS 26, *), !registered else { return }
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated { TurnKeepAlive.shared.started(task) }
        }
    }

    func update(_ count: Int) {
        let was = active
        active = max(0, count)
        if active > 0, was == 0 { offerNotificationsIfLong() }
        guard active == 0, was > 0 else { return }
        if let leftAt {
            Log.engine.notice("reply keep-alive: turns ended \(Int(Date().timeIntervalSince(leftAt)), privacy: .public) s after leaving, continued task \(self.task != nil, privacy: .public)")
        }
        // A reply that was only Pallas's emoji reaction is nothing to be called back for.
        if UIApplication.shared.applicationState != .active, leftAt != nil, AnswerPieces.loneEmoji(replyPreview?() ?? "") == nil {
            // The Apple model's one line comes a moment after the turn ends; without it, the reply's first sentence.
            let ended = Date().addingTimeInterval(-1)
            var hold: UIBackgroundTaskIdentifier = .invalid
            hold = UIApplication.shared.beginBackgroundTask(withName: "Reply summary") {
                MainActor.assumeIsolated {
                    if hold != .invalid { UIApplication.shared.endBackgroundTask(hold); hold = .invalid }
                }
            }
            let session = leftSession
            let run = offScreen
            Task {
                defer { if hold != .invalid { UIApplication.shared.endBackgroundTask(hold); hold = .invalid } }
                for _ in 0..<20 where replyOpen?() == true { try? await Task.sleep(for: .milliseconds(100)) }
                let first = ReplyNotificationPreview.firstSentence(replyPreview?())
                // The shell's newest reply and the one line may be another conversation's: a task names itself.
                if run == nil, let failure = replyFailure?() {
                    notify(failure, id: "turn-done", session: session, as: .failed)
                } else if run == nil {
                    let line = AppleModel.available ? await AppleModelSummaries.shared.line(after: ended, wait: 2.5) : nil
                    notify(String(localized: "办好了"), body: line ?? first, id: "turn-done", session: session, as: .done)
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        end(success: true)
    }

    /// A reply on a paired computer. The phone holds no turn of its own for it, but for the half minute iOS still
    /// runs the app after the person leaves, the connection stays up: a reply that ends then says 办好了 like one here.
    func remoteReplying(_ replying: Bool) {
        let was = remoteOpen
        remoteOpen = replying
        guard was, !replying else { return }
        if UIApplication.shared.applicationState != .active, remoteBridge != .invalid {
            let first = ReplyNotificationPreview.firstSentence(replyPreview?())
            if let failure = replyFailure?() { notify(failure, id: "turn-done", session: remoteLeftSession, as: .failed) }
            else { notify(String(localized: "办好了"), body: first, id: "turn-done", session: remoteLeftSession, as: .done) }
        }
        endRemote()
    }

    private var remoteOpen = false
    private var remoteBridge = UIBackgroundTaskIdentifier.invalid
    private var remoteLeftSession: String?

    private func leavingRemote() {
        guard remoteOpen, remoteBridge == .invalid else { return }
        remoteLeftSession = replySession?()
        remoteBridge = UIApplication.shared.beginBackgroundTask(withName: "Remote reply") {
            MainActor.assumeIsolated { TurnKeepAlive.shared.endRemote() }
        }
    }

    private func endRemote() {
        if remoteBridge != .invalid { UIApplication.shared.endBackgroundTask(remoteBridge); remoteBridge = .invalid }
        remoteLeftSession = nil
    }

    /// A turn started off screen (Shortcuts' 「运行自动化任务」) gets the background time and the
    /// done / paused notifications of one the person left, but no continued task: iOS grants that only
    /// to an app in front (dasd: "not present in the list of 0 foregrounded applications", on a
    /// locked iPad, 2026-11-22).
    func holdOffScreen(_ run: OffScreenRun) {
        guard UIApplication.shared.applicationState != .active else { return }
        offScreen = run
        leaving(continued: false)
    }

    /// The task such a run is for: its notifications name the task and open its conversation, and a
    /// pause is kept for the task's run history.
    struct OffScreenRun {
        let task: String
        let title: String
        let session: String?
        let deliveredAt: Date?
    }
    private var offScreen: OffScreenRun?

    private func leaving(continued: Bool = true) {
        guard active > 0 else { return }
        Task { await NotificationOffer.shared.quietIfUnasked() }
        guard task == nil, !submitted, bridge == .invalid else { return }
        // So does pairing: its banner carries the pairing code, and one banner is enough.
        guard !LanServices.shared.advertising else { return }
        leftAt = Date()
        leftSession = offScreen?.session ?? replySession?()
        bridge = UIApplication.shared.beginBackgroundTask(withName: "Reply") { [weak self] in
            MainActor.assumeIsolated { self?.expired() }
        }
        guard continued, #available(iOS 26, *), registered else { return }
        let lines = banner
        shownBanner = lines
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: lines.0, subtitle: lines.1)
        request.strategy = .fail
        do { try BGTaskScheduler.shared.submit(request); submitted = true }
        catch { Log.engine.notice("reply keep-alive not submitted: \(error.localizedDescription, privacy: .public)") }
    }

    private func started(_ task: BGTask) {
        guard #available(iOS 26, *), let task = task as? BGContinuedProcessingTask, active > 0, submitted else {
            task.setTaskCompleted(success: false)
            return
        }
        self.task = task
        task.progress.totalUnitCount = Self.units
        task.progress.completedUnitCount = 1
        task.expirationHandler = { Task { @MainActor in TurnKeepAlive.shared.expired() } }
        // iOS marks a continued task that reports no progress for about 38 seconds as stalled.
        heartbeat?.invalidate()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            MainActor.assumeIsolated { TurnKeepAlive.shared.tick() }
        }
        if bridge != .invalid { UIApplication.shared.endBackgroundTask(bridge); bridge = .invalid }
        Log.engine.notice("reply keep-alive running")
    }

    private func tick() {
        guard #available(iOS 26, *), let task = task as? BGContinuedProcessingTask else { return }
        if let leftAt, Date().timeIntervalSince(leftAt) > Self.limit { expired(); return }
        task.progress.completedUnitCount = min(Self.units - 1, task.progress.completedUnitCount + 1)
        let lines = banner
        if shownBanner.map({ $0 != lines }) ?? true { shownBanner = lines; task.updateTitle(lines.0, subtitle: lines.1) }
    }

    private var shownBanner: (String, String)?

    /// What the banner says: the reply in general, or during phone-control setup the thing the person
    /// is doing outside Pallas (a VPN question, a step in Settings or Safari). Also the pairing task's once its job is over.
    var banner: (String, String) {
        return (String(localized: "Pallas Agent 正在回复"), String(localized: "回到 Pallas Agent 查看进度"))
    }

    private func expired() {
        guard leftAt != nil else { return }
        Log.engine.notice("reply keep-alive ended by iOS, turns open \(self.active, privacy: .public)")
        if active > 0, let run = offScreen {
            notify(run.title, body: String(localized: "还没做完，打开 Pallas Agent 接着做"), id: "turn-paused", session: leftSession, as: .failed)
            if let at = run.deliveredAt { PAKernel.notePaused(task: run.task, deliveredAt: at) }
        } else if active > 0 { notify(String(localized: "回复已暂停，打开 Pallas Agent 继续"), id: "turn-paused", as: .failed) }
        end(success: false)
    }

    private func back() {
        endRemote()
        guard leftAt != nil || task != nil || bridge != .invalid else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["turn-paused"])
        end(success: true)
    }

    private func end(success: Bool) {
        heartbeat?.invalidate(); heartbeat = nil
        if #available(iOS 26, *), let task = task as? BGContinuedProcessingTask {
            task.progress.completedUnitCount = Self.units
        }
        task?.setTaskCompleted(success: success)
        task = nil
        submitted = false
        leftAt = nil
        leftSession = nil
        offScreen = nil
        if bridge != .invalid { UIApplication.shared.endBackgroundTask(bridge); bridge = .invalid }
    }

    /// A reply still running a few seconds in, on screen, is the first good moment to offer
    /// notifications: the card asks, then iOS.
    private func offerNotificationsIfLong() {
        guard UIApplication.shared.applicationState == .active else { return }
        Task {
            try? await Task.sleep(for: .seconds(4))
            guard active > 0, UIApplication.shared.applicationState == .active else { return }
            await NotificationOffer.shared.offer()
        }
    }

    /// Only when the person allowed notifications, here and in iOS.
    private func notify(_ title: String, body: String? = nil, id: String, session: String? = nil, as choice: NotificationChoice) {
        guard choice.allowed else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            guard [.authorized, .provisional, .ephemeral].contains(await center.notificationSettings().authorizationStatus) else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            if let body { content.body = body }
            if let session {
                content.userInfo = ["kind": Self.doneKind, "session": session]
                content.sound = .default
            }
            try? await PAKernel.deliver(UNNotificationRequest(identifier: id, content: content, trigger: nil), combine: id == "turn-done")
        }
    }
}
