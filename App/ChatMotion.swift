// 聊天里的运行时动效（圆点、三个点和发送的飞行在 AnswerSeat.swift）：思考图形、状态点、展开、流式出现、思考胶囊、工具行和
// 逐字显现。

import SwiftUI

extension Motion {
    static let stdCurve = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.2, y: 0), endControlPoint: UnitPoint(x: 0, y: 1))
    static func std(_ duration: Double) -> Animation { .timingCurve(0.2, 0, 0, 1, duration: duration) }
    /// 进场：快出慢停。
    static func enter(_ duration: Double) -> Animation { .timingCurve(0.05, 0.7, 0.1, 1, duration: duration) }
    /// 刚发出的气泡从输入框升起。
    static let riseSpring = Animation.spring(duration: 0.42, bounce: 0.18)
    /// 发送时列表滚到末尾：0.3 秒的这条贝塞尔。
    static let sendFlight = Animation.timingCurve(0.199, 0.011, 0.279, 0.910, duration: 0.3)
    /// 弹出（回到底部按钮、角标）。
    static let popSpring = Animation.spring(duration: 0.38, bounce: 0.2)
    /// 滑块、键位落位。
    static let thumbSpring = Animation.spring(duration: 0.32, bounce: 0.15)

    // 从一处到另一处只有三种走法：
    // 换地方（旁聊、主对话、房间）：旧的先淡出（leave），新的淡入（arrive），在原地换。
    // 往里走（设置、资料库、一个任务）：系统的推入，左边缘能滑回来。
    // 盖上来（Pallas 的页面）：从点的那个东西身上长出来，关掉缩回去（ZoomSource）。
    static var leave: Animation? { reduced ? nil : std(quick) }
    static var arrive: Animation? { reduced ? nil : enter(standard) }
    /// 从侧栏里换地方：对话那张卡片先滑回来，到位了再铺新内容。两件事挤在一起，铺内容会把滑动卡掉。
    /// 到这时卡片只差最后几点。
    static var landing: Double { reduced ? 0 : 0.18 }
    /// 列表头几帧还在找自己的末尾，摆好了再淡入。
    static let settle = 0.08
}

/// 手上的感觉也只有一套：手指把什么拖过了线（侧栏、任务面板、右滑回复）是结实的一下，拖回来轻一点；
/// 点一下就到了别处，是很轻的一下。
@MainActor enum Tap {
    private static let firm = UIImpactFeedbackGenerator(style: .medium)
    private static let light = UIImpactFeedbackGenerator(style: .light)
    static func ready() { firm.prepare() }
    static func over() { firm.impactOccurred() }
    static func back() { firm.impactOccurred(intensity: 0.6) }
    static func go() { light.impactOccurred(intensity: 0.7) }
}

extension AnyTransition {
    /// 展开揭示：高度由布局动画撑开，内容在后 70% 淡入；收起时在前 70% 淡出。
    static func reveal(_ duration: Double = Motion.collapse) -> AnyTransition {
        .asymmetric(insertion: .opacity.animation(.easeOut(duration: duration * 0.7).delay(duration * 0.3)),
                    removal: .opacity.animation(.easeIn(duration: duration * 0.7)))
    }
}

/// 进行中的工具：一段 108° 的细弧，1.1 秒转一圈。
struct QuietArc: View {
    var size: CGFloat = 14

    var body: some View {
        TimelineView(.animation(paused: Motion.reduced)) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.1) / 1.1
            Circle().trim(from: 0, to: 0.3)
                .stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                .rotationEffect(.degrees(turn * 360))
                .padding(0.8)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// 一笔一笔画出来的对勾（280ms，easeOutCubic）。
struct DrawnCheck: View {
    var size: CGFloat = 14
    @State private var drawn: CGFloat = 0

    var body: some View {
        CheckShape().trim(from: 0, to: drawn)
            .stroke(style: StrokeStyle(lineWidth: max(1.2, size * 2 / 24), lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .onAppear {
                if Motion.reduced { drawn = 1 } else { withAnimation(.timingCurve(0.33, 1, 0.68, 1, duration: 0.28)) { drawn = 1 } }
            }
            .accessibilityHidden(true)
    }

    private struct CheckShape: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX + rect.width * 0.2, y: rect.minY + rect.height * 0.53))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.42, y: rect.minY + rect.height * 0.74))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.82, y: rect.minY + rect.height * 0.3))
            return path
        }
    }
}

