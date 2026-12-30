import SwiftUI

enum HostPanel: String, Identifiable, CaseIterable {
    case details = "对话详情", deliverables = "产出的文件", models = "切换模型", files = "文件", workspaces = "文件夹", tasks = "自动化", terminal = "终端", export = "导出对话", bundles = "插件", skills = "技能", bots = "AI 团队", permission = "权限", jobs = "后台命令"
    var symbol: String {
        switch self {
        case .details: "info.circle"
        case .permission: "lock.shield"
        case .jobs: "gearshape.2"
        case .deliverables: "doc.on.doc"
        case .models: "cpu"
        case .files: "doc.text.magnifyingglass"
        case .workspaces: "folder"
        case .tasks: "calendar.badge.clock"
        case .terminal: "terminal"
        case .export: "archivebox"
        case .bundles: "puzzlepiece.extension"
        case .skills: "book"
        case .bots: "antenna.radiowaves.left.and.right"
        }
    }
    var id: Self { self }
}

struct HostPanelView: View {
    let panel: HostPanel
    let chat: Conversation
    let host: Harness
    /// 由外壳推入：已经在根导航栈里，用系统的返回。
    var pushed = false
    /// Back to the chat itself, past every page above it; without it the panel only closes.
    var showChat: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if pushed { page } else { NavigationStack { page } }
    }

    private var page: some View {
        content
        .sheet(isPresented: Binding(get: { chat.interactions.first != nil }, set: { _ in })) {
            if let event = chat.interactions.first {
                ScrollView { HostInteractionView(event: event, chat: chat).id(event["eventId"] as? String).padding() }
                    .scrollDismissesKeyboard(.interactively)
                    .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
                    .interactiveDismissDisabled()
            }
        }
        .navigationTitle(panel.rawValue.localized)
        .toolbar { if !pushed { ToolbarItem { Button("完成") { dismiss() } } } }
    }

    /// The chat in view again: past every page this one was opened from, where the shell says how.
    private func backToChat() { if let showChat { showChat() } else { dismiss() } }


    @ViewBuilder private var content: some View {
        if panel == .details {
            SessionDetailsView(chat: chat, host: host, initial: .trajectory) { dismiss() }
        } else {
            switch panel {
            case .bots: BotPanel(host: host) { id in backToChat(); Task { await chat.openSession(id, bot: true) } }
            case .deliverables: HostDeliverablesView(chat: chat, host: host)
            case .bundles: HostPluginsScreen(host: host)
            case .tasks: HostTasks(host: host) { id in dismiss(); Task { await chat.openSession(id) } }
            case .terminal: TerminalPanel(host: host)
            case .permission: HostPermissionView(host: host)
            case .jobs: HostJobsView(host: host)
            case .workspaces: HostWorkspacesView(host: host, chat: chat)
            case .files: WorkspaceBrowserPage(chat: chat, host: host)
            case .export: SessionExportView(chat: chat, host: host)
            case .skills: SkillsPage(host: host, chat: chat, backToChat: backToChat)
            // 切换模型 is a sheet of its own (`HostModelSheet`).
            default: EmptyView()
            }
        }
    }
}

// MARK: - 插件

/// One `pluginManager/listBundles` row.
struct HostPluginBundle: Identifiable {
    enum Group { case installed, official, onDemand, hidden }
    let raw: Object
    /// The bundle is listed by the engine on this iPhone, where some official bundles cannot run.
    var onPhone = false
    var id: String { name }
    var name: String { raw["name"] as? String ?? "" }
    var official: Bool { raw["official"] as? Bool == true }
    var installed: Bool { raw["installed"] as? Bool == true }
    var enabled: Bool { raw["enabled"] as? Bool == true }
    var optional: Bool { raw["optional"] as? Bool == true }
    var removable: Bool { raw["removable"] as? Bool == true }
    var availability: String { raw["availability"] as? String ?? "profile" }
    var version: String? { raw["version"] as? String }
    var source: String? { raw["source"] as? String }
    var readOnlyReason: String? { raw["readOnlyReason"] as? String }
    var installSpec: String? { (raw["installTarget"] as? Object)?["spec"] as? String }
    var meta: Object? { raw["meta"] as? Object }
    var title: String { HostPanelFormat.localized(meta?["title"]) ?? name }
    var summary: String? { HostPanelFormat.localized(meta?["description"]) ?? raw["description"] as? String }
    var components: [String] {
        (raw["rows"] as? [Object] ?? []).map { HostPanelFormat.localized(($0["meta"] as? Object)?["title"]) ?? $0["moduleName"] as? String ?? "" }
    }
    var isOnDemand: Bool { official && !installed && availability == "missing" && installSpec != nil }
    var switchable: Bool { readOnlyReason == nil && (installed || optional) }
    var group: Group {
        if official && PluginPolicy.hiddenOfficial.contains(name) { return .hidden }
        // Left out only while off: one switched on earlier keeps its switch, so it can be turned off.
        if official, !enabled, PluginPolicy.uselessHere.contains(name) || onPhone && PluginPolicy.phoneUnsupported.contains(name) { return .hidden }
        if installed { return official ? .official : .installed }
        if optional { return .official }
        if isOnDemand { return .onDemand }
        if raw["error"] is Object, enabled, !official { return .installed }
        return .hidden
    }
    var errorText: String {
        guard let error = raw["error"] as? Object else { return installed && availability == "missing" ? String(localized: "插件文件缺失，重新安装可修复") : "" }
        switch error["code"] as? String {
        case "not-bundle": return String(localized: "这不是能用的插件，没有启用")
        case "incompatible-version": return String(localized: "和当前版本不匹配，没有启用。更新插件后再试")
        default: return String(localized: "没能启用。卸载后重新安装试试")
        }
    }
    /// The raw code and diagnostic behind `errorText`, for the folded 详情.
    var errorDetail: String? { (raw["error"] as? Object).flatMap(HostPluginStore.detail) }
}

