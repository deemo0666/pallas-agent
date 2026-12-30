import QuickLook
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

// MARK: - What a file is

/// What a file is, from its name: the colour and badge of its card, and how it opens.
enum FileKind: Equatable {
    case image, video, audio, pdf, document, slides, sheet, archive, web, markdown, code, text, other

    private static let codeTypes: Set<String> = ["swift", "js", "mjs", "cjs", "ts", "tsx", "jsx", "py", "rb", "go", "rs", "c", "h", "cc",
        "cpp", "hpp", "m", "mm", "java", "kt", "dart", "php", "sh", "zsh", "bash", "ps1", "sql", "json", "jsonl", "yaml", "yml",
        "toml", "ini", "xml", "css", "scss", "lua", "r", "pl", "vue", "svelte", "gradle", "plist", "env"]

    init(name: String) {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "svg": self = .image
        case "mp4", "mov", "m4v", "webm", "avi", "mkv": self = .video
        case "mp3", "m4a", "wav", "aac", "flac", "ogg", "caf", "aif", "aiff": self = .audio
        case "pdf": self = .pdf
        case "doc", "docx", "odt", "rtf", "pages": self = .document
        case "ppt", "pptx", "odp", "key": self = .slides
        case "xls", "xlsx", "ods", "numbers", "csv", "tsv": self = .sheet
        case "zip", "gz", "tgz", "tar", "7z", "rar", "bz2", "xz": self = .archive
        case "html", "htm": self = .web
        case "md", "markdown": self = .markdown
        case "txt", "text", "log": self = .text
        default: self = Self.codeTypes.contains(ext) ? .code : .other
        }
    }

    /// The icon of a plain list row (the workspace browser, a conversation's details).
    var symbol: String {
        switch self {
        case .image: "photo"
        case .video: "film"
        case .audio: "waveform"
        case .pdf, .document, .text, .other: "doc.text"
        case .slides: "rectangle.on.rectangle"
        case .sheet: "tablecells"
        case .archive: "archivebox"
        case .web: "globe"
        case .markdown: "text.alignleft"
        case .code: "chevron.left.forwardslash.chevron.right"
        }
    }

    /// The badge's colour, as file lists usually colour them: documents to read red, tables green, archives brown.
    var tint: Color {
        switch self {
        case .pdf: .red
        case .slides: .orange
        case .document: .blue
        case .sheet: .green
        case .archive: .brown
        case .image: .teal
        case .video: .purple
        case .audio: .pink
        case .web, .code: .indigo
        case .markdown, .text, .other: ChatColors.muted
        }
    }

    /// Kinds whose first page or frame tells them apart better than their extension does.
    var hasPicture: Bool { [.image, .video, .pdf, .document, .slides].contains(self) }

    /// How the preview page shows it: as text Pallas draws itself, through Quick Look, or as text when its bytes are text.
    enum Shown { case text, quickLook, sniff }
    static func shown(_ name: String) -> Shown {
        let ext = (name as NSString).pathExtension.lowercased()
        if ["csv", "tsv"].contains(ext) { return .text }
        switch FileKind(name: name) {
        case .markdown, .code, .text: return .text
        case .other: return .sniff
        default: return .quickLook
        }
    }
}

// MARK: - Where a file is

/// Where the bytes of a file to preview are.
enum FileSource {
    /// A file in a conversation's workspace on [host]; [scope] is that conversation when it is not the one open now.
    case workspace(Harness, path: String, scope: String?)
    /// A file already on this phone.
    case local(URL)
    /// A file brought on demand (an attachment as it was picked); [keep] holds what keeps the copy alive.
    case fetched(name: String, load: () async throws -> (url: URL, keep: AnyObject?))

    var name: String {
        switch self {
        case .workspace(_, let path, _): (path as NSString).lastPathComponent
        case .local(let url): url.lastPathComponent
        case .fetched(let name, _): name
        }
    }

    /// Who it is, for caches: the same file on the same host in the same conversation.
    @MainActor var key: String? {
        switch self {
        case .workspace(let host, let path, let scope): host.origin.absoluteString + "\u{0}" + (scope ?? host.sessionID) + "\u{0}" + path
        case .local(let url): url.path
        case .fetched: nil
        }
    }
}

/// A workspace file as the host's engine sees it.
struct WorkspaceFileStat {
    let absolutePath: String
    let version: String
    let bytes: Int?
}

