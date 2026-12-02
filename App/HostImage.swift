import QuickLook
import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct HostImage: Codable, Equatable {
    let id: String
    let mediaType: String
    let bytes: Int
    let width: Int
    let height: Int
    let name: String?
    let originalDimensions: [String: Int]?

    init?(_ object: Object) {
        guard let id = object["attachmentId"] as? String, !id.isEmpty,
              let mediaType = object["mediaType"] as? String, ["image/png", "image/jpeg", "image/webp", "image/gif"].contains(mediaType),
              let bytes = object["bytes"] as? Int, bytes > 0, let width = object["width"] as? Int, width > 0,
              let height = object["height"] as? Int, height > 0 else { return nil }
        self.id = id; self.mediaType = mediaType; self.bytes = bytes; self.width = width; self.height = height
        name = object["name"] as? String
        if let size = object["originalDimensions"] as? [String: Int], let w = size["width"], w > 0, let h = size["height"], h > 0 {
            originalDimensions = ["width": w, "height": h]
        } else { originalDimensions = nil }
    }

    static func references(_ blocks: [Object]) -> [Self] {
        blocks.compactMap { block in
            guard block["type"] as? String == "image", let reference = block["attachment"] as? Object else { return nil }
            return Self(reference)
        }
    }

    var wire: Object {
        var value: Object = ["attachmentId": id, "mediaType": mediaType, "bytes": bytes, "width": width, "height": height]
        value["name"] = name
        value["originalDimensions"] = originalDimensions
        return value
    }

    func data(from reply: Object) throws -> Data {
        guard let object = reply["attachment"] as? Object, let ref = Self(object),
              ref.id == id, ref.mediaType == mediaType, ref.bytes == bytes, ref.width == width, ref.height == height,
              let encoded = reply["data"] as? String, bytes <= 32 * 1024 * 1024, encoded.utf8.count == 4 * ((bytes + 2) / 3),
              let data = Data(base64Encoded: encoded), data.count == bytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?, UTType(type)?.preferredMIMEType == mediaType,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              props[kCGImagePropertyPixelWidth as String] as? Int == width,
              props[kCGImagePropertyPixelHeight as String] as? Int == height else { throw HostError(String(localized: "图片内容与对话中的附件记录不符。")) }
        return data
    }

    nonisolated static func render(_ data: Data, maxPixels: Int) -> PlatformImage? {
        ImageTiming.measure("thumb", "px=\(maxPixels) bytes=\(data.count)") { decode(data, maxPixels: maxPixels) }
    }

    /// The size a picture of `pixels` is shown at in a message: as large as fits 240 × 160.
    nonisolated static func fitted(_ pixels: CGSize) -> CGSize {
        guard pixels.width > 0, pixels.height > 0 else { return CGSize(width: 120, height: 90) }
        let scale = min(240 / pixels.width, 160 / pixels.height)
        return CGSize(width: max(44, (pixels.width * scale).rounded()), height: max(44, (pixels.height * scale).rounded()))
    }

    /// Pixel size from the file's header, without decoding it.
    nonisolated static func pixelSize(_ data: Data) -> CGSize {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              var width = props[kCGImagePropertyPixelWidth as String] as? CGFloat,
              var height = props[kCGImagePropertyPixelHeight as String] as? CGFloat else { return .zero }
        if let orientation = props[kCGImagePropertyOrientation as String] as? Int, orientation >= 5 { swap(&width, &height) }
        return CGSize(width: width, height: height)
    }

    /// Thumbnails already drawn, so a picture moving from the tray to the sent message and then to
    /// the host's echo shows at once each time instead of blinking empty while it decodes again.
    private static let shown: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()
    private nonisolated static func keep(_ image: PlatformImage, _ key: String) {
        #if os(macOS)
        let cost = Int(image.size.width * image.size.height) * 4
        #else
        let cost = Int(image.size.width * image.scale * image.size.height * image.scale) * 4
        #endif
        shown.setObject(image, forKey: key as NSString, cost: cost)
    }

    /// A picked picture's thumbnail (600 px, enough for the tray and the message), if drawn already.
    nonisolated static func shownThumbnail(_ item: DraftAttachment) -> PlatformImage? { shown.object(forKey: "draft:\(item.id)" as NSString) }

    nonisolated static func thumbnail(_ item: DraftAttachment) async -> PlatformImage? {
        if let ready = shownThumbnail(item) { return ready }
        guard let data = item.imageData, let image = await thumbnail(data, maxPixels: 600) else { return nil }
        keep(image, "draft:\(item.id)")
        return image
    }

    nonisolated static func shownThumbnail(_ ref: HostImage, scope: String) -> PlatformImage? { shown.object(forKey: "\(scope):\(ref.id):\(ref.bytes)" as NSString) }

    nonisolated static func keepThumbnail(_ image: PlatformImage, for ref: HostImage, scope: String) { keep(image, "\(scope):\(ref.id):\(ref.bytes)") }

    /// The host echoed a sent message: its images are the picked ones, in tray order.
    nonisolated static func adopt(_ drafts: [DraftAttachment], as refs: [HostImage], scope: String) {
        let pictures = drafts.filter(\.isImage)
        guard pictures.count == refs.count else { return }
        for (item, ref) in zip(pictures, refs) { if let image = shownThumbnail(item) { keepThumbnail(image, for: ref, scope: scope) } }
    }

    /// `render` off the main thread, for thumbnails drawn while the chat scrolls or a photo is added.
    nonisolated static func thumbnail(_ data: Data, maxPixels: Int) async -> PlatformImage? {
        await Task.detached(priority: .userInitiated) { render(data, maxPixels: maxPixels) }.value
    }

    private nonisolated static func decode(_ data: Data, maxPixels: Int) -> PlatformImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let bitmap = RasterFrames.frame(source, 0, pixels: maxPixels) else { return nil }
        return platformImage(bitmap)
    }

    nonisolated static func platformImage(_ bitmap: CGImage) -> PlatformImage {
        #if os(macOS)
        PlatformImage(cgImage: bitmap, size: .zero)
        #else
        PlatformImage(cgImage: bitmap)
        #endif
    }
}