/// One market entry from dshfind's format-1 index.
struct HostMarketPlugin: Identifiable, Hashable {
    let name: String
    let title: String
    let summary: String?
    let author: String?
    let category: String?
    let featured: Bool
    let webOnly: Bool
    let version: String
    let spec: String
    let registry: String?
    let homepage: String?
    let repository: String?
    let haystack: String
    var id: String { name }

    /// `owner/repo` of its plugin market page, lowercased.
    var pageKey: String? {
        guard case .page(let owner, let repo)? = homepage.flatMap(URL.init(string:)).flatMap(PluginShareCode.web) else { return nil }
        return (owner + "/" + repo).lowercased()
    }

    /// `github.com/owner/repo` of its repository, lowercased.
    var repositoryKey: String? {
        guard var text = repository?.lowercased() else { return nil }
        for prefix in ["git+", "https://", "http://", "www."] where text.hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)) }
        if text.hasSuffix("/") { text.removeLast() }
        if text.hasSuffix(".git") { text.removeLast(4) }
        return text
    }
}

/// The market catalog: categories and every plugin.
struct HostMarketCatalog {
    static let index = URL(string: "https://api.dshfind.com/market/dsh-index.json")!
    let categories: [(id: String, title: String)]
    let plugins: [HostMarketPlugin]

    static func fetch() async throws -> Self {
        var request = URLRequest(url: index, timeoutInterval: 30)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: request) }
        catch { throw HostError((error as? URLError)?.code == .timedOut ? String(localized: "连接超时，请稍后重试") : String(localized: "连不上插件市场，请检查网络")) }
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
            throw HostError(String(localized: "插件市场暂时打不开，请稍后重试"))
        }
        guard data.count <= 32 * 1024 * 1024, let root = try? JSONSerialization.jsonObject(with: data) as? Object,
              root["format"] as? Int == 1, let rows = root["plugins"] as? [Object] else { throw HostError(String(localized: "插件市场暂时打不开，请稍后重试")) }
        return parse(root, rows)
    }

    /// The version npm tags `latest`, or nil when npm does not answer in time.
    static func npmLatest(_ name: String) async -> String? {
        guard let url = URL(string: "https://registry.npmjs.org/" + name.replacingOccurrences(of: "/", with: "%2F") + "/latest") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let manifest = try? JSONSerialization.jsonObject(with: data) as? Object,
              manifest["name"] as? String == name, let version = manifest["version"] as? String,
              version.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil else { return nil }
        return version
    }

    private static let webCategories: Set<String> = ["ui", "skin", "skins", "theme", "themes", "client", "clients", "web", "webui", "web-ui"]

    /// `newer`: npm versions (by package name) to offer instead of the index's when they are newer.
    static func parse(_ root: Object, _ rows: [Object], newer: [String: String] = [:]) -> Self {
        let declared = ((root["metadata"] as? Object)?["categories"] as? Object) ?? [:]
        var categories: [(id: String, title: String)] = []
        for (id, value) in declared {
            if let title = HostPanelFormat.localized((value as? Object)?["title"]) { categories.append((id, title)) }
        }
        var seen = Set<String>()
        var plugins: [HostMarketPlugin] = []
        for row in rows {
            guard let name = row["name"] as? String, !name.isEmpty, seen.insert(name).inserted else { continue }
            let versions = (row["versions"] as? [Object] ?? []).compactMap { entry -> (String, Object)? in
                guard let version = entry["version"] as? String, let source = entry["source"] as? Object else { return nil }
                return (version, source)
            }.sorted { $0.0.compare($1.0, options: .numeric) == .orderedDescending }
            guard let (indexedVersion, source) = versions.first else { continue }
            var version = indexedVersion
            if let latest = newer[name], source["type"] as? String == "npm",
               latest.compare(version, options: .numeric) == .orderedDescending { version = latest }
            let spec: String
            switch source["type"] as? String {
            case "npm": spec = name + "@" + version
            case "git":
                guard let url = source["url"] as? String, url.hasPrefix("https://"), let commit = source["commit"] as? String else { continue }
                spec = "git+" + (url.hasSuffix(".git") ? url : url + ".git") + "#" + commit + ((source["path"] as? String).map { "&path:/" + $0 } ?? "")
            default: continue
            }
            if PluginPolicy.notOffered.contains(name) { continue }
            let meta = row["metadata"] as? Object ?? [:]
            let category = meta["category"] as? String
            let labels = meta["labels"] as? [String] ?? []
            let title = HostPanelFormat.localized(row["title"]) ?? name
            let summary = HostPanelFormat.localized(row["description"])
            let keywords = meta["keywords"] as? [String] ?? []
            let author = row["author"] as? String
            let web = (category.map { webCategories.contains($0.lowercased()) } ?? false)
                || name.range(of: #"(?:client-ui|web-ui|webui|(?:^|[-/])(?:themes?|skins?)(?:-|$))"#, options: .regularExpression) != nil
            let haystack = ([name, title, summary ?? "", author ?? ""] + keywords).joined(separator: "\n").lowercased()
            plugins.append(HostMarketPlugin(name: name, title: title, summary: summary, author: author, category: category,
                                            featured: labels.contains("featured"), webOnly: web, version: version, spec: spec,
                                            registry: source["registry"] as? String, homepage: row["homepage"] as? String,
                                            repository: (row["repository"] as? Object)?["url"] as? String, haystack: haystack))
        }
        let used = Set(plugins.compactMap(\.category))
        return Self(categories: categories.filter { used.contains($0.id) }.sorted { $0.title < $1.title }, plugins: plugins)
    }
}

