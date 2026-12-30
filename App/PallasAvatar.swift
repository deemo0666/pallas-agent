import SwiftUI

/// What Pallas is doing, as its portrait shows it: resting, working (a slow breath), or waiting on you
/// (the head tips to one side).
enum PallasMood: Equatable {
    case idle, working, waiting

    /// From the confirmation inbox and the task ledger: anything waiting on you first, then anything running.
    @MainActor static var current: PallasMood {
        return .idle
    }
}

/// Pallas's portrait (the Pallas cat). Never put in a circle or on a plate; the optional badge at the lower right
/// says which device this Pallas runs on. Lively portraits sit on their paws and react to the conversation.
/// Between gestures the face keeps its original blink, ear flick, breath and waiting pose.
struct PallasAvatar: View {
    var mood: PallasMood = .idle
    let size: CGFloat
    /// A line glyph name for the device badge (`phone`, `desktop`, `tablet`), or nil for none.
    var device: String? = nil
    /// What the badge's ring is cut from: the surface the portrait sits on.
    var surface: Color = ChatColors.page
    var lively = false
    var cue: ManulMoment.Cue?
    /// 无痕旁聊's Pallas wears sunglasses (and so does not blink).
    var shades = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.manulVisible) private var visible
    /// Each portrait blinks on its own beat.
    @State private var offset = Double.random(in: 0...3.2)
    @State private var change = (at: Date.distantPast, working: 0.0, waiting: 0.0)

    var body: some View {
        let still = !visible || scenePhase != .active || reduceMotion || Motion.reduced
        Group {
            if lively && !shades {
                ManulPortrait(playback: .init(mood: mood, cue: cue, paused: still)) {
                    portrait(still: still, seated: true)
                }
            } else { portrait(still: still, seated: false) }
        }
        .frame(width: size, height: size)
        .onChange(of: mood) { old, _ in change = (Date(), old == .working ? 1 : 0, old == .waiting ? 1 : 0) }
        .overlay(alignment: .bottomTrailing) {
            if let device {
                let badge = max(14, size * 0.38)
                LineGlyph(name: device, size: badge * 0.62).foregroundStyle(ChatColors.muted)
                    .frame(width: badge, height: badge)
                    .background(ChatColors.chip, in: Circle())
                    .overlay(Circle().strokeBorder(surface, lineWidth: 2).padding(-2))
                    .offset(x: 3, y: 1)
            }
        }
        .accessibilityHidden(true)
    }

    private func portrait(still: Bool, seated: Bool) -> some View {
        TimelineView(PallasCatSchedule(offset: offset, lively: lively, breathing: mood == .working,
                                      settleUntil: change.at.addingTimeInterval(0.8), paused: still)) { context in
            let t = context.date.timeIntervalSince(change.at)
            let decay = exp(-max(0, t) / 0.13)
            let working = still ? 0 : (mood == .working ? 1 : 0) + (change.working - (mood == .working ? 1 : 0)) * decay
            let waiting = still ? 0 : (mood == .waiting ? 1 : 0) + (change.waiting - (mood == .waiting ? 1 : 0)) * decay
            Canvas { ctx, canvas in
                let time = context.date.timeIntervalSinceReferenceDate + offset
                if seated {
                    // The clips and the resting layers share a 420 × 444 drawing board.
                    let scale = min(canvas.width / 420, canvas.height / 444)
                    ctx.translateBy(x: (canvas.width - 420 * scale) / 2, y: (canvas.height - 444 * scale) / 2)
                    ctx.scaleBy(x: scale, y: scale)
                    let bounds = CGRect(x: 0, y: 0, width: 420, height: 444)
                    ctx.draw(Image("manul-body"), in: bounds)
                    var head = ctx
                    head.translateBy(x: 18 + 191, y: 4 + 289)
                    head.scaleBy(x: 0.95, y: 0.95)
                    head.translateBy(x: -191, y: -297)
                    PallasCat.paint(&head, side: PallasCat.grid, time: time, working: working, waiting: waiting,
                                    lively: true, still: still, image: Image("manul-head"))
                    ctx.draw(Image("manul-paws"), in: bounds)
                } else {
                    PallasCat.paint(&ctx, side: canvas.width, time: time, working: working, waiting: waiting,
                                    lively: lively, still: still, shades: shades)
                }
            }
        }
    }
}

