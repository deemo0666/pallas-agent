import SwiftUI

/// One selectable preset from `permissionPresets/catalog`.
struct PermissionOption: Identifiable, Equatable {
    let value: String
    let name: String
    let detail: String?
    var id: String { value }

    init(value: String, name: String = "", detail: String? = nil) {
        self.value = value; self.name = name; self.detail = detail
    }

    init?(_ object: Object) {
        guard let value = object["value"] as? String, !value.isEmpty else { return nil }
        self.init(value: value, name: object["name"] as? String ?? "", detail: object["description"] as? String)
    }

    /// The official names of the built-in presets, after Claude Code's permission modes; others keep the host's name.
    var title: String {
        switch value {
        case "read-only": String(localized: "询问权限")
        case "workspace-write": String(localized: "自动接受编辑")
        case "danger-full-access": String(localized: "跳过权限")
        case "auto": String(localized: "自动模式")
        case "custom": String(localized: "自定义")
        default: name.isEmpty ? value : name
        }
    }

    var hint: String? {
        switch value {
        case "read-only", "workspace-write", "danger-full-access", "auto": nil
        default: detail.flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    /// Presets that stop asking before commands run need a confirmation first.
    @MainActor var risk: (title: String, body: String, action: String)? {
        switch value {
        case "danger-full-access": Self.skipRisk
        case "auto": (String(localized: "开启自动模式？"), String(localized: "每次操作由 AI 判断放不放行，可能误判。"), String(localized: "开启自动模式"))
        default: nil
        }
    }

    /// Turning on 跳过权限 says what goes ahead, and what still asks (自动允许, PermissionSettings).
    @MainActor static var skipRisk: (title: String, body: String, action: String) {
        var body = String(localized: "所有对话里，执行命令、改动文件（包括授权文件夹里的文件）、替你联系别人、交给电脑或其他设备，都直接做，中途不再问你。")
        body += !PermissionSettings.autoSerious ? String(localized: "付款、下单、删除仍会问你。") : String(localized: "付款、下单、删除也不再问你。")
        return (String(localized: "开启跳过权限？"), body, String(localized: "开启跳过权限"))
    }
}

/// What the 权限 page shows: the presets, the session's current one and the
/// default for new sessions, all as the host reports them.
struct HostPermissionState: Equatable {
    static let namespace = "permission"

    var options: [PermissionOption]
    var defaultOptions: [PermissionOption]
    /// `permission.defaultPreset`, else the catalog's default.
    var hostDefault: String
    /// The session's `permissions` projection; nil without a session.
    var current: String?
    /// Revision of the `permission` namespace; nil when the host can't write it.
    var revision: Int?
    /// The stored default is the session-only Auto preset, which the catalog refuses.
    var invalidDefault: Bool

    static func read(_ host: Harness, session: String?) async throws -> Self {
        let described = try? await host.rpc("settings/describe", args: [:])
        let section = (described?["namespaces"] as? [Object])?.first { $0["ns"] as? String == namespace }
        let stored = (section?["value"] as? Object)?["defaultPreset"] as? String
        var options: [PermissionOption] = [], defaults: [PermissionOption] = [], catalogDefault = ""
        var invalid = false
        do {
            let catalog = try await host.rpc("permissionPresets/catalog", args: [:])
            options = (catalog["options"] as? [Object] ?? []).compactMap(PermissionOption.init)
            // Older catalogs omit defaultOptions. Auto is a session-only preset.
            if let list = catalog["defaultOptions"] as? [Object] { defaults = list.compactMap(PermissionOption.init) }
            else { defaults = options.filter { $0.value != "auto" } }
            catalogDefault = catalog["defaultPreset"] as? String ?? ""
        } catch {
            // Earlier clients could store Auto as the default; the catalog then fails.
            // Keep the explicit reset reachable instead of a dead page.
            guard stored == "auto" else { throw error }
            invalid = true
        }
        var current: String?
        if let session, !session.isEmpty {
            let projections = try? await host.call("session/projections", ["sessionId": session])
            current = ((projections?["values"] as? Object)?["permissions"] as? Object)?["currentValue"] as? String
        }
        let writable = described?["writable"] as? Bool != false
        return Self(options: options, defaultOptions: defaults, hostDefault: stored ?? catalogDefault, current: current,
                    revision: writable ? section?["revision"] as? Int : nil, invalidDefault: invalid)
    }

    /// One choice for every conversation: the default for new ones, which on this device's own engine the others follow
    /// (PermissionSettings.onePreset). On a computer it reaches new conversations and the one that is open.
    @MainActor @discardableResult
    static func choose(_ value: String, on host: Harness, session: String?) async throws -> Self {
        let before = try await read(host, session: nil)
        // Auto belongs to one conversation: the catalog refuses it as the default.
        if let revision = before.revision, before.defaultOptions.contains(where: { $0.value == value }) {
            _ = try await host.rpc("settings/mutate", args: ["ns": namespace, "expectedRevision": revision,
                                                             "ops": [["op": "set", "path": ["defaultPreset"], "value": value]]])
            if EmbeddedEngine.shared.owns(host) {
                UserDefaults.standard.set(true, forKey: PermissionSettings.onePresetKey)
                EmbeddedEngine.shared.permissionChanged()
            }
        }
        if let session { try await set(value, in: session, on: host) }
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(300)) }
            let state = try await read(host, session: session)
            if (session == nil ? state.hostDefault : state.current) == value { return state }
        }
        throw HostError(String(localized: "权限没有换成你选的，重新加载后再看。"))
    }

    /// `/permission <preset>` for one conversation.
    static func set(_ value: String, in session: String, on host: Harness) async throws {
        let reply = try await host.rpc("commands/execute", args: ["agentId": session, "line": "/permission " + value,
                                                                  "submittedAttachments": [] as [Any]])
        let result = reply["result"] as? Object
        guard result?["kind"] as? String == "success" else {
            throw HostError((result?["text"] as? String).flatMap { $0.isEmpty ? nil : String(localized: "切换失败：") + $0 } ?? String(localized: "权限没有切换成功。"))
        }
    }
}

