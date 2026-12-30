import SwiftUI
import os

enum HostProfileCache {
    private static let cache = OSAllocatedUnfairLock(initialState: (data: Data(), hosts: [HostProfile]()))

    static func decode(_ data: Data) -> [HostProfile] {
        guard !data.isEmpty else { return [] }
        if let hit = cache.withLock({ $0.data == data ? $0.hosts : nil }) { return hit }
        let decoded = (try? JSONDecoder().decode([HostProfile].self, from: data)) ?? []
        cache.withLock { $0 = (data, decoded) }
        return decoded
    }
}

/// Makes the shell's conversation once, as `@StateObject` does: `@State` would evaluate a new one (and read the main
/// conversation's kept rows for it) every time the app's body builds the shell again.
@MainActor
private final class ShellConversation: ObservableObject {
    let chat = ClientShell.launchConversation()
}

struct ClientShell: View {
    @StateObject private var owner = ShellConversation()
    /// What the chat screen calls that belongs to the shell, as of the shell's latest pass.
    @State private var chatActions = ChatActions()
    /// Not observed as a whole: the body is drawn again only for the conversation's properties it reads (none that
    /// change with each step of a turn; `ShellTurnWatch` does what follows the turn).
    private var remote: Conversation { owner.chat }
    /// The installed third-party plugins, for their rows in Library › 能力.
    @State private var libraryTab = LibraryTab.outputs
    @AppStorage("embeddedHostSelected") private var embedded = true
    @AppStorage(EmbeddedEngine.enabledKey) private var engineEnabled = true
    /// The conversation last open on 本机引擎: reconnecting goes back to it.
    @State private var engineSession: String?
    /// Said once 本机 is there: why the chat came back to it.
    @State private var arrivalNotice: String?
    /// A cached drawer conversation tapped while the engine was still starting.
    @State private var pendingCachedSession: (scope: String, id: String)?
    /// When the connection (本机 or a computer) last dropped on its own: automatic reconnects stop after three a minute.
    @State private var dropReconnects: [Date] = []
    /// When the app last went to the background: a computer's link is checked on the way back.
    @State private var awaySince: Date?
    @State private var engineStart: (plan: UUID, session: String?)?
    private var startingEngine: Bool { engineStart?.plan == remote.deliveryGeneration }
    /// Offline only until a connection that is already on its way starts: the first frame before the
    /// launch restore runs, and the pause before reconnecting after a drop. The chat then says
    /// 「正在连接」 instead of flashing 「没能连上引擎 · 重新连接」.
    @State private var connectPending = ClientShell.restoresOnLaunch()
    /// That pending reconnect goes back to the conversation on screen: keep showing its messages.
    @State private var resumePending = false
    @AppStorage("appearance") private var appearance = 0
    @AppStorage("hostProfiles") private var profileData = Data()
    @AppStorage("lastSSHProfile") private var lastProfile = ""
    @AppStorage("restoreHost") private var restoreHost = true
    @State private var tunnel: SSHTunnel?
    @State private var connectingID: UUID?
    @State private var connectionTask: Task<Void, Never>?
    @State private var connectionError: HostError?
    private var hosts: [HostProfile] { HostProfileCache.decode(profileData).filter { $0.kind == .ssh } }
    @AppStorage("accentPalette") private var palette = AccentPalette.graphite
    @AppStorage("accentHue") private var hue = 0.58
    @AppStorage("accentChroma") private var chroma = AccentPalette.trackChroma
    /// Signing in or out changes which models 本机 has: the chat's empty state follows at once.
    @ObservedObject private var account = DeepSeekAccount.shared
    @ObservedObject private var chatGPT = ChatGPTAccount.shared
    private func scenePhaseChanged(from old: ScenePhase, to phase: ScenePhase) {
        UITrace.note("scene \(old) -> \(phase) chat=\(remote.phase) session=\(Log.session(remote.connection?.sessionID))")
        if phase == .background { finishHostArchive(); awaySince = Date(); remote.saveMainTail(now: true) }
        #if DEBUG
        // Launch argument `-dropLinkInBackground YES`: the link to the engine on this phone ends as the app leaves, as
        // when iOS takes a suspended app's sockets, so coming back reconnects to the same conversation.
        if phase == .background, embedded, UserDefaults.standard.bool(forKey: "dropLinkInBackground") {
            UITrace.note("debug: link dropped in background")
            remote.connection?.close()
        }
        #endif
        if phase == .active {
            // In front means unlocked, and a suspended app is not always told of the unlock itself.
            if owesChannelSync { unlocks += 1 }
            let away = awaySince.map { Date().timeIntervalSince($0) } ?? 0
            awaySince = nil
            Task {
                await reviveEmbedded(); await reviveRemote(away: away)
            }
        }
    }

    /// The conversation last open on each computer, by profile id: reconnecting goes back to it.
    private static let remoteSessionsKey = AppProfile.key("remoteSessions")
    private static func remoteSession(for profile: UUID) -> String? {
        (UserDefaults.standard.dictionary(forKey: remoteSessionsKey) as? [String: String])?[profile.uuidString]
    }
    private static func rememberRemoteSession(_ session: String?, for profile: String) {
        var sessions = UserDefaults.standard.dictionary(forKey: remoteSessionsKey) as? [String: String] ?? [:]
        guard sessions[profile] != session else { return }
        sessions[profile] = session
        UserDefaults.standard.set(sessions, forKey: remoteSessionsKey)
    }

    /// 我的设备 removed a computer. When the chat was on it, it goes back to 本机 (its last conversation, pages
    /// left open), or lets the computer go when 本机 is off, instead of staying on a device that no longer exists.
    private func hostForgotten(_ profile: HostProfile) {
        Self.rememberRemoteSession(nil, for: profile.id.uuidString)
        guard !embedded, lastProfile == profile.id.uuidString else { return }
        UITrace.note("host removed while in use: back to \(EmbeddedEngine.enabled ? "phone" : "no device")")
        if EmbeddedEngine.enabled {
            // A connection still on its way to that computer would hold the switch back: drop it first.
            if remote.phase == .connecting || connectingID != nil { disconnectHost() }
            Task { await activateEmbedded(resume: engineSession, because: "host-removed", preserveNavigation: true) }
        } else {
            disconnectHost()
        }
    }

    /// The computer the chat is on (SSH or paired) while nothing else was chosen: what a dropped link goes back to.
    private var remoteToRevive: HostProfile? {
        guard !embedded, connectingID == nil, !lastProfile.isEmpty else { return nil }
        return hosts.first { $0.id.uuidString == lastProfile }
    }

    /// The computer to go back to when its link drops, an SSH host or a paired Mac, by its id.
    private var deviceToRevive: String? {
        return remoteToRevive?.id.uuidString
    }

    /// Back in front on a computer: iOS may have closed its link while the app was away. Connect again to
    /// the same conversation when the link is gone, or when it stays silent after a longer absence.
    private func reviveRemote(away: TimeInterval) async {
        guard let device = deviceToRevive, !connectPending else { return }
        if remote.phase != .offline {
            guard away >= 15, let live = remote.connection else { return }
            if await live.answersPing(within: 4) {
                UITrace.note("revive remote: link answers")
                return
            }
            guard remote.connection === live, deviceToRevive == device else { return }
            UITrace.note("revive remote: link silent after \(Int(away)) s")
            // Ends the stream like any drop: the draft stays, and the drop handler reconnects.
            live.close()
            return
        }
        guard remote.phase == .offline, remote.connection == nil else { return }
        await reconnectDevice(reason: "foreground")
    }

    private func reconnectDevice(reason: String) async {
        if let host = remoteToRevive { await reconnectRemoteAfterDrop(host, reason: reason) }
    }


    /// Opens the computer's link again quietly and returns to the conversation that was on screen.
    private func reconnectRemoteAfterDrop(_ host: HostProfile, reason: String) async {
        let now = Date()
        dropReconnects = dropReconnects.filter { now.timeIntervalSince($0) < 60 } + [now]
        guard dropReconnects.count <= 3 else {
            Log.connection.error("computer link keeps dropping; automatic reconnect paused")
            return
        }
        UITrace.note("revive remote (\(reason)): reconnect chat=\(remote.phase)")
        resumePending = true
        defer { resumePending = false }
        let task = Task { await reconnect(host, plan: remote.deliveryGeneration, quiet: true) }
        connectionTask = task
        await task.value
    }

