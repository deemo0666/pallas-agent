import Contacts
import EventKit
import Foundation
import ContactsUI
import MessageUI
import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The model's `apple_calendar`, `apple_contacts`, `compose_message` and `apple_photos` tools (Embedded/engine/apple-data.cjs):
/// Uses native Calendar, Reminders, Contacts and Photos, and opens a draft the person sends themselves.
@MainActor
final class AppleData {
    static let shared = AppleData()

    let events: EKEventStore
    let contacts: CNContactStore
    /// Open requests, so the engine can cancel one (its question to the person, or its form).
    private var running: [UUID: Task<String, Never>] = [:]
    private var composer: Composer?
    /// 「这一轮都允许」: "<turn>|<action>" for the rest of that turn, with when it was given.
    private var allowedForTurn: [String: Date] = [:]
    /// A question already out for that turn and action; the next write of the kind waits for its answer.
    private var asking: [String: Task<Void, Never>] = [:]

    init(events: EKEventStore = EKEventStore(), contacts: CNContactStore = CNContactStore()) {
        self.events = events
        self.contacts = contacts
    }

    struct Request: Decodable, Sendable {
        let appleDataRequest: UUID
        let tool: String
        let args: Args
        let approval: String?
        /// The calling conversation's permission (Embedded/engine/permission.cjs).
        var permission: String? = nil
        /// The conversation turn that called, "<session>#<turn>"; absent for a computer's call.
        var turn: String? = nil
        /// Set for a paired computer's call; never read from the engine.
        var fromComputer = false

        private enum CodingKeys: String, CodingKey { case appleDataRequest, tool, args, approval, permission, turn }

        init(appleDataRequest: UUID, tool: String, args: Args, approval: String? = nil, fromComputer: Bool = false) {
            self.appleDataRequest = appleDataRequest; self.tool = tool; self.args = args
            self.approval = approval; self.fromComputer = fromComputer
        }
    }

    struct Cancel: Decodable { let appleDataCancel: UUID }

    struct Args: Decodable, Sendable {
        var action, title, start, end, location, notes, from, query, due, priority, list, id, kind, subject, body: String?
        /// email: gmail or outlook, and the message a reply answers.
        var account, replyTo: String?
        var allDay, includeCompleted: Bool?
        var alarmMinutes, limit: Int?
        /// A time for find_events, recipients for compose_message.
        var to: [String]?
        var cc: [String]?
        /// apple_photos: files to save. One string is one path (file names may hold commas).
        var paths: [String]?

        private enum Keys: String, CodingKey {
            case action, title, start, end, location, notes, from, query, due, priority, list, id, kind, subject, body, to, cc, limit, account, paths
            case replyTo = "reply_to", allDay = "all_day", includeCompleted = "include_completed", alarmMinutes = "alarm_minutes"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            func text(_ key: Keys) -> String? {
                if let value = try? c.decode(String.self, forKey: key) { return value.trimmingCharacters(in: .whitespacesAndNewlines) }
                if let value = try? c.decode(Double.self, forKey: key) { return String(value) }
                return nil
            }
            func texts(_ key: Keys) -> [String]? {
                if let list = try? c.decode([String].self, forKey: key) { return list }
                if (try? c.decode(String.self, forKey: .action)) == "send", let raw = try? c.decode(String.self, forKey: key) {
                    return [raw]
                }
                return text(key).map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
            }
            action = text(.action); title = text(.title); start = text(.start); end = text(.end); location = text(.location)
            notes = text(.notes); from = text(.from); query = text(.query); due = text(.due); priority = text(.priority)
            list = text(.list); id = text(.id); kind = text(.kind); subject = try? c.decode(String.self, forKey: .subject); body = try? c.decode(String.self, forKey: .body)
            allDay = try? c.decode(Bool.self, forKey: .allDay); includeCompleted = try? c.decode(Bool.self, forKey: .includeCompleted)
            alarmMinutes = try? c.decode(Int.self, forKey: .alarmMinutes); limit = try? c.decode(Int.self, forKey: .limit)
            to = texts(.to); cc = texts(.cc); account = text(.account); replyTo = text(.replyTo)
            paths = (try? c.decode([String].self, forKey: .paths)) ?? text(.paths).map { [$0] }
        }
    }

    struct Failure: LocalizedError {
        var errorDescription: String? { ToolErrors.person(code, "") }
        let code: String, message: String
        init(_ code: String, _ message: String) { self.code = code; self.message = message }
    }