/// Shared state of the 插件 page: the host's bundles, the market and running installs.
@MainActor
final class HostPluginStore: ObservableObject {
    static let inventoryChanged = Notification.Name("PallasHostPluginInventoryChanged")
    let host: Harness
    @Published var bundles: [HostPluginBundle]?
    @Published var listError: String?
    @Published var market: HostMarketCatalog?
    @Published var marketError: String?
    @Published var working: Set<String> = []
    @Published var notice: String?
    @Published var failures: [String: String] = [:]
    /// The raw code and diagnostic behind a failure, shown folded under 详情.
    @Published var details: [String: String] = [:]
    /// Why an install spec cannot go on this host, read from its package.json; "" when it can.
    @Published private(set) var refusals: [String: String] = [:]
    private var checking: Set<String> = []
    private var staging: [String: Task<PluginPackage.Staged, Error>] = [:]
    private var cancelledInstalls: Set<String> = []
    private var installs: [String: String] = [:]
    private static var activeChanges: [ObjectIdentifier: Set<String>] = [:]

    var stagesOnlinePackages: Bool {
        host.usesEmbeddedEngine
    }

    init(host: Harness) { self.host = host }

    private func beginChange(_ name: String) -> Bool {
        guard Self.activeChanges[ObjectIdentifier(host), default: []].insert(name).inserted else { return false }
        working.insert(name)
        return true
    }

    private func endChange(_ name: String) {
        let key = ObjectIdentifier(host)
        Self.activeChanges[key]?.remove(name)
        if Self.activeChanges[key]?.isEmpty == true { Self.activeChanges[key] = nil }
        working.remove(name)
    }

    func refresh() async {
        do {
            let value = try await host.rpcValue("pluginManager/listBundles", args: [:])
            let phone = stagesOnlinePackages
            bundles = (value as? [Object] ?? []).map { HostPluginBundle(raw: $0, onPhone: phone) }
            listError = nil
        } catch {
            if bundles == nil { listError = HostError.explain(error) } else { notice = String(localized: "刷新失败：") + error.localizedDescription }
        }
    }

    private func refreshAfterChange() async {
        await refresh()
        NotificationCenter.default.post(name: Self.inventoryChanged, object: self)
    }

    func loadMarket() async {
        marketError = nil
        do { market = try await HostMarketCatalog.fetch() } catch { marketError = error.localizedDescription }
    }

    func bundle(named name: String) -> HostPluginBundle? { bundles?.first { $0.name == name } }

    /// Why `spec` cannot be installed, from its package.json; nil when it can or could not be read
    /// (the install checks again). Remembered per spec.
    func refusal(spec: String, registry: String? = nil) async -> String? {
        if let known = refusals[spec] { return known.isEmpty ? nil : known }
        guard let manifest = try? await PluginPolicy.manifest(spec: spec, registry: registry) else { return nil }
        let refusal = PluginPolicy.refusal(manifest)
        refusals[spec] = refusal ?? ""
        return refusal
    }

    /// Starts reading a market row's package.json; the list drops the row if the app would refuse it.
    func check(_ plugin: HostMarketPlugin) {
        guard refusals[plugin.spec] == nil, checking.insert(plugin.spec).inserted else { return }
        Task {
            _ = await refusal(spec: plugin.spec, registry: plugin.registry)
            checking.remove(plugin.spec)
        }
    }

    /// The plugin manager's refusal in words a person can act on. The code and the
    /// diagnostic are `detail`'s, never part of this sentence.
    nonisolated static func explain(_ error: Object) -> String {
        switch error["code"] as? String {
        case "incompatible-version": return String(localized: "这个插件和当前版本不匹配。换一个版本，或更新后再装。")
        case "not-bundle": return String(localized: "这不是 Pallas Agent 能用的插件。请到插件市场里找。")
        case "unsupported-platform": return String(localized: "这个插件不支持这台设备。")
        case "already-installed", "ambiguous-install": return String(localized: "这台设备已经装了同名插件。先卸载旧的再装。")
        case "invalid-spec": return String(localized: "安装来源无效。请从插件市场重新安装。")
        case "management-required": return String(localized: "这台设备的插件由管理员统一管理，这里改不了。请联系管理员。")
        case "bundle-in-use", "stop-profile": return String(localized: "插件正在使用中。等相关对话结束后再试。")
        case "not-removable": return String(localized: "这个插件是自带的，不能卸载。")
        default: return String(localized: "没能完成。请稍后重试。")
        }
    }