/// The seated cat's outline with a rim around it, for a layer that follows the cat instead of a circle. Traced from the
/// portrait's 420 × 444 drawing board; its frame is the portrait's with a ninth of its side added on each edge.
struct PallasOutline: InsettableShape {
    /// The portrait's side to this shape's.
    static let portrait: CGFloat = 0.82
    private var inset: CGFloat = 0
    private static let points: [(CGFloat, CGFloat)] = [
        (431, 250), (441, 291), (450, 337), (446, 386), (423, 429), (385, 458), (339, 474), (294, 480), (251, 481),
        (210, 481), (169, 481), (126, 480), (81, 474), (35, 458), (-3, 429), (-26, 386), (-30, 337), (-21, 291),
        (-11, 250), (-3, 212), (1, 174), (9, 134), (28, 98), (59, 71), (95, 51), (132, 36), (171, 26),
        (210, 23), (249, 26), (288, 36), (325, 51), (361, 71), (392, 98), (411, 134), (419, 174), (423, 212)]

    func inset(by amount: CGFloat) -> PallasOutline { var shape = self; shape.inset += amount; return shape }

    func path(in rect: CGRect) -> Path {
        let side = max(0, min(rect.width, rect.height) - 2 * inset), scale = side * Self.portrait / 444
        let at = Self.points.map { CGPoint(x: rect.midX + ($0.0 - 210) * scale, y: rect.midY + ($0.1 - 222) * scale) }
        let n = at.count
        // A smooth closed line through every point (Catmull-Rom).
        return Path { path in
            path.move(to: at[0])
            for i in 0..<n {
                let a = at[(i + n - 1) % n], b = at[i], c = at[(i + 1) % n], d = at[(i + 2) % n]
                path.addCurve(to: c, control1: CGPoint(x: b.x + (c.x - a.x) / 6, y: b.y + (c.y - a.y) / 6),
                              control2: CGPoint(x: c.x - (d.x - b.x) / 6, y: c.y - (d.y - b.y) / 6))
            }
            path.closeSubpath()
        }
    }
}

/// When the portrait is drawn again: every frame while it breathes or settles into a mood, otherwise only through a
/// blink (17.3 s beat, at 1.2, 6.8 and 11.1 s) and, for a lively one, an ear flick (18.9 s beat, at 3.8 and 12.4 s).
struct PallasCatSchedule: TimelineSchedule {
    let offset: Double
    let lively: Bool
    let breathing: Bool
    /// Until when it is still settling into a new mood (every frame).
    let settleUntil: Date
    let paused: Bool
    static let frame = 1.0 / 30

    func entries(from start: Date, mode: Mode) -> AnyIterator<Date> {
        if paused { return AnyIterator([start].makeIterator()) }
        var next = start
        return AnyIterator {
            let date = next
            if breathing || date < settleUntil {
                next = date.addingTimeInterval(Self.frame)
            } else {
                let t = date.timeIntervalSinceReferenceDate + offset
                let wait = PallasCat.untilNextMove(t, lively: lively)
                // At least one frame: close to a blink the wait can be shorter than a Date tells apart (about 0.1 µs
                // today), and a next date equal to this one had SwiftUI ask for a later entry forever (the app froze).
                next = date.addingTimeInterval(wait.isFinite && wait > Self.frame ? wait : Self.frame)
            }
            return date
        }
    }
}

/// The drawing of the portrait, in the 384-point grid of its picture (geometry from `pallas-avatar.js`).
enum PallasCat {
    static let grid: CGFloat = 384
    private static func ease(_ value: Double) -> Double { let u = max(0, min(1, value)); return u * u * (3 - 2 * u) }

