// 添加插件：一个入口收下所有来源。
//
// 插件页右上角的「+」（HostPluginsScreen）和从外面打开的链接、文件都进 PluginAddSheet：
// 粘贴的文字或扫到的二维码交给 PluginShareCode.find 认（dshlocal 链接、插件市场页、npm 页、
// GitHub、分享码、包名），选的文件按类型分：分享文件读分享码，压缩包和文件夹先当插件包解开，
// 不是插件包再找技能。插件最后都落到同一张确认页，与插件市场共用 HostPluginStore 的安装流程。
// 本机引擎只接受暂存在 tmp/DSHPluginImport/<uuid> 的已构建目录，所以压缩包和文件夹由 App
// 解开或复制后暂存；远程主机没有把文件写进主机临时目录的接口，插件包只能装到本机。

import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import VisionKit
import AVFoundation
#endif

// MARK: - 添加插件

/// What the 添加插件 page starts from: something found in text or a link, or a file.
enum PluginAddInput: Equatable {
    case found(PluginShareCode.Found)
    case file(URL)
}

/// Paste a link, pick a file or folder, or scan a QR code; then the import page for what it holds.
struct PluginAddSheet: View {
    let host: Harness
    @ObservedObject var store: HostPluginStore
    let opened: (String) -> Void
    var initial: PluginAddInput? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var picking = false
    #if os(iOS)
    @State private var scanning = false
    #endif
    @State private var issue: String?
    @State private var plugin: SharedPlugin?
    @State private var package: PluginPackage.Staged?
    @State private var skills: SkillInstall.Staged?
    @State private var working = false
    @State private var note: String?

    /// Packages and folders install only into the engine this app runs itself.
    private var local: Bool { host.usesEmbeddedEngine }
    private var skillRoot: URL? { host.localEngineHome?.appending(path: "skills", directoryHint: .isDirectory) }

