import SwiftUI
#if os(macOS)
import AppKit
#endif

struct HostDeliverable: Identifiable, Equatable {
    /// [segment] is the session the event came from: the main conversation shows several, and their sequence and turn
    /// numbers overlap.
    struct ID: Hashable { var segment = ""; let sequence: Int; let index: Int }
    let id: ID
    let turn: Int
    let path: String
    let detail: String?
    let generated: Bool
    var fromReply = false

    private static let generatedTypes: Set<String> = ["html", "htm", "pdf", "doc", "docx", "ppt", "pptx", "xls", "xlsx", "csv", "odt", "ods", "odp", "zip", "tar", "gz", "7z", "png", "jpg", "jpeg", "gif", "webp", "svg", "mp3", "wav", "m4a", "mp4", "mov", "webm"]

    var symbol: String { FileKind(name: path).symbol }

    /// The session the file's event came from ("" when the reader did not say).
    var segment: String { id.segment }
    /// Which turn of which session the file came from.
    var turnKey: String { Self.turnKey(segment, turn) }
    static func turnKey(_ segment: String, _ turn: Int) -> String { segment + "#\(turn)" }

    /// The conversation whose workspace holds the file, when it is not the one [host] follows (an earlier segment of
    /// the main conversation).
    @MainActor func scope(on host: Harness) -> String? { segment.isEmpty || segment == host.sessionID ? nil : segment }

    /// What the model said the file is; a bare media type says no more than the extension on the card.
    var about: String? {
        guard let detail, !detail.isEmpty, !(detail.contains("/") && !detail.contains(" ")) else { return nil }
        return detail
    }

    /// The files of the turns that are over, per turn of each session; [finishedTurns] and [steps] are keyed and tagged
    /// with their session the same way (`turnKey`).
    static func visible(_ candidates: [Self], finishedTurns: Set<String>, workspace: String, steps: [(segment: String, step: ChatStep)]) -> [Self] {
        let tools = Dictionary(grouping: steps.filter { $0.step.state == "ok" }) { item in
            Int(item.step.id.prefix(while: { $0 != "/" })).map { turnKey(item.segment, $0) }
        }.mapValues { $0.map(\.step) }
        let visible = candidates.filter { file in
            guard finishedTurns.contains(file.turnKey) else { return false }
            if !file.fromReply { return true }
            let prefix = workspace.hasSuffix("/") ? workspace : workspace + "/"
            let relative = file.path.hasPrefix(prefix) ? String(file.path.dropFirst(prefix.count)) : file.path
            guard !relative.isEmpty else { return false }
            let absolute = file.path.hasPrefix("/") ? file.path : prefix + relative
            let paths = [absolute, relative].map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
            let pattern = "(?<![\\w./-])(?:" + paths + ")(?![\\w./-])"
            return tools[file.turnKey]?.contains { step in
                [step.arguments, step.result].contains { $0.range(of: pattern, options: .regularExpression) != nil }
            } == true
        }
        let grouped = Dictionary(grouping: visible, by: \.turnKey)
        let order = grouped.keys.sorted { a, b in
            let x = grouped[a]?.first, y = grouped[b]?.first
            return (x?.turn ?? 0, x?.segment ?? "") > (y?.turn ?? 0, y?.segment ?? "")
        }
        return order.flatMap { key -> [HostDeliverable] in
            let files = grouped[key] ?? []
            let delivered = files.filter { !$0.generated }
            let candidates = (delivered.isEmpty ? files : delivered).sorted {
                if $0.id.sequence == $1.id.sequence { return $0.id.index < $1.id.index }
                return $0.id.sequence < $1.id.sequence
            }
            var positions: [String: Int] = [:]
            var normalized: [HostDeliverable] = []
            for file in candidates {
                let key = (file.path.hasPrefix("/") ? file.path : (workspace as NSString).appendingPathComponent(file.path)) as NSString
                if let index = positions[key.standardizingPath] {
                    if !file.fromReply { normalized[index] = file }
                } else { positions[key.standardizingPath] = normalized.count; normalized.append(file) }
            }
            return normalized
        }
    }