    /// How far into a gesture [time] is (0 to 1 and back), or how long until the next one starts.
    private static func gesture(_ time: Double, period: Double, starts: [Double], rise: Double, hold: Double, fall: Double) -> (value: Double, next: Double) {
        let phase = (time.truncatingRemainder(dividingBy: period) + period).truncatingRemainder(dividingBy: period)
        for start in starts {
            let age = phase - start
            if age < 0 { return (0, -age) }
            if age < rise + hold + fall {
                return (age < rise ? ease(age / rise) : 1 - ease((age - rise - hold) / fall), 0)
            }
        }
        return (0, period - phase + starts[0])
    }

    private static func blink(_ t: Double) -> (value: Double, next: Double) {
        gesture(t, period: 17.3, starts: [1.2, 6.8, 11.1], rise: 0.115, hold: 0.035, fall: 0.195)
    }
    private static func flick(_ t: Double) -> (value: Double, next: Double) {
        gesture(t, period: 18.9, starts: [3.8, 12.4], rise: 0.17, hold: 0.045, fall: 0.34)
    }

    static func untilNextMove(_ t: Double, lively: Bool) -> Double {
        min(blink(t).next, lively ? flick(t).next : .infinity)
    }

    private static let socket: Path = {
        var p = Path()
        p.move(to: CGPoint(x: 87, y: 182)); p.addQuadCurve(to: CGPoint(x: 119, y: 182), control: CGPoint(x: 102, y: 180))
        p.addLine(to: CGPoint(x: 122, y: 186)); p.addQuadCurve(to: CGPoint(x: 173, y: 200), control: CGPoint(x: 146, y: 188))
        p.addLine(to: CGPoint(x: 173, y: 211)); p.addLine(to: CGPoint(x: 169, y: 212))
        p.addQuadCurve(to: CGPoint(x: 163, y: 227), control: CGPoint(x: 170, y: 224))
        p.addLine(to: CGPoint(x: 159, y: 230)); p.addLine(to: CGPoint(x: 154, y: 235)); p.addLine(to: CGPoint(x: 151, y: 240))
        p.addQuadCurve(to: CGPoint(x: 128, y: 240), control: CGPoint(x: 142, y: 242))
        p.addQuadCurve(to: CGPoint(x: 109, y: 227), control: CGPoint(x: 114, y: 239))
        p.addLine(to: CGPoint(x: 108, y: 224)); p.addLine(to: CGPoint(x: 103, y: 223))
        p.addQuadCurve(to: CGPoint(x: 100, y: 212), control: CGPoint(x: 100, y: 219))
        p.addLine(to: CGPoint(x: 100, y: 196)); p.addLine(to: CGPoint(x: 87, y: 195)); p.closeSubpath()
        return p
    }()
    private static let cheek: Path = {
        var p = Path()
        p.move(to: CGPoint(x: 84, y: 218)); p.addQuadCurve(to: CGPoint(x: 116, y: 224), control: CGPoint(x: 104, y: 217))
        p.addQuadCurve(to: CGPoint(x: 154, y: 224), control: CGPoint(x: 136, y: 231))
        p.addQuadCurve(to: CGPoint(x: 175, y: 217), control: CGPoint(x: 167, y: 217))
        p.addLine(to: CGPoint(x: 175, y: 245)); p.addLine(to: CGPoint(x: 84, y: 245)); p.closeSubpath()
        return p
    }()
    private static let upperLid: [CGFloat] = [93,188, 98,188, 103,189, 115,189, 126,192, 138,195, 151,198, 163,202, 171,205]
    private static let lowerLid: [CGFloat] = [93,190, 98,191, 103,192, 103,220, 114,235, 138,235, 160,235, 168,222, 171,205]
    private static let closedLid: [CGFloat] = [93,189, 98,192, 103,196, 115,206, 126,221, 138,220, 151,220, 163,211, 171,205]