/// A host can return a workspace path or a content-addressed receipt. A bookmarked picker
/// file may have changed since upload, so verify its digest while making a private preview copy.
struct SentFileSource {
    let name: String
    let id: String?
    let workspacePath: String?

    private static func key(_ origin: URL) -> String {
        "sentFileBookmarks." + SHA256.hash(data: Data(origin.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    @MainActor static func remember(_ bookmark: Data, origin: URL, id: String) {
        let key = key(origin)
        var records = UserDefaults.standard.array(forKey: key) as? [[String: Data]] ?? []
        records.removeAll { $0[id] != nil }
        records.append([id: bookmark])
        UserDefaults.standard.set(Array(records.suffix(128)), forKey: key)
    }

    @MainActor func download(_ host: Harness) async throws -> DownloadedDeliverable {
        if let workspacePath { return try await DownloadedDeliverable(host.downloadWorkspaceFile(workspacePath)) }
        let missing = HostError(String(localized: "这台设备上没有这份原文件。"))
        guard let id, id.hasPrefix("sha256:"), name == (name as NSString).lastPathComponent, !["", ".", ".."].contains(name) else { throw missing }
        let digest = String(id.dropFirst(7))
        guard digest.utf8.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw missing }
        let records = UserDefaults.standard.array(forKey: Self.key(host.origin)) as? [[String: Data]]
        let bookmark = records?.compactMap { $0[id] }.last
        #if os(iOS)
        let local = EmbeddedEngine.shared.owns(host) ? URL.applicationSupportDirectory.appending(path: "DSH/attachments/v1/files") : nil
        #else
        let local = host.localEngineHome?.appending(path: "attachments/v1/files")
        #endif
        return try await Task.detached(priority: .userInitiated) {
            var stale = false
            let stored = local?.appending(path: String(digest.prefix(2))).appending(path: digest).appendingPathComponent(name)
            let picked = bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) }
            guard let url = [stored, picked].compactMap({ $0 }).first(where: { $0 == picked || FileManager.default.fileExists(atPath: $0.path) }) else { throw missing }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let file = DownloadedDeliverable(folder.appendingPathComponent(name))
            try Data().write(to: file.url)
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            let out = try FileHandle(forWritingTo: file.url)
            defer { try? out.close() }
            var hash = SHA256()
            while let chunk = try input.read(upToCount: 512 * 1024), !chunk.isEmpty {
                try Task.checkCancellation()
                hash.update(data: chunk)
                try out.write(contentsOf: chunk)
            }
            guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == digest else { throw HostError(String(localized: "文件已更改，请重新打开。")) }
            return file
        }.value
    }
}