    /// The files [event] presents, created or links to; [segment] is the session it came from.
    static func files(in event: Object, segment: String = "") -> [Self] {
        guard let seq = event["seq"] as? Int, let data = event["data"] as? Object,
              let turn = data["turn"] as? Int else { return [] }
        let generated: Bool
        let items: [Object]
        switch event["type"] as? String {
        case "assistant/message":
            guard let text = Message.assistant(event)?.text, text.contains("]("),
                  let rich = try? AttributedString(markdown: text) else { return [] }
            return rich.runs.enumerated().compactMap { index, run in
                guard let url = run.link, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                      parts.scheme == nil || parts.scheme == "file", parts.host?.isEmpty != false, parts.query == nil,
                      !parts.path.isEmpty, !parts.path.hasPrefix("//"),
                      generatedTypes.contains((parts.path as NSString).pathExtension.lowercased()) else { return nil }
                return Self(id: ID(segment: segment, sequence: seq, index: index), turn: turn, path: parts.path, detail: nil, generated: true, fromReply: true)
            }
        case "deliverables/presented":
            generated = false
            items = data["files"] as? [Object] ?? []
        case "tool/result":
            guard let meta = data["meta"] as? Object, (data["message"] as? Object)?["isError"] as? Bool != true else { return [] }
            generated = true
            if meta["operation"] as? String == "create", let path = meta["path"] as? String,
                      generatedTypes.contains((path as NSString).pathExtension.lowercased()) {
                items = [["path": path]]
            } else { return [] }
        default: return []
        }
        return items.enumerated().compactMap { index, item in
            guard let path = item["path"] as? String, !path.isEmpty else { return nil }
            return Self(id: ID(segment: segment, sequence: seq, index: index), turn: turn, path: path,
                        detail: item["description"] as? String ?? item["mime"] as? String, generated: generated)
        }
    }
}

struct HostTurnFiles: View {
    let host: Harness
    let files: [HostDeliverable]
    @State private var opened: FilePreviewItem?

    /// The files as one card of rows: each file's first page or its type's badge, its name, what it is, its type and
    /// size; a tap opens it straight into its preview.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(files.enumerated()), id: \.element.id) { index, file in
                if index > 0 { SettingsDivider() }
                Button {
                    if !run(file) { opened = FilePreviewItem(source: source(file)) }
                } label: {
                    FileLabel(source: source(file), detail: file.about)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                }.buttonStyle(SettingsRowStyle()).accessibilityIdentifier("turnFile-" + (file.path as NSString).lastPathComponent)
            }
        }
        .background(ChatColors.chip).clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(files.contains(where: { !$0.generated }) ? String(localized: "交付了 \(files.count) 个文件") : String(localized: "生成了 \(files.count) 个文件"))
        .sheet(item: $opened) { item in FilePreviewSheet(source: item.source) }
    }

    /// The file in the workspace of the session it came from (an earlier segment of the main conversation is another
    /// session than the one the chat follows).
    private func source(_ file: HostDeliverable) -> FileSource {
        .workspace(host, path: file.path, scope: file.scope(on: host))
    }

    /// An .html file in this phone's workspace opens as an app, where its scripts run; a preview would
    /// only show it standing still.
    private func run(_ file: HostDeliverable) -> Bool {
        return false
    }
}

struct HostDeliverablesView: View {
    @ObservedObject var chat: Conversation
    let host: Harness
    @State private var error: String?
    @State private var attempt = 0
    @State private var loading = true

    private func row(_ file: HostDeliverable) -> some View {
        FileLabel(source: .workspace(host, path: file.path, scope: file.scope(on: host)), detail: file.about, side: 36)
    }

    var body: some View {
        List {
            Section {
                Text(chat.deliverables.isEmpty ? "还没有文件" : "\(chat.deliverables.count) 个文件")
                    .font(.subheadline).foregroundStyle(ChatColors.muted)
            }.listRowBackground(Color.clear)
            if loading { ProgressView("正在读取对话文件记录…") }
            if let error { Text(error); Button("重试") { attempt += 1 } }
            if !loading, error == nil, chat.deliverables.isEmpty {
                HostEmptyState(symbol: "doc.on.doc", title: String(localized: "还没有产出文件")).listRowBackground(Color.clear)
            }
            let groups = Dictionary(grouping: chat.deliverables, by: \.turnKey)
            let order = chat.deliverables.reduce(into: [String]()) { keys, file in if !keys.contains(file.turnKey) { keys.append(file.turnKey) } }
            ForEach(order, id: \.self) { key in
                if let files = groups[key], let first = files.first {
                    Section(String(localized: "第 \(first.turn) 轮 · ") + (first.generated ? String(localized: "生成") : String(localized: "交付"))) {
                        ForEach(files) { file in
                            // An .html file of this phone's workspace opens as an app; a preview would not run it.
                            NavigationLink { HostDeliverablePreview(host: host, file: file) } label: { row(file) }
                        }
                    }.listRowBackground(ChatColors.chip)
                }
            }
        }.scrollContentBackground(.hidden).background(ChatColors.canvas.ignoresSafeArea()).task(id: attempt) {
            loading = true; error = nil
            defer { loading = false }
            do { try await chat.loadShareHistory() }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

final class DownloadedDeliverable: Transferable, @unchecked Sendable {
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { file in SentTransferredFile(file.url) }
    }
    let url: URL
    init(_ url: URL) { self.url = url }
    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}

/// A workspace file's preview page (`FilePreviewPage`), for the places that list deliverables.
struct HostDeliverablePreview: View {
    let host: Harness
    let file: HostDeliverable
    /// The conversation the file came from, when it is not the one open now (Library · 成果).
    var scope: String? = nil

    var body: some View { FilePreviewPage(source: .workspace(host, path: file.path, scope: scope ?? file.scope(on: host))) }
}
