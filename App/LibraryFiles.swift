import SwiftUI

/// One file a conversation turned out, for Library · 成果.
struct LibraryFile: Identifiable {
    let file: HostDeliverable
    /// The conversation whose workspace holds it.
    let session: String
    let conversation: String
    let date: Date
    var id: String { session + "\u{0}" + file.path }
    var name: String { (file.path as NSString).lastPathComponent }
}

/// The files the recent conversations turned out, across conversations: what each presented as its result and the
/// documents it created. Links in replies are left out: only a check against that turn's tool calls tells whether the
/// file exists. Each conversation's record is read once, and again only after it changed; 无痕旁聊 stay out.
@MainActor
final class LibraryFiles: ObservableObject {
    static let shared = LibraryFiles()
    @Published private(set) var files: [LibraryFile] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    /// What each listed conversation is called (主对话 for its segments), for the apps made in them.
    @Published private(set) var titles: [String: String] = [:]
    private var read: [String: (updated: Int64, files: [LibraryFile])] = [:]
    private weak var host: Harness?
    /// How many of the most recent conversations are read.
    static let recent = 30

    func load(_ host: Harness) async {
        if self.host !== host { self.host = host; read = [:]; files = [] }
        loading = true; error = nil
        defer { loading = false }
        let rows: [HostSessionRow]
        do { rows = try await HostSessionRow.list(host) } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
            return
        }
        let main = Set(PAKernel.mainSegments)
        titles = Dictionary(rows.filter { !PAKernel.isIncognito($0.id) }
            .map { ($0.id, main.contains($0.id) ? String(localized: "主对话") : $0.title) }, uniquingKeysWith: { first, _ in first })
        let chosen = rows
            .filter { !$0.subagent && !$0.blank && (main.contains($0.id) || !$0.unlisted) && !PAKernel.isIncognito($0.id) }
            .sorted { $0.updated > $1.updated }
            .prefix(Self.recent)
        read = read.filter { id, _ in chosen.contains { $0.id == id } }
        publish()
        for row in chosen where read[row.id]?.updated != row.updated {
            guard !Task.isCancelled, self.host === host else { return }
            let title = main.contains(row.id) ? String(localized: "主对话") : row.title
            do {
                let events = try await Self.events(on: host, session: row.id)
                read[row.id] = (row.updated, Self.files(in: events, session: row.id, conversation: title, fallback: row.updated))
                publish()
            } catch {
                if Task.isCancelled { return }
                // A conversation that cannot be read now is tried again next time; the others still show.
            }
        }
    }

    private func publish() {
        files = read.values.flatMap(\.files).sorted { $0.date > $1.date }
    }

    /// The whole record of [session], oldest first.
    private static func events(on host: Harness, session: String) async throws -> [Object] {
        var page = try await host.snapshot(session: session, maxMessages: 100)
        guard let cursor = page["cursor"] as? Int else { return [] }
        var pages: [[Object]] = []
        var before = Int.max
        while true {
            try Task.checkCancellation()
            let (events, more) = try Conversation.olderEvents(in: page, before: before)
            pages.append(events)
            guard more, let first = events.first?["seq"] as? Int else { break }
            before = first
            page = try await host.call("session/page", ["address": ["kind": "session", "sessionId": session],
                "beforeSeq": first, "throughSeq": cursor, "maxMessages": 100])
        }
        return pages.reversed().flatMap { $0 }
    }

    /// One entry per path, the newest; a file presented as the result wins over the same file only created.
    private static func files(in events: [Object], session: String, conversation: String, fallback: Int64) -> [LibraryFile] {
        var byPath: [String: LibraryFile] = [:]
        for event in events {
            let date = Message.eventTime(event) ?? Date(timeIntervalSince1970: Double(fallback) / 1000)
            for file in HostDeliverable.files(in: event) where !file.fromReply {
                if let kept = byPath[file.path], !kept.file.generated, file.generated { continue }
                byPath[file.path] = LibraryFile(file: file, session: session, conversation: conversation, date: date)
            }
        }
        return Array(byPath.values)
    }
}

/// Library · 成果: the files and the apps the conversations turned out, newest day first, filtered to one
/// conversation when one is picked.
struct LibraryOutputs: View {
    let host: Harness?
    @ObservedObject private var library = LibraryFiles.shared
    @State private var conversation: String?