/// A file attached to a user message, shown above the bubble: its first page or type badge, name, type and size. A tap
/// opens its preview page.
struct FileAttachmentCard: View {
    let name: String
    var draft: DraftAttachment?
    var source: SentFileSource?
    var host: Harness?
    /// Where else the file comes from: a local copy, fetched when the card is tapped.
    var load: (() async throws -> URL)? = nil
    @State private var opened: FilePreviewItem?
    @State private var failure: String?

    /// Where the file's bytes are: the picked file itself, the workspace copy, or the original on this phone.
    private var preview: FileSource? {
        if case .file(let url) = draft?.body { return .local(url) }
        if let load { return .fetched(name: name) { (try await load(), nil) } }
        guard let source, let host else { return nil }
        if let path = source.workspacePath { return .workspace(host, path: path, scope: nil) }
        return .fetched(name: name) { let file = try await source.download(host); return (file.url, file) }
    }

    var body: some View {
        let preview = preview
        Button {
            if let preview { opened = FilePreviewItem(source: preview) } else { failure = String(localized: "这台设备上没有这份原文件。") }
        } label: {
            FileLabel(source: preview ?? .fetched(name: name) { throw HostError(String(localized: "这台设备上没有这份原文件。")) },
                      bytes: draft?.size, side: 36)
                .padding(8).padding(.trailing, 6)
                .frame(maxWidth: 260, alignment: .leading)
                .background(ChatColors.chip, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(ChatColors.line, lineWidth: 0.55))
        }
        .buttonStyle(.plain)
        .sheet(item: $opened) { item in FilePreviewSheet(source: item.source) }
        .alert("无法打开文件", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }
}

/// A photo picked on this phone, shown above the bubble until the host echoes it. Same size and
/// place as the echoed one (`HostImageCell`), so nothing moves when it is swapped in.
struct LocalImageThumb: View {
    let item: DraftAttachment
    private let size: CGSize
    @State private var image: PlatformImage?
    init(item: DraftAttachment) {
        self.item = item
        size = HostImage.fitted(HostImage.pixelSize(item.imageData ?? Data()))
        _image = State(initialValue: HostImage.shownThumbnail(item))
    }
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ChatColors.chip)
            if let image { Image(platformImage: image).resizable().scaledToFill() }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityLabel("图片")
        .task { if image == nil { image = await HostImage.thumbnail(item) } }
    }
}

struct HostImageGallery: View {
    let host: Harness
    let images: [HostImage]
    /// Side of the square each image is cropped to in a grid of several; nil shows it whole.
    var square: CGFloat? = nil
    var body: some View {
        ForEach(images.indices, id: \.self) { index in
            HostImageCell(host: host, ref: images[index], square: square, gallery: images, index: index).id(images[index].id)
        }
    }
}

private struct HostImageCell: View {
    let host: Harness
    let ref: HostImage
    let square: CGFloat?
    let scope: String
    let gallery: [HostImage]
    let index: Int
    @State private var thumbnail: PlatformImage?
    @State private var issue: String?
    @State private var revision = 0
    @State private var open = false
    @State private var place = CGRect.zero
    @State private var viewerID = UUID()
    #if os(iOS)
    @ObservedObject private var viewer = PictureViewer.shared
    #endif
    init(host: Harness, ref: HostImage, square: CGFloat?, gallery: [HostImage], index: Int) {
        self.host = host; self.ref = ref; self.square = square; self.gallery = gallery; self.index = index
        scope = host.origin.absoluteString + "/" + host.sessionID
        _thumbnail = State(initialValue: HostImage.shownThumbnail(ref, scope: scope))
    }
    /// Known from the attachment record before any byte arrives, so loading never changes the layout.
    private var size: CGSize {
        if let square { return CGSize(width: square, height: square) }
        return HostImage.fitted(thumbnail?.size ?? CGSize(width: ref.width, height: ref.height))
    }
    @ViewBuilder var body: some View {
        #if os(macOS)
        tile.sheet(isPresented: $open) { preview.frame(minWidth: 460, minHeight: 340) }
        #else
        tile
        #endif
    }

    private var preview: some View {
        AttachmentPreview(title: ref.name ?? String(localized: "图片"), dimensions: "\(ref.width) × \(ref.height)", thumbnail: thumbnail) {
            try await host.imageData(ref)
        }
    }

