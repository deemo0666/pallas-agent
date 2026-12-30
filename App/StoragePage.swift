import SwiftUI
import WebKit
import Darwin
import MachO

// 存储空间: what Pallas keeps on this phone, and the parts of it that can go. Caches are cleared at
// once; what Linux (QEMU, in this process) may have open is cleared at the next launch, before the
// engine starts, when Linux already ran in this process.

/// One part of the app's storage that a person can clear.
enum StorageItem: String, CaseIterable, Identifiable, Sendable {
    case webCache, temporary, engineLogs, startupCache
    var id: String { rawValue }

    var title: String {
        switch self {
        case .webCache: String(localized: "网页缓存")
        case .temporary: String(localized: "临时文件")
        case .engineLogs: String(localized: "引擎日志")
        case .startupCache: String(localized: "启动缓存")
        }
    }

    /// What the confirmation asks and says; nil clears without asking (nothing a person would miss).
    var confirmation: (title: String, message: String, action: String)? {
        switch self {
        case .webCache, .temporary, .engineLogs: nil
        case .startupCache: (String(localized: "清除启动缓存？"), String(localized: "下次打开会慢几秒。"), String(localized: "清除"))
        }
    }

    var actionTitle: String {
        return String(localized: "清除")
    }
}

/// Where each part lives, how big it is, and clearing it. File work runs off the main actor.
enum PhoneStorage {
    static let pendingKey = "storagePendingClear"
    /// Below this an item has nothing worth clearing: WebKit and the URL cache keep a few hundred KB
    /// that they make again at once.
    static let worthClearing: Int64 = 1_000_000

    private static var caches: URL { URL.cachesDirectory }
    private static var support: URL { URL.applicationSupportDirectory }
    private static var engineHome: URL { AppProfile.engineHome }
    private static var temporaryFolder: URL { FileManager.default.temporaryDirectory }

    /// When this process started: what the running engine made since (its spill folder, its log) stays.
    static let processStart: Date = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return Date() }
        let started = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(started.tv_sec) + Double(started.tv_usec) / 1_000_000)
    }()

    /// The files an item covers now.
    static func locations(_ item: StorageItem) -> [URL] {
        switch item {
        case .webCache:
            return [caches.appending(path: "WebKit"), caches.appending(path: Bundle.main.bundleIdentifier ?? "-")]
        case .temporary:
            return older(in: temporaryFolder) + ["dsh-engine-times", "dsh-plugin-times", "dsh-nav-cleanbench.json"].map { caches.appending(path: $0) }
        case .engineLogs:
            return older(in: engineHome.appending(path: "logs"))
        case .startupCache:
            return ["dsh-session-headers.json", "dsh-workspace-index.json"].map(AppProfile.cache)
                + ["dsh-boot-facts.json"].map { caches.appending(path: $0) }
        }
    }

    /// The person's own files, shown with their size and never cleared here.
    static var workspace: [URL] { [URL.documentsDirectory] }
    static var conversations: [URL] { ["sessions", "attachments", "storages", "search", "memories"].map { engineHome.appending(path: $0) } }
    static var everything: [URL] { [URL.documentsDirectory, URL.libraryDirectory, temporaryFolder] }

    private static func older(in folder: URL) -> [URL] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        return items.filter { ((try? $0.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantFuture) < processStart }
    }

    /// Links to the conversations' attachments, which Linux can open (Embedded/engine/attachments.cjs): counted
    /// with the conversations, not as the person's files.
    private static var attachmentLinks: URL { URL.documentsDirectory.appending(path: "workspace/.attachments") }

    /// Bytes on disk (allocated, so a sparse Linux disk counts what it really takes). A file with several hard
    /// links (the attachment store's aliases, the workspace's attachment links) counts once.
    static func size(_ urls: [URL]) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isDirectoryKey, .isSymbolicLinkKey,
                                         .linkCountKey, .fileIdentifierKey]
        var counted = Set<UInt64>()
        func bytes(_ values: URLResourceValues?) -> Int64 {
            if let values, (values.linkCount ?? 1) > 1, let id = values.fileIdentifier, !counted.insert(id).inserted { return 0 }
            return Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
        }
        let skipped = urls == workspace ? attachmentLinks.standardizedFileURL.path : nil
        var total: Int64 = 0
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            if values.isSymbolicLink == true { continue }
            guard values.isDirectory == true else { total += bytes(values); continue }
            let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in true })
            while let child = walker?.nextObject() as? URL {
                if let skipped, child.standardizedFileURL.path == skipped { walker?.skipDescendants(); continue }
                let values = try? child.resourceValues(forKeys: keys)
                if values?.isDirectory != true, values?.isSymbolicLink != true { total += bytes(values) }
            }
        }
        return total
    }


    static var pending: Set<StorageItem> {
        Set((UserDefaults.standard.stringArray(forKey: pendingKey) ?? []).compactMap(StorageItem.init(rawValue:)))
    }

    /// Clears an item now, or marks it for the next launch; returns whether it waits for that.
    @MainActor static func clear(_ item: StorageItem) async -> Bool {
        if item == .webCache {
            let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache, WKWebsiteDataTypeOfflineWebApplicationCache]
            await WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast)
            URLCache.shared.removeAllCachedResponses()
        }
        let urls = locations(item)
        await Task.detached(priority: .utility) {
            for url in urls { try? FileManager.default.removeItem(at: url) }
        }.value
        return false
    }

    /// At launch, before the engine (and with it Linux) can start: what was left for this moment.
    static func clearPending() {
        let items = pending
        guard !items.isEmpty else { return }
        UserDefaults.standard.removeObject(forKey: pendingKey)
        for item in items {
            for url in locations(item) { try? FileManager.default.removeItem(at: url) }
        }
    }
}

