import SwiftUI

extension View {
    func chatCard() -> some View {
        self.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(ChatColors.chip, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    func chatInput() -> some View {
        self.textFieldStyle(.plain).padding(.horizontal, 13).frame(minHeight: 48)
            .background(ChatColors.muted.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(ChatColors.line, lineWidth: 0.8))
    }

    func chatCapsule() -> some View { glass(Capsule()) }

    func composerControlFrame() -> some View {
        frame(width: 44, height: 44).contentShape(Rectangle())
    }

    /// `.borderedProminent` in the ink primary colour, with a label that reads on it: pages set
    /// `ChatColors.ink` as their foreground, which would otherwise draw the label in the fill's own brightness.
    func prominentButton() -> some View { modifier(ProminentButton()) }

    /// 浮在内容上的玻璃（顶栏胶囊、输入框）。
    func glass<S: InsettableShape>(_ shape: S) -> some View { modifier(GlassChrome(shape: shape)) }
}

private struct ProminentButton: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    func body(content: Content) -> some View {
        content.buttonStyle(.borderedProminent).tint(ChatColors.primary)
            .foregroundStyle(enabled ? ChatColors.onPrimary : Color.secondary)
    }
}

/// 玻璃：模糊背后的内容 → 半透明填充 → 发丝描边和顶边高光 → 只画在形状外面的投影
/// （画在里面会透过玻璃把中间染灰）。系统「降低透明度」时换成近乎不透明的填充。
struct GlassChrome<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var systemSolid
    /// 「设置 › 性能」关了玻璃模糊时也一样。
    private var solid: Bool { systemSolid || !PerformanceSettings.shared.blur }

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        content
            .background {
                ZStack {
                    if !solid { shape.fill(.ultraThinMaterial) }
                    shape.fill(dark ? Color(red: 0.13, green: 0.14, blue: 0.16).opacity(solid ? 0.97 : 0.78)
                                    : Color.white.opacity(solid ? 0.97 : 0.82))
                }
            }
            .overlay {
                // Dark glass needs an edge to stand off the page; light glass has its shadow.
                if dark { shape.strokeBorder(Color.white.opacity(0.07), lineWidth: 0.5).allowsHitTesting(false) }
            }
            .background {
                shape.fill(Color.black).shadow(color: .black.opacity(dark ? 0.3 : 0.06), radius: 10, y: 3)
                .mask { Rectangle().padding(-48).overlay { shape.blendMode(.destinationOut) }.compositingGroup() }
                .allowsHitTesting(false)
            }
    }
}

struct ChatIcon: View {
    let label: String
    let symbol: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .regular))
                .frame(width: 44, height: 44).chatCapsule()
        }.buttonStyle(.pressable).foregroundStyle(ChatColors.ink).accessibilityLabel(label)
    }
}

struct ChatHeading<Trailing: View>: View {
    let title: String
    let subtitle: String
    let online: Bool
    let menu: () -> Void
    let detail: () -> Void
    let detailLabel: String
    /// Dot colour for states other than connected (生成中, 等你确认, 连接已断开 …).
    var tone: Color? = nil
    /// 生成中、正在连接、正在停止：状态点呼吸。
    var busy = false
    @ViewBuilder var trailing: () -> Trailing

    static var connectedTone: Color { Color(red: 0.48, green: 0.76, blue: 0.64) }


    @Environment(\.sidebarDocked) private var docked

    var body: some View {
        HStack(spacing: 7) {
            if let docked {
                ChatIcon(label: docked ? String(localized: "收起侧栏") : String(localized: "显示侧栏"), symbol: "sidebar.left", action: menu)
            } else {
                ChatIcon(label: String(localized: "对话列表"), symbol: "line.3.horizontal", action: menu)
            }
            // Like DSH, the title pill is as wide as its text; long titles truncate.
            Button(action: detail) {
                // The pill's width follows its text (240ms) while the words crossfade; the dot breathes while busy.
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).contentTransition(.opacity)
                    HStack(spacing: 4) {
                        Circle().fill(tone ?? (online ? Self.connectedTone : ChatColors.muted)).frame(width: 6, height: 6)
                            .breathing(busy)
                        Text(subtitle).font(.caption2).foregroundStyle(ChatColors.muted).lineLimit(1).contentTransition(.opacity)
                    }
                }.padding(.horizontal, 16).padding(.vertical, 3).frame(minHeight: 44)
                .animation(Motion.std(Motion.standard), value: title)
                .animation(Motion.std(Motion.standard), value: subtitle)
                .chatCapsule()
            }.buttonStyle(.pressable).layoutPriority(1)
                .accessibilityLabel(detailLabel).accessibilityIdentifier("chatTitle").accessibilityValue(title + String(localized: "，") + subtitle)
            Spacer(minLength: 0)
            trailing()
        }.foregroundStyle(ChatColors.ink).padding(.horizontal, 16).padding(.vertical, 6)
    }
}

