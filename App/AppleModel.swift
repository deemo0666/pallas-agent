import Foundation
import SwiftUI
#if os(iOS)
import CoreGraphics
#endif
#if canImport(FoundationModels)
import FoundationModels
#endif

/// The on-device Apple model for conversation titles, notification replies, and iPhone step checks.
/// Callers fall back when the system model is unavailable or gives no usable answer.
enum AppleModel {
    /// `appleModelTitles` = NO in the defaults turns every use off.
    static let enabledKey = "appleModelTitles"
    /// `appleModelSummary` = NO turns off only the one-line summary.
    static let summaryKey = "appleModelSummary"

    struct Request: Decodable, Sendable {
        let appleModelRequest: UUID
        /// Absent: a title, with the engine's own instructions. `summary`: one line for a notification.
        let task: String?
        let system: String
        let input: String
    }

    enum Answer: Equatable {
        case text(String)
        /// Not now, but it may come: switched off, still downloading, declined this prompt.
        case none
        /// This device or OS has no such model; asking again is pointless until relaunch.
        case absent
    }

    /// An answer with how long the model took.
    struct Timed: Sendable, Equatable {
        let value: String
        var reason: String?
        let seconds: Double
    }


    static var switchedOff: Bool { off(enabledKey) }

    /// `bool(forKey:)` also reads a launch argument's "NO", which arrives as a string.
    static func off(_ key: String) -> Bool {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: key) != nil && !defaults.bool(forKey: key)
    }

    static func answer(system: String, input: String, maxTokens: Int = 64) async -> Answer {
        if switchedOff { return .none }
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, macOS 26.0, *) else { return .absent }
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available: break
        case .unavailable(.deviceNotEligible): return .absent
        case .unavailable: return .none
        }
        do {
            let session = LanguageModelSession(model: model, instructions: system)
            let reply = try await session.respond(to: input, options: GenerationOptions(maximumResponseTokens: maxTokens)).content
            let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? .none : .text(text)
        } catch {
            Log.engine.notice("apple model gave no answer: \(String(describing: type(of: error)), privacy: .public)")
            return .none
        }
        #else
        return .absent
        #endif
    }

    /// The line the engine's `apple-model.cjs` waits for.
    static func reply(to request: Request) async -> [String: String] {
        var reply = ["appleModelReply": request.appleModelRequest.uuidString.lowercased()]
        let begin = ContinuousClock.now
        let answer: Answer
        switch request.task {
        case "summary": answer = await summarize(request.input).map { .text($0.value) } ?? .none
        default:
            answer = await self.answer(system: request.system, input: request.input)
        }
        switch answer {
        case .text(let text): reply["value"] = text
        case .none: break
        case .absent: reply["absent"] = "true"
        }
        reply["seconds"] = String(seconds(since: begin))
        Log.engine.notice("apple model asked \(request.task ?? "title", privacy: .public): \(answer == .absent ? "absent" : answer == .none ? "none" : "answered", privacy: .public)")
        return reply
    }

    // MARK: One-line summary

    static var summaryInstructions: String { AppleModelPrompts.summaryInstructions }


    #if canImport(FoundationModels)
    @available(iOS 26.0, macOS 26.0, *)
    static var model: SystemLanguageModel? {
        guard !switchedOff else { return nil }
        let model = SystemLanguageModel.default
        return model.availability == .available ? model : nil
    }
    #endif

    /// The model can be asked right now.
    static var available: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) { return model != nil }
        #endif
        return false
    }


    /// The reply in one line for a notification or a Live Activity, or nil.
    static func summarize(_ reply: String, limit: Double = 8) async -> Timed? {
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, macOS 26.0, *), !off(summaryKey), let model else { return nil }
        let text = String(reply.prefix(3000)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let begin = ContinuousClock.now
        let raw = try? await limited(limit) {
            let session = LanguageModelSession(model: model, instructions: summaryInstructions)
            return try await session.respond(to: AppleModelPrompts.summaryInput + text,
                                             options: GenerationOptions(sampling: .greedy, maximumResponseTokens: 48)).content
        }
        guard let raw, let line = oneLine(raw) else { return nil }
        return Timed(value: line, seconds: seconds(since: begin))
        #else
        return nil
        #endif
    }

    /// The first line without quotes or marks; nil when it is far over the length a banner shows.
    static func oneLine(_ raw: String) -> String? {
        var line = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        line = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'“”「」*#-•。.")).replacingOccurrences(of: "**", with: "")
        guard !line.isEmpty else { return nil }
        let wide = line.unicodeScalars.contains { $0.value >= 0x2E80 }
        let limit = wide ? 30 : 60
        guard line.count <= limit + limit / 3 else { return nil }
        return line.count > limit ? String(line.prefix(limit)) + "…" : line
    }


    // MARK: Helpers

    static func seconds(since begin: ContinuousClock.Instant) -> Double {
        let elapsed = ContinuousClock.now - begin
        let value = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        return (value * 1000).rounded() / 1000
    }

    private struct TimedOut: Error {}

    static func limited<T: Sendable>(_ limit: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask { try await Task.sleep(for: .seconds(limit)); throw TimedOut() }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }
}