    /// The refusal's code and diagnostic as they came, for the folded 详情.
    nonisolated static func detail(_ error: Object) -> String? {
        let parts = [error["code"] as? String, error["diagnostic"] as? String]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    /// A market plugin that cannot run in this device's own engine; shown as 需要电脑 instead of 安装.
    /// One already installed keeps its status, so it can still be updated or removed.
    func needsComputer(_ plugin: HostMarketPlugin) -> Bool {
        stagesOnlinePackages && !PluginPolicy.worksOnDevice.contains(plugin.name) && status(of: plugin) == nil
    }

    /// `installed`, `update` or nil (not installed).
    func status(of plugin: HostMarketPlugin) -> String? {
        guard let bundle = bundles?.first(where: { $0.name == plugin.name && ($0.installed || $0.availability == "profile") }) else { return nil }
        if let installed = bundle.version, plugin.version.compare(installed, options: .numeric) == .orderedDescending { return "update" }
        return "installed"
    }

    private func outcome(_ result: Object, done: String) -> String {
        if let error = result["error"] as? Object { return Self.explain(error) }
        switch result["application"] as? String {
        case "restart-required":
            return done + (host.usesEmbeddedEngine ? String(localized: "，重新打开 Pallas Agent 后生效") : String(localized: "，重启电脑上的服务后生效"))
        case "failed": return String(localized: "没能完成。请稍后重试。")
        case "cancelled": return String(localized: "已取消安装")
        default: return done
        }
    }

    func setEnabled(_ bundle: HostPluginBundle, _ on: Bool) async {
        guard beginChange(bundle.name) else { return }
        defer { endChange(bundle.name) }
        do {
            let result = try await host.rpc("pluginManager/setBundleEnabled", args: ["name": bundle.name, "enabled": on])
            if result["error"] != nil || ["restart-required", "failed"].contains(result["application"] as? String ?? "") {
                notice = outcome(result, done: on ? String(localized: "已启用「\(bundle.title)」") : String(localized: "已停用「\(bundle.title)」"))
            }
        } catch { notice = HostError.explain(error) }
        await refreshAfterChange()
    }

    /// The desktop Harness can update versioned registry packages directly.
    func needsReplacing(_ name: String, spec: String? = nil) -> Bool {
        guard bundle(named: name)?.installed == true, host.usesEmbeddedEngine else { return false }
        return true
    }

    /// `replacing` removes the installed version first (the person agreed to that); the new
    /// version is downloaded and checked before the old one goes.
    func install(name: String, title: String, spec: String, registry: String?, replacing: Bool = false, expectedIntegrity: String? = nil) async {
        guard beginChange(name) else { return }
        failures[name] = nil; details[name] = nil
        defer { endChange(name) }
        cancelledInstalls.remove(name)
        defer { staging[name] = nil; cancelledInstalls.remove(name) }
        if let refusal = await PluginPolicy.refusal(spec: spec, registry: registry) { failures[name] = refusal; return }
        guard !cancelledInstalls.contains(name) else { failures[name] = String(localized: "已取消安装"); return }
        let replace = needsReplacing(name, spec: spec)
        if replace, !replacing { failures[name] = Self.explain(["code": "already-installed"]); return }
        var spec = spec, registry = registry
        // 本机引擎起不了 pnpm：App 下载并暂存，引擎按已构建目录导入。
        var staged: URL?
        if stagesOnlinePackages, !spec.hasPrefix("/") {
            let download = Task { [spec, registry, expectedIntegrity] in
                try await PluginDownload.stage(spec: spec, registry: registry, expectedIntegrity: expectedIntegrity)
            }
            staging[name] = download
            do { staged = try await download.value.folder }
            catch {
                if cancelledInstalls.contains(name) { failures[name] = String(localized: "已取消安装"); return }
                failures[name] = error.localizedDescription
                details[name] = (error as? PluginDownload.Failure)?.code
                return
            }
            spec = staged!.path; registry = nil
        }
        defer { if let staged { try? FileManager.default.removeItem(at: staged) } }
        guard !cancelledInstalls.contains(name) else { failures[name] = String(localized: "已取消安装"); return }
        let localPath = spec.hasPrefix("/")
        var enabled = true
        if replace {
            let removal = try? await host.rpc("pluginManager/removeBundle", args: ["name": name])
            guard let removal, removal["error"] == nil, ["applied", "restart-required"].contains(removal["application"] as? String ?? "") else {
                failures[name] = String(localized: "没能卸载旧版本。请稍后重试。")
                details[name] = (removal?["error"] as? Object).flatMap(Self.detail)
                return
            }
        }
        let request = UUID().uuidString
        installs[name] = request
        var options: Object = ["enabled": enabled, "requestId": request]
        if !localPath { options["saveExact"] = true }
        if let registry { options["registry"] = registry }
        var result: Object?
        do { result = try await host.rpc("pluginManager/installBundle", args: ["spec": spec, "options": options]) }
        catch let error as HostError where error.code != nil {
            failures[name] = String(localized: "没能安装。请稍后重试。")
            details[name] = [error.code, error.message, error.detail].compactMap { $0 }.joined(separator: "\n")
        }
        catch {
            // The answer was lost (a timeout): ask the Host for the running install's result.
            result = try? await host.rpc("pluginManager/waitForInstall", args: ["requestId": request])
            if result == nil { failures[name] = error.localizedDescription }
        }
        installs[name] = nil
        if let result {
            reportInstall(result, name: name, title: title)
        }
        // The sentence's translations carry the space their language puts between sentences.
        if replace, failures[name] != nil { failures[name] = (failures[name] ?? "") + String(localized: "旧版本已卸载，可以重新安装。") }
        await refreshAfterChange()
    }

    private func reportInstall(_ result: Object, name: String, title: String) {
        let text = outcome(result, done: String(localized: "已安装「\(title)」"))
        if result["error"] != nil || result["application"] as? String == "failed" {
            failures[name] = text
            details[name] = (result["error"] as? Object).flatMap(Self.detail)
        } else { notice = text }
    }

    func cancel(_ name: String) async {
        guard let request = installs[name] else { cancelledInstalls.insert(name); staging[name]?.cancel(); return }
        _ = try? await host.rpc("pluginManager/cancelInstall", args: ["requestId": request])
    }

    func remove(_ bundle: HostPluginBundle) async {
        guard beginChange(bundle.name) else { return }
        defer { endChange(bundle.name) }
        do {
            let result = try await host.rpc("pluginManager/removeBundle", args: ["name": bundle.name])
            notice = outcome(result, done: String(localized: "已卸载「\(bundle.title)」"))
        } catch { notice = String(localized: "没能卸载。请稍后重试。") }
        await refreshAfterChange()
    }
}

/// The letter avatar of a plugin.
private struct PluginAvatar: View {
    let title: String
    var size: CGFloat = 40
    var body: some View {
        Text(String(title.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
            .font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(Color.accentColor)
            .frame(width: size, height: size).background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: size * 0.26))
            .accessibilityHidden(true)
    }
}

/// A plugin failure in words, with the raw code and diagnostic folded under 详情.
struct PluginFailureText: View {
    let message: String
    var detail: String? = nil
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(message).foregroundStyle(.red)
            if let detail, !detail.isEmpty {
                DisclosureGroup("详情", isExpanded: $expanded) {
                    Text(verbatim: detail).font(.caption.monospaced()).foregroundStyle(ChatColors.muted).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.font(.caption).foregroundStyle(ChatColors.muted)
            }
        }
    }
}