    /// When the engine's model channels sync again: connecting, saving a key, signing in or out, a model on
    /// this device downloaded or removed, and when the keychain can be read again after a sync was owed.
    private var channelSyncID: String {
        "\(embedded)/\(remote.connection.map { "\(ObjectIdentifier($0))" } ?? "")/\(remote.online)/\(thirdPartySaved)/\(chatGPT.revision)/\(LocalModels.shared.revision)/\(unlocks)"
    }
    /// Raised to sync the model channels again once the device is unlocked or the app is back in front.
    @State private var unlocks = 0
    /// The last sync did nothing because the device was locked (iOS had started the app in the background).
    @State private var syncSkipped = false
    /// A sync is owed: the last one was skipped, or a scheduled run found no model and waits for one.
    private var owesChannelSync: Bool {
        return syncSkipped
    }
    /// The first-launch setup covers the chat until it is finished or passed over.
    @State private var onboarding = Onboarding.needed
    private enum AfterDismiss { case settings, configureAI, account, quickPanel, feature(HostPanel), replay(ReplayDocument), share }
    /// 外壳推入的二级页：从右侧推入，可从左缘右滑返回。
    @State private var path: [ShellRoute] = []
    /// 模型和权限用底部弹层，其余主机功能推入。
    @State private var afterDismiss: AfterDismiss?
    /// 侧栏与快捷面板的打开进度（跟手拖动、弹簧落位）。
    @State private var panels = SidePanels()
    @State private var sidebarTaps = SidebarHaptic.Taps()
    @State private var quickTaps = SidebarHaptic.Taps()
    /// 第三方接入每保存一次加一：本机引擎据此重新同步渠道。
    @AppStorage("thirdPartySaved") private var thirdPartySaved = 0
    private var liveHost: Harness? { remote.online ? remote.connection : nil }
    private var openTitle: String? { liveHost == nil ? nil : remote.title }
    @State private var subagents: (generation: UUID?, count: Int, running: Int) = (nil, 0, 0)
    private var harnessName: String {
        if embedded { return String(localized: "本机") }
        return hosts.first(where: { $0.id.uuidString == lastProfile })?.name ?? String(localized: "我的电脑")
    }
    /// 「名字 · SSH|远程 · 文件夹」 as in DSH; the phone's own engine is just 「本机」.
    private var headerDetail: String {
        let folder = remote.workspace.isEmpty ? "" : URL(fileURLWithPath: remote.workspace).lastPathComponent
        if embedded { return folder.isEmpty ? String(localized: "本机") : String(localized: "本机 · ") + folder }
        return [harnessName, tunnel != nil ? "SSH" : "", folder].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    /// The remote Mac or SSH host in use, for the 我的设备 / SSH 主机 card.
    private var activeRemote: ActiveRemoteHost? {
        guard !embedded else { return nil }
        let connected = remote.online
        let status: String? = connected ? nil : remote.link == .connecting || connectingSoon ? String(localized: "正在连接…") : remote.notice
        if tunnel != nil, let profile = hosts.first(where: { $0.id.uuidString == lastProfile }) {
            return ActiveRemoteHost(name: profile.name.isEmpty ? profile.address : profile.name, address: profile.address,
                                    connected: connected, status: status, profileID: profile.id)
        }
        return nil
    }
    /// Something is connecting even though `remote.phase` may still read offline.
    private var connectingSoon: Bool {
        return connectPending || startingEngine || connectingID != nil
    }
    /// The chat, with the main conversation's kept rows already in it when the launch opens the main conversation on this
    /// phone: the first frame is the conversation as it was, not a page that waits for the engine and is then replaced.
    static func launchConversation() -> Conversation {
        let chat = Conversation()
        let defaults = UserDefaults.standard
        if PAKernel.present, defaults.object(forKey: "restoreHost") as? Bool ?? true,
           defaults.object(forKey: "embeddedHostSelected") as? Bool ?? true, EmbeddedEngine.enabled {
            chat.previewMainThread()
        }
        return chat
    }
    private static func restoresOnLaunch() -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "restoreHost") as? Bool ?? true else { return false }
        return (defaults.bool(forKey: "embeddedHostSelected") && EmbeddedEngine.enabled)
            || !(defaults.string(forKey: "lastSSHProfile") ?? "").isEmpty
    }
    private var canReconnect: Bool {
        return EmbeddedEngine.enabled || hosts.contains { $0.id.uuidString == lastProfile }
    }
    /// The device the chat was on; with none, 本机.
    private func reconnectLast() async {
        if !embedded, let host = hosts.first(where: { $0.id.uuidString == lastProfile }) {
            connectionTask = Task { await reconnect(host) }
            return
        }
        if EmbeddedEngine.enabled { await activateEmbedded(resume: engineSession, because: "reconnect-button") }
    }
    /// The drawer's host pill: 已连接 / 正在连接 / 连接失败 / 未连接.
    private var hostState: (text: String, color: Color) {
        switch remote.link {
        case .online: return (String(localized: "已连接"), ChatHeading<EmptyView>.connectedTone)
        case .connecting: return (String(localized: "正在连接"), .orange)
        case .offline where connectingSoon: return (String(localized: "正在连接"), .orange)
        case .offline: return (remote.notice != nil ? String(localized: "连接失败") : String(localized: "未连接"), remote.notice != nil ? .red : ChatColors.muted)
        }
    }

    @State private var search = ""
    @State private var searching = false
    @State private var selectingRows = false
    @State private var hostShare: (host: Harness, row: HostSessionRow)?
    @State private var hostShareMessages: [Message]?
    @State private var shareFocus: UUID?
    @State private var shareLoadFailed: String?
    @State private var importIssue: String?
    @State private var feature: HostPanel?
    private var hostScope: String {
        if embedded { return "embedded" }
        if tunnel != nil { return lastProfile }
        return remote.connection?.origin.absoluteString ?? ""
    }
    @State private var issue: String?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The list sits beside the chat (wide screens), and whether it is folded away there.
    @State private var docked = false
    @State private var sidebarCollapsed = false
    @State private var hostArchive: (host: Harness, rows: [HostSessionRow], id: UUID)?
    @State private var archiveTask: Task<Void, Never>?
    private enum Page: String, Identifiable {
        case share
        var id: Self { self }
    }
    private enum Modal: Identifiable {
        case panel(HostPanel), page(Page), plugin(PluginAddRequest), browser(BrowserRoute), replay(ReplayDocument), pair(PairLink), guide
        var id: String {
            switch self {
            case .panel(let panel): "panel-" + panel.rawValue
            case .page(let page): "page-" + page.rawValue
            case .plugin(let item): item.id.uuidString
            case .browser(let item): item.id.uuidString
            case .replay(let item): item.id.uuidString
            case .pair(let item): item.id.uuidString
            case .guide: "guide"
            }
        }
        var cover: Bool {
            switch self {
            case .browser, .replay, .pair: true
            default: false
            }
        }
    }
    @State private var modal: Modal?
    @State private var dismissingModal: Modal?
    @State private var nextModals: [Modal] = []
    @State private var visibleModalID: String?
    /// What was chosen in 小教程, or found by 扫一扫, once that is off the screen.
    @State private var afterModal: (() -> Void)?

    /// Back to the conversation from a device group: something opened a conversation.
    private func leaveRoom() {
    }


    private func present(_ next: Modal) {
        guard modal?.id != next.id, !nextModals.contains(where: { $0.id == next.id }) else { return }
        if dismissingModal != nil { nextModals.append(next) }
        else if let active = modal, visibleModalID == active.id {
            nextModals.append(next)
            closeModal()
        } else { modal = next }
    }

    /// Closes 小教程, then goes on.
    private func leaveGuide(_ next: @escaping () -> Void) { afterModal = next; closeModal() }

    /// 小教程 comes up by itself once: the app was opened and nothing has begun yet. Looked at now and then, so that the
    /// shell is not drawn again for what this reads.
    private func offerGuide() async {
        guard AppGuide.due else { return }
        var calm = 0
        for _ in 0..<60 {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, !AppGuide.seen, remote.draftIsEmpty, remote.phase != .replying else { return }
            let quiet = embedded && !onboarding && UIApplication.shared.applicationState == .active && path.isEmpty && modal == nil && dismissingModal == nil
                && !panels.drawerShown && !panels.quickShown && remote.phase == .ready && remote.isMainThread
                && remote.interactions.isEmpty && remote.needsModelSetup == false && !inRoom
            calm = quiet ? calm + 1 : 0
            if calm == 2 { present(.guide); return }
        }
    }

    private var inRoom: Bool {
        false
    }

    private func closeModal() {
        guard let active = modal else { return }
        if visibleModalID == active.id { dismissingModal = active }
        modal = nil
    }

    private func presentation(cover: Bool) -> Binding<Modal?> {
        Binding(get: { modal?.cover == cover ? modal : nil }, set: { value in
            if value == nil, modal?.cover == cover { closeModal() }
        })
    }

    private func modalDismissed() {
        let closing = dismissingModal
        visibleModalID = nil; dismissingModal = nil
        if case .page = closing { showNextPage() }
        if let next = afterModal { afterModal = nil; next() }
        if modal == nil, !nextModals.isEmpty { modal = nextModals.removeFirst() }
    }

    private var sheetPanel: HostPanel? {
        get { if case .panel(let value) = modal { return value }; return nil }
        nonmutating set { if let newValue { present(.panel(newValue)) } else if sheetPanel != nil { closeModal() } }
    }
    private var page: Page? {
        get { if case .page(let value) = modal { return value }; return nil }
        nonmutating set { if let newValue { present(.page(newValue)) } else if page != nil { closeModal() } }
    }
    private var pluginAdd: PluginAddRequest? {
        get { if case .plugin(let value) = modal { return value }; return nil }
        nonmutating set { if let newValue { present(.plugin(newValue)) } else if pluginAdd != nil { closeModal() } }
    }
    @State private var browserOpener = ChatBrowserOpener()
    private var browserRoute: BrowserRoute? {
        get { if case .browser(let value) = modal { return value }; return nil }
        nonmutating set { if let newValue { present(.browser(newValue)) } else if browserRoute != nil { closeModal() } }
    }
    private var externalReplay: ReplayDocument? {
        get { if case .replay(let value) = modal { return value }; return nil }
        nonmutating set { if let newValue { present(.replay(newValue)) } else if externalReplay != nil { closeModal() } }
    }
    private var pairLink: PairLink? {
        get { if case .pair(let value) = modal { return value }; return nil }
        nonmutating set { if let newValue { present(.pair(newValue)) } else if pairLink != nil { closeModal() } }
    }

    private func modalContent(_ route: Modal) -> some View {
        Group {
            switch route {
            case .panel(let panel): panelSheet(panel)
            case .page(let page): pageSheet(page)
            case .browser(let route): BrowserView(initialURL: route.url)
            case .replay(let doc): ReplayView(document: doc, continueChat: continueReplay)
            case .pair(let link): UnifiedScannerSheet(code: link.code) { found in afterModal = { open(scanned: found) }; closeModal() }
            case .guide: AppGuideSheet(host: liveHost, ability: { abilityPage($0, leave: leaveGuide) },
                                       say: { line in leaveGuide { path.removeAll(); remote.draft = line } }, close: closeModal)
            case .plugin(let request): PluginAddEntrySheet(host: liveHost, request: request) { _ in pluginAdd = nil; feature = .bundles }
            }
        }.onAppear { visibleModalID = route.id }
    }

    @ViewBuilder private func panelSheet(_ panel: HostPanel) -> some View {
        if let host = remote.connection {
            if panel == .models {
                // With no model on 本机, the sheet leads to the sign-in page or to an API key of one's own.
                HostModelSheet(chat: remote, host: host,
                               signIn: embedded ? { sheetPanel = nil; push(.account) } : nil,
                               ownKey: embedded ? { sheetPanel = nil; push(.configureAI) } : nil,
                               chatGPT: embedded ? { sheetPanel = nil; Task { if let issue = await ChatGPTAccount.shared.signIn() { remote.notice = issue } } } : nil,
                               claude: {
                                   nil
                               }()) {
                    HostModelsPage(remote: remote, host: host, hostLabel: harnessName)
                }.id(ObjectIdentifier(host))
            } else {
                HostPanelView(panel: panel, chat: remote, host: host, showChat: { sheetPanel = nil })
                    .presentationCornerRadius(28).presentationDetents([.fraction(0.73), .large])
            }
        } else {
            Button("关闭") { sheetPanel = nil }
        }
    }

    @ViewBuilder private func pageSheet(_ page: Page) -> some View {
        switch page {
        case .share:
            if (hostShare != nil ? hostShareMessages == nil : remote.hasOwnOlder) || shareLoadFailed != nil {
                VStack {
                    if let shareLoadFailed { Text(shareLoadFailed); Button("重试") { self.shareLoadFailed = nil } }
                    else { ProgressView("正在加载对话历史…") }
                }.task(id: shareLoadFailed == nil) {
                    if shareLoadFailed == nil {
                        do {
                            if let target = hostShare {
                                let rows = try await Conversation.shareHistory(on: target.host, session: target.row.id)
                                try Task.checkCancellation()
                                hostShareMessages = rows
                            } else { try await remote.loadShareHistory() }
                        } catch { if !Task.isCancelled { shareLoadFailed = error.localizedDescription } }
                    }
                }
            } else {
            TranscriptPanel(host: hostShare?.host ?? remote.connection, imageSession: hostShare?.row.id, title: hostShare?.row.title ?? remote.title,
                            turns: (hostShareMessages ?? remote.messages).filter { !$0.failed }.map { LocalTurn(id: $0.id, outgoing: $0.outgoing, text: $0.bubbleText, thinking: $0.thinking.isEmpty ? nil : $0.thinking, steps: $0.tool.map { [$0] }, images: $0.images.isEmpty ? nil : $0.images) }, focusedTurn: shareFocus,
                            continueChat: { transcript in self.page = nil; continueReplay(transcript) },
                            openDocument: { document in showAfterDismiss(.replay(document)) })
            }
        }
    }

    private enum ShellRoute: Hashable {
        case features, search, settings, manageHosts, sshHosts, configureAI, account
        case sessionInfo
        case panel(HostPanel)
        /// One task of the ledger, opened from the 任务 panel.
        case task(String)
        /// One automation, opened from the 任务 panel's 定时.
        case schedule(String)
    }

    var body: some View {
        let _ = FrameTiming.count("shell.body")
        let _ = browserOpener.open = { url in browserRoute = BrowserRoute(url: url) }
        NavigationStack(path: $path) {
        GeometryReader { bounds in
            let dock = SplitLayout.column(for: bounds.size, regular: sizeClass == .regular)
            let isDocked = dock != nil
            ZStack(alignment: .leading) {
                // The drawer lies under the conversation, which is pushed aside like a card to show it.
                if !isDocked, panels.drawerShown {
                    drawerColumn(width: drawerWidth(bounds))
                        .modifier(SidebarReveal(panels: panels))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .background(ChatColors.sidebar.ignoresSafeArea())
                }
                // Keep chatView in one structural branch so rotating iPad or resizing Split View
                // never recreates its @State, composer focus, or scroll position.
                HStack(spacing: 0) {
                    if let dock, !sidebarCollapsed {
                        drawerColumn(width: dock)
                            .background(ChatColors.sidebar.ignoresSafeArea())
                            .transition(.move(edge: .leading))
                        Rectangle().fill(ChatColors.line).frame(width: 0.5).ignoresSafeArea()
                    }
                    chatView(hidden: (!isDocked && panels.drawerShown) || panels.quickShown)
                        .environment(\.sidebarDocked, isDocked ? !sidebarCollapsed : nil)
                        .environment(\.manulVisible, portraitVisible && (isDocked || !panels.drawerShown))
                        .allowsHitTesting((isDocked || !panels.drawerShown) && !panels.quickShown)
                }
                // 聊天挪开时露出的边：垫一层同样的背景。
                .background(ChatColors.chat.ignoresSafeArea())
                .modifier(PushedPage(panels: panels, travel: isDocked ? 0 : drawerTravel(bounds), quickWidth: quickWidth(bounds),
                                     insets: bounds.safeAreaInsets, label: String(localized: "关闭侧栏")) { close() })
                .onChange(of: isDocked, initial: true) { _, on in
                    docked = on
                    if on, panels.drawerShown { close() }
                }
                if panels.quickShown {
                    PanelScrim(panels: panels, side: .quick, label: String(localized: "关闭快捷面板")) { slideQuick(open: false) }
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        Group {
                            QuickPanel(title: openTitle, hostName: harnessName, workspace: remote.workspace,
                                       model: ModelName.display(remote.modelName, provider: remote.modelProvider), host: liveHost, choose: openQuickEntry, changeModel: openQuickModel,
                                       close: { slideQuick(open: false) }, expand: { push(.sessionInfo) })
                        }
                            .frame(width: quickWidth(bounds))
                            .background {
                                SlidingGlass(panels: panels, side: .quick, shape: UnevenRoundedRectangle(topLeadingRadius: 28, bottomLeadingRadius: 28))
                                    .ignoresSafeArea(.container, edges: .vertical)
                            }
                            .modifier(PanelSlide(panels: panels, side: .quick, width: quickWidth(bounds)))
                    }
                }
            }
            // 搜索对话：淡入并从下方 2% 升起（240ms），收起 160ms 淡出。
            .overlay {
                ZStack {
                    if searching {
                        Group {
            if let host = remote.connection {
                searchPage(host)
            }
                        }
                        .background(ChatColors.page.ignoresSafeArea())
                        .environment(\.closeSearch, { withAnimation(Motion.std(Motion.quick)) { searching = false } })
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .offset(y: bounds.size.height * 0.02)).animation(Motion.enter(Motion.standard)),
                            removal: .opacity.combined(with: .offset(y: bounds.size.height * 0.02)).animation(.timingCurve(0.3, 0, 0.8, 0.15, duration: Motion.quick))))
                    }
                }
            }
            .background {
                Color.clear.modifier(SidebarHaptic(panels: panels, taps: sidebarTaps))
                    .modifier(SidebarHaptic(panels: panels, side: .quick, taps: quickTaps))
            }
            .background {
                SidePanelSwipe(panels: panels, active: path.isEmpty && !searching && !onboarding, drawer: !docked,
                               times: { !roomOpen }, replying: { remote.replyQuote != nil && !roomOpen },
                               drawerWidth: drawerTravel(bounds), quickWidth: quickWidth(bounds))
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(for: ShellRoute.self) { destination($0) }
        }
        // 外壳推入的页面和它们再推入的页面都能用：回到聊天、切到本机引擎。
        .environment(\.shellActions, ShellActions(returnToChat: { path.removeAll() }, useEngine: { resume in
            issue = nil
            await activateEmbedded(resume: resume ? remote.connection?.sessionID ?? engineSession : nil, because: "settings", preserveNavigation: resume)
            return issue
        }))
        .onChange(of: feature) { _, panel in
            guard let panel else { return }
            feature = nil
            if panel == .models || panel == .permission {
                guard remote.connection != nil else { remote.notice = String(localized: "未连接"); return }
                sheetPanel = panel
            } else { push(.panel(panel)) }
        }
        .onChange(of: remote.connection.map(ObjectIdentifier.init)) { previous, current in
            if previous != nil && previous != current { sheetPanel = nil }
        }
        // A message held because its model is gone: the model sheet opens for it.
        .onChange(of: remote.modelSheetRequest) {
            guard remote.connection != nil, sheetPanel != .models else { return }
            sheetPanel = .models
        }
        .onChange(of: remote.returnedDraftRevision) { remote.restoreUnsent(scope: hostScope) }
        // What follows each turn (the subagent count, drafts handed back, the drop of a connection), in a view of its own.
        .background {
            ShellTurnWatch(remote: remote, embedded: embedded, hostScope: hostScope, subagents: $subagents) { old, new in
                if new == .ready, let pending = pendingCachedSession, pending.scope == hostScope, let host = remote.connection {
                    pendingCachedSession = nil
                    if host.sessionID != pending.id { Task { await remote.openSession(pending.id) } }
                    return
                }
                guard new == .offline, old == .ready || old == .replying else { return }
                if willReconnectAfterDrop { connectPending = true; resumePending = true }
                Task { await reconnectAfterDrop() }
            }
        }
        // 本机引擎用设置里的第三方接入：连上时、保存后各同步一次。
        .task(id: channelSyncID) {
            guard embedded, remote.online, let host = remote.connection else { return }
            do {
                var syncIssue: Error?
                var synced = false
                do { synced = try await remote.syncModelChannels(on: host) }
                catch { syncIssue = error; synced = true }
                guard !Task.isCancelled, remote.connection === host else { return }
                syncSkipped = !synced
                try await remote.applyPendingAccountActivations(on: host)
                try await remote.applyPendingModelActivation(on: host)
                await remote.refreshModelCatalog(on: host)
                if let syncIssue { throw syncIssue }
            }
            catch {
                guard !Task.isCancelled, remote.connection === host else { return }
                remote.notice = String(localized: "模型服务没能同步到本机：") + error.localizedDescription
            }
        }
        .environment(\.showChatBrowser, browserOpener.action)
        .onReceive(BrowserTools.shared.$stopRequest.compactMap { $0 }) { _ in Task { await remote.stopTurn() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in unlocks += 1 }
        .onReceive(NotificationCenter.default.publisher(for: EmbeddedEngine.lateStart)) { _ in
            guard embedded, remote.connection == nil else { return }
            issue = nil
            remote.notice = nil
            Task { await activateEmbedded(because: "late start", preserveNavigation: true) }
        }
        .task {
            connectPending = false
            let chat = remote
            TurnKeepAlive.shared.replyPreview = { [weak chat] in chat?.messages.last(where: { !$0.outgoing && $0.tool == nil })?.text }
            TurnKeepAlive.shared.replyFailure = { [weak chat] in
                guard let rows = chat?.messages, NotificationChoice.failed(in: rows) else { return nil }
                return TurnNotice.failureText(rows.last { $0.tool == nil }?.notice?.code)
            }
            TurnKeepAlive.shared.replyOpen = { [weak chat] in chat?.phase == .replying }
            TurnKeepAlive.shared.replySession = { [weak chat] in chat?.connection?.sessionID }
            guard restoreHost else { return }
            // Keeps what the person opened while the engine starts (the drawer with its kept rows, a page).
            if embedded, EmbeddedEngine.enabled { await activateEmbedded(because: "launch", preserveNavigation: true, plan: remote.deliveryGeneration); return }
            if let host = hosts.first(where: { $0.id.uuidString == lastProfile }) {
                let plan = remote.deliveryGeneration
                connectionTask = Task { await reconnect(host, plan: plan) }
            }
        }

        .remoteConnectionAlert(Binding(get: { modal == nil && dismissingModal == nil ? connectionError : nil }, set: { connectionError = $0 }))
        .accentColor(palette.color(hue: hue, chroma: chroma))
        .tint(palette.color(hue: hue, chroma: chroma))
        .onChange(of: palette) { _, _ in ThemeColors.shared.use(palette, hue: hue, chroma: chroma) }
        .onChange(of: hue) { _, _ in ThemeColors.shared.use(palette, hue: hue, chroma: chroma) }
        .onChange(of: chroma) { _, _ in ThemeColors.shared.use(palette, hue: hue, chroma: chroma) }
        .task(id: hostArchive?.id) {
            guard hostArchive != nil else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            finishHostArchive()
        }
        .onChange(of: scenePhase) { old, phase in scenePhaseChanged(from: old, to: phase) }
        .onChange(of: remote.connection?.sessionID) { _, id in
            guard let id, !id.isEmpty else { return }
            if embedded { engineSession = id }
            else if tunnel != nil, !remote.botSession, !lastProfile.isEmpty { Self.rememberRemoteSession(id, for: lastProfile) }
        }
        .modifier(ChatGPTWelcome())
        .task { await offerGuide() }
        .onReceive(AppGuide.asked) { present(.guide) }
        .overlay {
            if onboarding { OnboardingFlow(finish: finishOnboarding).transition(.opacity) }
        }
        .animation(Motion.reduced ? nil : Motion.std(Motion.standard), value: onboarding)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, chatGPT.signedIn { Task { _ = try? await chatGPT.accessToken() } }
        }
        // Signed in (or out): read the model list again now, so the chat stops asking to sign in.
        .onChange(of: account.signedIn) { _, signedIn in
            guard embedded, let host = liveHost else { return }
            Task {
                await remote.refreshModelCatalog(on: host)
                if signedIn { try? await remote.settleAppleCloud(on: host) }
                // The engine may take a moment to see the new credential.
                guard signedIn, remote.needsModelSetup == true || AppleCloudChannel.automatic else { return }
                try? await Task.sleep(for: .seconds(2))
                guard remote.connection === host else { return }
                await remote.refreshModelCatalog(on: host)
                try? await remote.settleAppleCloud(on: host)
            }
        }
        .onReceive(remote.completedTurns) { ConversationIndex.shared.turnEnded($0, scope: hostScope) }
        .onReceive(InAppPluginLinks.shared.$request) { request in
            guard let request else { return }
            InAppPluginLinks.shared.request = nil
            pluginAdd = request
        }
        .onOpenURL { openLink($0) }
        .modifier(SystemEntryPoints(session: activitySession, title: activitySession.flatMap { ConversationIndex.shared.records[$0]?.title } ?? openTitle,
                                    scope: hostScope, pairedHost: SystemEntryPoints.pairedFingerprint(hosts.first { $0.id.uuidString == hostScope }),
                                    run: { await runIntent($0) }, reopen: reopen))
        .onReceive(DSBotNotifications.shared.$route) { route in if let route { Task { await openBotRoute(route) } } }
        .onReceive(DSBotNotifications.shared.$replySession) { session in if let session { Task { await openReply(session) } } }
        // DS Bot unread counts and notifications start with the connection, not the first time the drawer opens.
        .task(id: remote.online ? remote.connection.map(ObjectIdentifier.init) : nil) {
            if let host = remote.connection, remote.online { _ = DSBotInbox.of(host, scope: hostScope, hostName: harnessName) }
        }
        .sheet(item: presentation(cover: false), onDismiss: modalDismissed) { modalContent($0) }
        .fullScreenCover(item: presentation(cover: true), onDismiss: modalDismissed) { modalContent($0) }
        .alert("无法打开回放", isPresented: Binding(get: { modal == nil && dismissingModal == nil && importIssue != nil }, set: { if !$0 { importIssue = nil } })) {
            Button("好") { importIssue = nil }
        } message: { Text(importIssue ?? "") }
        .preferredColorScheme(appearance == 1 ? .light : appearance == 2 ? .dark : nil)
    }

    /// A link the app was opened with.
    private func openLink(_ url: URL) {
        if WidgetLink.shared.take(url) { page = nil; panels.snap(.drawer, open: false); return }
        if let request = PluginAddRequest.make(url) {
            pluginAdd = request
            return
        }
        // A device pairing code scanned with the system camera; 扫一扫 says so when it is an old computer's.
        if ScannedCode.pairs(url) { pairLink = PairLink(code: url.absoluteString); return }
        if url.isFileURL {
            do { externalReplay = try ReplayDocument.read(url); page = nil; panels.snap(.drawer, open: false) }
            catch { importIssue = error.localizedDescription }
        } else if let link = ReplayLink(url) { openReplay(link) }
    }

    private func openReplay(_ link: ReplayLink) {
        Task {
            do { let doc = try await link.open(); page = nil; panels.snap(.drawer, open: false); externalReplay = doc }
            catch { importIssue = error.localizedDescription }
        }
    }

    /// What 扫一扫 found, once its page and the ones under it are gone.
    private func open(scanned: ScannedCode) {
        switch scanned {
        case .plugin(let request): pluginAdd = request
        case .replay(let link): openReplay(link)
        }
    }

    /// A tapped DS Bot notification: switch to the host that sent it (本机 or an SSH host), then open the Bot.
    private func openBotRoute(_ route: DSBotRoute) async {
        DSBotNotifications.shared.route = nil
        if route.scope != hostScope {
            if route.scope == "embedded" { await activateEmbedded(because: "dsbot-notification") }
            else if let profile = hosts.first(where: { $0.id.uuidString == route.scope }) { await reconnect(profile) }
            else { remote.notice = String(localized: "这条 Bot 通知来自一台现在连不上的设备。"); return }
            for _ in 0..<60 where !(route.scope == hostScope && (remote.phase == .ready || remote.phase == .replying)) {
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        guard route.scope == hostScope, let host = remote.connection else { return }
        let inbox = DSBotInbox.of(host, scope: hostScope, hostName: harnessName)
        guard let session = await route.destination(in: inbox), remote.connection === host else { return }
        close(); page = nil; path.removeAll(); leaveRoom()
        if host.sessionID == session, remote.botSession {
            inbox.markRead(route.conversation)
        } else if await remote.openSession(session, bot: true) {
            inbox.markRead(route.conversation)
        }
    }

    /// A tapped "办好了": back to 本机 and the conversation whose reply finished.
    private func openReply(_ session: String) async {
        DSBotNotifications.shared.replySession = nil
        UITrace.note("open finished reply session=\(Log.session(session))")
        if hostScope != "embedded" {
            await activateEmbedded(because: "reply-notification")
            for _ in 0..<60 where !(hostScope == "embedded" && (remote.phase == .ready || remote.phase == .replying)) {
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        guard hostScope == "embedded", let host = remote.connection else { return }
        close(); page = nil; path.removeAll(); leaveRoom()
        if host.sessionID != session || remote.botSession { await remote.openSession(session) }
    }

    private func openQuickModel() {
        slideQuick(open: false)
        if liveHost != nil { feature = .models }
    }

    private func openQuickEntry(_ entry: QuickEntry) {
        slideQuick(open: false)
        switch entry {
        case .settings, .settingsSearch: push(.settings)
        case .features: push(.features)
        case .browser: browserRoute = BrowserRoute(url: nil)
        case .hosts: push(.manageHosts)
        case .share: openShare(nil)
        case .plugins: feature = .bundles
        case .terminal: feature = .terminal
        case .workspace: feature = .files
        }
    }

    /// Library: 成果 (the files conversations turned out) and 项目. What Pallas can use, the browser too, is on its own
    /// page (`PallasHome`), automations are in 任务. The current conversation's own pages are in 对话详情.
    private var libraryPage: some View {
        let connected = liveHost != nil
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if libraryTabs.count > 1 {
                    SettingsSegmented(options: libraryTabs, selection: $libraryTab, expand: true)
                        .padding(.bottom, 18).accessibilityIdentifier("libraryTabs")
                }
                LibraryOutputs(host: liveHost)
            }.padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 28)
                // One readable column on a wide iPad, as the account pages.
                .frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .background(ChatColors.page.ignoresSafeArea()).navigationTitle("资料库").navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { push(.search) } label: { LineGlyph(name: "search", size: 20) }
                    .disabled(!connected).accessibilityLabel("搜索对话").accessibilityIdentifier("librarySearch")
            }
        }
    }

    enum LibraryTab: Hashable {
        case outputs
    }

    private var libraryTabs: [(LibraryTab, String)] {
        var tabs = [(LibraryTab.outputs, String(localized: "成果"))]
        return tabs
    }

    /// The page of one thing Pallas can use. [leave] closes the page it was opened from, then does what the shell has to do:
    /// open another conversation or device, or a panel of its own.
    private func abilityPage(_ ability: Ability, leave: @escaping (@escaping () -> Void) -> Void) -> AnyView {
        switch ability {
        case .devices: return AnyView(devicesPage(leave: leave))
        case .browser: return AnyView(BrowserPlacePage(host: liveHost))
        case .extensions:
            let bots = liveHost.map { DSBotInbox.of($0, scope: hostScope, hostName: harnessName) }
            return AnyView(ExtensionsPage(host: liveHost, bots: bots) { panel in
                if let host = liveHost { HostPanelView(panel: panel, chat: remote, host: host, pushed: true, showChat: { leave { path.removeAll() } }) }
            })
        }
    }

    /// 我的设备, pushed in the shell's own stack or on Pallas's page.
    private func devicesPage(leave: @escaping (@escaping () -> Void) -> Void) -> some View {
        let toPhone: (() -> Void)? = activeRemote == nil || !engineEnabled ? nil : { leave { Task { await activateEmbedded(because: "switch-to-phone") } } }
        let scanned: (ScannedCode) -> Void = { found in leave { open(scanned: found) } }
        return HostLibrary(connected: { profile, link in leave { Task { await arrive(on: profile, link: link) } } },
                           active: activeRemote, switchToPhone: toPhone, pushed: true, scanned: scanned, forgotten: hostForgotten)
    }


    /// Says [line] in the chat on this phone and shows it.
    private func say(_ line: String) {
        path.removeAll()
        if remote.draft == line { remote.draft = "" }
        Task { await remote.send(line) }
    }

    /// 弹层开着就等它收起再去；推入的页面直接叠上去，返回时回到原页。
    private func showAfterDismiss(_ destination: AfterDismiss) {
        if page != nil {
            afterDismiss = destination
            page = nil
        } else {
            open(destination)
        }
    }

    private func showNextPage() {
        hostShare = nil
        hostShareMessages = nil
        guard let destination = afterDismiss else { return }
        afterDismiss = nil
        open(destination)
    }

    private func open(_ destination: AfterDismiss) {
        switch destination {
        case .quickPanel: path.removeAll(); slideQuick(open: true)
        case .share: openShare(nil)
        case .configureAI: push(.configureAI)
        case .account: push(.account)
        case .settings: push(.settings)
        case .feature(let panel): feature = panel
        case .replay(let document): externalReplay = document
        }
    }

    /// The first-launch setup is over: the chat shows, with what the person chose there under way.
    private func finishOnboarding(_ outcome: Onboarding.Outcome) {
        UserDefaults.standard.set(true, forKey: Onboarding.doneKey)
        onboarding = false
        // Apple's cloud model, picked there or the only one there is, becomes the default in a new sync.
        if AppleCloudModel.state == .ready { unlocks += 1 }
        switch outcome {
        case .chat: break
        case .ask(let text):
            // In the field meanwhile: the account's models reach the engine a moment after signing in.
            remote.draft = text
            Task {
                var waited = 0
                while !(remote.phase == .ready && remote.needsModelSetup == false && !AppleCloudChannel.pendingActivation), waited < 80 {
                    try? await Task.sleep(for: .milliseconds(250)); waited += 1
                }
                guard remote.phase == .ready, remote.needsModelSetup == false, remote.draft == text else { return }
                remote.draft = ""
                await remote.send(text)
            }
        }
    }

    /// 推入二级页。侧栏或快捷面板开着时先留着，等新页盖住后再收起，返回时落在聊天上。
    private func push(_ route: ShellRoute) {
        guard path.last != route else { return }
        path.append(route)
        guard panels.drawerShown || panels.quickShown else { return }
        Task { @MainActor [panels] in
            try? await Task.sleep(for: .seconds(Motion.slow))
            panels.snap(.drawer, open: false)
            panels.snap(.quick, open: false)
        }
    }

    /// The conversation, or a device group over it. [hidden]: from VoiceOver, under the drawer or the quick panel.
    private func chatView(hidden: Bool) -> some View {
        ZStack {
                let _ = chatActions.update(
                    menu: show, share: openShare,
                    draftAddress: {
                        if let engineStart, startingEngine { return .init(scope: "embedded", session: engineStart.session) }
                        if let connectingID { return .init(scope: connectingID.uuidString, session: nil) }
                        if connectPending, !embedded, !lastProfile.isEmpty { return .init(scope: lastProfile, session: nil) }
                        let session = remote.connection?.sessionID
                        return .init(scope: hostScope,
                                     session: session?.isEmpty == false ? session : (embedded ? engineSession : nil))
                    },
                    switchHost: { push(.manageHosts) },
                    openTasks: { slideQuick(open: true) },
                    reconnect: canReconnect ? { Task { await reconnectLast() } } : nil,
                    configureAI: { push(.configureAI) },
                    // Signing in happens on this phone; a computer's models are set up on the computer.
                    signIn: embedded ? { push(.account) } : nil,
                    chatGPT: embedded ? { Task { if let issue = await ChatGPTAccount.shared.signIn() { remote.notice = issue } } } : nil,
                    claude: {
                        nil
                    }(),
                    ability: { abilityPage($0, leave: $1) })
                ChatScreen(chat: remote, actions: chatActions, panel: $feature,
                           hostName: harnessName,
                           hostDetail: headerDetail,
                           subagents: subagents.generation == remote.connection?.sessionGeneration ? (subagents.count, subagents.running) : (0, 0),
                           connectingSoon: connectingSoon, resuming: resumePending || (startingEngine && engineStart?.session != nil),
                           onPhone: embedded, relaunch: embedded && EmbeddedEngine.shared.needsRelaunch)
                    // Drawn again for what it is given, not each time the layout around it (the keyboard, the sidebar)
                    // builds it again.
                    .equatable()
                    .modifier(ConversationAnnotation(session: activitySession))
                    // Kept (its place, draft and scroll for when the group is left) but out of sight, reach and
                    // VoiceOver.
                    .opacity(covered ? 0 : 1).allowsHitTesting(!roomOpen)
                    .accessibilityHidden(hidden || roomOpen).environment(\.chatCovered, covered).environment(\.leavingForRoom, leavingForRoom)
        }
    }

    private var leavingForRoom: Bool {
        false
    }

    private var covered: Bool {
        false
    }

    private var roomOpen: Bool {
        false
    }

    /// The conversation list: header, search, the rows, then the host and the two round buttons.
    private func drawerColumn(width: CGFloat) -> some View {
                    VStack(alignment: .leading, spacing: 0) {
                        if !selectingRows {
                        drawerHeader
                        }
                        if let batch = hostArchive {
                            HStack {
                                Text(batch.rows.count == 1 ? String(localized: "已归档「") + batch.rows[0].title + String(localized: "」") : String(localized: "已归档 \(batch.rows.count) 个对话")).lineLimit(1)
                                Spacer()
                                Button("撤销") { hostArchive = nil }
                            }.padding(.horizontal)
                        }
                        if let issue { Text(issue).font(.caption).padding(.horizontal) }
                        Group {
                            if let host = remote.connection, remote.online {
                                RemoteSessionRows(host: host, scope: hostScope, workspace: remote.workspace, query: "", open: { id in
                                    guard remote.connection === host else { return }
                                    Tap.go(); close(); leaveRoom()
                                    if id != host.sessionID { Task { await remote.openSession(id) } }
                                }, share: { row in
                                    close(); openShare(nil); hostShare = (host, row)
                                }, archive: { rows in
                                    if !rows.isEmpty { hostArchive = (host, rows, UUID()) }
                                }, deleted: { ids in
                                    // What memory learned from a deleted conversation on 本机 goes with it.
                                    if embedded { Task { for id in ids { await PAKernel.forget(session: id) } } }
                                    if remote.connection === host, ids.contains(host.sessionID) { Task { await remote.openSession(nil) } }
                                }, archiveBusy: hostArchive != nil || archiveTask != nil,
                                   hostName: harnessName, selectionChanged: { selectingRows = $0 },
                                   newIncognito: embedded && PAKernel.present ? { newIncognitoChat() } : nil,
                                   newChat: { newChat() }, lead: drawerLead(bots: host))
                                    .id(ObjectIdentifier(host))
                            } else if connectingSoon, !hostScope.isEmpty {
                                // While the engine starts: the side chats as the drawer last showed them, in the same card;
                                // without that, the conversations the phone remembers.
                                let face = DrawerFace.shown(hostScope)
                                if face.isEmpty {
                                    ScrollView { drawerLead(bots: nil) }
                                } else {
                                    DrawerFaceRows(face: face, current: pendingCachedSession?.id ?? engineSession, incognito: embedded,
                                                   lead: drawerLead(bots: nil)) { id in
                                        pendingCachedSession = (hostScope, id)
                                        Tap.go(); close(); leaveRoom()
                                    }
                                }
                            } else { ScrollView { drawerLead(bots: nil) } }
                        }.listStyle(.plain).scrollContentBackground(.hidden)
                        if !selectingRows {
                        // Library and 设置 at the foot. Which device the chat is on is chosen in 我的设备, on Pallas's page.
                        // The list fades out under them instead of being cut off by their edge.
                        // Side by side, or one above the other when the text is too large for that.
                        let foot = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
                        foot {
                            drawerButton(String(localized: "资料库"), "books.vertical", id: "drawerFeatures") { Tap.go(); push(.features) }
                            drawerButton(String(localized: "设置"), "sliders", id: "drawerSettings") { Tap.go(); push(.settings) }
                        }.padding(.horizontal, DrawerGrid.edge).padding(.top, 8).padding(.bottom, 8)
                            .background(alignment: .top) {
                                LinearGradient(colors: [ChatColors.sidebar.opacity(0), ChatColors.sidebar], startPoint: .top, endPoint: .bottom)
                                    .frame(height: 28).offset(y: -28).allowsHitTesting(false)
                            }
                        }
                    }.padding(.top, 10).frame(width: width)
                    .foregroundStyle(ChatColors.ink)
    }

    /// What heads the side chats' list and scrolls away with it, as the Mac's sidebar does: 房间, then DS Bot's rows.
    private func drawerLead(bots host: Harness?) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 0) {
            if let host {
                DSBotSidebarRows(host: host, scope: hostScope, hostName: harnessName, currentSession: host.sessionID, botSession: remote.botSession) { id in
                    Tap.go(); close(); leaveRoom(); Task { await remote.openSession(id, bot: true) }
                }.id(ObjectIdentifier(host))
            }
        }.frame(maxWidth: .infinity, alignment: .leading))
    }

    /// A 48 pt capsule at the foot of the drawer, icon and name (Library, 设置), as wide as its words.
    private func drawerButton(_ label: String, _ symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                LineGlyph(name: symbol, size: 18)
                Text(label).font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }.foregroundStyle(ChatColors.ink).padding(.horizontal, 20).padding(.vertical, 6).frame(minHeight: 48)
                .background(ChatColors.raised, in: Capsule()).overlay(Capsule().strokeBorder(ChatColors.ink.opacity(0.09), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.05), radius: 4, y: 2).contentShape(Capsule())
        }.buttonStyle(.pressable).accessibilityLabel(label).accessibilityIdentifier(id)
    }

    @ViewBuilder private func destination(_ route: ShellRoute) -> some View {
        Group {
            switch route {
            case .features: libraryPage
            case .configureAI:
                if embedded {
                    if ThirdPartyProviders.load().isEmpty { DirectAccessPage(providerID: nil) }
                    else { ThirdPartyListPage() }
                }
                else { HostModelsPage(remote: remote, host: remote.connection, hostLabel: harnessName) }
            case .account: DeepSeekAccountPage()
            case .settings:
                PreferencesView(remote: remote, hostName: harnessName,
                                openRemoteHosts: { push(.manageHosts) },
                                openSSHHosts: { push(.sshHosts) },
                                ability: { abilityPage($0) { $0() } },
                                sendInChat: say,
                                engineChanged: setEngine, onPhone: embedded)
            case .schedule(let id):
                if let host = liveHost {
                    ScheduleOpener(host: host, id: id) { session in path.removeAll(); leaveRoom(); Task { await remote.openSession(session) } }
                }
            case .task(let id):
                EmptyView().id(id)
            case .manageHosts: devicesPage { $0() }
            case .sshHosts:
                SSHHostsPage(connected: { profile, link in Task { await arrive(on: profile, link: link) } },
                             active: activeRemote,
                             switchToPhone: activeRemote == nil || !engineEnabled ? nil : { Task { await activateEmbedded(because: "switch-to-phone") } },
                             pushed: true,
                             forgotten: hostForgotten)
            case .sessionInfo:
                ScrollView {
                    QuickSessionInfo(title: openTitle ?? String(localized: "新对话"), hostName: harnessName,
                                     workspace: remote.workspace, model: ModelName.display(remote.modelName, provider: remote.modelProvider)) { feature = .models }.padding()
                }.background(ChatColors.page.ignoresSafeArea()).navigationTitle("对话信息")
            case .search:
                if let host = remote.connection { searchPage(host).toolbar(.hidden, for: .navigationBar) } else { hostGone }
            case .panel(let panel):
                if let host = remote.connection {
                    HostPanelView(panel: panel, chat: remote, host: host, pushed: true, showChat: { path.removeAll() })
                } else { hostGone }
            }
        }
        .toolbarRole(.editor)
    }

    private var hostGone: some View {
        ContentUnavailableView("设备已断开", systemImage: "bolt.horizontal.circle", description: Text("重新连接后再打开。"))
    }

    /// 搜索对话, over the drawer and from the Library: a pick opens in the chat.
    private func searchPage(_ host: Harness) -> some View {
        HostSessionSearchPage(host: host, hostName: harnessName) { id in
            guard remote.connection === host else { return }
            close(); path.removeAll(); leaveRoom()
            if id != host.sessionID { Task { await remote.openSession(id) } }
        }
    }

    private func openShare(_ focus: UUID?) {
        hostShare = nil
        hostShareMessages = nil
        shareFocus = focus
        shareLoadFailed = nil
        page = .share
    }

    /// 回放或对话文件的「接着聊」：在当前主机开一个新对话，原来的记录作为 conversation.md 附上。
    private func continueReplay(_ transcript: String) {
        panels.snap(.drawer, open: false)
        externalReplay = nil
        page = nil
        path.removeAll()
        guard remote.connection != nil else {
            remote.notice = String(localized: "先连上本机或一台电脑，再接着聊。")
            return
        }
        Task {
            do {
                let item = try await Task.detached {
                    try DraftAttachment.temporaryFile(Data(transcript.utf8), name: "conversation.md")
                }.value
                guard await remote.openSession(nil, initialDraft: AppPrompts.continueFromAttachment) else { return }
                remote.attach([item])
            } catch { remote.notice = String(localized: "没能准备对话记录：") + error.localizedDescription }
        }
    }

    /// Back in front: iOS may have taken 本机引擎's listener while the app was suspended. When the
    /// engine no longer answers, reconnect to the same conversation.
    private func reviveEmbedded() async {
        let plan = remote.deliveryGeneration
        guard embedded, EmbeddedEngine.enabled, !startingEngine, remote.phase != .connecting,
              let endpoint = EmbeddedEngine.shared.endpoint else { return }
        var deadListener = false
        if remote.phase != .offline {
            if await EmbeddedEngine.answers(endpoint) {
                UITrace.note("revive: engine answers, no reconnect")
                return
            }
            deadListener = true
        }
        guard embedded, plan == remote.deliveryGeneration else { return }
        UITrace.note("revive: reconnect chat=\(remote.phase) session=\(Log.session(remote.connection?.sessionID ?? engineSession))")
        await activateEmbedded(resume: remote.connection?.sessionID ?? engineSession, because: "foreground",
                               preserveNavigation: true, plan: plan, knownDead: deadListener)
    }

    /// The engine's connection dropped on its own while the app is in front (an error, not the user
    /// switching conversations or hosts): reconnect to the same conversation, at most three times a
    /// minute so a failing engine cannot spin.
    private var willReconnectAfterDrop: Bool {
        (embedded && EmbeddedEngine.enabled || deviceToRevive != nil)
            && UIApplication.shared.applicationState == .active && remote.notice != nil
            && dropReconnects.filter { Date().timeIntervalSince($0) < 60 }.count < 3
    }

    private func reconnectAfterDrop() async {
        let plan = remote.deliveryGeneration
        // First drop retries quickly (e.g. a socket reclaimed while backgrounded); repeated drops back off.
        let recentDrops = dropReconnects.filter { Date().timeIntervalSince($0) < 60 }.count
        try? await Task.sleep(for: .milliseconds(recentDrops == 0 ? 100 : 1000))
        // Cleared in the same turn `activateEmbedded` marks itself as starting: no offline frame between.
        defer { connectPending = false; resumePending = false }
        guard UIApplication.shared.applicationState == .active,
              remote.deliveryGeneration == plan, remote.phase == .offline, remote.notice != nil else { return }
        if !embedded {
            await reconnectDevice(reason: "dropped")
            return
        }
        guard EmbeddedEngine.enabled else { return }
        let now = Date()
        dropReconnects = dropReconnects.filter { now.timeIntervalSince($0) < 60 } + [now]
        guard dropReconnects.count <= 3 else {
            Log.engine.error("connection keeps dropping; automatic reconnect paused")
            return
        }
        await activateEmbedded(resume: engineSession, because: "dropped", preserveNavigation: true, plan: plan)
    }

    /// 设置 › 本机引擎: on connects to it when nothing else is in use; off lets it go.
    private func setEngine(_ on: Bool) {
        if on {
            if remote.connection == nil { Task { await activateEmbedded(because: "setting") } }
        } else if embedded {
            disconnectHost()
        }
    }

    private func finishHostArchive() {
        guard let batch = hostArchive else { return }
        hostArchive = nil
        var background = UIBackgroundTaskIdentifier.invalid
        func endBackgroundTask() {
            if background != .invalid { UIApplication.shared.endBackgroundTask(background); background = .invalid }
        }
        background = UIApplication.shared.beginBackgroundTask(withName: "Host session archive") {
            archiveTask?.cancel()
            endBackgroundTask()
        }
        archiveTask = Task {
            defer {
                endBackgroundTask()
                archiveTask = nil
            }
            for row in batch.rows {
                guard !Task.isCancelled, remote.connection === batch.host else {
                    issue = String(localized: "归档中断，请重新连接后检查对话列表。")
                    return
                }
                do { try await batch.host.setArchived(true, session: row.id) }
                catch { issue = String(localized: "归档「") + row.title + String(localized: "」失败，已停止本批操作。") + error.localizedDescription; return }
            }
        }
    }

    private func releaseTunnel() {
        if let link = tunnel {
            tunnel = nil
            Task { await link.close() }
        }
    }

    /// Connects to 本机引擎, first making it listen again if iOS took its listener while the app was
    /// suspended. `resume` reconnects to that conversation quietly, keeping open pages and the draft;
    /// only when that conversation does not open at all does a new one open instead.
    private func activateEmbedded(resume session: String? = nil, because reason: String, preserveNavigation: Bool = false,
                                  plan initialPlan: UUID? = nil, knownDead: Bool = false) async {
        guard EmbeddedEngine.enabled else { return }
        guard !startingEngine, !preserveNavigation || remote.phase != .connecting else {
            Log.engine.notice("reconnect (\(reason, privacy: .public)) skipped: already connecting")
            return
        }
        if session == nil, embedded, remote.connection != nil, remote.phase == .ready || remote.phase == .replying {
            if !preserveNavigation { close(); page = nil }
            return
        }
        Log.engine.notice("reconnect (\(reason, privacy: .public)) session=\(Log.session(session), privacy: .public)")
        // Heading to the main conversation: its header and kept rows show at once, so the screen does not
        // change from 「正在启动」 to the conversation.
        if PAKernel.present && (session == nil && pendingCachedSession == nil || PAKernel.isSegment(session)) { remote.previewMainThread() }
        else { remote.notOpeningMain() }
        cancelConnection()
        let plan = initialPlan ?? remote.changeDeliveryRoute()
        engineStart = (plan, session)
        do {
            let asked = Date()
            let endpoint = try await EmbeddedEngine.shared.reachable(knownDead: knownDead)
            let reached = Date()
            // Where opening the conversation waited, when it was long enough to be seen.
            defer {
                let engine = reached.timeIntervalSince(asked), thread = Date().timeIntervalSince(reached)
                if engine + thread > 1 { UITrace.note(String(format: "open (%@): engine %.1f s, main thread %.1f s", reason, engine, thread)) }
            }
            guard remote.deliveryGeneration == plan else { return }
            let targetSession: String?
            if let session, PAKernel.isSegment(session) {
                // The main conversation may have moved on to a new segment while the app was away.
                targetSession = (try? await PAKernel.ensureMainThread()) ?? session
                guard remote.deliveryGeneration == plan else { return }
            } else if let session {
                targetSession = session
            } else if let pending = pendingCachedSession, pending.scope == "embedded" {
                targetSession = pending.id
                pendingCachedSession = nil
            } else {
                // Nothing chosen: the main conversation, as Pallas opens by default (a new one without it).
                targetSession = try? await PAKernel.ensureMainThread()
                guard remote.deliveryGeneration == plan else { return }
            }
            let there: String? = nil
            let previous = embedded ? (liveHost?.sessionID ?? engineSession ?? targetSession) : remote.connection?.sessionID ?? there
            remote.parkComposer(for: .init(scope: embedded || hostScope.isEmpty ? "embedded" : hostScope, session: previous))
            disconnectHost(preserving: plan)
            embedded = true
            if targetSession == nil && !preserveNavigation { close(); page = nil; path.removeAll() }
            Task {
                guard remote.deliveryGeneration == plan else { return }
                engineSession = targetSession
                await remote.connectEmbedded(address: endpoint.address, token: endpoint.token, resuming: targetSession, plan: plan) {
                    guard embedded else { return false }
                    engineStart = (plan, nil)
                    engineSession = nil
                    return true
                } afterSnapshot: {
                    engineStart = nil
                    engineSession = remote.connection?.sessionID
                    if let arrivalNotice { remote.notice = arrivalNotice; self.arrivalNotice = nil }
                }
                if engineStart?.plan == plan { engineStart = nil }
            }
        } catch {
            guard remote.deliveryGeneration == plan else { return }
            engineStart = nil
            Log.engine.error("reconnect (\(reason, privacy: .public)) failed: \(Log.reason(error), privacy: .public)")
            issue = error.localizedDescription
            if page == nil { remote.notice = issue }
        }
    }

    private func disconnectHost(preserving plan: UUID? = nil) {
        cancelConnection()
        embedded = false
        remote.disconnect(preserving: plan)
        releaseTunnel()
        if !lastProfile.isEmpty { lastProfile = "" }
    }

    /// `resume`: the conversation to go back to on this computer (a new one opens when it is gone).
    /// `quiet`: an automatic reconnect; a failure shows in the chat instead of an alert.
    private func activate(_ host: HostProfile, link: SSHTunnel, plan pendingPlan: UUID? = nil, resume: String? = nil, quiet: Bool = false) {
        let plan = pendingPlan ?? remote.changeDeliveryRoute()
        guard remote.deliveryGeneration == plan else { Task { await link.close() }; return }
        remote.notOpeningMain()
        embedded = false
        issue = nil
        connectionError = nil
        let scope = host.id.uuidString
        // What was typed for that conversation waits for it to open again.
        if resume != nil { remote.parkComposer(for: .init(scope: scope, session: resume)) }
        remote.disconnect(preserving: plan)
        releaseTunnel()
        tunnel = link
        if lastProfile != scope { lastProfile = scope }
        if !quiet {
            close()
            page = nil
            path.removeAll()
        }
        Task {
            connectingID = nil
            var opened = false
            let didOpen = {
                opened = true
            }
            if let resume {
                await remote.connect(address: link.address, token: link.token, resuming: resume, scope: scope, plan: plan,
                                     beginReplacement: { tunnel === link }, afterSnapshot: didOpen)
            } else {
                await remote.connect(address: link.address, token: link.token, plan: plan) { didOpen() }
            }
            if tunnel === link, remote.phase == .offline, !remote.branchingSession {
                if !opened, !quiet, let notice = remote.notice {
                    connectionError = HostError(String(localized: "没能连上这台电脑"), detail: notice)
                }
                releaseTunnel()
            }
        }
    }

    private func reconnect(_ profile: HostProfile, plan initialPlan: UUID? = nil, quiet: Bool = false) async {
        guard connectingID == nil else { return }
        if tunnel != nil, lastProfile == profile.id.uuidString, remote.connection != nil {
            close(); page = nil; return
        }
        let plan = initialPlan ?? remote.changeDeliveryRoute()
        connectingID = profile.id
        issue = nil
        var handedOff = false
        defer { if !handedOff && !Task.isCancelled { connectingID = nil } }
        do {
            let host = profile
            let id = host.id.uuidString
            let link = try await SSHTunnel.open(host, secret: Vault.read(id), passphrase: Vault.read(id + "/pass"), token: Vault.read(id + "/token"))
            guard !Task.isCancelled else { await link.close(); return }
            FeatureUse.note("ssh")
            handedOff = true
            await arrive(on: host, link: link, plan: plan, quiet: quiet)
        } catch {
            guard !Task.isCancelled else { return }
            let failure = SSHFailure.explain(error, at: .connect)
            if quiet { remote.notice = failure.message; return }
            connectionError = HostError(failure.message, code: failure.code,
                detail: "\(profile.name.isEmpty ? profile.address : profile.name) · \(profile.address):\(profile.port)\n" + (failure.detail ?? ""))
        }
    }

    /// Each device has its own Pallas: a computer that was just chosen opens on its main conversation, one that is come back
    /// to (`plan`: a relaunch, a dropped link) on what was open there.
    private func arrive(on host: HostProfile, link: SSHTunnel, plan: UUID? = nil, quiet: Bool = false) async {
        let main = await link.mainConversation()
        guard !Task.isCancelled else { await link.close(); return }
        if let display = main?.name { UserDefaults.standard.set(display, forKey: "paHostDisplay." + host.id.uuidString) }
        meet(host.id.uuidString, main: main?.session, segments: main?.segments ?? [], name: main?.name)
        let open = Self.remoteSession(for: host.id)
        activate(host, link: link, plan: plan, resume: plan == nil ? remote.deviceMain ?? open : open, quiet: quiet)
    }

    /// What a device says of its own main conversation. One that has just started may not know it yet: then what it said
    /// last time holds.
    private func meet(_ device: String, main: String?, segments: [String], name: String?) {
        let key = AppProfile.key("deviceMain." + device), kept = UserDefaults.standard.stringArray(forKey: key) ?? []
        let known = main == nil ? kept : segments.contains(main!) ? segments : segments + [main!]
        remote.deviceSegments = known
        remote.deviceMain = main ?? known.last
        remote.deviceName = name
        for segment in known { HostSessionRow.rememberDeviceMain(segment) }
        if main != nil, known != kept { UserDefaults.standard.set(known, forKey: key) }
    }


    private func cancelConnection() {
        connectionTask?.cancel()
        connectionTask = nil
        connectingID = nil
    }

    private func show() {
        if docked { withAnimation(Motion.std(Motion.standard)) { sidebarCollapsed.toggle() } } else { sidebarTaps.slides(from: panels.drawer, to: 1); panels.open(.drawer) }
    }
    private func slideQuick(open: Bool) {
        quickTaps.slides(from: panels.quick, to: open ? 1 : 0)
        if !open, panels.quickShown { remote.landsAt = Date().addingTimeInterval(Motion.landing) }
        open ? panels.open(.quick) : panels.close(.quick)
    }
    private func close() {
        if panels.drawerShown { remote.landsAt = Date().addingTimeInterval(Motion.landing) }
        sidebarTaps.slides(from: panels.drawer, to: 0); panels.close(.drawer)
    }
    /// 侧栏占屏幕宽的 83%，最多 365；右边留着对话那张卡片的一条，点它就回去。
    private func drawerWidth(_ bounds: GeometryProxy) -> CGFloat { min(bounds.size.width * 0.83, 365).rounded() }
    /// 卡片推开多远：侧栏的宽，加上横屏时左边的安全区。
    private func drawerTravel(_ bounds: GeometryProxy) -> CGFloat { drawerWidth(bounds) + bounds.safeAreaInsets.leading }
    /// 任务面板 350 宽，至少给聊天留 56。
    private func quickWidth(_ bounds: GeometryProxy) -> CGFloat {
        min(350 + bounds.safeAreaInsets.trailing, bounds.size.width - 56)
    }
    private func newChat() {
        Tap.go(); close(); leaveRoom()
        Task { await remote.openSession(nil) }
    }

    /// 无痕旁聊: a new side conversation marked before its first message, so nothing of it reaches memory.
    private func newIncognitoChat() {
        Tap.go(); close(); leaveRoom()
        Task {
            guard await remote.openSession(nil), let id = remote.connection?.sessionID, !id.isEmpty else { return }
            await PAKernel.markIncognito(id)
        }
    }

    /// The top of the drawer: Pallas (or the computer the chat is on, which picks another) with search across from it, a
    /// rule, then the main conversation, filled while it is the one open. The portrait's dot says what Pallas is doing
    /// (green while it works, amber while something waits on you); the main conversation's second line says it in words,
    /// only while there is something to say.
    private var portraitVisible: Bool { !panels.quickShown && !searching && !onboarding && modal == nil && path.isEmpty }

    private var drawerHeader: some View {
        let running: [String] = []
        let waiting: (isApproval: Bool, summary: String)? = nil
        let device = remote.deviceName ?? harnessName
        let main = PAKernel.present
        let current = main && !roomOpen && remote.isMain
        return VStack(spacing: 0) {
            DrawerLine(height: 52) {
                DrawerPortrait(remote: remote, overall: PallasMood.current, visible: portraitVisible)
            } words: {
                // Which device the chat is on, only while that is not this one; otherwise chosen in 我的设备.
                if embedded || activeRemote == nil {
                    Text(verbatim: PallasName.current).font(.title3.weight(.semibold)).lineLimit(1).accessibilityAddTraits(.isHeader)
                } else {
                    Button { push(.manageHosts) } label: {
                        HStack(spacing: 6) {
                            Text(verbatim: device).font(.title3.weight(.semibold)).lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(ChatColors.muted)
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .accessibilityLabel(String(localized: "我的设备")).accessibilityValue(device)
                    .accessibilityIdentifier("drawerDevice")
                }
            } end: {
                Button { withAnimation(Motion.enter(Motion.standard)) { searching = true } } label: { DrawerMark(symbol: "magnifyingglass") }
                    .buttonStyle(.pressable).disabled(remote.connection == nil)
                    .accessibilityLabel("搜索对话").accessibilityIdentifier("drawerSearch")
            }
            Rectangle().fill(ChatColors.ink.opacity(0.09)).frame(height: 1).padding(.horizontal, DrawerGrid.edge + 4).padding(.top, 10).padding(.bottom, 12)
            Button { if embedded && EmbeddedEngine.enabled { openMainThread() } else { openDeviceMain() } } label: {
                DrawerLine(height: 54) {
                    DrawerMark(symbol: main ? "bubble.left" : "square.and.pencil")
                } words: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(main ? String(localized: "主对话") : String(localized: "新对话")).font(.body.weight(.semibold)).lineLimit(1)
                        if let waiting {
                            Text((waiting.isApproval ? String(localized: "等你确认：") : String(localized: "等你回答：")) + waiting.summary)
                                .font(.footnote).foregroundStyle(SettingsStyle.warning).lineLimit(1)
                        } else if let first = running.first {
                            Text(verbatim: first).font(.footnote).foregroundStyle(ChatColors.muted).lineLimit(1)
                        }
                    }
                }
                .background(DrawerRowFill(on: current))
            }
            .buttonStyle(DrawerRowStyle())
            .accessibilityElement(children: .combine)
            .accessibilityLabel(main ? String(localized: "主对话") : String(localized: "新对话")).accessibilityIdentifier("drawerMainThread")
            .accessibilityValue(current ? String(localized: "当前对话") : "")
        }
        .padding(.bottom, 4)
    }

    /// The main conversation of the device the chat is on.
    private func openDeviceMain() {
        Tap.go(); close(); leaveRoom()
        guard let main = remote.deviceMain, let host = remote.connection, host.sessionID != main else { return }
        Task { await remote.openSession(main) }
    }

    private func openMainThread() {
        guard PAKernel.present else { newChat(); return }
        Tap.go(); close(); leaveRoom()
        Task {
            do {
                guard let id = try await PAKernel.ensureMainThread() else { return }
                if remote.connection?.sessionID != id { await remote.openSession(id) }
            } catch { remote.notice = error.localizedDescription }
        }
    }

    // MARK: Siri, Shortcuts, Spotlight, Handoff

    /// The conversation on screen, for Handoff and for Siri to know what 「这个」 is.
    private var activitySession: String? {
        guard let host = remote.connection, !remote.botSession, !host.sessionID.isEmpty, remote.online else { return nil }
        return host.sessionID
    }

    /// A Spotlight result or a Handoff: open that conversation.
    private func reopen(_ session: String, scope: String?) {
        let scope = scope ?? ConversationIndex.shared.records[session]?.scope ?? hostScope
        Task { _ = try? await IntentRouter.shared.submit(.open(session, scope: scope)) }
    }

    private func runIntent(_ id: UUID) async {
        let router = IntentRouter.shared
        guard let action = router.take(id) else { return }
        Log.engine.notice("intent \(String(describing: action), privacy: .private) begins")
        do { router.finish(id, .success(try await perform(action, requestID: id))) }
        catch {
            Log.engine.error("intent failed: \(error.localizedDescription, privacy: .public)")
            router.finish(id, .failure(error))
        }
    }

    private func perform(_ action: IntentRouter.Action, requestID: UUID) async throws -> IntentRouter.Outcome {
        var scope: String?
        switch action {
        case .ask(_, _, let wanted, _): scope = wanted
        case .open(_, let wanted): scope = wanted
        case .newConversation, .mainConversation: scope = nil
        }
        try await readyHost(scope: scope)
        try IntentRouter.shared.checkPending(requestID)
        guard let host = remote.connection else { throw IntentFailure(String(localized: "Pallas Agent 没能连上引擎。")) }
        close(); page = nil; path.removeAll(); leaveRoom()
        searching = false
        switch action {
        case .newConversation:
            guard await remote.openSession(nil) else {
                throw IntentFailure(remote.notice ?? String(localized: "没能打开这个对话。"))
            }
        case .mainConversation:
            let main = try await mainSession()
            if main == nil || host.sessionID != main || remote.botSession {
                guard await remote.openSession(main) else { throw IntentFailure(remote.notice ?? String(localized: "没能打开这个对话。")) }
            }
        case .open(let wanted, _):
            let session = ConversationIndex.entityID(wanted) == ConversationIndex.mainID ? try await mainSession() ?? wanted : wanted
            if host.sessionID != session || remote.botSession { await remote.openSession(session) }
            if remote.connection?.sessionID != session { throw IntentFailure(remote.notice ?? String(localized: "没能打开这个对话。")) }
        case .ask(let text, let wanted, _, _):
            let main = wanted.map { ConversationIndex.entityID($0) == ConversationIndex.mainID } ?? true ? try await mainSession() : nil
            let session = main ?? (wanted == ConversationIndex.newID ? nil : wanted)
            if let session, session != host.sessionID || remote.botSession { await remote.openSession(session) }
            if main != nil, remote.connection?.sessionID != main { throw IntentFailure(remote.notice ?? String(localized: "没能打开主对话。")) }
            // One asked for on its own, or whose conversation is busy, starts a conversation of its own.
            if main == nil, session == nil || remote.phase != .ready || remote.botSession || remote.connection?.sessionID != session {
                guard await remote.openSession(nil) else {
                    throw IntentFailure(remote.notice ?? String(localized: "没能打开这个对话。"))
                }
            }
            // The main conversation reads what comes while it works, like a message typed there.
            let steer = main != nil && remote.phase == .replying
            guard remote.phase == .ready || steer, let target = remote.connection else { throw IntentFailure(String(localized: "Pallas Agent 正忙，稍后再试。")) }
            try IntentRouter.shared.willSend(requestID)
            await remote.send(text, steer: steer, requestID: requestID)
            guard remote.connection === target, remote.messages.contains(where: { $0.requestID == requestID && !$0.failed }) else {
                throw IntentFailure(remote.notice ?? String(localized: "没能发出去。"))
            }
        }
        guard let current = remote.connection else { throw IntentFailure(String(localized: "Pallas Agent 没能连上引擎。")) }
        return IntentRouter.Outcome(session: current.sessionID, scope: hostScope, title: remote.title, requestID: requestID)
    }

    /// The main conversation of the device the chat is on, in the segment it is at; nil where there is none.
    private func mainSession() async throws -> String? {
        embedded ? try await PAKernel.ensureMainThread() : remote.deviceMain
    }

    /// Connected and idle enough to take a request, on the host `scope` names when it names one.
    private func readyHost(scope: String?) async throws {
        func live() -> Bool {
            remote.connection != nil && (remote.phase == .ready || remote.phase == .replying) && !remote.switchingSession
                && (scope == nil || scope == hostScope)
        }
        if live() { return }
        if let scope, scope != hostScope {
            if scope == "embedded" { await activateEmbedded(because: "intent") }
            else if let profile = hosts.first(where: { $0.id.uuidString == scope }) { await reconnect(profile) }
            else { throw IntentFailure(String(localized: "这个对话所在的设备现在连不上。")) }
        }
        for attempt in 0..<120 where !live() {
            // Nothing on its way after the first seconds: start 本机引擎 (what the app opens on by default).
            if attempt == 12, remote.phase == .offline, !connectPending, !startingEngine, embedded, scope == nil || scope == "embedded" {
                await activateEmbedded(because: "intent")
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        guard live() else { throw IntentFailure(String(localized: "Pallas Agent 没能连上引擎。")) }
    }
}


/// A pairing code that reached the app as a link.
struct PairLink: Identifiable {
    let id = UUID()
    let code: String
}

/// The drawer's Pallas: its mood follows the turn and what waits on you, so it is drawn on its own and the drawer
/// (the whole shell) is not drawn again when a reply starts or ends.
private struct DrawerPortrait: View {
    let remote: Conversation
    /// From the confirmation inbox and the task ledger, which the shell watches.
    let overall: PallasMood
    let visible: Bool

    var body: some View {
        let mood: PallasMood = !remote.interactions.isEmpty || overall == .waiting ? .waiting
            : remote.phase == .replying ? .working : overall
        PallasAvatar(mood: mood, size: 40, lively: true, cue: remote.manul.cue)
            .environment(\.manulVisible, visible)
            .overlay(alignment: .bottomTrailing) {
                if mood != .idle {
                    Circle().fill(mood == .waiting ? SettingsStyle.warning : SettingsStyle.ok)
                        .frame(width: 8, height: 8).breathing(mood == .working)
                        .frame(width: 13, height: 13).background(ChatColors.sidebar, in: Circle())
                }
            }
    }
}

/// What the shell does as turns start and end: the browser tools and the keep-alive learn whether a turn runs, the
/// subagent count is read again, drafts handed back are restored, and [phaseChanged] hears every change (a dropped
/// connection reconnects). The shell's own body reads no `phase`, so it is not drawn again for each turn.
private struct ShellTurnWatch: View {
    let remote: Conversation
    let embedded: Bool
    let hostScope: String
    @Binding var subagents: (generation: UUID?, count: Int, running: Int)
    let phaseChanged: (Conversation.Phase, Conversation.Phase) -> Void
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Color.clear
            .task(id: "\(hostScope)/\(remote.connection?.sessionGeneration.uuidString ?? "")/\(remote.phase)/\(scenePhase)") {
                guard scenePhase == .active else { if subagents.generation != nil { subagents.generation = nil }; return }
                guard remote.online, let host = remote.connection, !host.sessionID.isEmpty else { return }
                remote.restoreUnsent(scope: hostScope)
                let generation = host.sessionGeneration
                if remote.phase == .replying, subagents.generation == generation { return }
                guard let all = try? await HostSessionRow.list(host), !Task.isCancelled,
                      remote.connection === host, host.sessionGeneration == generation else { return }
                let children = all.filter { $0.parent == host.sessionID }
                let counted = (generation: Optional(generation), count: children.count, running: children.filter(\.running).count)
                if subagents != counted { subagents = counted }
                if remote.phase == .ready {
                    _ = HostReadHistory.update(all, current: host.sessionID, scope: hostScope)
                    ConversationIndex.shared.update(all, scope: hostScope)
                }
            }
            .onChange(of: remote.phase == .replying, initial: true) { _, replying in
                BrowserTools.shared.turnRunning = replying
                // The engine on the phone reports its own turns; one on a computer only shows here.
                TurnKeepAlive.shared.remoteReplying(replying && !embedded)
            }
            .onChange(of: remote.phase) { old, new in phaseChanged(old, new) }
    }
}

