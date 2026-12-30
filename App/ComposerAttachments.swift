import QuickLook
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Something picked in the composer and not sent yet. Images the host takes inline (PNG, JPEG,
/// WebP, GIF) ride in the prompt itself; anything else is uploaded first and referenced by its
/// receipt. Which one is decided from the bytes.
struct DraftAttachment: Identifiable, Equatable {
    enum Body {
        case image(Data, mediaType: String)
        /// A file from the system picker (security scoped), read when the message is sent.
        case file(URL)
    }

    let id: UUID
    let name: String
    let body: Body
    let size: Int
    private var temporaryFile: TemporaryFile?
    private(set) var sourceBookmark: Data?

    init(name: String, body: Body, size: Int) {
        id = UUID(); self.name = name; self.body = body; self.size = size
    }

    var isImage: Bool { if case .image = body { true } else { false } }
    var imageData: Data? { if case .image(let data, _) = body { data } else { nil } }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }

    private final class TemporaryFile {
        let directory: URL
        init(directory: URL) { self.directory = directory }
        deinit { try? FileManager.default.removeItem(at: directory) }
    }

    /// The draft and any queued prompt keep this file alive until they release the attachment.
    static func temporaryFile(_ data: Data, name: String) throws -> Self {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let temporary = TemporaryFile(directory: directory)
        let url = directory.appending(path: name)
        try data.write(to: url, options: .atomic)
        return try file(url, owner: temporary)
    }

    /// At most this many attachments per message.
    static let limit = 9
    /// The host's inline image limit.
    static let maxImageBytes = 20 * 1024 * 1024

    /// Media type when `bytes` start like an image the host accepts inline.
    static func inlineImageType(_ bytes: Data) -> String? {
        let head = [UInt8](bytes.prefix(12))
        func at(_ offset: Int, _ sig: [UInt8]) -> Bool {
            head.count >= offset + sig.count && Array(head[offset..<offset + sig.count]) == sig
        }
        if at(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "image/png" }
        if at(0, [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if at(0, [0x47, 0x49, 0x46, 0x38]) { return "image/gif" }
        if at(0, [0x52, 0x49, 0x46, 0x46]) && at(8, [0x57, 0x45, 0x42, 0x50]) { return "image/webp" }
        return nil
    }

    /// The long side a photo is sent at.
    static let photoPixels = 2560

    /// A photo from the library: read straight down to at most 2560 px on the long side (ImageIO
    /// never decodes the full picture) and re-encoded as JPEG, which also turns HEIC into something
    /// the host takes. Slow work: call it off the main thread.
    nonisolated static func photo(_ data: Data, name: String? = nil) -> DraftAttachment? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return photo(source, name: name)
    }

    nonisolated static func photo(at url: URL) -> DraftAttachment? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return photo(source, name: nil)
    }

    private nonisolated static func photo(_ source: CGImageSource, name: String?) -> DraftAttachment? {
        ImageTiming.measure("photo", "library") {
            guard let picture = RasterFrames.frame(source, 0, pixels: photoPixels) else { return nil }
            if CGImageSourceGetType(source) as String? == UTType.gif.identifier, CGImageSourceGetCount(source) > 1,
               let gif = sanitizedGIF(source) {
                return DraftAttachment(name: name ?? "photo-\(UUID().uuidString.prefix(8)).gif", body: .image(gif, mediaType: "image/gif"), size: gif.count)
            }
            // PNG only when the file itself says it is see-through. ImageIO hands every HEIC photo back with an alpha
            // channel, so going by the decoded picture made each library photo a 6 MB PNG instead of a JPEG.
            if RasterFrames.hasAlpha(source),
               [.premultipliedLast, .premultipliedFirst, .last, .first].contains(picture.alphaInfo),
               let png = RasterFrames.encode(picture, as: .png), png.count <= maxImageBytes {
                return DraftAttachment(name: name ?? "photo-\(UUID().uuidString.prefix(8)).png", body: .image(png, mediaType: "image/png"), size: png.count)
            }
            return jpeg(picture, name: name)
        }
    }

    private static func sanitizedGIF(_ source: CGImageSource) -> Data? {
        let count = CGImageSourceGetCount(source)
        guard count <= 300 else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.gif.identifier as CFString, count, nil) else { return nil }
        let properties = CGImageSourceCopyProperties(source, nil) as? [String: Any]
        let loop = (properties?[kCGImagePropertyGIFDictionary as String] as? [String: Any])?[kCGImagePropertyGIFLoopCount as String] as? Int ?? 1
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: loop]] as CFDictionary)
        for index in 0..<count {
            guard out.length <= maxImageBytes, let frame = RasterFrames.frame(source, index, pixels: 720) else { return nil }
            CGImageDestinationAddImage(destination, frame, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: RasterFrames.frameDelay(source, index: index)]] as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination), out.length <= maxImageBytes else { return nil }
        return out as Data
    }

    /// A photo from the camera, the same way. Also slow: call it off the main thread.
    nonisolated static func photo(_ image: UIImage, name: String? = nil) -> DraftAttachment? {
        ImageTiming.measure("photo", "camera") {
            let longest = max(image.size.width * image.scale, image.size.height * image.scale)
            guard longest > 0 else { return nil }
            let ratio = min(1, CGFloat(photoPixels) / longest)
            let size = CGSize(width: (image.size.width * image.scale * ratio).rounded(), height: (image.size.height * image.scale * ratio).rounded())
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            // Drawing also applies the camera's orientation.
            let picture = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            guard let bitmap = picture.cgImage else { return nil }
            return jpeg(bitmap, name: name)
        }
    }

    /// JPEG at quality 0.85 with no metadata (no location or camera details leave the phone).
    private nonisolated static func jpeg(_ picture: CGImage, name: String?) -> DraftAttachment? {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, picture, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination), out.length > 0 else { return nil }
        let data = out as Data
        return DraftAttachment(name: name ?? "photo-\(Self.stamp())-\(UUID().uuidString.prefix(4).lowercased()).jpg", body: .image(data, mediaType: "image/jpeg"), size: data.count)
    }

    /// A file from the system picker: an inline image when its bytes say so, else a file to upload.
    static func file(_ url: URL) throws -> DraftAttachment { try file(url, owner: nil) }

    /// The photo library's URL expires at the end of the transfer. Keep a single owned copy, with
    /// the same lifetime as other draft files and no bookmark pointing at a temporary directory.
    static func movie(_ source: URL) throws -> DraftAttachment {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let temporary = TemporaryFile(directory: folder)
        let copy = folder.appending(path: source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: copy)
        return try file(copy, owner: temporary)
    }

    private static func file(_ url: URL, owner: TemporaryFile?) throws -> DraftAttachment {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw HostError(String(localized: "无法读取「\(name)」。")) }
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        let size = Int(length)
        try handle.seek(toOffset: 0)
        let head = try handle.read(upToCount: 12) ?? Data()
        guard !head.isEmpty else { throw HostError(String(localized: "「\(name)」是空文件。")) }
        let type = inlineImageType(head)
        let heic = head.count >= 12 && head[4..<8] == Data("ftyp".utf8) && ["heic", "heix", "mif1"].contains(String(decoding: head[8..<12], as: UTF8.self))
        if (type != nil || heic), size <= maxImageBytes {
            try handle.seek(toOffset: 0)
            let data = try handle.read(upToCount: maxImageBytes + 1) ?? Data()
            guard data.count == size, !data.isEmpty else { throw HostError(String(localized: "文件已更改，请重新打开。")) }
            if heic, let scaled = photo(data, name: (name as NSString).deletingPathExtension + ".jpg") { return scaled }
            if let type {
                let pixels = HostImage.pixelSize(data)
                if type != "image/gif", type != "image/webp", max(pixels.width, pixels.height) > CGFloat(photoPixels),
                   let scaled = photo(data, name: name) { return scaled }
                return DraftAttachment(name: name, body: .image(data, mediaType: type), size: data.count)
            }
        }
        let file: URL
        let temporary: TemporaryFile
        if let owner { temporary = owner; file = url } else {
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            temporary = TemporaryFile(directory: folder)
            file = folder.appendingPathComponent(name)
            try Data().write(to: file)
            let output = try FileHandle(forWritingTo: file)
            defer { try? output.close() }
            try handle.seek(toOffset: 0)
            var copied = 0
            while let chunk = try handle.read(upToCount: 512 * 1024), !chunk.isEmpty {
                try Task.checkCancellation()
                copied += chunk.count
                guard copied <= size else { throw HostError(String(localized: "文件已更改，请重新打开。")) }
                try output.write(contentsOf: chunk)
            }
            guard copied == size else { throw HostError(String(localized: "文件已更改，请重新打开。")) }
        }
        var attachment = DraftAttachment(name: name, body: .file(file), size: size)
        attachment.temporaryFile = temporary
        if owner == nil { attachment.sourceBookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) }
        return attachment
    }

    /// An image read back from the conversation (重新回答、编辑后重发).
    static func echoed(_ ref: HostImage, data: Data, index: Int) -> DraftAttachment {
        let ext = ["image/jpeg": "jpg", "image/gif": "gif", "image/webp": "webp"][ref.mediaType] ?? "png"
        let given = ref.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return DraftAttachment(name: given.isEmpty ? "image-\(index + 1).\(ext)" : given,
                               body: .image(data, mediaType: inlineImageType(data) ?? ref.mediaType), size: data.count)
    }

    private nonisolated static func stamp() -> String {
        let format = DateFormatter()
        format.dateFormat = "yyyyMMdd-HHmmss"
        return format.string(from: Date())
    }
}