private struct PluginBadge: View {
    let label: String
    var body: some View {
        Text(label).font(.caption2.weight(.medium)).foregroundStyle(Color.accentColor)
            .padding(.horizontal, 6).padding(.vertical, 1.5)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
    }
}

/// 插件: 已安装 (third-party bundles, then 官方, toggle only) and 插件市场; + in the toolbar
/// adds one from a link, a file or a QR code.
struct HostPluginsScreen: View {
    let host: Harness
    private enum Tab: String { case installed = "已安装", market = "插件市场" }
    @StateObject private var store: HostPluginStore
    /// Set right before the page is shown to land on 插件市场 (设置 › 手机操控 › 去插件市场).
    static var startOnMarket = false
    /// With it: what the market's search field starts with, to have one plugin in front.
    static var startQuery = ""
    @State private var tab: Tab
    @State private var query: String
    @FocusState private var searchFocused: Bool
    @State private var category: String?
    @State private var opened: String?
    @State private var marketDetail: HostMarketPlugin?
    @State private var adding = false
    /// Starts the phone-control setup in the chat, from 手机操控's page once it is installed here.
    private let startPhoneSetup: (() -> Void)?

    init(host: Harness, initialBundle: String? = nil, startPhoneSetup: (() -> Void)? = nil) {
        self.host = host
        self.startPhoneSetup = startPhoneSetup
        _store = StateObject(wrappedValue: HostPluginStore(host: host))
        _tab = State(initialValue: Self.startOnMarket ? .market : .installed)
        _query = State(initialValue: Self.startOnMarket ? Self.startQuery : "")
        _opened = State(initialValue: initialBundle)
        Self.startOnMarket = false
        Self.startQuery = ""
    }

