import ImageIO
import SwiftUI

/// Where a picture written into a reply as `![说明](…)` is.
enum ReplyPictureSource: Hashable {
    case web(URL)
    /// A picture file, by the path the model wrote: relative to the conversation's folder, the Linux view of it, or absolute.
    case file(String)

    /// Nil for anything else (another scheme, a file that is not a picture): that stays text.
    init?(_ destination: String) {
        let lower = destination.lowercased()
        if lower.hasPrefix("https://") || lower.hasPrefix("http://") {
            guard let url = URL(string: destination) else { return nil }
            self = .web(url)
            return
        }
        var path = destination
        if lower.hasPrefix("file://") { path = String(path.dropFirst(7)) }
        else if path.range(of: #"^[A-Za-z][A-Za-z0-9+.\-]*:"#, options: .regularExpression) != nil { return nil }
        path = path.removingPercentEncoding ?? path
        guard !path.isEmpty, !path.hasPrefix("//"), FileKind(name: path) == .image else { return nil }
        self = .file(path)
    }

    var name: String {
        switch self {
        case .web(let url): url.host() ?? url.absoluteString
        case .file(let path): (path as NSString).lastPathComponent
        }
    }
}

/// Where the files a reply names are: the conversation it was said in, on the host that has it. `folder` is that
/// conversation's folder when it is this phone's workspace, read without the engine, so the pictures are there before
/// it has started.
struct ReplyFiles: Equatable {
    let host: Harness?
    let session: String
    let folder: URL?

    static func == (a: Self, b: Self) -> Bool { a.host === b.host && a.session == b.session && a.folder == b.folder }

    /// This phone's workspace when `cwd` (a conversation's folder, maybe in a container of before a reinstall) is it.
    static func workspace(_ cwd: String) -> URL? {
        cwd.hasSuffix("/Documents/workspace") ? URL.documentsDirectory.appending(path: "workspace", directoryHint: .isDirectory) : nil
    }

    /// The file `path` means inside `folder`. Nil when there is none or it lies outside.
    static func file(_ path: String, in folder: URL) -> URL? {
        let inside = WorkspaceFileAccess.inside(path) ?? (path.hasPrefix("/") ? nil : path)
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        let url = (inside.map { root.appending(path: $0) } ?? URL(fileURLWithPath: path)).standardizedFileURL.resolvingSymlinksInPath()
        guard url.path.hasPrefix(root.path.hasSuffix("/") ? root.path : root.path + "/"),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return url
    }

    @MainActor fileprivate func key(_ path: String) -> String {
        let place: String
        if let folder { place = folder.path } else { place = (host.map { $0.origin.absoluteString } ?? "") + "\u{0}" + session }
        return place + "\u{0}" + path
    }

    /// The picture's bytes on this phone; `keep` holds a downloaded copy while they are read.
    @MainActor fileprivate func open(_ path: String) async throws -> (url: URL, keep: AnyObject?, version: String) {
        if let folder, let url = Self.file(path, in: folder) {
            let values = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return (url, nil, "\(values.contentModificationDate?.timeIntervalSince1970 ?? 0) \(values.fileSize ?? 0)")
        }
        guard let host else { throw CancellationError() }
        let stat = try await WorkspaceFileAccess.stat(host, path: path, scope: session)
        guard (stat.bytes ?? 0) <= 32 * 1024 * 1024 else { throw HostError(String(localized: "无法显示这张图片。")) }
        let file = try await WorkspaceFileAccess.file(host, path: path, scope: session, stat: stat)
        return (file.url, file.keep, stat.version)
    }