    /// One result: a file, or an app made in a conversation on this phone.
    private enum Item: Identifiable {
        case file(LibraryFile)
        var id: String {
            switch self {
            case .file(let file): "file\u{0}" + file.id
            }
        }
        var date: Date {
            switch self {
            case .file(let file): file.date
            }
        }
        var conversation: String? {
            switch self {
            case .file(let file): file.conversation
            }
        }
    }

    private var items: [Item] {
        var all = library.files.map(Item.file)
        return all.sorted { $0.date > $1.date }
    }

    private var conversations: [String] {
        var seen = Set<String>()
        return items.compactMap { item in
            guard let title = item.conversation, seen.insert(title).inserted else { return nil }
            return title
        }
    }

    private var shown: [Item] {
        guard let conversation else { return items }
        return items.filter { $0.conversation == conversation }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !items.isEmpty { filters.padding(.bottom, 16) }
            if host == nil {
                empty(String(localized: "先连接一台设备"))
            } else if shown.isEmpty {
                if library.loading { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 32) }
                else if let error = library.error { empty(error) }
                else { empty(String(localized: "还没有成果")) }
            }
            let days = Dictionary(grouping: shown) { Calendar.current.startOfDay(for: $0.date) }
            ForEach(days.keys.sorted(by: >), id: \.self) { day in
                SettingsCard(title: Self.day(day)) {
                    let entries = days[day] ?? []
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { SettingsDivider() }
                        switch item {
                        case .file(let file): row(file)
                        }
                    }
                }
            }
            if library.loading && !shown.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8)
            }
        }
        .task(id: host.map(ObjectIdentifier.init)) { if let host { await library.load(host) } }
    }

    private var filters: some View {
        HStack(spacing: 8) {
            LibraryChip(title: String(localized: "全部"), on: conversation == nil) { conversation = nil }
            Menu {
                ForEach(conversations, id: \.self) { title in
                    Button { conversation = title } label: {
                        if conversation == title { Label(title, systemImage: "checkmark") } else { Text(verbatim: title) }
                    }
                }
            } label: {
                LibraryChipLabel(title: conversation ?? String(localized: "按对话"), on: conversation != nil, menu: true)
            }.accessibilityIdentifier("libraryByConversation")
            Spacer(minLength: 0)
        }
    }

    /// A file opens where its conversation would open it: an .html page of this phone's workspace runs as an app under
    /// Pallas's own bar (a preview would not run it, and its bar draws the title straight over the page); anything else
    /// opens the file page.
    @ViewBuilder private func row(_ item: LibraryFile) -> some View {
        if let host {
            let label = FileLabel(source: .workspace(host, path: item.file.path, scope: item.session),
                                  detail: [item.conversation, item.file.about].compactMap { $0 }.joined(separator: String(localized: " · ")),
                                  side: 36, chevron: true)
                .padding(.horizontal, 16).padding(.vertical, 8)
            preview(item, host: host, label: label)
        }
    }


    private func preview(_ item: LibraryFile, host: Harness, label: some View) -> some View {
        NavigationLink {
            HostDeliverablePreview(host: host, file: item.file, scope: item.session)
        } label: { label }
            .buttonStyle(SettingsRowStyle()).accessibilityIdentifier("libraryFile-" + item.name)
    }

    static func day(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return String(localized: "今天") }
        if calendar.isDateInYesterday(date) { return String(localized: "昨天") }
        return date.formatted(.dateTime.month().day())
    }

    private func empty(_ text: String) -> some View {
        Text(verbatim: text).font(.subheadline).foregroundStyle(ChatColors.muted)
            .frame(maxWidth: .infinity).padding(.vertical, 32)
    }
}

/// A filter capsule above the 成果 list: filled with ink when it is the one in force.
struct LibraryChip: View {
    let title: String
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) { LibraryChipLabel(title: title, on: on, menu: false) }.buttonStyle(.pressable)
    }
}

struct LibraryChipLabel: View {
    let title: String
    let on: Bool
    let menu: Bool
    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: title).lineLimit(1)
            if menu { Image(systemName: "chevron.down").font(.caption2.weight(.semibold)) }
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(on ? ChatColors.onPrimary : ChatColors.ink)
        .padding(.horizontal, 14).frame(minHeight: 34)
        .background(on ? ChatColors.primary : ChatColors.chip, in: Capsule())
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