extension Conversation {
    /// Room left in the tray.
    var attachmentRoom: Int { max(0, DraftAttachment.limit - attachments.count) }

    /// Adds to the end of the tray, up to the limit; says what did not fit.
    func attach(_ items: [DraftAttachment]) {
        let room = attachmentRoom
        attachments += items.prefix(room)
        if items.count > room { notice = String(localized: "每条消息最多 \(DraftAttachment.limit) 个附件。") }
    }

    func attach(files urls: [URL]) async {
        let room = attachmentRoom, route = deliveryGeneration, editor = draftID
        let (picked, problem) = await Task.detached(priority: .userInitiated) {
            var picked: [DraftAttachment] = []
            var problem: String?
            for url in urls.prefix(room) {
                do { picked.append(try DraftAttachment.file(url)) } catch { problem = problem ?? error.localizedDescription }
            }
            return (picked, problem)
        }.value
        guard route == deliveryGeneration, editor == draftID, !Task.isCancelled else { return }
        attach(picked)
        if let problem { notice = problem }
        else if urls.count > room { notice = String(localized: "每条消息最多 \(DraftAttachment.limit) 个附件。") }
    }

    func removeAttachment(_ id: UUID) { attachments.removeAll { $0.id == id } }
}

extension Harness {
    /// `session/prompt` with the attachments in tray order after the text: images inline, files by
    /// their upload receipt.
    ///
    /// A model that reads text only refuses images at admission, recording nothing; the same request
    /// then goes again with the images uploaded as files, so the message still lands and tools can
    /// open them. Returns whether that happened.
    @discardableResult
    func prompt(_ text: String, attachments: [DraftAttachment], requestID: UUID, mode: String = "queue") async throws -> Bool {
        let targetSession = sessionID
        let generation = sessionGeneration
        var staged: [UUID: Object] = [:]
        for attachment in attachments {
            guard case .file(let url) = attachment.body else { continue }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard sessionID == targetSession, sessionGeneration == generation else { throw HostError(String(localized: "设备对话已切换。")) }
            staged[attachment.id] = Self.block(try await upload(file: url, sourceBookmark: attachment.sourceBookmark))
        }
        @Sendable func content(staged: [UUID: Object]) -> [Object] {
            var blocks: [Object] = text.isEmpty ? [] : [["type": "text", "text": text]]
            for attachment in attachments {
                if let block = staged[attachment.id] { blocks.append(block); continue }
                if case .image(let data, let type) = attachment.body {
                    let encoded = ImageTiming.measure("base64", "bytes=\(data.count)") { data.base64EncodedString() }
                    blocks.append(["type": "image", "mediaType": type, "data": encoded, "name": attachment.name])
                }
            }
            return blocks
        }
        func submit() async throws {
            let blocks = await Task.detached(priority: .userInitiated) { [staged] in content(staged: staged) }.value
            guard sessionID == targetSession, sessionGeneration == generation else { throw HostError(String(localized: "设备对话已切换。")) }
            let receipt = try await ImageTiming.measure("prompt-call") { try await call("session/prompt", ["sessionId": sessionID, "requestId": requestID.uuidString,
                "mode": mode, "content": blocks, "clientTimeZone": TimeZone.current.identifier]) }
            guard receipt["accepted"] as? Bool == true else { throw HostError(String(localized: "没收到设备的确认，消息可能没发出去。")) }
        }
        do {
            try await submit()
            return false
        } catch let refusal as HostError where refusal.code == "session/attachment-invalid"
                    && (refusal.detail ?? "").contains("image input") && attachments.contains(where: \.isImage) {
            for attachment in attachments {
                guard case .image(let data, _) = attachment.body else { continue }
                let folder = FileManager.default.temporaryDirectory.appending(path: "prompt-" + attachment.id.uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: folder) }
                let file = folder.appending(path: attachment.name)
                try await Task.detached(priority: .userInitiated) { try data.write(to: file) }.value
                guard sessionID == targetSession, sessionGeneration == generation else { throw HostError(String(localized: "设备对话已切换。")) }
                staged[attachment.id] = Self.block(try await upload(file: file))
            }
            try await submit()
            return true
        }
    }

    private static func block(_ reference: HostFileReference) -> Object {
        switch reference {
        case .receipt(let id): ["type": "file", "receiptId": id]
        }
    }
}