/// 呼吸：不透明度在 1 和 `low` 之间往返，每个方向 `half` 秒（标准缓动）。
struct Breathing: ViewModifier {
    var active: Bool
    var low: Double = 0.35
    var half: Double = 1.2

    func body(content: Content) -> some View {
        if active && !Motion.reduced {
            TimelineView(.animation(minimumInterval: PerformanceSettings.shared.frameInterval(1 / 30))) { context in
                let phase = (context.date.timeIntervalSinceReferenceDate / half).truncatingRemainder(dividingBy: 2)
                let x = phase < 1 ? phase : 2 - phase
                content.opacity(1 - (1 - low) * Motion.stdCurve.value(at: x))
            }
        } else {
            content
        }
    }
}

extension View {
    func breathing(_ active: Bool, low: Double = 0.35, half: Double = 1.2) -> some View {
        modifier(Breathing(active: active, low: low, half: half))
    }
}

/// 「思考中」上一道亮光：开始思考 0.6 秒后第一次，之后每 4 秒扫一次，每次 1 秒。
struct SweepLabel: View {
    let text: String
    let active: Bool
    @State private var start = Date()

    var body: some View {
        if active && !Motion.reduced {
            TimelineView(.animation(minimumInterval: PerformanceSettings.shared.frameInterval(1 / 60))) { context in
                let t = context.date.timeIntervalSince(start) - 0.6
                let cycle = t >= 0 ? t.truncatingRemainder(dividingBy: 4) : 4
                let s = cycle < 1 ? -1 + 2 * cycle : -1.0
                Text(text).foregroundStyle(LinearGradient(colors: [ChatColors.secondary, ChatColors.ink, ChatColors.secondary],
                                                          startPoint: UnitPoint(x: s, y: 0.5), endPoint: UnitPoint(x: s + 1, y: 0.5)))
            }
        } else {
            Text(text).foregroundStyle(ChatColors.secondary)
        }
    }
}

/// 发出去的字从哪里出发：发送那一刻输入框在屏幕上的位置（Telegram 的发送过渡从那里开始）。
@MainActor
final class SendFlight {
    static let shared = SendFlight()
    /// 输入框里的字、整条输入框现在在屏幕上的位置，随时更新。
    struct Place { var field = CGRect.null; var bar = CGRect.null }
    var place = Place()
    private var origin: Place?
    private var words = ""
    private var sentAt = Date.distantPast
    private var landsAt = Date.distantPast

    /// 从输入框发出了一条，说的是 [text]。[from] 是房间自己的输入框；房间的列表不等它落定。
    func launch(_ text: String, from room: Place? = nil) {
        let place = room ?? place
        // From the tap on: the screen has to come up from its resting rate first.
        MotionPace.shared.hold(0.6)
        origin = place.field.isNull || place.field.isEmpty || place.bar.isNull ? nil : place
        words = text
        sentAt = .now
        // Held at most this long, if the list never says it landed.
        landsAt = origin == nil || room != nil || Motion.reduced ? .distantPast : .now.addingTimeInterval(0.9)
        FrameTiming.mark("send launch from \(origin.map { "y=\(Int($0.field.maxY)) x=\(Int($0.field.minX))" } ?? "nowhere")")
    }

    /// 刚发出的那条还在飞：列表把它滚到顶上（0.3 秒）之前为 true，最多 0.9 秒。
    var inAir: Bool { landsAt > .now }

    /// 列表滚完了，刚发出的那条落定。
    func land() { landsAt = .distantPast }

    /// 刚发出（0.6 秒内）、还没被新气泡用掉。
    var ready: Bool { origin != nil && Date.now.timeIntervalSince(sentAt) < 0.6 }

    /// 这个气泡显示的就是刚从输入框发出的那句（带引用、旁聊来源时气泡里的字和发出的不完全一样）。
    func awaits(_ text: String) -> Bool {
        guard ready, !words.isEmpty, !text.isEmpty else { return false }
        return text == words || text.contains(words) || words.contains(text)
    }

