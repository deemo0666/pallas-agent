import ImageIO
import SwiftUI

enum ManulMoment: String, CaseIterable {
    case wash, yarn, moth, loaf, sneeze, idlePhone, hat, box, night
    case message, photo, read, phone, laptop

    struct Cue: Equatable {
        let moment: ManulMoment
        let start: Date
    }
}

/// Only live events feed the portrait. Each chat owns its cues, so opening history doesn't act out an old turn.
struct ManulReactions {
    private(set) var cue: ManulMoment.Cue?
    private var firstDocument: String?
    private var glassesEligible = false

    mutating func beginTurn(wearsGlasses: Bool = Int.random(in: 0..<3) == 0) {
        firstDocument = nil
        glassesEligible = wearsGlasses
        if cue?.moment != .message && cue?.moment != .photo { cue = nil }
    }

    mutating func receivedMessage(withImage: Bool, at date: Date = .now) {
        cue = .init(moment: withImage ? .photo : .message, start: date)
    }

    mutating func called(_ step: ChatStep, onHandheld: Bool, at date: Date = .now) {
        let moment: ManulMoment
        switch step.kind {
        case .edit:
            moment = onHandheld ? .phone : .laptop
        case .read:
            guard glassesEligible, let path = step.path, !path.isEmpty else { return }
            let document = (path as NSString).standardizingPath
            guard let firstDocument else { self.firstDocument = document; return }
            guard document != firstDocument else { return }
            glassesEligible = false
            moment = .read
        default: return
        }
        // Several writes or taps in quick succession belong to the gesture that is already in progress.
        if let cue, cue.moment == moment, date.timeIntervalSince(cue.start) < 6 { return }
        cue = .init(moment: moment, start: date)
    }
}

struct ManulIdleDeck {
    private var remaining: [ManulMoment] = []
    private var rare: [ManulMoment] = []
    private var last: ManulMoment?

    /// Before six in the morning it is still the previous evening's yawn.
    static func night(at date: Date, calendar: Calendar = .current) -> Date? {
        let hour = calendar.component(.hour, from: date)
        let day = calendar.startOfDay(for: date)
        if hour >= 22 { return day }
        return hour < 6 ? calendar.date(byAdding: .day, value: -1, to: day) : nil
    }

    mutating func next(canYawn: Bool) -> ManulMoment {
        if !canYawn { remaining.removeAll { $0 == .night } }
        if remaining.isEmpty {
            if rare.isEmpty { rare = [.hat, .box].shuffled() }
            remaining = [.wash, .yarn, .moth, .loaf, .sneeze, .idlePhone, rare.removeLast()]
            if canYawn { remaining.append(.night) }
            remaining.shuffle()
            if remaining.last == last { remaining.swapAt(0, remaining.count - 1) }
        }
        let moment = remaining.removeLast()
        last = moment
        return moment
    }
}

/// Lets the header, drawer and home page meet the same resting cat. Only a visible portrait asks for a date.
@MainActor
private final class ManulIdle {
    static let shared = ManulIdle()
    private var deck = ManulIdleDeck()
    private var next: Date?
    private var current: ManulMoment.Cue?
    private let yawnKey = "manulLastYawnNight"

    enum Beat { case wait(Date), play(ManulMoment.Cue) }

    func beat(at now: Date) -> Beat {
        if let next, now < next {
            if let current { return .play(current) }
            return .wait(next)
        }
        // On the first appearance, or after a long absence, give it a few seconds to settle.
        if next.map({ now.timeIntervalSince($0) > 45 }) ?? true {
            let wake = now.addingTimeInterval(.random(in: 4...9))
            current = nil
            next = wake
            return .wait(wake)
        }
        let night = ManulIdleDeck.night(at: now)
        let lastYawn = UserDefaults.standard.object(forKey: yawnKey) as? Date
        let moment = deck.next(canYawn: night != nil && night != lastYawn)
        if moment == .night { UserDefaults.standard.set(night, forKey: yawnKey) }
        let cue = ManulMoment.Cue(moment: moment, start: now)
        current = cue
        next = now.addingTimeInterval(.random(in: 20...45))
        return .play(cue)
    }