/// What the chat screen calls that belongs to the shell: one object for the shell's life, set on each of its passes, so
/// the screen compares equal across them.
@MainActor
final class ChatActions {
    private(set) var menu: () -> Void = {}
    private(set) var share: (UUID) -> Void = { _ in }
    private(set) var draftAddress: () -> Conversation.DraftAddress = { .init(scope: "", session: nil) }
    private(set) var switchHost: () -> Void = {}
    private(set) var openTasks: (() -> Void)?
    private(set) var reconnect: (() -> Void)?
    private(set) var configureAI: (() -> Void)?
    private(set) var signIn: (() -> Void)?
    private(set) var chatGPT: (() -> Void)?
    private(set) var claude: (() -> Void)?
    /// The page of one thing Pallas can use, on Pallas's page.
    private(set) var ability: (Ability, @escaping (@escaping () -> Void) -> Void) -> AnyView = { _, _ in AnyView(EmptyView()) }

    func update(menu: @escaping () -> Void, share: @escaping (UUID) -> Void, draftAddress: @escaping () -> Conversation.DraftAddress,
                switchHost: @escaping () -> Void, openTasks: (() -> Void)?, reconnect: (() -> Void)?, configureAI: (() -> Void)?,
                signIn: (() -> Void)?, chatGPT: (() -> Void)?, claude: (() -> Void)?,
                ability: @escaping (Ability, @escaping (@escaping () -> Void) -> Void) -> AnyView) {
        self.menu = menu; self.share = share; self.draftAddress = draftAddress; self.switchHost = switchHost
        self.openTasks = openTasks; self.reconnect = reconnect; self.configureAI = configureAI
        self.signIn = signIn; self.chatGPT = chatGPT; self.claude = claude; self.ability = ability
    }
}