    /// 这句是不是刚从这里发出的（圆点等的是它的回答）。
    func just(_ text: String) -> Bool {
        !words.isEmpty && !text.isEmpty && Date.now.timeIntervalSince(sentAt) < 20 && (text == words || text.contains(words))
    }

    /// 刚从这里发出过一条。
    var sentHere: Bool { Date.now.timeIntervalSince(sentAt) < 3 }

    /// 新气泡取走出发点，只取一次。
    func take() -> Place? {
        defer { origin = nil }
        return ready ? origin : nil
    }
}

/// 发送飞入：输入框整条收成气泡（`ChatStage` 画在上面一层，盖过输入框），落定之前这一行自己不显示。气泡自己认：
/// 建出来时显示的正是刚发出的那句，就飞（只认一次，之后重算不变）。
struct SendFlightEffect: ViewModifier {
    let text: String
    let font: Font
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    /// 刚发出的那条：圆点挂在它下面。
    @State private var marked: Bool
    @State private var visible: Bool

    init(text: String, font: Font) {
        self.text = text
        self.font = font
        let flies = !Motion.reduced && (SendFlight.shared.awaits(text) || ChatStage.shared.carries(text))
        _marked = State(initialValue: flies || SendFlight.shared.just(text))
        _visible = State(initialValue: !flies)
    }

    func body(content: Content) -> some View {
        content
            .opacity(visible ? 1 : 0)
            .background { if marked { StageMark { arrived(at: $0) } } }
            .task {
                // Never left invisible: no place was reported in time, so it is shown where it is.
                guard !visible else { return }
                try? await Task.sleep(for: .milliseconds(200))
                if !visible, !ChatStage.shared.carries(text) { FrameTiming.mark("send flight skipped: no place in 200 ms"); visible = true }
            }
    }

    private func arrived(at mark: UIView) {
        guard !visible else { return ChatStage.shared.anchor(mark) }
        if ChatStage.shared.carries(text) { return ChatStage.shared.join(text, mark: mark) { visible = true } }
        guard let from = SendFlight.shared.take(), let picture = picture(width: mark.bounds.width),
              ChatStage.shared.send(text, picture: picture, bar: from.bar, field: from.field, to: mark, landed: { visible = true }) else {
            FrameTiming.mark("send flight skipped: no place to fly from")
            visible = true
            return ChatStage.shared.anchor(mark)
        }
    }

    /// The words as the bubble shows them.
    private func picture(width: CGFloat) -> UIImage? {
        let renderer = ImageRenderer(content: Text(verbatim: text).font(font).lineSpacing(3).foregroundStyle(ChatColors.ink)
            .padding(.horizontal, 16).padding(.vertical, 9).frame(width: width, alignment: .leading).environment(\.colorScheme, scheme))
        renderer.scale = scale
        let began = ProcessInfo.processInfo.systemUptime
        defer { FrameTiming.mark("send flight words drawn in \(String(format: "%.1f", (ProcessInfo.processInfo.systemUptime - began) * 1000)) ms") }
        return renderer.uiImage
    }
}

/// 第一次出现时：淡入并从下方 8 点升到位（240ms）；用户刚发的气泡从 36 点下、0.94 倍
/// 弹簧升起（420ms，回弹 0.18），刚从输入框发出的改为从输入框飞入（`SendFlightEffect`）。
/// 只在创建时决定播不播，之后重算不再打断。
/// 不在前台时不播：后台建出来的行直接显示，回到前台时还没显示的行也立刻显示，不会停在透明。
struct StreamEntrance: ViewModifier {
    let rise: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var shown: Bool

