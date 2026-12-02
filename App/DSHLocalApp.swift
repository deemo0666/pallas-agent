import SwiftUI
import UniformTypeIdentifiers
import PhotosUI

@main
struct DSHLocalApp: App {
    @State private var launchAsset = LaunchAsset.selected()

    init() {
        Self.keepStandardError()
        PhoneStorage.clearPending()
        MemoryDream.shared.registerBackgroundTask()
        TurnKeepAlive.shared.register()
        DueTasks.shared.register()
        ImageTiming.startStallWatch()
        let defaults = UserDefaults.standard
        Self.configureHostDefaults(defaults)
        Self.retireDirectChat(defaults)
        PermissionSettings.migrate(defaults)
        DSBotNotifications.install()
        PhoneConfirmation.registerCategory()
        TaskActivity.shared.install()
        // Not while iOS prewarms the process: it is suspended a second later, mid-start. The
        // launch connect starts the engine once the person opens the app.
        if defaults.bool(forKey: "embeddedHostSelected"), defaults.object(forKey: "restoreHost") as? Bool != false, EmbeddedEngine.enabled,
           ProcessInfo.processInfo.environment["ActivePrewarm"] != "1" {
            Task { _ = try? await EmbeddedEngine.shared.start() }
        }
    }

    /// Started from the Home screen, the app's standard error goes to /dev/null, and with it the last
    /// words of the programs running inside the app (Linux's QEMU says why it quits there before
    /// ending the process). Kept in Library/Logs/stderr.log instead; the previous run's in stderr.1.log.
    private static func keepStandardError() {
        #if os(iOS)
        var info = stat(), null = stat()
        guard fstat(STDERR_FILENO, &info) == 0, stat("/dev/null", &null) == 0,
              info.st_dev == null.st_dev, info.st_ino == null.st_ino else { return }
        let folder = URL.libraryDirectory.appending(path: "Logs")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "stderr.log"), previous = folder.appending(path: "stderr.1.log")
        try? FileManager.default.removeItem(at: previous)
        try? FileManager.default.moveItem(at: file, to: previous)
        let fd = open(file.path, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0o600)
        guard fd >= 0 else { return }
        dup2(fd, STDERR_FILENO)
        close(fd)
        setvbuf(stderr, nil, _IONBF, 0)
        #endif
    }

    static func configureHostDefaults(_ defaults: UserDefaults) {
        defaults.register(defaults: ["embeddedHostSelected": true, EmbeddedEngine.enabledKey: true])
        // A computer that was deleted while the chat was on it (before 我的设备 moved the chat back) is no selection.
        if let last = defaults.string(forKey: "lastSSHProfile"), !last.isEmpty {
            let saved = defaults.data(forKey: "hostProfiles").flatMap { try? JSONDecoder().decode([HostProfile].self, from: $0) } ?? []
            if !saved.contains(where: { $0.id.uuidString == last }) { defaults.removeObject(forKey: "lastSSHProfile") }
        }
        // Older installs stored false even when no remote host had ever been selected.
        if (defaults.string(forKey: "lastSSHProfile") ?? "").isEmpty,
           defaults.bool(forKey: EmbeddedEngine.enabledKey) {
            defaults.set(true, forKey: "embeddedHostSelected")
        }
    }

    /// 本机直连 merged into 本机引擎: its conversations go, and a phone left on it opens 本机引擎.
    private static func retireDirectChat(_ defaults: UserDefaults) {
        guard !defaults.bool(forKey: "directChatRetired") else { return }
        if defaults.bool(forKey: "activeHostType"), EmbeddedEngine.enabled { defaults.set(true, forKey: "embeddedHostSelected") }
        for key in ["activeHostType", "accountMode", "accountModel", "searchWeb", "browserEnabled", "visualReplies"] {
            defaults.removeObject(forKey: key)
        }
        try? FileManager.default.removeItem(at: URL.applicationSupportDirectory.appending(path: "local-conversations.json"))
        defaults.set(true, forKey: "directChatRetired")
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                ClientShell().accessibilityHidden(launchAsset != nil)
                if let launchAsset { LaunchPlayback(asset: launchAsset) { self.launchAsset = nil } }
            }.task { HostedLibrary.shared.resume() }
            // The Shortcuts app's answer to run_shortcut; ClientShell ignores this link.
            .onOpenURL { url in
                ShortcutRunner.shared.handle(url)
            }
            .modifier(SettingsRuntime())
        }
    }
}

extension EnvironmentValues {
    /// A device group is open over the chat. The chat's bars float outside it (safeAreaBar), where hiding the chat
    /// reaches neither VoiceOver nor UI tests, so they are left out until the group is left (the draft is the
    /// conversation's, kept).
    @Entry var chatCovered = false
}