/// Opening a workspace file: straight from disk when this phone's engine holds it, else a copy downloaded once and kept
/// while the app runs, so the same version opens at once the next time.
@MainActor enum WorkspaceFileAccess {
    private static var copies: [String: (version: String, file: DownloadedDeliverable)] = [:]
    private static var order: [String] = []
    /// How many downloaded copies stay.
    private static let kept = 12

    static func stat(_ host: Harness, path: String, scope: String?) async throws -> WorkspaceFileStat {
        do { return try await statOnce(host, path: path, scope: scope) }
        catch where gone(error) && EmbeddedEngine.shared.owns(host) {
            guard let inside = inside(path) else { throw error }
            return try await statOnce(host, path: inside, scope: scope)
        }
    }

    /// The part of an absolute path that lies in this phone's workspace, as bash names it (/root/workspace/…) or as
    /// iOS does. A path written before a reinstall or an update names the old container; what follows
    /// Documents/workspace/ still finds the file in this one.
    nonisolated static func inside(_ path: String) -> String? {
        let linux = "/root/workspace/"
        if path.hasPrefix(linux) { return String(path.dropFirst(linux.count)) }
        guard path.hasPrefix("/"), let folder = path.range(of: "/Documents/workspace/") else { return nil }
        return String(path[folder.upperBound...])
    }

    private static func statOnce(_ host: Harness, path: String, scope: String?) async throws -> WorkspaceFileStat {
        let reply = try await host.rpc("workspaceFiles/stat", args: ["workspaceFileScopeId": scope ?? host.sessionID, "path": path])
        guard let absolute = reply["absolutePath"] as? String, let version = reply["version"] as? String else {
            throw HostError(String(localized: "没能读取文件，请重试。"))
        }
        return WorkspaceFileStat(absolutePath: absolute, version: version, bytes: (reply["bytes"] as? NSNumber)?.intValue)
    }

    /// The file itself when this phone's engine holds it inside this app's container: nothing to copy or download.
    static func onPhone(_ host: Harness, _ stat: WorkspaceFileStat) -> URL? {
        guard EmbeddedEngine.shared.owns(host) else { return nil }
        let file = URL(fileURLWithPath: stat.absolutePath).standardizedFileURL.resolvingSymlinksInPath()
        let home = URL.homeDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        guard file.path.hasPrefix(home.hasSuffix("/") ? home : home + "/"),
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isReadableFile(atPath: file.path) else { return nil }
        return file
    }

    /// A local URL for the file, with what keeps a downloaded copy alive.
    static func file(_ host: Harness, path: String, scope: String?, stat known: WorkspaceFileStat? = nil,
                     progress: ((Double) -> Void)? = nil) async throws -> (url: URL, keep: AnyObject?, stat: WorkspaceFileStat) {
        let stat: WorkspaceFileStat
        if let known { stat = known } else { stat = try await self.stat(host, path: path, scope: scope) }
        if let local = onPhone(host, stat) { return (local, nil, stat) }
        let key = host.origin.absoluteString + "\u{0}" + (scope ?? host.sessionID) + "\u{0}" + stat.absolutePath
        if let copy = copies[key], copy.version == stat.version, FileManager.default.fileExists(atPath: copy.file.url.path) {
            order.removeAll { $0 == key }; order.append(key)
            return (copy.file.url, copy.file, stat)
        }
        let file = try await DownloadedDeliverable(host.downloadWorkspaceFile(path, scope: scope) { done, size in
            progress?(Double(done) / Double(max(1, size)))
        })
        copies[key] = (stat.version, file)
        order.removeAll { $0 == key }; order.append(key)
        while order.count > kept { copies[order.removeFirst()] = nil }
        return (file.url, file, stat)
    }

    /// Whether an error means the file is no longer there.
    static func gone(_ error: Error) -> Bool {
        ["workspace-file/not-found", "workspace-file/not-regular-file"].contains((error as? HostError)?.code ?? "")
    }
}

// MARK: - What a card says about a file

/// What a card shows about a file besides its name: its picture, size and pages, or that it is gone.
struct FileFacts: Equatable {
    var thumbnail: UIImage?
    var bytes: Int?
    var pages: Int?
    var missing = false