    init(play: Bool, rise: Bool = false) {
        self.rise = rise
        let active = UIApplication.shared.applicationState == .active
        // Just sent from the composer: the bubble flies in from there (`SendFlightEffect`) instead of rising.
        let flight = play && rise && active && !Motion.reduced && SendFlight.shared.ready
        _shown = State(initialValue: !play || Motion.reduced || !active || flight)
    }

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || !rise ? 1 : 0.94, anchor: .bottomTrailing)
            .offset(y: shown ? 0 : rise ? 36 : 8)
            .onAppear {
                guard !shown else { return }
                if scenePhase != .active {
                    UITrace.note("entrance skipped: scene \(scenePhase)")
                    shown = true; return
                }
                withAnimation(rise ? Motion.riseSpring : Motion.std(Motion.standard)) { shown = true }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active && !shown {
                    UITrace.note("entrance still hidden on return: shown now")
                    shown = true
                }
            }
            .task {
                // Watchdog: a row that has not appeared 2 s after it was made is shown and reported.
                try? await Task.sleep(for: .seconds(2))
                if !shown {
                    UITrace.note("entrance stuck 2 s: onAppear never ran, scene \(scenePhase); shown now")
                    shown = true
                }
            }
    }
}

/// 哪些行是这次打开对话之后才来的：只有这些行播进场动画，滚回来重建时也不再播。
final class EntranceLedger {
    private var baseline: Set<String>?
    private var played: Set<String> = []
    private var session: String??

    /// 第一次看到的行是已有历史；还没送达的提问除外（新对话的第一条也要升起）。换了对话重新算。
    /// True when this call set a new baseline (the conversation was opened or reloaded).
    @discardableResult
    func prime(_ ids: [String], pending: Set<String>, session: String? = nil) -> Bool {
        if self.session != .some(session) {
            self.session = .some(session)
            baseline = nil
            played = []
        }
        guard baseline == nil, !ids.isEmpty else { return false }
        baseline = Set(ids).subtracting(pending)
        return true
    }

    /// 末尾几行里新来的一行，第一次问到时返回 true。
    func play(_ id: String, index: Int, count: Int) -> Bool {
        guard let baseline, !baseline.contains(id), index >= count - 4, !played.contains(id) else { return false }
        played.insert(id)
        return true
    }
}

/// 换了对话：点下去旧的就淡出，新的来了再淡入。没换成（出错）时旧的回来。
struct PlaceChange: ViewModifier {
    /// 哪一段对话；正在新建时是 `Place.new`，建好后还是同一页，不再淡一次。
    let place: Place
    @State private var opacity = 1.0
    /// 又点了别的对话：前一次的淡入作废。
    @State private var turn = 0

    struct Place: Equatable {
        static let new = "new"
        var key: String
        /// 已经要离开，新的还没到。
        var leaving = false

        enum Step { case none, leave, arrive, replace }
        static func step(from old: Place, to new: Place) -> Step {
            if new.leaving { return old.leaving ? .none : .leave }
            if old.leaving { return .arrive }
            return old.key == new.key || old.key == Self.new ? .none : .replace
        }
    }

    func body(content: Content) -> some View {
        content.opacity(opacity).onChange(of: place) { old, new in
            let step = Place.step(from: old, to: new)
            if step != .none { turn += 1 }
            switch step {
            case .none: break
            case .leave: withAnimation(Motion.leave) { opacity = 0 }
            case .arrive: arrive()
            case .replace:
                guard !Motion.reduced else { break }
                opacity = 0
                arrive()
            }
        }
    }

    /// 新的行先摆好，再淡入。
    private func arrive() {
        let mine = turn
        Task { @MainActor in
            if !Motion.reduced { try? await Task.sleep(for: .seconds(Motion.settle)) }
            guard turn == mine else { return }
            withAnimation(Motion.arrive) { opacity = 1 }
        }
    }
}

extension EnvironmentValues {
    /// 侧栏里点了一个房间，它还没到：消息先淡出，顶栏和输入框留着，房间的会接上来。
    @Entry var leavingForRoom = false
    /// 聊天页上能长出一页的东西（`ZoomSource`）都记在这个空间里。
    @Entry var zoomSpace: Namespace.ID? = nil
}

/// 点它会盖上来一页：那一页从它身上长出来，关掉再缩回它身上。iOS 26 以前的弹层没有这个动作，照系统的来。
struct ZoomSource: ViewModifier {
    let id: String
    @Environment(\.zoomSpace) private var space

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), let space { content.matchedTransitionSource(id: id, in: space) } else { content }
    }
}

/// 盖上来的那一页。
struct ZoomFrom: ViewModifier {
    let id: String
    let space: Namespace.ID

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !Motion.reduced { content.navigationTransition(.zoom(sourceID: id, in: space)) } else { content }
    }
}

