// 界面埋点：前后台、回前台重连、对话重载、聊天区滚动位置、进场动画卡住。
// 同时写系统日志（分类 ui）和 App 容器里的 Library/Logs/ui.log（只留最近一段），
// App 重启后也能从 Mac 拉：
//   xcrun devicectl device copy from --device <id> --domain-type appDataContainer \
//     --domain-identifier <bundle id> --source Library/Logs/ui.log --destination ui.log
// 只记数量、状态、时间和对话 ID 前 8 位，不记对话内容。

import Foundation
import os
import ImageIO
import UIKit

enum UITrace {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "dsh-local", category: "ui")
    private static let queue = DispatchQueue(label: "dsh.ui-trace")
    private static let limit = 256 * 1024
    static let file: URL = {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let folder = library.appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("ui.log")
    }()
    private static let stamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = .current
        return formatter
    }()

    static func note(_ line: String) {
        logger.notice("\(line, privacy: .public)")
        let now = Date()
        queue.async {
            let text = stamp.string(from: now) + " " + line + "\n"
            guard let data = text.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: file) {
                defer { try? handle.close() }
                let size = (try? handle.seekToEnd()) ?? 0
                if size + UInt64(data.count) > UInt64(limit) {
                    // Keep the newer half.
                    try? handle.close()
                    if let old = try? Data(contentsOf: file) {
                        var kept = old.suffix(limit / 2)
                        if let cut = kept.firstIndex(of: UInt8(ascii: "\n")) { kept = kept[(cut + 1)...] }
                        try? (Data(kept) + data).write(to: file, options: .atomic)
                    }
                    return
                }
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: file, options: .atomic)
            }
        }
    }
}

/// The chat list's latest scroll geometry, kept outside SwiftUI state so scrolling does not redraw the list.
final class ScrollProbe {
    var firstFrame = CGRect.null
    var content: CGFloat = 0
    var top: CGFloat = 0
    var visible: CGFloat = 0
    var insets: CGFloat = 0
    /// The part of the list the bars cover at the bottom.
    var bottomInset: CGFloat = 0
    /// Everything is on screen (known from iOS 18 on): there is nowhere to scroll to.
    var fits: Bool { content > 0 && content + insets <= visible + 1 }
    /// How far the list still is from its very end (0 there; known from iOS 18 on).
    var toEnd: CGFloat { HistoryEdge.toEnd(content: content, offset: top, visible: visible, bottomInset: bottomInset) }
    var summary: String { "content \(Int(content)) offset \(Int(top)) visible \(Int(visible))" }
}

/// Which chat rows (keyed `epoch:id`) the lazy list has actually put on screen, kept outside SwiftUI state.
/// After rows were replaced while the app was in the background, the lazy list could come back with its
/// height laid out but no row views at all (test iPhone, 2026-11-22): this is how that blank list is noticed.
final class RowPresence {
    private(set) var onScreen: Set<String> = []

    func appeared(_ id: String) { onScreen.insert(id) }
    func disappeared(_ id: String) { onScreen.remove(id) }

    #if DEBUG
    /// Launch argument `-forceBlankListOnReturn YES`: treat every return as blank, to exercise the rebuild.
    private static let forceBlank = UserDefaults.standard.bool(forKey: "forceBlankListOnReturn")
    #else
    private static let forceBlank = false
    #endif

    /// Nothing that should be visible was drawn: at the end of the list the last row, elsewhere any row.
    func blank(_ ids: [String], atEnd: Bool) -> Bool {
        guard let last = ids.last else { return false }
        if Self.forceBlank { return true }
        return atEnd ? !onScreen.contains(last) : onScreen.isDisjoint(with: ids)
    }
}

/// 发图片各步的耗时和主线程卡顿，写进 ui.log（行首 `img`）。启动参数 `-imageTiming YES` 打开。
enum ImageTiming {
    static let enabled = UserDefaults.standard.bool(forKey: "imageTiming")

    @discardableResult
    static func measure<T>(_ label: String, _ detail: @autoclosure () -> String = "", _ work: () throws -> T) rethrows -> T {
        guard enabled else { return try work() }
        let start = DispatchTime.now().uptimeNanoseconds
        let value = try work()
        log(label, start: start, detail())
        return value
    }

    static func measure<T>(_ label: String, _ detail: @autoclosure () -> String = "", _ work: () async throws -> T) async rethrows -> T {
        guard enabled else { return try await work() }
        let start = DispatchTime.now().uptimeNanoseconds
        let value = try await work()
        log(label, start: start, detail())
        return value
    }

    static func log(_ label: String, start: UInt64, _ detail: String = "") {
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        UITrace.note(String(format: "img %@ %.1f ms main=%d ", label, ms, Thread.isMainThread ? 1 : 0) + detail)
    }

