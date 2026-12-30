// 资料库 › 能力 › MCP：引擎自带的 MCP 管理（`mcp-manager` 插件行）。
//
// 服务器写在这个插件行的设置 `servers` 里（`settings/describe` / `settings/mutate`，namespace 就是行 id），
// 引擎改了设置就自己连上或断开；状态来自 `mcpManager/watch`（每次变化推一份完整列表），重连用
// `mcpManager/restart`。这里只添加 Streamable HTTP：手机上的引擎起不了子进程，stdio 跑不了；电脑上已有的
// stdio 服务器照样列出，可以停用、重连和删除。请求头的值存进引擎凭据（`credentials/set`），设置里只记
// `${credential:REF}`，删除服务器时一并清掉。要在网页上登录的服务器见 McpSignIn.swift，只在本机上有。

import SwiftUI

enum McpServers {
    static let namespace = "mcp-manager"
    /// The engine's `SERVER_NAME_PATTERN`: the name is also the tool prefix `mcp__<name>__…`.
    static let namePattern = /^[A-Za-z0-9_-]{1,32}$/
    private static let credentialToken = /\$\{credential:(MCP_[A-Za-z0-9_]+)\}/

    struct Entry: Identifiable {
        let name: String
        let transport: String
        let url: String
        let command: String
        let headerNames: [String]
        let enabled: Bool
        /// The entry as the user layer holds it; nil when it comes from a preset this page cannot remove.
        let own: Object?
        let value: Object
        var id: String { name }

        init(name: String, value: Object, own: Object?) {
            self.name = name
            self.value = value
            self.own = own
            transport = value["transport"] as? String ?? "streamable-http"
            url = value["url"] as? String ?? ""
            command = ([value["command"] as? String ?? ""] + (value["args"] as? [String] ?? [])).filter { !$0.isEmpty }.joined(separator: " ")
            headerNames = (value["headers"] as? Object ?? [:]).keys.sorted()
            enabled = value["enabled"] as? Bool ?? true
        }

        /// The engine credentials this page stored for the entry's headers.
        var credentialRefs: [String] {
            ((own ?? value)["headers"] as? Object ?? [:]).values.compactMap { $0 as? String }
                .flatMap { $0.matches(of: McpServers.credentialToken).map { String($0.1) } }
        }
    }

    struct Status: Equatable {
        let state: String
        let toolCount: Int?
        let lastError: String?

        /// `login`: how its sign-in stands (McpSignIn). It comes first: a connection can stand while the service turns every call away.
        init(_ raw: Object?, login: String? = nil) {
            let connection = raw?["state"] as? String ?? "connecting"
            let asks = connection != "disabled" && ["needed", "waiting"].contains(login)
            state = asks ? login! : connection
            toolCount = asks ? nil : (raw?["toolCount"] as? NSNumber)?.intValue
            lastError = asks ? nil : (raw?["lastError"] as? String) ?? ((raw?["result"] as? Object)?["cleanupError"] as? String)
        }

        var label: String {
            switch state {
            case "connected": String(localized: "已连接")
            case "connecting": String(localized: "正在连接")
            case "reconnecting": String(localized: "正在重连")
            case "failed": String(localized: "连接失败")
            case "disabled": String(localized: "已停用")
            case "waiting-credentials": String(localized: "缺少凭据")
            case "needed": String(localized: "需要登录")
            case "waiting": String(localized: "正在登录")
            default: String(localized: "已断开")
            }
        }

        var tone: Color? {
            switch state {
            case "connected": SettingsStyle.ok
            case "failed": .red
            case "reconnecting", "waiting-credentials", "needed", "waiting": SettingsStyle.warning
            default: nil
            }
        }
    }

    static func entries(_ document: ConfigDocument) -> [Entry] {
        let servers = document.value["servers"] as? Object ?? [:]
        let own = document.user["servers"] as? Object ?? [:]
        return servers.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.compactMap { name in
            guard let value = servers[name] as? Object else { return nil }
            return Entry(name: name, value: value, own: own[name] as? Object)
        }
    }