    private var tile: some View {
        Group {
            if let thumbnail {
                Button {
                    #if os(iOS)
                    PictureViewer.shared.show(thumbnail, title: ref.name ?? String(localized: "图片"), from: place, id: viewerID, pages: gallery.map { item in
                        PictureViewer.Page(title: item.name ?? String(localized: "图片"), thumbnail: HostImage.shownThumbnail(item, scope: scope), load: { try await host.imageData(item) })
                    }, index: index) {
                        try await host.imageData(ref)
                    }
                    #else
                    open = true
                    #endif
                } label: {
                    Image(platformImage: thumbnail).resizable().scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { place = $0 }
                        #if os(iOS)
                        .opacity(viewer.shown?.id == viewerID ? 0 : 1)
                        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contextMenu { PictureMenuItems(image: thumbnail, title: ref.name ?? String(localized: "图片"), load: { try await host.imageData(ref) }) } preview: { Image(platformImage: thumbnail).resizable().scaledToFit() }
                        #endif
                }.buttonStyle(.plain).accessibilityLabel("查看图片").accessibilityValue(ref.name ?? "")
            } else if let issue {
                VStack(alignment: .leading, spacing: 4) {
                    Text(issue).font(.caption)
                    Button("重试图片") { revision += 1 }
                }.frame(width: size.width, height: size.height).clipped()
            } else {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ChatColors.chip)
                    .frame(width: size.width, height: size.height)
                    .accessibilityLabel("读取图片")
            }
        }
        .task(id: revision) {
            if revision == 0, thumbnail != nil { return }
            issue = nil
            do {
                let data = try await host.imageData(ref)
                try Task.checkCancellation()
                guard let image = await HostImage.thumbnail(data, maxPixels: 600), !Task.isCancelled else { throw HostError(String(localized: "无法显示这张图片。")) }
                HostImage.keepThumbnail(image, for: ref, scope: scope)
                thumbnail = image
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}

struct AttachmentPreview: View {
    let title: String
    let dimensions: String
    let thumbnail: PlatformImage?
    let load: () async throws -> Data
    @State private var image: PlatformImage?
    @State private var issue: String?
    /// How far the picture has been pulled down to close, 0…1: the black fades and the bars go.
    @State private var pulled: CGFloat = 0
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.opacity(1 - pulled).ignoresSafeArea()
                if let picture = image ?? thumbnail {
                    ZoomImage(image: picture, onPull: { value in
                        if value == 0 { withAnimation(Motion.std(Motion.standard)) { pulled = 0 } } else { pulled = value }
                    }, onClose: { _ in
                        // The picture has already left the screen: no second slide down.
                        var quiet = Transaction(); quiet.disablesAnimations = true
                        withTransaction(quiet) { dismiss() }
                    }).accessibilityLabel("图片预览")
                }
            }
            .toolbarVisibility(pulled > 0 ? .hidden : .automatic, for: .navigationBar)
            .animation(Motion.std(Motion.quick), value: pulled > 0)
            .safeAreaInset(edge: .bottom) {
                if pulled == 0, issue != nil || !dimensions.isEmpty {
                    Text(issue ?? dimensions).font(.caption).foregroundStyle(.white).padding(8)
                        .background(.black.opacity(0.7), in: Capsule())
                }
            }
            .navigationTitle(title).inlineNavigationTitle()
            .toolbar {
                if let picture = image ?? thumbnail {
                    ToolbarItem(placement: .cancellationAction) {
                        ShareLink(item: Image(platformImage: picture), preview: SharePreview(title, image: Image(platformImage: picture))) {
                            Label("分享", systemImage: "square.and.arrow.up")
                        }.accessibilityIdentifier("shareHostImage")
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.accessibilityIdentifier("closeHostImage") }
            }
        }.preferredColorScheme(.dark)
        .task {
            do {
                let data = try await load()
                try Task.checkCancellation()
                guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { throw HostError(String(localized: "无法显示大图。")) }
                let count = CGImageSourceGetCount(source)
                repeat {
                    for i in 0..<count {
                        try Task.checkCancellation()
                        guard let frame = RasterFrames.frame(source, i, pixels: 4096) else { throw HostError(String(localized: "无法读取图片帧。")) }
                        image = HostImage.platformImage(frame)
                        if count > 1 { try await Task.sleep(for: .seconds(RasterFrames.frameDelay(source, index: i))) }
                    }
                } while count > 1
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}

#if os(macOS)
struct ZoomImage: View {
    let image: PlatformImage
    var onPull: (CGFloat) -> Void = { _ in }
    var onClose: (CGRect?) -> Void = { _ in }
    var handsOver = false
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        GeometryReader { bounds in
            let fit = min(bounds.size.width / max(1, image.size.width), bounds.size.height / max(1, image.size.height))
            let scale = fit * clamped(zoom * pinch)
            ScrollView([.horizontal, .vertical]) {
                Image(platformImage: image).resizable()
                    .frame(width: image.size.width * scale, height: image.size.height * scale)
                    .frame(minWidth: bounds.size.width, minHeight: bounds.size.height)
            }
            .defaultScrollAnchor(.center)
            .simultaneousGesture(MagnifyGesture().updating($pinch) { value, state, _ in state = value.magnification }
                .onEnded { zoom = clamped(zoom * $0.magnification) })
            .onTapGesture(count: 2) { zoom = zoom > 1 ? 1 : 2.5 }
            .accessibilityIdentifier("zoomedHostImage")
            .accessibilityValue("\(Int((zoom * 100).rounded()))%")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: zoom = clamped(zoom + 0.5)
                case .decrement: zoom = clamped(zoom - 0.5)
                @unknown default: break
                }
            }
        }
    }

