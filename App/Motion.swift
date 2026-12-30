// 动效 token（时长、曲线、弹簧）与左右面板（侧栏与快捷面板）的跟手拖动。

import Observation
import SwiftUI
import UIKit

/// 动效原则：安静、短、跟手。反馈类不超过 160ms，结构类 240–340ms；
/// 系统打开「减弱动态效果」时一律直接到位。
enum Motion {
    static let quick = 0.16
    static let standard = 0.24
    static let collapse = 0.28
    static let emphasized = 0.34
    static let slow = 0.48
    /// 整个对话推开、露出侧栏。
    static let push = 0.4

    /// 滑行：抽屉、胶囊位移这类跟手之后落位的运动，iOS 式长尾减速。
    static let glide = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.32, y: 0.72), endControlPoint: UnitPoint(x: 0, y: 1))
    /// 标准缓动（Material 3 standard）。
    static let std = Animation.timingCurve(0.2, 0, 0, 1, duration: standard)
    /// 思考块、工具行这类大块的折叠展开。
    static let collapseCurve = Animation.timingCurve(0.645, 0.045, 0.355, 1, duration: collapse)
    /// 按压落位。
    static let pressSpring = Animation.spring(duration: 0.15, bounce: 0)
    /// 松手回弹：按压回到原大小时越过一点点。
    static let releaseSpring = Animation.spring(duration: 0.32, bounce: 0.45)
    /// 甩出去的面板：只有这里带一点回弹。
    static let fling = Spring(duration: 0.5, bounce: 0.15)
    /// 松手时快过它（点每秒）才算甩。
    static let minFlingVelocity: CGFloat = 50

    /// 系统「减弱动态效果」或「设置 › 性能」关了动效。
    static var reduced: Bool { PerformanceSettings.systemPrefersReducedMotion || PerformanceSettings.shared.reduceMotion }
}

/// 侧栏（左）和快捷面板（右）的打开进度，0 为关、1 为全开。
///
/// 手指拖动时直接改进度，松手或点按时由显示刷新逐帧推进，所以动画可以随时被
/// 下一根手指接住，从当时的位置继续跟手，不会先跳到终点。每帧只有读进度的小视图
/// 重算；外壳只读 `drawerShown` / `quickShown`，它们只在 0 和大于 0 之间切换时变化。
@MainActor @Observable
final class SidePanels {
    enum Side: Hashable { case drawer, quick }

    private(set) var drawer: CGFloat = 0
    private(set) var quick: CGFloat = 0
    private(set) var drawerShown = false
    private(set) var quickShown = false

    @ObservationIgnored private var runs: [Side: Run] = [:]
    @ObservationIgnored private let linkBox = LinkBox()

    private final class LinkBox {
        var link: CADisplayLink?
        deinit { link?.invalidate() }
    }

    private struct Run {
        let start: CFTimeInterval
        /// 已过的秒数 → 进度，以及是否结束。
        let step: (Double) -> (CGFloat, Bool)
    }

    func value(_ side: Side) -> CGFloat { side == .drawer ? drawer : quick }

    /// 按钮、遮罩：从当前位置滑到全开（侧栏 400ms，快捷面板 340ms）或全关（240ms）。
    func open(_ side: Side) {
        Self.dismissKeyboard()
        slide(side, to: 1, duration: side == .drawer ? Motion.push : Motion.emphasized)
    }

    func close(_ side: Side) { slide(side, to: 0, duration: Motion.standard) }

    /// 不要动画：新页面已经盖住，或从外部链接跳转。
    func snap(_ side: Side, open: Bool) {
        stop(side)
        put(side, open ? 1 : 0)
    }

    func dragBegan(_ side: Side) {
        stop(side)
        Self.dismissKeyboard()
    }

    /// `distance`：朝打开方向移动的点数。
    func dragMoved(_ side: Side, by distance: CGFloat, width: CGFloat) {
        guard width > 0 else { return }
        put(side, value(side) + distance / width)
    }

    /// `velocity`：朝打开方向每秒多少点。甩了就按方向落位并接住手指的速度，否则看过没过一半。
    func dragEnded(_ side: Side, velocity: CGFloat, width: CGFloat) {
        if abs(velocity) >= Motion.minFlingVelocity, width > 0 {
            fling(side, to: velocity > 0 ? 1 : 0, velocity: velocity / width)
        } else if value(side) >= 0.5 {
            slide(side, to: 1, duration: Motion.emphasized)
        } else {
            slide(side, to: 0, duration: Motion.standard)
        }
    }