    /// "PDF · 12 页 · 3.2 MB".
    static func line(_ name: String, _ facts: FileFacts) -> String {
        let ext = (name as NSString).pathExtension.uppercased()
        var parts = [ext.isEmpty ? String(localized: "文件") : ext]
        if let pages = facts.pages { parts.append(String(localized: "\(pages) 页")) }
        if let bytes = facts.bytes { parts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) }
        return parts.joined(separator: String(localized: " · "))
    }

    @MainActor private static var known: [String: (version: String, facts: FileFacts)] = [:]

    /// What was last found for [source], to draw before it is looked up again.
    @MainActor static func remembered(_ source: FileSource) -> FileFacts? {
        source.key.flatMap { known[$0]?.facts }
    }

    /// Looks the file up: size from the host (or the disk), and for a file on this phone its first page and page count.
    /// A file whose version has not changed keeps what was found before.
    @MainActor static func load(_ source: FileSource, bytes given: Int? = nil, scale: CGFloat) async -> FileFacts {
        let kind = FileKind(name: source.name)
        var facts = FileFacts(bytes: given)
        let local: URL?
        let version: String
        switch source {
        case .workspace(let host, let path, let scope):
            do {
                let stat = try await WorkspaceFileAccess.stat(host, path: path, scope: scope)
                facts.bytes = stat.bytes ?? given
                local = WorkspaceFileAccess.onPhone(host, stat)
                version = stat.version
            } catch {
                if WorkspaceFileAccess.gone(error) { facts.missing = true }
                return facts
            }
        case .local(let url):
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            facts.bytes = values?.fileSize ?? given
            local = url
            version = String(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)
        case .fetched:
            return facts
        }
        if let key = source.key, let kept = known[key], kept.version == version { return kept.facts }
        if let local {
            if kind == .pdf {
                facts.pages = await Task.detached(priority: .utility) { CGPDFDocument(local as CFURL).map { $0.numberOfPages } }.value
            }
            if kind.hasPicture { facts.thumbnail = await thumbnail(local, scale: scale) }
        }
        if let key = source.key { known[key] = (version, facts) }
        return facts
    }

    /// The first page of a file on this phone at [width], for a card that shows it; [missing] when the file is gone.
    @MainActor static func page(_ source: FileSource, width: CGFloat, scale: CGFloat) async -> (picture: UIImage?, missing: Bool) {
        let url: URL?
        switch source {
        case .workspace(let host, let path, let scope):
            do { url = WorkspaceFileAccess.onPhone(host, try await WorkspaceFileAccess.stat(host, path: path, scope: scope)) }
            catch { return (nil, WorkspaceFileAccess.gone(error)) }
        case .local(let file): url = file
        case .fetched: url = nil
        }
        guard let url, FileKind(name: source.name).hasPicture else { return (nil, false) }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: width, height: width * 1.42), scale: scale, representationTypes: .thumbnail)
        return ((try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request))?.uiImage, false)
    }

    private static func thumbnail(_ url: URL, scale: CGFloat) async -> UIImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 96, height: 96), scale: scale, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).uiImage
    }
}

/// A file's picture on its card: its first page or frame when there is one, else its extension on its kind's colour.
struct FileBadge: View {
    let name: String
    var thumbnail: UIImage?
    var side: CGFloat = 40

    var body: some View {
        let kind = FileKind(name: name)
        let shape = RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)
        let ext = (name as NSString).pathExtension.uppercased()
        ZStack {
            if let thumbnail {
                ChatColors.chip
                Image(uiImage: thumbnail).resizable().scaledToFill()
            } else {
                kind.tint.opacity(0.14)
                if !ext.isEmpty, ext.count <= 4 {
                    Text(verbatim: ext).font(.system(size: side * 0.27, weight: .bold, design: .rounded))
                        .foregroundStyle(kind.tint).lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 3)
                } else {
                    Image(systemName: kind.symbol).font(.system(size: side * 0.4, weight: .medium)).foregroundStyle(kind.tint)
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay { if thumbnail != nil { shape.strokeBorder(ChatColors.line, lineWidth: 0.55) } }
        .accessibilityHidden(true)
    }
}

/// A file as a card row shows it: badge, name (cut in the middle, so the extension stays), what it is, and its type,
/// pages and size. Looks the file up itself.
struct FileLabel: View {
    let source: FileSource
    /// What the model said the file is, or which conversation it came from.
    var detail: String? = nil
    /// The size when the caller already knows it (a file picked on this phone).
    var bytes: Int? = nil
    var side: CGFloat = 40
    /// Shown in the badge's place while the file is being brought.
    var busy = false
    /// A row that pushes a page shows the way in.
    var chevron = false
    @State private var facts: FileFacts
    @Environment(\.displayScale) private var scale