#if os(iOS)
/// The one-line summaries the engine had the Apple model write as turns ended, newest last. The
/// "replied" notification shows one, and a Live Activity can later.
@MainActor
final class AppleModelSummaries {
    static let shared = AppleModelSummaries()

    struct Line {
        let text: String
        let session: String
        let at: Date
    }

    private(set) var latest: Line?

    func note(_ text: String, session: String) {
        latest = Line(text: text, session: session, at: Date())
    }

    /// A summary noted after `since`, waiting at most `wait` seconds for one to come.
    func line(after since: Date, wait: Double) async -> String? {
        let deadline = Date().addingTimeInterval(wait)
        while true {
            if let latest, latest.at >= since { return latest.text }
            guard Date() < deadline else { return nil }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}
#endif

/// The new conversation's four examples, written for this moment: the on-device model first, the
/// default chat model on this phone's engine when there is none. Only the hour, the weekday, the
/// month and the broad topics of recent conversation titles go in; what comes back is checked
/// for anything personal and dropped whole when it does not pass. Until then, and whenever it
/// fails, the fixed examples show.
@MainActor
final class StarterIdeas: ObservableObject {
    static let shared = StarterIdeas()

    struct Example: Codable, Equatable {
        let symbol: String
        let label: String
        let text: String
    }

    private struct Saved: Codable {
        let slot: String
        let examples: [Example]
    }

    private static let savedKey = "starterIdeas.v3"
    /// `starterIdeasOn` = NO keeps the fixed examples.
    static let enabledKey = "starterIdeasOn"

    @Published private(set) var examples: [Example]?
    private var making: String?
    #if os(iOS)
    private var waiting: [String: CheckedContinuation<String, Never>] = [:]
    #endif

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.savedKey),
           let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.slot == Self.slot() {
            examples = saved.examples
        }
    }

    /// One set per part of the day and language: the morning's ideas stay until the afternoon.
    static func slot(at date: Date = .now) -> String {
        let hour = Calendar.current.component(.hour, from: date)
        let part = switch hour { case 5..<11: "morning"; case 11..<13: "noon"; case 13..<18: "afternoon"; case 18..<23: "evening"; default: "night" }
        let day = date.formatted(.iso8601.year().month().day())
        return "\(day)|\(part)|\(language)"
    }

    private static var language: String { Bundle.main.preferredLocalizations.first ?? "zh-Hans" }