    private var fileTypes: [UTType] {
        let shares = [UTType(UTType.conversationIdentifier), .json, .plainText].compactMap { $0 }
        guard local else { return shares }
        return shares + [.folder, .zip, .gzip, UTType(filenameExtension: "tgz"), UTType(filenameExtension: "tar"),
                         UTType(filenameExtension: "skill"), .data].compactMap { $0 }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("粘贴链接", text: $text, axis: .vertical).lineLimit(1...4)
                        .noAutomaticCapitalization().autocorrectionDisabled().accessibilityIdentifier("pluginShareText")
                        .submitLabel(.go).onSubmit { read(text) }
                    Button("读取") { read(text) }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || working)
                    if PlatformPasteboard.hasText {
                        Button("从剪贴板读取") { if let value = PlatformPasteboard.text { text = value; read(value) } }.disabled(working)
                    }
                }
                Section {
                    Button { picking = true } label: { Label(local ? "选择文件或文件夹" : "选择文件", systemImage: "doc") }
                        .disabled(working).accessibilityIdentifier("pluginAddFile")
                    #if os(iOS)
                    if DataScannerViewController.isSupported {
                        Button { scanning = true } label: { Label("扫描二维码", systemImage: "qrcode.viewfinder") }.disabled(working)
                    }
                    #endif
                }
                if working { Section { ProgressView("正在查找…") } }
                if let note { Section { Label(note, systemImage: "checkmark.circle").foregroundStyle(SettingsStyle.ok) } }
                if let issue { Section { Text(issue).foregroundStyle(.red).accessibilityIdentifier("pluginShareIssue") } }
            }
            .navigationTitle("添加插件").inlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .navigationDestination(item: $plugin) { plugin in
                PluginShareImportView(plugin: plugin, host: host, store: store, opened: opened)
            }
            .navigationDestination(item: $package) { package in
                PluginPackageImportView(store: store, package: package, opened: opened)
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: fileTypes) { result in
                switch result {
                case .success(let url): openFile(url)
                case .failure(let error):
                    if (error as NSError).code != NSUserCancelledError { issue = String(localized: "没能读取这个文件。") }
                }
            }
            .sheet(item: $skills) { staged in
                if let skillRoot { SkillInstallSheet(root: skillRoot, initial: staged) { note = String(localized: "技能已装好。") } }
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $scanning) {
                PluginShareScanner { value in scanning = false; text = value; read(value) } cancel: { scanning = false }
            }
            #endif
            .task {
                switch initial {
                case .found(let found)?: resolve(found)
                case .file(let url)?: openFile(url)
                case nil: break
                }
            }
        }.desktopSheet(width: 550, height: 430)
    }

    private func read(_ raw: String) {
        guard !working else { return }
        guard let found = PluginShareCode.find(raw) else { issue = String(localized: "没认出插件链接。"); return }
        resolve(found)
    }

    private func resolve(_ found: PluginShareCode.Found) {
        issue = nil; note = nil
        if case .code(let code) = found {
            do { plugin = try PluginShareCode.decode(code) } catch { issue = error.localizedDescription }
            return
        }
        working = true
        Task {
            defer { working = false }
            do { try await lookUp(found) } catch { issue = error.localizedDescription }
        }
    }

    private func lookUp(_ found: PluginShareCode.Found) async throws {
        switch found {
        case .code:
            return
        case .market(let name):
            if let entry = try? await market().plugins.first(where: { $0.name == name }) { plugin = SharedPlugin(market: entry) }
            else { plugin = try await SharedPlugin.npmLatest(name) }
        case .page(let owner, let repo):
            let key = (owner + "/" + repo).lowercased()
            guard let entry = try await market().plugins.first(where: { $0.pageKey == key }) else {
                throw HostError(String(localized: "插件市场里没有这个插件。"))
            }
            plugin = SharedPlugin(market: entry)
        case .gitHub(let source):
            if let skillRoot, let staged = try? await SkillInstall.stage(gitHub: source, root: skillRoot) {
                if !staged.found.isEmpty { skills = staged; return }
                staged.discard()
            }
            let repo = "github.com/" + (source.owner + "/" + source.repo).lowercased()
            if let entry = try? await market().plugins.first(where: { $0.repositoryKey == repo }) { plugin = SharedPlugin(market: entry); return }
            throw HostError(skillRoot == nil ? String(localized: "这个链接里没有插件市场里的插件。") : String(localized: "这个链接里没有能装的插件或技能。"))
        }
    }

    private func market() async throws -> HostMarketCatalog {
        if let market = store.market { return market }
        await store.loadMarket()
        if let market = store.market { return market }
        throw HostError(store.marketError ?? String(localized: "没能打开插件市场。"))
    }

    /// Share files hold a code; anything else is unpacked as a plugin package, then searched for skills.
    private func openFile(_ url: URL) {
        issue = nil; note = nil
        if ["dshlocal", "json", "txt"].contains(url.pathExtension.lowercased()) {
            do { plugin = try PluginShareCode.decode(try PluginShareCode.readFile(url)) } catch { issue = error.localizedDescription }
            return
        }
        guard local else { issue = String(localized: "插件包只能装到本机。先切换到本机再导入。"); return }
        working = true
        let skillRoot = skillRoot
        Task {
            defer { working = false }
            do {
                package = try await Task.detached(priority: .userInitiated) { try PluginPackage.stage(url) }.value
            } catch {
                if let skillRoot, !url.hasDirectoryPath,
                   let staged = try? await Task.detached(priority: .userInitiated, operation: {
                       try SkillInstall.stage(archive: url, source: url.lastPathComponent, root: skillRoot)
                   }).value {
                    if !staged.found.isEmpty { skills = staged; return }
                    staged.discard()
                }
                issue = error.localizedDescription
            }
        }
    }
}

extension SharedPlugin {
    /// A market entry read as a share, so it goes through the same import page.
    init(market entry: HostMarketPlugin) {
        let git = entry.spec.hasPrefix("git+")
        self.init(name: entry.name, source: git ? (entry.spec.contains("github.com/") ? .github : .git) : .npm, spec: entry.spec,
                  version: entry.version, integrity: nil, title: entry.title, author: entry.author, summary: entry.summary)
    }
}

