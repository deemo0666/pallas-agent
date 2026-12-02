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

struct ClientShell: View {
    @StateObject private var remote = Conversation()
    /// The installed third-party plugins, for their rows in Library › 能力.
    @StateObject private var installedPlugins = InstalledPlugins()
    @State private var libraryTab = LibraryTab.outputs
    @AppStorage("embeddedHostSelected") private var embedded = true
    @AppStorage(EmbeddedEngine.enabledKey) private var engineEnabled = true
    /// The conversation last open on 本机引擎: reconnecting goes back to it.
    @State private var engineSession: String?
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
    /// A paired computer just connected that this phone could also reach from anywhere.
    @State private var meshOffer: HostProfile?
    @State private var hostTrust: HostKeyPrompt?
    @State private var connectingID: UUID?
    @State private var connectionTask: Task<Void, Never>?
    @State private var connectionError: HostError?
    private var hosts: [HostProfile] { HostProfileCache.decode(profileData) }
    @AppStorage("accentPalette") private var palette = AccentPalette.graphite
    @AppStorage("accentHue") private var hue = 0.58
    @AppStorage("accentChroma") private var chroma = AccentPalette.trackChroma
    @State private var manualHostAddress = ""
    /// 「切换设备」里的「高级」展开着（用主机地址连接）。
    @State private var hostAdvancedOpen = false
    /// Signing in or out changes which models 本机 has: the chat's empty state follows at once.
    @ObservedObject private var account = DeepSeekAccount.shared
    @ObservedObject private var chatGPT = ChatGPTAccount.shared
    private func scenePhaseChanged(from old: ScenePhase, to phase: ScenePhase) {
        UITrace.note("scene \(old) -> \(phase) chat=\(remote.phase) session=\(Log.session(remote.connection?.sessionID))")
        if phase == .background { finishHostArchive(); awaySince = Date(); remote.saveMainTail() }
        if phase == .active {
            let away = awaySince.map { Date().timeIntervalSince($0) } ?? 0
            awaySince = nil
            Task {
                await reviveEmbedded(); await reviveRemote(away: away)
            }
        }
    }

    /// The conversation last open on each computer, by profile id: reconnecting goes back to it.
    private static let remoteSessionsKey = "remoteSessions"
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