/// Decode within the provider’s file-representation lifetime, without loading the encoded original into memory.
struct PickedChatPhoto: Transferable {
    let attachment: DraftAttachment
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            guard let item = await Task.detached(priority: .userInitiated, operation: { DraftAttachment.photo(at: received.file) }).value else {
                throw HostError(String(localized: "没能读取图片。"))
            }
            return Self(attachment: item)
        }
    }
}

/// Keep the original movie as a file. Only the model request gets a prepared video (ChatVideoInput).
struct PickedChatMovie: Transferable {
    let attachment: DraftAttachment
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let url = received.file
            let item = try await Task.detached(priority: .userInitiated) { try DraftAttachment.movie(url) }.value
            return Self(attachment: item)
        }
    }
}

// MARK: - Tray

/// Picked-but-unsent attachments, in a strip above the composer's text; each tile removes itself.
struct ComposerTray: View {
    let items: [DraftAttachment]
    let remove: (DraftAttachment) -> Void
    @State private var previewFile: FilePreviewItem?
    @State private var previewImage: DraftAttachment?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items) { item in
                    Button {
                        switch item.body {
                        case .file(let url): previewFile = FilePreviewItem(source: .local(url))
                        case .image: previewImage = item
                        }
                    } label: { DraftTile(item: item) }
                        .buttonStyle(.plain).accessibilityLabel(item.name)
                        .padding(.top, 8).padding(.trailing, 8)
                        .overlay(alignment: .topTrailing) {
                            Button { remove(item) } label: {
                                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(ChatColors.chip)
                                    .frame(width: 20, height: 20)
                                    .background(ChatColors.ink.opacity(0.72), in: Circle())
                                    .overlay(Circle().strokeBorder(ChatColors.chip, lineWidth: 1.5))
                                    .frame(width: 44, height: 44, alignment: .topTrailing).contentShape(Rectangle())
                            }.buttonStyle(.plain).offset(x: 4, y: -4)
                                .accessibilityLabel("移除附件 \(item.name)").accessibilityIdentifier("removeAttachment")
                        }
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                }
            }.padding(.horizontal, 6).padding(.top, 2)
        }
        .frame(minHeight: 70).fixedSize(horizontal: false, vertical: true)
        .sheet(item: $previewFile) { item in FilePreviewSheet(source: item.source) }
        .sheet(item: $previewImage) { item in
            AttachmentPreview(title: item.name, dimensions: "", thumbnail: HostImage.shownThumbnail(item)) { item.imageData ?? Data() }
        }
        .animation(Motion.std(Motion.quick), value: items.map(\.id))
        .accessibilityElement(children: .contain).accessibilityLabel("附件 \(items.count) 个").accessibilityIdentifier("composerTray")
    }
}