struct ChatView: View {
    @Environment(\.chatCovered) private var covered
    @ObservedObject var chat: Conversation
    @ObservedObject private var notifyOffer = NotificationOffer.shared
    @ObservedObject private var fullAutoSessions = FullAuto.shared
    @Environment(\.showChatBrowser) private var showBrowser
    let menu: () -> Void
    let share: (UUID) -> Void
    @Binding var panel: HostPanel?
    var draftAddress: () -> Conversation.DraftAddress = { .init(scope: "", session: nil) }
    let hostName: String
    let hostDetail: String
    let subagents: (count: Int, running: Int)
    let switchHost: () -> Void
    /// The 任务 button opens the task panel.
    var openTasks: (() -> Void)? = nil
    /// The field's height on one line, and whether the words have wrapped since the draft was last empty.
    @State private var oneLineField: CGFloat = .infinity
    @State private var wrapped = false
    /// What to do once Pallas's page has gone down.
    @State private var afterActivity: (() -> Void)?
    @State private var availableHeight: CGFloat = 700
    @State private var panelsHeight: CGFloat = 0
    @ScaledMetric(relativeTo: .body) private var chatPoints: CGFloat = 16
    @State private var importsInProgress = 0
    private enum MediaPick { case photos, videos }
    @State private var pickingMedia = false
    @State private var mediaKind: MediaPick = .photos
    @State private var pickedMedia: [PhotosPickerItem] = []
    @State private var picking = false
    @State private var composing = false
    @AppStorage("chatTypeSize") private var typeSize = ChatTypeSize.standard
    @Environment(\.dynamicTypeSize) private var draftTypeSize
    /// Offline with a host to go back to (the empty state's 「重新连接」).
    var reconnect: (() -> Void)? = nil
    /// A connection is on its way although `chat.phase` may still read offline (the engine starting,
    /// an SSH tunnel opening, the pause before an automatic reconnect).
    var connectingSoon = false
    /// That connection goes back to the conversation on screen: keep its messages up meanwhile.
    var resuming = false
    var configureAI: (() -> Void)? = nil
    /// The DeepSeek sign-in page (only where this phone can sign in: 本机).
    var signIn: (() -> Void)? = nil
    /// 用 ChatGPT 登录 (only on 本机).
    var chatGPT: (() -> Void)? = nil
    /// 用 Claude 登录 (only on 本机).
    var claude: (() -> Void)? = nil
    /// The host is this phone itself: it starts, it does not connect.
    var onPhone = false
    /// 本机 cannot start again in this process: only reopening the app helps, so nothing offers a retry.
    var relaunch = false
    private enum ComposerSheet: String, Identifiable { case plus, folders, usage, activity; var id: Self { self } }
    @State private var composerSheet: ComposerSheet?
    @State private var afterPlus: PlusAction?
    @ObservedObject private var fullAutoStore = FullAuto.shared
    @State private var cameraOpen = false
    @State private var todosOpen = false
    private var queued: [Conversation.QueuedMessage] { chat.queuedMessages.filter { $0.route == chat.deliveryGeneration } }
    /// `/` 指令和 `@` 引用的候选。
    @StateObject private var palette = ComposerPalette()
    /// 按住说话。
    @StateObject private var voice = VoiceRecorder()
    /// The send key's look when the hold began: it must not swap under the finger.
    @State private var talkKey: String?
    /// The field is 按住 说话 instead of the text editor (🎤 / ⌨️ beside ＋), kept across launches.
    @AppStorage("composerVoiceMode") private var voiceMode = false
    /// 本机上次已知配好了模型：下次冷启中直接展示完整欢迎态与示例，不必先显示「正在启动…」。
    @AppStorage("embeddedHadModel") private var embeddedHadModel = false
    /// The field's text when dictation began; the words go after it.
    @State private var dictationBase: String?
    /// What dictation last wrote into the field: anything else there means the person changed it.
    @State private var dictationWritten: String?
    /// 这一轮在手机上开始的时刻（主机没给出本轮开始时间时，活动条从这里计时）。
    @State private var runStart = Date()
    @Environment(\.scenePhase) private var scenePhase


    private var isOnline: Bool { chat.phase == .ready || chat.phase == .replying }
    private var incognitoHere: Bool { false }
    private var runningTasks: [String] { [] }
    private var waitingCount: Int { 0 }
    private var firstWaiting: (approval: Bool, summary: String)? { nil }
    /// Which conversation the rows are, for drawing them anew (and fading in) when it changes. The main conversation is
    /// one key whatever engine serves it (the address carries a port that changes every launch) and whichever segment it
    /// is on: its kept rows, then the engine's, are the same page.
    private var historyKey: String { chat.pendingMain || chat.isMainThread ? "main" : chat.historySessionID }
    private var isConnecting: Bool { chat.phase == .connecting || (chat.phase == .offline && connectingSoon) }
    /// The composer is up while starting too: a message sent then waits and goes once the chat is ready.
    private var canType: Bool { isOnline || (isConnecting && !relaunch) }