/// The chat screen as the shell places it: compared by what it is given (which actions exist, not the closures), so the
/// screen is not drawn again when the shell's layout builds it anew.
private struct ChatScreen: View, Equatable {
    let chat: Conversation
    let actions: ChatActions
    @Binding var panel: HostPanel?
    let hostName: String
    let hostDetail: String
    let subagents: (count: Int, running: Int)
    let connectingSoon: Bool
    let resuming: Bool
    let onPhone: Bool
    let relaunch: Bool
    /// Which of the optional actions there were when this was made: the screen shows a button for each one that is
    /// there. Read here, since the actions object is the same one on every pass.
    private let offered: [Bool]
    /// The panel open when this was made (the binding itself reads what is open now, on both sides of `==`).
    private let panelShown: HostPanel?

    init(chat: Conversation, actions: ChatActions, panel: Binding<HostPanel?>, hostName: String, hostDetail: String,
         subagents: (count: Int, running: Int), connectingSoon: Bool, resuming: Bool, onPhone: Bool, relaunch: Bool) {
        self.chat = chat; self.actions = actions; _panel = panel
        self.hostName = hostName; self.hostDetail = hostDetail; self.subagents = subagents
        self.connectingSoon = connectingSoon; self.resuming = resuming; self.onPhone = onPhone; self.relaunch = relaunch
        panelShown = panel.wrappedValue
        offered = [actions.openTasks != nil, actions.reconnect != nil, actions.configureAI != nil, actions.signIn != nil,
                   actions.chatGPT != nil, actions.claude != nil]
    }