    /// A background thread pings the main thread; each wait over 50 ms is logged as `img stall`.
    static func startStallWatch() {
        guard enabled else { return }
        let thread = Thread {
            while true {
                let done = DispatchSemaphore(value: 0)
                let start = DispatchTime.now().uptimeNanoseconds
                DispatchQueue.main.async { done.signal() }
                done.wait()
                let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
                if ms > 50 { UITrace.note(String(format: "img stall %.0f ms", ms)) }
                usleep(10_000)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }
}

#if DEBUG
/// UI 测试用：收到 Darwin 通知 `io.dsh.bench.photos` 时，造 `-benchPhotoCount` 张 24MP HEIC
/// （默认 3），走和相册选图同一条路加进输入框。只在 `-imageTiming YES` 时监听。
enum PhotoBench {
    static var handler: (([Data]) -> Void)?
    static let name = "io.dsh.bench.photos" as CFString

    static func listen(_ attach: @escaping ([Data]) -> Void) {
        guard ImageTiming.enabled else { return }
        let first = handler == nil
        handler = attach
        guard first else { return }
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            Task.detached {
                let count = max(1, UserDefaults.standard.integer(forKey: "benchPhotoCount"))
                let photos = (0..<count).compactMap { _ in PhotoBench.make() }
                await MainActor.run { PhotoBench.handler?(photos) }
            }
        }, name, nil, .deliverImmediately)
    }

    /// 5712 × 4284 (24 MP, the iPhone default), random shapes so the encoders get real work.
    nonisolated static func make() -> Data? {
        let size = UserDefaults.standard.bool(forKey: "benchPortrait") ? CGSize(width: 4284, height: 5712) : CGSize(width: 5712, height: 4284)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(hue: .random(in: 0...1), saturation: 0.3, brightness: 0.8, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for _ in 0..<600 {
                UIColor(hue: .random(in: 0...1), saturation: .random(in: 0.2...0.9), brightness: .random(in: 0.3...1), alpha: .random(in: 0.2...0.8)).setFill()
                let d = CGFloat.random(in: 40...900)
                UIBezierPath(ovalIn: CGRect(x: .random(in: -200...size.width), y: .random(in: -200...size.height), width: d, height: d * .random(in: 0.5...1.5))).fill()
            }
            // Fine grain like a real photo's, so the files come out a few MB as camera HEICs do.
            let side = 509
            var bytes = [UInt8](repeating: 0, count: side * side * 4)
            for i in bytes.indices { bytes[i] = i % 4 == 3 ? 255 : .random(in: 0...255) }
            if let provider = CGDataProvider(data: Data(bytes) as CFData),
               let grain = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) {
                context.cgContext.setAlpha(0.18)
                context.cgContext.draw(grain, in: CGRect(x: 0, y: 0, width: side, height: side), byTiling: true)
            }
        }
        guard let cg = image.cgImage else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.heic" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}

#if DEBUG
/// The soft blur behind the chat's top bar and composer is drawn by UIKit inside each scroll view as one
/// `ScrollEdgeEffectView` per edge, as tall as the bars handed to it plus a feather. Once a second, in front, this
/// notes the heights and whose collector the list was handed to when they change (line `edge`). The 12-04/12-05 fault
/// on the test iPhone: `pocket=nav`, top down to the status bar's 102, no bottom; with FloatingBarsList the heights now hold.
@MainActor enum EdgeEffectProbe {
    private static var timer: Timer?
    private static var last = ""

    static func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { check() }
        }
    }

    static func check() {
        guard UIApplication.shared.applicationState == .active else { return }
        let state = describe()
        guard state != last else { return }
        last = state
        UITrace.note("edge \(state)")
    }

    /// Every full-height scroll view on screen with its edge effects, e.g. `0+402x874 top=154 bottom=126`.
    static func describe() -> String {
        var lists: [String] = []
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        for window in windows where !window.isHidden {
            var queue: [UIView] = [window]
            while !queue.isEmpty {
                let view = queue.removeFirst()
                guard let scroll = view as? UIScrollView else { queue.append(contentsOf: view.subviews); continue }
                let frame = scroll.convert(scroll.bounds, to: window)
                guard frame.height > window.bounds.height * 0.6, scroll.window != nil else { continue }
                // UIKit fades an edge's view out (alpha 0) while nothing is scrolled under it: shown as `~`.
                var top = "0", bottom = "0"
                for layer in scroll.subviews {
                    for effect in layer.subviews where String(describing: type(of: effect)).hasSuffix("ScrollEdgeEffectView") {
                        guard !effect.isHidden else { continue }
                        let rect = effect.convert(effect.bounds, to: window)
                        let value = "\(Int(rect.height))" + (effect.alpha < 0.01 ? "~" : "")
                        if rect.minY <= frame.minY + 1 { top = value } else { bottom = value }
                    }
                }
                lists.append("\(Int(frame.minX))+\(Int(frame.width))x\(Int(frame.height)) top=\(top) bottom=\(bottom) pocket=\(pocket(scroll))")
            }
        }
        return lists.isEmpty ? "none" : lists.joined(separator: " | ")
    }

    /// Whose scroll-edge collector the list was handed to, read from UIKit's debug descriptions: `swiftui` (this
    /// screen's, with its floating bars) when healthy; `nav` or `window` is the fault the bars' own binding
    /// (FloatingBarsList) covers.
    private static func pocket(_ scroll: UIScrollView) -> String {
        guard let registration = scroll.interactions.first(where: { NSStringFromClass(type(of: $0)).contains("ScrollPocketRegistration") })
        else { return "-" }
        guard let model = pointer(after: "collectorModel: <UIKit.ScrollPocketCollectorModel: ", in: (registration as AnyObject).description)
        else { return "nil" }
        let describe = NSSelectorFromString("_recursiveModelDescription")
        var view = scroll.superview
        while let current = view {
            for collector in current.interactions where NSStringFromClass(type(of: collector)) == "_UIScrollPocketCollectorInteraction" {
                let object = collector as AnyObject
                guard object.responds(to: describe), let text = object.perform(describe)?.takeUnretainedValue() as? String,
                      pointer(after: "ScrollPocketCollectorModel: ", in: text) == model else { continue }
                let name = NSStringFromClass(type(of: current))
                return name.contains("SwiftUI") ? "swiftui" : current is UIWindow ? "window" : name.contains("UILayoutContainerView") ? "nav" : name
            }
            view = current.superview
        }
        return "other"
    }

    private static func pointer(after prefix: String, in text: String) -> String? {
        guard let start = text.range(of: prefix)?.upperBound else { return nil }
        return String(text[start...].prefix { $0 != ";" && $0 != ">" })
    }
}
#endif
#endif