    /// 消息铺满整页，顶栏和输入框浮在上面：内容从玻璃下面滚过。
    var body: some View {
        Group {
            let online = isOnline
            let warmStart = onPhone && !online && isConnecting && !relaunch && embeddedHadModel
            // Rows on screen are drawn whatever the connection: the main conversation's kept rows before the engine is
            // up are the same screen as its rows after. The welcome is for a conversation with nothing in it, not for
            // the main conversation on a new segment while what came before is being read in.
            if chat.creatingSession || (chat.messages.isEmpty && !(chat.fillingMain && online)) {
                ChatWelcome(host: chat.creatingSession || chat.workspace.isEmpty ? "" : URL(fileURLWithPath: chat.workspace).lastPathComponent,
                            offline: !online, chooseHost: switchHost,
                            connecting: isConnecting, reconnect: chat.phase == .offline && !isConnecting ? reconnect : nil,
                            chooseWorkspace: online && !chat.creatingSession ? { panel = .workspaces } : nil,
                            needsAI: online && chat.needsModelSetup == true, configureAI: configureAI, signIn: signIn, chatGPT: chatGPT, claude: claude,
                            suggest: (online || warmStart) && !chat.creatingSession && chat.needsModelSetup != true && !chat.botSession && chat.draftIsEmpty ? { useExample($0) } : nil,
                            onPhone: onPhone, relaunch: relaunch, failed: chat.notice != nil, warmWelcome: warmStart,
                            pallas: (chat.isMainThread || chat.pendingMain) && !chat.creatingSession,
                            incognito: incognitoHere,
                            tapBackground: { composing = false; palette.close() })
            } else {
                HostMessageHistory(chat: chat, font: .system(size: chatPoints * typeSize.factor), share: share, quote: beginReply)
                    .id(historyKey)
                    .modifier(FadeInOnChange(key: historyKey))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .scrollDismissesKeyboard(.interactively)
        .modifier(FloatingBars(top: Group { if !covered { header } }, bottom: Group { if !covered { bottomBar } }))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { availableHeight = $0 }
        .background {
            // 无痕旁聊 has its own page colour; everything else, the wallpaper.
            if incognitoHere { ChatColors.incognito.ignoresSafeArea() } else { ChatWallpaper().ignoresSafeArea() }
        }
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: chat.referencesRequested, initial: true) { _, requested in
            guard requested, let host = chat.connection else { return }
            voiceMode = false; composing = true
            palette.openReferences(in: chat.draft, on: host)
            chat.referencesRequested = false
        }
        // 全自动 turned on (in 设置 › 权限) allows what this conversation is already waiting on, too.
        .onChange(of: chat.fullAuto) { _, on in if on { chat.setFullAuto(true) } }
        // The modes the host reports, kept for the next start (the composer shows them before the engine is up).
        .onChange(of: chat.sessionModes, initial: true) { _, modes in
            if isOnline { SessionModes.remember(modes) }
        }
        .onChange(of: chat.switchingSession) { _, switching in
            if switching {
                composing = false; palette.reset(); stopDictationWriting()
                voice.held = false; voice.cancel(); talkKey = nil
            }
        }
        .onChange(of: composing) { _, editing in
            if editing && chat.creatingSession { voiceMode = false }
            if !editing { palette.close() }
        }
        #if DEBUG
        .onAppear { PhotoBench.listen { datas in attachPhotos(datas.map { data in { await Task.detached { DraftAttachment.photo(data) }.value } }) } }
        #endif
        .onDrop(of: [.image], isTargeted: nil) { providers in
            guard !chat.creatingSession, canType else { return false }
            attachProviders(providers)
            return true
        }
        .photosPicker(isPresented: $pickingMedia, selection: $pickedMedia,
                      maxSelectionCount: max(1, chat.attachmentRoom),
                      matching: mediaKind == .videos ? .videos : .images)
        .onChange(of: pickedMedia) { _, items in
            guard !items.isEmpty else { return }
            let kind = mediaKind
            pickedMedia = []
            switch kind {
            case .photos:
                attachPhotos(items.map { item in { try? await item.loadTransferable(type: PickedChatPhoto.self)?.attachment } })
            case .videos:
                importsInProgress += 1
                Task {
                    defer { importsInProgress -= 1 }
                    var urls: [URL] = []
                    for item in items { if let movie = try? await item.loadTransferable(type: PickedChatMovie.self) { urls.append(movie.url) } }
                    if !urls.isEmpty { await chat.attach(files: urls) }
                }
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let selected): attachFiles(selected)
            case .failure(let error) where (error as NSError).code != NSUserCancelledError: chat.notice = error.localizedDescription
            default: break
            }
        }
        .onChange(of: chat.phase) { old, new in if new == .replying && old != .replying { runStart = Date() } }
        .onChange(of: chat.needsModelSetup) { _, missing in
            if onPhone, let missing { embeddedHadModel = !missing }
        }
        .sheet(item: $composerSheet, onDismiss: {
            if let next = afterActivity { afterActivity = nil; next() }
            runAfterPlus()
        }) { sheet in
            switch sheet {
            case .plus: plusPanel
            case .folders: NavigationStack {
                AuthorizedFoldersPage().toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { composerSheet = nil } } }
            }
            case .usage: usageSheet
            case .activity:
                EmptyView()
            }
        }
        .fullScreenCover(isPresented: $cameraOpen) {
            CameraCapture { captured in
                cameraOpen = false
                guard let captured else { return }
                Task {
                    if let photo = await Task.detached(priority: .userInitiated, operation: { DraftAttachment.photo(captured) }).value {
                        _ = await HostImage.thumbnail(photo)
                        chat.attach([photo])
                    }
                }
            }.ignoresSafeArea()
        }
        .task(id: "\(chat.connection?.sessionGeneration.uuidString ?? "")/\(chat.phase == .replying)/\(chat.switchingSession)/\(scenePhase)") {
            guard scenePhase == .active else { return }
            await chat.refreshSessionModes()
        }
    }

    /// Photos from the library: each is read, shrunk and re-encoded for the host off the main
    /// thread, then all go into the tray together.
    private func attachFiles(_ urls: [URL]) {
        importsInProgress += 1
        Task { defer { importsInProgress -= 1 }; await chat.attach(files: urls) }
    }

    private func attachProviders(_ providers: [NSItemProvider]) {
        let images = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
        attachPhotos(images.map { provider in {
            await withCheckedContinuation { continuation in
                _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
                    continuation.resume(returning: url.flatMap { DraftAttachment.photo(at: $0) })
                }
            }
        } })
    }

    private func attachPhotos(_ loads: [() async -> DraftAttachment?]) {
        let route = chat.deliveryGeneration, editor = chat.draftID
        importsInProgress += 1
        Task {
            defer { importsInProgress -= 1 }
            var picked: [DraftAttachment] = []
            let room = chat.attachmentRoom
            for load in loads.prefix(room) {
                if let photo = await load() {
                    _ = await HostImage.thumbnail(photo)
                    picked.append(photo)
                }
            }
            guard chat.deliveryGeneration == route, chat.draftID == editor else { return }
            if loads.count > room { chat.notice = String(localized: "每条消息最多 \(DraftAttachment.limit) 个附件。") }
            else if picked.count != loads.count { chat.notice = String(localized: "没能读取图片。") }
            ImageTiming.measure("attach", "count=\(picked.count)") { chat.attach(picked) }
        }
    }

    /// 顶栏：两侧浮动的玻璃圆按钮；主对话中间是 Pallas 的头像、名字和它正在做的事，旁聊中间是标题。输入时让开。
    private var header: some View {
        let online = isOnline
        // Opening the main conversation before the engine is up draws it already: Pallas, its status line, its rows.
        // Another device's main conversation is drawn the same way, its Pallas named after the device; what this device
        // keeps (its task list, its inbox, its activity) belongs only to 本机's.
        let other = online && chat.isDeviceMain && !chat.creatingSession
        let main = (online && chat.isMainThread || chat.pendingMain) && !chat.creatingSession
        let portrait = main || other
        let starting = main && !online
        let running = runningTasks.count
        // Main, while Pallas works: the step this turn is at, then each task running apart from it, in turn.
        // Every conversation says what this turn is at; the main one adds each task running apart from it.
        let live: [String] = {
            guard online, !chat.switchingSession else { return [] }
            var lines: [String] = []
            if let activity = RunActivity.of(chat), !activity.waitingOnUser {
                lines.append(activity.plain ?? [activity.title, activity.detail].filter { !$0.isEmpty }.joined(separator: " "))
            }
            if main { lines += runningTasks }
            return lines
        }()
        let status: (text: String, tone: Color?)? = {
            if !online || chat.switchingSession || chat.phase == .connecting { return (headerSubtitle(online), headerTone(online)) }
            // What needs you comes first, and only that: in the main conversation, what it is.
            if let ask = chat.interactions.first {
                let what = PAKernel.askSummary(of: ask)
                let approval = ask["event"] as? String == "approval/request"
                if what.isEmpty { return (approval ? String(localized: "等你确认") : String(localized: "等你回答"), SettingsStyle.warning) }
                return ((approval ? String(localized: "等你确认：") : String(localized: "等你回答：")) + what, SettingsStyle.warning)
            }
            if main, let first = firstWaiting {
                return ((first.approval ? String(localized: "等你确认：") : String(localized: "等你回答：")) + first.summary, SettingsStyle.warning)
            }
            if !live.isEmpty { return nil }
            if chat.phase == .replying { return (headerSubtitle(online), Color.accentColor) }
            // Resting: no pill (its place stays, so nothing under it moves).
            return nil
        }()
        let mood: PallasMood = starting || !chat.interactions.isEmpty || waitingCount > 0 ? .waiting
            : chat.phase == .replying || running > 0 ? .working : .idle
        return ChatHeadingBar(aside: composing) {
            PAChatHeader(main: portrait,
                         title: chat.creatingSession ? String(localized: "新旁聊") : main ? PallasName.current : other ? chat.deviceName ?? hostName : online ? chat.title : hostName,
                         incognito: online && incognitoHere,
                         status: status?.text, statusTone: status?.tone, busy: headerBusy,
                         live: status == nil ? live : [], mood: mood, cue: chat.manul.cue,
                         waiting: waitingCount,
                         menu: menu, titleTap: { if online { panel = .details } else if !starting { switchHost() } },
                         titleLabel: online || starting ? String(localized: "对话菜单") : String(localized: "切换设备"),
                         openTasks: openTasks,
                         openActivity: main ? { composing = false; composerSheet = .activity } : nil,
                         titleMenu: online && !chat.creatingSession ? .init(details: { panel = .details }, files: { panel = .deliverables },
                                                                            export: { panel = .export }, model: chat.modelLabel,
                                                                            chooseModel: { composing = false; panel = .models },
                                                                            stop: chat.phase == .replying && chat.stopRequest == nil ? { Task { await chat.stopTurn() } } : nil) : nil) {
                // Subagents are in 任务 (the ledger lists them) and under the turn that started them: no button of their own.
                EmptyView()
            }
        }
        .transformEnvironment(\.manulVisible) { $0 = $0 && composerSheet == nil && !chat.switchingSession }
        .disabled(chat.switchingSession)
    }

    /// How much of the height the panels above the composer may take: a phone-control setup step
    /// the person has to act on gets room for all of its lines and buttons.
    private var panelsShare: CGFloat {
        return 0.34
    }

    /// 输入区：提示、待办条和输入框，浮在消息下沿。
    @ViewBuilder private var bottomBar: some View {
        let online = isOnline && !chat.creatingSession
        VStack(spacing: 0) {
            ScrollView {
                statusPanels(online)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelsHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(panelsHeight, max(54, availableHeight * panelsShare)))
            if canType { composer }
        }
        .animation(Motion.std(Motion.quick), value: palette.isOpen)
        .animation(Motion.std(Motion.quick), value: voice.recording)
        // Pills and the todo bar rise out from behind the composer and sink back (240ms).
        .animation(Motion.std(Motion.standard), value: dockState)
        .animation(Motion.std(Motion.standard), value: chat.notice)
    }

    private func statusPanels(_ online: Bool) -> some View {
        VStack(spacing: 0) {
            if let notice = chat.notice {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
                    Text(notice).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                    Button { chat.notice = nil } label: { Image(systemName: "xmark").font(.caption.weight(.semibold)) }
                        .buttonStyle(.plain).accessibilityLabel("关闭")
                }.padding(.horizontal, 14).padding(.vertical, 10).chatCard().padding(.horizontal, 16).padding(.bottom, 6)
                    .foregroundStyle(ChatColors.ink).accessibilityIdentifier("chatNotice")
                    .transition(.reveal(Motion.standard))
            }
            if notifyOffer.showing {
                NotificationOfferCard(offer: notifyOffer).transition(.reveal(Motion.standard))
            }
            if canType && !chat.creatingSession { dock }
            // What Pallas is doing is the pill under the title in every conversation, not a strip over the field.
            if !canType {
                // Where the composer will be. Starting, or waiting for the app to be reopened: nothing to
                // tap. Otherwise a tap tries again (or picks a device when there is none to go back to).
                if isConnecting || relaunch {
                    offlineBar.accessibilityElement(children: .combine)
                } else {
                    Button { if let reconnect { reconnect() } else { switchHost() } } label: { offlineBar }
                        .buttonStyle(.plain).accessibilityIdentifier("offlineBar")
                }
            }
            if online { PaletteToast(palette: palette) }
            if online && palette.isOpen { ComposerPaletteView(palette: palette) { pickPalette($0) }.transition(.opacity.combined(with: .offset(y: 10))) }
            if online && voice.recording && !voice.handsFree { TalkPreview(live: voice.live, cancelling: voice.zone == .cancel).transition(.opacity.combined(with: .offset(y: 10))) }
        }
    }

    private var dockState: [Bool] {
        [chat.sessionModes.risky, !queued.isEmpty, !chat.todos.isEmpty, chat.fullAuto, chat.phase == .replying]
    }
}