#if os(iOS)
private struct PluginShareScanner: View {
    let found: (String) -> Void
    let cancel: () -> Void
    @State private var authorized = false
    @State private var checked = false
    var body: some View {
        NavigationStack {
            Group {
                if authorized { QRScanner(found: found).ignoresSafeArea() }
                else if checked { Text("没有相机权限，扫不了码") }
                else { ProgressView() }
            }.task {
                authorized = await AVCaptureDevice.requestAccess(for: .video)
                checked = true
            }
                .navigationTitle("扫描二维码").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消", action: cancel) } }
        }
    }
}

private struct QRScanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    final class Delegate: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        init(_ found: @escaping (String) -> Void) { self.found = found }
        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let item) in addedItems {
                if let value = item.payloadStringValue { scanner.stopScanning(); found(value); break }
            }
        }
    }
    func makeCoordinator() -> Delegate { Delegate(found) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])])
        scanner.delegate = context.coordinator
        return scanner
    }
    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) { try? scanner.startScanning() }
}
#endif

// MARK: - 导入确认

/// What installing a share would do on the target host.
enum PluginSharePlan: Equatable {
    case install(spec: String)
    case upgrade(from: String, spec: String)
    case enable
    case unchanged
    case blocked(String)

    static func make(_ plugin: SharedPlugin, bundles: [HostPluginBundle], embedded: Bool) -> Self {
        let existing = bundles.first { $0.name == plugin.name }
        if plugin.source == .official {
            guard let existing else { return .blocked(String(localized: "这台设备没有这个官方插件。更新后再试。")) }
            if existing.group == .hidden { return .blocked(String(localized: "这个官方插件在这台设备上用不了。")) }
            if existing.enabled && (existing.installed || existing.optional) { return .unchanged }
            if existing.isOnDemand, let spec = existing.installSpec { return .install(spec: spec) }
            return existing.switchable ? .enable : .blocked(String(localized: "这台设备的插件由管理员统一管理，这里改不了。"))
        }
        guard let spec = plugin.spec else { return .blocked(String(localized: "这个分享不完整，装不了。请让对方重新分享。")) }
        if let existing, existing.installed || existing.availability == "profile" {
            if let have = existing.version, let want = plugin.version, have == want { return .unchanged }
            if plugin.version == nil, existing.installSpec == spec || existing.source == spec { return .unchanged }
            return .upgrade(from: existing.version ?? "—", spec: spec)
        }
        if embedded, plugin.source != .npm { return .blocked(onlineRefusal) }
        return .install(spec: spec)
    }

    static let onlineRefusal = String(localized: "这个插件不能直接装到手机上。请在电脑上打包，再在「添加插件」里选这个插件包。")
}

struct PluginShareImportView: View {
    let plugin: SharedPlugin
    let host: Harness
    @ObservedObject var store: HostPluginStore
    let opened: (String) -> Void
    @State private var plan: PluginSharePlan?
    @State private var facts: NpmVersionFacts?
    @State private var issue: String?
    @State private var done = false
    /// A failure the store kept from an earlier attempt elsewhere is not this page's to show.
    @State private var attempted = false
    @State private var confirmingReplace: PluginSharePlan?

    private var targetLabel: String {
        if host.usesEmbeddedEngine { return String(localized: "本机") }
        return host.origin.host.map { $0 + (host.origin.port.map { ":\($0)" } ?? "") } ?? String(localized: "当前设备")
    }