    var body: some View {
        VStack(spacing: 0) {
            rows
        }
        .background(ChatColors.page.ignoresSafeArea())
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { Task { await reload() } } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("刷新")
            }
            ToolbarItem(placement: .topBarTrailing) { addButton }
        }
        .sheet(isPresented: $adding) {
            PluginAddSheet(host: host, store: store) { name in adding = false; opened = name }
        }
        .refreshable { await reload() }
        .task { await store.refresh() }
        .task(id: tab) {
            guard tab == .market else { return }
            if store.market == nil { await store.loadMarket() }
            // The top of the list is read up front, so it opens without rows that then disappear.
            for plugin in store.market?.plugins.filter({ !$0.webOnly }).prefix(40) ?? [] where store.status(of: plugin) == nil { store.check(plugin) }
        }
        .navigationTitle("插件")
        .navigationDestination(item: $opened) { HostPluginBundleDetail(store: store, name: $0, startPhoneSetup: startPhoneSetup) }
        .navigationDestination(item: $marketDetail) { HostMarketPluginDetail(store: store, plugin: $0, startPhoneSetup: startPhoneSetup) }
    }

    private var rows: some View {
        List {
            Section { tabs }.listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 8, trailing: 4))
            if let notice = store.notice { Section { Text(notice).font(.callout) }.listRowBackground(ChatColors.chip) }
            switch tab {
            case .installed: installed
            case .market: marketRows
            }
        }.groupedList().scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }

    private var tabs: some View {
        Picker("插件", selection: $tab) {
            Text(Tab.installed.rawValue.localized).tag(Tab.installed)
            Text(Tab.market.rawValue.localized).tag(Tab.market)
        }.pickerStyle(.segmented).accessibilityIdentifier("pluginsTabs")
    }

    private var addButton: some View {
        Button { adding = true } label: { Label("添加插件", systemImage: "plus") }.accessibilityIdentifier("pluginAdd")
    }

    private func reload() async {
        store.notice = nil
        if tab == .installed { await store.refresh() } else { await store.loadMarket(); await store.refresh() }
    }

    @ViewBuilder private var installed: some View {
        if let bundles = store.bundles {
            let mine = bundles.filter { $0.group == .installed }
            let official = bundles.filter { $0.group == .official } + bundles.filter { $0.group == .onDemand }
            if mine.isEmpty {
                Section {
                    HostEmptyState(symbol: "puzzlepiece.extension", title: String(localized: "还没装第三方插件"),
                                   action: (String(localized: "逛逛插件市场"), { tab = .market }))
                }.listRowBackground(Color.clear)
            } else {
                Section("已安装") { ForEach(mine) { bundleRow($0) } }.listRowBackground(ChatColors.chip)
            }
            if !official.isEmpty {
                Section { ForEach(official) { bundleRow($0) } } header: { Text("官方") }.listRowBackground(ChatColors.chip)
            }
        } else if let error = store.listError {
            Section {
                HostEmptyState(symbol: "exclamationmark.triangle", title: String(localized: "没能读取插件列表"), message: error, action: (String(localized: "重试"), { Task { await store.refresh() } }))
            }.listRowBackground(Color.clear)
        } else {
            Section { ProgressView("正在读取插件…").frame(maxWidth: .infinity) }.listRowBackground(Color.clear)
        }
    }

    private func bundleRow(_ bundle: HostPluginBundle) -> some View {
        let listed = store.market?.plugins.first { $0.name == bundle.name }
        let update = listed.map { store.status(of: $0) == "update" } ?? false
        let error = bundle.errorText
        let busy = store.working.contains(bundle.name)
        let line = busy ? String(localized: "安装中") : !error.isEmpty ? error : [bundle.version, bundle.summary].compactMap { $0 }.joined(separator: " · ")
        return NavigationLink { HostPluginBundleDetail(store: store, name: bundle.name, startPhoneSetup: startPhoneSetup) } label: {
            HStack(spacing: 12) {
                PluginAvatar(title: bundle.title)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(verbatim: bundle.title).font(.body.weight(.medium)).foregroundStyle(ChatColors.ink).lineLimit(1)
                        if bundle.official { PluginBadge(label: String(localized: "官方")) }
                        if update { PluginBadge(label: String(localized: "有更新")) }
                    }
                    if !line.isEmpty { Text(verbatim: line).font(.caption).foregroundStyle(error.isEmpty ? ChatColors.muted : Color.red).lineLimit(2) }
                }
                Spacer(minLength: 6)
                if busy { ProgressView() }
                else if bundle.isOnDemand {
                    Text("安装").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 12).padding(.vertical, 5).background(Color.accentColor.opacity(0.14), in: Capsule())
                } else if bundle.switchable {
                    Toggle(bundle.title, isOn: Binding(get: { bundle.enabled }, set: { on in Task { await store.setEnabled(bundle, on) } }))
                        .labelsHidden()
                }
            }
        }.accessibilityIdentifier("pluginBundle-" + bundle.name)
    }

    @ViewBuilder private var marketRows: some View {
        Section {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(ChatColors.muted)
                TextField("搜索插件", text: $query).noAutomaticCapitalization().autocorrectionDisabled()
                    .focused($searchFocused).submitLabel(.search)
                    .onSubmit { searchFocused = false }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(ChatColors.muted) }
                        .buttonStyle(.plain).accessibilityLabel("清除")
                }
            }
        }.listRowBackground(ChatColors.chip)
        if let market = store.market {
            let terms = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
            let matching = market.plugins.filter { plugin in
                (category == nil || plugin.category == category) && (terms.isEmpty || terms.allSatisfy { plugin.haystack.contains($0) })
            }
            // A plugin whose package.json the app refuses (an interface plugin) leaves the list once read.
            let shown = matching.filter { !$0.webOnly && (store.status(of: $0) != nil || store.refusals[$0.spec]?.isEmpty != false) }
            let trimmed = query.trimmingCharacters(in: .whitespaces)
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip(String(localized: "全部"), selected: category == nil) { category = nil }
                        ForEach(market.categories.filter { item in market.plugins.contains { $0.category == item.id && !$0.webOnly } }, id: \.id) { item in
                            chip(item.title, selected: category == item.id) { category = category == item.id ? nil : item.id }
                        }
                    }.padding(.vertical, 2)
                }
            }.listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
            if shown.isEmpty {
                Section {
                    HostEmptyState(symbol: "magnifyingglass", title: trimmed.isEmpty ? String(localized: "这个分类下没有插件") : String(localized: "没有找到「\(trimmed)」"))
                }.listRowBackground(Color.clear)
            } else {
                Section("全部") {
                    ForEach(Array(shown.prefix(300))) { plugin in marketRow(plugin) }
                }.listRowBackground(ChatColors.chip)
            }
        } else if let error = store.marketError {
            Section {
                HostEmptyState(symbol: "exclamationmark.triangle", title: String(localized: "没能打开插件市场"), message: error, action: (String(localized: "重试"), { Task { await store.loadMarket() } }))
            }.listRowBackground(Color.clear)
        } else {
            Section { ProgressView("正在打开插件市场…").frame(maxWidth: .infinity) }.listRowBackground(Color.clear)
        }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.subheadline).padding(.horizontal, 12).padding(.vertical, 6)
                .foregroundStyle(selected ? ChatColors.onAccent : ChatColors.ink)
                .background(selected ? Color.accentColor : ChatColors.chip, in: Capsule())
                .overlay(Capsule().strokeBorder(ChatColors.line, lineWidth: selected ? 0 : 0.6))
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func marketRow(_ plugin: HostMarketPlugin) -> some View {
        let status = store.status(of: plugin)
        let failed = store.failures[plugin.name]
        let line = failed.map { $0 + String(localized: " · 点开查看") } ?? [plugin.author, plugin.summary].compactMap { $0 }.joined(separator: " · ")
        let computer = store.needsComputer(plugin)
        let label = store.working.contains(plugin.name) ? String(localized: "安装中") : computer ? String(localized: "需要电脑") : status == "installed" ? String(localized: "已安装") : status == "update" ? String(localized: "更新") : String(localized: "安装")
        let tint: Color = status == "installed" || computer ? ChatColors.muted : .accentColor
        return Button {
            // iOS remembers the first responder when pushing the detail and restores it on Back.
            searchFocused = false
            SidePanels.dismissKeyboard()
            marketDetail = plugin
        } label: {
            HStack(spacing: 12) {
                PluginAvatar(title: plugin.title)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(verbatim: plugin.title).font(.body.weight(.medium)).foregroundStyle(ChatColors.ink).lineLimit(1)
                        if plugin.featured { PluginBadge(label: String(localized: "推荐")) }
                    }
                    if !line.isEmpty { Text(verbatim: line).font(.caption).foregroundStyle(failed == nil ? ChatColors.muted : Color.red).lineLimit(2) }
                }
                Spacer(minLength: 6)
                Text(label).font(.caption.weight(.semibold)).foregroundStyle(tint)
                    .padding(.horizontal, 12).padding(.vertical, 5).background(tint.opacity(0.13), in: Capsule())
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).onAppear { if status == nil { store.check(plugin) } }
    }
}