    private static func lid(_ open: [CGFloat], _ closure: Double) -> Path {
        let c = CGFloat(closure)
        let points = open.indices.map { open[$0] + (closedLid[$0] - open[$0]) * c }
        var p = Path()
        p.move(to: CGPoint(x: 87, y: 189))
        for i in stride(from: 0, to: points.count, by: 6) {
            p.addCurve(to: CGPoint(x: points[i + 4], y: points[i + 5]),
                       control1: CGPoint(x: points[i], y: points[i + 1]), control2: CGPoint(x: points[i + 2], y: points[i + 3]))
        }
        return p
    }

    private static func above(_ curve: Path) -> Path {
        var p = curve
        p.addLine(to: CGPoint(x: 175, y: 177)); p.addLine(to: CGPoint(x: 84, y: 177)); p.closeSubpath()
        return p
    }

    /// Two rounded dark lenses, the bridge and the arms, a light glint on each.
    private static func drawShades(_ ctx: inout GraphicsContext) {
        var lens = Path()
        lens.addRoundedRect(in: CGRect(x: 64, y: 176, width: 110, height: 76), cornerSize: CGSize(width: 26, height: 26))
        lens.addRoundedRect(in: CGRect(x: 206, y: 176, width: 110, height: 76), cornerSize: CGSize(width: 26, height: 26))
        let frame = Color(red: 0x0d / 255, green: 0x14 / 255, blue: 0x26 / 255)
        let round = StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round)
        ctx.fill(lens, with: .color(Color(red: 0x1b / 255, green: 0x22 / 255, blue: 0x33 / 255)))
        ctx.stroke(lens, with: .color(frame), style: round)
        var arms = Path()
        arms.move(to: CGPoint(x: 174, y: 200)); arms.addQuadCurve(to: CGPoint(x: 206, y: 200), control: CGPoint(x: 190, y: 186))
        arms.move(to: CGPoint(x: 62, y: 192)); arms.addLine(to: CGPoint(x: 38, y: 181))
        arms.move(to: CGPoint(x: 318, y: 192)); arms.addLine(to: CGPoint(x: 342, y: 181))
        ctx.stroke(arms, with: .color(frame), style: round)
        var glint = Path()
        glint.move(to: CGPoint(x: 86, y: 196)); glint.addLine(to: CGPoint(x: 110, y: 190))
        glint.move(to: CGPoint(x: 228, y: 196)); glint.addLine(to: CGPoint(x: 252, y: 190))
        ctx.stroke(glint, with: .color(.white.opacity(0.5)), style: StrokeStyle(lineWidth: 8, lineCap: .round))
    }

    private static let mirror = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 380, ty: 0)
    private static let fur = Color(red: 0xa8 / 255, green: 0x9c / 255, blue: 0xb4 / 255)
    private static let cream = Color(red: 0xfb / 255, green: 0xec / 255, blue: 0xe0 / 255)
    private static let line = Color(red: 0x10 / 255, green: 0x1a / 255, blue: 0x39 / 255)

    static func paint(_ ctx: inout GraphicsContext, side: CGFloat, time: Double, working: Double, waiting: Double, lively: Bool, still: Bool,
                      shades: Bool = false, image: Image = Image("PallasCat")) {
        let base = ctx.resolve(image)
        let full = CGRect(x: 0, y: 0, width: grid, height: grid)
        ctx.scaleBy(x: side / grid, y: side / grid)
        // The breath and the tipped head turn the whole picture about a point low on the face.
        let breath = still ? 0 : working * sin(time * 1.8)
        ctx.translateBy(x: grid * 0.5, y: grid * (0.81 + 0.002 * breath))
        ctx.rotate(by: .radians(still ? 0 : 0.036 * waiting + 0.006 * breath))
        ctx.translateBy(x: -grid * 0.5, y: -grid * 0.81)

        let lift = still ? 0 : 0.62 * waiting + (lively ? flick(time).value * (1 - 0.62 * waiting) : 0)
        let ear = CGRect(x: 8, y: 64, width: 84, height: 122)
        if lift > 0 {
            // The left ear, sheared upward about its base, row by row.
            var rest = ctx
            var outside = Path(full); outside.addRect(ear)
            rest.clip(to: outside, style: FillStyle(eoFill: true))
            rest.draw(base, in: full)
            var y: CGFloat = 64
            while y < 186 {
                let height = max(1, 142 - y)
                let shear = 0.105 * lift * (1 - ease(Double((y - 142) / 43)))
                var strip = ctx
                // Each strip reaches a little past its neighbour and the ear's right edge, where the picture
                // matches, so no hairline of background shows between them.
                strip.clip(to: Path(CGRect(x: 8, y: y, width: 85, height: height + 0.75)))
                strip.concatenate(CGAffineTransform(a: 1, b: CGFloat(shear), c: 0, d: 1, tx: 0, ty: -92 * CGFloat(shear)))
                strip.draw(base, in: full)
                y += height
            }
        } else {
            ctx.draw(base, in: full)
        }

        if shades { drawShades(&ctx); return }
        let closure = still ? 0 : blink(time).value
        guard closure > 0 else { return }
        let upper = lid(upperLid, closure), lower = lid(lowerLid, closure)
        for right in [false, true] {
            var eye = ctx
            if right { eye.concatenate(mirror) }
            eye.clip(to: socket)
            eye.fill(Path(CGRect(x: 84, y: 177, width: 91, height: 68)), with: .color(fur))
            eye.fill(cheek, with: .color(cream))
            var open = eye
            open.clip(to: above(lower))
            if right { open.concatenate(mirror) }
            open.draw(base, in: full)
            let round = StrokeStyle(lineWidth: 6 - 4.3 * closure, lineCap: .round, lineJoin: .round)
            eye.stroke(lower, with: .color(line), style: round)
            eye.fill(above(upper), with: .color(cream))
            eye.stroke(upper, with: .color(line), style: StrokeStyle(lineWidth: 9 - 3 * closure, lineCap: .round, lineJoin: .round))
            if closure < 0.04 {
                var back = eye
                back.opacity = 1 - ease(closure / 0.04)
                if right { back.concatenate(mirror) }
                back.draw(base, in: full)
            }
        }
    }
}

