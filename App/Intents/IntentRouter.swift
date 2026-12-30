import Combine
import Foundation

/// Routes system actions to the app's live conversation.
@MainActor
final class IntentRouter: ObservableObject {
    static let shared = IntentRouter()

    enum Action: Codable, Equatable {
        /// Send `text` into `session` when it is free, else into a new conversation; with none given, into the main
        /// conversation, which takes it also while it works.
        case ask(String, session: String?, scope: String?, waitForReply: Bool)
        case newConversation
        /// The main conversation of the device the chat is on; a new one where there is none.
        case mainConversation
        case open(String, scope: String)
    }

    struct Request: Identifiable, Equatable {
        let id: UUID
        let action: Action
    }

    /// Where the request ended up.
    struct Outcome {
        let session: String
        let scope: String
        let title: String?
        var requestID: UUID? = nil
    }

    @Published private(set) var pending: Request?
    private var queue: [Request] = []
    private var active: UUID?
    private var events: [UUID: String] = [:]
    private init() {}

    func accept(_ eventID: String, _ payload: [String: Any]) {
        guard let raw = payload["request"] as? String, let id = UUID(uuidString: raw),
              let obj = payload["action"], let data = try? JSONSerialization.data(withJSONObject: obj),
              let action = try? JSONDecoder().decode(Action.self, from: data) else {
            return
        }
        guard events[id] == nil else { return }
        events[id] = eventID
        queue.append(Request(id: id, action: action))
        advance()
    }

    private func advance() {
        guard active == nil, pending == nil, !queue.isEmpty else { return }
        pending = queue.removeFirst()
    }

    private var waiting: [UUID: CheckedContinuation<Outcome, Error>] = [:]
    private typealias Reply = AsyncThrowingStream<String, Error>
    private var replies: [UUID: (stream: Reply, continuation: Reply.Continuation)] = [:]

    /// Queued for the shell; fails if it is not taken up within `timeout`.
    func submit(_ action: Action, timeout: Duration = .seconds(45)) async throws -> Outcome {
        let request = Request(id: UUID(), action: action)
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(action))
        let deadline = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            self?.detach(request.id, error: IntentFailure(String(localized: "Pallas Agent 没能及时连上引擎。")))
        }
        defer { deadline.cancel() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                waiting[request.id] = continuation
                if case .ask(_, _, _, true) = action {
                    replies[request.id] = Reply.makeStream(bufferingPolicy: .bufferingNewest(1))
                }
                accept(request.id.uuidString, ["request": request.id.uuidString, "action": encoded])
            }
        } onCancel: {
            Task { @MainActor in self.detach(request.id, error: CancellationError()) }
        }
    }

    /// The shell took the request up.
    func take(_ id: UUID) -> Action? {
        guard let request = pending, request.id == id else { return nil }
        active = id
        pending = nil
        return request.action
    }

    func finish(_ id: UUID, _ result: Result<Outcome, Error>) {
        if let event = events.removeValue(forKey: id) {
            _ = event
        }
        if active == id { active = nil }
        if pending?.id == id { pending = nil }
        advance()
        guard let continuation = waiting.removeValue(forKey: id) else { return }
        if case .failure(let error) = result {
            replies.removeValue(forKey: id)?.continuation.finish(throwing: error)
        }
        continuation.resume(with: result)
    }

    private func detach(_ id: UUID, error: Error) {
        waiting.removeValue(forKey: id)?.resume(throwing: error)
        replies.removeValue(forKey: id)?.continuation.finish(throwing: error)
    }

    func checkPending(_ id: UUID) throws {
        guard active == id, events[id] != nil else { throw CancellationError() }
    }

    func willSend(_ id: UUID) throws {
        try checkPending(id)
    }

    /// The stream is registered before dispatch, so a fast reply can arrive before the intent starts waiting.
    func reply(to id: UUID, timeout: Duration) async throws -> String {
        guard let reply = replies[id] else { throw CancellationError() }
        defer { replies[id] = nil }
        let deadline = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            reply.continuation.finish(throwing: IntentFailure(String(localized: "还在办，结果出来后会在 Pallas Agent 里。")))
        }
        defer { deadline.cancel() }
        var iterator = reply.stream.makeAsyncIterator()
        guard let text = try await iterator.next() else { throw CancellationError() }
        return text
    }

    /// The shell saw a turn end.
    func turnEnded(requests: Set<UUID>, result: Result<String, Error>) {
        for id in requests {
            guard let reply = replies[id] else { continue }
            switch result {
            case .success(let text):
                reply.continuation.yield(text)
                reply.continuation.finish()
            case .failure(let error): reply.continuation.finish(throwing: error)
            }
        }
    }
}

struct IntentFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