/// 输入框：聚焦时展开成两行（280ms），圆角 28 → 20；第二行放 ＋、模型胶囊和按键。
struct ComposerShell<Content: View, Footer: View>: View {
    var composing = false
    @ViewBuilder var content: () -> Content
    @ViewBuilder var footer: () -> Footer
    var body: some View {
        VStack(spacing: 6) {
            HStack(alignment: .bottom, spacing: 6, content: content)
            if composing { HStack(spacing: 6, content: footer) }
        }
        .padding(5).glass(RoundedRectangle(cornerRadius: composing ? 20 : 28, style: .continuous)).padding(.horizontal, 12).padding(.bottom, 5)
        .animation(Motion.collapseCurve, value: composing)
    }
}

/// The context ring next to send: share of the model window in use, orange from 60%.
struct ContextRing: View {
    let fraction: Double
    var body: some View {
        let value = min(1, max(0, fraction))
        HStack(spacing: 4) {
            ZStack {
                Circle().stroke(ChatColors.muted.opacity(0.25), lineWidth: 2.5)
                Circle().trim(from: 0, to: value)
                    .stroke(value >= 0.6 ? Color.orange : ChatColors.muted, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }.frame(width: 16, height: 16)
            Text("\(Int((value * 100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(ChatColors.muted)
        }.frame(height: 36).padding(.horizontal, 4)
    }
}

struct ComposerIcon: View {
    let symbol: String
    var active = false
    /// A tool beside the field: the secondary colour.
    var muted = false
    /// The filled circle's colour when [active] (send is the accent blue, as Muse's; stop is ink).
    var fill: Color = ChatColors.primary
    var body: some View {
        Image(systemName: symbol).font(.system(size: active ? 16 : 18, weight: active ? .semibold : .medium)).frame(width: active ? 34 : 36, height: active ? 34 : 36)
            .foregroundStyle(active ? (fill == ChatColors.primary ? ChatColors.onPrimary : .white) : muted ? ChatColors.muted : ChatColors.ink)
            .background(active ? fill : Color.clear, in: Circle())
            .composerControlFrame()
    }
}

/// The composer's three parts, the leading button, the field and the trailing buttons, in a line while the words fit
/// on one, or as a card: the field across the top, the buttons on a row under it, left and right. The same children
/// in both, so the field keeps its place in the view tree (and the keyboard) when the composer changes shape.
struct ComposerLayout: Layout {
    var tall: Bool
    var spacing: CGFloat = 2
    /// The field's inset from the card's edge, and the gap between it and the button row, when tall.
    var inset: CGFloat = 12
    var gap: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let width = proposal.width ?? 320
        let lead = subviews[0].sizeThatFits(.unspecified), trail = subviews[2].sizeThatFits(.unspecified)
        if tall {
            let field = subviews[1].sizeThatFits(ProposedViewSize(width: width - inset * 2, height: nil))
            return CGSize(width: width, height: 6 + field.height + gap + max(lead.height, trail.height))
        }
        let fieldWidth = max(40, width - lead.width - trail.width - spacing * 2)
        let field = subviews[1].sizeThatFits(ProposedViewSize(width: fieldWidth, height: nil))
        return CGSize(width: width, height: max(lead.height, trail.height, field.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let lead = subviews[0].sizeThatFits(.unspecified), trail = subviews[2].sizeThatFits(.unspecified)
        if tall {
            let fieldWidth = bounds.width - inset * 2
            let field = subviews[1].sizeThatFits(ProposedViewSize(width: fieldWidth, height: nil))
            subviews[1].place(at: CGPoint(x: bounds.minX + inset, y: bounds.minY + 6), anchor: .topLeading,
                              proposal: ProposedViewSize(width: fieldWidth, height: field.height))
            let row = max(lead.height, trail.height)
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.maxY - row / 2), anchor: .leading, proposal: .unspecified)
            subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.maxY - row / 2), anchor: .trailing, proposal: .unspecified)
            return
        }
        let fieldWidth = max(40, bounds.width - lead.width - trail.width - spacing * 2)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .unspecified)
        subviews[1].place(at: CGPoint(x: bounds.minX + lead.width + spacing, y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(width: fieldWidth, height: nil))
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
    }
}