/// 权限: the preset, one choice for every conversation (HostPermissionState.choose). Without a host it says so.
struct HostPermissionView: View {
    let host: Harness?
    var hostLabel: String? = nil
    @State private var state: HostPermissionState?
    @State private var note: String?
    @State private var busy = false
    @State private var confirming: PermissionOption?
    @State private var folderCount: Int?
    @AppStorage(AuthorizedFolders.bookmarksKey) private var folderBookmarks = Data()
    @AppStorage(PermissionSettings.peerCapKey) private var peerCap = "workspace-write"
    /// What the app itself asks about and authorized folders belong to the engine running on this iPhone.
    private var local: Bool { host.map { EmbeddedEngine.shared.owns($0) } ?? true }

    private var session: String? { host.flatMap { $0.sessionID.isEmpty ? nil : $0.sessionID } }

    var body: some View {
        Form {
            if host == nil {
                OfflineMessage().listRowBackground(Color.clear)
            } else if let note {
                Section {
                    Text(note).foregroundStyle(.red).accessibilityIdentifier("permissionIssue")
                    Button("重新加载") { Task { await load() } }
                }.listRowBackground(ChatColors.chip)
            }
            if let state {
                if state.invalidDefault {
                    Section {
                        Label("新对话的默认权限已失效", systemImage: "lock.shield")
                        if state.revision != nil { Button("恢复默认") { resetDefault() }.accessibilityIdentifier("permissionResetDefault") }
                    }.listRowBackground(ChatColors.chip)
                } else {
                    Section {
                        ForEach(session == nil ? state.defaultOptions : state.options) { option in
                            row(option, selected: option.value == chosen(state), id: "permissionPreset-" + option.value) { request(option) }
                                .disabled(session == nil && state.revision == nil)
                        }
                    } footer: {
                        if state.revision == nil { Text("这台设备不允许改新对话的权限。") }
                    }.listRowBackground(ChatColors.chip)
                }
            } else if note == nil, host != nil {
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
            if local {
                AutoAllowSection()
            } else {
                NavigationLink { HostPermissionView(host: nil) } label: { Text("本机") }
                    .accessibilityIdentifier("permissionLocal")
            }
            if local {
            }
            Section {
                NavigationLink { ConnectorsPage() } label: { Text("日历与邮箱") }
                    .accessibilityIdentifier("permissionConnectors")
                if let host {
                    NavigationLink { McpServersPage(host: host) } label: { Text(verbatim: "MCP") }
                        .accessibilityIdentifier("permissionMCP")
                }
                NavigationLink { PrivacySettingsPage(host: host, hostLabel: hostLabel) } label: { Text("隐私与分享") }
                    .accessibilityIdentifier("permissionPrivacy")
                if local {
                    NavigationLink { AuthorizedFoldersPage() } label: {
                        LabeledContent("授权文件夹", value: folderCount.map { String(localized: "\($0) 个") } ?? "")
                    }.accessibilityIdentifier("permissionFolders")
                }
            } header: { Text("文件和账号") }.listRowBackground(ChatColors.chip)
            if local {
            }
            SystemAccessSection(host: local ? host : nil)
        }
        .disabled(busy)
        .settingsPage(String(localized: "权限"))
        .task { await load() }
        .task(id: folderBookmarks) {
            if local { folderCount = (try? await AuthorizedFolders.shared.grants())?.count }
        }
        .alert(confirming?.risk?.title ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
               presenting: confirming) { option in
            Button(option.risk?.action ?? String(localized: "开启"), role: .destructive) { apply(option) }
            Button("取消", role: .cancel) {}
        } message: { option in Text(option.risk?.body ?? "") }
    }

    private func choice(_ title: String, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(verbatim: title).foregroundStyle(ChatColors.ink)
                Spacer(minLength: 8)
                Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(.tint).opacity(selected ? 1 : 0)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier(id)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func row(_ option: PermissionOption, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: option.title).foregroundStyle(ChatColors.ink)
                    if let hint = option.hint { Text(verbatim: hint).font(.caption).foregroundStyle(ChatColors.muted).lineLimit(2) }
                }
                Spacer(minLength: 8)
                Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(.tint).opacity(selected ? 1 : 0)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier(id)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Until the first choice for all of them, what the open conversation was given while each had its own.
    private func chosen(_ state: HostPermissionState) -> String {
        local && PermissionSettings.onePreset ? state.hostDefault : state.current ?? state.hostDefault
    }

    private func request(_ option: PermissionOption) {
        guard !busy else { return }
        if option.risk != nil { confirming = option } else { apply(option) }
    }

    /// Changes the preset and nothing else: which folders Pallas can reach is 文件 › 授权文件夹, chosen there.
    private func apply(_ option: PermissionOption) {
        confirming = nil
        guard let host else { return }
        busy = true; note = nil
        Task {
            defer { busy = false }
            do { state = try await HostPermissionState.choose(option.value, on: host, session: session) }
            catch { await load(); note = HostError.explain(error) }
        }
    }

    private func resetDefault() {
        guard let revision = state?.revision, let host, !busy else { return }
        busy = true; note = nil
        Task {
            defer { busy = false }
            do {
                _ = try await host.rpc("settings/mutate", args: ["ns": HostPermissionState.namespace, "expectedRevision": revision,
                                                                 "ops": [["op": "unset", "path": ["defaultPreset"]]]])
                await load()
            } catch { note = error.localizedDescription }
        }
    }

    private func load() async {
        guard let host else { return }
        do {
            state = try await HostPermissionState.read(host, session: session)
            note = nil
        } catch { if !Task.isCancelled { note = String(localized: "没能读取权限设置。") + error.localizedDescription } }
    }
}

/// 自动允许, for every conversation and room on this device, whatever its preset: commands (Embedded/engine/permission.cjs), and paying,
/// deleting and signing in or granting access (PermissionCenter). Turning one on asks first; off takes hold at once.
struct AutoAllowSection: View {
    private enum Which { case commands, serious }
    @AppStorage(PermissionSettings.autoCommandsKey) private var commands = false
    @AppStorage(PermissionSettings.autoSeriousKey) private var serious = false
    @State private var allowing: Which?

