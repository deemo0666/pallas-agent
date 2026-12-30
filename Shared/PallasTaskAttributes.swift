import Foundation
import notify
import WidgetKit
import ActivityKit

/// Pallas Agent's Live Activity for a phone-control turn. Compiled into the app and into PallasWidgets.
struct PallasTaskAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// What the turn is doing now.
        var step: String
        /// 0...1. A turn has no known length, so this creeps forward with each command.
        var progress: Double
        /// The key step waiting for the person's answer, and the `PhoneConfirmation` token that answers it.
        var asking: String?
        var token: String?
        /// The computers that get this screen's pictures now, by name. nil when nobody watches.
        var watching: String?

        init(step: String, progress: Double, asking: String? = nil, token: String? = nil, watching: String? = nil) {
            (self.step, self.progress, self.asking, self.token, self.watching) = (step, progress, asking, token, watching)
        }
    }

    /// The app being operated.
    var title: String
    /// `PallasShared.activityHeader` in the app's language, which can differ from the extension's.
    /// The runner looks for this exact line.
    var header: String

    init(title: String, header: String) {
        (self.title, self.header) = (title, header)
    }
}

/// The latest task, as the widgets show it. The app writes it into the shared App Group.
struct PallasRecentTask: Codable, Equatable {
    enum Status: String, Codable {
        case running, asking, done, stopped
        var live: Bool { self == .running || self == .asking }
    }
    var title: String
    var status: Status
    var step: String
    var updated: Date

    init(title: String, status: Status, step: String, updated: Date) {
        (self.title, self.status, self.step, self.updated) = (title, status, step, updated)
    }
}

enum PallasShared {
    /// The app's bundle identifier, also from inside the extension (`<app>.widgets`).
    static var appBundleID: String {
        let id = Bundle.main.bundleIdentifier ?? ""
        return id.hasSuffix(".widgets") ? String(id.dropLast(".widgets".count)) : id
    }
    static let recentKind = "PallasRecentTask"

    /// Shared by the app and PallasWidgets only; the runner has its own `.screen` group.
    static var group: String { "group." + appBundleID + ".shared" }

    /// Links the app answers in `ClientShell.onOpenURL`.
    static let askURL = URL(string: "dshlocal://ask")!
    static let voiceURL = URL(string: "dshlocal://voice")!
    static let openURL = URL(string: "dshlocal://open")!

    /// The header line of the Live Activity. The runner finds this line at the top of the screen and shrinks
    /// the expanded Live Activity; iOS's own Live Activity for the background task
    /// shows the same line.
    static var activityHeader: String { String(localized: "Pallas Agent 手机操控") }

    private static var sharedContainer: URL? {
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    private static var recentFile: URL? { sharedContainer?.appending(path: "recent-task.json") }

    static func readRecent() -> PallasRecentTask? {
        guard let file = recentFile, let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(PallasRecentTask.self, from: data)
    }

    /// `reload` asks the widgets to redraw; iOS limits how often that may happen while the app is in the background.
    @discardableResult
    static func writeRecent(_ task: PallasRecentTask, reload: Bool = true) -> Bool {
        guard let file = recentFile else { return false }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(task),
              (try? data.write(to: file, options: .atomic)) != nil else { return false }
        if reload { WidgetCenter.shared.reloadTimelines(ofKind: recentKind) }
        return true
    }
}


/// A control's intent may run in its extension while the app runs a turn in the background.
enum PallasSignal {
    static func name(_ signal: String) -> String {
        return PallasShared.appBundleID + ".signal." + signal
    }
    static let stopPhone = "phone.stop"

    static func post(_ signal: String) { notify_post(name(signal)) }

    /// Calls `handler` on the main queue each time `signal` is posted, until `cancel`.
    static func observe(_ signal: String, _ handler: @escaping () -> Void) -> Int32 {
        var token: Int32 = NOTIFY_TOKEN_INVALID
        notify_register_dispatch(name(signal), &token, .main) { _ in handler() }
        return token
    }
}
