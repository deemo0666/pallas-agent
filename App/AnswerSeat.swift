// 聊天怎么动：一个圆点贯穿一问一答，没有哪样东西凭空冒出来。输入框变成你的气泡；气泡下面的圆点表示读到了；
// 圆点飞到回答的人那里，变成三个点（在想）或这一步的小条（在做），再长成回答。房间里几个成员接，圆点就分成几个。
// 时间量自 Claude Duet（iPhone，2026-12-23），和 Mac 版 `ui/motion.js` 是同一套。
//
// 页面先画成最后的样子，飞的东西画在上面一层（`ChatStage`）：跳过、中断都不留痕迹。

import SwiftUI
import UIKit

extension Motion {
    /// 发出：输入框收成气泡。
    static let sendResponse = 0.39
    /// 圆点飞过去，气泡在它离得够近时张开。
    static let flyResponse = 0.35
    static let opensAt = 0.23
    /// 一个圆点分成几个。
    static let split = 0.21
    /// 气泡、小条张开和改变宽度。
    static let seatGrow = Animation.spring(response: 0.28, dampingFraction: 1)
    static let seatPop = Animation.spring(response: 0.25, dampingFraction: 0.8)
    /// 模型一直没动静时，圆点等多久换成三个点。
    static let patience = 2.4

    /// iOS 的弹簧（response、dampingFraction）从 0 到 1 走到哪里。
    static func spring(_ t: Double, response: Double, damping: Double = 1) -> Double {
        guard t > 0 else { return 0 }
        let w = 2 * Double.pi / response
        if damping >= 1 { return 1 - (1 + w * t) * exp(-w * t) }
        let d = w * (1 - damping * damping).squareRoot()
        return 1 - exp(-damping * w * t) * (cos(d * t) + damping * w / d * sin(d * t))
    }
}

// MARK: - 飞在上面的一层

/// Draws what is on its way over the chat and its composer: the message leaving the composer, the dots flying to who
/// answers. Each frame asks where both ends are now, so the list may glide and the keyboard go down meanwhile.
@MainActor
final class ChatStage {
    static let shared = ChatStage()

    /// The layers over the screens that show a conversation or a room. The one put up last is on top.
    private struct Layer { weak var view: UIView? }
    private var layers: [Layer] = []
    private var canvas: UIView? { layers.last { $0.view?.window != nil }?.view }

    fileprivate func put(_ layer: UIView) {
        layers.removeAll { $0.view == nil || $0.view === layer }
        layers.append(Layer(view: layer))
    }

    private struct Ghost {
        let words: String
        let bar: CGRect
        let field: CGRect
        let view: UIView
        let label: UIView
        var start: CFTimeInterval
        weak var mark: UIView?
        var landed: [() -> Void]
        var over = false
    }

    private struct Ball {
        let view: UIView
        weak var seat: UIView?
        let into: CGFloat
        let offset: CGFloat
        let start: CFTimeInterval
        let wait: Double
        let scale: CGFloat
        var from: CGPoint
    }

    private var ghost: Ghost?
    private var balls: [Ball] = []
    /// The bubble of the message sent last, whose lower corner the dot hangs under.
    private weak var said: UIView?
    private var link: CADisplayLink?

    private final class Target: NSObject {
        @MainActor @objc func step(_ link: CADisplayLink) { ChatStage.shared.step() }
    }

    /// Where the dot hangs, from the bubble's lower right corner.
    static let hang = CGSize(width: -12, height: 13)

    // MARK: The message

    /// Whether the message that says [text] is still on its way.
    func carries(_ text: String) -> Bool { ghost.map { !$0.over && $0.words == text } ?? false }

    /// The message's bubble is in the chat, at [mark]: the composer turns into it. False when nothing can be shown.
    func send(_ words: String, picture: UIImage, bar: CGRect, field: CGRect, to mark: UIView, landed: @escaping () -> Void) -> Bool {
        guard let canvas, canvas.window != nil, mark.window === canvas.window else { return false }
        end(ghost: true)
        let origin = canvas.convert(CGPoint.zero, to: nil)
        let view = UIView()
        view.backgroundColor = UIColor(ChatColors.user)
        view.layer.cornerCurve = .continuous
        view.clipsToBounds = true
        let label = UIImageView(image: picture)
        view.addSubview(label)
        canvas.addSubview(view)
        ghost = Ghost(words: words, bar: bar.offsetBy(dx: -origin.x, dy: -origin.y), field: field.offsetBy(dx: -origin.x, dy: -origin.y),
                      view: view, label: label, start: CACurrentMediaTime(), mark: mark, landed: [landed])
        said = mark
        run(for: Motion.sendResponse * 1.6)
        step()
        return true
    }