    private func clamped(_ value: CGFloat) -> CGFloat { min(5, max(1, value)) }
}
#else
/// A picture to pinch, double-tap and pan, closed by flicking it up or down.
struct ZoomImage: UIViewRepresentable {
    let image: UIImage
    var onPull: (CGFloat) -> Void = { _ in }
    /// With `handsOver`, gets the picture's frame in the window where it was let go, and puts it away
    /// itself; otherwise the picture flies off the screen first and the frame is nil.
    var onClose: (CGRect?) -> Void = { _ in }
    var handsOver = false
    var onPage: ((Int) -> Void)?
    var animatedData: Data?

    final class Surface: UIScrollView, UIScrollViewDelegate {
        let picture = UIImageView()
        var onPull: (CGFloat) -> Void = { _ in }
        var onClose: (CGRect?) -> Void = { _ in }
        var handsOver = false
        var onPage: ((Int) -> Void)?
        private var frames: Task<Void, Never>?
        private var animated = false

        func animate(_ data: Data?) {
            guard !animated, let data, DraftAttachment.inlineImageType(data) == "image/gif",
                  let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 1 else { return }
            animated = true
            let count = CGImageSourceGetCount(source)
            frames = Task { [weak self] in
                var index = 0
                while !Task.isCancelled {
                    let frame = await Task.detached { RasterFrames.frame(source, index, pixels: 1600) }.value
                    guard !Task.isCancelled, let frame, let self else { break }
                    picture.image = UIImage(cgImage: frame)
                    do { try await Task.sleep(for: .seconds(RasterFrames.frameDelay(source, index: index))) } catch { break }
                    index = (index + 1) % count
                }
            }
        }
        func stopAnimation() { frames?.cancel(); frames = nil }
        @objc private func pageSwipe(_ swipe: UISwipeGestureRecognizer) {
            guard zoomScale <= minimumZoomScale + 0.01 else { return }
            onPage?(swipe.direction == .left ? 1 : -1)
        }