/// A group's picture: its members' cats in one icon tile. Two sit apart and overlap, three make a triangle, four fill
/// a 2×2 grid, and past four the last cell says +n. A cat on top keeps a ring of the tile colour against the one below.
struct PallasGroupAvatar: View {
    let members: Int
    let size: CGFloat

    private var layout: [(x: CGFloat, y: CGFloat, k: CGFloat)] {
        switch members {
        case ...2: [(0.06, 0.06, 0.62), (0.32, 0.32, 0.62)]
        case 3: [(0.22, 0.04, 0.56), (0.02, 0.42, 0.56), (0.42, 0.42, 0.56)]
        default: [(0.02, 0.02, 0.48), (0.5, 0.02, 0.48), (0.02, 0.5, 0.48), (0.5, 0.5, 0.48)]
        }
    }

    var body: some View {
        let more = members > 4 ? members - 3 : 0
        ZStack(alignment: .topLeading) {
            ForEach(Array(layout.enumerated()), id: \.offset) { index, cell in
                let side = cell.k * size
                Group {
                    if more > 0 && index == 3 {
                        Text(verbatim: "+\(more)").font(.system(size: max(9, side * 0.42), weight: .bold))
                            .foregroundStyle(ChatColors.muted)
                    } else {
                        ZStack {
                            Image("PallasCat").resizable().renderingMode(.template).scaledToFit()
                                .foregroundStyle(ChatColors.tile).scaleEffect(1.14)
                            Image("PallasCat").resizable().interpolation(.high).scaledToFit()
                        }
                    }
                }
                .frame(width: side, height: side)
                .offset(x: cell.x * size, y: cell.y * size)
            }
        }
        .frame(width: size, height: size, alignment: .topLeading)
        .background(ChatColors.tile, in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
        .accessibilityHidden(true)
    }
}