    /// The row was made anew on the way (a room's answer brings the message back as its own): it takes over.
    func join(_ words: String, mark: UIView, landed: @escaping () -> Void) {
        guard ghost?.words == words else { landed(); return }
        ghost?.mark = mark
        ghost?.landed.append(landed)
        said = mark
    }

    /// The bubble the dot belongs under.
    func anchor(_ mark: UIView) { said = mark }
    func isAnchored(_ mark: UIView) -> Bool { said === mark }

    // MARK: The dots

    /// Sends a dot from under the person's message to [seat], [into] points from its left end. With several at once,
    /// one dot parts into [count] first. The time until the bubble may open around it; nil when there is nothing to
    /// fly from.
    func fly(to seat: UIView, into: CGFloat, color: Color, index: Int = 0, count: Int = 1) -> Double? {
        guard !Motion.reduced, let canvas, canvas.window != nil, seat.window === canvas.window,
              let said, Self.list(of: said) === Self.list(of: seat), let from = place(said), canvas.bounds.insetBy(dx: -20, dy: -60).contains(CGPoint(x: from.maxX, y: from.maxY)) else { return nil }
        // The message itself lands first.
        let hold = ghost.map { max(0, $0.start + Motion.sendResponse * 1.15 - CACurrentMediaTime()) } ?? 0
        let wait = hold + (count > 1 ? Motion.split : 0)
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        view.layer.cornerRadius = 5
        let own = UIColor(color == .accentColor ? ThemeColors.shared.accent : color)
        view.backgroundColor = count > 1 ? UIColor(ThemeColors.shared.accent) : own
        canvas.addSubview(view)
        let small: CGFloat = count > 1 ? 0.6 : 0.7
        view.transform = CGAffineTransform(scaleX: 0.7, y: 0.7)
        view.isHidden = hold > 0
        if count > 1 {
            UIView.animate(withDuration: Motion.split, delay: hold, options: [.curveEaseOut]) { view.backgroundColor = own }
        }
        balls.append(Ball(view: view, seat: seat, into: into, offset: (CGFloat(index) - CGFloat(count - 1) / 2) * (count > 1 ? 11 : 0),
                          start: CACurrentMediaTime() + hold, wait: count > 1 ? Motion.split : 0, scale: small,
                          from: CGPoint(x: from.maxX + Self.hang.width, y: from.maxY + Self.hang.height)))
        run(for: wait + Motion.opensAt + 0.4)
        step()
        return wait + Motion.opensAt
    }

    /// The list something is in. A room lies over the conversation, which stays: a dot flies within one of them.
    private static func list(of view: UIView) -> UIScrollView? {
        var above = view.superview
        while let one = above { if let list = one as? UIScrollView { return list }; above = one.superview }
        return nil
    }

    // MARK: Each frame

    /// Where a view is on the canvas right now, with whatever scrolls or slides it.
    private func place(_ view: UIView) -> CGRect? {
        guard let canvas, view.window != nil, view.window === canvas.window else { return nil }
        let layer = view.layer.presentation() ?? view.layer, root = canvas.layer.presentation() ?? canvas.layer
        return layer.convert(layer.bounds, to: root)
    }

