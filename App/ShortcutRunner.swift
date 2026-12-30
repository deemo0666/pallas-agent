import Foundation
import UIKit

/// The native side of the model's `run_shortcut` tool.
@MainActor
final class ShortcutRunner {
    static let shared = ShortcutRunner()

    struct Request: Decodable, Sendable {
        let shortcutRequest: UUID
        let args: Args
        let approval: String?
        var permission: String? = nil
        struct Args: Decodable, Sendable {
            let name: String
            let input: String?
        }
    }

    struct Cancel: Decodable { let shortcutCancel: UUID }

    enum Outcome {
        case output(String)
        case failure(code: String, message: String)
    }

    private struct Waiting {
        let id: UUID
        let resume: (Outcome) -> Void
    }

    /// Past this the shortcut is taken as stuck; the engine gives up a minute later.
    private static let limit: Duration = .seconds(10 * 60)
    /// How long a return to the app without a callback waits for one before answering.
    private static let grace: Duration = .seconds(3)

    private var waiting: Waiting?
    private var authorizing: [UUID: Task<Outcome, Never>] = [:]
    private var leftApp = false

    private init() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ShortcutRunner.shared.leftApp = true }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ShortcutRunner.shared.cameBack() }
        }
    }

    /// The answer text for one request; failures become `{ok:false, error:{code,message}}` too.
    func perform(_ request: Request) async -> String {
        let name = request.args.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var envelope: [String: Any] = ["tool": "run_shortcut", "timestamp": ISO8601DateFormatter().string(from: Date())]
        let id = request.shortcutRequest
        let job = Task {
            await run(id: id, name: name, input: request.args.input,
                      permission: ConversationPermission(request.permission, approval: request.approval))
        }
        authorizing[id] = job
        defer { authorizing[id] = nil }
        let outcome = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
        switch outcome {
        case .output(let output):
            envelope["ok"] = true
            envelope["data"] = ["name": name, "output": output]
        case .failure(let code, let message):
            envelope["ok"] = false
            envelope["error"] = ["code": code, "message": message]
        }
        let data = (try? JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// The engine stopped the tool call; nothing reads the answer any more.
    func cancel(_ id: UUID) {
        authorizing[id]?.cancel()
        PhoneConfirmation.shared.cancel(id)
        guard let waiting, waiting.id == id else { return }
        finish(.cancelled)
    }

    /// `dshlocal://shortcut-done?id=…&status=success|error|cancel` from the Shortcuts app.
    @discardableResult
    func handle(_ url: URL) -> Bool {
        guard url.scheme == "dshlocal", url.host == "shortcut-done",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return false }
        func value(_ key: String) -> String? { items.first { $0.name == key }?.value }
        guard let waiting, value("id").flatMap(UUID.init(uuidString:)) == waiting.id else { return true }
        switch value("status") {
        case "success":
            finish(.output(value("result") ?? ""))
        case "cancel":
            finish(.stopped)
        default:
            finish(.runFailed)
        }
        return true
    }

    private func run(id: UUID, name: String, input: String?, permission: ConversationPermission) async -> Outcome {
        guard !name.isEmpty else { return .missingName }
        guard let probe = URL(string: "shortcuts://"), UIApplication.shared.canOpenURL(probe) else {
            return .unavailable
        }
        guard UIApplication.shared.applicationState == .active else {
            return .needsForeground
        }
        guard let url = Self.url(id: id, name: name, input: input) else {
            return .invalidLink
        }
        do {
            try await PermissionCenter.authorize(String(localized: "运行快捷指令「\(name)」"), level: .change,
                                                 permission: permission, owner: id)
        } catch let error as AppleData.Failure {
            return .failure(code: error.code, message: error.message)
        } catch { return .cancelled }
        guard UIApplication.shared.applicationState == .active else { return .needsForeground }
        if waiting != nil { finish(.superseded) }
        Log.engine.notice("run_shortcut opening Shortcuts")
        return await withCheckedContinuation { continuation in
            leftApp = false
            waiting = Waiting(id: id) { continuation.resume(returning: $0) }
            Task { [weak self] in
                try? await Task.sleep(for: Self.limit)
                guard let self, self.waiting?.id == id else { return }
                self.finish(.timeout)
            }
            UIApplication.shared.open(url) { [weak self] opened in
                MainActor.assumeIsolated {
                    guard !opened, let self, self.waiting?.id == id else { return }
                    self.finish(.openFailed)
                }
            }
        }
    }

    /// Back on screen without the callback: the person switched back before the shortcut finished.
    private func cameBack() {
        guard let id = waiting?.id, leftApp else { return }
        Task { [weak self] in
            try? await Task.sleep(for: Self.grace)
            guard let self, self.waiting?.id == id else { return }
            self.finish(.noCallback)
        }
    }

    private func finish(_ outcome: Outcome) {
        guard let waiting else { return }
        self.waiting = nil
        Log.engine.notice("run_shortcut finished: \(String(describing: outcome).prefix(12), privacy: .public)")
        waiting.resume(outcome)
    }

    /// `shortcuts://x-callback-url/run-shortcut?name=…&input=text&text=…&x-success=…&x-error=…&x-cancel=…`
    static func url(id: UUID, name: String, input: String?) -> URL? {
        func callback(_ status: String) -> String { "dshlocal://shortcut-done?id=\(id.uuidString)&status=\(status)" }
        var query: [(String, String)] = [("name", name)]
        if let input, !input.isEmpty { query += [("input", "text"), ("text", input)] }
        query += [("x-success", callback("success")), ("x-error", callback("error")), ("x-cancel", callback("cancel"))]
        // Strict: & = + ? / and spaces inside a value would otherwise end it or change it.
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var parts: [String] = []
        for (key, value) in query {
            guard let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            parts.append(key + "=" + encoded)
        }
        return URL(string: "shortcuts://x-callback-url/run-shortcut?" + parts.joined(separator: "&"))
    }
}