/// When a screen is wide enough for two columns (iPad in landscape, large portrait iPad, or Mac window),
/// and how wide the left one is: capped at 320 pt and 36% of width so the main pane keeps generous space.
enum SplitLayout {
    static func column(for size: CGSize, regular: Bool) -> CGFloat? {
        guard regular, size.width >= 900 || (size.width > size.height && size.width >= 700) else { return nil }
        return min(320, (size.width * 0.36).rounded())
    }
}

/// Whether the conversation list sits beside the chat (nil: it slides over it, as on iPhone).
private struct SidebarDockedKey: EnvironmentKey { static let defaultValue: Bool? = nil }
extension EnvironmentValues {
    /// nil on a phone; true while the docked list shows, false once it is folded away.
    var sidebarDocked: Bool? {
        get { self[SidebarDockedKey.self] }
        set { self[SidebarDockedKey.self] = newValue }
    }
}

/// The new conversation's empty state: Pallas's portrait, the greeting for the hour,
/// one short line, then what fits the state: sign-in when there is no model, examples to tap and
/// the folder chip when ready, 「重试」 when the connection failed, nothing when only reopening helps.
struct ChatWelcome: View {
    let host: String
    let offline: Bool
    let chooseHost: () -> Void
    /// Still connecting (offline but on the way).
    var connecting = false
    /// Offline with a host to go back to: the one primary pill.
    var reconnect: (() -> Void)? = nil
    /// Online: the workspace chip opens the workspace switcher.
    var chooseWorkspace: (() -> Void)? = nil
    var needsAI = false
    /// The page where a model gets added by hand (own API key; a computer's model list).
    var configureAI: (() -> Void)? = nil
    /// The DeepSeek sign-in page, where this phone can sign in (本机).
    var signIn: (() -> Void)? = nil
    /// 用 ChatGPT 登录 (本机).
    var chatGPT: (() -> Void)? = nil
    /// 用 Claude 登录 (本机).
    var claude: (() -> Void)? = nil
    /// Puts an example in the composer; it is not sent.
    var suggest: ((String) -> Void)? = nil
    /// The host is this phone itself: it starts, it does not connect.
    var onPhone = false
    /// Nothing here can bring it back: the app has to be reopened.
    var relaunch = false
    /// The last attempt went wrong (an error is showing), as opposed to never having been made.
    var failed = false
    /// 本机正在热/冷启且此前已有可用模型：首帧直接展示可点的示例与欢迎语，避免「正在启动…」挡住操作。
    var warmWelcome = false
    /// The main conversation with nothing in it yet: 「想让我办点什么？」 and the things to ask in two columns; the
    /// portrait is already in the header above. Otherwise (a new side chat) the portrait alone.
    var pallas = false
    /// A new 无痕旁聊: Pallas in sunglasses and what it promises.
    var incognito = false
    var tapBackground: () -> Void = {}

    /// One example per thing it can do: apps on the phone, files, the computer, a timed task.
    /// `label` is the chip; `text` is what goes into the composer.
    /// These show until (and unless) `StarterIdeas` has written a set for this moment.
    static var examples: [StarterIdeas.Example] {
        [.init(symbol: "calendar", label: String(localized: "明天下午三点加个会"), text: String(localized: "打开日历，帮我加一个明天下午三点的会")),
         .init(symbol: "folder", label: String(localized: "整理授权的文件夹"), text: String(localized: "整理我授权的文件夹，告诉我里面有什么")),
         .init(symbol: "alarm", label: String(localized: "每天八点提醒看天气"), text: String(localized: "每天早上八点提醒我看天气")),
         .init(symbol: "desktopcomputer", label: String(localized: "找电脑上最近下载的文件"), text: String(localized: "在我的电脑上找出最近下载的文件"))]
    }

    @ObservedObject private var ideas = StarterIdeas.shared
    private var shownExamples: [StarterIdeas.Example] { ideas.examples ?? Self.examples }