    /// A name from the address, for the name field until the person types one: `mcp.deepwiki.com` → `deepwiki`.
    static func suggestedName(for address: String, taken: Set<String>) -> String {
        guard let host = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines))?.host()?.lowercased() else { return "" }
        var labels = host.split(separator: ".").map(String.init)
        if labels.count > 1 { labels.removeLast() }
        let words = labels.filter { !["www", "mcp", "api"].contains($0) }
        let base = String((words.last ?? labels.first ?? "").map { $0.isLetter && $0.isASCII || $0.isNumber || $0 == "-" ? $0 : "-" }.prefix(28))
        guard !base.isEmpty else { return "" }
        var name = base, counter = 2
        while taken.contains(name) { name = base + "-\(counter)"; counter += 1 }
        return name
    }

    /// One `settings/mutate` against the current revision; a conflict reads again and retries once.
    @MainActor
    @discardableResult
    static func mutate(_ host: Harness, _ build: (ConfigDocument) throws -> [Object]) async throws -> ConfigDocument {
        var attempt = 0
        while true {
            guard let document = try await ConfigDocument.read(host, ns: namespace), let revision = document.revision else {
                throw HostError(String(localized: "这台设备不支持 MCP"))
            }
            guard document.writable else { throw HostError(String(localized: "这台设备的设置是只读的。")) }
            let ops = try build(document)
            do {
                let section = try await host.rpc("settings/mutate", args: ["ns": namespace, "ops": ops, "expectedRevision": revision])
                return ConfigDocument(section: section, writable: true)
            } catch let error as HostError where error.code == "settings/conflict" && attempt == 0 {
                attempt += 1
            }
        }
    }

    @MainActor
    static func add(_ host: Harness, name: String, url: String, headers: [(String, String)]) async throws {
        var stored: [String: String] = [:]
        var refs: [String] = []
        do {
            for (header, value) in headers {
                let ref = "MCP_" + (name + "_" + header).uppercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" }
                    + "_" + String(UUID().uuidString.prefix(6))
                _ = try await host.rpcValue("credentials/set", args: ["ref": ref, "value": value])
                refs.append(ref)
                stored[header] = "${credential:\(ref)}"
            }
            try await mutate(host) { document in
                guard (document.value["servers"] as? Object)?[name] == nil else { throw HostError(String(localized: "已有同名的服务器")) }
                return [["op": "set", "path": ["servers", name],
                         "value": ["transport": "streamable-http", "url": url, "headers": stored, "enabled": true] as Object]]
            }
        } catch {
            for ref in refs { _ = try? await host.rpcValue("credentials/unset", args: ["ref": ref]) }
            throw error
        }
    }

    @MainActor
    static func setEnabled(_ host: Harness, _ entry: Entry, _ on: Bool) async throws {
        try await mutate(host) { document in
            let servers = document.value["servers"] as? Object ?? [:]
            guard var value = ((document.user["servers"] as? Object)?[entry.name] ?? servers[entry.name]) as? Object else {
                throw HostError(String(localized: "这个服务器已经不在了"))
            }
            value["enabled"] = on
            return [["op": "set", "path": ["servers", entry.name], "value": value]]
        }
    }

    @MainActor
    static func remove(_ host: Harness, _ entry: Entry) async throws {
        try await mutate(host) { _ in [["op": "unset", "path": ["servers", entry.name]]] }
        for ref in entry.credentialRefs { _ = try? await host.rpcValue("credentials/unset", args: ["ref": ref]) }
        if host.usesEmbeddedEngine { await McpSignIn.shared.forget(entry.name) }
    }

    @MainActor
    static func restart(_ host: Harness, _ entry: Entry) async throws {
        _ = try await host.rpcValue("mcpManager/restart", args: ["name": entry.name])
    }
}

/// The servers and how each is doing; settings give the entries, `mcpManager/watch` the statuses.
@MainActor
final class McpServerModel: ObservableObject {
    let host: Harness
    @Published var document: ConfigDocument?
    @Published private var connections: [String: Object] = [:]
    @Published private(set) var logins: [String: String] = [:]
    /// The engine has no `mcp-manager` row (an older computer, or one with it turned off).
    @Published var unsupported = false
    @Published var issue: String?

    init(host: Harness) { self.host = host }

    var entries: [McpServers.Entry] { document.map(McpServers.entries) ?? [] }

    func status(_ entry: McpServers.Entry) -> McpServers.Status {
        McpServers.Status(connections[entry.name] ?? (entry.enabled ? nil : ["state": "disabled"]), login: logins[entry.name])
    }

    /// Which servers are there and how their connections stand, to know when to ask about the sign-ins again.
    var connected: [String: String] { connections.mapValues { $0["state"] as? String ?? "" } }