    private func step() {
        let now = CACurrentMediaTime()
        if var ghost {
            let t = now - ghost.start, p = Motion.spring(t, response: Motion.sendResponse)
            if let goal = ghost.mark.flatMap(place) {
                func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * p }
                let frame = CGRect(x: mix(ghost.bar.minX, goal.minX), y: mix(ghost.bar.minY, goal.minY),
                                   width: mix(ghost.bar.width, goal.width), height: mix(ghost.bar.height, goal.height))
                ghost.view.frame = frame
                ghost.view.layer.cornerRadius = min(frame.height / 2, mix(22, 20))
                ghost.view.alpha = min(1, 0.35 + t / 0.07 * 0.65)
                ghost.label.frame.origin = CGPoint(x: mix(ghost.field.minX - ghost.bar.minX - 16, 0), y: mix(ghost.field.midY - ghost.bar.minY - ghost.label.bounds.height / 2, 0))
            }
            if t > Motion.sendResponse * 1.35, !ghost.over {
                // The row shows itself first; this goes once it surely does.
                ghost.over = true
                ghost.landed.forEach { $0() }
                ghost.landed = []
            }
            self.ghost = ghost
            if t > Motion.sendResponse * 1.6 { end(ghost: true) }
        }
        for index in balls.indices {
            let ball = balls[index], t = now - ball.start
            guard t >= 0, let seat = ball.seat.flatMap(place) else { continue }
            ball.view.isHidden = false
            if let said, let bubble = place(said) { balls[index].from = CGPoint(x: bubble.maxX + Self.hang.width, y: bubble.maxY + Self.hang.height) }
            let from = balls[index].from
            let apart = ball.wait > 0 ? CGFloat(1 - pow(1 - min(1, t / ball.wait), 3)) : 0
            let p = CGFloat(Motion.spring(t - ball.wait, response: Motion.flyResponse, damping: 0.9))
            let start = from.x + ball.offset * apart
            ball.view.center = CGPoint(x: start + (seat.minX + ball.into - start) * p, y: from.y + (seat.midY - from.y) * p)
            let size = 0.7 + (ball.scale - 0.7) * apart
            ball.view.transform = CGAffineTransform(scaleX: size + (1 - size) * p, y: size + (1 - size) * p)
            ball.view.alpha = CGFloat(1 - max(0, min(1, (t - ball.wait - Motion.opensAt - 0.09) / 0.12)))
        }
        balls.removeAll { ball in
            guard now - ball.start > ball.wait + Motion.opensAt + 0.24 else { return false }
            ball.view.removeFromSuperview()
            return true
        }
        if ghost == nil, balls.isEmpty { link?.invalidate(); link = nil }
    }

    private func run(for duration: Double) {
        MotionPace.shared.hold(duration)
        guard link == nil else { return }
        let link = CADisplayLink(target: Target(), selector: #selector(Target.step(_:)))
        link.preferredFrameRateRange = PerformanceSettings.shared.panelFrameRange
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func end(ghost: Bool) {
        self.ghost?.landed.forEach { $0() }
        self.ghost?.view.removeFromSuperview()
        self.ghost = nil
    }

    /// The screen went away or to the back: everything shows where it stands.
    func settle() {
        end(ghost: true)
        balls.forEach { $0.view.removeFromSuperview() }
        balls = []
        link?.invalidate()
        link = nil
    }
}

/// Over a screen with a chat: what `ChatStage` draws on. Touches go through.
struct ChatStageLayer: UIViewRepresentable {
    func makeUIView(context: Context) -> Canvas { Canvas() }
    func updateUIView(_ canvas: Canvas, context: Context) {}

    final class Canvas: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            accessibilityElementsHidden = true
            NotificationCenter.default.addObserver(self, selector: #selector(left), name: UIApplication.willResignActiveNotification, object: nil)
        }
        required init?(coder: NSCoder) { nil }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { ChatStage.shared.put(self) } else { ChatStage.shared.settle() }
        }
        @objc private func left() { ChatStage.shared.settle() }
    }
}

/// Says where something is: a plain view as large as what it stands behind.
struct StageMark: UIViewRepresentable {
    let ready: (UIView) -> Void

    func makeUIView(context: Context) -> Mark {
        let mark = Mark()
        mark.isUserInteractionEnabled = false
        mark.ready = ready
        return mark
    }
    func updateUIView(_ mark: Mark, context: Context) { mark.ready = ready }

    final class Mark: UIView {
        var ready: ((UIView) -> Void)?
        private var told = false
        /// In the window and laid out: its place is known.
        override func layoutSubviews() {
            super.layoutSubviews()
            guard !told, window != nil, bounds.width > 0 else { return }
            told = true
            // Its own row is still being put in place in this pass.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                ready?(self)
            }
        }
    }
}