    static func greeting(at date: Date = .now) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<11: String(localized: "早上好")
        case 11..<13: String(localized: "中午好")
        case 13..<18: String(localized: "下午好")
        case 18..<23: String(localized: "晚上好")
        default: String(localized: "夜深了")
        }
    }

    private var subtitle: String {
        if !offline || warmWelcome {
            if !needsAI { return String(localized: "今天想做点什么？") }
            return configureAI != nil || signIn != nil ? String(localized: "接入模型后就能开始") : String(localized: "还没有可用的模型")
        }
        if relaunch { return String(localized: "请关掉 Pallas Agent 再重新打开") }
        if connecting { return onPhone ? String(localized: "正在启动…") : String(localized: "正在连接…") }
        if reconnect == nil || !failed { return String(localized: "未连接") }
        return onPhone ? String(localized: "没能启动") : String(localized: "没能连上")
    }

    /// The offline pill: try again where that can work, otherwise pick another device.
    private var offlineAction: String {
        if reconnect == nil { return String(localized: "切换设备") }
        return failed ? String(localized: "重试") : String(localized: "连接")
    }

    var body: some View {
        GeometryReader { viewport in
            ScrollView {
                content
                    .frame(maxWidth: .infinity, minHeight: viewport.size.height)
                    .background { Color.clear.contentShape(Rectangle()).onTapGesture(perform: tapBackground) }
            }
            .defaultScrollAnchor(.bottom)
            .scrollBounceBehavior(.basedOnSize).scrollDismissesKeyboard(.interactively)
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 16)
            if ready && !pallas {
                // A new side chat: Pallas, waiting for the topic.
                PallasAvatar(size: 64, shades: incognito).modifier(StaggeredRise(index: 0))
                if incognito { IncognitoNote().padding(.top, 12).modifier(StaggeredRise(index: 1)) }
                if showsFolder, let chooseWorkspace { folderRow(chooseWorkspace).padding(.horizontal, 16).padding(.top, 16) }
            } else {
                if !pallas {
                    PallasAvatar(size: 64).padding(.bottom, 14)
                }
                Text(pallas ? String(localized: "想让我办点什么？") : Self.greeting())
                    .font(pallas ? .title.weight(.bold) : .system(size: 32, weight: .semibold))
                    .multilineTextAlignment(.center).padding(.horizontal, 16).modifier(StaggeredRise(index: 0))
                if !(pallas && ready) {
                    Text(subtitle).font(.body).multilineTextAlignment(.center).padding(.horizontal, 16).foregroundStyle(ChatColors.secondary).padding(.top, 6)
                        .contentTransition(.opacity).modifier(StaggeredRise(index: 1))
                }
                if offline && connecting && !warmWelcome {
                    // Same height as the pill below, so nothing jumps when the connection settles.
                    ConnectingDots().frame(minHeight: 40).padding(.top, 12)
                        .transition(.opacity).accessibilityHidden(true)
                } else if offline && !warmWelcome {
                    // Reopening the app is the only way back: no button that would fail again.
                    if !relaunch {
                        Button(action: reconnect ?? chooseHost) {
                            Text(offlineAction).font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 18).frame(minHeight: 40)
                                .foregroundStyle(ChatColors.onPrimary).background(ChatColors.primary, in: Capsule())
                        }.buttonStyle(.pressable).padding(.top, 12).accessibilityIdentifier("emptyReconnect")
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                } else if needsAI {
                    setup
                } else if pallas, suggest != nil {
                    suggestionGrid.padding(.top, 16)
                }
            }
            Spacer(minLength: 40)
            Spacer(minLength: 0).frame(maxHeight: 60)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).foregroundStyle(ChatColors.ink)
        .animation(Motion.reduced ? nil : Motion.std(Motion.standard), value: subtitle)
        .animation(Motion.reduced ? nil : Motion.std(Motion.standard), value: offline)
    }

    /// Things to ask, two to a row: the line icon, then the words.
    private var suggestionGrid: some View {
        let examples = Array(shownExamples.prefix(4))
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(examples.indices, id: \.self) { index in
                let example = examples[index]
                Button { suggest?(example.text) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: example.symbol).font(.system(size: 17)).foregroundStyle(ChatColors.muted).frame(width: 22)
                        Text(example.label).font(.subheadline).foregroundStyle(ChatColors.ink).multilineTextAlignment(.leading).lineLimit(2)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    .background(ChatColors.chip, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }.buttonStyle(.pressable).accessibilityLabel(example.text).accessibilityIdentifier("emptyExample-\(index)")
            }
        }
        .frame(maxWidth: 600).padding(.horizontal, 16)
        .modifier(StaggeredRise(index: 2))
        .task { await ideas.refresh() }
    }

    /// No model yet: an OpenAI key first (the default service for new phones), a DeepSeek sign-in second.
    @ViewBuilder private var setup: some View {
        VStack(spacing: 6) {
            if let chatGPT {
                Button(action: chatGPT) {
                    Text("用 ChatGPT 登录").font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18).frame(minHeight: 40)
                        .foregroundStyle(ChatColors.onPrimary).background(ChatColors.primary, in: Capsule())
                }.buttonStyle(.pressable).accessibilityIdentifier("emptyChatGPT")
            }
            if let configureAI {
                Button(action: configureAI) {
                    if chatGPT == nil {
                        Text(signIn != nil ? "接入 OpenAI" : "管理模型").font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 18).frame(minHeight: 40)
                            .foregroundStyle(ChatColors.onPrimary).background(ChatColors.primary, in: Capsule())
                    } else {
                        Text("使用自己的 API Key").font(.subheadline).foregroundStyle(ChatColors.muted)
                            .padding(.horizontal, 14).frame(minHeight: 40).contentShape(Rectangle())
                    }
                }.buttonStyle(.pressable).accessibilityIdentifier("emptyConfigureAI")
            }
            if let signIn {
                Button(action: signIn) {
                    Text("登录 DeepSeek 账号").font(.subheadline).foregroundStyle(ChatColors.muted)
                        .padding(.horizontal, 14).frame(minHeight: 40).contentShape(Rectangle())
                }.buttonStyle(.pressable).accessibilityIdentifier("emptySignIn")
            }
        }.padding(.top, 12)
    }

    /// Online with a model (or warm-starting with a known model): the examples and the folder show.
    private var ready: Bool { (!offline || warmWelcome) && !needsAI }

    /// On this phone the one folder is the app's own 「workspace」, which means nothing to its owner;
    /// any other folder (and every computer's) is worth naming.
    private var showsFolder: Bool { !host.isEmpty && !(onPhone && host == "workspace") }

    /// Which folder a new conversation works in; a tap switches.
    private func folderRow(_ choose: @escaping () -> Void) -> some View {
        Button(action: choose) {
            HStack(spacing: 6) {
                Image(systemName: "folder")
                Text(verbatim: host).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }.font(.footnote.weight(.medium)).foregroundStyle(ChatColors.secondary)
                .padding(.horizontal, 4).frame(minHeight: 32).contentShape(Rectangle())
        }.buttonStyle(.pressable)
            .accessibilityLabel(String(localized: "文件夹：") + host).accessibilityHint("切换文件夹").accessibilityIdentifier("emptyWorkspace")
            .modifier(StaggeredRise(index: 2))
    }
}