    private func put(_ side: Side, _ raw: CGFloat) {
        let next = min(max(raw, 0), 1)
        switch side {
        case .drawer:
            if drawer != next { drawer = next }
            if drawerShown != (next > 0) { drawerShown = next > 0 }
        case .quick:
            if quick != next { quick = next }
            if quickShown != (next > 0) { quickShown = next > 0 }
        }
    }

    private func slide(_ side: Side, to target: CGFloat, duration: Double) {
        stop(side)
        let from = value(side)
        guard from != target else { return }
        guard !Motion.reduced else { put(side, target); return }
        run(side) { elapsed in
            let progress = min(elapsed / duration, 1)
            return (from + (target - from) * CGFloat(Motion.glide.value(at: progress)), progress >= 1)
        }
    }

    /// `velocity`：进度每秒（手指速度除以面板宽度）。
    private func fling(_ side: Side, to target: CGFloat, velocity: CGFloat) {
        stop(side)
        guard !Motion.reduced else { put(side, target); return }
        let from = value(side)
        let distance = Double(target - from)
        let speed = Double(velocity)
        run(side) { elapsed in
            let position = from + CGFloat(Motion.fling.value(target: distance, initialVelocity: speed, time: elapsed))
            // 到了终点就停：回弹只塑造到达的那一下，面板不会越出屏幕边。
            let arrived = target > from ? position >= target : position <= target
            return arrived || elapsed > 2 ? (target, true) : (position, false)
        }
    }

    private func run(_ side: Side, _ step: @escaping (Double) -> (CGFloat, Bool)) {
        runs[side] = Run(start: CACurrentMediaTime(), step: step)
        guard linkBox.link == nil else { return }
        let ticker = FrameTicker { [weak self] link in
            guard let self else { link.invalidate(); return }
            MainActor.assumeIsolated { self.tick(link.targetTimestamp) }
        }
        let link = CADisplayLink(target: ticker, selector: #selector(FrameTicker.step(_:)))
        link.preferredFrameRateRange = PerformanceSettings.shared.panelFrameRange
        link.add(to: .main, forMode: .common)
        linkBox.link = link
    }

    private func tick(_ now: CFTimeInterval) {
        for (side, run) in runs {
            let (value, done) = run.step(max(0, now - run.start))
            put(side, value)
            if done { runs[side] = nil }
        }
        if runs.isEmpty { stopLink() }
    }

    private func stop(_ side: Side) {
        runs[side] = nil
        if runs.isEmpty { stopLink() }
    }

    private func stopLink() {
        linkBox.link?.invalidate()
        linkBox.link = nil
    }

    static func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

private final class FrameTicker: NSObject {
    private let action: (CADisplayLink) -> Void
    init(_ action: @escaping (CADisplayLink) -> Void) { self.action = action }
    @objc func step(_ link: CADisplayLink) { action(link) }
}

/// 面板按进度从屏外滑入：多走 24 点，圆角和阴影也一起藏到屏外。
struct PanelSlide: ViewModifier {
    let panels: SidePanels
    let side: SidePanels.Side
    let width: CGFloat

    func body(content: Content) -> some View {
        let hidden = (1 - panels.value(side)) * (width + 24)
        content.offset(x: side == .drawer ? -hidden : hidden)
    }
}

/// 对话是压在侧栏上面的一张卡片：打开侧栏时整张往右推开，缩到 0.96，露出圆角，压暗；点它就关上。
/// 快捷面板拉出时它只顺着挪开一点（面板位移的 14%）。
struct PushedPage: ViewModifier {
    let panels: SidePanels
    /// 推开多远；侧栏停靠在旁边（iPad）时是 0。
    let travel: CGFloat
    let quickWidth: CGFloat
    /// 卡片要盖到屏幕边，安全区也算在内。
    let insets: EdgeInsets
    let label: String
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let open = travel > 0 ? panels.drawer : 0
        content
            .overlay {
                if travel > 0, panels.drawerShown {
                    Color.black.opacity((scheme == .dark ? 0.5 : 0.42) * open)
                        .padding(EdgeInsets(top: -insets.top, leading: -insets.leading, bottom: -insets.bottom, trailing: -insets.trailing))
                        .contentShape(Rectangle())
                        .onTapGesture(perform: close)
                        .accessibilityLabel(label)
                        .accessibilityAddTraits(.isButton)
                }
            }
            .clipShape(CardEdge(radius: min(1, open * 4) * 55, insets: insets, on: open > 0))
            .overlay {
                // In the dark the card and the sidebar are both near black: a fine light edge tells them apart.
                if open > 0, scheme == .dark {
                    CardEdge(radius: min(1, open * 4) * 55, insets: insets, on: true).stroke(.white.opacity(0.13 * open), lineWidth: 1).allowsHitTesting(false)
                }
            }
            .background {
                if open > 0 {
                    CardEdge(radius: min(1, open * 4) * 55, insets: insets, on: true).fill(ChatColors.chat)
                        .shadow(color: .black.opacity(0.22 * open), radius: 22, x: -4)
                }
            }
            // Drawn smaller, laid out as it was: a page that knew it was scaled would no longer reach under the status
            // bar and the home indicator, and the list would be laid out again on every frame.
            .modifier(CardScale(scale: 1 - 0.04 * open).ignoredByLayout())
            .offset(x: open * travel - (Motion.reduced ? 0 : 0.14 * panels.quick * quickWidth))
    }
}

/// 从左边中点缩小。
private struct CardScale: GeometryEffect {
    let scale: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 0, y: size.height / 2).scaledBy(x: scale, y: scale).translatedBy(x: 0, y: -size.height / 2))
    }
}

