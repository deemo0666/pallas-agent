import Foundation
import UserNotifications

/// What open code asks of the PA layer: the main conversation's segments, private chats, notifications
/// through the outbox, runs left paused off screen, forgetting what memory learned from a conversation.
/// A build without that layer answers as a plain chat would.
enum PAKernel {
    /// The PA layer is in this build: the main conversation, the task ledger, the inbox and outbox.
    static var present: Bool {
        return false
    }

    /// The main conversation's segment in use, made when there is none; nil without the PA layer.
    @MainActor static func ensureMainThread() async throws -> String? {
        return nil
    }

    /// Marks [id] as a 无痕 chat before its first message.
    @MainActor static func markIncognito(_ id: String) async {
    }

    /// One line for an approval or a question: what it would do, or what it asks.
    nonisolated static func askSummary(of event: [String: Any]) -> String {
        let request = event["request"] as? [String: Any] ?? [:]
        if event["event"] as? String == "approval/request" {
            let display = AppLanguage.pick((request["displayReason"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }.filter { !$0.value.isEmpty })
            return display ?? request["reason"] as? String ?? request["toolName"] as? String ?? ""
        }
        return ((request["questions"] as? [[String: Any]])?.first?["question"] as? String) ?? ""
    }

    /// Why a segment of the main conversation began (start, compaction, handover); nil when not known.
    @MainActor static func segmentReason(_ segment: String) -> String? {
        return nil
    }

    /// The conversation is one of the main conversation's segments.
    nonisolated static func isSegment(_ id: String?) -> Bool {
        return false
    }

    /// The main conversation's segment a launch opens before the engine is up.
    nonisolated static var storedCurrent: String? {
        return nil
    }

    /// A 无痕 chat: memory neither reads nor learns from it.
    @MainActor static func isIncognito(_ id: String?) -> Bool {
        return false
    }

    /// Shows a notification now; the outbox combines and spaces them where it can.
    @MainActor static func deliver(_ request: UNNotificationRequest, combine: Bool = false) async throws {
        try await UNUserNotificationCenter.current().add(request)
    }

    /// What memory learned from [session] goes with it.
    @MainActor static func forget(session: String) async {
    }

    /// Memory forgets what it learned from [session]'s messages [from] through [to].
    @MainActor static func forget(session: String, from: Int, to: Int) async throws {
    }

    /// Every segment of the main conversation on this device.
    @MainActor static var mainSegments: [String] {
        return []
    }

    /// The main conversation exists on this device.
    @MainActor static var hasMainThread: Bool {
        return false
    }

    /// The main conversation's segment in use now.
    @MainActor static var currentSegment: String? {
        return nil
    }

    /// The main conversation's segments before [id], newest first.
    @MainActor static func earlierSegments(than id: String) -> [String] {
        return []
    }

    /// Puts [text] into the main conversation as the person's message.
    @MainActor static func bring(_ text: String) async throws {
    }

    /// A scheduled run left open off screen, finished when the app is next opened.
    static func notePaused(task: String, deliveredAt: Date) {
    }

    static func isPaused(task: String, deliveredAt: Date) -> Bool {
        return false
    }
}