/// 首次出现逐项错开：每项晚 30ms，前 8 项才错开；升 20 点用弹簧，透明度 240ms。
struct StaggeredRise: ViewModifier {
    let index: Int
    @State private var shown = Motion.reduced

    func body(content: Content) -> some View {
        content.opacity(shown ? 1 : 0).offset(y: shown ? 0 : 20)
            .onAppear {
                guard !shown else { return }
                let delay = Double(min(index, 8)) * 0.03
                withAnimation(Motion.riseSpring.delay(delay)) { shown = true }
            }
    }
}

// MARK: - 流式回复的逐字显现

/// 逐字显现的节奏，照 Telegram 机器人流式草稿的做法：每来一批字，定一个期限——到下一批大约什么时候来
/// （到达间隔的滑动平均，夹在 0.3–1 秒），在期限前匀速显现完；速度用 80 毫秒平滑跟随，不会突变，最低每秒
/// 30 字。流结束后剩下的字按一条加速曲线在 0.35 秒内落完。单位是字（UTF-16），由显示的那一侧决定。
final class RevealPacer {
    private(set) var shown: Double
    private(set) var length: Int
    private(set) var finishing = false
    private var speed = 0.0
    private var gap: Double?
    private var lastArrival: TimeInterval?
    private var deadline: TimeInterval?
    private var lastTick: TimeInterval?
    private var landing: Landing?

    init(shown: Int, length: Int) {
        self.length = max(0, length)
        self.shown = Double(min(max(0, shown), self.length))
    }

    /// 新的长度到了（`now` 是 CACurrentMediaTime）。
    func arrived(_ count: Int, at now: TimeInterval) {
        if count > length || lastArrival == nil {
            if let lastArrival {
                let interval = max(now - lastArrival, 0.001)
                gap = gap.map { 0.4 * interval + 0.6 * $0 } ?? interval
            }
            lastArrival = now
            deadline = now + min(1.0, max(0.3, gap ?? 0.5))
        }
        if finishing, count != length { restartLanding() }
        length = max(0, count)
        shown = min(shown, Double(length))
    }

    /// 流结束了：剩下的按落完曲线走。
    func finish(_ count: Int) {
        if finishing, count != length { restartLanding() }
        length = max(0, count)
        finishing = true
        shown = min(shown, Double(length))
    }

    /// 页面重新排过：位置换了单位，速度不变。
    func rebase(shown: Int, length: Int) {
        restartLanding()
        self.length = max(0, length)
        self.shown = Double(min(max(0, shown), self.length))
    }

    /// 推进到这一帧；流结束且全部显现后返回 true。
    func tick(_ now: TimeInterval) -> Bool {
        let dt = min(max(0, now - (lastTick ?? now)), 0.05)
        lastTick = now
        if finishing {
            var landing = self.landing ?? Landing(distance: max(0, Double(length) - shown), speed: max(0, speed), from: shown)
            landing.elapsed += dt
            self.landing = landing
            shown = landing.elapsed >= landing.duration ? Double(length) : min(Double(length), landing.from + landing.covered(landing.elapsed))
            return shown >= Double(length)
        }
        let backlog = max(0, Double(length) - shown)
        var wanted = 0.0
        if backlog > 0 {
            let left = max(0.1, (deadline ?? now + 0.5) - now)
            wanted = max(backlog / left, 30)
        }
        speed += (wanted - speed) * min(1, dt / 0.08)
        shown = min(Double(length), shown + max(0, speed * dt))
        return false
    }

    private func restartLanding() {
        guard let landing else { return }
        speed = landing.speed(at: landing.elapsed)
        self.landing = nil
    }

    /// 落完：原速够在 0.35 秒内走完就按原速；不够就在原速上叠一段升余弦加速，正好 0.35 秒走完，两头加速度为零。
    private struct Landing {
        let from: Double
        let duration: Double
        let base: Double
        let boost: Double
        var elapsed = 0.0

        init(distance: Double, speed: Double, from: Double) {
            self.from = from
            base = speed
            if distance < 1 {
                duration = 0; boost = 0
            } else if speed > 0, distance / speed <= 0.35 {
                duration = distance / speed; boost = 0
            } else {
                duration = 0.35
                // sin² over the whole landing averages ½, so this peak covers what the base speed leaves.
                boost = 2 * (distance - speed * 0.35) / 0.35
            }
        }