    var body: some View {
        Section {
            Toggle("运行命令", isOn: binding(.commands, $commands)).accessibilityIdentifier("permissionAutoCommands")
            Toggle("付款、删除和登录授权", isOn: binding(.serious, $serious)).accessibilityIdentifier("permissionAutoSerious")
        } header: { Text("自动允许") }.listRowBackground(ChatColors.chip)
            .alert(allowing == .commands ? "自动允许运行命令？" : "自动允许付款、删除和登录授权？",
                   isPresented: Binding(get: { allowing != nil }, set: { if !$0 { allowing = nil } }), presenting: allowing) { which in
                Button("打开", role: .destructive) {
                    if which == .commands { commands = true } else { serious = true }
                    FeatureUse.note(which == .commands ? "auto_commands" : "auto_serious")
                    EmbeddedEngine.shared.permissionChanged()
                }
                Button("取消", role: .cancel) {}
            } message: { which in
                Text(which == .commands ? "这台设备上所有对话和房间里的命令都不再问你，包括删除文件的命令。"
                     : seriousWarning)
            }
    }

    private var seriousWarning: LocalizedStringKey {
        "付款、下单、删除、登录和授权都不再问你。付出去的钱、删掉的东西可能找不回来。"
    }

    private func binding(_ which: Which, _ on: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { on.wrappedValue }, set: { new in
            if new { allowing = which; return }
            on.wrappedValue = false
            EmbeddedEngine.shared.permissionChanged()
        })
    }
}