    func perform(_ request: Request) async -> String {
        let task = Task { await answer(request) }
        running[request.appleDataRequest] = task
        defer { running[request.appleDataRequest] = nil }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    func cancel(_ id: UUID) {
        running[id]?.cancel()
        PhoneConfirmation.shared.cancel(id)
        if composer?.owner == id { composer?.dismiss(.cancelled) }
    }

    private func answer(_ request: Request) async -> String {
        let args = request.args
        var envelope: [String: Any] = ["tool": request.tool, "now": Self.local(Date()), "time_zone": TimeZone.current.identifier]
        if let action = args.action ?? args.kind { envelope["action"] = action }
        do {
            try Task.checkCancellation()
            try checkConnector(request)
            switch request.tool {
            case "apple_calendar": envelope["data"] = try await calendar(request)
            case "apple_contacts": envelope["data"] = try await findContacts(args)
            case "compose_message": envelope["data"] = try await compose(args, owner: request.appleDataRequest)
            case "email": envelope["data"] = try await email(request)
            case "apple_photos": envelope["data"] = try await savePhotos(request)
            default: throw Failure.unknownTool
            }
            try Task.checkCancellation()
            try checkConnector(request)
            envelope["ok"] = true
        } catch let failure as Failure {
            envelope["data"] = nil
            envelope["ok"] = false
            envelope["error"] = ["code": failure.code, "message": failure.message]
        } catch is CancellationError {
            envelope["data"] = nil
            envelope["ok"] = false
            envelope["error"] = ["code": "cancelled", "message": ToolErrors.cancellation]
        } catch {
            envelope["ok"] = false
            envelope["error"] = ["code": "internal_error", "message": ToolErrors.internalFailure]
        }
        let data = (try? JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Asking the person

    /// Calendar and reminder writes change this device; sending mail reaches others (PermissionCenter).
    static func level(sending: Bool) -> RiskLevel { sending ? .outward : .change }

    /// After iOS's own permission question: its answer arrives while it is still closing and the app is inactive. Pallas's
    /// question asked then goes out to the Live Activity and into the app at once, and one was never answered (iOS 18,
    /// 2026-12-22); asked with the app in front again it is the plain question in the app.
    private static func systemQuestionClosed() async {
        for _ in 0..<40 where UIApplication.shared.applicationState == .inactive && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if UIApplication.shared.applicationState == .active { try? await Task.sleep(for: .milliseconds(300)) }
    }

    /// `always`: sending mail, which asks for every message by itself when it asks at all.
    private func confirm(_ step: String, for request: Request, always: Bool = false) async throws {
        let permission = request.fromComputer ? ConversationPermission.peer(request.permission)
            : ConversationPermission(request.permission, approval: request.approval)
        guard PermissionCenter.decide(Self.level(sending: always), permission) != .allow else { return }
        // Calendar and reminder writes: one 「这一轮都允许」 covers the turn's later ones of the same action.
        let key = always ? nil : request.turn.map { "\($0)|\(request.args.action ?? request.tool)" }
        if let key {
            while let earlier = asking[key] { await earlier.value }
            try Task.checkCancellation()
            if allowedForTurn[key] != nil { return }
        }
        let question = Task { await PermissionCenter.check(step, level: Self.level(sending: always), permission: permission,
                                                           owner: request.appleDataRequest, offerAll: key != nil) }
        if let key { asking[key] = Task { _ = await question.value } }
        let (outcome, all) = await question.value  // cancel(_:) answers it 不允许
        if let key {
            asking[key] = nil
            if outcome == .allowed, all {
                // A turn lasts minutes, rarely hours; older entries belong to turns long over.
                allowedForTurn = allowedForTurn.filter { $0.value.timeIntervalSinceNow > -6 * 3600 }
                allowedForTurn[key] = Date()
            }
        }
        try Task.checkCancellation()
        switch outcome {
        case .allowed: try checkConnector(request)
        case .denied: throw Failure.denied
        case .timedOut: throw Failure.confirmTimeout
        case .unavailable: throw Failure.confirmUnavailable
        }
    }

    // MARK: Connectors

    private func caller(_ request: Request) -> ConnectorCaller { request.fromComputer ? .computer : .phone }

    /// Each connector has its own switch for this phone's AI and for computers (设置 › 权限 › 连接器).
    private func checkConnector(_ request: Request) throws {
        if request.tool == "email" { return }  // email() picks the account and checks it.
        guard let id = Connectors.connector(tool: request.tool, action: request.args.action, account: nil) else {
            if request.fromComputer { throw Failure.computerNotAllowed }
            return
        }
        guard Connectors.allowed(id, caller(request)) else { throw connectorOff(id, request) }
    }

    private func connectorOff(_ id: ConnectorID, _ request: Request) -> Failure {
        Failure.connectorOff(id.rawValue, computer: request.fromComputer)
    }

    private func email(_ request: Request) async throws -> [String: Any] {
        let args = request.args
        let accounts = MailAccounts.shared
        let connected = MailProvider.allCases.filter { accounts.account($0) != nil }
        let usable = connected.filter { Connectors.allowed($0.connector, caller(request)) }
        if args.action == "accounts" {
            return ["accounts": usable.map { ["account": $0.account, "address": accounts.account($0)?.address ?? ""] }]
        }
        let provider: MailProvider
        if let name = args.account {
            guard let named = MailProvider(account: name) else { throw Failure.invalidMailProvider }
            guard connected.contains(named) else {
                throw Failure.mailDisconnected(named.account)
            }
            guard usable.contains(named) else { throw connectorOff(named.connector, request) }
            provider = named
        } else if usable.count == 1 {
            provider = usable[0]
        } else if usable.isEmpty {
            if let first = connected.first { throw connectorOff(first.connector, request) }
            throw Failure.noMailAccount
        } else {
            throw Failure.chooseMailAccount
        }
        let account = accounts.account(provider)?.address
        func checkAccess() throws {
            try Task.checkCancellation()
            guard let account, accounts.account(provider)?.address == account else { throw Failure.mailDisconnected(provider.account) }
            guard Connectors.allowed(provider.connector, caller(request)) else { throw connectorOff(provider.connector, request) }
        }
        switch args.action {
        case "search":
            let result = try await accounts.search(provider, query: args.query, limit: args.limit ?? 10)
            try checkAccess()
            return result
        case "read":
            guard let id = args.id, !id.isEmpty else { throw Failure.missingMessageID }
            let result = try await accounts.read(provider, id: id)
            try checkAccess()
            return result
        case "send":
            guard let body = args.body, !body.isEmpty else { throw Failure.missingBody }
            let to = args.to ?? [], cc = args.cc ?? []
            guard !to.isEmpty || args.replyTo != nil else { throw Failure.missingMailRecipient }
            let address = accounts.account(provider)?.address ?? provider.account
            return try await accounts.send(provider, to: to, cc: cc, subject: args.subject, body: body, replyTo: args.replyTo) { envelope in
                try await self.confirm(envelope.confirmation(from: address), for: request, always: true)
                try checkAccess()
            }
        default:
            throw Failure.unknownMailAction
        }
    }

    // MARK: Times

    nonisolated static func local(_ date: Date, allDay: Bool = false) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = allDay ? "yyyy-MM-dd EEE" : "yyyy-MM-dd'T'HH:mm EEE"
        return format.string(from: date)
    }

    /// Local time as the prompt asks for it; an offset or `Z` is honoured when a model adds one anyway.
    nonisolated static func parse(_ text: String?) -> (date: Date, dayOnly: Bool)? {
        guard let text, !text.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: text) { return (date, false) }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: text) { return (date, false) }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = .current
        for pattern in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
            format.dateFormat = pattern
            if let date = format.date(from: text) { return (date, false) }
        }
        format.dateFormat = "yyyy-MM-dd"
        if let date = format.date(from: String(text.prefix(10))), text.count == 10 { return (date, true) }
        return nil
    }

    private func time(_ text: String?, _ name: String) throws -> (date: Date, dayOnly: Bool)? {
        guard let text, !text.isEmpty else { return nil }
        guard let parsed = Self.parse(text) else { throw Failure.invalidTime(name) }
        return parsed
    }

    /// How the question to the person shows a time, in the interface language.
    private static func shown(_ date: Date, dayOnly: Bool) -> String {
        dayOnly ? date.formatted(.dateTime.month().day().weekday())
            : date.formatted(.dateTime.month().day().weekday().hour().minute())
    }

    // MARK: apple_calendar

    private func calendar(_ request: Request) async throws -> [String: Any] {
        switch request.args.action {
        case "add_event": return try await addEvent(request)
        case "find_events": return try await findEvents(request.args)
        case "add_reminder": return try await addReminder(request)
        case "list_reminders": return try await listReminders(request.args)
        case "complete_reminder": return try await completeReminder(request)
        default: throw Failure.unknownCalendarAction
        }
    }

    private func authorizationDenied(_ service: String) -> Failure {
        Failure.permission(service)
    }

    /// Adding is fine with write access, reading needs full access. The first question asks for full access,
    /// since the same tool both adds and reads, so the person is not asked a second time later.
    private func eventAccess(full: Bool) async throws {
        let status = type(of: events).authorizationStatus(for: .event)
        if status == .fullAccess || (!full && status == .writeOnly) { return }
        if status == .denied || status == .restricted {
            throw authorizationDenied("Calendars")
        }
        let granted = try await events.requestFullAccessToEvents()
        await Self.systemQuestionClosed()
        guard granted else {
            throw Failure.calendarPermission(reading: full)
        }
    }

    private func reminderAccess() async throws {
        switch type(of: events).authorizationStatus(for: .reminder) {
        case .fullAccess: return
        case .denied, .restricted, .writeOnly:
            throw authorizationDenied("Reminders")
        default:
            let granted = try await events.requestFullAccessToReminders()
            await Self.systemQuestionClosed()
            guard granted else {
                throw Failure.remindersDenied
            }
        }
    }

    private func addEvent(_ request: Request) async throws -> [String: Any] {
        let args = request.args
        guard let title = args.title, !title.isEmpty else { throw Failure.missingTitle }
        guard let start = try time(args.start, "start") else { throw Failure.missingStart }
        let allDay = args.allDay ?? start.dayOnly
        var end = try time(args.end, "end")?.date ?? start.date.addingTimeInterval(allDay ? 0 : 3600)
        if end < start.date { throw Failure.invalidEnd }
        if allDay, end == start.date { end = start.date }
        let when = Self.shown(start.date, dayOnly: allDay)
        let step = if let location = args.location, !location.isEmpty { String(localized: "加到日历：\(title)，\(when)，\(location)") }
            else { String(localized: "加到日历：\(title)，\(when)") }
        // iOS's own question first: a refusal there must not use up the person's 允许.
        try await eventAccess(full: false)
        try Task.checkCancellation()
        try await confirm(step, for: request)
        try Task.checkCancellation()
        let event = EKEvent(eventStore: events)
        event.title = title
        event.startDate = start.date
        event.endDate = end
        event.isAllDay = allDay
        event.location = args.location
        event.notes = args.notes
        if let minutes = args.alarmMinutes, minutes > 0 { event.addAlarm(EKAlarm(relativeOffset: TimeInterval(-60 * minutes))) }
        guard let calendar = events.defaultCalendarForNewEvents else {
            throw Failure.noCalendar
        }
        event.calendar = calendar
        do { try events.save(event, span: .thisEvent, commit: true) }
        catch { throw Failure.saveFailed }
        Log.engine.notice("apple_calendar added an event")
        return ["added": eventRow(event)]
    }

    private func eventRow(_ event: EKEvent) -> [String: Any] {
        var row: [String: Any] = ["title": event.title ?? "", "all_day": event.isAllDay,
                                  "start": Self.local(event.startDate, allDay: event.isAllDay),
                                  "end": Self.local(event.endDate, allDay: event.isAllDay)]
        if let id = event.eventIdentifier { row["id"] = id }
        if let location = event.location, !location.isEmpty { row["location"] = location }
        if let notes = event.notes, !notes.isEmpty { row["notes"] = String(notes.prefix(500)) }
        if let calendar = event.calendar?.title { row["calendar"] = calendar }
        return row
    }

    private func findEvents(_ args: Args) async throws -> [String: Any] {
        let today = Calendar.current.startOfDay(for: Date())
        let from = try time(args.from, "from")?.date ?? today
        var to = try args.to?.first.flatMap { try time($0, "to") }
        if let day = to, day.dayOnly { to = (Calendar.current.date(byAdding: .day, value: 1, to: day.date)!, true) }
        let until = to?.date ?? Calendar.current.date(byAdding: .day, value: 7, to: today)!
        guard until > from else { throw Failure.invalidDateOrder }
        guard until.timeIntervalSince(from) <= 62 * 86400 else { throw Failure.dateRangeTooLong }
        try await eventAccess(full: true)
        try Task.checkCancellation()
        var found = events.events(matching: events.predicateForEvents(withStart: from, end: until, calendars: nil))
        if let query = args.query?.lowercased(), !query.isEmpty {
            found = found.filter { ($0.title ?? "").lowercased().contains(query) || ($0.location ?? "").lowercased().contains(query) }
        }
        found.sort { $0.startDate < $1.startDate }
        return ["from": Self.local(from), "to": Self.local(until), "count": found.count, "events": found.prefix(100).map(eventRow)]
    }

    private func reminderList(named name: String?) throws -> EKCalendar? {
        guard let name, !name.isEmpty else { return nil }
        let lists = events.calendars(for: .reminder)
        guard let list = lists.first(where: { $0.title.caseInsensitiveCompare(name) == .orderedSame })
                ?? lists.first(where: { $0.title.localizedCaseInsensitiveContains(name) }) else {
            throw Failure.missingList(name, available: lists.map(\.title))
        }
        return list
    }

    private func addReminder(_ request: Request) async throws -> [String: Any] {
        let args = request.args
        guard let title = args.title, !title.isEmpty else { throw Failure.missingTitle }
        let due = try time(args.due, "due")
        let step = if let due { String(localized: "加到提醒事项：\(title)，\(Self.shown(due.date, dayOnly: due.dayOnly))") }
            else { String(localized: "加到提醒事项：\(title)") }
        try await reminderAccess()
        try Task.checkCancellation()
        try await confirm(step, for: request)
        try Task.checkCancellation()
        let reminder = EKReminder(eventStore: events)
        reminder.title = title
        reminder.notes = args.notes
        guard let list = try reminderList(named: args.list) ?? events.defaultCalendarForNewReminders() else {
            throw Failure.noReminderList
        }
        reminder.calendar = list
        if let due {
            let units: Set<Calendar.Component> = due.dayOnly ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute]
            reminder.dueDateComponents = Calendar.current.dateComponents(units, from: due.date)
            // A reminder with a time alerts then; a day-only one shows on that day without an alert.
            if !due.dayOnly { reminder.addAlarm(EKAlarm(absoluteDate: due.date)) }
        }
        switch args.priority {
        case "high": reminder.priority = 1
        case "medium": reminder.priority = 5
        case "low": reminder.priority = 9
        default: break
        }
        do { try events.save(reminder, commit: true) }
        catch { throw Failure.saveFailed }
        Log.engine.notice("apple_calendar added a reminder")
        return ["added": reminderRow(reminder)]
    }

    nonisolated private static func reminderRow(_ reminder: EKReminder) -> [String: Any] {
        var row: [String: Any] = ["id": reminder.calendarItemIdentifier, "title": reminder.title ?? "",
                                  "completed": reminder.isCompleted, "list": reminder.calendar?.title ?? ""]
        if let parts = reminder.dueDateComponents, let date = Calendar.current.date(from: parts) {
            row["due"] = local(date, allDay: parts.hour == nil)
        }
        if let notes = reminder.notes, !notes.isEmpty { row["notes"] = String(notes.prefix(500)) }
        if reminder.priority > 0 { row["priority"] = reminder.priority <= 4 ? "high" : reminder.priority == 5 ? "medium" : "low" }
        return row
    }

    private func reminderRow(_ reminder: EKReminder) -> [String: Any] { Self.reminderRow(reminder) }

    private func listReminders(_ args: Args) async throws -> [String: Any] {
        try await reminderAccess()
        try Task.checkCancellation()
        let lists = try reminderList(named: args.list).map { [$0] }
        let predicate = args.includeCompleted == true ? events.predicateForReminders(in: lists)
            : events.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: lists)
        let query = args.query?.lowercased() ?? ""
        let rows: [[String: Any]] = await withCheckedContinuation { continuation in
            events.fetchReminders(matching: predicate) { found in
                let matching = (found ?? []).filter { query.isEmpty || ($0.title ?? "").lowercased().contains(query) }
                continuation.resume(returning: matching.prefix(100).map(Self.reminderRow))
            }
        }
        return ["count": rows.count, "reminders": rows]
    }

    private func completeReminder(_ request: Request) async throws -> [String: Any] {
        let args = request.args
        guard let id = args.id, !id.isEmpty else { throw Failure.missingReminderID }
        try await reminderAccess()
        try Task.checkCancellation()
        guard let reminder = events.calendarItem(withIdentifier: id) as? EKReminder else {
            throw Failure.unknownReminder
        }
        try await confirm(String(localized: "把提醒「\(reminder.title ?? "")」标为完成"), for: request)
        try Task.checkCancellation()
        reminder.isCompleted = true
        do { try events.save(reminder, commit: true) }
        catch { throw Failure.saveFailed }
        return ["completed": reminderRow(reminder)]
    }

    // MARK: apple_contacts

    private static var contactKeys: [CNKeyDescriptor] {
        [CNContactFormatter.descriptorForRequiredKeys(for: .fullName), CNContactOrganizationNameKey as CNKeyDescriptor,
         CNContactPhoneNumbersKey as CNKeyDescriptor, CNContactEmailAddressesKey as CNKeyDescriptor]
    }

    /// iOS 18 lets the person share only some contacts; iOS 17 asks for all of them.
    private func contactAccess() async throws -> Bool {
        let status = type(of: contacts).authorizationStatus(for: .contacts)
        if #available(iOS 18.0, *), status == .limited { return true }
        switch status {
        case .authorized: return false
        case .denied, .restricted:
            throw authorizationDenied("Contacts")
        default:
            guard (try? await contacts.requestAccess(for: .contacts)) == true else {
                throw Failure.contactsDenied
            }
            if #available(iOS 18.0, *) { return type(of: contacts).authorizationStatus(for: .contacts) == .limited }
            return false
        }
    }

    private func search(_ query: String) throws -> [CNContact] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = query.filter(\.isNumber)
        if query.contains("@") {
            return try contacts.unifiedContacts(matching: CNContact.predicateForContacts(matchingEmailAddress: query), keysToFetch: Self.contactKeys)
        }
        if digits.count >= 3, digits.count * 2 >= query.filter({ !$0.isWhitespace }).count {
            // Contacts matches a whole number only, and a saved number may or may not carry the +1 country code.
            for number in Self.phoneVariants(query) {
                let found = try contacts.unifiedContacts(matching: CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: number)),
                                                         keysToFetch: Self.contactKeys)
                if !found.isEmpty { return found }
            }
            return []
        }
        return try contacts.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: query), keysToFetch: Self.contactKeys)
    }

    /// The number as given, then with the North American +1 added or dropped. A bare 11-digit number that
    /// starts with 1 is left alone: that is how Chinese mobile numbers look.
    static func phoneVariants(_ query: String) -> [String] {
        let digits = String(query.filter(\.isNumber))
        let spelled = query.filter { !$0.isWhitespace }
        let countryCode = spelled.hasPrefix("+1") || (spelled.hasPrefix("1") && spelled.dropFirst().first.map { !$0.isNumber } == true)
        var out = [query]
        if digits.count == 11, countryCode { out.append(String(digits.dropFirst())) }
        else if digits.count == 10, !spelled.hasPrefix("+") { out += ["+1" + digits, "1" + digits] }
        return out
    }

    private func findContacts(_ args: Args) async throws -> [String: Any] {
        guard let query = args.query, !query.isEmpty else { throw Failure.missingContactQuery }
        let limit = min(max(args.limit ?? 5, 1), 20)
        let limited = try await contactAccess()
        try Task.checkCancellation()
        var found = try search(query)
        // Shared only some people and this one is not among them: let the person add them, once.
        if limited, found.isEmpty, #available(iOS 18.0, *) {
            await ContactSharing.pick(query: query)
            try Task.checkCancellation()
            found = try search(query)
        }
        let label = { (raw: String?) in raw.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? "" }
        let rows: [[String: Any]] = found.prefix(limit).map { contact in
            var row: [String: Any] = ["name": CNContactFormatter.string(from: contact, style: .fullName) ?? contact.organizationName]
            if !contact.organizationName.isEmpty { row["organization"] = contact.organizationName }
            row["phones"] = contact.phoneNumbers.map { ["label": label($0.label), "number": $0.value.stringValue] }
            row["emails"] = contact.emailAddresses.map { ["label": label($0.label), "address": $0.value as String] }
            return row
        }
        var data: [String: Any] = ["count": found.count, "contacts": rows]
        if limited { data["limited"] = true }
        return data
    }

    // MARK: apple_photos

    /// At most this many files per call.
    static let photoLimit = 20

    struct MediaFile: Sendable {
        let url: URL
        let kind: PHAssetResourceType
        /// The path as the model gave it, for the result.
        let shown: String
    }

    /// Images and videos from the workspace or the chat attachments into Photos, so another app's photo
    /// picker finds them (posting a video with iphone_screen, for one). One change: all or nothing.
    private func savePhotos(_ request: Request) async throws -> [String: Any] {
        let args = request.args
        guard (args.action ?? "save") == "save" else { throw Failure.unknownPhotosAction }
        let given = (args.paths ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !given.isEmpty else { throw Failure.missingPhotoPaths }
        guard given.count <= Self.photoLimit else { throw Failure.tooManyPhotos }
        let files = try given.map {
            try Self.mediaFile($0, workspace: URL.documentsDirectory.appending(path: "workspace"),
                               attachments: AppProfile.engineHome.appending(path: "attachments"))
        }
        // iOS's own question first: a refusal there must not use up the person's 允许.
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            await Self.systemQuestionClosed()
        }
        guard status == .authorized || status == .limited else { throw Failure.permission("Photos") }
        try Task.checkCancellation()
        var names = files.prefix(5).map(\.url.lastPathComponent)
        if files.count > names.count { names.append("…") }
        let step = String(localized: "存到照片：\(ListFormatter.localizedString(byJoining: names))")
        try await confirm(step, for: request)
        try Task.checkCancellation()
        do {
            try await PHPhotoLibrary.shared().performChanges {
                for file in files {
                    let creation = PHAssetCreationRequest.forAsset()
                    // Dated now, not when it was shot: pickers list Recents newest first.
                    creation.creationDate = Date()
                    let options = PHAssetResourceCreationOptions()
                    options.originalFilename = file.url.lastPathComponent
                    creation.addResource(with: file.kind, fileURL: file.url, options: options)
                }
            }
        } catch {
            throw Failure.photoSaveFailed
        }
        return ["saved": files.map { ["file": $0.shown, "type": $0.kind == .video ? "video" : "image"] },
                "where": "first in Recents"]
    }

    /// A path the model gave: `/root/workspace/…` (the Linux view), an absolute path, or one relative to the
    /// workspace. It has to stay inside the workspace or the attachment store and be an image or a video.
    nonisolated static func mediaFile(_ given: String, workspace: URL, attachments: URL) throws -> MediaFile {
        let alias = "/root/workspace"
        let url: URL
        if given == alias || given.hasPrefix(alias + "/") {
            url = workspace.appending(path: String(given.dropFirst(alias.count)))
        } else if given.hasPrefix("/") {
            url = URL(fileURLWithPath: given)
        } else {
            url = workspace.appending(path: given)
        }
        let real = resolved(url)
        let inside = [workspace, attachments].contains { root in
            let base = resolved(root).path
            return real.path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
        }
        guard inside else { throw Failure.photoOutside(given) }
        guard (try? real.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw Failure.photoMissing(given)
        }
        let type = UTType(filenameExtension: real.pathExtension.lowercased())
        if type?.conforms(to: .image) == true { return MediaFile(url: real, kind: .photo, shown: given) }
        if type?.conforms(to: .movie) == true { return MediaFile(url: real, kind: .video, shown: given) }
        throw Failure.photoUnsupported(given)
    }

    /// Symlinks resolved through the deepest folder that exists: a missing file's path is otherwise left
    /// as given (/var, not /private/var) and would look outside the workspace instead of missing.
    nonisolated static func resolved(_ url: URL) -> URL {
        var existing = url.standardizedFileURL
        var tail: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            tail.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        var real = existing.resolvingSymlinksInPath()
        for part in tail { real.append(path: part) }
        return real.standardizedFileURL
    }

    // MARK: compose_message

    private func compose(_ args: Args, owner: UUID) async throws -> [String: Any] {
        let to = (args.to ?? []).filter { !$0.isEmpty }
        guard !to.isEmpty else { throw Failure.missingRecipient }
        let controller: UIViewController
        let composer = Composer(owner: owner)
        switch args.kind {
        case "sms":
            guard MFMessageComposeViewController.canSendText() else { throw Failure.smsUnavailable }
            let form = MFMessageComposeViewController()
            form.recipients = to
            form.body = args.body
            form.messageComposeDelegate = composer
            controller = form
        case "email":
            guard MFMailComposeViewController.canSendMail() else {
                throw Failure.systemMailUnavailable
            }
            let form = MFMailComposeViewController()
            form.setToRecipients(to)
            if let cc = args.cc, !cc.isEmpty { form.setCcRecipients(cc) }
            form.setSubject(args.subject ?? "")
            form.setMessageBody(args.body ?? "", isHTML: false)
            form.mailComposeDelegate = composer
            controller = form
        default: throw Failure.invalidMessageKind
        }
        // A form still open from an earlier request closes first; presenting over one that is closing fails.
        if let earlier = self.composer { self.composer = nil; await earlier.close(.cancelled) }
        guard let presenter = await Self.settledPresenter() else {
            throw Failure.formNeedsForeground
        }
        self.composer = composer
        controller.presentationController?.delegate = composer
        let result = await composer.run(controller, over: presenter)
        if self.composer === composer { self.composer = nil }
        switch result {
        case .sent: return ["result": "sent"]
        case .saved: return ["result": "saved", "note": AppPrompts.savedMailDraft]
        case .cancelled: return ["result": "cancelled", "note": AppPrompts.closedMessageForm]
        case .failed: throw Failure.sendFailed
        }
    }

    /// The front-most controller of the active window, to present over.
    static func presenter() -> UIViewController? {
        guard UIApplication.shared.applicationState == .active else { return nil }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard var top = (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.keyWindow?.rootViewController else { return nil }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    /// `presenter()` once nothing over it is still closing (up to two seconds), since presenting over a closing sheet fails.
    static func settledPresenter() async -> UIViewController? {
        for _ in 0..<20 {
            guard let top = presenter() else { return nil }
            if top.presentedViewController == nil { return top }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }
}

/// Watches one message or mail form until the person sends or closes it. The form is a remote view run by
/// another process and can vanish without calling its delegate, so a watchdog ends the wait when it is no
/// longer on screen. The answer comes only once the form has finished closing, so a next form can open.
@MainActor
private final class Composer: NSObject, MFMessageComposeViewControllerDelegate, MFMailComposeViewControllerDelegate,
    UIAdaptivePresentationControllerDelegate {
    enum Result { case sent, saved, cancelled, failed }

    let owner: UUID
    private weak var form: UIViewController?
    private var finish: ((Result) -> Void)?
    private var watchdog: Task<Void, Never>?

    init(owner: UUID) { self.owner = owner }

    func run(_ controller: UIViewController, over presenter: UIViewController) async -> Result {
        form = controller
        return await withCheckedContinuation { continuation in
            finish = { continuation.resume(returning: $0) }
            presenter.present(controller, animated: true) { [weak self] in
                guard let self else { return }
                guard controller.presentingViewController != nil else {
                    self.end(.failed)
                    return
                }
                self.watch(controller)
            }
        }
    }

    /// Closes the form and returns once it is gone.
    func close(_ result: Result) async {
        guard finish != nil else { return }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let finish = self.finish
            self.finish = { finish?($0); done.resume() }
            dismiss(result)
        }
    }

    func dismiss(_ result: Result) {
        guard finish != nil else { return }
        // The answer is known now; the watchdog must not turn the closing form into a cancel.
        watchdog?.cancel()
        guard let form, form.presentingViewController != nil, !form.isBeingDismissed else { end(result); return }
        form.dismiss(animated: true) { [weak self] in self?.end(result) }
    }

    private func end(_ result: Result) {
        watchdog?.cancel()
        watchdog = nil
        guard let finish else { return }
        self.finish = nil
        finish(result)
    }

    private func watch(_ controller: UIViewController) {
        watchdog = Task { [weak self, weak controller] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                guard let controller, controller.presentingViewController != nil else {
                    self.end(.cancelled)
                    return
                }
            }
        }
    }

    nonisolated func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        MainActor.assumeIsolated { end(.cancelled) }
    }

    nonisolated func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
        MainActor.assumeIsolated {
            switch result {
            case .sent: dismiss(.sent)
            case .failed: dismiss(.failed)
            default: dismiss(.cancelled)
            }
        }
    }

    nonisolated func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
        MainActor.assumeIsolated {
            switch result {
            case .sent: dismiss(.sent)
            case .saved: dismiss(.saved)
            case .failed: dismiss(.failed)
            default: dismiss(.cancelled)
            }
        }
    }
}

/// iOS 18's picker for adding people to the contacts the person shares with Pallas Agent.
@available(iOS 18.0, *)
@MainActor
enum ContactSharing {
    /// Shows the picker over the app and returns once it closes.
    static func pick(query: String? = nil) async {
        // An iOS app on a Mac has no contactAccessPicker; ContactsUI is weak-linked so launch survives.
        guard !ProcessInfo.processInfo.isiOSAppOnMac else { return }
        guard let presenter = AppleData.presenter() else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let host = UIHostingController(rootView: PickerHost(done: { continuation.resume() }))
            host.view.backgroundColor = .clear
            host.modalPresentationStyle = .overFullScreen
            presenter.present(host, animated: false)
        }
    }

    private struct PickerHost: View {
        let done: () -> Void
        @Environment(\.dismiss) private var dismiss
        @State private var shown = false
        @State private var finished = false

        var body: some View {
            Color.clear
                .contactAccessPicker(isPresented: $shown) { _ in close() }
                .onAppear { shown = true }
                .onChange(of: shown) { _, now in if !now { close() } }
        }

        private func close() {
            guard !finished else { return }
            finished = true
            dismiss()
            done()
        }
    }
}