    /// Asked again whenever a connection or a sign-in stands otherwise. Another device's servers are signed in to there.
    func readLogins() async {
        guard host.usesEmbeddedEngine else { return }
        let read = await McpSignIn.shared.logins()
        if read != logins { logins = read }
    }

    func reload() async {
        do {
            document = try await ConfigDocument.read(host, ns: McpServers.namespace)
            unsupported = document == nil
            issue = nil
        } catch { if !Task.isCancelled { issue = HostError.explain(error) } }
    }

    /// Statuses until the page goes away. A name coming or going means the settings changed (here or elsewhere).
    func follow() async {
        var names: Set<String>?
        while !Task.isCancelled {
            do {
                let stream = try await host.stream("mcpManager/watch", args: [:])
                defer { stream.cancel() }
                while !Task.isCancelled {
                    let frame = try await stream.next()
                    guard let list = frame["items"] as? [Object] else { continue }
                    var next: [String: Object] = [:]
                    for item in list { if let name = item["name"] as? String { next[name] = item["status"] as? Object ?? [:] } }
                    connections = next
                    if names != nil && names != Set(next.keys) { await reload() }
                    names = Set(next.keys)
                }
            } catch {
                if Task.isCancelled || unsupported { return }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    func perform(_ action: () async throws -> Void) async -> Bool {
        do {
            try await action()
            issue = nil
            await reload()
            return true
        } catch {
            issue = HostError.explain(error)
            return false
        }
    }
}

struct McpServersPage: View {
    @StateObject private var model: McpServerModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var adding = false

    init(host: Harness) { _model = StateObject(wrappedValue: McpServerModel(host: host)) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if model.unsupported {
                    OfflineMessage(symbol: "server.rack", title: String(localized: "这台设备不支持 MCP"))
                } else if model.document == nil {
                    if let issue = model.issue {
                        OfflineMessage(symbol: "exclamationmark.triangle", title: String(localized: "没能读取设置"), detail: issue) { Task { await model.reload() } }
                    } else { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 36) }
                } else if model.entries.isEmpty {
                    HostEmptyState(symbol: "server.rack", title: String(localized: "还没有 MCP 服务器"),
                                   action: (String(localized: "添加服务器"), { adding = true }))
                        .accessibilityIdentifier("mcpEmpty")
                } else {
                    SettingsCard {
                        ForEach(Array(model.entries.enumerated()), id: \.element.id) { index, entry in
                            if index > 0 { SettingsDivider() }
                            NavigationLink { McpServerPage(model: model, name: entry.name) } label: {
                                let status = model.status(entry)
                                SettingsRowLabel(symbol: "nut", title: entry.name, value: status.label, dot: status.tone).padding(.horizontal, 16)
                            }.buttonStyle(SettingsRowStyle()).accessibilityIdentifier("mcpServer-" + entry.name)
                        }
                    }
                }
            }.padding(.horizontal, 16).padding(.top, 8)
                .frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .settingsPage("MCP")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            if model.document != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { adding = true } label: { LineGlyph(name: "plus", size: 20) }
                        .accessibilityLabel("添加服务器").accessibilityIdentifier("mcpAdd")
                }
            }
        }
        .sheet(isPresented: $adding) {
            NavigationStack { McpServerEditor(model: model) }
        }
        .task { await model.reload() }
        .task(id: scenePhase == .active) { if scenePhase == .active { await model.follow() } }
        .mcpLogins(model)
    }
}

/// One server: its address, the switch, reconnect and delete.
struct McpServerPage: View {
    @ObservedObject var model: McpServerModel
    let name: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var busy = false
    @State private var confirmingRemoval = false

