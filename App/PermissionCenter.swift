import Foundation

/// How far a step reaches, for the app's own confirmations. The engine's own tools (files, commands)
/// follow the engine's sandbox; these are the native steps the app runs for it.
enum RiskLevel: Int, Comparable, Sendable {
    /// Changes this device and can be undone: a calendar write, a shortcut, opening an app.
    case change = 1
    /// Someone else sees it, or another machine does it: a message, mail, a call, a task for a computer or device.
    case outward
    /// Money or no way back: paying, ordering, deleting.
    case money
    /// The person's Apple account on this device: installing the phone-control component.
    case account

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// The calling conversation's permission, as the engine sends it with each native request
/// (Embedded/engine/permission.cjs).
enum ConversationPermission: String, Sendable {
    /// 询问权限 or 自动接受编辑: steps that change something ask.
    case ask
    /// 跳过权限 (danger-full-access): the turn runs to the end without stopping for the person. Only paying, ordering,
    /// deleting and the Apple account ask, until 自动允许 › 付款、删除和登录授权 is on.
    case skip

    /// `approval` is what older engines and computers send.
    init(_ value: String?, approval: String? = nil) {
        if let value, let known = Self(rawValue: value) { self = known }
        else { self = approval == "never" ? .skip : .ask }
    }

    /// The receiver owns the maximum. Local requests already carry their conversation's current preset.
    static func received(_ sent: String?, cap: String, outside: Bool = false) -> String {
        if outside { return "read-only" }
        return ConversationPermission(sent).presetForPeer(cap: cap)
    }

    static func peer(_ sent: String? = "skip", cap: String = PermissionSettings.peerCap) -> Self {
        received(sent, cap: cap) == "danger-full-access" ? .skip : .ask
    }

    /// Rooms initiated by the owner follow the local preset within this device's limit.
    static func ownerRoomPreset(_ value: String, cap: String) -> String {
        if value == "read-only" { return value }
        return (value == "danger-full-access" ? Self.skip : .ask).presetForPeer(cap: cap)
    }

    /// The engine preset a paired device's task runs under on this device, capped by 其他设备在本机.
    func presetForPeer(cap: String) -> String {
        let order = ["read-only", "workspace-write", "danger-full-access"]
        let wanted = self == .ask ? "workspace-write" : "danger-full-access"
        let limit = order.firstIndex(of: cap) ?? 1
        return order[min(order.firstIndex(of: wanted) ?? 1, limit)]
    }
}

/// The person's choices that sit beside the conversation's preset (设置 › 权限).
enum PermissionSettings {
    /// 自动允许, for every conversation and room on this device: commands (the engine answers those, permission.cjs), and paying,
    /// deleting and signing in or granting access.
    static let autoCommandsKey = "permissionAutoCommands"
    static let autoSeriousKey = "permissionAutoSerious"
    /// 其他设备在本机: the widest preset a paired device's task gets here.
    static let peerCapKey = "permissionPeerCap"

    /// Pairing already included reading the main conversation. The owner can revoke that scope independently.
    static func historyKey(_ peer: String) -> String { AppProfile.key("permissionPeerHistory." + peer) }
    static func allowsHistory(_ peer: String, in defaults: UserDefaults = .standard) -> Bool {
        !peer.isEmpty && (defaults.object(forKey: historyKey(peer)) as? Bool ?? true)
    }

    /// The preset is one choice for every conversation on this device (permission.cjs), from the first time the person picks it here. Until
    /// then a conversation keeps what it was given while each had its own, so that nothing gets wider without being asked.
    static let onePresetKey = AppProfile.key("permissionOnePreset")
    /// Conversations a paired device's tasks and rooms run in: 其他设备在本机 caps them, and the choice leaves them alone.
    static let heldKey = AppProfile.key("permissionHeldSessions")

    static var onePreset: Bool { UserDefaults.standard.bool(forKey: onePresetKey) }
    static let requestsKey = AppProfile.key("permissionHeldRequests")
    static func hold(_ session: String, _ defaults: UserDefaults = .standard, sent: String? = nil, outside: Bool = false, ownerRoom: Bool = false) {
        let held = Array(((defaults.stringArray(forKey: heldKey) ?? []).filter { $0 != session } + [session]).suffix(300))
        var requests = defaults.dictionary(forKey: requestsKey) as? [String: String] ?? [:]
        requests[session] = outside ? "outside" : ownerRoom ? "ownerRoom" : ConversationPermission(sent).rawValue
        if requests.count > held.count {
            let keep = Set(held)
            requests = requests.filter { keep.contains($0.key) }
        }
        defaults.set(requests, forKey: requestsKey)
        defaults.set(held, forKey: heldKey)
    }

    static func peerPresets(_ defaults: UserDefaults) -> [String: String] {
        let cap = defaults.string(forKey: peerCapKey) ?? "workspace-write"
        let sent = defaults.dictionary(forKey: requestsKey) as? [String: String] ?? [:]
        return sent.mapValues { ConversationPermission.received($0 == "ownerRoom" ? "skip" : $0, cap: cap, outside: $0 == "outside") }
    }

    static var autoCommands: Bool { UserDefaults.standard.bool(forKey: autoCommandsKey) }
    static var autoSerious: Bool { UserDefaults.standard.bool(forKey: autoSeriousKey) }
    static var peerCap: String { UserDefaults.standard.string(forKey: peerCapKey) ?? "workspace-write" }