    init(source: FileSource, detail: String? = nil, bytes: Int? = nil, side: CGFloat = 40, busy: Bool = false, chevron: Bool = false) {
        self.source = source; self.detail = detail; self.bytes = bytes; self.side = side; self.busy = busy; self.chevron = chevron
        _facts = State(initialValue: FileFacts.remembered(source) ?? FileFacts(bytes: bytes))
    }

    var body: some View {
        HStack(spacing: 12) {
            FileBadge(name: source.name, thumbnail: facts.thumbnail, side: side)
                .overlay { if busy { ProgressView().frame(width: side, height: side).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)) } }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: source.name).font(.subheadline.weight(.medium)).foregroundStyle(ChatColors.ink)
                    .lineLimit(1).truncationMode(.middle)
                if let detail, !detail.isEmpty {
                    Text(verbatim: detail).font(.caption).foregroundStyle(ChatColors.secondary).lineLimit(2)
                }
                Text(facts.missing ? String(localized: "文件已不在") : FileFacts.line(source.name, facts))
                    .font(.caption.monospacedDigit()).foregroundStyle(ChatColors.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
            if chevron { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
        }
        .contentShape(Rectangle())
        .task(id: source.key) { facts = await FileFacts.load(source, bytes: bytes, scale: scale) }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - The preview page

/// A file, shown: Markdown, code, text and tables as Pallas draws them, everything Quick Look knows in Quick Look, and
/// for the rest its badge with 分享 and 存储到文件. The same page opens from a reply's file card, an attachment, the
/// composer, Library · 成果 and the workspace browser, pushed or in a sheet.
struct FilePreviewPage: View {
    let source: FileSource
    @AppStorage("chatTypeSize") private var typeSize = ChatTypeSize.standard
    @State private var phase = Phase.loading(nil)
    /// The file on this phone once it is here (for Quick Look, 分享, 存储到文件), and what keeps a copy alive.
    @State private var local: URL?
    @State private var keep: AnyObject?
    @State private var absolute: String?
    @State private var text: TextPage?
    @State private var rawMarkdown = false
    @State private var loadingMore = false
    @State private var attempt = 0
    @State private var exporting = false
    @State private var sharing = false
    @State private var issue: String?

    enum Phase: Equatable { case loading(Double?), text, quickLook(URL), unavailable, failed(String) }

    /// Text read so far; [next] is the first line not read yet, for a workspace file read a page at a time.
    struct TextPage {
        var content: String
        var rows: [[String]]?
        var version: String?
        var next: Int?
    }

    private var ext: String { (source.name as NSString).pathExtension.lowercased() }

    var body: some View {
        content
            .navigationTitle(source.name).inlineNavigationTitle()
            .toolbar { toolbar }
            .sheet(isPresented: $exporting) {
                if let local { DeliverableExporter(url: local) { destination in
                    exporting = false
                    if let destination { ActionNotice.show(String(localized: "已存储「") + destination.lastPathComponent + String(localized: "」")) }
                } }
            }
            .alert(issue ?? "", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("好", role: .cancel) {}
            }
            .task(id: attempt) { await load() }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading(let progress):
            VStack(spacing: 14) {
                if let progress { ProgressView(value: progress).frame(maxWidth: 220) } else { ProgressView() }
                Text("正在读取文件…").font(.subheadline).foregroundStyle(ChatColors.muted)
            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(ChatColors.page.ignoresSafeArea())
        case .text:
            textBody
        case .quickLook(let url):
            QuickLookView(url: url).ignoresSafeArea(edges: .bottom).accessibilityIdentifier("filePreviewQuickLook")
        case .unavailable:
            VStack(spacing: 14) {
                FileBadge(name: source.name, side: 72)
                Text("这个文件不能在这里预览").font(.headline).foregroundStyle(ChatColors.ink)
                HStack(spacing: 10) {
                    Button { share() } label: { Label("分享", systemImage: "square.and.arrow.up") }.buttonStyle(.borderedProminent)
                    Button { exporting = true } label: { Label("存储到文件", systemImage: "square.and.arrow.down") }.buttonStyle(.bordered)
                }.disabled(local == nil)
            }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity).background(ChatColors.page.ignoresSafeArea())
        case .failed(let message):
            VStack(spacing: 12) {
                FileBadge(name: source.name, side: 72)
                Text(verbatim: message).font(.subheadline).foregroundStyle(ChatColors.ink).multilineTextAlignment(.center)
                Button("重试") { attempt += 1 }.buttonStyle(.bordered)
            }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity).background(ChatColors.page.ignoresSafeArea())
        }
    }