    private var entry: McpServers.Entry? { model.entries.first { $0.name == name } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let entry {
                    let status = model.status(entry)
                    SettingsCard {
                        SettingsRowLabel(symbol: "nut", title: status.label, value: status.toolCount.map { String(localized: "工具") + " \($0)" },
                                         dot: status.tone, chevron: false).padding(.horizontal, 16).accessibilityIdentifier("mcpStatus")
                        if let error = status.lastError, status.state != "connected" {
                            Text(verbatim: error).font(.footnote).foregroundStyle(.red).lineLimit(4)
                                .padding(.horizontal, 16).padding(.bottom, 12).accessibilityIdentifier("mcpError")
                        }
                    }
                    if status.state == "needed" || status.state == "waiting" {
                        Button { signIn(entry) } label: {
                            Text("登录").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 34)
                        }.prominentButton().disabled(busy || status.state == "waiting")
                            .padding(.bottom, 12).accessibilityIdentifier("mcpSignIn")
                    }
                    SettingsCard {
                        if entry.transport == "stdio" {
                            detail(String(localized: "命令"), entry.command)
                        } else {
                            detail(String(localized: "地址"), entry.url)
                        }
                        ForEach(entry.headerNames, id: \.self) { header in
                            SettingsDivider(inset: 16)
                            LabeledContent { Text("已保存").foregroundStyle(ChatColors.muted) } label: { Text(verbatim: header) }
                                .padding(.horizontal, 16).frame(minHeight: SettingsStyle.rowHeight)
                        }
                    }
                    SettingsCard {
                        SettingsToggleRow(symbol: "check", title: String(localized: "启用"), isOn: Binding(
                            get: { entry.enabled }, set: { on in run { try await McpServers.setEnabled(model.host, entry, on) } }))
                            .padding(.horizontal, 16).disabled(busy).accessibilityIdentifier("mcpEnabled")
                        if entry.enabled {
                            SettingsDivider()
                            Button { run { try await McpServers.restart(model.host, entry) } } label: {
                                SettingsRowLabel(symbol: "retry", title: String(localized: "重新连接"), chevron: false).padding(.horizontal, 16)
                            }.buttonStyle(SettingsRowStyle()).disabled(busy).accessibilityIdentifier("mcpRestart")
                            if model.logins[name] == "done" {
                                SettingsDivider()
                                Button { signIn(entry) } label: {
                                    SettingsRowLabel(symbol: "key", title: String(localized: "重新登录"), chevron: false).padding(.horizontal, 16)
                                }.buttonStyle(SettingsRowStyle()).disabled(busy).accessibilityIdentifier("mcpSignInAgain")
                            }
                        }
                    }
                    if entry.own != nil {
                        SettingsCard {
                            Button { confirmingRemoval = true } label: {
                                SettingsRowLabel(symbol: "trash", title: String(localized: "删除服务器"), danger: true, chevron: false).padding(.horizontal, 16)
                            }.buttonStyle(SettingsRowStyle()).disabled(busy).accessibilityIdentifier("mcpRemove")
                        }
                    }
                    if let issue = model.issue {
                        Text(issue).font(.subheadline).foregroundStyle(.red).padding(.horizontal, 4).accessibilityIdentifier("mcpIssue")
                    }
                }
            }.padding(.horizontal, 16).padding(.top, 8)
                .frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .settingsPage(name)
        .navigationBarTitleDisplayMode(.large)
        .confirmationDialog(String(localized: "删除「\(name)」？"), isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                guard let entry else { return }
                run(leaving: true) { try await McpServers.remove(model.host, entry) }
            }
            Button("取消", role: .cancel) {}
        }
        .onAppear { model.issue = nil }
        // The list's own watch stops while this page covers it.
        .task(id: scenePhase == .active) { if scenePhase == .active { await model.follow() } }
        .mcpLogins(model)
    }

    private func detail(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.footnote.weight(.medium)).foregroundStyle(ChatColors.muted)
            Text(verbatim: value).textSelection(.enabled).lineLimit(3)
        }.padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func signIn(_ entry: McpServers.Entry) {
        run { try await McpSignIn.shared.signIn(entry.name) }
    }

    private func run(leaving: Bool = false, _ action: @escaping () async throws -> Void) {
        busy = true
        Task {
            let done = await model.perform(action)
            busy = false
            if done && leaving { dismiss() }
        }
    }
}

private extension View {
    /// Keeps the model's sign-ins as they stand while the page shows.
    func mcpLogins(_ model: McpServerModel) -> some View { modifier(McpLogins(model: model)) }
}

private struct McpLogins: ViewModifier {
    @ObservedObject var model: McpServerModel
    @ObservedObject private var sign = McpSignIn.shared

    func body(content: Content) -> some View {
        content.task(id: sign.revision) { await model.readLogins() }.task(id: model.connected) { await model.readLogins() }
    }
}

