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
    /// 跳过权限 (danger-full-access): only what 「跳过权限时仍要我确认」 keeps asks.
    case skip
    /// 全自动: nothing asks but the Apple account.
    case fullAuto = "full-auto"

    /// `auto` and `approval` are what older engines sent.
    init(_ value: String?, auto: Bool? = nil, approval: String? = nil) {
        if let value, let known = Self(rawValue: value) { self = known }
        else if auto == true { self = .fullAuto }
        else if approval == "never" { self = .skip }
        else { self = .ask }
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
    /// 跳过权限时仍要我确认 › 付款、下单、删除.
    static let confirmMoneyKey = "permissionConfirmMoney"
    /// 跳过权限时仍要我确认 › 发消息、发邮件、打电话.
    static let confirmOutwardKey = "permissionConfirmOutward"
    /// 付款和发送要刷脸: allowing a sending or paying step needs the device owner.
    static let ownerKey = "permissionOwnerForSerious"
    /// 其他设备在本机: the widest preset a paired device's task gets here.
    static let peerCapKey = "permissionPeerCap"

    static var confirmMoney: Bool { UserDefaults.standard.object(forKey: confirmMoneyKey) as? Bool ?? true }
    static var confirmOutward: Bool { UserDefaults.standard.object(forKey: confirmOutwardKey) as? Bool ?? false }
    static var ownerForSerious: Bool { UserDefaults.standard.bool(forKey: ownerKey) }
    static var peerCap: String { UserDefaults.standard.string(forKey: peerCapKey) ?? "workspace-write" }

    /// Earlier builds kept these choices under 手机操控 › 确认方式 and 电脑任务.
    static func migrate(_ defaults: UserDefaults = .standard) {
        if let mode = defaults.string(forKey: "phoneConfirmMode") {
            switch mode {
            case "faceID": defaults.set(true, forKey: ownerKey)
            case "auto":
                defaults.set(false, forKey: confirmMoneyKey)
                defaults.set(false, forKey: confirmOutwardKey)
            default: break
            }
            defaults.removeObject(forKey: "phoneConfirmMode")
        }
        defaults.removeObject(forKey: "macTaskAutoAllow")
    }
}

/// The one rule for whether a native step asks, and the one way it asks.
enum PermissionCenter {
    enum Answer: Equatable {
        case allow
        /// `owner`: allowing needs Face ID or the passcode.
        case ask(owner: Bool)
    }

    static func decide(_ level: RiskLevel, _ permission: ConversationPermission,
                       confirmMoney: Bool = PermissionSettings.confirmMoney,
                       confirmOutward: Bool = PermissionSettings.confirmOutward,
                       owner: Bool = PermissionSettings.ownerForSerious) -> Answer {
        let serious = owner && level >= .outward
        if level == .account { return .ask(owner: serious) }
        switch permission {
        case .fullAuto: return .allow
        case .skip:
            switch level {
            case .change: return .allow
            case .outward: return confirmOutward ? .ask(owner: serious) : .allow
            default: return confirmMoney ? .ask(owner: serious) : .allow
            }
        case .ask: return .ask(owner: serious)
        }
    }

    #if os(iOS)
    /// Asks only when `decide` says so. `offerAll`: the question in Pallas Agent also offers 「这一轮都允许」.
    @MainActor
    static func check(_ step: String, level: RiskLevel, permission: ConversationPermission, owner id: UUID,
                      offerAll: Bool = false) async -> (outcome: PhoneConfirmation.Outcome, all: Bool) {
        switch decide(level, permission) {
        case .allow: return (.allowed, false)
        case .ask(let owner): return await PhoneConfirmation.shared.ask(step, owner: id, serious: owner, offerAll: offerAll, persistentLowRisk: level == .change)
        }
    }

    @MainActor
    static func check(_ step: String, level: RiskLevel, permission: ConversationPermission, owner id: UUID) async -> PhoneConfirmation.Outcome {
        await check(step, level: level, permission: permission, owner: id, offerAll: false).outcome
    }
    #endif
}