    var body: some View {
        let busy = store.working.contains(plugin.name)
        Form {
            Section {
                HStack(spacing: 14) {
                    Text(String(plugin.displayTitle.prefix(1)).uppercased()).font(.title2.weight(.semibold)).foregroundStyle(Color.accentColor)
                        .frame(width: 56, height: 56).background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 15))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: plugin.displayTitle).font(.title3.weight(.semibold)).lineLimit(2)
                        if let line = plugin.summary ?? plugin.author { Text(verbatim: line).font(.caption).foregroundStyle(ChatColors.muted).lineLimit(3) }
                    }
                }
            }
            Section {
                LabeledContent("版本", value: plugin.versionLabel)
                if let size = facts?.unpackedSize { LabeledContent("大小", value: ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)) }
                LabeledContent("安装到", value: targetLabel)
                DisclosureGroup("更多信息") {
                    LabeledContent("包名") { Text(verbatim: plugin.name).font(.callout.monospaced()).textSelection(.enabled) }
                    LabeledContent("来源", value: facts?.publisher.map { plugin.source == .npm ? "npm · " + $0 : plugin.sourceLabel } ?? plugin.sourceLabel)
                    if plugin.source == .npm, plugin.integrity != nil { LabeledContent("校验", value: checkLabel) }
                }
            }
            Section {
                switch plan {
                case nil: ProgressView("正在读取已装的插件…")
                case .unchanged?:
                    Label(done ? "已装好" : "已装同一版本", systemImage: "checkmark.circle").foregroundStyle(SettingsStyle.ok)
                    Button("打开插件") { opened(plugin.name) }.accessibilityIdentifier("pluginShareOpen")
                case .blocked(let reason)?:
                    Text(reason).foregroundStyle(ChatColors.muted)
                case let plan?:
                    if busy {
                        HStack { ProgressView(); Text("安装中…"); Spacer(); Button("取消") { Task { await store.cancel(plugin.name) } } }
                    } else {
                        Button(actionLabel(plan)) { run(plan) }.disabled(facts?.check == .mismatch)
                            .accessibilityIdentifier("pluginShareInstall")
                    }
                }
                if attempted, let failure = store.failures[plugin.name] { PluginFailureText(message: failure, detail: store.details[plugin.name]) }
                if let issue { Text(issue).foregroundStyle(.red) }
                if let notice = store.notice, done { Text(notice).font(.callout) }
            } footer: {
                if facts?.check == .mismatch { Text("这个版本的内容和分享时不一样，已停止安装。") }
            }
        }
        .navigationTitle("导入插件").inlineNavigationTitle()
        .confirmationDialog("更新「\(plugin.displayTitle)」？", isPresented: Binding(get: { confirmingReplace != nil }, set: { if !$0 { confirmingReplace = nil } }),
                            titleVisibility: .visible, presenting: confirmingReplace) { plan in
            Button("卸载旧版本并安装") { run(plan, replacing: true) }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("会先卸载旧版本，再安装新版本。插件保存的数据和设置会保留。") }
        .task { await replan() }
        .task { if plugin.source == .npm, plugin.integrity != nil { facts = await NpmVersionFacts.look(plugin) } }
    }

    private var checkLabel: String {
        switch facts?.check {
        case nil: String(localized: "正在校验")
        case .verified?: String(localized: "内容一致")
        case .mismatch?: String(localized: "内容不一致")
        case .unverifiable?: String(localized: "无法校验")
        }
    }

    private func actionLabel(_ plan: PluginSharePlan) -> String {
        switch plan {
        case .install: String(localized: "安装")
        case .upgrade(let from, _): String(localized: "从 \(from) 更新到 \(plugin.versionLabel)")
        case .enable: String(localized: "启用")
        default: ""
        }
    }

    private func replan() async {
        await store.refresh()
        guard let bundles = store.bundles else { plan = .blocked(String(localized: "没能读取已装的插件。请稍后重试。")); return }
        let next = PluginSharePlan.make(plugin, bundles: bundles, embedded: store.stagesOnlinePackages)
        switch next {
        case .install(let spec), .upgrade(_, let spec):
            // Said here, before 安装, rather than after a download. Official bundles are the engine's own.
            if plugin.source != .official, let refusal = await store.refusal(spec: spec) { plan = .blocked(refusal); return }
        default: break
        }
        plan = next
    }

    private func run(_ plan: PluginSharePlan, replacing: Bool = false) {
        if !replacing, case .upgrade(_, let spec) = plan, store.needsReplacing(plugin.name, spec: spec) { confirmingReplace = plan; return }
        issue = nil; attempted = true
        Task {
            switch plan {
            case .install(let spec), .upgrade(_, let spec):
                await store.install(name: plugin.name, title: plugin.displayTitle, spec: spec, registry: nil, replacing: replacing, expectedIntegrity: plugin.integrity)
            case .enable:
                if let bundle = store.bundle(named: plugin.name) { await store.setEnabled(bundle, true) }
            default: return
            }
            done = store.failures[plugin.name] == nil
            await replan()
            if done, self.plan != .unchanged { issue = String(localized: "还没确认装好，请稍后刷新插件列表。") }
        }
    }
}