private struct DraftTile: View {
    let item: DraftAttachment
    @State private var thumbnail: PlatformImage?
    /// A picked file's first page and page count, once looked up.
    @State private var facts: FileFacts?
    @Environment(\.displayScale) private var scale
    @ScaledMetric(relativeTo: .caption) private var fileWidth: CGFloat = 168
    init(item: DraftAttachment) {
        self.item = item
        _thumbnail = State(initialValue: HostImage.shownThumbnail(item))
    }

    var body: some View {
        Group {
            if item.isImage {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ChatColors.chip)
                    if let thumbnail { Image(platformImage: thumbnail).resizable().scaledToFill() }
                }
                .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .task(id: item.id) { if thumbnail == nil { thumbnail = await HostImage.thumbnail(item) } }
                .accessibilityElement().accessibilityLabel("图片 \(item.name)")
            } else {
                HStack(spacing: 8) {
                    FileBadge(name: item.name, thumbnail: facts?.thumbnail, side: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: item.name).font(.caption.weight(.medium)).foregroundStyle(ChatColors.ink).lineLimit(1).truncationMode(.middle)
                        Text(FileFacts.line(item.name, facts ?? FileFacts(bytes: item.size))).font(.caption2.monospacedDigit()).foregroundStyle(ChatColors.muted).lineLimit(1)
                    }
                }
                .task(id: item.id) {
                    if case .file(let url) = item.body { facts = await FileFacts.load(.local(url), bytes: item.size, scale: scale) }
                }
                .padding(.horizontal, 8).padding(.vertical, 4).frame(width: min(300, fileWidth), alignment: .leading).frame(minHeight: 56)
                .background(ChatColors.chip, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(ChatColors.line, lineWidth: 0.55))
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct AttachmentGrid<Content: View>: View {
    let count: Int
    @ViewBuilder var content: (CGFloat) -> Content
    @State private var width: CGFloat = 300

    var body: some View {
        let columns = max(1, min(3, count))
        let gaps = CGFloat(columns - 1) * 6
        let maximum = CGFloat(columns) * 96 + gaps
        let side = min(96, max(1, (width - gaps) / CGFloat(columns)))
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: 6), count: columns), alignment: .trailing, spacing: 6) {
            content(side)
        }.frame(maxWidth: maximum, alignment: .trailing)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// Images of a user message still on its way: one at its own aspect, several as a grid of squares.
struct DraftImageStack: View {
    let images: [DraftAttachment]
    var body: some View {
        if images.count == 1, let item = images.first {
            LocalImageThumb(item: item)
        } else if !images.isEmpty {
            AttachmentGrid(count: images.count) { side in
                ForEach(images) { SquareThumb(item: $0, side: side) }
            }
        }
    }
}

private struct SquareThumb: View {
    let item: DraftAttachment
    let side: CGFloat
    @State private var image: PlatformImage?
    init(item: DraftAttachment, side: CGFloat) {
        self.item = item; self.side = side
        _image = State(initialValue: HostImage.shownThumbnail(item))
    }
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ChatColors.chip)
            if let image { Image(platformImage: image).resizable().scaledToFill() }
        }
        .frame(width: side, height: side).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityLabel("图片")
        .task { if image == nil { image = await HostImage.thumbnail(item) } }
    }
}