    /// Earlier builds kept these choices under 手机操控 › 确认方式 and 电脑任务, and had
    /// 跳过权限时仍要我确认 › 发消息、发邮件、打电话 and 付款和发送要刷脸. Until 2026-12-27 that section had 付款、下单、删除, which
    /// spoke for conversations in 跳过权限 alone: whoever had it off is asked again until they turn on 自动允许, which reaches further.
    static func migrate(_ defaults: UserDefaults = .standard) {
        for key in ["permissionConfirmMoney", "phoneConfirmMode", "macTaskAutoAllow", "permissionConfirmOutward", "permissionOwnerForSerious"] {
            defaults.removeObject(forKey: key)
        }
        SkipMove.migrate(defaults)
    }
}

/// 全自动 was a second switch beside the preset until 2026-12-21, kept here per conversation. What was on becomes
/// 跳过权限: the engine gives each conversation the preset once it has it in memory, treats it as skipping until then,
/// and says so (`skipMoved`), which ends the wait here (Embedded/engine/permission.cjs).
enum SkipMove {
    private static let sessionsKey = AppProfile.key("skipMoveSessions")
    private static let mainKey = AppProfile.key("skipMoveMain")

    static func migrate(_ defaults: UserDefaults) {
        let oldSessions = AppProfile.key("fullAutoSessions"), oldMain = AppProfile.key("fullAutoMain")
        var sessions = Set(defaults.stringArray(forKey: oldSessions) ?? [])
        var main = defaults.bool(forKey: oldMain)
        defaults.removeObject(forKey: oldSessions)
        defaults.removeObject(forKey: oldMain)
        if !sessions.isEmpty { defaults.set(sessions.sorted(), forKey: sessionsKey) }
        guard main else { return }
        defaults.set(true, forKey: mainKey)
    }

    /// The line that tells the engine whether 跳过权限 still asks about paying, ordering and deleting (the model asks in
    /// chat for such a step the app cannot ask about on screen), and which conversations are still to be moved.
    static func engineLine(_ defaults: UserDefaults = .standard) -> String {
        var body: [String: Any] = ["confirmMoney": !defaults.bool(forKey: PermissionSettings.autoSeriousKey),
                                   "autoCommands": defaults.bool(forKey: PermissionSettings.autoCommandsKey),
                                   "onePreset": defaults.bool(forKey: PermissionSettings.onePresetKey),
                                   "peerPresets": PermissionSettings.peerPresets(defaults),
                                   "ownerRooms": (defaults.dictionary(forKey: PermissionSettings.requestsKey) ?? [:])
                                       .compactMap { ($0.value as? String) == "ownerRoom" ? $0.key : nil }.sorted(),
                                   "heldSessions": defaults.stringArray(forKey: PermissionSettings.heldKey) ?? [],
                                   "skipMove": defaults.stringArray(forKey: sessionsKey) ?? [],
                                   "skipMoveMain": defaults.bool(forKey: mainKey)]
        // Someone who never turned it on is told nothing about it.
        if let on = defaults.object(forKey: PermissionSettings.autoSeriousKey) as? Bool { body["autoSerious"] = on }
        let data = (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    /// The engine gave `session` the preset.
    static func moved(_ session: String, main: Bool, _ defaults: UserDefaults = .standard) {
        if main { defaults.removeObject(forKey: mainKey) }
        let left = (defaults.stringArray(forKey: sessionsKey) ?? []).filter { $0 != session }
        if left.isEmpty { defaults.removeObject(forKey: sessionsKey) } else { defaults.set(left, forKey: sessionsKey) }
    }
}

/// The one rule for whether a native step asks, and the one way it asks.
enum PermissionCenter {
    enum Answer: Equatable { case allow, ask }

    static func decide(_ level: RiskLevel, _ permission: ConversationPermission,
                       autoSerious: Bool = PermissionSettings.autoSerious) -> Answer {
        if level >= .money { return autoSerious ? .allow : .ask }
        return permission == .skip ? .allow : .ask
    }

    /// Whether 自动允许 › 付款、删除和登录授权 holds for the turn that asks as `owner`: outside members require a live phone grant.
    @MainActor static func autoSerious(for owner: UUID) -> Bool {
        guard PermissionSettings.autoSerious else { return false }
        return true
    }
    static func approvesCommand(_ name: String, enabled: Bool = PermissionSettings.autoCommands) -> Bool {
        enabled && ["bash", "pwsh", "python"].contains(name)
    }

    /// A serious step went ahead unasked: 确认记录 has it all the same.
    @MainActor static func passed(_ step: String, owner: UUID) {
    }

    /// Native tools all report the same answer, including when a pending request is cancelled.
    @MainActor
    static func authorize(_ step: String, level: RiskLevel, permission: ConversationPermission,
                          owner: UUID) async throws {
        try Task.checkCancellation()
        let answer = await check(step, level: level, permission: permission, owner: owner)
        try Task.checkCancellation()
        switch answer {
        case .allowed: return
        case .denied: throw AppleData.Failure.denied
        case .timedOut: throw AppleData.Failure.confirmTimeout
        case .unavailable: throw AppleData.Failure.confirmUnavailable
        }
    }

    /// Asks only when `decide` says so. `offerAll`: the question in Pallas Agent also offers 「这一轮都允许」.
    @MainActor
    static func check(_ step: String, level: RiskLevel, permission: ConversationPermission, owner id: UUID,
                      offerAll: Bool = false) async -> (outcome: PhoneConfirmation.Outcome, all: Bool) {
        switch decide(level, permission, autoSerious: autoSerious(for: id)) {
        case .allow:
            if level >= .money { passed(step, owner: id) }
            return (.allowed, false)
        case .ask: return await PhoneConfirmation.shared.ask(step, owner: id, offerAll: offerAll, persistentLowRisk: level == .change)
        }
    }

    @MainActor
    static func check(_ step: String, level: RiskLevel, permission: ConversationPermission, owner id: UUID) async -> PhoneConfirmation.Outcome {
        await check(step, level: level, permission: permission, owner: id, offerAll: false).outcome
    }
}