private enum PlusAction { case photos, camera, file, video, permission, folders }

extension ChatView {
    fileprivate func headerSubtitle(_ online: Bool) -> String {
        if chat.switchingSession { return String(localized: "正在创建会话…") }
        switch chat.phase {
        case .connecting: return onPhone ? String(localized: "正在启动…") : String(localized: "正在连接")
        case .offline:
            if connectingSoon { return onPhone ? String(localized: "正在启动…") : String(localized: "正在连接") }
            return onPhone && (relaunch || chat.notice != nil) ? String(localized: "没能启动") : String(localized: "未连接")
        case .replying: return chat.stopRequest != nil ? String(localized: "正在停止") : chat.interactions.isEmpty ? String(localized: "生成中") : String(localized: "等你确认")
        case .ready: return chat.interactions.isEmpty ? hostDetail : String(localized: "等你确认")
        }
    }

    /// 正在连接、正在停止、生成中：顶栏状态点呼吸。
    fileprivate var headerBusy: Bool {
        if chat.switchingSession { return true }
        switch chat.phase {
        case .connecting: return true
        case .offline: return connectingSoon
        case .replying: return chat.stopRequest != nil || chat.interactions.isEmpty
        case .ready: return false
        }
    }

    fileprivate func headerTone(_ online: Bool) -> Color? {
        if !chat.interactions.isEmpty { return .orange }
        switch chat.phase {
        case .replying: return .accentColor
        case .connecting: return .orange
        case .offline: return connectingSoon ? .orange : nil
        default: return nil
        }
    }