/// Three dots breathing in turn while the engine connects: quieter than a spinner, and the same
/// footprint every frame.
private struct ConnectingDots: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: Motion.reduced)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 7) {
                ForEach(0..<3, id: \.self) { index in
                    let phase = (sin((t * 2 * .pi / 1.2) - Double(index) * 0.7) + 1) / 2
                    Circle().fill(ChatColors.muted)
                        .frame(width: 7, height: 7)
                        .opacity(Motion.reduced ? 0.6 : 0.25 + 0.6 * phase)
                        .scaleEffect(Motion.reduced ? 1 : 0.8 + 0.25 * phase)
                }
            }
        }
    }
}

/// 顶栏这一层：手机横放、键盘弹出时上移并淡出（240ms），把位置让给消息。
struct ChatHeadingBar<Content: View>: View {
    let aside: Bool
    @ViewBuilder let content: Content
    @Environment(\.verticalSizeClass) private var vertical

    var body: some View {
        let away = aside && vertical == .compact
        content
            .transformEnvironment(\.manulVisible) { $0 = $0 && !away }
            .opacity(away ? 0 : 1)
            .offset(y: away ? -11 : 0)
            .frame(height: away ? 8 : nil, alignment: .top)
            .allowsHitTesting(!away)
            .accessibilityHidden(away)
            .animation(Motion.std(Motion.standard), value: away)
    }
}

/// 顶栏和输入区浮在消息上：消息铺满整页，从它们下面滚过；滚到下面的内容在边缘淡出
/// （iOS 26 起用系统的滚动边缘效果）。
struct FloatingBars<Top: View, Bottom: View>: ViewModifier {
    let top: Top
    let bottom: Bottom

    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            content
                .safeAreaBar(edge: .top, spacing: 0) { top }
                .safeAreaBar(edge: .bottom, spacing: 0) { bottom }
                .scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            content
                .safeAreaInset(edge: .top, spacing: 0) { top }
                .safeAreaInset(edge: .bottom, spacing: 0) { bottom }
        }
    }
}