/// 插件详情 of an installed (or on-demand) bundle.
struct HostPluginBundleDetail: View {
    @ObservedObject var store: HostPluginStore
    let name: String
    var startPhoneSetup: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var removing = false

    var body: some View {
        SettingsList {
            if let bundle = store.bundle(named: name) {
                let listed = store.market?.plugins.first { $0.name == name }
                let update = listed.flatMap { store.status(of: $0) == "update" ? $0 : nil }
                let busy = store.working.contains(name)
                Section {
                    HStack(spacing: 14) {
                        PluginAvatar(title: bundle.title, size: 64)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: bundle.title).font(.title3.weight(.semibold)).lineLimit(2)
                            HStack(spacing: 4) {
                                if bundle.official { PluginBadge(label: String(localized: "官方")) }
                                if update != nil { PluginBadge(label: String(localized: "有更新")) }
                            }
                        }
                    }
                    if let summary = bundle.summary { Text(verbatim: summary).font(.callout).textSelection(.enabled) }
                    if !bundle.errorText.isEmpty {
                        PluginFailureText(message: bundle.errorText, detail: bundle.errorDetail)
                    }
                }.listRowBackground(Color.clear)
                if bundle.switchable {
                    Section {
                        Toggle("启用", isOn: Binding(get: { bundle.enabled }, set: { on in Task { await store.setEnabled(bundle, on) } }))
                            .disabled(busy)
                    }.listRowBackground(ChatColors.chip)
                }
                if bundle.enabled { Section { PluginSettingsLinks(host: store.host, bundle: bundle) }.listRowBackground(ChatColors.chip) }
                Section {
                    if let version = bundle.version { LabeledContent("版本", value: version) }
                    if let update {
                        NavigationLink { HostMarketPluginDetail(store: store, plugin: update, startPhoneSetup: startPhoneSetup) } label: { LabeledContent("有更新", value: update.version) }
                    }
                }.listRowBackground(ChatColors.chip)
                if bundle.isOnDemand, let spec = bundle.installSpec {
                    Section {
                        Button(busy ? "安装中…" : "安装") {
                            Task { await store.install(name: name, title: bundle.title, spec: spec, registry: nil) }
                        }.disabled(busy).frame(maxWidth: .infinity)
                    }.listRowBackground(ChatColors.chip)
                } else if bundle.removable {
                    Section {
                        Button("卸载", role: .destructive) { removing = true }.disabled(busy).frame(maxWidth: .infinity)
                    }.listRowBackground(ChatColors.chip)
                }
                if let failure = store.failures[name] { Section { PluginFailureText(message: failure, detail: store.details[name]) } }
                Section {
                    DisclosureGroup("更多信息") {
                        LabeledContent("包名") { Text(verbatim: bundle.name).font(.caption.monospaced()).textSelection(.enabled) }
                        if let source = bundle.source { LabeledContent("来源") { Text(verbatim: source).font(.caption).textSelection(.enabled) } }
                        if !bundle.components.isEmpty {
                            LabeledContent("组件") { Text(verbatim: bundle.components.joined(separator: String(localized: "、"))).font(.caption) }
                        }
                    }
                }.listRowBackground(ChatColors.chip)
            } else {
                Section { HostEmptyState(symbol: "puzzlepiece.extension", title: String(localized: "插件已不在这台设备上")) }.listRowBackground(Color.clear)
            }
        }
        .navigationTitle("插件详情").inlineNavigationTitle()
        .toolbar { ToolbarItem(placement: .primaryAction) { shareButton } }
        .task { if store.market == nil { await store.loadMarket() } }
        .confirmationDialog("卸载「\(store.bundle(named: name)?.title ?? name)」？", isPresented: $removing, titleVisibility: .visible) {
            Button("卸载", role: .destructive) {
                guard let bundle = store.bundle(named: name) else { return }
                Task {
                    await store.remove(bundle)
                    if store.bundle(named: name) == nil { dismiss() }
                }
            }
        } message: { Text("插件会从这台设备上移除，它保存的数据和设置不会删除。") }
    }

    /// A market plugin goes as its market page; one only this device has goes as a package file.
    /// Official bundles come with every install, so they have nothing to share.
    @ViewBuilder private var shareButton: some View {
        if let bundle = store.bundle(named: name), !bundle.official {
            if let listed = store.market?.plugins.first(where: { $0.name == name }) {
                PluginShareButton(plugin: listed)
            } else if let home = store.host.localEngineHome, bundle.installed, bundle.availability == "profile" {
                LocalPluginShare(name: name, home: home)
            }
        }
    }
}