// MARK: - 等人回答的圆点

/// Under the lower right corner of the person's last message: it was read, and nobody has started to answer. It
/// breathes, and takes no room.
struct BeatDot: View {
    var delay = 0.0
    @State private var shown = false

    var body: some View {
        TimelineView(.animation(minimumInterval: PerformanceSettings.shared.frameInterval(1 / 30), paused: Motion.reduced || !shown)) { context in
            let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.5) / 2.5
            // 1 at both ends, 0 in the middle.
            let x = Motion.reduced ? 1 : (1 + cos(2 * .pi * t)) / 2
            Circle().fill(.tint).frame(width: 10, height: 10).scaleEffect(0.46 + 0.24 * x).opacity(0.4 + 0.6 * x)
        }
        .scaleEffect(shown ? 1 : 0)
        .task {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            withAnimation(Motion.reduced ? nil : Motion.seatPop) { shown = true }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

// MARK: - 回答开始的地方

/// What an answer starts as.
enum SeatState: Equatable {
    /// Read, nobody has begun: only the dot under the message (`BeatDot`).
    case waiting
    case thinking
    /// A step under way, in a pill: its picture (an SF Symbol) and what it does.
    case step(symbol: String, words: String)
    /// Between two steps, or at something without a picture of its own: the dot at work.
    case between(words: String)

    var words: String? {
        switch self {
        case .step(_, let words), .between(let words): words
        default: nil
        }
    }
}

/// Three dots in a bubble while it thinks, a pill with the step while it works. The dot under the person's message
/// flies here first and the bubble opens around it. As tall as the answer's first line, so the words take its place
/// without moving anything.
struct AnswerSeat: View {
    let state: SeatState
    let font: Font
    var color: Color = .accentColor
    /// Which of the dots comes here when several members take the message up at once.
    var index = 0
    var count = 1
    /// Whether the dot comes from the message; else the seat opens on its own.
    var flies = true
    @State private var mark: UIView?
    @State private var shown: SeatState?
    @State private var opening = false

    /// As wide as the three dots with their margins: the answer's bubble grows from this.
    static let dots: CGFloat = 15 * 2 + 7.5 * 3 + 3.5 * 2
    private static let narrow: CGFloat = 24

    var body: some View {
        ZStack(alignment: .leading) {
            // One line of the answer, for the height.
            Text(verbatim: " ").font(font).padding(.vertical, 9).hidden()
            if let shown {
                ground(shown)
                    .transition(.modifier(active: SeatOpening(width: Self.narrow), identity: SeatOpening(width: nil)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .leading) { StageMark { mark = $0; begin() } }
        .onChange(of: state) { _, _ in begin() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.words ?? String(localized: "正在回复"))
        .accessibilityHidden(state == .waiting)
        .accessibilityIdentifier(state.words == nil ? "typingDots" : "answerStep")
    }

    private func begin() {
        guard state != .waiting, !opening else { return }
        if shown != nil {
            withAnimation(Motion.reduced ? nil : Motion.seatGrow) { shown = state }
            return
        }
        guard let mark else { return }
        opening = true
        let wait = flies ? ChatStage.shared.fly(to: mark, into: state.words == nil ? 20 : 23, color: color, index: index, count: count) : nil
        Task { @MainActor in
            if let wait { try? await Task.sleep(for: .seconds(wait)) }
            withAnimation(Motion.reduced ? nil : Motion.seatGrow) { shown = state }
            opening = false
        }
    }

    @ViewBuilder private func ground(_ state: SeatState) -> some View {
        let words = state.words
        ZStack(alignment: .leading) {
            if let words {
                HStack(spacing: 8) {
                    ZStack {
                        if case .step(let symbol, _) = state {
                            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(ChatColors.muted)
                                .id(symbol).transition(.scale(scale: 0.4).combined(with: .opacity))
                        } else {
                            OrbGlyph(color: color).transition(.scale(scale: 0.4).combined(with: .opacity))
                        }
                    }.frame(width: 18, height: 18)
                    Text(verbatim: words).font(.subheadline).foregroundStyle(ChatColors.secondary).lineLimit(1).truncationMode(.tail)
                        .id(words)
                        .transition(.asymmetric(insertion: .offset(y: 9).combined(with: .opacity), removal: .offset(y: -8).combined(with: .opacity)))
                }
                .padding(.leading, 13).padding(.trailing, 15)
                .transition(.opacity)
            } else {
                HopDots().padding(.horizontal, 15).transition(.opacity)
            }
        }
        .frame(maxHeight: .infinity)
        .background {
            Capsule().fill(ChatColors.said).opacity(words == nil ? 1 : 0)
            Capsule().strokeBorder(ChatColors.line, lineWidth: 1).opacity(words == nil ? 0 : 1)
        }
        .clipShape(Capsule())
    }
}

/// The bubble opens from its left end.
private struct SeatOpening: ViewModifier, Animatable {
    /// How wide it shows; nil for all of it.
    let width: CGFloat?

    func body(content: Content) -> some View {
        content.opacity(width == nil ? 1 : 0.6)
            .mask(alignment: .leading) {
                if let width { Capsule().frame(width: width) } else { Capsule() }
            }
    }
}

// MARK: - 整段到的回答（房间）

/// An answer that comes whole: its first bubble opens from the size of the three dots, the words show from the top line
/// down, and the bubbles after it follow.
struct ArrivingPiece: ViewModifier {
    enum Part { case words, bubble }
    let part: Part
    /// Settled when the bubble is made: a bubble never changes from one kind to the other.
    let plays: Bool
    let first: Bool
    let delay: Double
    let lines: Int
    @State private var progress: CGFloat

    init(_ part: Part, plays: Bool, first: Bool, delay: Double, lines: Int) {
        self.part = part; self.plays = plays; self.first = first; self.delay = delay; self.lines = lines
        _progress = State(initialValue: !plays || Motion.reduced ? 1 : 0)
    }

    /// How long the words of [lines] lines take to show.
    static func reading(_ lines: Int) -> Double { min(0.62, 0.17 + 0.045 * Double(lines)) }

    /// The shape and the mask stay on when the motion is over, wider than what they hold: taking them off would make the
    /// bubble anew, and its words would show a second time.
    @ViewBuilder func body(content: Content) -> some View {
        if !plays { content } else {
            Group {
                switch part {
                case .words: content.mask { Unveiling(progress: progress) }
                case .bubble:
                    if first { content.clipShape(OpeningBubble(progress: progress)) }
                    else { content.opacity(progress).offset(y: 6 * (1 - progress)) }
                }
            }
            .onAppear {
                guard progress < 1 else { return }
                withAnimation(part == .words ? .easeOut(duration: Self.reading(lines)).delay(delay + 0.06) : Motion.seatGrow.delay(delay)) { progress = 1 }
            }
        }
    }

    private struct OpeningBubble: Shape {
        var progress: CGFloat
        var animatableData: CGFloat { get { progress } set { progress = newValue } }
        func path(in rect: CGRect) -> Path {
            guard progress < 1 else { return Path(rect.insetBy(dx: -60, dy: -60)) }
            let from = CGSize(width: min(AnswerSeat.dots, rect.width), height: min(38, rect.height))
            let size = CGSize(width: from.width + (rect.width - from.width) * progress, height: from.height + (rect.height - from.height) * progress)
            return Path(roundedRect: CGRect(origin: rect.origin, size: size), cornerRadius: 20, style: .continuous)
        }
    }

    private struct Unveiling: View, Animatable {
        var progress: CGFloat
        var animatableData: CGFloat { get { progress } set { progress = newValue } }
        var body: some View {
            GeometryReader { geometry in
                // How far down the words show, and the soft edge under it.
                let edge: CGFloat = 44, all = geometry.size.height + edge, y = all * progress - edge
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: max(0, y / all)),
                                       .init(color: .black.opacity(progress >= 1 ? 1 : y < 0 ? 1 + y / edge : 1), location: max(0, y / all)),
                                       .init(color: progress >= 1 ? .black : .clear, location: max(0.001, (y + edge) / all))],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: all)
            }
            .padding(progress >= 1 ? -60 : -4)
        }
    }
}

/// The place an answer takes grows with it, from the height of the three dots: at the end of a room what is above glides
/// up and what is below stays where it is.
struct OpeningPlace: ViewModifier {
    let plays: Bool
    @State private var progress: CGFloat

    init(plays: Bool) {
        self.plays = plays
        _progress = State(initialValue: !plays || Motion.reduced ? 1 : 0)
    }

    @ViewBuilder func body(content: Content) -> some View {
        if !plays { content } else {
            Height(progress: progress) { content }
                .onAppear { if progress < 1 { withAnimation(Motion.seatGrow) { progress = 1 } } }
        }
    }

    private struct Height: Layout {
        var progress: CGFloat
        var animatableData: CGFloat { get { progress } set { progress = newValue } }

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let full = subviews.first?.sizeThatFits(proposal) ?? .zero, from = min(38, full.height)
            return CGSize(width: full.width, height: from + (full.height - from) * progress)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: proposal.width, height: nil))
        }
    }
}