    @ViewBuilder private var textBody: some View {
        SettingsList {
            if let text {
                if ext == "md" || ext == "markdown", !rawMarkdown {
                    ChatAnswer(text: text.content, font: typeSize.font).textSelection(.enabled)
                } else if let rows = text.rows, rows.count > 1 {
                    table(rows)
                } else {
                    Text(verbatim: text.content).font(typeSize.font.monospaced()).textSelection(.enabled)
                }
                if text.next != nil {
                    Button("读取更多行") { Task { await readMore() } }.disabled(loadingMore)
                }
            }
        }
    }

    private func table(_ rows: [[String]]) -> some View {
        Group {
            ScrollView(.horizontal) {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(rows.indices, id: \.self) { r in
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(rows[r].indices, id: \.self) { c in
                                Text(verbatim: rows[r][c]).font(r == 0 ? .caption.weight(.semibold) : .caption)
                                    .frame(width: 144, alignment: .leading).textSelection(.enabled)
                            }
                        }
                        if r == 0 { Divider() }
                    }
                }.padding(.vertical, 4)
            }
            Text("\(rows.count - 1) 行 · \(rows.first?.count ?? 0) 列").font(.caption).foregroundStyle(ChatColors.muted)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if !isLoading, !isFailed {
                Button { share() } label: { Label("分享", systemImage: "square.and.arrow.up") }
                    .disabled(sharing).accessibilityIdentifier("filePreviewShare")
                Menu {
                    if phase == .text, ext == "md" || ext == "markdown" {
                        Button { rawMarkdown.toggle() } label: {
                            rawMarkdown ? Label("预览", systemImage: "doc.richtext") : Label("源码", systemImage: "chevron.left.forwardslash.chevron.right")
                        }
                    }
                    if phase == .text, let text {
                        Button { PlatformPasteboard.copy(text.content); ActionNotice.show(String(localized: "已复制")) } label: {
                            Label("复制全文", systemImage: "doc.on.doc")
                        }
                    }
                    Button { save() } label: { Label("存储到文件", systemImage: "square.and.arrow.down") }
                    if let absolute {
                        Button { PlatformPasteboard.copy(absolute); ActionNotice.show(String(localized: "已复制")) } label: {
                            Label("复制路径", systemImage: "link")
                        }
                    }
                } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("更多操作").accessibilityIdentifier("filePreviewMenu")
            }
        }
    }

    private var isLoading: Bool { if case .loading = phase { true } else { false } }
    private var isFailed: Bool { if case .failed = phase { true } else { false } }

    // MARK: Loading

    private func load() async {
        phase = .loading(nil)
        text = nil
        do {
            // Text, or a file whose name does not say, is read as text first; what is not text goes to Quick Look.
            if FileKind.shown(source.name) != .quickLook, try await readText() { return }
            try await bring()
            guard let local else { return }
            phase = QLPreviewController.canPreview(local as NSURL) ? .quickLook(local) : .unavailable
        } catch {
            if Task.isCancelled { return }
            phase = .failed(WorkspaceFileAccess.gone(error) ? String(localized: "文件已不在") : error.localizedDescription)
        }
    }

    /// Brings the file to this phone (no copy when it is already here).
    private func bring() async throws {
        if local != nil { return }
        switch source {
        case .workspace(let host, let path, let scope):
            let file = try await WorkspaceFileAccess.file(host, path: path, scope: scope) { done in phase = .loading(done) }
            try Task.checkCancellation()
            local = file.url; keep = file.keep; absolute = file.stat.absolutePath
        case .local(let url):
            local = url
        case .fetched(_, let load):
            let file = try await load()
            try Task.checkCancellation()
            local = file.url; keep = file.keep
        }
    }

    /// Reads the file as text; false when it is not text.
    private func readText() async throws -> Bool {
        if case .workspace(let host, let path, let scope) = source {
            do {
                let stat = try await WorkspaceFileAccess.stat(host, path: path, scope: scope)
                absolute = stat.absolutePath
                if let file = WorkspaceFileAccess.onPhone(host, stat) {
                    // Already on this phone: read it from the disk, as a picked file is.
                    local = file
                } else {
                    try await readPage(host: host, path: path, scope: scope, offset: 1)
                    phase = .text
                    return true
                }
            } catch let error as HostError where error.code == "workspace-file/not-text" || error.code == "workspace-file/too-large" {
                return false
            }
        }
        if local == nil { try await bring() }
        guard let local else { return false }
        let separator: Character? = ext == "csv" ? "," : ext == "tsv" ? "\t" : nil
        let read = await Task.detached(priority: .userInitiated) { () -> TextPage? in
            guard let data = try? Data(contentsOf: local, options: .mappedIfSafe), data.count <= 4 * 1024 * 1024,
                  !data.prefix(8192).contains(0), let content = String(data: data, encoding: .utf8) else { return nil }
            return TextPage(content: content, rows: separator.flatMap { WorkspaceFilePreview.table(content, separator: $0) })
        }.value
        try Task.checkCancellation()
        guard let read else { return false }
        text = read
        phase = .text
        return true
    }

    private func readPage(host: Harness, path: String, scope: String?, offset: Int) async throws {
        let page = try await host.rpc("workspaceFiles/read", args: ["workspaceFileScopeId": scope ?? host.sessionID, "path": path, "range": ["offset": offset]])
        guard let chunk = page["text"] as? String, let lines = page["lines"] as? Int, let stamp = page["version"] as? String else {
            throw HostError(String(localized: "这个文件不能按文本预览"))
        }
        guard offset == 1 || stamp == text?.version else { text?.next = nil; throw HostError(String(localized: "文件已更改，请重新打开。")) }
        try Task.checkCancellation()
        let combined = offset == 1 ? chunk : (text?.content ?? "") + (lines > 0 ? "\n" + chunk : "")
        var rows: [[String]]?
        if ext == "csv" || ext == "tsv" {
            let separator: Character = ext == "tsv" ? "\t" : ","
            rows = await Task.detached(priority: .userInitiated) { WorkspaceFilePreview.table(combined, separator: separator) }.value
        }
        text = TextPage(content: combined, rows: rows, version: stamp,
                        next: page["eof"] as? Bool == false && lines > 0 ? offset + lines : nil)
    }

    private func readMore() async {
        guard case .workspace(let host, let path, let scope) = source, let next = text?.next else { return }
        loadingMore = true
        defer { loadingMore = false }
        do { try await readPage(host: host, path: path, scope: scope, offset: next) }
        catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }

    // MARK: Actions

    private func share() {
        sharing = true
        Task {
            defer { sharing = false }
            do {
                try await bring()
                guard let local else { return }
                FileShare.present(local, keep: keep)
            } catch { issue = error.localizedDescription }
        }
    }

    private func save() {
        Task {
            do {
                try await bring()
                exporting = local != nil
            } catch { issue = error.localizedDescription }
        }
    }
}