    func refresh() async {
        guard !AppleModel.off(Self.enabledKey) else { examples = nil; return }
        let slot = Self.slot()
        if examples != nil, (try? JSONDecoder().decode(Saved.self, from: UserDefaults.standard.data(forKey: Self.savedKey) ?? Data()))?.slot == slot { return }
        guard making != slot else { return }
        making = slot
        defer { making = nil }
        let input = Self.input()
        var list: [Example]?
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) { list = await Self.onDevice(input) }
        #endif
        #if os(iOS)
        if list == nil { list = Self.parse(await askEngine(input)) }
        #endif
        guard let list, Self.slot() == slot else { return }
        withAnimation(Motion.reduced ? nil : Motion.std(Motion.standard)) { examples = list }
        if let data = try? JSONEncoder().encode(Saved(slot: slot, examples: list)) {
            UserDefaults.standard.set(data, forKey: Self.savedKey)
        }
    }

    #if canImport(FoundationModels)
    /// Structured output: the small model keeps the shape, the checks in `accept` keep the content.
    @available(iOS 26.0, macOS 26.0, *)
    private static func onDevice(_ input: String) async -> [Example]? {
        guard let model = AppleModel.model else { return nil }
        let instructions = system
        let set = try? await AppleModel.limited(20) {
            let session = LanguageModelSession(model: model, instructions: instructions)
            return try await session.respond(to: input, generating: IdeaSet.self,
                                             options: GenerationOptions(maximumResponseTokens: 500)).content
        }
        guard let set else { return nil }
        return accept(set.ideas.map { ($0.kind.rawValue, $0.chip, $0.request) })
    }
    #endif

    #if os(iOS)
    private func askEngine(_ input: String) async -> String {
        let id = UUID().uuidString.lowercased()
        return await withCheckedContinuation { reply in
            waiting[id] = reply
            guard EmbeddedEngine.shared.starterIdeas(id, system: Self.system, input: input) else {
                waiting.removeValue(forKey: id)?.resume(returning: "")
                return
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(35))
                self?.waiting.removeValue(forKey: id)?.resume(returning: "")
            }
        }
    }

    func engineAnswered(_ id: String, _ value: String) {
        waiting.removeValue(forKey: id)?.resume(returning: value)
    }
    #endif

    private static let symbols = ["calendar": "calendar", "reminder": "alarm", "folder": "folder", "app": "iphone",
                                  "web": "magnifyingglass", "weather": "cloud.sun", "computer": "desktopcomputer"]

    static var system: String { AppleModelPrompts.starterIdeas(examples: ChatWelcome.examples.prefix(3).map { "\($0.label)|\($0.text)" }, language: language) }

    private static func input(at date: Date = .now) -> String {
        let english = Locale(identifier: "en_US_POSIX")
        let moment = date.formatted(Date.FormatStyle(locale: english).weekday(.wide).month(.wide).hour().minute())
        let since = date.addingTimeInterval(-14 * 86400)
        let topics = ConversationIndex.shared.recent.filter { $0.updated > since }.prefix(8)
            .map { String($0.title.prefix(30)) }.filter { !$0.isEmpty }
        return AppleModelPrompts.starterInput(moment: moment, topics: topics)
    }

    /// Four clean lines, or nil. A set with anything that looks personal is dropped whole.
    static func parse(_ raw: String) -> [Example]? {
        accept(raw.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            return parts.count == 3 ? (parts[0], parts[1], parts[2]) : nil
        })
    }

    /// Four clean ideas of different kinds, or nil. Anything that looks personal drops the whole set;
    /// a bare word, a label that only names its kind, or the wrong script drops that one idea.
    static func accept(_ rows: [(kind: String, chip: String, request: String)]) -> [Example]? {
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-*•`\"「」"))
        let cjk = ["zh", "ja", "ko"].contains(where: language.hasPrefix)
        var list: [Example] = []
        for row in rows {
            let kind = row.kind.trimmingCharacters(in: trim).lowercased()
            let label = row.chip.trimmingCharacters(in: trim), text = row.request.trimmingCharacters(in: trim)
            guard let symbol = symbols[kind] else { continue }
            if personal(label) || personal(text) { return nil }
            let words = text.split(whereSeparator: \.isWhitespace).count
            guard !label.isEmpty, label.count <= 24, text.count <= 90, text.count > label.count,
                  cjk ? text.count >= 6 && label.count >= 4 && hasCJK(label) && hasCJK(text) : words >= 3 && label.split(separator: " ").count >= 2,
                  symbols[label.lowercased()] == nil, !["time", "day", "files", "search", "task"].contains(label.lowercased()),
                  !list.contains(where: { $0.symbol == symbol || $0.label == label }) else { continue }
            list.append(Example(symbol: symbol, label: label, text: text))
        }
        return list.count >= 4 ? Array(list.prefix(4)) : nil
    }

    private static func hasCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }
    }

    /// Long digit runs (numbers, codes), addresses, links.
    private static func personal(_ text: String) -> Bool {
        text.range(of: #"\d{4,}"#, options: .regularExpression) != nil
            || text.contains("@") || text.lowercased().contains("http") || text.contains("www.")
    }
}