/// What someone else says comes out of the corner where their face is, without a dot.
struct FromTheFace: ViewModifier {
    let plays: Bool
    @State private var shown: Bool

    init(plays: Bool) {
        self.plays = plays
        _shown = State(initialValue: !plays || Motion.reduced)
    }

    func body(content: Content) -> some View {
        content.scaleEffect(shown ? 1 : 0.5, anchor: .topLeading).opacity(shown ? 1 : 0)
            .onAppear { if !shown { withAnimation(Motion.seatGrow.delay(0.06)) { shown = true } } }
    }
}

/// What came into a room while it was on screen: only that moves. Rows there when it opened stand still.
@MainActor
final class RoomArrivals {
    private var room: String?
    /// Row → its last status seen.
    private var seen: [String: String] = [:]
    private(set) var fresh: Set<String> = []
    /// Rows that were being answered here and are done now.
    private(set) var answered: Set<String> = []

    func take(_ id: String?, rows: [(id: String, status: String)]) {
        guard room == id, !seen.isEmpty else {
            room = id
            seen = Dictionary(rows.map { ($0.id, $0.status) }, uniquingKeysWith: { _, new in new })
            fresh = []; answered = []
            return
        }
        let new = rows.filter { seen[$0.id] == nil }
        for row in rows {
            if let before = seen[row.id] { if before == "pending", row.status == "done" { answered.insert(row.id) } }
            // A few at once came while the room was open; a screenful is the room catching up.
            else if new.count < 4 { fresh.insert(row.id) }
            seen[row.id] = row.status
        }
        // An answer nobody was seen writing, all there at once.
        if new.count == 1, let one = new.first, one.status == "done", one.id == rows.last?.id { answered.insert(one.id) }
    }
}