/// The preview page in a sheet of its own, with 完成.
struct FilePreviewSheet: View {
    let source: FileSource
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            FilePreviewPage(source: source).toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() }.accessibilityIdentifier("closeFilePreview") }
            }
        }
        // A page to read, not a form: on iPad as large as a page, not the small form sheet.
        .presentationSizing(.page)
    }
}

/// Something to preview in a sheet, for `.sheet(item:)`.
struct FilePreviewItem: Identifiable {
    let id = UUID()
    let source: FileSource
}

/// Quick Look inside a page of Pallas's own: Pallas's bar stays on top with its 分享 and menu.
struct QuickLookView: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        guard context.coordinator.url != url else { return }
        context.coordinator.url = url
        controller.reloadData()
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
}

/// The system share sheet for a file.
@MainActor enum FileShare {
    static func present(_ url: URL, keep: AnyObject? = nil) {
        Task {
            guard let presenter = await AppleData.settledPresenter() else { return }
            let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = presenter.view
            sheet.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
            // A downloaded copy lives until the sheet is done with it.
            sheet.completionWithItemsHandler = { _, _, _, _ in _ = keep }
            presenter.present(sheet, animated: true)
        }
    }
}

/// 存储到文件: the system's folder picker, saving a copy.
struct DeliverableExporter: UIViewControllerRepresentable {
    let url: URL
    let finished: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finished: finished) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let finished: (URL?) -> Void
        init(finished: @escaping (URL?) -> Void) { self.finished = finished }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finished(nil) }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finished(urls.first) }
    }
}