    /// Back in front on a computer: iOS may have closed its link while the app was away. Connect again to
    /// the same conversation when the link is gone, or when it stays silent after a longer absence.
    private func reviveRemote(away: TimeInterval) async {
        guard let host = remoteToRevive, !connectPending else { return }
        if remote.phase != .offline {
            guard away >= 15, let live = remote.connection, tunnel != nil else { return }
            if await live.answersPing(within: 4) { UITrace.note("revive remote: link answers"); return }
            guard remote.connection === live, remoteToRevive?.id == host.id else { return }
            UITrace.note("revive remote: link silent after \(Int(away)) s")
            // Ends the stream like any drop: the draft stays, and the drop handler reconnects.
            live.close()
            return
        }
        guard remote.phase == .offline, remote.connection == nil else { return }
        await reconnectRemoteAfterDrop(host, reason: "foreground")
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

    /// When the engine's model channels sync again: connecting, saving a key, signing in or out.
    private var channelSyncID: String {
        "\(embedded)/\(remote.connection.map { "\(ObjectIdentifier($0))" } ?? "")/\(remote.phase == .ready || remote.phase == .replying)/\(thirdPartySaved)/\(chatGPT.revision)"
    }
    /// The first-launch setup covers the chat until it is finished or passed over.
    @State private var onboarding = Onboarding.needed
    private enum AfterDismiss { case browser, address, settings, configureAI, account, quickPanel, feature(HostPanel), replay(ReplayDocument), share, manageHosts }
    /// 外壳推入的二级页：从右侧推入，可从左缘右滑返回。
    @State private var path: [ShellRoute] = []
    /// 从卡片打开的页面由卡片展开（iOS 18 起）。
    @Namespace private var cardZoom
    /// 模型和权限用底部弹层，其余主机功能推入。
    @State private var afterDismiss: AfterDismiss?
    /// 侧栏与快捷面板的打开进度（跟手拖动、弹簧落位）。
    @State private var panels = SidePanels()
    @AppStorage(QuickEntry.swipeKey) private var quickSwipe = true
    @AppStorage("wallpaperEnabled") private var wallpaperOn = false
    @AppStorage(QuickEntry.enabledKey) private var quickEntries = QuickEntry.defaultEnabled
    /// 第三方接入每保存一次加一：本机引擎据此重新同步渠道。
    @AppStorage("thirdPartySaved") private var thirdPartySaved = 0
    private var liveHost: Harness? { remote.phase == .ready || remote.phase == .replying ? remote.connection : nil }
    private var quickTitle: String? { liveHost == nil ? nil : remote.title }
    @State private var subagents: (generation: UUID?, count: Int, running: Int) = (nil, 0, 0)
    private var harnessName: String { embedded ? String(localized: "本机") : hosts.first(where: { $0.id.uuidString == lastProfile })?.name ?? String(localized: "我的电脑") }
    /// 「名字 · SSH|远程 · 文件夹」 as in DSH; the phone's own engine is just 「本机」.
    private var headerDetail: String {
        let folder = remote.workspace.isEmpty ? "" : URL(fileURLWithPath: remote.workspace).lastPathComponent
        if embedded { return folder.isEmpty ? String(localized: "本机") : String(localized: "本机 · ") + folder }
        return [harnessName, tunnel != nil ? "SSH" : "", folder].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    /// The SSH host in use, for the 远程主机 page's 「正在使用」 card.
    private var activeRemote: ActiveRemoteHost? {
        guard !embedded else { return nil }
        let connected = remote.phase == .ready || remote.phase == .replying
        let status: String? = connected ? nil : remote.phase == .connecting ? String(localized: "正在连接…") : remote.notice
        if tunnel != nil, let profile = hosts.first(where: { $0.id.uuidString == lastProfile }) {
            return ActiveRemoteHost(name: profile.name.isEmpty ? profile.address : profile.name, address: profile.address,
                                    connected: connected, status: status, profileID: profile.id)
        }
        return nil
    }
    /// Something is connecting even though `remote.phase` may still read offline.
    private var connectingSoon: Bool { connectPending || startingEngine || connectingID != nil }
    private static func restoresOnLaunch() -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "restoreHost") as? Bool ?? true else { return false }
        return (defaults.bool(forKey: "embeddedHostSelected") && EmbeddedEngine.enabled)
            || !(defaults.string(forKey: "lastSSHProfile") ?? "").isEmpty
    }
    private var canReconnect: Bool {
        (embedded && EmbeddedEngine.enabled) || hosts.contains { $0.id.uuidString == lastProfile }
    }
    private func reconnectLast() async {
        if embedded, EmbeddedEngine.enabled { await activateEmbedded(resume: engineSession, because: "reconnect-button"); return }
        if let host = hosts.first(where: { $0.id.uuidString == lastProfile }) {
            connectionTask = Task { await reconnect(host) }
        }
    }
    /// The drawer's host pill: 已连接 / 正在连接 / 连接失败 / 未连接.
    private var hostState: (text: String, color: Color) {
        switch remote.phase {
        case .ready, .replying: return (String(localized: "已连接"), ChatHeading<EmptyView>.connectedTone)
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
    /// The list sits beside the chat (wide screens), and whether it is folded away there.
    @State private var docked = false
    @State private var sidebarCollapsed = false
    @State private var hostArchive: (host: Harness, rows: [HostSessionRow], id: UUID)?
    @State private var archiveTask: Task<Void, Never>?
    private enum Page: String, Identifiable {
        case share, hosts, address
        var id: Self { self }
    }
    private enum Modal: Identifiable {
        case panel(HostPanel), page(Page), plugin(PluginAddRequest), browser(BrowserRoute), replay(ReplayDocument), pair(PairLink)
        var id: String {
            switch self {
            case .panel(let panel): "panel-" + panel.rawValue
            case .page(let page): "page-" + page.rawValue
            case .plugin(let item): item.id.uuidString
            case .browser(let item): item.id.uuidString
            case .replay(let item): item.id.uuidString
            case .pair(let item): item.id.uuidString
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
            case .pair(let link): LanPairPage(code: link.code) { profile, tunnel in pairLink = nil; activate(profile, link: tunnel) }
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
        case .address:
            HostAddressForm(address: $manualHostAddress, connecting: remote.phase == .connecting) { address, token in
                self.page = nil
                let plan = remote.changeDeliveryRoute()
                disconnectHost(preserving: plan)
                Task { await remote.connect(address: address, token: token, plan: plan) }
            }
        case .hosts:
            VStack(alignment: .leading, spacing: 0) {
                Text("切换设备").font(.title3.weight(.semibold)).foregroundStyle(ChatColors.ink).padding(.horizontal, 24).padding(.top, 30)
                List {
                    Section {
                        if EmbeddedEngine.available {
                            Button { Task { await activateEmbedded(because: "host-picker") } } label: {
                                HostChoiceRow(title: String(localized: "本机"), subtitle: engineEnabled ? nil : String(localized: "已在设置里关闭本机运行"), icon: DeviceKind.icon,
                                              status: embedded ? hostState.text : nil, statusColor: hostState.color,
                                              selected: embedded)
                            }.accessibilityIdentifier("chooseEmbeddedHost").disabled(!engineEnabled)
                        }
                        ForEach(hosts) { host in
                            let active = lastProfile == host.id.uuidString && tunnel != nil
                            Button { connectionTask = Task { await reconnect(host, interactive: true) } } label: {
                                HostChoiceRow(title: UserDefaults.standard.string(forKey: "paHostDisplay." + host.id.uuidString) ?? (host.name.isEmpty ? host.address : host.name), subtitle: host.connectionMethod + " · " + host.address,
                                              icon: "terminal", status: active ? hostState.text : nil, statusColor: hostState.color, selected: active)
                            }
                        }
                    }.listRowBackground(ChatColors.chip)
                    Section {
                        Button { showAfterDismiss(.manageHosts) } label: {
                            HStack {
                                Label(hosts.isEmpty ? "连接设备" : "我的设备", systemImage: "desktopcomputer")
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(ChatColors.muted)
                            }
                        }.accessibilityIdentifier("manageHosts")
                    }.listRowBackground(ChatColors.chip)
                    // Connecting by address is for people who run their own host. It stays folded, and
                    // opening the form leaves the device in use alone: only 「连接主机」 there switches.
                    Section {
                        Button { withAnimation(Motion.std(Motion.quick)) { hostAdvancedOpen.toggle() } } label: {
                            HStack {
                                Text("高级")
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(ChatColors.muted)
                                    .rotationEffect(.degrees(hostAdvancedOpen ? 90 : 0))
                            }
                        }.accessibilityIdentifier("hostAdvanced")
                        if hostAdvancedOpen {
                            Button("使用主机地址连接") { close(); self.page = .address }
                                .accessibilityIdentifier("hostConnectByAddress")
                        }
                    }.listRowBackground(ChatColors.chip)
                    if connectingID != nil || startingEngine { ProgressView() }
                    if let issue { Text(issue).foregroundStyle(.red) }
                }.foregroundStyle(ChatColors.ink).scrollContentBackground(.hidden).background(ChatColors.panel.ignoresSafeArea())
                    .disabled(connectingID != nil || startingEngine)
                if connectingID != nil {
                    Button("取消", role: .cancel) { cancelConnection() }.padding()
                }
            }.background(ChatColors.panel.ignoresSafeArea()).presentationCornerRadius(28).presentationDetents([.height(420), .large]).presentationDragIndicator(.visible)
            .onDisappear { cancelConnection(); hostAdvancedOpen = false }
            .remoteConnectionAlert($connectionError)
            .hostKeyPrompt($hostTrust)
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
        case features, settings, manageHosts, sessionInfo, configureAI, account
        case panel(HostPanel, fromCard: Bool)
        /// One task of the ledger, opened from the 任务 panel.
        case task(String)
        var fromCard: Bool { if case .panel(_, true) = self { true } else { false } }
    }

    var body: some View {
        NavigationStack(path: $path) {
        GeometryReader { bounds in
            let dock = SplitLayout.column(for: bounds.size, regular: sizeClass == .regular)
            let isDocked = dock != nil
            ZStack(alignment: .leading) {
                // Keep chatView in one structural branch so rotating iPad or resizing Split View
                // never recreates its @State, composer focus, or scroll position.
                HStack(spacing: 0) {
                    if let dock, !sidebarCollapsed {
                        drawerColumn(width: dock)
                            .background(ChatColors.page.ignoresSafeArea())
                            .transition(.move(edge: .leading))
                        Rectangle().fill(ChatColors.line).frame(width: 0.5).ignoresSafeArea()
                    }
                    chatView(hidden: (!isDocked && panels.drawerShown) || panels.quickShown)
                        .environment(\.sidebarDocked, isDocked ? !sidebarCollapsed : nil)
                        .environment(\.manulVisible, portraitVisible && (isDocked || !panels.drawerShown))
                        .allowsHitTesting((isDocked || !panels.drawerShown) && !panels.quickShown)
                        .modifier(SideParallax(panels: panels,
                                               drawerWidth: isDocked ? 0 : drawerWidth(bounds),
                                               quickWidth: quickWidth(bounds)))
                }
                .onChange(of: isDocked, initial: true) { _, on in
                    docked = on
                    if on, panels.drawerShown { panels.close(.drawer) }
                }
                if !isDocked, panels.drawerShown {
                    PanelScrim(panels: panels, side: .drawer, label: String(localized: "关闭侧栏")) { close() }
                    drawerColumn(width: drawerWidth(bounds))
                    .background {
                        ZStack {
                            SlidingGlass(panels: panels, side: .drawer, shape: UnevenRoundedRectangle(bottomTrailingRadius: 28, topTrailingRadius: 28))
                            if wallpaperOn {
                                ChatWallpaper(drawer: true).clipShape(UnevenRoundedRectangle(bottomTrailingRadius: 28, topTrailingRadius: 28))
                            }
                        }.ignoresSafeArea(.container, edges: .vertical)
                    }
                    .modifier(PanelSlide(panels: panels, side: .drawer, width: drawerWidth(bounds)))
                }
                if panels.quickShown {
                    PanelScrim(panels: panels, side: .quick, label: String(localized: "关闭快捷面板")) { panels.close(.quick) }
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        Group {
                            QuickPanel(title: quickTitle, hostName: harnessName, workspace: remote.workspace,
                                       model: remote.modelName, host: liveHost, choose: openQuickEntry, changeModel: openQuickModel,
                                       close: { panels.close(.quick) }, expand: { push(.sessionInfo) })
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
                HostSessionSearchPage(host: host, hostName: harnessName) { id in
                    guard remote.connection === host else { return }
                    close(); leaveRoom()
                    if id != host.sessionID { Task { await remote.openSession(id) } }
                }
            }
                        }
                        .background(ChatColors.canvas.ignoresSafeArea())
                        .environment(\.closeSearch, { withAnimation(Motion.std(Motion.quick)) { searching = false } })
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .offset(y: bounds.size.height * 0.02)).animation(Motion.enter(Motion.standard)),
                            removal: .opacity.combined(with: .offset(y: bounds.size.height * 0.02)).animation(.timingCurve(0.3, 0, 0.8, 0.15, duration: Motion.quick))))
                    }
                }
            }
            // 聊天挪开时露出的边：垫一层同样的背景。
            .background { ChatWallpaper().ignoresSafeArea() }
            .background {
                SidePanelSwipe(panels: panels, active: path.isEmpty && !searching && !onboarding, drawer: !docked,
                               quick: quickSwipe,
                               drawerWidth: drawerWidth(bounds), quickWidth: quickWidth(bounds))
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
            } else { push(.panel(panel, fromCard: false)) }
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
        .task(id: "\(hostScope)/\(remote.connection?.sessionGeneration.uuidString ?? "")/\(remote.phase)/\(scenePhase)") {
            guard scenePhase == .active else { subagents.generation = nil; return }
            guard let host = liveHost, !host.sessionID.isEmpty else { return }
            remote.restoreUnsent(scope: hostScope)
            let generation = host.sessionGeneration
            if remote.phase == .replying, subagents.generation == generation { return }
            guard let all = try? await HostSessionRow.list(host), !Task.isCancelled,
                  remote.connection === host, host.sessionGeneration == generation else { return }
            let children = all.filter { $0.parent == host.sessionID }
            subagents = (generation, children.count, children.filter(\.running).count)
            if remote.phase == .ready {
                _ = HostReadHistory.update(all, current: host.sessionID, scope: hostScope)
                ConversationIndex.shared.update(all, scope: hostScope)
            }
        }
        // 本机引擎用设置里的第三方接入：连上时、保存后各同步一次。
        .task(id: channelSyncID) {
            guard embedded, remote.phase == .ready || remote.phase == .replying, let host = remote.connection else { return }
            do {
                var syncIssue: Error?
                do { try await remote.syncModelChannels(on: host) }
                catch { syncIssue = error }
                guard !Task.isCancelled, remote.connection === host else { return }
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
        .environment(\.showChatBrowser, { url in browserRoute = BrowserRoute(url: url) })
        .onReceive(BrowserTools.shared.$stopRequest.compactMap { $0 }) { _ in Task { await remote.stopTurn() } }
        .onReceive(NotificationCenter.default.publisher(for: EmbeddedEngine.lateStart)) { _ in
            guard embedded, remote.connection == nil else { return }
            issue = nil
            remote.notice = nil
            Task { await activateEmbedded(because: "late start", preserveNavigation: true) }
        }
        .onChange(of: remote.phase == .replying, initial: true) { _, replying in BrowserTools.shared.turnRunning = replying }
        .task {
            connectPending = false
            TurnKeepAlive.shared.replyPreview = { [weak remote] in remote?.messages.last(where: { !$0.outgoing && $0.tool == nil })?.text }
            TurnKeepAlive.shared.replySession = { [weak remote] in remote?.connection?.sessionID }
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
                // The engine may take a moment to see the new credential.
                guard signedIn, remote.needsModelSetup == true else { return }
                try? await Task.sleep(for: .seconds(2))
                if remote.connection === host { await remote.refreshModelCatalog(on: host) }
            }
        }
        .onChange(of: remote.phase) { old, new in
            if new == .ready, let pending = pendingCachedSession, pending.scope == hostScope, let host = remote.connection {
                pendingCachedSession = nil
                if host.sessionID != pending.id { Task { await remote.openSession(pending.id) } }
                return
            }
            guard new == .offline, old == .ready || old == .replying else { return }
            if willReconnectAfterDrop { connectPending = true; resumePending = true }
            Task { await reconnectAfterDrop() }
        }
        .onReceive(remote.completedTurns) { ConversationIndex.shared.turnEnded($0, scope: hostScope) }
        .onReceive(InAppPluginLinks.shared.$request) { request in
            guard let request else { return }
            InAppPluginLinks.shared.request = nil
            pluginAdd = request
        }
        .onOpenURL { url in
            if WidgetLink.shared.take(url) { page = nil; panels.snap(.drawer, open: false); return }
            if let request = PluginAddRequest.make(url) {
                pluginAdd = request
                return
            }
            // A computer's pairing code scanned with the system camera.
            if url.scheme == "dshlocal", url.host == "lan" || url.host == "peer", url.path == "/pair" { pairLink = PairLink(code: url.absoluteString); return }
            do {
                if url.isFileURL {
                    externalReplay = try ReplayDocument.read(url)
                } else if let link = ReplayLink(url) {
                    Task {
                        do { let doc = try await link.open(); page = nil; panels.snap(.drawer, open: false); externalReplay = doc }
                        catch { importIssue = error.localizedDescription }
                    }
                }
                if externalReplay != nil { page = nil; panels.snap(.drawer, open: false) }
            } catch { importIssue = error.localizedDescription }
        }
        .modifier(SystemEntryPoints(session: activitySession, title: activitySession.flatMap { ConversationIndex.shared.records[$0]?.title } ?? quickTitle,
                                    scope: hostScope, pairedHost: SystemEntryPoints.pairedFingerprint(hosts.first { $0.id.uuidString == hostScope }),
                                    run: { await runIntent($0) }, reopen: reopen))
        .onReceive(DSBotNotifications.shared.$route) { route in if let route { Task { await openBotRoute(route) } } }
        .onReceive(DSBotNotifications.shared.$replySession) { session in if let session { Task { await openReply(session) } } }
        // DS Bot unread counts and notifications start with the connection, not the first time the drawer opens.
        .task(id: remote.phase == .ready || remote.phase == .replying ? remote.connection.map(ObjectIdentifier.init) : nil) {
            if let host = remote.connection, remote.phase == .ready || remote.phase == .replying { _ = DSBotInbox.of(host, scope: hostScope, hostName: harnessName) }
        }
        .sheet(item: presentation(cover: false), onDismiss: modalDismissed) { modalContent($0) }
        .fullScreenCover(item: presentation(cover: true), onDismiss: modalDismissed) { modalContent($0) }
        .alert("无法打开回放", isPresented: Binding(get: { modal == nil && dismissingModal == nil && importIssue != nil }, set: { if !$0 { importIssue = nil } })) {
            Button("好") { importIssue = nil }
        } message: { Text(importIssue ?? "") }
        .preferredColorScheme(appearance == 1 ? .light : appearance == 2 ? .dark : nil)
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
        panels.close(.quick)
        if liveHost != nil { feature = .models }
    }

    private func openQuickEntry(_ entry: QuickEntry) {
        panels.close(.quick)
        switch entry {
        case .settings, .settingsSearch: push(.settings)
        case .features: push(.features)
        case .browser: browserRoute = BrowserRoute(url: nil)
        case .hosts: page = .hosts
        case .share: openShare(nil)
        case .plugins: feature = .bundles
        case .terminal: feature = .terminal
        case .workspace: feature = .files
        }
    }

    /// Library: 成果 (the files conversations turned out), 能力 (skills, automations, MCP, plugins, the AI team), 工具
    /// (the browser, background commands). The current conversation's own pages are in its title menu and 对话详情.
    private var libraryPage: some View {
        let connected = liveHost != nil
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SettingsSegmented(options: [(LibraryTab.outputs, String(localized: "成果")), (LibraryTab.abilities, String(localized: "能力")),
                                            (LibraryTab.tools, String(localized: "工具"))], selection: $libraryTab, expand: true)
                    .padding(.bottom, 18).accessibilityIdentifier("libraryTabs")
                switch libraryTab {
                case .outputs: LibraryOutputs(host: liveHost)
                case .abilities:
                    // Apps are among the results (成果), where they open.
                    SettingsCard {
                        libraryRow(.skills, "bolt", connected); SettingsDivider()
                        libraryRow(.tasks, "retry", connected); SettingsDivider()
                        libraryRow(.mcp, "nut", connected)
                        if let liveHost {
                            BotFeatureCard(inbox: DSBotInbox.of(liveHost, scope: hostScope, hostName: harnessName)) {
                                SettingsDivider(); libraryRow(.bots, "bot", connected)
                            }
                        }
                    }
                    SettingsCard(title: String(localized: "插件")) {
                        libraryRow(.bundles, "blocks", connected)
                        PluginFeatureCards(host: liveHost, installed: installedPlugins)
                    }
                case .tools:
                    SettingsCard {
                        Button { showAfterDismiss(.browser) } label: {
                            SettingsRowLabel(symbol: "globe", title: String(localized: "内置浏览器")).padding(.horizontal, 16)
                        }.buttonStyle(SettingsRowStyle()).accessibilityIdentifier("libraryBrowser")
                        SettingsDivider()
                        libraryRow(.jobs, "term", connected)
                    }
                }
            }.padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 28)
                // One readable column on a wide iPad, as the account pages.
                .frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .background(ChatColors.page.ignoresSafeArea()).navigationTitle("资料库").navigationBarTitleDisplayMode(.large)
        .task(id: liveHost.map(ObjectIdentifier.init)) { await installedPlugins.load(liveHost) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { push(.panel(.search, fromCard: false)) } label: { LineGlyph(name: "search", size: 20) }
                    .disabled(!connected).accessibilityLabel("搜索对话").accessibilityIdentifier("librarySearch")
            }
        }
    }

    enum LibraryTab: Hashable { case outputs, abilities, tools }

    /// A host page as a Library row; without a connected host it stays visible but cannot open.
    private func libraryRow(_ panel: HostPanel, _ symbol: String, _ connected: Bool) -> some View {
        Button { push(.panel(panel, fromCard: false)) } label: {
            SettingsRowLabel(symbol: symbol, title: panel.rawValue.localized).padding(.horizontal, 16)
        }.buttonStyle(SettingsRowStyle()).disabled(!connected).accessibilityIdentifier("library-" + panel.rawValue)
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
        case .browser: browserRoute = BrowserRoute(url: nil)
        case .quickPanel: path.removeAll(); panels.open(.quick)
        case .share: openShare(nil)
        case .manageHosts: push(.manageHosts)
        case .address: path.removeAll(); page = .address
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
        switch outcome {
        case .chat: break
        case .phoneControl:
            // The component comes from the plugin market; this sentence then sets it up.
            remote.draft = AppPrompts.setUpPhoneControl
            if liveHost != nil { HostPluginsScreen.startOnMarket = true; feature = .bundles }
        case .ask(let text):
            // In the field meanwhile: the account's models reach the engine a moment after signing in.
            remote.draft = text
            Task {
                var waited = 0
                while !(remote.phase == .ready && remote.needsModelSetup == false), waited < 80 {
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
                ChatView(chat: remote, menu: show, share: openShare, panel: $feature,
                         draftAddress: {
                             if let engineStart, startingEngine { return .init(scope: "embedded", session: engineStart.session) }
                             if let connectingID { return .init(scope: connectingID.uuidString, session: nil) }
                             if connectPending, !embedded, !lastProfile.isEmpty { return .init(scope: lastProfile, session: nil) }
                             let session = remote.connection?.sessionID
                             return .init(scope: hostScope,
                                          session: session?.isEmpty == false ? session : (embedded ? engineSession : nil))
                         },
                         hostName: harnessName,
                         hostDetail: headerDetail,
                         subagents: subagents.generation == remote.connection?.sessionGeneration ? (subagents.count, subagents.running) : (0, 0),
                         switchHost: { page = .hosts },
                         openTasks: { panels.open(.quick) },
                         reconnect: canReconnect ? { Task { await reconnectLast() } } : nil,
                         connectingSoon: connectingSoon, resuming: resumePending || (startingEngine && engineStart?.session != nil),
                         configureAI: { push(.configureAI) },
                         // Signing in happens on this phone; a computer's models are set up on the computer.
                         signIn: embedded ? { push(.account) } : nil,
                         chatGPT: embedded ? { Task { if let issue = await ChatGPTAccount.shared.signIn() { remote.notice = issue } } } : nil,
                         claude: {
                             nil
                         }(),
                         onPhone: embedded, relaunch: embedded && EmbeddedEngine.shared.needsRelaunch)
                    .modifier(ConversationAnnotation(session: activitySession))
                    // Kept (its place, draft and scroll for when the group is left) but out of sight, reach and
                    // VoiceOver.
                    .opacity(roomOpen ? 0 : 1).allowsHitTesting(!roomOpen)
                    .accessibilityHidden(hidden || roomOpen).environment(\.chatCovered, roomOpen)
        }
    }

    private var roomOpen: Bool {
        false
    }

    /// The conversation list: header, search, the rows, then the host and the two round buttons.
    private func drawerColumn(width: CGFloat) -> some View {
                    VStack(alignment: .leading, spacing: 12) {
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
                            if let host = remote.connection, remote.phase == .ready || remote.phase == .replying {
                                RemoteSessionRows(host: host, scope: hostScope, workspace: remote.workspace, query: "", open: { id in
                                    guard remote.connection === host else { return }
                                    close(); leaveRoom()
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
                                let face = DrawerFace.load(hostScope) ?? DrawerFace(pinned: [], rest: ConversationIndex.shared.recent
                                    .filter { $0.scope == hostScope && !PAKernel.isSegment($0.id) }.prefix(DrawerFace.limit)
                                    .map { DrawerFace.Row(id: $0.id, title: $0.title, updated: $0.updated) })
                                if face.isEmpty {
                                    ScrollView { drawerLead(bots: nil) }
                                } else {
                                    DrawerFaceRows(face: face, current: pendingCachedSession?.id ?? engineSession, incognito: embedded,
                                                   lead: drawerLead(bots: nil)) { id in
                                        pendingCachedSession = (hostScope, id)
                                        close(); leaveRoom()
                                    }
                                }
                            } else { ScrollView { drawerLead(bots: nil) } }
                        }.listStyle(.plain).scrollContentBackground(.hidden)
                        if !selectingRows {
                        // Library and 设置 at the foot. Which device the chat is on is chosen in 设置 › 我的设备.
                        // The list fades out under them instead of being cut off by their edge.
                        HStack(spacing: 8) {
                            drawerButton(String(localized: "资料库"), "books.vertical", id: "drawerFeatures") { push(.features) }
                            drawerButton(String(localized: "设置"), "sliders", id: "drawerSettings") { push(.settings) }
                        }.padding(.horizontal, 16).padding(.bottom, 8)
                            .background(alignment: .top) {
                                LinearGradient(colors: [ChatColors.page.opacity(0), ChatColors.page], startPoint: .top, endPoint: .bottom)
                                    .frame(height: 28).offset(y: -28).allowsHitTesting(false)
                            }
                        }
                    }.padding(.top, 10).frame(width: width)
                    .foregroundStyle(ChatColors.ink)
    }

    /// What heads the side chats' list and scrolls away with it, as the Mac's sidebar does: 群聊, then DS Bot's rows.
    private func drawerLead(bots host: Harness?) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 0) {
            if let host {
                DSBotSidebarRows(host: host, scope: hostScope, hostName: harnessName, currentSession: host.sessionID, botSession: remote.botSession) { id in
                    close(); leaveRoom(); Task { await remote.openSession(id, bot: true) }
                }.id(ObjectIdentifier(host))
            }
        }.frame(maxWidth: .infinity, alignment: .leading))
    }

    /// A 44 pt capsule at the foot of the drawer, icon and name (Library, 设置): the two share a row.
    private func drawerButton(_ label: String, _ symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                LineGlyph(name: symbol, size: 18)
                Text(label).font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
            }.foregroundStyle(ChatColors.ink).frame(maxWidth: .infinity).frame(height: 44)
                .background(ChatColors.chip, in: Capsule()).contentShape(Capsule())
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
                PreferencesView(remote: remote, hostName: harnessName, openRemoteHosts: { push(.manageHosts) },
                                openPluginMarket: liveHost == nil ? nil : { HostPluginsScreen.startOnMarket = true; feature = .bundles },
                                askInChat: { line in remote.draft = line; path.removeAll() },
                                sendInChat: { line in
                                    path.removeAll()
                                    if remote.draft == line { remote.draft = "" }
                                    Task { await remote.send(line) }
                                },
                                engineChanged: setEngine, onPhone: embedded)
            case .task(let id):
                EmptyView().id(id)
            case .manageHosts:
                HostLibrary(connected: { profile, link in activate(profile, link: link) },
                            active: activeRemote,
                            switchToPhone: activeRemote == nil || !engineEnabled ? nil : { Task { await activateEmbedded(because: "switch-to-phone") } },
                            pushed: true,
                            connectByAddress: { path.removeAll(); showAfterDismiss(.address) },
                            forgotten: hostForgotten)
            case .sessionInfo:
                ScrollView {
                    QuickSessionInfo(title: quickTitle ?? String(localized: "新对话"), hostName: harnessName,
                                     workspace: remote.workspace, model: remote.modelName) { feature = .models }.padding()
                }.background(ChatColors.canvas.ignoresSafeArea()).navigationTitle("对话信息")
            case .panel(let panel, _):
                if let host = remote.connection {
                    HostPanelView(panel: panel, chat: remote, host: host, pushed: true, showChat: { path.removeAll() })
                } else {
                    ContentUnavailableView("设备已断开", systemImage: "bolt.horizontal.circle", description: Text("重新连接后再打开。"))
                }
            }
        }
        .toolbarRole(.editor)
        .modifier(ZoomDestination(id: route, namespace: cardZoom, enabled: route.fromCard))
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
        (embedded && EmbeddedEngine.enabled || remoteToRevive != nil)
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
            if let host = remoteToRevive { await reconnectRemoteAfterDrop(host, reason: "dropped") }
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
        guard let link = tunnel else { return }
        tunnel = nil
        Task { await link.close() }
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
            let endpoint = try await EmbeddedEngine.shared.reachable(knownDead: knownDead)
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
            let previous = embedded ? (liveHost?.sessionID ?? engineSession ?? targetSession) : remote.connection?.sessionID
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

    private func reconnect(_ profile: HostProfile, interactive: Bool = false, plan initialPlan: UUID? = nil, quiet: Bool = false) async {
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
            var host = profile
            if interactive {
                guard let accepted = try await HostKeyPrompt.verify(profile, remember: true, stored: $profileData, prompt: $hostTrust) else { return }
                host = accepted
            }
            try Task.checkCancellation()
            let id = host.id.uuidString
            let link = try await SSHTunnel.open(host, secret: Vault.read(id), passphrase: Vault.read(id + "/pass"), token: Vault.read(id + "/token"))
            guard !Task.isCancelled else { await link.close(); return }
            // Each device has its own Pallas: switching to this computer opens its main conversation; coming back on
            // its own (a relaunch) opens what was open there.
            let main = await link.mainConversation()
            guard !Task.isCancelled else { await link.close(); return }
            remote.deviceMain = main?.session
            remote.deviceName = main?.name
            if let display = main?.name { UserDefaults.standard.set(display, forKey: "paHostDisplay." + host.id.uuidString) }
            for segment in main?.segments ?? [] { HostSessionRow.rememberDeviceMain(segment) }
            if let session = main?.session { HostSessionRow.rememberDeviceMain(session) }
            handedOff = true
            activate(host, link: link, plan: plan, resume: interactive ? main?.session ?? Self.remoteSession(for: host.id) : Self.remoteSession(for: host.id), quiet: quiet)
        } catch {
            guard !Task.isCancelled else { return }
            let failure = SSHFailure.explain(error, at: .connect)
            if quiet { remote.notice = failure.message; return }
            connectionError = HostError(failure.message, code: failure.code,
                detail: "\(profile.name.isEmpty ? profile.address : profile.name) · \(profile.address):\(profile.port)\n" + (failure.detail ?? ""))
        }
    }

    private func cancelConnection() {
        connectionTask?.cancel()
        connectionTask = nil
        connectingID = nil
        hostTrust?.decide(false)
        hostTrust = nil
    }

    private func show() {
        if docked { withAnimation(Motion.std(Motion.standard)) { sidebarCollapsed.toggle() } } else { panels.open(.drawer) }
    }
    private func close() { panels.close(.drawer) }
    /// 侧栏 320 宽，至少给聊天留 56。
    private func drawerWidth(_ bounds: GeometryProxy) -> CGFloat {
        min(320 + bounds.safeAreaInsets.leading, bounds.size.width - 56)
    }
    /// 任务面板 350 宽，至少给聊天留 56。
    private func quickWidth(_ bounds: GeometryProxy) -> CGFloat {
        min(350 + bounds.safeAreaInsets.trailing, bounds.size.width - 56)
    }
    private func newChat() {
        close(); leaveRoom()
        Task { await remote.openSession(nil) }
    }

    /// 无痕旁聊: a new side conversation marked before its first message, so nothing of it reaches memory.
    private func newIncognitoChat() {
        close(); leaveRoom()
        Task {
            guard await remote.openSession(nil), let id = remote.connection?.sessionID, !id.isEmpty else { return }
            await PAKernel.markIncognito(id)
        }
    }

    /// The top of the drawer is Pallas itself (方案 A): its portrait, large and centred, with a dot for what it is doing
    /// (green while it works, amber while something waits on you), its name in small type under it (whatever the
    /// person has named it), and one line of what it is doing or what waits on you; all of it opens the main
    /// conversation. Above: the device it runs on, a pill that picks another (left), and search (right). 新旁聊 and
    /// 无痕旁聊 are the icons beside the 旁聊 title.
    private var portraitVisible: Bool { !panels.quickShown && !searching && !onboarding && modal == nil && path.isEmpty }

    private var drawerHeader: some View {
        let running = 0
        let waiting: (isApproval: Bool, summary: String)? = nil
        let device = remote.deviceName ?? harnessName
        let overall = PallasMood.current
        let mood: PallasMood = !remote.interactions.isEmpty || overall == .waiting ? .waiting
            : remote.phase == .replying ? .working : overall
        return VStack(spacing: 6) {
            HStack {
                Button { page = .hosts } label: {
                    HStack(spacing: 4) {
                        Image(systemName: embedded ? (UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone") : "desktopcomputer")
                            .font(.system(size: 12, weight: .medium))
                        Text(verbatim: device).lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    .font(.footnote.weight(.medium)).foregroundStyle(ChatColors.secondary)
                    .padding(.horizontal, 10).frame(height: 32)
                    .background(ChatColors.chip, in: Capsule())
                    .overlay(Capsule().strokeBorder(ChatColors.line, lineWidth: 0.5))
                    .contentShape(Capsule())
                }
                .buttonStyle(.pressable).fixedSize()
                .accessibilityLabel(String(localized: "切换设备")).accessibilityValue(device)
                .accessibilityIdentifier("drawerDevice")
                Spacer(minLength: 8)
                Button { withAnimation(Motion.enter(Motion.standard)) { searching = true } } label: {
                    Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .medium)).foregroundStyle(ChatColors.ink)
                        .frame(width: 36, height: 36).glass(Circle()).contentShape(Circle())
                }
                .buttonStyle(.pressable).disabled(remote.connection == nil)
                .accessibilityLabel("搜索对话").accessibilityIdentifier("drawerSearch")
            }
            Button { if embedded && EmbeddedEngine.enabled { openMainThread() } else { close() } } label: {
                VStack(spacing: 4) {
                    PallasAvatar(mood: mood, size: 76, lively: true, cue: remote.manul.cue)
                        .environment(\.manulVisible, portraitVisible)
                        .overlay(alignment: .bottomTrailing) {
                            if mood != .idle {
                                Circle().fill(mood == .waiting ? SettingsStyle.warning : SettingsStyle.ok)
                                    .frame(width: 10, height: 10).breathing(mood == .working)
                                    .frame(width: 22, height: 22).background(ChatColors.chip, in: Circle())
                                    .overlay(Circle().strokeBorder(ChatColors.page, lineWidth: 2))
                                    .offset(x: 2, y: 2)
                            }
                        }
                    Text(verbatim: PallasName.current).font(.footnote.weight(.semibold)).foregroundStyle(ChatColors.ink).lineLimit(1)
                    Group {
                        if let waiting {
                            Text((waiting.isApproval ? String(localized: "等你确认：") : String(localized: "等你回答：")) + waiting.summary)
                                .foregroundStyle(SettingsStyle.warning)
                        } else if running > 0 {
                            Text("在办 \(running) 件事").foregroundStyle(ChatColors.muted)
                        } else if PAKernel.present {
                            Text("主对话").foregroundStyle(ChatColors.muted)
                        } else {
                            Text("新对话").foregroundStyle(ChatColors.muted)
                        }
                    }
                    .font(.caption).lineLimit(1)
                    .padding(.horizontal, 8)
                    .overlay(alignment: .trailing) {
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(ChatColors.muted.opacity(0.7))
                            .offset(x: 4)
                    }
                }
                .frame(maxWidth: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(PAKernel.present ? String(localized: "主对话") : String(localized: "新对话")).accessibilityIdentifier("drawerMainThread")
            .accessibilityValue(PAKernel.isSegment(remote.connection?.sessionID) ? String(localized: "当前对话") : "")
        }
        .padding(.horizontal, 16).padding(.bottom, 4)
    }

    private func openMainThread() {
        guard PAKernel.present else { newChat(); return }
        close(); leaveRoom()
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
        guard let host = remote.connection, !remote.botSession, !host.sessionID.isEmpty,
              remote.phase == .ready || remote.phase == .replying else { return nil }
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
        case .newConversation: scope = nil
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
        case .open(let session, _):
            if host.sessionID != session || remote.botSession { await remote.openSession(session) }
            if remote.connection?.sessionID != session { throw IntentFailure(remote.notice ?? String(localized: "没能打开这个对话。")) }
        case .ask(let text, let session, _, _):
            if let session, session != host.sessionID || remote.botSession { await remote.openSession(session) }
            // A request on its own, or one whose conversation is busy, starts a conversation of its own.
            if session == nil || remote.phase != .ready || remote.botSession || remote.connection?.sessionID != session {
                guard await remote.openSession(nil) else {
                    throw IntentFailure(remote.notice ?? String(localized: "没能打开这个对话。"))
                }
            }
            guard remote.phase == .ready, let target = remote.connection else { throw IntentFailure(String(localized: "Pallas Agent 正忙，稍后再试。")) }
            try IntentRouter.shared.willSend(requestID)
            await remote.send(text, requestID: requestID)
            guard remote.connection === target, remote.messages.contains(where: { $0.requestID == requestID && !$0.failed }) else {
                throw IntentFailure(remote.notice ?? String(localized: "没能发出去。"))
            }
        }
        guard let current = remote.connection else { throw IntentFailure(String(localized: "Pallas Agent 没能连上引擎。")) }
        return IntentRouter.Outcome(session: current.sessionID, scope: hostScope, title: remote.title, requestID: requestID)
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


private struct HostChoiceRow: View {
    let title: String
    let subtitle: String?
    let icon: String
    var status: String? = nil
    var statusColor: Color = .green
    let selected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 17)).frame(width: 28).foregroundStyle(ChatColors.muted)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.medium))
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(ChatColors.muted).lineLimit(2) }
            }
            Spacer(minLength: 8)
            if let status {
                HStack(spacing: 5) {
                    Circle().fill(statusColor).frame(width: 6, height: 6)
                    Text(status).font(.caption).foregroundStyle(ChatColors.muted)
                }
            }
            if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
        }.padding(.vertical, 5).accessibilityElement(children: .ignore).accessibilityLabel(title)
            .accessibilityValue([subtitle ?? "", status ?? ""].filter { !$0.isEmpty }.joined(separator: String(localized: "，")))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A pairing code that reached the app as a link.
struct PairLink: Identifiable {
    let id = UUID()
    let code: String
}

/// The DS Bot card, shown only while the host answers the DS Bot API (hidden once it is known to have none).
private struct BotFeatureCard<Card: View>: View {
    @ObservedObject var inbox: DSBotInbox
    @ViewBuilder let card: () -> Card
    var body: some View { if inbox.available != false { card() } }
}

private struct HostAddressForm: View {
    @Binding var address: String
    let connecting: Bool
    let connect: (String, String) -> Void
    @State private var token = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("用主机地址连接") {
                    TextField("主机地址", text: $address).keyboardType(.URL).accessibilityIdentifier("address")
                    SecureField("启动令牌", text: $token).accessibilityIdentifier("token")
                    Button("连接主机") { connect(address, token) }
                        .disabled(address.isEmpty || token.isEmpty || connecting)
                }.listRowBackground(ChatColors.chip)
            }.textInputAutocapitalization(.never).autocorrectionDisabled().scrollContentBackground(.hidden)
                .background(ChatColors.canvas.ignoresSafeArea()).navigationTitle("主机地址")
                .toolbar { Button("取消") { dismiss() } }
        }.presentationDetents([.medium, .large])
    }
}
