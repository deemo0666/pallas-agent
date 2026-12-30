import AppIntents
import Foundation

// The Live Activity's and the controls' buttons, compiled into the app and into PallasWidgets. iOS runs a
// `LiveActivityIntent` in the app's process without bringing it to the front, so the phone-control turn
// (which stops on `willEnterForeground`) goes on. Each answer carries the identifier from the displayed ActivityKit state.

/// Set by the app at launch; nil inside PallasWidgets.
@MainActor
enum PallasIntentHandlers {
    static var answer: ((_ token: String, _ allowed: Bool) -> Void)?
}


/// 允许 on the Live Activity.
struct AllowStepIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "允许这一步"
    static let isDiscoverable = false
    @Parameter(title: "请求") var token: String?
    init() {}
    init(token: String) { self.token = token }

    @MainActor
    func perform() async throws -> some IntentResult {
        PallasIntentHandlers.answer?(token ?? "", true)
        return .result()
    }
}

/// 不允许 on the Live Activity.
struct DenyStepIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "不允许这一步"
    static let isDiscoverable = false
    @Parameter(title: "请求") var token: String?
    init() {}
    init(token: String) { self.token = token }

    @MainActor
    func perform() async throws -> some IntentResult {
        PallasIntentHandlers.answer?(token ?? "", false)
        return .result()
    }
}