// MARK: - 插件包（压缩包或文件夹）

/// A plugin package unpacked or copied to where the on-device plugin manager installs from.
enum PluginPackage {
    struct Staged: Hashable, Identifiable {
        let folder: URL
        let name: String
        let version: String?
        let title: String?
        let file: String
        var id: URL { folder }
    }

    /// A folder is copied, an archive unpacked; either way into `tmp/DSHPluginImport/<uuid>`.
    nonisolated static func stage(_ url: URL) throws -> Staged {
        let directory = url.hasDirectoryPath || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        guard directory else { return try stageArchive(url) }
        let staged = try LocalPluginImport.stage(url)
        do { return try describe(staged, file: url.lastPathComponent) }
        catch { try? FileManager.default.removeItem(at: staged); throw error }
    }

    /// Unpacks into a scratch folder, then moves the package root to `tmp/DSHPluginImport/<uuid>`,
    /// the only place the on-device plugin manager installs from.
    nonisolated static func stageArchive(_ archive: URL) throws -> Staged {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("DSHPluginUnpack", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        let work = scratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: work) }
        let root = try PluginArchive.unpack(archive, into: work)
        let package = try describe(root, file: archive.lastPathComponent)
        let inbox = fm.temporaryDirectory.appendingPathComponent("DSHPluginImport", isDirectory: true)
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        let folder = inbox.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.moveItem(at: root, to: folder)
        return Staged(folder: folder, name: package.name, version: package.version, title: package.title, file: package.file)
    }

    nonisolated static func describe(_ folder: URL, file: String) throws -> Staged {
        let manifest = try? JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("package.json"))) as? Object
        guard let manifest, let name = manifest["name"] as? String, !name.isEmpty else { throw HostError(String(localized: "这个文件里没有插件或技能。")) }
        guard (manifest["dsh"] as? Object)?["bundle"] is Object else { throw HostError(String(localized: "「\(name)」不是 Pallas Agent 能用的插件。")) }
        return Staged(folder: folder, name: name, version: manifest["version"] as? String,
                      title: HostPanelFormat.localized((manifest["dsh"] as? Object)?["title"]), file: file)
    }
}

/// What a staged package is and where it goes; 导入并启用 hands the folder to the plugin manager.
struct PluginPackageImportView: View {
    @ObservedObject var store: HostPluginStore
    let package: PluginPackage.Staged
    let opened: (String) -> Void
    @State private var working = false
    /// nil while checking; "" when it may be installed.
    @State private var refusal: String?
    @State private var issue: String?
    @State private var result: String?
    @State private var installed: String?
    @State private var confirmingUpdate = false