    private var placeholder: String {
        if chat.isMainThread || chat.isDeviceMain || chat.pendingMain { return String(localized: "跟 Pallas 说…") }
        let title = chat.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if chat.creatingSession || title.isEmpty || title == String(localized: "新对话") { return String(localized: "说说这个话题") }
        return String(localized: "接着聊\(title)")
    }

    private var draftEmpty: Bool {
        chat.draftIsEmpty && chat.attachments.isEmpty
    }

    /// What stands where the composer will be while there is no connection.
    private var offlineBar: some View {
        HStack {
            ComposerIcon(symbol: "plus").opacity(0.5)
            Text(offlineBarText).font(.body).foregroundStyle(ChatColors.muted).lineLimit(1)
            Spacer()
            ComposerIcon(symbol: "arrow.up").opacity(0.5)
        }.padding(5).chatCapsule().padding(.horizontal, 16).padding(.bottom, 5)
    }

    private var offlineBarText: String {
        if relaunch { return String(localized: "请重新打开 Pallas Agent") }
        if isConnecting { return onPhone ? String(localized: "正在启动…") : String(localized: "正在连接…") }
        if reconnect == nil { return String(localized: "点这里选择设备") }
        return chat.notice != nil ? String(localized: "没连上，点这里重试") : String(localized: "点这里连接")
    }

    /// An example from the empty state: into the composer, for the person to edit and send.
    fileprivate func useExample(_ text: String) {
        chat.draft = text
        voiceMode = false
        composing = true
    }

    private func beginReply(to excerpt: String) {
        guard canType, !chat.switchingSession else { return }
        stopDictationWriting()
        palette.close()
        chat.replyQuote = excerpt
        voiceMode = false
        composing = true
    }

    // MARK: Composer