/// Shares a market plugin's page link, which the recipient pastes into 添加插件.
struct PluginShareButton: View {
    let plugin: HostMarketPlugin
    var body: some View {
        ShareLink(item: PluginShareCode.shareURL(plugin), subject: Text(verbatim: plugin.title), message: Text(verbatim: plugin.title)) {
            Label("分享", systemImage: "square.and.arrow.up")
        }.accessibilityIdentifier("pluginShare")
    }
}

/// 插件详情 of a market entry: what it is, where it comes from, 安装 / 更新到 x.
struct HostMarketPluginDetail: View {
    @ObservedObject var store: HostPluginStore
    let plugin: HostMarketPlugin
    var startPhoneSetup: (() -> Void)? = nil
    /// nil while checking; "" when it may be installed.
    @State private var refusal: String?
    @State private var confirmingReplace = false

    var body: some View {
        let status = store.status(of: plugin)
        let installed = store.bundle(named: plugin.name)
        let busy = store.working.contains(plugin.name)
        SettingsList {
            Section {
                HStack(spacing: 14) {
                    PluginAvatar(title: plugin.title, size: 64)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: plugin.title).font(.title3.weight(.semibold)).lineLimit(2)
                        if let author = plugin.author { Text(verbatim: author).font(.caption).foregroundStyle(ChatColors.muted) }
                        HStack(spacing: 4) {
                            if plugin.featured { PluginBadge(label: String(localized: "推荐")) }
                            if status == "update" { PluginBadge(label: String(localized: "有更新")) }
                        }
                    }
                }
                if let summary = plugin.summary { Text(verbatim: summary).font(.callout).textSelection(.enabled) }
            }.listRowBackground(Color.clear)
            Section {
                LabeledContent("版本", value: plugin.version)
                if let version = installed?.version { LabeledContent("已装版本", value: version) }
                if let homepage = plugin.homepage, let url = URL(string: homepage), url.scheme == "https" { Link("主页", destination: url) }
            }.listRowBackground(ChatColors.chip)
            if let failure = store.failures[plugin.name] { Section { PluginFailureText(message: failure, detail: store.details[plugin.name]) } }
            else if let refusal, !refusal.isEmpty, status != "installed" { Section { Text(refusal).foregroundStyle(.red) } }
            Section {
                if busy {
                    HStack {
                        ProgressView(); Text("安装中…"); Spacer()
                        Button("取消") { Task { await store.cancel(plugin.name) } }
                    }
                } else if status == "installed" {
                    Text("已安装").foregroundStyle(ChatColors.muted).frame(maxWidth: .infinity)
                } else if store.needsComputer(plugin) {
                    Text("需要电脑").foregroundStyle(ChatColors.muted).frame(maxWidth: .infinity)
                } else if refusal == nil {
                    ProgressView().frame(maxWidth: .infinity)
                } else if refusal?.isEmpty == false {
                    Text("不能安装").foregroundStyle(ChatColors.muted).frame(maxWidth: .infinity)
                } else {
                    Button(status == "update" ? "更新到 \(plugin.version)" : store.failures[plugin.name] != nil ? "重试安装" : "安装") {
                        if store.needsReplacing(plugin.name, spec: plugin.spec) { confirmingReplace = true }
                        else { Task { await store.install(name: plugin.name, title: plugin.title, spec: plugin.spec, registry: plugin.registry) } }
                    }.frame(maxWidth: .infinity)
                }
            }.listRowBackground(ChatColors.chip)
            Section {
                DisclosureGroup("更多信息") {
                    LabeledContent("包名") { Text(verbatim: plugin.name).font(.caption.monospaced()).textSelection(.enabled) }
                    LabeledContent("来源", value: plugin.spec.hasPrefix("git+") ? "Git" : "npm")
                    if let repository = plugin.repository, let url = URL(string: repository), url.scheme == "https" { Link("代码仓库", destination: url) }
                }
            }.listRowBackground(ChatColors.chip)
        }
        .navigationTitle("插件详情").inlineNavigationTitle()
        .confirmationDialog("更新「\(plugin.title)」？", isPresented: $confirmingReplace, titleVisibility: .visible) {
            Button("卸载旧版本并安装") {
                Task { await store.install(name: plugin.name, title: plugin.title, spec: plugin.spec, registry: plugin.registry, replacing: true) }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("会先卸载旧版本，再安装新版本。插件保存的数据和设置会保留。") }
        .toolbar { ToolbarItem(placement: .primaryAction) { PluginShareButton(plugin: plugin) } }
        .task { refusal = await PluginPolicy.refusal(spec: plugin.spec, registry: plugin.registry) ?? "" }
    }
}