        private lazy var pull = UIPanGestureRecognizer(target: self, action: #selector(pulled(_:)))
        private var lastSize = CGSize.zero
        override init(frame: CGRect) {
            super.init(frame: frame)
            delegate = self; maximumZoomScale = 5
            contentInsetAdjustmentBehavior = .never
            isAccessibilityElement = true; accessibilityTraits = [.image, .adjustable]
            accessibilityIdentifier = "zoomedHostImage"; accessibilityLabel = String(localized: "图片预览"); accessibilityValue = "100%"
            showsVerticalScrollIndicator = false; showsHorizontalScrollIndicator = false
            addSubview(picture)
            let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
            tap.numberOfTapsRequired = 2; addGestureRecognizer(tap)
            addGestureRecognizer(pull)
            for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
                let swipe = UISwipeGestureRecognizer(target: self, action: #selector(pageSwipe(_:)))
                swipe.direction = direction
                addGestureRecognizer(swipe)
            }
        }
        /// Flicking the picture up or down closes it; only when it is not zoomed in, so a zoomed
        /// picture still pans.
        override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            if recognizer is UISwipeGestureRecognizer { return onPage != nil && zoomScale <= 1.01 }
            guard recognizer === pull else { return super.gestureRecognizerShouldBegin(recognizer) }
            guard zoomScale <= 1.01 else { return false }
            let speed = pull.velocity(in: self)
            return abs(speed.y) > abs(speed.x)
        }
        @objc private func pulled(_ recognizer: UIPanGestureRecognizer) {
            let moved = recognizer.translation(in: self)
            let shrink = 1 - min(0.25, abs(moved.y) / max(1, bounds.height))
            switch recognizer.state {
            case .changed:
                picture.transform = CGAffineTransform(translationX: moved.x, y: moved.y).scaledBy(x: shrink, y: shrink)
                onPull(min(1, abs(moved.y) / max(1, bounds.height * 0.4)))
            case .ended, .cancelled, .failed:
                let speed = recognizer.velocity(in: self).y
                let flung = abs(moved.y) > 110 || (abs(speed) > 900 && (speed > 0) == (moved.y >= 0))
                if recognizer.state == .ended, flung {
                    onPull(1)
                    if handsOver { onClose(picture.convert(picture.bounds, to: nil)); return }
                    let away = (moved.y >= 0 ? 1 : -1) * bounds.height
                    UIView.animate(withDuration: 0.22, delay: 0, options: .curveEaseIn) {
                        self.picture.transform = CGAffineTransform(translationX: moved.x, y: away).scaledBy(x: 0.75, y: 0.75)
                        self.picture.alpha = 0
                    } completion: { _ in self.onClose(nil) }
                } else {
                    UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) {
                        self.picture.transform = .identity
                    }
                    onPull(0)
                }
            default: break
            }
        }
        required init?(coder: NSCoder) { nil }
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let image = picture.image, bounds.width > 0, bounds.height > 0, bounds.size != lastSize else { return }
            let previousZoom = zoomScale
            let focus = CGPoint(x: (contentOffset.x + bounds.midX - bounds.origin.x) / max(1, contentSize.width),
                                y: (contentOffset.y + bounds.midY - bounds.origin.y) / max(1, contentSize.height))
            lastSize = bounds.size
            setZoomScale(1, animated: false)
            let ratio = min(bounds.width / max(1, image.size.width), bounds.height / max(1, image.size.height))
            maximumZoomScale = max(5, min(64, image.scale / ratio))
            picture.frame = CGRect(origin: .zero, size: CGSize(width: image.size.width * ratio, height: image.size.height * ratio))
            contentSize = picture.frame.size
            setZoomScale(min(previousZoom, maximumZoomScale), animated: false)
            centerImage()
            if previousZoom > 1 {
                let x = min(max(-contentInset.left, focus.x * contentSize.width - bounds.width / 2), contentSize.width + contentInset.right - bounds.width)
                let y = min(max(-contentInset.top, focus.y * contentSize.height - bounds.height / 2), contentSize.height + contentInset.bottom - bounds.height)
                contentOffset = CGPoint(x: x, y: y)
            }
        }
        func update(_ image: UIImage) {
            guard !animated, picture.image !== image else { return }
            let resized = picture.image?.size != image.size
            picture.image = image
            if resized { lastSize = .zero; setNeedsLayout() }
        }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            centerImage()
            accessibilityValue = "\(Int((zoomScale * 100).rounded()))%"
        }
        override func accessibilityIncrement() { setZoomScale(min(maximumZoomScale, zoomScale + 0.5), animated: true) }
        override func accessibilityDecrement() { setZoomScale(max(1, zoomScale - 0.5), animated: true) }
        private func centerImage() {
            let x = max(0, (bounds.width - contentSize.width) / 2), y = max(0, (bounds.height - contentSize.height) / 2)
            contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        }
        @objc private func doubleTap(_ tap: UITapGestureRecognizer) {
            if zoomScale > 1 { setZoomScale(1, animated: true); return }
            let point = tap.location(in: picture), size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }
    static func dismantleUIView(_ view: Surface, coordinator: ()) { view.stopAnimation() }
    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) {
        view.onPull = onPull; view.onClose = onClose; view.handsOver = handsOver
        view.onPage = onPage
        view.update(image)
        view.animate(animatedData)
    }
}
#endif