/// Three grey dots, each up 5 points in turn: 0.33 s each, 0.16 s apart, once a second.
struct HopDots: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: PerformanceSettings.shared.frameInterval(1 / 60), paused: Motion.reduced)) { context in
            let now = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3.5) {
                ForEach(0..<3, id: \.self) { i in
                    let t = (now - Double(i) * 0.16).truncatingRemainder(dividingBy: 1) / 0.33
                    let lift = Motion.reduced || t > 1 ? 0 : pow(sin(.pi * t), 2)
                    Circle().fill(ChatColors.muted).frame(width: 7.5, height: 7.5).opacity(0.5 + 0.5 * lift).offset(y: -5 * lift)
                }
            }
        }
    }
}

/// The dot at work: it parts in two, they go round each other and meet again, every 2.4 seconds.
struct OrbGlyph: View {
    var color: Color = .accentColor

    var body: some View {
        TimelineView(.animation(minimumInterval: PerformanceSettings.shared.frameInterval(1 / 60), paused: Motion.reduced)) { context in
            let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.4) / 2.4
            let x = Motion.reduced ? 0 : min(1, max(0, (t - 0.16) / 0.68))
            let eased = x * x * (3 - 2 * x), away = sin(.pi * eased)
            let turn = Angle.degrees(-30 + 200 * eased)
            ZStack {
                ForEach([-1.0, 1.0], id: \.self) { side in
                    Circle().fill(color).frame(width: 8, height: 8).scaleEffect(1 - 0.28 * away)
                        .offset(x: side * 4.6 * away * cos(turn.radians), y: side * 4.6 * away * sin(turn.radians))
                }
            }
        }.frame(width: 18, height: 18)
    }
}