/// 添加服务器: name, address, request headers.
struct McpServerEditor: View {
    @ObservedObject var model: McpServerModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var nameEdited = false
    @State private var address = ""
    @State private var headers: [HeaderRow] = []
    @State private var saving = false
    @State private var issue: String?

    struct HeaderRow: Identifiable {
        let id = UUID()
        var name = ""
        var value = ""
    }

    private var trimmedAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var nameProblem: String? {
        guard !trimmedName.isEmpty, (try? McpServers.namePattern.wholeMatch(in: trimmedName)) == nil else { return nil }
        return String(localized: "名称只能用英文字母、数字、- 和 _，最多 32 个")
    }
    private var addressProblem: String? {
        guard !trimmedAddress.isEmpty else { return nil }
        guard let url = URL(string: trimmedAddress), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil else {
            return String(localized: "地址要以 http:// 或 https:// 开头")
        }
        return nil
    }
    private var canSave: Bool {
        !saving && !trimmedName.isEmpty && !trimmedAddress.isEmpty && nameProblem == nil && addressProblem == nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SettingsCard {
                    field(String(localized: "地址"), error: addressProblem) {
                        TextField(text: $address) { Text(verbatim: "https://") }
                            .urlKeyboard().noAutomaticCapitalization().autocorrectionDisabled().chatInput()
                            .accessibilityLabel("地址").accessibilityIdentifier("mcpAddress")
                            .onChange(of: address) { _, value in
                                if !nameEdited { name = McpServers.suggestedName(for: value, taken: Set(model.entries.map(\.name))) }
                            }
                    }
                    field(String(localized: "名称"), error: nameProblem) {
                        TextField("名称", text: Binding(get: { name }, set: { name = $0; nameEdited = true }))
                            .noAutomaticCapitalization().autocorrectionDisabled().chatInput()
                            .accessibilityIdentifier("mcpName")
                    }
                }
                SettingsCard(title: String(localized: "请求头")) {
                    ForEach($headers) { $row in
                        HStack(spacing: 8) {
                            VStack(spacing: 8) {
                                TextField(text: $row.name) { Text(verbatim: "Authorization") }
                                    .noAutomaticCapitalization().autocorrectionDisabled().chatInput()
                                    .accessibilityIdentifier("mcpHeaderName")
                                // Not a SecureField: with the name field above it iOS takes the pair for a login and offers to save a password.
                                TextField("值", text: $row.value)
                                    .noAutomaticCapitalization().autocorrectionDisabled().chatInput()
                                    .accessibilityIdentifier("mcpHeaderValue")
                            }
                            Button { headers.removeAll { $0.id == row.id } } label: {
                                Image(systemName: "minus.circle.fill").font(.title3).foregroundStyle(.red)
                            }.buttonStyle(.plain).accessibilityLabel("移除")
                        }.padding(.horizontal, 16).padding(.vertical, 10)
                        SettingsDivider(inset: 16)
                    }
                    Button { headers.append(HeaderRow()) } label: {
                        SettingsRowLabel(symbol: "plus", title: String(localized: "添加请求头"), chevron: false).padding(.horizontal, 16)
                    }.buttonStyle(SettingsRowStyle()).accessibilityIdentifier("mcpAddHeader")
                }
                if let issue {
                    Text(issue).font(.subheadline).foregroundStyle(.red).padding(.horizontal, 4).padding(.bottom, 12)
                        .accessibilityIdentifier("mcpEditorIssue")
                }
            }.padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .foregroundStyle(ChatColors.ink)
        .background(ChatColors.page.ignoresSafeArea())
        .navigationTitle("添加服务器").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(saving ? "正在保存…" : "保存") { save() }.disabled(!canSave).accessibilityIdentifier("mcpSave")
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private func field<Input: View>(_ label: String, error: String?, @ViewBuilder input: () -> Input) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.footnote.weight(.medium)).foregroundStyle(ChatColors.muted)
            input()
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }.padding(.horizontal, 16).padding(.vertical, 10)
    }

    private func save() {
        let pairs = headers.map { ($0.name.trimmingCharacters(in: .whitespacesAndNewlines), $0.value.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.0.isEmpty }
        saving = true; issue = nil
        Task {
            defer { saving = false }
            do {
                try await McpServers.add(model.host, name: trimmedName, url: trimmedAddress, headers: pairs)
                await model.reload()
                dismiss()
            } catch {
                issue = String(localized: "没能保存：") + HostError.explain(error)
            }
        }
    }
}