        func speed(at t: Double) -> Double {
            guard duration > 0 else { return base }
            let s = sin(Double.pi * min(t, duration) / duration)
            return base + boost * s * s
        }

        func covered(_ t: Double) -> Double {
            guard duration > 0 else { return 0 }
            return base * t + boost * (t / 2 - duration * sin(2 * Double.pi * t / duration) / (4 * Double.pi))
        }
    }
}

/// 流式回复和它末尾那段文字视图之间共用的显现状态。文字视图（UIKit，按屏幕刷新率）推进显现、给每个新字
/// 0.2 秒淡入；回复（SwiftUI）只在气泡该变大小时重新排版：换行时，或第一行还在变宽时。
final class RevealSink: Equatable {
    static func == (a: RevealSink, b: RevealSink) -> Bool { a === b }
    /// 末尾那段文字现在显示多大；nil 是整段都显示。说的是「已经显示多少」，不是「还藏着多少」：新字到的时候
    /// 整段有多高要按新的宽度重排才知道，按旧宽度估，气泡会先缩一下再长回去。
    var shown: CGSize?
    /// 气泡该重新排版了（shown 变了）。
    var relayout: (() -> Void)?
}

/// 交给回复里最后一段文字：显现状态，流是不是还在写，是不是这条回复的第一个气泡（它顶替三个点，一开始就是
/// 一行高；后面的气泡从零长出来）。
struct AnswerReveal: Equatable {
    let sink: RevealSink
    let live: Bool
    var opening = true
}

extension EnvironmentValues {
    @Entry var answerReveal: AnswerReveal? = nil
}

/// 一段回答文字，大小按显现到哪里算。只有它自己跟着显现重新排版，整条回答不用跟着重算。
struct RevealedText<Content: View>: View {
    /// 末尾那段才有；别的段整段显示。
    let sink: RevealSink?
    @ViewBuilder let content: Content
    @State private var version = 0

    var body: some View {
        RevealFrame(sink: sink, version: version) { content }
            .onChange(of: sink, initial: true) { _, sink in
                // A new size from the text view: lay out again, no animation (it eases its own steps).
                sink?.relayout = {
                    var quiet = Transaction()
                    quiet.disablesAnimations = true
                    withTransaction(quiet) { version &+= 1 }
                }
            }
    }
}

/// 报出来的大小只到显现的地方，子视图仍按整段的宽度排版（不换行位置），多出的部分画在外面（透明）。
struct RevealFrame: Layout {
    let sink: RevealSink?
    /// 只用来让 SwiftUI 重新排版。
    let version: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let full = child.sizeThatFits(proposal)
        guard let shown = sink?.shown else { return full }
        return CGSize(width: min(full.width, shown.width), height: min(full.height, shown.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: proposal.width ?? bounds.width, height: nil))
    }
}

private struct CloseSearchKey: EnvironmentKey { static let defaultValue: (() -> Void)? = nil }

extension EnvironmentValues {
    /// 搜索页由外壳以淡入页打开时，关闭它的方法。
    var closeSearch: (() -> Void)? {
        get { self[CloseSearchKey.self] }
        set { self[CloseSearchKey.self] = newValue }
    }
}

/// 流式回复：写出来的字由末尾那段文字视图逐字显现（见 `RevealPacer`、`RevealSink`），气泡跟着显现的部分
/// 变大；没有新字超过 0.9 秒时左下角亮一个呼吸的小点。
struct StreamingAnswer: View {
    let text: String
    let font: Font
    let live: Bool
    /// The reply's first bubble: it takes the place of the three dots.
    var opening = true
    @State private var sink = RevealSink()
    @State private var stalled = false

    var body: some View {
        content
            .overlay(alignment: .bottomLeading) {
                if live && stalled {
                    Circle().fill(ChatColors.muted.opacity(0.7)).frame(width: 5, height: 5)
                        .padding(.leading, 1).offset(y: 11).breathing(true, low: 0.25, half: 1.2)
                        .accessibilityHidden(true)
                }
            }
            .task(id: StallKey(count: text.count, live: live)) {
                stalled = false
                guard live else { return }
                do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
                stalled = true
            }
    }