    func finished(_ cue: ManulMoment.Cue) {
        if current == cue { current = nil }
    }

    func interrupt() {
        current = nil
        next = nil
    }
}

/// Image I/O composites the transparent WebP frames off the main actor. Keep just the current clip
/// and honor its encoded holds, so a paw resting on a phone costs no intermediate redraws.
actor ManulClip {
    struct Frame {
        let image: CGImage
        let until: TimeInterval
    }

    private let source: CGImageSource
    private let ends: [TimeInterval]

    init?(_ moment: ManulMoment) async {
        guard let url = Bundle.main.url(forResource: "manul-" + moment.rawValue, withExtension: "webp"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        self.source = source
        var times: [TimeInterval] = []
        for index in 0..<CGImageSourceGetCount(source) {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let webp = properties?[kCGImagePropertyWebPDictionary] as? [CFString: Any]
            let delay = webp?[kCGImagePropertyWebPUnclampedDelayTime] as? Double ?? 0.05
            times.append((times.last ?? 0) + max(0.01, delay))
        }
        guard times.count > 1 else { return nil }
        ends = times
    }

    func frame(at age: TimeInterval) -> Frame? {
        guard let index = ends.firstIndex(where: { $0 > age }),
              let image = CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        return Frame(image: image, until: ends[index])
    }
}

extension EnvironmentValues {
    @Entry var manulVisible = true
}

struct ManulPortrait<Resting: View>: View {
    enum Playback: Equatable {
        case paused, attentive, idle(after: ManulMoment.Cue?), reaction(ManulMoment.Cue)

        init(mood: PallasMood, cue: ManulMoment.Cue?, paused: Bool) {
            if paused { self = .paused; return }
            switch mood {
            case .waiting: self = .attentive
            case .idle: self = .idle(after: cue)
            case .working: self = cue.map(Self.reaction) ?? .attentive
            }
        }

        func shows(_ reaction: ManulMoment.Cue?) -> Bool {
            switch self {
            case .paused, .attentive: false
            case .reaction(let cue): reaction == cue
            case .idle(let recent): reaction == nil || reaction == recent
            }
        }
    }

    let playback: Playback
    @ViewBuilder let resting: () -> Resting
    @State private var frame: (reaction: ManulMoment.Cue?, image: CGImage)?

    var body: some View {
        ZStack {
            if let frame, playback.shows(frame.reaction) {
                Image(decorative: frame.image, scale: 1).resizable().interpolation(.high).scaledToFit()
            } else { resting() }
        }
        .task(id: playback) {
            if let previous = frame, !playback.shows(previous.reaction) { frame = nil }
            switch playback {
            case .paused: break
            case .attentive: ManulIdle.shared.interrupt()
            case .reaction(let cue):
                ManulIdle.shared.interrupt()
                try? await play(cue)
            case .idle(let recent):
                do {
                    // A fast edit can finish in the middle of the first swipe. Let the cat put the device down.
                    if let recent { try await play(recent) }
                    while !Task.isCancelled {
                        switch ManulIdle.shared.beat(at: .now) {
                        case .wait(let date): try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
                        case .play(let cue):
                            try await play(cue, resting: true)
                            ManulIdle.shared.finished(cue)
                        }
                    }
                } catch { /* The view disappeared, or the cat has something else to do. */ }
            }
        }
    }

    @MainActor private func play(_ cue: ManulMoment.Cue, resting: Bool = false) async throws {
        // Opening a second portrait joins a live gesture at its current frame.
        guard (0..<6).contains(-cue.start.timeIntervalSinceNow), let clip = await ManulClip(cue.moment) else { return }
        try Task.checkCancellation()
        while let sample = await clip.frame(at: max(0, -cue.start.timeIntervalSinceNow)) {
            try Task.checkCancellation()
            frame = (resting ? nil : cue, sample.image)
            let remaining = cue.start.addingTimeInterval(sample.until).timeIntervalSinceNow
            try await Task.sleep(for: .seconds(max(0, remaining)))
        }
        try Task.checkCancellation()
        frame = nil
    }
}