struct StoragePage: View {
    /// The connected host when it is this phone's engine: its never-prompted conversations can go too.
    let host: Harness?

    @State private var sizes: [StorageItem: Int64] = [:]
    @State private var total: Int64?
    @State private var workspaceSize: Int64?
    @State private var conversationSize: Int64?
    @State private var pending = PhoneStorage.pending
    @State private var clearing: StorageItem?
    @State private var confirming: StorageItem?
    @State private var blank: [HostSessionRow]?
    @State private var confirmingBlank = false
    @State private var deleting: (done: Int, total: Int)?
    @State private var notice: String?
    @State private var revision = 0

    private var embedded: Harness? { host?.usesEmbeddedEngine == true ? host : nil }

    var body: some View {
        SettingsList {
            Section {
                LabeledContent("总共", value: total.map(format) ?? "…").accessibilityIdentifier("storageTotal")
                LabeledContent("工作区文件", value: workspaceSize.map(format) ?? "…")
                LabeledContent("对话记录和附件", value: conversationSize.map(format) ?? "…")
            }.listRowBackground(ChatColors.chip)

            Section("可以清除") {
                ForEach([StorageItem.webCache, .temporary, .engineLogs, .startupCache]) { row($0) }
            }.listRowBackground(ChatColors.chip)


            if let embedded {
                Section("对话") { blankRow(embedded) }.listRowBackground(ChatColors.chip)
            }

            if let notice {
                Section { Text(verbatim: notice).font(.callout).foregroundStyle(.red) }.listRowBackground(ChatColors.chip)
            }
        }
        .settingsPage(String(localized: "存储空间"))
        .inlineNavigationTitle()
        .task(id: revision) { await measure() }
        .task(id: embedded.map(ObjectIdentifier.init)) { await loadBlank() }
        .confirmationDialog(confirming?.confirmation?.title ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible, presenting: confirming) { item in
            Button(item.confirmation?.action ?? item.actionTitle, role: .destructive) { clear(item) }
        } message: { item in Text(verbatim: item.confirmation?.message ?? "") }
        .confirmationDialog(String(localized: "永久删除 \(blank?.count ?? 0) 个对话？"), isPresented: $confirmingBlank, titleVisibility: .visible) {
            Button("删除", role: .destructive) { deleteBlank() }
        } message: { Text("删除后无法恢复。") }
    }

    private func row(_ item: StorageItem) -> some View {
        HStack(spacing: 12) {
            Text(item.title)
            Spacer()
            if pending.contains(item) {
                Text("下次打开时清除").foregroundStyle(ChatColors.muted)
            } else {
                Text(sizes[item].map(format) ?? "…").foregroundStyle(ChatColors.muted).monospacedDigit()
                if clearing == item {
                    ProgressView()
                } else if (sizes[item] ?? 0) >= PhoneStorage.worthClearing {
                    Button(item.actionTitle) {
                        if item.confirmation == nil { clear(item) } else { confirming = item }
                    }
                    .buttonStyle(.borderless)
                    .disabled(clearing != nil)
                    .accessibilityIdentifier("storageClear-" + item.rawValue)
                }
            }
        }.accessibilityElement(children: .contain)
    }

    private func blankRow(_ host: Harness) -> some View {
        HStack(spacing: 12) {
            Text("从没发过消息的对话")
            Spacer()
            if let deleting {
                Text(verbatim: "\(deleting.done)/\(deleting.total)").foregroundStyle(ChatColors.muted).monospacedDigit()
                ProgressView()
            } else {
                Text(blank.map { String(localized: "\($0.count) 个对话") } ?? "…").foregroundStyle(ChatColors.muted).monospacedDigit()
                Button("删除") { confirmingBlank = true }
                    .buttonStyle(.borderless)
                    .disabled((blank?.isEmpty ?? true) || clearing != nil)
                    .accessibilityIdentifier("storageDeleteBlank")
            }
        }.accessibilityElement(children: .contain)
    }

    private func format(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }

    private func measure() async {
        let items = StorageItem.allCases
        let measured = await Task.detached(priority: .utility) { () -> ([StorageItem: Int64], Int64, Int64, Int64) in
            var sizes: [StorageItem: Int64] = [:]
            for item in items { sizes[item] = PhoneStorage.size(PhoneStorage.locations(item)) }
            return (sizes, PhoneStorage.size(PhoneStorage.everything), PhoneStorage.size(PhoneStorage.workspace), PhoneStorage.size(PhoneStorage.conversations))
        }.value
        guard !Task.isCancelled else { return }
        (sizes, total, workspaceSize, conversationSize) = measured
    }

    private func loadBlank() async {
        guard let embedded else { blank = nil; return }
        let current = embedded.sessionID
        blank = try? await HostSessionRow.list(embedded).filter { $0.blank && !$0.running && !$0.subagent && $0.id != current }
    }

    private func clear(_ item: StorageItem) {
        clearing = item; notice = nil
        Task {
            if await PhoneStorage.clear(item) { pending = PhoneStorage.pending }
            clearing = nil
            revision += 1
        }
    }

    private func deleteBlank() {
        guard let embedded, let rows = blank, !rows.isEmpty else { return }
        deleting = (0, rows.count); notice = nil
        Task {
            let (gone, failures) = await HostDeletion.remove(rows, from: embedded, scope: "embedded") { done in deleting = (done, rows.count) }
            deleting = nil
            blank = blank?.filter { !gone.contains($0.id) }
            if let failure = failures.first { notice = failure }
            revision += 1
        }
    }
}