    @MainActor fileprivate func bytes(_ path: String) async throws -> Data {
        let file = try await open(path)
        return try await Task.detached { try withExtendedLifetime(file.keep) { try Data(contentsOf: file.url) } }.value
    }
}

private enum ReplyFilesKey: EnvironmentKey { static let defaultValue: ReplyFiles? = nil }
extension EnvironmentValues {
    /// Nil where a reply's files are not at hand (a message from another device).
    var replyFiles: ReplyFiles? {
        get { self[ReplyFilesKey.self] }
        set { self[ReplyFilesKey.self] = newValue }
    }
}

/// The pictures drawn since the app started, so one scrolled back to is there at once and at its size.
@MainActor private enum ReplyPictureShelf {
    final class Kept { let image: PlatformImage; let version: String; init(_ image: PlatformImage, _ version: String) { self.image = image; self.version = version } }
    private static let pictures: NSCache<NSString, Kept> = {
        let cache = NSCache<NSString, Kept>()
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()
    private static var sizes: [String: CGSize] = [:]

    static func kept(_ key: String) -> Kept? { pictures.object(forKey: key as NSString) }

    static func keep(_ image: PlatformImage, _ version: String, for key: String) {
        pictures.setObject(Kept(image, version), forKey: key as NSString, cost: Int(image.size.width * image.size.height) * 4)
        sizes[key] = image.size
    }

    /// The picture's shape before it is decoded, from the file's header: the row takes its final height at once.
    static func size(_ path: String, _ files: ReplyFiles) -> CGSize? {
        let key = files.key(path)
        if let known = sizes[key] { return known }
        guard let folder = files.folder, let url = ReplyFiles.file(path, in: folder),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Double, let height = facts[kCGImagePropertyPixelHeight] as? Double,
              width > 0, height > 0 else { return nil }
        let turned = (facts[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        let size = turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        sizes[key] = size
        return size
    }
}

/// A picture in a reply. One from the web loads once the person taps it, since fetching it tells its server whatever
/// the reply put in the address; a file of the conversation shows by itself. Loaded, a tap opens it full screen out of
/// its place.
struct AnswerPicture: View {
    let source: ReplyPictureSource
    let label: String
    /// In a table's cell: a small square.
    var small = false
    /// Pictures the person chose to load since Pallas started; they load again by themselves when scrolled back to.
    @MainActor private static var chosen: Set<URL> = []
    @State private var asked = false
    @State private var loaded: PlatformImage?
    @State private var failed = false
    @State private var open = false
    @State private var opened: FilePreviewItem?
    @State private var place = CGRect.zero
    @State private var id = UUID()
    @Environment(\.openURL) private var openURL
    @Environment(\.replyFiles) private var files
    @ObservedObject private var viewer = PictureViewer.shared

    private struct Load: Equatable { let source: ReplyPictureSource; let files: ReplyFiles? }

    private var title: String { label.isEmpty ? String(localized: "图片") : label }
    private var name: String { label.isEmpty ? source.name : label }
    private var loads: Bool {
        switch source {
        case .web(let url): asked || Self.chosen.contains(url)
        case .file: files != nil
        }
    }
    private var image: PlatformImage? {
        if let loaded { return loaded }
        guard case .file(let path) = source, let files else { return nil }
        return ReplyPictureShelf.kept(files.key(path))?.image
    }

    var body: some View {
        Group {
            if let image {
                Button { show(image) } label: {
                    // Rounded on the picture itself, which may be narrower than the column.
                    Image(platformImage: image).resizable().aspectRatio(contentMode: small ? .fill : .fit)
                        .frame(width: small ? Room.side : nil, height: small ? Room.side : nil)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { place = $0 }
                        .opacity(viewer.shown?.id == id ? 0 : 1)
                        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .contextMenu { PictureMenuItems(image: image, title: title, load: bytes) } preview: { Image(platformImage: image).resizable().scaledToFit() }
                        .modifier(Room(small: small))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看图片").accessibilityValue(label)
            } else if case .file = source, files == nil {
                Text(verbatim: name)
            } else if failed {
                Button(action: openSource) {
                    Label(name, systemImage: "photo").font(.subheadline).foregroundStyle(Color.accentColor)
                }.buttonStyle(.plain)
            } else if !loads {
                Button {
                    if case .web(let url) = source { Self.chosen.insert(url) }
                    asked = true
                } label: {
                    Label(name, systemImage: "photo")
                        .font(.subheadline).foregroundStyle(Color.accentColor).lineLimit(1)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(ChatColors.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .frame(maxWidth: small ? nil : .infinity, alignment: .leading)
                .accessibilityLabel("显示图片").accessibilityValue(label)
            } else if let size {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ChatColors.well)
                    .aspectRatio(size, contentMode: .fit)
                    .modifier(Room(small: small))
                    .accessibilityLabel("读取图片")
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ChatColors.well)
                    .frame(width: small ? Room.side : 240, height: small ? Room.side : 180)
                    .overlay { ProgressView() }
                    .frame(maxWidth: small ? nil : .infinity, alignment: .leading)
                    .accessibilityLabel("读取图片")
            }
        }
        .task(id: loads ? Load(source: source, files: files) : nil) { if loads { await load() } }
        .sheet(item: $opened) { FilePreviewSheet(source: $0.source) }
    }

    /// The room a picture takes: the column's width and at most 360 points of height, or a small square in a table.
    private struct Room: ViewModifier {
        static let side: CGFloat = 112
        let small: Bool
        func body(content: Content) -> some View {
            if small { content.frame(width: Self.side, height: Self.side) }
            else { content.frame(maxWidth: .infinity, maxHeight: 360, alignment: .leading) }
        }
    }

    private var size: CGSize? {
        guard case .file(let path) = source, let files else { return nil }
        return ReplyPictureShelf.size(path, files)
    }

    private func load() async {
        failed = false
        do {
            switch source {
            case .web:
                loaded = nil
                guard let picture = await HostImage.thumbnail(try await bytes(), maxPixels: 1200), !Task.isCancelled else { throw CancellationError() }
                withAnimation(Motion.std(Motion.standard)) { loaded = picture }
            case .file(let path):
                guard let files else { return }
                let key = files.key(path), file = try await files.open(path)
                // A file written over since shows its new picture.
                if let kept = ReplyPictureShelf.kept(key), kept.version == file.version { loaded = kept.image; return }
                let data = try await Task.detached { try withExtendedLifetime(file.keep) { try Data(contentsOf: file.url) } }.value
                guard let picture = await HostImage.thumbnail(data, maxPixels: 1200), !Task.isCancelled else { throw CancellationError() }
                ReplyPictureShelf.keep(picture, file.version, for: key)
                withAnimation(Motion.std(Motion.standard)) { loaded = picture }
            }
        } catch { if !Task.isCancelled { failed = true } }
    }

    private func bytes() async throws -> Data {
        switch source {
        case .web(let url):
            let (data, result) = try await Harness.boundedResponse(.shared, URLRequest(url: url), limit: 32 * 1024 * 1024)
            guard let response = result as? HTTPURLResponse, (200..<300).contains(response.statusCode) else { throw URLError(.badServerResponse) }
            return data
        case .file(let path):
            guard let files else { throw CancellationError() }
            return try await files.bytes(path)
        }
    }

    /// A picture that could not be drawn: its page on the web, or its file.
    private func openSource() {
        switch source {
        case .web(let url): openURL(url)
        case .file(let path):
            guard let files else { return }
            if let folder = files.folder, let url = ReplyFiles.file(path, in: folder) { opened = FilePreviewItem(source: .local(url)) }
            else if let host = files.host { opened = FilePreviewItem(source: .workspace(host, path: path, scope: files.session)) }
        }
    }

    private func show(_ image: PlatformImage) {
        PictureViewer.shared.show(image, title: title, from: place, id: id, load: bytes)
    }
}