    var body: some View {
        Form {
            Section {
                LabeledContent("插件", value: package.title ?? package.name)
                LabeledContent("版本", value: package.version ?? "—")
                LabeledContent("文件", value: package.file)
                LabeledContent("安装到", value: String(localized: "本机"))
            }
            Section {
                if working { ProgressView("正在导入…") }
                else if let installed { Button("打开插件") { opened(installed) }.accessibilityIdentifier("pluginArchiveOpen") }
                else if refusal == nil { ProgressView() }
                else if let refusal, !refusal.isEmpty { Text(refusal).foregroundStyle(ChatColors.muted) }
                else if store.needsReplacing(package.name) {
                    Button("更新") { confirmingUpdate = true }.accessibilityIdentifier("pluginArchiveInstall")
                } else {
                    Button("导入并启用") { install() }.accessibilityIdentifier("pluginArchiveInstall")
                }
            }
            if let result { Section { Text(result).accessibilityIdentifier("pluginArchiveResult") } }
            if let issue { Section { Text(issue).foregroundStyle(.red).accessibilityIdentifier("pluginArchiveIssue") } }
        }
        .navigationTitle("导入插件").inlineNavigationTitle()
        .interactiveDismissDisabled(working)
        .confirmationDialog("更新「\(package.title ?? package.name)」？", isPresented: $confirmingUpdate, titleVisibility: .visible) {
            Button("卸载旧版本并安装") { install(replacing: true) }
            Button("取消", role: .cancel) {}
        } message: { Text("会先卸载旧版本，再安装新版本。插件保存的数据和设置会保留。") }
        .task {
            if store.bundles == nil { await store.refresh() }
            refusal = await PluginPolicy.refusal(spec: package.folder.path) ?? ""
        }
        .onAppear { visible = true }
        .onDisappear { visible = false; if !working { try? FileManager.default.removeItem(at: package.folder) } }
    }

    @State private var visible = true

    private func install(replacing: Bool = false) {
        working = true; issue = nil
        Task {
            defer {
                working = false
                if !visible { try? FileManager.default.removeItem(at: package.folder) }
            }
            await store.install(name: package.name, title: package.title ?? package.name, spec: package.folder.path,
                                registry: nil, replacing: replacing)
            if let failure = store.failures[package.name] { issue = failure; return }
            result = store.notice
            if store.bundle(named: package.name)?.installed == true { installed = package.name }
            else { issue = String(localized: "还没确认装好，请稍后刷新插件列表。") }
        }
    }
}

// MARK: - 从链接或文件打开

/// A plugin link or file the app was opened with: `dshlocal://share/plugin?p=`, `dshlocal://market/<name>`,
/// a plugin `.dshlocal` file, or a ZIP, tgz or tar from the Files app.
struct PluginAddRequest: Identifiable {
    let id = UUID()
    let input: PluginAddInput

    /// The request `url` makes, or nil when it is not a plugin (conversation shares keep their own route).
    static func make(_ url: URL) -> Self? {
        if url.isFileURL {
            let name = url.lastPathComponent.lowercased()
            guard [".zip", ".tgz", ".tar.gz", ".tar", ".skill"].contains(where: name.hasSuffix) || PluginShareCode.isPluginFile(url) else { return nil }
            return Self(input: .file(url))
        }
        return PluginShareCode.link(url).map { Self(input: .found($0)) }
    }
}

/// A plugin link tapped inside the app (a reply's 安装「…」) goes straight to 添加插件 instead of
/// through the system, which may hand `dshlocal://` to another Pallas build on the same phone.
final class InAppPluginLinks: ObservableObject {
    static let shared = InAppPluginLinks()
    @Published var request: PluginAddRequest?

    /// True when `url` is a plugin link; ClientShell then shows 添加插件 for it.
    func take(_ url: URL) -> Bool {
        guard !url.isFileURL, let request = PluginAddRequest.make(url) else { return false }
        self.request = request
        return true
    }
}

/// 添加插件 for a link or file opened from outside, aimed at the host the chat is using.
struct PluginAddEntrySheet: View {
    let host: Harness?
    let request: PluginAddRequest
    let opened: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let host {
            PluginAddEntryHost(host: host, request: request, opened: opened)
        } else {
            NavigationStack {
                OfflineMessage(symbol: "puzzlepiece.extension", title: String(localized: "未连接"))
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            }
        }
    }
}

private struct PluginAddEntryHost: View {
    let host: Harness
    let request: PluginAddRequest
    let opened: (String) -> Void
    @StateObject private var store: HostPluginStore

    init(host: Harness, request: PluginAddRequest, opened: @escaping (String) -> Void) {
        self.host = host; self.request = request; self.opened = opened
        _store = StateObject(wrappedValue: HostPluginStore(host: host))
    }

    var body: some View { PluginAddSheet(host: host, store: store, opened: opened, initial: request.input) }
}
