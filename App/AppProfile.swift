import Foundation
import UIKit

/// Whose data this run of the app opens. Device tests and the screenshot scripts type a made-up person
/// into the app ("Remember: I'm vegetarian…", "Every morning at 8…"), and all of it used to land in the
/// owner's memory and scheduled tasks. Launched with `-demoProfile keep` (or `fresh`, which starts the
/// demo person over) the app keeps everything personal under `Application Support/Demo` instead:
/// the engine home (memory, scheduled tasks, conversations, the main conversation, device groups,
/// attachments), the app's own per-conversation files, and the stored lists of conversation ids.
/// The owner's are not opened in such a run.
///
/// Shared with the owner: settings and sign-ins (the demo engine starts from a copy of the owner's model
/// settings, plugins, skills and learned phone routes, taken again at every launch), the workspace folder
/// (`Documents/workspace`: the engine and what runs its commands both expect it there), and other apps.
/// Debug builds only.
enum AppProfile {
    private static let argument: String? = {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-demoProfile"), arguments.indices.contains(index + 1) else { return nil }
        return ["keep", "fresh"].contains(arguments[index + 1]) ? arguments[index + 1] : nil
        #else
        return nil
        #endif
    }()

    static let demo = argument != nil

    /// `Application Support`, or the demo person's folder inside it. The first read in a demo run sets
    /// that folder up, before anything opens a file in it.
    static let support: URL = {
        let owner = URL.applicationSupportDirectory
        guard demo else { return owner }
        let folder = owner.appending(path: "Demo", directoryHint: .isDirectory)
        let fm = FileManager.default
        if argument == "fresh" {
            try? fm.removeItem(at: folder)
            let defaults = UserDefaults.standard
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) { defaults.removeObject(forKey: key) }
            let caches = (try? fm.contentsOfDirectory(at: .cachesDirectory, includingPropertiesForKeys: nil)) ?? []
            for file in caches where file.lastPathComponent.hasPrefix(cachePrefix) { try? fm.removeItem(at: file) }
        }
        let home = folder.appending(path: "DSH", directoryHint: .isDirectory)
        try? fm.createDirectory(at: home, withIntermediateDirectories: true)
        for name in ["profiles", "skills", "web-search.json", "ios-phone-routes.json"] {
            let from = owner.appending(path: "DSH/" + name), to = home.appending(path: name)
            guard fm.fileExists(atPath: from.path) else { continue }
            try? fm.removeItem(at: to)
            try? fm.copyItem(at: from, to: to)
        }
        return folder
    }()

    /// The engine's home (`DSH_HOME`).
    static var engineHome: URL { support.appending(path: "DSH", directoryHint: .isDirectory) }

    private static let prefix = "demo."
    private static let cachePrefix = "demo-"

    /// The name a stored value that points at conversations or tasks goes under in this profile.
    static func key(_ name: String) -> String { demo ? prefix + name : name }

    /// A file in `Library/Caches` that is derived from this profile's conversations.
    static func cache(_ name: String) -> URL { URL.cachesDirectory.appending(path: demo ? cachePrefix + name : name) }

    /// The owner's device groups are conversations with their other devices, and those keep what is said there
    /// as the owner's words. A demo run stays out of them (this device looks away to the group) unless it was
    /// started with `-demoGroups YES`, as the group screenshot is.
    static let joinsGroups = !demo || UserDefaults.standard.bool(forKey: "demoGroups")

    /// What the engine is told (`DSH_IOS_PROFILE`): it names its session indexes in `Library/Caches` the way
    /// `cache` does (`Embedded/engine/start.cjs`).
    static var engineName: String? { demo ? "demo" : nil }

    private static var leftAt: Date?

    /// A demo run ends with its test. One left behind (a test that was killed) would greet the owner with the
    /// demo person the next time they open the app, so after ten minutes in the background it closes instead
    /// of coming back, and the next open is the owner's own.
    static func endWhenLeftBehind() {
        guard demo else { return }
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in leftAt = Date() }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            if let leftAt, Date().timeIntervalSince(leftAt) > 600 { exit(0) }
            leftAt = nil
        }
    }
}