    private struct StallKey: Equatable { let count: Int; let live: Bool }

    @ViewBuilder private var content: some View {
        if Motion.reduced {
            ChatAnswer(text: text, font: font)
        } else {
            ChatAnswer(text: text, font: font)
                .environment(\.answerReveal, AnswerReveal(sink: sink, live: live, opening: opening))
        }
    }
}

/// 打开一段对话时直接停在最新一行（iOS 18 起；只管初始位置，内容少时仍从顶上排）。
struct StartAtEnd: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.defaultScrollAnchor(.bottom, for: .initialOffset)
        } else {
            content
        }
    }
}

/// The sidebar's tap under the finger: once as the conversation is pulled past half way, where letting go opens the
/// sidebar, and a lighter one as it is pushed back. A flick taps as it carries the page past there. What nobody drags
/// (☰, the scrim, a conversation picked in the list) moves without one.
struct SidebarHaptic: ViewModifier {
    let panels: SidePanels
    var side = SidePanels.Side.drawer
    let taps: Taps

    func body(content: Content) -> some View {
        content.onChange(of: panels.value(side)) { old, new in
            if old <= 0 || old >= 1 { Tap.ready() }
            switch taps.crossed(from: old, to: new) {
            case .open: Tap.over()
            case .close: Tap.back()
            case nil: break
            }
        }
    }

    /// When to tap, and which way it went.
    @MainActor final class Taps {
        enum Crossing { case open, close }
        private var silent = false

        /// A button is about to slide the sidebar from [value] to [target].
        func slides(from value: CGFloat, to target: CGFloat) { silent = value != target }

        func crossed(from old: CGFloat, to new: CGFloat) -> Crossing? {
            defer { if new <= 0 || new >= 1 { silent = false } }
            // From one end to the other in one step: put there, not moved.
            guard !silent, (old < 0.5) != (new < 0.5), abs(new - old) < 1 else { return nil }
            return new > old ? .open : .close
        }
    }
}

/// Swipe a message to the right to answer it: the bubble follows the finger, tighter the further it goes, and an arrow
/// grows in the space it leaves; past the mark the arrow takes the accent colour with one firm tap, and letting go there
/// opens the reply. The row slides back behind the reply's page, so it is in place when that closes.
struct SwipeToReply: ViewModifier {
    let reply: (() -> Void)?
    @State private var offset: CGFloat = 0
    @State private var armed = false

    /// How far the bubble has moved when it takes: a finger's 69 points.
    private static let mark: CGFloat = 60

    func body(content: Content) -> some View {
        if let reply {
            content
                .offset(x: offset)
                .overlay(alignment: .leading) {
                    if offset > 0 {
                        let progress = min(1, offset / Self.mark)
                        Image(systemName: "arrowshape.turn.up.left.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(armed ? ChatColors.onAccent : ChatColors.muted)
                            .frame(width: 34, height: 34)
                            .background(armed ? AnyShapeStyle(.tint) : AnyShapeStyle(ChatColors.ink.opacity(0.1)), in: Circle())
                            .scaleEffect(armed ? 1 : 0.3 + 0.6 * progress)
                            .opacity(progress)
                            .animation(.spring(duration: 0.25, bounce: 0.45), value: armed)
                            .padding(.leading, 4)
                            .accessibilityHidden(true)
                    }
                }
                .gesture(SwipeToReplyGesture(began: { Tap.ready() }, changed: { dx in
                    offset = TimesPeek.give(dx)
                    if offset >= Self.mark, !armed { armed = true; Tap.over() }
                    else if offset < Self.mark, armed { armed = false; Tap.back() }
                }, ended: { cancelled in
                    let fire = armed && !cancelled
                    if fire { reply() }
                    withAnimation(.spring(duration: 0.3, bounce: 0).delay(fire ? 0.2 : 0)) { offset = 0; armed = false }
                }))
        } else {
            content
        }
    }
}

/// The touch side of [SwipeToReply]: a UIKit recognizer, so it can win over the list's scroll by deciding sooner.
struct SwipeToReplyGesture: UIGestureRecognizerRepresentable {
    let began: () -> Void
    let changed: (CGFloat) -> Void
    let ended: (_ cancelled: Bool) -> Void