/// 卡片的边：连安全区在内的整屏圆角矩形。没推开时大到裁不着任何东西。
private struct CardEdge: Shape {
    let radius: CGFloat
    let insets: EdgeInsets
    let on: Bool

    func path(in rect: CGRect) -> Path {
        guard on else { return Path(rect.insetBy(dx: -4000, dy: -4000)) }
        let full = CGRect(x: rect.minX - insets.leading, y: rect.minY - insets.top,
                          width: rect.width + insets.leading + insets.trailing, height: rect.height + insets.top + insets.bottom)
        return Path(roundedRect: full, cornerRadius: radius, style: .continuous)
    }
}

/// 侧栏在卡片推开时从上往下一行行显出来。只有一块渐变盖着往下移，不逐行重画。
struct SidebarReveal: ViewModifier {
    let panels: SidePanels

    func body(content: Content) -> some View {
        let open = panels.drawer
        content
            .offset(x: -26 * (1 - open))
            .overlay {
                if open < 1 {
                    GeometryReader { box in
                        let fade: CGFloat = 220, height = box.size.height
                        VStack(spacing: 0) {
                            LinearGradient(colors: [ChatColors.sidebar.opacity(0), ChatColors.sidebar], startPoint: .top, endPoint: .bottom).frame(height: fade)
                            ChatColors.sidebar.frame(height: height + fade)
                        }
                        .offset(y: open * (height + fade) - fade)
                    }
                    .ignoresSafeArea().allowsHitTesting(false)
                }
            }
    }
}

/// 左滑看时间：整列消息往左挪开多少，右边露出每条是几点说的；松手弹回。
@MainActor @Observable
final class TimesPeek {
    static let shared = TimesPeek()
    private(set) var shift: CGFloat = 0
    /// 正在看：各行这时才画自己的时间。
    private(set) var shown = false

    func began() {
        shown = true
        FeatureUse.note("message_times")
    }

    func moved(_ pull: CGFloat) { shift = Self.give(pull) }

    func ended() {
        withAnimation(Motion.reduced ? nil : .spring(duration: 0.32, bounce: 0)) { shift = 0 } completion: { [self] in
            if shift == 0 { shown = false }
        }
    }

    /// 越拉越紧：手指走 50 点挪开 48，走 170 点挪开 90，到不了 100。左滑看时间和右滑回复是同一种手感。
    static func give(_ pull: CGFloat) -> CGFloat { 100 * (1 - exp(-max(0, pull) / 75)) }
}

/// 整列消息跟着 `TimesPeek` 挪。
struct TimesShift: ViewModifier {
    func body(content: Content) -> some View { content.offset(x: -TimesPeek.shared.shift) }
}

/// 一条消息的时间，平时在屏幕右边外面。
struct MessageTime: View {
    let at: Date