    /// Keep the editing surface and its controls stable while the keyboard moves.
    /// Model selection lives below the glass, independent of first-responder changes.
    @ViewBuilder var composer: some View {
        let creating = chat.creatingSession
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(draftTypeSize))
        let draftFont = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17 * typeSize.factor), compatibleWith: traits)
        VStack(spacing: 6) {
            // How full the conversation is, over the field and only past half. The permissions are in 设置 › 权限.
            if !creating && canType && composerNotice {
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    contextRing
                }.padding(.horizontal, 4)
            }
            VStack(spacing: 0) {
                if importsInProgress > 0 { ProgressView().accessibilityLabel("读取图片") }
                if !creating, let quote = chat.replyQuote {
                    HStack(spacing: 8) {
                        Image(systemName: "quote.opening").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                        Text(verbatim: quote).font(.subheadline).lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityLabel("引用").accessibilityValue(Text(verbatim: quote))
                            .accessibilityIdentifier("composerReplyQuote")
                        Button { chat.replyQuote = nil } label: {
                            Image(systemName: "xmark").font(.subheadline).frame(width: 44, height: 44)
                        }.accessibilityLabel("移除引用")
                    }
                    .padding(.leading, 12)
                    .background(ChatColors.selected, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .padding(.horizontal, 6).padding(.top, 6)
                }
                if !creating && !chat.attachments.isEmpty {
                    ComposerTray(items: chat.attachments) { chat.removeAttachment($0.id) }
                        .padding(.horizontal, 8).padding(.top, 8)
                        .transition(.opacity.combined(with: .offset(y: 8)))
                }
                // As Muse's: one slim capsule (＋, the field, the microphone) until the words wrap; then a card with the
                // words across the top and a row under them, ＋ on the left and send on the right, that grows upward.
                // On the right: the microphone, or send once there is something to send; while Pallas replies too, as
                // the PA design has it (a message then is read before Pallas's next step). Stopping is in the title's menu.
                // One layout for both, so the field (and the keyboard) stays when it changes. @ and / work by typing.
                ComposerLayout(tall: tallComposer) {
                    HStack(spacing: 0) {
                        if creating {
                            ProgressView().controlSize(.small).composerControlFrame()
                        } else if voiceMode && VoiceRecorder.supported {
                            voiceToggle
                        } else {
                            plusButton
                        }
                    }
                    Group {
                        if !creating && voiceMode && VoiceRecorder.supported {
                            HoldToTalkBar(recorder: voice, begin: startTalking, end: stopTalking)
                        } else {
                            ChatDraftEditor(text: chat.typedDraft, composing: $composing,
                                            identifier: "hostComposer", revision: chat.draftEdits, font: draftFont,
                                            placeholder: incognitoHere ? String(localized: "这次说的不会被记住") : placeholder,
                                            handle: palette.editor,
                                            onCaret: creating ? nil : { palette.update(text: $0, caret: $1, host: chat.connection) },
                                            onPasteImages: creating ? nil : attachProviders,
                                            onSend: creating ? nil : {
                                                guard !draftEmpty, importsInProgress == 0, !chat.forking else { return }
                                                if chat.phase == .replying { submit(.steer) }
                                                else if chat.phase == .ready || isConnecting { submit(.normal) }
                                            })
                                .id(chat.draftID)
                                // Once the words take a second line, the composer turns into the card.
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                                    guard height >= 20 else { return }
                                    oneLineField = min(oneLineField, height)
                                    if !draftEmpty, height > oneLineField + draftFont.lineHeight * 0.5 { wrapped = true }
                                }
                        }
                    }
                    HStack(spacing: 2) {
                        if creating {
                            EmptyView()
                        } else if voice.recording && !voice.handsFree {
                            // While holding 按住 说话: slide onto ✏️ or ✕ before letting go.
                            TalkTarget(kind: .edit, recorder: voice) { endTalk(.edit) }
                            TalkTarget(kind: .cancel, recorder: voice) { endTalk(.cancel) }
                        } else if !draftEmpty || talkKey != nil || !VoiceRecorder.supported {
                            sendButton.disabled(importsInProgress > 0)
                        } else if !voiceMode {
                            // A tap dictates; a long press switches to 按住 说话.
                            DictationKey(recorder: voice, tap: toggleDictation)
                                .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in toggleVoice() })
                                .accessibilityAction(named: Text("按住说话")) { toggleVoice() }
                        }
                    }
                }
                .padding(4)
                .onChange(of: draftEmpty) { _, empty in if empty { wrapped = false } }
            }
            // A capsule while it is one line; a card with large round corners once it grows (lines, a quote, pictures).
            .background(ChatColors.chip, in: RoundedRectangle(cornerRadius: tallComposer ? 26 : 22, style: .continuous))
            .shadow(color: .black.opacity(0.05), radius: 8, y: 2)
            // 无痕旁聊's field has a dashed edge, as its tag does.
            .overlay(RoundedRectangle(cornerRadius: tallComposer ? 26 : 22, style: .continuous)
                .strokeBorder(incognitoHere ? ChatColors.muted.opacity(0.55) : ChatColors.line.opacity(0.8),
                              style: StrokeStyle(lineWidth: incognitoHere ? 1.5 : 0.5, dash: incognitoHere ? [5, 4] : []))
                .allowsHitTesting(false))
            .animation(Motion.std(Motion.quick), value: tallComposer)
            // One readable column on a wide iPad, as the conversation.
            .frame(maxWidth: 660).frame(maxWidth: .infinity)
        }
        .disabled(chat.switchingSession && !creating)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active, voice.recording { voice.held = false; voice.cancel(); talkKey = nil; dictationBase = nil; dictationWritten = nil }
        }
        .onReceive(WidgetLink.shared.$request) { takeWidgetLink($0) }
        // Opened cold from a widget, the chat starts before the composer may take the link.
        .onChange(of: canType) { _, ready in if ready { takeWidgetLink(WidgetLink.shared.request) } }
        // A link arrives before the app is active, when the field cannot take the keyboard yet.
        .onChange(of: scenePhase) { _, phase in if phase == .active { takeWidgetLink(WidgetLink.shared.request) } }
        .onAppear {
            voice.stoppedOnItsOwn = { if voice.handsFree { finishDictation() } else { endTalk(voice.zone) } }
            voice.recognitionFailed = {
                talkKey = nil; dictationBase = nil; dictationWritten = nil
                chat.notice = String(localized: "语音识别暂时不可用。")
            }
        }
        .onReceive(voice.live.$transcript) { words in
            // Dictation writes as it hears, until the person types into the field themselves.
            guard voice.handsFree, voice.recording, let base = dictationBase, !words.isEmpty else { return }
            guard chat.draft == (dictationWritten ?? base) else { stopDictationWriting(); return }
            let text = VoiceRecorder.appending(words, to: base)
            chat.draft = text
            dictationWritten = text
        }
        .padding(.horizontal, 16).padding(.bottom, 5)
        .buttonStyle(PressableStyle(scale: 0.9)).foregroundStyle(ChatColors.ink)
        .animation(Motion.std(Motion.standard), value: chat.attachments.isEmpty)
        .animation(Motion.std(Motion.quick), value: voice.recording)
        .animation(Motion.std(Motion.quick), value: voiceMode)
    }

    /// The composer is the card: the words wrapped to a second line, or a quote or pictures ride along.
    private var tallComposer: Bool {
        !chat.creatingSession && !voiceMode && (wrapped || chat.replyQuote != nil || !chat.attachments.isEmpty)
    }

    /// Something to show over the composer: the conversation past half full.
    private var composerNotice: Bool {
        guard let meter = chat.contextMeter, meter.window > 0 else { return false }
        return Double(meter.used) / Double(meter.window) >= 0.5
    }

    private var plusButton: some View {
        Button { composing = false; palette.close(); composerSheet = .plus } label: { ComposerIcon(symbol: "plus", muted: true) }
            .accessibilityLabel(String(localized: "添加图片或文件")).accessibilityIdentifier("composerPlus")
    }

    @ViewBuilder private var contextRing: some View {
        // Shown once half the window is used: below that it says nothing worth a glance.
        if let meter = chat.contextMeter, meter.window > 0, Double(meter.used) / Double(meter.window) >= 0.5 {
            let fraction = min(1, max(0, Double(meter.used) / Double(meter.window)))
            let percent = Int((fraction * 100).rounded())
            Button { composerSheet = .usage } label: { ContextRing(fraction: fraction) }
                .accessibilityLabel(String(localized: "对话长度已用 \(percent)%")).accessibilityIdentifier("contextRing")
        }
    }

    /// 停止 / 空 / 发送之间换图：新图从 0.4 倍弹出，发送的纸飞机朝右上飞走。
    private var sendKey: String { talkKey ?? (draftEmpty ? "idle" : "send") }

    private var sendButton: some View {
        ZStack {
            sendButtonKey.transition(sendKey == "send" ? .sendAway : .keySwap)
                .id(sendKey)
        }
        .animation(Motion.thumbSpring, value: sendKey)
    }

    @ViewBuilder private var sendButtonKey: some View {
        if sendKey == "idle" {
            ComposerIcon(symbol: "arrow.up", active: true).opacity(0.28).accessibilityLabel(String(localized: "发送")).accessibilityAddTraits(.isButton)
        } else if chat.phase == .replying {
            // A message like any other: Pallas reads it before its next step and before any action it chose
            // without it. No 插话 / 排队 / 中断 to choose from.
            Button { submit(.steer) } label: { ComposerIcon(symbol: "arrow.up", active: true, fill: .accentColor) }
                .accessibilityLabel(String(localized: "发送")).accessibilityIdentifier("sendHostMessage").disabled(chat.forking)
        } else {
            Button { submit(.normal) } label: { ComposerIcon(symbol: "arrow.up", active: true, fill: .accentColor) }
                .accessibilityLabel(String(localized: "发送")).accessibilityIdentifier("sendHostMessage").disabled((chat.phase != .ready && !isConnecting) || chat.forking)
        }
    }

    // MARK: Voice input (像微信：🎤 切到按住说话)

    /// 🔈 / ⌨️ at the far left: switches the field between typing and 按住 说话. Asks for the microphone the
    /// first time, so the first hold already records.
    private var voiceToggle: some View {
        Button { toggleVoice() } label: { ComposerIcon(symbol: voiceMode ? "keyboard" : "speaker.wave.2", muted: true) }
            .accessibilityLabel(voiceMode ? String(localized: "切换到键盘") : String(localized: "语音输入"))
            .accessibilityIdentifier("voiceToggle")
    }

    private func toggleVoice() {
        if voice.recording && voice.handsFree { finishDictation() }
        if voiceMode { voiceMode = false; composing = true; return }
        composing = false
        palette.close()
        Task {
            if await voice.prepare() { voiceMode = true }
            else { chat.notice = String(localized: "没有麦克风或语音识别权限，请在系统设置里打开。") }
        }
    }

    /// 问 Pallas from a widget or control: the field gets the keyboard, or dictation starts.
    private func takeWidgetLink(_ request: WidgetLink.Request?) {
        guard let request, canType, scenePhase == .active else { return }
        WidgetLink.shared.request = nil
        voiceMode = false
        switch request {
        case .type: composing = true
        case .speak: if VoiceRecorder.supported { toggleDictation() } else { composing = true }
        }
    }

    // MARK: Dictation (the mic in the field)

    private func toggleDictation() {
        if voice.recording && voice.handsFree { finishDictation(); return }
        guard !voice.held, !voice.recording else { return }
        composing = false
        palette.close()
        dictationBase = chat.draft
        dictationWritten = nil
        voice.handsFree = true; voice.held = true; voice.origin = nil
        startTalking()
    }

    /// Stops listening; the words are already in the field and get their final form — unless the field
    /// was sent or edited meanwhile, which the last words must not undo.
    private func finishDictation() {
        voice.held = false
        let session = chat.historySessionID
        Task {
            let said = await voice.finish()
            guard chat.historySessionID == session, !chat.switchingSession else { return }
            defer { dictationBase = nil; dictationWritten = nil }
            guard let said, let base = dictationBase, chat.draft == (dictationWritten ?? base) else { return }
            if said.isEmpty {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                chat.notice = String(localized: "没听清，请再说一次。")
            } else {
                chat.draft = VoiceRecorder.appending(said, to: base)
            }
        }
    }

    /// Dictation lets go of the field: listening stops and nothing more is written into it.
    private func stopDictationWriting() {
        guard dictationBase != nil else { return }
        dictationBase = nil
        dictationWritten = nil
        if voice.recording && voice.handsFree { voice.held = false; voice.cancel() }
    }

    /// A tap on ✏️ or ✕: the talking ends there.
    private func endTalk(_ zone: TalkZone) {
        voice.held = false
        stopTalking(zone)
    }

    private func startTalking() {
        guard !voice.recording else { return }
        palette.close()
        // Holding: the send key must not swap under the finger. Dictating fills the field, so it may.
        if !voice.handsFree { talkKey = sendKey }
        UIImpactFeedbackGenerator(style: voice.handsFree ? .light : .medium).impactOccurred()
        let hints = ["Pallas", hostName]
        Task {
            let started = await voice.begin(hints: hints)
            if started != .recording { UITrace.note("voice begin \(started)"); voice.held = false; dictationBase = nil }
            switch started {
            case .recording: break
            case .askedPermission, .released: talkKey = nil
            case .denied:
                talkKey = nil
                chat.notice = String(localized: "没有麦克风或语音识别权限，请在系统设置里打开。")
            case .unavailable:
                talkKey = nil
                chat.notice = String(localized: "语音识别暂时不可用。")
            case .downloading:
                talkKey = nil
                chat.notice = String(localized: "正在下载语音识别模型，请稍后再试。")
            case .microphoneBusy:
                talkKey = nil
                chat.notice = String(localized: "通话中不能用语音输入。")
            }
        }
    }

    /// Release: send (插话 while replying), drop, or put the words in the composer to edit.
    private func stopTalking(_ zone: TalkZone) {
        guard voice.recording else { talkKey = nil; return }
        if zone == .cancel {
            voice.cancel(); talkKey = nil
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            return
        }
        let session = chat.historySessionID
        Task {
            let said = await voice.finish()
            guard chat.historySessionID == session, !chat.switchingSession else { return }
            talkKey = nil
            guard let said else { return }
            guard !said.isEmpty else {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                chat.notice = String(localized: "没听清，请再说一次。")
                return
            }
            let typed = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines)
            let sendable = typed.isEmpty && (chat.phase == .ready || chat.phase == .replying || isConnecting) && !chat.forking
            guard zone == .send, sendable else {
                chat.draft += said
                voiceMode = false
                composing = true
                return
            }
            chat.draft = said
            submit(chat.phase == .replying ? .steer : .normal)
        }
    }

    fileprivate func submit(_ how: SendHow) {
        guard !chat.switchingSession, importsInProgress == 0 else { return }
        // Sent while dictating (or before its last words came in): what is sent is what the field shows.
        stopDictationWriting()
        let text = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let quote = chat.replyQuote
        if quote == nil, chat.attachments.isEmpty, let typed = SlashCommand.resolve(palette.commands, line: text), typed.command.source != .skill {
            chat.draft = ""; composing = false; palette.close()
            runCommand("/" + typed.command.name + (typed.command.source == .app ? "" : typed.rest)); return
        }
        let attached = chat.attachments
        guard !text.isEmpty || !attached.isEmpty else { return }
        guard attached.count <= DraftAttachment.limit else {
            chat.notice = String(localized: "每条消息最多 \(DraftAttachment.limit) 个附件。")
            return
        }
        // No model to answer: the message stays in the field and the person goes to sign in.
        if chat.needsModelSetup == true, signIn != nil || configureAI != nil {
            composing = false
            if let configureAI { configureAI() } else { signIn?() }
            return
        }
        chat.attachments = []
        chat.replyQuote = nil
        chat.draft = ""; composing = false
        if !isOnline { sendOnceReady(text, attachments: attached, quote: quote); return }
        chat.enqueueOnlineSend(text, attachments: attached, how: how, returningTo: draftAddress(), quote: quote)
    }

    /// Sent while the engine starts: shown as queued, sent the moment the chat is ready. If it never gets
    /// there, or there turns out to be no model to answer, the message goes back into the field.
    private func sendOnceReady(_ text: String, attachments attached: [DraftAttachment], quote: String?) {
        let generation = chat.deliveryGeneration, address = draftAddress()
        let request = chat.queueMessage(text, files: attached, address: address, starting: true, quote: quote)
        chat.enqueueComposerSend {
            var waited = 0
            while chat.isQueued(request), generation == chat.deliveryGeneration, chat.phase != .ready, waited < 1800 { try? await Task.sleep(for: .milliseconds(50)); waited += 1 }
            // The model list arrives just after the connection.
            var listed = 0
            while chat.isQueued(request), generation == chat.deliveryGeneration, chat.phase == .ready, chat.needsModelSetup == nil, listed < 60 { try? await Task.sleep(for: .milliseconds(50)); listed += 1 }
            guard chat.isQueued(request) else { return }
            chat.dequeue(request)
            let destination = draftAddress()
            guard chat.deliveryGeneration == generation, address.scope == destination.scope,
                  address.session == nil || address.session == destination.session else {
                chat.keepUnsent(text, attached, for: address, quote: quote)
                return
            }
            guard chat.phase == .ready, chat.needsModelSetup != true else {
                chat.returnToComposer(text, attached, quote: quote)
                if chat.phase == .ready, let action = configureAI ?? signIn { action() }
                return
            }
            await chat.send(text, attachments: attached, returningTo: address, quote: quote)
        }
    }

    /// A palette row: commands run, everything else was inserted at the caret.
    fileprivate func pickPalette(_ item: PaletteItem) {
        guard let line = palette.pick(item) else { return }
        runCommand(line)
    }

    /// `/new` and `/model` are the app's; the rest go to the host (`commands/execute`).
    fileprivate func runCommand(_ line: String) {
        switch line {
        case "/new": composing = false; Task { await chat.openSession(nil) }
        case "/model": composing = false; panel = .models
        default:
            if let host = chat.connection {
                Task {
                    await palette.run(line, on: host)
                    if chat.connection === host { await chat.refreshSessionModes() }
                }
            }
        }
    }

    // MARK: Dock above the composer

    @ViewBuilder var dock: some View {
        if !queued.isEmpty || !chat.todos.isEmpty || chat.fullAuto {
            VStack(spacing: 6) {
                if chat.fullAuto {
                    ComposerFullAutoStatus { chat.setFullAuto(false) }
                        .transition(.offset(y: 14).combined(with: .opacity))
                }
                ForEach(queued) { entry in
                    ComposerQueuedMessage(text: entry.text, starting: entry.starting, cancel: { chat.cancelQueued(entry.id) })
                        .transition(.offset(y: 14).combined(with: .opacity))
                }
                if !chat.todos.isEmpty {
                    ComposerTodoList(todos: chat.todos, running: chat.phase == .replying, expanded: $todosOpen)
                        .transition(.offset(y: 14).combined(with: .opacity))
                }
            }.padding(.horizontal, 16).padding(.bottom, 6)
        }
    }

    // MARK: ＋ panel and usage

    /// ＋: camera and photo library across the top, then 添加文件 and 添加视频, and on 本机 the folders
    /// it may read (全自动 is in 设置 › 权限). Every system picker opens after this sheet dismisses so an
    /// embedded out-of-process PhotosPicker cannot hijack the sheet's detents or hit-testing.
    var plusPanel: some View {
        let full = chat.attachmentRoom == 0 || importsInProgress > 0
        let noCamera = full || !UIImagePickerController.isSourceTypeAvailable(.camera)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    plusQuickTile(String(localized: "拍照"), symbol: "camera", id: "plusCamera", disabled: noCamera) {
                        afterPlus = .camera; composerSheet = nil
                    }
                    plusQuickTile(String(localized: "相册"), symbol: "photo.on.rectangle", id: "plusPhotos", disabled: full) {
                        afterPlus = .photos; composerSheet = nil
                    }
                }
                SettingsCard {
                    Button { afterPlus = .file; composerSheet = nil } label: {
                        SettingsRowLabel(symbol: "doc", title: String(localized: "添加文件")).padding(.horizontal, 16)
                    }.buttonStyle(SettingsRowStyle()).disabled(full).accessibilityIdentifier("plusFile")
                    SettingsDivider()
                    Button { afterPlus = .video; composerSheet = nil } label: {
                        SettingsRowLabel(symbol: "video", title: String(localized: "添加视频")).padding(.horizontal, 16)
                    }.buttonStyle(SettingsRowStyle()).disabled(full).accessibilityIdentifier("plusVideo")
                    if let host = chat.connection, EmbeddedEngine.shared.owns(host) {
                        SettingsDivider()
                        Button { afterPlus = .folders; composerSheet = nil } label: {
                            SettingsRowLabel(symbol: "folder.badge.plus", title: String(localized: "授权文件夹")).padding(.horizontal, 16)
                        }.buttonStyle(SettingsRowStyle())
                    }
                }
            }
            .disabled(chat.botSession).padding(16).padding(.top, 8)
        }
        .foregroundStyle(ChatColors.ink)
        .background(ChatColors.panel.ignoresSafeArea())
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible).presentationCornerRadius(28)
    }

    private func plusQuickTile(_ title: String, symbol: String, id: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 22, weight: .medium)).foregroundStyle(ChatColors.ink)
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(ChatColors.ink)
            }
            .frame(maxWidth: .infinity, minHeight: 84)
            .background(ChatColors.chip, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.pressable)
        .disabled(disabled).opacity(disabled ? 0.45 : 1)
        .accessibilityLabel(title).accessibilityIdentifier(id)
    }

    fileprivate func runAfterPlus() {
        guard let action = afterPlus else { return }
        afterPlus = nil
        switch action {
        case .photos: mediaKind = .photos; pickingMedia = true
        case .camera: cameraOpen = true
        case .file: picking = true
        case .video: mediaKind = .videos; pickingMedia = true
        case .permission: panel = .permission
        case .folders: composerSheet = .folders
        }
    }

    var usageSheet: some View {
        NavigationStack {
            ComposerUsage(chat: chat, canCompact: chat.phase == .ready) {
                composerSheet = nil
                Task { await chat.compactFromComposer() }
            }
            .navigationTitle(String(localized: "用量")).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(String(localized: "完成")) { composerSheet = nil } }
        }.presentationDetents([.medium])
    }

    static func tokens(_ count: Int) -> String {
        if count >= 1_000_000 { return String(format: "%.1fM", Double(count) / 1_000_000).replacingOccurrences(of: ".0M", with: "M") }
        if count >= 1000 { return "\(Int((Double(count) / 1000).rounded()))K" }
        return "\(count)"
    }

}

/// The system camera, for the ＋ panel's 拍照.
struct CameraCapture: UIViewControllerRepresentable {
    let done: (UIImage?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(done: done) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (UIImage?) -> Void
        init(done: @escaping (UIImage?) -> Void) { self.done = done }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            done(info[.originalImage] as? UIImage)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done(nil) }
    }
}