    func makeUIGestureRecognizer(context: Context) -> SwipeToReplyRecognizer {
        let recognizer = SwipeToReplyRecognizer()
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func handleUIGestureRecognizerAction(_ recognizer: SwipeToReplyRecognizer, context: Context) {
        switch recognizer.state {
        case .began: began(); changed(recognizer.dx)
        case .changed: changed(recognizer.dx)
        case .ended: ended(false)
        case .cancelled, .failed: ended(true)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// Words picked out (or their handles being dragged) are a selection, not a swipe; a slider in a card and an app
        /// used in the chat keep their own dragging; a touch at the screen's left edge opens the sidebar.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if touch.location(in: nil).x < 24 { return false }
            var view = touch.view
            while let current = view {
                if let text = current as? UITextView, text.selectedRange.length > 0 { return false }
                if current is UIControl || (current as? TakesSwipes)?.takesSwipes == true { return false }
                view = current.superview
            }
            return true
        }
    }
}

/// Decides within 2 points, as Telegram's does: mostly up or down fails it (the list scrolls), mostly to the left
/// fails it (the times), mostly to the right takes the touch, before the list's own pan and the sidebar's would.
final class SwipeToReplyRecognizer: UIGestureRecognizer {
    /// How far right of where it began the finger is; never left of it.
    private(set) var dx: CGFloat = 0
    private var origin = CGPoint.zero
    private var still: DispatchWorkItem?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard state == .possible else { return }
        guard numberOfTouches == 1, let touch = touches.first else { state = .failed; return }
        origin = touch.location(in: nil)
        // A finger held still is a long press, not a swipe: stand aside before the menu's press is due (0.32 s), which
        // would otherwise wait for this to fail until the finger lifts.
        let work = DispatchWorkItem { [weak self] in
            guard let self, state == .possible else { return }
            state = .failed
        }
        still = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let touch = touches.first else { return }
        let point = touch.location(in: nil)
        let x = point.x - origin.x, y = point.y - origin.y
        if state == .possible {
            if abs(y) > 2 && abs(y) > abs(x) * 2 || x < -2 && -x > abs(y) * 2 { state = .failed; return }
            guard x > 2, abs(y) * 2 < x else { return }
            dx = x
            state = .began
        } else if state == .began || state == .changed {
            dx = max(0, x)
            state = .changed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        state = state == .possible ? .failed : .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        state = state == .possible ? .failed : .cancelled
    }

    override func reset() {
        super.reset()
        still?.cancel()
        still = nil
        dx = 0
    }
}

/// A message bubble giving under a long press, as Telegram's: while the finger holds it shrinks by 15 points across (to
/// 0.7 at the least) over 0.2 s, about its middle; as the menu opens it springs back on Telegram's menu spring (mass 5,
/// stiffness 900, damping 104), and if the finger lets go first it eases back in 0.2 s.
struct PressShrink: ViewModifier {
    @Environment(\.chatTextActions) private var actions
    @State private var held = false
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .scaleEffect(held && width > 15 ? max(0.7, (width - 15) / width) : 1)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .environment(\.chatTextActions, actions.map { actions in
                var actions = actions
                actions.press = { press in
                    guard !Motion.reduced else { return }
                    switch press {
                    case .holding: withAnimation(.linear(duration: MenuPressRecognizer.shrink)) { held = true }
                    case .released: withAnimation(.easeOut(duration: 0.2)) { held = false }
                    case .opened: withAnimation(.interpolatingSpring(mass: 5, stiffness: 900, damping: 104)) { held = false }
                    }
                }
                return actions
            })
    }
}

/// Telegram's heartbeat under a ❤️: three beats a second apart, each a firm tap and a light one 0.2 s after.
@MainActor enum Heartbeat {
    static func play() {
        let firm = UIImpactFeedbackGenerator(style: .medium), soft = UIImpactFeedbackGenerator(style: .light)
        firm.prepare(); soft.prepare()
        for beat in 0..<3 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(beat)) { firm.impactOccurred() }
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(beat) + 0.2) { soft.impactOccurred() }
        }
    }
}