    static func == (a: Self, b: Self) -> Bool {
        a.chat === b.chat && a.actions === b.actions && a.panelShown == b.panelShown && a.hostName == b.hostName
            && a.hostDetail == b.hostDetail && a.subagents == b.subagents && a.connectingSoon == b.connectingSoon
            && a.resuming == b.resuming && a.onPhone == b.onPhone && a.relaunch == b.relaunch && a.offered == b.offered
    }

    var body: some View {
        ChatView(chat: chat, menu: { [actions] in actions.menu() }, share: { [actions] in actions.share($0) }, panel: $panel,
                 draftAddress: { [actions] in actions.draftAddress() },
                 hostName: hostName, hostDetail: hostDetail, subagents: subagents,
                 switchHost: { [actions] in actions.switchHost() },
                 openTasks: actions.openTasks == nil ? nil : { [actions] in actions.openTasks?() },
                 reconnect: actions.reconnect == nil ? nil : { [actions] in actions.reconnect?() },
                 connectingSoon: connectingSoon, resuming: resuming,
                 configureAI: actions.configureAI == nil ? nil : { [actions] in actions.configureAI?() },
                 signIn: actions.signIn == nil ? nil : { [actions] in actions.signIn?() },
                 chatGPT: actions.chatGPT == nil ? nil : { [actions] in actions.chatGPT?() },
                 claude: actions.claude == nil ? nil : { [actions] in actions.claude?() },
                 abilityPage: { [actions] in actions.ability($0, $1) },
                 onPhone: onPhone, relaunch: relaunch)
    }
}
