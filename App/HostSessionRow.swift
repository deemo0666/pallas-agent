import CryptoKit
import Foundation

struct HostSessionRow: Identifiable {
    let id: String
    let title: String
    var created: Int64?
    let updated: Int64
    let running: Bool
    let available: Bool
    let parent: String?
    let subagent: Bool
    let cwd: String?
    var snippet: String?
    /// Never prompted. DSH only creates a conversation on its first message, so these stay out of the list.
    let blank: Bool
    /// Serves something else and stays out of the lists, like a subagent (see `unlist`).
    let unlisted: Bool

    init(_ object: Object) throws {
        guard let id = object["sessionId"] as? String, !id.isEmpty,
              let updated = object["updatedAt"] as? Int64, let running = object["running"] as? Bool else {
            throw HostError(String(localized: "设备对话列表缺少必要字段。"))
        }
        self.id = id
        created = object["createdAt"] as? Int64
        self.updated = updated
        self.running = running
        available = object["agentAvailable"] as? Bool == true
        parent = object["parentSessionId"] as? String
        subagent = object["origin"] as? String == "subagent"
        cwd = object["cwd"] as? String
        blank = object["blank"] as? Bool == true
        // The main conversation's segments open from its own row, never as conversations of their own.
        var profileSession = false
        unlisted = profileSession || Self.unlistedIDs.contains(id) || PAKernel.isSegment(id) || Self.deviceMains.contains(id)
        let values = (object["projections"] as? Object)?["values"] as? Object
        let named = (values?["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        title = !named.isEmpty ? named : object["blank"] as? Bool == true ? String(localized: "新对话") : String(localized: "未命名对话")
    }

    /// A side chat as the drawer last showed it (`DrawerFace`), drawn until the host lists its own.
    init(face row: DrawerFace.Row) {
        id = row.id; title = row.title; created = row.created; updated = Int64(row.updated.timeIntervalSince1970 * 1000)
        running = false; available = false; parent = nil; subagent = false; cwd = nil; snippet = nil; blank = false; unlisted = false
    }

    var updatedDate: Date { Date(timeIntervalSince1970: Double(updated) / 1000) }

    /// Other devices' main conversations (their own Pallas, opened from the portrait), as each said when switched to:
    /// like 本机's, not a conversation of the list.
    private static let deviceMainsKey = AppProfile.key("deviceMainSessions")
    static var deviceMains: Set<String> { Set(UserDefaults.standard.stringArray(forKey: deviceMainsKey) ?? []) }
    static func rememberDeviceMain(_ id: String) {
        var ids = UserDefaults.standard.stringArray(forKey: deviceMainsKey) ?? []
        guard !ids.contains(id) else { return }
        ids.append(id)
        UserDefaults.standard.set(ids, forKey: deviceMainsKey)
    }

    private static let unlistedKey = AppProfile.key("unlistedSessions")
    static var unlistedIDs: Set<String> { Set(UserDefaults.standard.stringArray(forKey: unlistedKey) ?? []) }
    /// Keeps a conversation out of the conversation list, search and Spotlight: one that runs turns for
    /// something with its own screen. Call it before the conversation's first message.
    static func unlist(_ id: String) {
        var ids = UserDefaults.standard.stringArray(forKey: unlistedKey) ?? []
        guard !ids.contains(id) else { return }
        ids.append(id)
        UserDefaults.standard.set(Array(ids.suffix(64)), forKey: unlistedKey)
    }

    @MainActor func creationTime(on host: Harness) async throws -> Int64 {
        if let created { return created }
        let snapshot = try await host.snapshot(session: id, maxMessages: 1)
        guard let created = (snapshot["header"] as? Object)?["createdAt"] as? Int64 else {
            throw HostError(String(localized: "设备未提供对话创建时间。"))
        }
        return created
    }

    static func list(_ host: Harness) async throws -> [Self] {
        let result = try await host.sessionList()
        guard let items = result["items"] as? [Object] else { throw HostError(String(localized: "设备未返回对话列表。")) }
        return try items.map(Self.init)
    }

    /// The host's most recent conversations, for drawing before the whole list arrives; nil when the
    /// host has no such page (see `Harness.recentSessionList`).
    static func recent(_ host: Harness, limit: Int) async throws -> [Self]? {
        guard let result = try await host.recentSessionList(limit) else { return nil }
        guard let items = result["items"] as? [Object] else { throw HostError(String(localized: "设备未返回对话列表。")) }
        return try items.map(Self.init)
    }
}

@MainActor
struct HostReadHistory: Codable {
    let baseline: Int64
    private var seen: [String: Int64] = [:]

    func unread(_ row: HostSessionRow, current: String) -> Bool {
        row.id != current && !row.running && row.updated > (seen[row.id] ?? baseline)
    }

    private static func key(for scope: String) -> String {
        "host-session-read-" + Data(SHA256.hash(data: Data(scope.utf8))).base64EncodedString()
    }

    static func forget(_ scope: String) {
        UserDefaults.standard.removeObject(forKey: key(for: scope))
        HostFolderLibrary.forget(scope)
        DrawerMemory.forget(scope)
    }

    static func forgetDeleted(_ ids: Set<String>, scope: String) throws {
        try HostFolderLibrary(scope: scope).forgetDeleted(ids)
        let key = key(for: scope)
        guard let data = UserDefaults.standard.data(forKey: key) else { return }
        var history = try JSONDecoder().decode(Self.self, from: data)
        for id in ids { history.seen.removeValue(forKey: id) }
        UserDefaults.standard.set(try JSONEncoder().encode(history), forKey: key)
    }

    /// Rows seen running in the last listing, per scope. The host's `updatedAt` moves only when a prompt is sent,
    /// so a reply finishing elsewhere shows up only as running → not running.
    private static var running: [String: Set<String>] = [:]

    static func update(_ rows: [HostSessionRow], current: String, scope: String) -> Self {
        let key = key(for: scope)
        let previous = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
        var record = previous ?? Self(baseline: rows.map(\.updated).max() ?? 0)
        var changed = false
        let wasRunning = running[scope] ?? []
        running[scope] = Set(rows.filter(\.running).map(\.id))
        for row in rows where !row.running && row.id != current && wasRunning.contains(row.id) {
            // Unread until opened: seen just below the row's time.
            if (record.seen[row.id] ?? record.baseline) >= row.updated { record.seen[row.id] = row.updated - 1; changed = true }
        }
        if let active = rows.first(where: { $0.id == current }), active.updated > (record.seen[current] ?? record.baseline) {
            record.seen[current] = active.updated
        } else if previous != nil && !changed { return record }
        if let data = try? JSONEncoder().encode(record) { UserDefaults.standard.set(data, forKey: key) }
        return record
    }
}