/// 掉帧记录，写进 ui.log（行首 `frame`）。启动参数 `-frameTiming YES` 打开。
/// 两帧之间主线程上数到的事（列表重算、文字视图新建…）跟着晚到的那一帧一起记下，每秒再记一行合计。
enum FrameTiming {
    /// Tests turn it on to count what a change draws again.
    static var enabled = UserDefaults.standard.bool(forKey: "frameTiming")
    static var counts: [String: Int] = [:]
    private static var spent: [String: Double] = [:]

    static func count(_ label: String) {
        guard enabled, Thread.isMainThread else { return }
        counts[label, default: 0] += 1
    }

    @discardableResult
    static func measure<T>(_ label: String, _ work: () throws -> T) rethrows -> T {
        guard enabled, Thread.isMainThread else { return try work() }
        let start = DispatchTime.now().uptimeNanoseconds
        defer {
            spent[label, default: 0] += Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            counts[label, default: 0] += 1
        }
        return try work()
    }

    /// A moment worth finding in the log (sent, echoed, the scroll began …). With [frames], that many frames after it
    /// are written down too, late or not (`frame next`), with what ran in each: what one event costs, also when it
    /// stays under a frame.
    static func mark(_ what: @autoclosure () -> String, frames: Int = 0) {
        guard enabled else { return }
        UITrace.note("frame mark " + what())
        if frames > 0, Thread.isMainThread { follow = max(follow, frames) }
    }
    private static var follow = 0

    private static var ticker: Ticker?

    static func start() {
        guard enabled, ticker == nil else { return }
        ticker = Ticker()
    }

    private static func summary(_ counts: [String: Int], _ spent: [String: Double]) -> String {
        counts.keys.sorted().map { key in
            spent[key].map { String(format: "%@=%d/%.1fms", key, counts[key] ?? 0, $0) } ?? "\(key)=\(counts[key] ?? 0)"
        }.joined(separator: " ")
    }

    private final class Ticker: NSObject {
        private var last: CFTimeInterval = 0
        private var windowStart: CFTimeInterval = 0
        private var frames = 0, dropped = 0
        private var worst = 0.0
        private var windowCounts: [String: Int] = [:], windowSpent: [String: Double] = [:]

        override init() {
            super.init()
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
        }

        @objc private func tick(_ link: CADisplayLink) {
            let counts = FrameTiming.counts, spent = FrameTiming.spent
            FrameTiming.counts = [:]; FrameTiming.spent = [:]
            defer { last = link.timestamp }
            guard last > 0 else { windowStart = link.timestamp; return }
            let expected = max(link.targetTimestamp - link.timestamp, 1.0 / 120)
            let gap = link.timestamp - last
            let missed = max(0, Int((gap / expected).rounded()) - 1)
            frames += 1; dropped += missed; worst = max(worst, gap)
            windowCounts.merge(counts) { $0 + $1 }; windowSpent.merge(spent) { $0 + $1 }
            if FrameTiming.follow > 0 {
                FrameTiming.follow -= 1
                UITrace.note(String(format: "frame next %.0f ms (missed %d) ", gap * 1000, missed) + FrameTiming.summary(counts, spent))
            } else if missed > 0, gap >= 0.033 {
                // One line per frame that came 25 ms or more late.
                UITrace.note(String(format: "frame late %.0f ms (missed %d) ", gap * 1000, missed) + FrameTiming.summary(counts, spent))
            }
            if link.timestamp - windowStart >= 1 {
                if dropped > 0 || !windowCounts.isEmpty {
                    UITrace.note(String(format: "frame second frames=%d missed=%d worst=%.0fms ", frames, dropped, worst * 1000)
                                 + FrameTiming.summary(windowCounts, windowSpent))
                }
                windowStart = link.timestamp
                frames = 0; dropped = 0; worst = 0
                windowCounts = [:]; windowSpent = [:]
            }
        }
    }
}