    var body: some View {
        if TimesPeek.shared.shown {
            Color.clear
                .overlay(alignment: .trailing) {
                    Text(verbatim: at.formatted(date: .omitted, time: .shortened))
                        .font(.footnote).monospacedDigit().foregroundStyle(ChatColors.muted).lineLimit(1).fixedSize()
                        .frame(width: 70, alignment: .trailing).offset(x: 94)
                        .accessibilityIdentifier("messageTime")
                }
                // 比屏幕还高的回复，时间跟着露在屏幕上的那一段，不留在整条的正中间。
                .visualEffect { label, row in
                    label.offset(y: Self.middle(of: row.size.height, seen: row.bounds(of: .scrollView)) - row.size.height / 2)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    /// 一行里看得见的那一段的正中间，从这行的顶上量。[seen] 是滚动区在这一行里的位置；顶栏和输入框盖住的不算。
    nonisolated static func middle(of height: CGFloat, seen: CGRect?) -> CGFloat {
        guard let seen else { return height / 2 }
        let top = max(0, seen.minY + 130), bottom = min(height, seen.maxY - 110)
        // 整行都在里面，或露出来的太少：还是这一行的正中间。
        guard bottom - top > 20 else { return height / 2 }
        return (top + bottom) / 2
    }
}

/// 面板后面的遮罩：深浅随进度变化，点一下关上。
struct PanelScrim: View {
    let panels: SidePanels
    let side: SidePanels.Side
    let label: String
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Color.black.opacity((scheme == .dark ? 0.48 : 0.32) * panels.value(side))
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture(perform: close)
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
    }
}

/// 聊天里自己要用左右拖动的一块（直接在对话里用的应用）：手指落在上面时不拉出侧栏。
@MainActor protocol TakesSwipes: UIView { var takesSwipes: Bool { get } }

/// 聊天上的左右滑：右滑把对话推开、露出侧栏（气泡上的右滑是回复，见 `SwipeToReply`），左滑看每条的时间。
/// 有面板开着时两个方向都归这块面板，同一根手指可以来回拉，松手按速度或位置落位。
///
/// 手势挂在窗口上，只在没有弹层盖着时接触点。竖向为主的移动交给列表滚动；
/// 手指下的横向滚动内容（代码块、表格）还能朝这个方向滚时让给它；开关、滑块、
/// 分段控件和正在编辑的文字不抢。一旦开始，这根手指不再交给别的手势。
struct SidePanelSwipe: UIViewRepresentable {
    /// 按住说话时手指往左滑去 ✏️、✕，不能拉出面板。
    @MainActor static var paused = false
    let panels: SidePanels
    /// 聊天在最上面（没有推入的页面）。
    let active: Bool
    /// 右滑能拉出侧栏。
    let drawer: Bool
    /// 左滑能看时间；正在回复某一条时，左右滑都没有。手势开始时才问，外壳不为它重画。
    let times: () -> Bool
    let replying: () -> Bool
    let drawerWidth: CGFloat
    let quickWidth: CGFloat

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Surface, context: Context) { view.config = self }

    final class Surface: UIView, UIGestureRecognizerDelegate {
        var config: SidePanelSwipe?
        private enum Owner { case panel(SidePanels.Side), times }
        private var owner: Owner?
        private var applied: CGFloat = 0
        /// 最近一次移动的时刻。手指停住再抬起时，系统报的仍是停住前的速度；
        /// 100ms 内没动过就当速度为零。
        private var lastMove: CFTimeInterval = 0
        private weak var touchView: UIView?
        /// 手指落下的位置。系统的平移量从识别成立那一刻才开始算，前面那段判定距离
        /// 会丢掉，面板就落后手指一截；按落点算，面板一开始就贴着手指。
        private var start: CGPoint = .zero
        private lazy var pan: UIPanGestureRecognizer = {
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handle(_:)))
            recognizer.delegate = self
            recognizer.maximumNumberOfTouches = 1
            return recognizer
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            pan.view?.removeGestureRecognizer(pan)
            window?.addGestureRecognizer(pan)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let config, config.active, window?.rootViewController?.presentedViewController == nil,
                  bounds.contains(touch.location(in: self)) else { return false }
            let panels = config.panels
            guard panels.drawerShown || panels.quickShown || !config.replying() else { return false }
            touchView = touch.view
            start = touch.location(in: self)
            return true
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === pan else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
            owner = nil
            guard let config, !SidePanelSwipe.paused else { return false }
            let point = pan.location(in: self)
            var move = CGPoint(x: point.x - start.x, y: point.y - start.y)
            if move == .zero { move = pan.velocity(in: self) }
            guard abs(move.x) > abs(move.y), !touchIsOnControl else { return false }
            let panels = config.panels
            if panels.drawerShown { owner = .panel(.drawer) }
            else if panels.quickShown { owner = .panel(.quick) }
            else if move.x > 0, config.drawer, !contentScrolls(right: true) { owner = .panel(.drawer) }
            else if move.x < 0, config.times(), !contentScrolls(right: false) { owner = .times }
            return owner != nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }

        private var touchIsOnControl: Bool {
            var view = touchView
            while let current = view {
                if current is UIControl || current is UITextSelectionHandleView { return true }
                if let own = current as? TakesSwipes, own.takesSwipes { return true }
                if let text = current as? UITextView, text.isFirstResponder || text.selectedRange.length > 0 { return true }
                view = current.superview
            }
            return false
        }

        /// 手指下有能朝这个方向滚动的横向内容：手指向右时内容还能往回滚，向左时还能往后滚。
        private func contentScrolls(right: Bool) -> Bool {
            var view = touchView
            while let current = view {
                if let scroll = current as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 1 {
                    let inset = scroll.adjustedContentInset
                    let offset = scroll.contentOffset.x + inset.left
                    let end = scroll.contentSize.width + inset.left + inset.right - scroll.bounds.width
                    if right ? offset > 0.5 : offset < end - 0.5 { return true }
                }
                view = current.superview
            }
            return false
        }

        @objc private func handle(_ pan: UIPanGestureRecognizer) {
            guard let config, let owner else { return }
            let x = pan.location(in: self).x - start.x
            guard case .panel(let side) = owner else { return peek(pan.state, pull: -x) }
            let width = side == .drawer ? config.drawerWidth : config.quickWidth
            let sign: CGFloat = side == .drawer ? 1 : -1
            switch pan.state {
            case .began:
                config.panels.dragBegan(side)
                config.panels.dragMoved(side, by: sign * x, width: width)
                applied = x
                lastMove = CACurrentMediaTime()
            case .changed:
                if x != applied { lastMove = CACurrentMediaTime() }
                config.panels.dragMoved(side, by: sign * (x - applied), width: width)
                applied = x
            case .ended:
                let held = CACurrentMediaTime() - lastMove > 0.1
                config.panels.dragEnded(side, velocity: held ? 0 : sign * pan.velocity(in: self).x, width: width)
                self.owner = nil
            case .cancelled, .failed:
                // 系统收走了手指（比如边缘手势）：没有「甩」，只看拉到了哪儿。
                config.panels.dragEnded(side, velocity: 0, width: width)
                self.owner = nil
            default:
                break
            }
        }

        private func peek(_ state: UIGestureRecognizer.State, pull: CGFloat) {
            switch state {
            case .began: TimesPeek.shared.began(); TimesPeek.shared.moved(pull)
            case .changed: TimesPeek.shared.moved(pull)
            case .ended, .cancelled, .failed: TimesPeek.shared.ended(); owner = nil
            default: break
            }
        }
    }
}

/// 按压反馈：按住缩到 0.97，松手弹回并略微越过原大小。滚动列表里系统会先等一下
/// 再显示按下，划过去不会闪。减弱动态效果时不缩放。
struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && !Motion.reduced ? scale : 1)
            .animation(configuration.isPressed ? Motion.pressSpring : Motion.releaseSpring, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressableStyle {
    static var pressable: PressableStyle { PressableStyle() }
}

/// 滑进来的面板的底：移动时是不透明的面（移动中的模糊每帧都要重采样背后），停稳后
/// 120ms 内透出毛玻璃。
struct SlidingGlass<S: Shape>: View {
    let panels: SidePanels
    let side: SidePanels.Side
    let shape: S
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var solid

    var body: some View {
        let atRest = panels.value(side) >= 1 && !solid && PerformanceSettings.shared.blur
        // Leaving rest is instant: a translucent panel moving over a moving chat smears it.
        // Only arriving eases the glass in, the blur appearing behind a still-opaque fill.
        ZStack {
            shape.fill(.regularMaterial).opacity(atRest ? 1 : 0)
            shape.fill(ChatColors.page.opacity(atRest ? (scheme == .dark ? 0.86 : 0.82) : 1))
        }
        .animation(atRest ? .easeOut(duration: 0.12) : nil, value: atRest)
        .allowsHitTesting(false)
    }
}
