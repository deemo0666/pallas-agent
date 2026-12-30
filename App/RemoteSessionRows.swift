import CryptoKit
import SwiftUI

/// The drawer's order: 置顶, then by day (今天 / 昨天 / 本周 / 更早; weeks start on Monday).
enum DrawerSection: String, CaseIterable {
    case pinned = "置顶", today = "今天", yesterday = "昨天", week = "本周", earlier = "更早"

    static let days: [Self] = [.today, .yesterday, .week, .earlier]

    static func period(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> Self {
        guard let date else { return .earlier }
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: date)
        let diff = calendar.dateComponents([.day], from: day, to: today).day ?? 0
        if diff <= 0 { return .today }
        if diff == 1 { return .yesterday }
        let weekday = calendar.component(.weekday, from: today)
        let monday = calendar.date(byAdding: .day, value: -((weekday + 5) % 7), to: today) ?? today
        return day >= monday ? .week : .earlier
    }

    var heading: some View { DrawerEyebrow(rawValue.localized) }
}

/// The drawer's side chats as last shown for a scope, kept across launches (UserDefaults): a cold start draws them the
/// same way while the engine starts.
struct DrawerFace: Codable, Equatable {
    struct Row: Codable, Equatable {
        let id: String
        let title: String
        let updated: Date
        /// For the list ordered by creation (kept since 12-05; older faces have none).
        var created: Int64?
        init(id: String, title: String, updated: Date, created: Int64? = nil) {
            self.id = id; self.title = title; self.updated = updated; self.created = created
        }
        init(_ row: HostSessionRow) { self.init(id: row.id, title: row.title, updated: row.updatedDate, created: row.created) }
    }
    var pinned: [Row]
    var rest: [Row]
    /// Enough rows to fill a tall screen; the rest come with the live list.
    static let limit = 60
    var isEmpty: Bool { pinned.isEmpty && rest.isEmpty }

    private static func key(_ scope: String) -> String { "drawerFace." + scope }

    static func load(_ scope: String) -> DrawerFace? {
        UserDefaults.standard.data(forKey: key(scope)).flatMap { try? JSONDecoder().decode(DrawerFace.self, from: $0) }
    }

    /// What the drawer draws for [scope] until the host lists its conversations: the face it last showed, else the
    /// conversations the phone remembers.
    @MainActor static func shown(_ scope: String) -> DrawerFace {
        load(scope) ?? DrawerFace(pinned: [], rest: ConversationIndex.shared.recent
            .filter { $0.scope == scope && !PAKernel.isSegment($0.id) }.prefix(limit)
            .map { Row(id: $0.id, title: $0.title, updated: $0.updated) })
    }

    static func save(_ face: DrawerFace, scope: String) {
        guard let data = try? JSONEncoder().encode(face), data != UserDefaults.standard.data(forKey: key(scope)) else { return }
        UserDefaults.standard.set(data, forKey: key(scope))
    }
}

/// What each host's drawer last showed. The drawer is built anew each time it opens, and listing a
/// host's conversations takes the engine 0.5–6 s once it keeps over a thousand (most of them never
/// prompted), so it draws this at once and asks the host again behind it.
@MainActor
enum DrawerMemory {
    struct Snapshot {
        var rows: [HostSessionRow] = []
        var history: HostReadHistory?
        var waiting: [String: String] = [:]
        var archived: Set<String>?
        var pinned: [String] = []
        var creationTimes: [String: Int64] = [:]
    }
    static var byScope: [String: Snapshot] = [:]

    static func forget(_ scope: String) { byScope[scope] = nil }
}

struct RemoteSessionRows: View {
    let host: Harness
    let scope: String
    let workspace: String
    let query: String
    let open: (String) -> Void
    let share: (HostSessionRow) -> Void
    let archive: ([HostSessionRow]) -> Void
    /// Told which conversations the host confirmed as permanently deleted.
    let deleted: (Set<String>) -> Void
    let archiveBusy: Bool
    let hostName: String
    /// Told when multi-select starts and ends (the drawer may hide its own chrome meanwhile).
    let selectionChanged: (Bool) -> Void
    /// 无痕旁聊 beside the section title, where the host keeps incognito side chats (本机).
    let newIncognito: (() -> Void)?
    /// 新旁聊, the + beside the section title.
    let newChat: (() -> Void)?
    /// What the drawer shows above the side chats (房间): in the same list, so it scrolls away with them as on the Mac.
    let lead: AnyView?

    @State private var archived = Set<String>()
    @State private var pinned: [String] = []
    @State private var followReady = false
    @State private var archiveIssue: String?
    @State private var restoreIssue: String?
    @State private var restoring: String?
    @State private var rows: [HostSessionRow] = []
    /// `rows` are the kept face, not yet the host's: its first page or listing replaces them.
    @State private var fromFace = false
    @State private var creationTimes: [String: Int64] = [:]
    @State private var history: HostReadHistory?
    @State private var waiting: [String: String] = [:]
    @State private var more = false
    @State private var error: String?
    @State private var loading = true
    @State private var revision = 0
    @State private var renaming: HostSessionRow?
    @State private var renameText = ""
    @State private var selection: Set<String>?
    @State private var notice: DrawerNotice?
    @State private var listSheet = false
    @State private var afterSheet: (() -> Void)?
    @State private var archivedPage = false
    /// Only hosts whose engine has workspace/deleteSession offer 永久删除.
    @State private var deletable = false
    @State private var confirming: [HostSessionRow]?
    @State private var deleting = false
    @State private var pendingOpen: String?
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var layout: HostFolderLibrary

    init(host: Harness, scope: String, workspace: String, query: String, open: @escaping (String) -> Void, share: @escaping (HostSessionRow) -> Void,
         archive: @escaping ([HostSessionRow]) -> Void, deleted: @escaping (Set<String>) -> Void, archiveBusy: Bool,
         hostName: String = String(localized: "我的电脑"), selectionChanged: @escaping (Bool) -> Void = { _ in },
         newIncognito: (() -> Void)? = nil, newChat: (() -> Void)? = nil, lead: AnyView? = nil) {
        self.host = host; self.scope = scope; self.workspace = workspace; self.query = query; self.open = open; self.share = share
        self.archive = archive; self.deleted = deleted; self.archiveBusy = archiveBusy
        self.hostName = hostName; self.selectionChanged = selectionChanged; self.newIncognito = newIncognito
        self.newChat = newChat; self.lead = lead
        _layout = StateObject(wrappedValue: HostFolderLibrary(scope: scope))
        if let kept = DrawerMemory.byScope[scope] {
            _rows = State(initialValue: kept.rows)
            _history = State(initialValue: kept.history)
            _waiting = State(initialValue: kept.waiting)
            _creationTimes = State(initialValue: kept.creationTimes)
            if let archived = kept.archived {
                _archived = State(initialValue: archived)
                _pinned = State(initialValue: kept.pinned)
            }
        } else if query.isEmpty, case let face = DrawerFace.shown(scope), !face.isEmpty {
            // A cold start: the side chats drawn while the engine started stay until the host lists its own, instead
            // of placeholder bars between the two.
            _rows = State(initialValue: (face.pinned + face.rest).map(HostSessionRow.init(face:)))
            _pinned = State(initialValue: face.pinned.map(\.id))
            _fromFace = State(initialValue: true)
        }
    }

    // MARK: What the list shows

    private func timestamp(_ row: HostSessionRow) -> Int64? { layout.byCreation ? row.created : row.updated }
    private func date(_ row: HostSessionRow) -> Date? { timestamp(row).map { Date(timeIntervalSince1970: Double($0) / 1000) } }
    private var pinnedSet: Set<String> { Set(pinned) }

    private func sorted(_ items: [HostSessionRow]) -> [HostSessionRow] {
        items.sorted { left, right in
            let lhs = timestamp(left) ?? .min, rhs = timestamp(right) ?? .min
            return lhs == rhs ? left.id < right.id : lhs > rhs
        }
    }

    /// This host's conversations (archived ones only while searching).
    private var listed: [HostSessionRow] {
        sorted(rows.filter { !(query.isEmpty && archived.contains($0.id)) })
    }

    private func marker(_ row: HostSessionRow) -> DrawerMarker? {
        if let kind = waiting[row.id] { return .pending(kind) }
        if row.running { return .running }
        return history?.unread(row, current: host.sessionID) == true ? .unread : nil
    }

    private struct Blocks {
        var pinned: [HostSessionRow] = []
        var days: [DrawerSection: [HostSessionRow]] = [:]
    }

    /// 置顶 (the host's pin order), then by day.
    private func blocks(_ items: [HostSessionRow]) -> Blocks {
        var result = Blocks()
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let pins = pinnedSet
        result.pinned = pinned.compactMap { byID[$0] }
        result.days = Dictionary(grouping: items.filter { !pins.contains($0.id) }) { DrawerSection.period(date($0)) }
        return result
    }

    // MARK: Body

    var body: some View {
        let items = listed
        VStack(spacing: 0) {
            // Picking rows keeps its bar in place; otherwise 房间 and the 旁聊 title scroll with the rows.
            if selection != nil { header(items) }
            List {
                if selection == nil {
                    if let lead { lead.drawerListRow() }
                    header(items).drawerListRow()
                }
                content(items)
            }
                .listStyle(.plain).scrollContentBackground(.hidden).environment(\.defaultMinListRowHeight, 1)
            if let selection { selectionBar(selection, items) }
        }
        .overlay(alignment: .bottom) { DrawerNoticeBar(notice: $notice).animation(Motion.arrive, value: notice?.id) }
        .task(id: "\(scenePhase)/\(revision)") {
            guard scenePhase == .active else { return }
            await follow()
        }
        .task(id: ObjectIdentifier(host)) { deletable = (try? await host.checkDeletionSupport()) != nil }
        .confirmationDialog(confirming.map { $0.count == 1 ? String(localized: "永久删除「\($0[0].title)」？") : String(localized: "永久删除 \($0.count) 个对话？") } ?? "",
                            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible, presenting: confirming) { chosen in
            Button("永久删除", role: .destructive) { permanentlyDelete(chosen) }
        } message: { _ in Text("删除后无法恢复。") }
        .task(id: "\(revision)/\(scenePhase)/\(query)/\(layout.byCreation)") {
            guard scenePhase == .active else { return }
            loading = true; error = nil; more = false
            if !query.isEmpty { rows = [] }
            if !query.isEmpty { do { try await Task.sleep(for: .milliseconds(180)) } catch { return } }
            var first = query.isEmpty ? (start: ContinuousClock.now, kept: rows.count) : nil
            // Asked beside the first full listing, never in front of it: whichever lands first is drawn.
            let recent = query.isEmpty && (rows.isEmpty || fromFace) ? Task { await showRecent() } : nil
            defer { recent?.cancel() }
            while !Task.isCancelled {
                do { try await refresh() }
                catch { if !Task.isCancelled { self.error = error.localizedDescription; loading = false } }
                if let opened = first {
                    let elapsed = (ContinuousClock.now - opened.start).components
                    let ms = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
                    UITrace.note("drawer listed \(ms) ms rows=\(rows.count) shown-at-open=\(opened.kept)\(self.error == nil ? "" : " error")")
                    first = nil
                }
                let active = rows.contains(where: \.running) || !waiting.isEmpty
                do { try await Task.sleep(for: .seconds(active ? 5 : 30)) } catch { return }
            }
        }
        .refreshable { do { try await refresh() } catch { self.error = error.localizedDescription } }
        .onChange(of: items.map(\.id)) { _, ids in
            if let selection { self.selection = selection.intersection(ids) }
        }
        .sheet(isPresented: $listSheet, onDismiss: { let next = afterSheet; afterSheet = nil; next?() }) { listSheetContent }
        .fullScreenCover(isPresented: $archivedPage, onDismiss: openRestoredSession) { archivedSearch }
        .alert("重命名对话", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { row in
            TextField("对话标题", text: $renameText)
            Button("取消", role: .cancel) {}
            Button("保存") { rename(row, to: renameText) }
        }
        .onChange(of: query) { _, _ in if selection != nil { selection = [] } }
    }

    private var archivedSearch: some View {
        HostSessionSearchPage(host: host, hostName: hostName, archivedOnly: true) { pendingOpen = $0 }
            .desktopSheet(width: 500, height: 420)
    }

    private func openRestoredSession() {
        if let id = pendingOpen { open(id) }
        pendingOpen = nil
    }

    @ViewBuilder private func header(_ items: [HostSessionRow]) -> some View {
        if let selection {
            let ids = items.map(\.id)
            let all = !ids.isEmpty && ids.allSatisfy(selection.contains)
            DrawerSelectionHeader(count: selection.count, allSelected: all, canSelectAll: !ids.isEmpty,
                                  toggleAll: { self.selection = all ? [] : Set(ids) }, done: { endSelection() })
        } else {
            DrawerSideChatsHeader(incognito: newIncognito, newChat: newChat)
                .contentShape(Rectangle())
                .contextMenu {
                    Picker(selection: Binding(get: { layout.byCreation }, set: { layout.sortByCreation($0) })) {
                        Text("最近活动").tag(false)
                        Text("创建时间").tag(true)
                    } label: { Label("排序", systemImage: "arrow.up.arrow.down") }
                    if !archived.isEmpty { Button { archivedPage = true } label: { Label("已归档", systemImage: "archivebox") } }
                    if !items.isEmpty { Button { startSelection([]) } label: { Label("多选", systemImage: "checkmark.circle") } }
                }
        }
    }

    @ViewBuilder private func content(_ items: [HostSessionRow]) -> some View {
        if let archiveIssue {
            VStack(alignment: .leading, spacing: 4) {
                Text(archiveIssue).font(.caption).foregroundStyle(ChatColors.muted)
                Button("重新同步归档状态") { revision += 1 }.font(.caption.weight(.medium))
            }.listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
        if let restoreIssue { issueLine(restoreIssue) }
        if let issue = layout.issue { issueLine(issue) }
        if let error, !rows.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(error).font(.caption).foregroundStyle(ChatColors.muted)
                Button("重试") { revision += 1 }.font(.caption.weight(.medium))
            }.listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
        if rows.isEmpty && loading && error == nil {
            DrawerSkeleton()
        } else if rows.isEmpty, let error {
            DrawerEmptyView(symbol: "wifi.exclamationmark", title: String(localized: "对话列表加载失败"), message: error, action: (String(localized: "重试"), { revision += 1 }))
        } else if !query.isEmpty {
            if items.isEmpty { DrawerEmptyView(symbol: "magnifyingglass", title: String(localized: "没有相关对话")) }
            ForEach(items, id: \.id) { sessionRow($0) }
            if more { Text("设备还有更多匹配，请缩小搜索范围。").font(.caption).foregroundStyle(ChatColors.muted).listRowSeparator(.hidden).listRowBackground(Color.clear) }
        } else if items.isEmpty {
            DrawerEmptyView(symbol: "bubble.left.and.bubble.right", title: String(localized: "还没有对话"))
        } else {
            grouped(blocks(items))
        }
        // The archived ones, one quiet row under the list (the title's long press has it too).
        if query.isEmpty, !archived.isEmpty, selection == nil {
            Button { archivedPage = true } label: {
                DrawerLine {
                    DrawerMark(symbol: "archivebox")
                } words: {
                    Text("已归档 · \(archived.count)").font(.body)
                }.opacity(0.62)
            }
            .buttonStyle(.plain)
            .drawerListRow()
            .accessibilityIdentifier("drawerArchived")
        }
    }

    private func issueLine(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(DrawerPalette.danger).listRowBackground(Color.clear).listRowSeparator(.hidden)
    }

    @ViewBuilder private func grouped(_ blocks: Blocks) -> some View {
        if !blocks.pinned.isEmpty {
            DrawerEyebrow(String(localized: "置顶"))
            ForEach(blocks.pinned, id: \.id) { sessionRow($0) }
        }
        // The rest, newest first: the time at each row's end already says the day, so no day headings.
        let rest = DrawerSection.days.flatMap { blocks.days[$0] ?? [] }
        if !blocks.pinned.isEmpty && !rest.isEmpty { DrawerPinnedEnd() }
        ForEach(rest, id: \.id) { sessionRow($0) }
    }

    private func sessionRow(_ row: HostSessionRow) -> some View {
        let current = row.id == host.sessionID
        let chosen = selection?.contains(row.id)
        let mark = marker(row)
        let isArchived = archived.contains(row.id)
        return Button {
            if selection != nil {
                if chosen == true { selection?.remove(row.id) } else { selection?.insert(row.id) }
            } else if isArchived { restore(row) }
            else { open(row.id) }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                DrawerSessionLabel(title: row.title, current: current, selection: chosen,
                                   marker: isArchived ? nil : mark,
                                   time: ConversationSearchView.dateLabel(row.updatedDate),
                                   incognito: PAKernel.isIncognito(row.id))
                if let snippet = row.snippet, snippet != row.title {
                    Text(snippet).font(.caption).foregroundStyle(ChatColors.muted).lineLimit(2).padding(.bottom, 6)
                }
            }
        }
        .foregroundStyle(ChatColors.ink)
        .listRowInsets(EdgeInsets(top: 0, leading: DrawerGrid.words, bottom: 0, trailing: DrawerGrid.end))
        .listRowSeparator(.hidden)
        .listRowBackground(DrawerRowFill(on: selection != nil ? chosen == true : current))
        .accessibilityLabel(DrawerSessionLabel.spoken(row.title, marker: isArchived ? nil : mark, pinned: false) + (isArchived ? String(localized: "，已归档") : ""))
        .accessibilityIdentifier("hostSession-" + row.id)
        .accessibilityValue(current ? "当前对话" : "")
        .accessibilityAddTraits(chosen == true ? .isSelected : [])
        .contextMenu { if selection == nil { menu(row, isArchived: isArchived) } }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if selection == nil {
                if !isArchived { Button("归档") { archive([row]) }.disabled(!followReady || archiveBusy) }
                if deletable { Button("永久删除") { confirming = [row] }.tint(.red).disabled(archiveBusy || deleting) }
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if selection == nil, followReady, !isArchived {
                Button(pinnedSet.contains(row.id) ? "取消置顶" : "置顶") { pin([row.id], !pinnedSet.contains(row.id)) }
            }
        }
    }

    @ViewBuilder private func menu(_ row: HostSessionRow, isArchived: Bool) -> some View {
        if followReady && !isArchived {
            let on = pinnedSet.contains(row.id)
            Button { pin([row.id], !on) } label: { Label(on ? "取消置顶" : "置顶", systemImage: on ? "pin.slash" : "pin") }
        }
        Button { renameText = row.title; renaming = row } label: { Label("重命名", systemImage: "pencil") }
        Button { share(row) } label: { Label("分享", systemImage: "square.and.arrow.up") }
        Button { startSelection([row.id]) } label: { Label("多选", systemImage: "checkmark.circle") }
        if isArchived {
            Button { restore(row) } label: { Label("恢复并打开", systemImage: "tray.and.arrow.up") }.disabled(!followReady || restoring != nil)
        } else {
            Button { archive([row]) } label: {
                Label { Text("归档"); Text("进行中的一轮会停止") } icon: { Image(systemName: "archivebox") }
            }.disabled(!followReady || archiveBusy)
        }
        if deletable {
            Button(role: .destructive) { confirming = [row] } label: { Label("永久删除", systemImage: "trash") }.disabled(archiveBusy || deleting)
        }
    }

    private func selectionBar(_ selection: Set<String>, _ items: [HostSessionRow]) -> some View {
        let chosen = items.filter { selection.contains($0.id) }
        let allPinned = !selection.isEmpty && selection.allSatisfy(pinnedSet.contains)
        return DrawerSelectionBar(any: !chosen.isEmpty, allPinned: allPinned, canPin: followReady && !archiveBusy,
                                  canArchive: followReady && !archiveBusy && chosen.contains { !archived.contains($0.id) },
                                  canDelete: !chosen.isEmpty && !archiveBusy && !deleting,
                                  pin: { pin(chosen.map(\.id), !allPinned, batch: true) },
                                  archive: { archive(chosen.filter { !archived.contains($0.id) }); endSelection() },
                                  delete: deletable ? { if !chosen.isEmpty { confirming = chosen } } : nil)
    }

    private var listSheetContent: some View {
        DrawerListSheet(byCreation: layout.byCreation, sort: { layout.sortByCreation($0) }) { action in
            switch action {
            case .archived: afterSheet = { archivedPage = true }
            case .select: afterSheet = { startSelection([]) }
            }
        }
    }

    // MARK: Actions

    private func startSelection(_ ids: Set<String>) { selection = ids; selectionChanged(true) }
    private func permanentlyDelete(_ chosen: [HostSessionRow]) {
        deleting = true
        Task {
            let (gone, failures) = await HostDeletion.remove(chosen, from: host, scope: scope)
            rows.removeAll { gone.contains($0.id) }
            DrawerMemory.byScope[scope]?.rows.removeAll { gone.contains($0.id) }
            deleting = false
            if !gone.isEmpty { deleted(gone) }
            if let failure = failures.first { notice = DrawerNotice(text: failure) }
            else { notice = DrawerNotice(text: gone.count == 1 ? String(localized: "已永久删除「\(chosen[0].title)」") : String(localized: "已永久删除 \(gone.count) 个对话")) }
        }
    }

    private func endSelection() { selection = nil; selectionChanged(false) }

    private func pin(_ ids: [String], _ on: Bool, batch: Bool = false) {
        Task {
            let order = on ? Array(ids.reversed().filter { !pinnedSet.contains($0) }) : ids
            var done = 0
            for id in order {
                do {
                    let reply = try await host.call(on ? "workspace/pinSession" : "workspace/unpinSession", ["sessionId": id])
                    guard let list = reply["pinnedSessionIds"] as? [String] else { throw HostError(String(localized: "没收到设备的确认，置顶可能没生效。刷新后看看。")) }
                    pinned = list
                    done += 1
                } catch { continue }
            }
            if batch { endSelection() }
            if done == 0 && !order.isEmpty { notice = DrawerNotice(text: on ? String(localized: "没能置顶，稍后再试") : String(localized: "没能取消置顶，稍后再试")) }
            else if batch { notice = DrawerNotice(text: on ? String(localized: "已置顶 \(done) 个对话") : String(localized: "已取消置顶 \(done) 个对话")) }
        }
    }

    private func rename(_ row: HostSessionRow, to text: String) {
        let title = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        guard !title.isEmpty, title != row.title else { return }
        Task {
            do {
                let result = try await host.call("session/rename", ["sessionId": row.id, "title": title])
                guard let confirmed = result["title"] as? String, !confirmed.isEmpty, result["seq"] as? Int != nil else {
                    throw HostError(String(localized: "没收到设备的确认，重命名可能没生效。刷新后看看。"))
                }
                revision += 1
            } catch { notice = DrawerNotice(text: String(localized: "没能重命名，稍后再试")) }
        }
    }

    private func restore(_ row: HostSessionRow) {
        guard followReady, restoring == nil else { return }
        restoring = row.id; restoreIssue = nil
        Task {
            defer { restoring = nil }
            do {
                try await host.setArchived(false, session: row.id)
                open(row.id)
            } catch { restoreIssue = String(localized: "没能恢复「") + row.title + String(localized: "」，稍后再试。") }
        }
    }

    /// The host's archived set and pins: the baseline, then its changes.
    private func follow() async {
        followReady = false
        do {
            let stream = try await host.stream("workspace/follow", args: [:])
            defer { stream.cancel() }
            while !Task.isCancelled {
                let frame = try await stream.next()
                try Task.checkCancellation()
                switch frame["type"] as? String {
                case "baseline", "replace":
                    let value = frame["value"] as? Object ?? [:]
                    guard let ids = value["archivedSessionIds"] as? [String] else { throw HostError(String(localized: "设备未提供归档状态。")) }
                    archived = Set(ids)
                    pinned = value["pinnedSessionIds"] as? [String] ?? []
                    followReady = true; archiveIssue = nil
                    remember()
                    moveLegacyPins()
                case "archived":
                    guard let ids = frame["archivedSessionIds"] as? [String] else { throw HostError(String(localized: "设备未提供归档状态。")) }
                    archived = Set(ids)
                case "pinned":
                    if let ids = frame["pinnedSessionIds"] as? [String] { pinned = ids }
                default: continue
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            followReady = false; archiveIssue = String(localized: "无法同步设备归档状态。") + error.localizedDescription
        }
    }

    /// Pins used to live on this phone only; they now belong to the host (shared with DSH Web).
    private func moveLegacyPins() {
        let legacy = layout.legacyPins
        guard !legacy.isEmpty else { return }
        layout.setPinned(legacy, false)
        let order = legacy.subtracting(pinnedSet).subtracting(archived).sorted()
        guard !order.isEmpty else { return }
        Task {
            for id in order {
                if let reply = try? await host.call("workspace/pinSession", ["sessionId": id]),
                   let list = reply["pinnedSessionIds"] as? [String] { pinned = list }
            }
        }
    }

    /// First opening of a launch with nothing kept: the embedded engine's most recent conversations, which
    /// it answers from memory in milliseconds, while the whole list (over a thousand rows on a phone used
    /// for months) takes a second or more. The running and current conversations are always in the page,
    /// so the read history is updated from it as from the whole list.
    private func showRecent() async {
        let start = ContinuousClock.now
        func ms() -> Int64 { let d = (ContinuousClock.now - start).components; return d.seconds * 1000 + d.attoseconds / 1_000_000_000_000_000 }
        let page: [HostSessionRow]?
        do { page = try await HostSessionRow.recent(host, limit: 40) }
        catch { UITrace.note("drawer recent failed after \(ms()) ms: \(error)"); return }
        guard let page, !Task.isCancelled else { return }
        guard rows.isEmpty || fromFace else { UITrace.note("drawer recent \(ms()) ms, after the full list"); return }
        history = HostReadHistory.update(page, current: host.sessionID, scope: scope)
        rows = page.filter { !$0.subagent && !$0.unlisted && !($0.blank && $0.id != host.sessionID) }
        fromFace = false
        UITrace.note("drawer recent \(ms()) ms rows=\(rows.count)")
    }

    private func refresh() async throws {
        let clock = ContinuousClock.now
        let all = try await HostSessionRow.list(host)
        let listed = ContinuousClock.now
        var pending: [String: String] = [:]
        var statusError: String?
        let candidates = all.filter { $0.available && $0.running }
        defer {
            func ms(_ d: Duration) -> Int64 { d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000 }
            // Only slow ones: the drawer refreshes every 5–30 s while it is open.
            if ms(ContinuousClock.now - clock) > 1500 {
                UITrace.note("drawer refresh slow: list \(ms(listed - clock)) ms, then \(ms(ContinuousClock.now - listed)) ms, states=\(candidates.count) rows=\(all.count) byCreation=\(layout.byCreation)")
            }
        }
        if !candidates.isEmpty {
            let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for row in candidates {
                try Task.checkCancellation()
                let input: [String]
                do {
                    let state = try await host.call("session/state", ["sessionId": row.id])
                    guard let kinds = state["pendingInput"] as? [String] else { throw HostError(String(localized: "设备未提供待确认状态。")) }
                    input = kinds
                } catch {
                    try Task.checkCancellation()
                    statusError = String(localized: "未能读取全部待确认状态。") + error.localizedDescription
                    break
                }
                if input.contains("approval") || input.contains("question") {
                    var owner = row, path = Set<String>()
                    while owner.subagent, let parent = owner.parent.flatMap({ byID[$0] }), path.insert(owner.id).inserted { owner = parent }
                    if pending[owner.id] != String(localized: "待确认") { pending[owner.id] = input.contains("approval") ? String(localized: "待确认") : String(localized: "待回答") }
                }
            }
        }
        var results = all.filter { !$0.subagent && !$0.unlisted && !($0.blank && $0.id != host.sessionID) }
        var truncated = false
        if !query.isEmpty {
            var snippets: [String: String] = [:]
            do {
                let search = try await host.call("session/search", ["query": query])
                guard let hits = search["items"] as? [Object] else { throw HostError(String(localized: "设备未返回搜索结果。")) }
                for hit in hits {
                    if let id = hit["sessionId"] as? String, let text = hit["snippet"] as? String { snippets[id] = ConversationSearchView.plainSnippet(text) }
                }
                truncated = search["hasMore"] as? Bool == true
            } catch {
                try Task.checkCancellation()
                statusError = String(localized: "内容搜索失败，仅显示标题匹配")
            }
            results = results.compactMap { row in
                var row = row
                row.snippet = snippets[row.id]
                return row.snippet != nil || row.title.localizedCaseInsensitiveContains(query) ? row : nil
            }
        }
        try Task.checkCancellation()
        if layout.byCreation {
            // A host whose list carries no creation time (a computer on the stock engine) is asked per
            // conversation, a few at a time; what it answered is kept, since it never changes.
            let missing = results.filter { $0.created == nil && creationTimes[$0.id] == nil }
            if !missing.isEmpty {
                let host = host
                var failed = false
                await withTaskGroup(of: (String, Int64?).self) { group in
                    var next = missing.makeIterator()
                    func add() -> Bool {
                        guard let row = next.next() else { return false }
                        group.addTask { @MainActor in (row.id, try? await row.creationTime(on: host)) }
                        return true
                    }
                    for _ in 0..<8 where add() {}
                    while let (id, created) = await group.next() {
                        if let created { creationTimes[id] = created } else { failed = true }
                        if !Task.isCancelled { _ = add() }
                    }
                }
                try Task.checkCancellation()
                if failed { statusError = String(localized: "部分对话的创建时间不可用。") + (statusError ?? "") }
            }
            for index in results.indices where results[index].created == nil { results[index].created = creationTimes[results[index].id] }
        }
        try Task.checkCancellation()
        history = HostReadHistory.update(all, current: host.sessionID, scope: scope)
        rows = results; fromFace = false; waiting = pending; more = truncated; error = statusError; loading = false
        if query.isEmpty { remember() }
    }

    /// Keeps what the drawer shows for its next opening (search results are not kept).
    private func remember() {
        var kept = DrawerMemory.byScope[scope] ?? DrawerMemory.Snapshot()
        if query.isEmpty { kept.rows = rows; kept.history = history; kept.waiting = waiting }
        kept.creationTimes = creationTimes
        if followReady { kept.archived = archived; kept.pinned = pinned }
        DrawerMemory.byScope[scope] = kept
        // Across launches too: what the list shows, for the next cold start to draw before the engine is up.
        if query.isEmpty, followReady {
            let shown = blocks(listed)
            DrawerFace.save(DrawerFace(pinned: shown.pinned.map(DrawerFace.Row.init),
                                       rest: DrawerSection.days.flatMap { shown.days[$0] ?? [] }.prefix(DrawerFace.limit).map(DrawerFace.Row.init)),
                            scope: scope)
        }
    }
}

// MARK: - 搜索对话

/// One conversation the search page can find.
struct ConversationSearchEntry: Identifiable {
    let id: String
    let title: String
    let updated: Date
    let running: Bool
    let archived: Bool
    let folder: String?
}

/// Where the search page looks: a host (titles here, content via `session/search`) or this phone.
enum ConversationSearchSource {
    case host(Harness)
}

/// 「搜索对话」 over the active host's conversations: titles match as you type,
/// the host's message-content search adds hits with an excerpt, archived ones
/// come last and are restored before opening. Hands the picked session id to
/// [open] and closes itself. The main conversation is one of them; the days of it
/// that match stand under it, and one that is over opens as it was, to read.
struct HostSessionSearchPage: View {
    let host: Harness
    var hostName = String(localized: "我的电脑")
    var archivedOnly = false
    let open: (String) -> Void

    var body: some View {
        ConversationSearchView(source: .host(host), hostName: hostName, archivedOnly: archivedOnly, open: open)
    }
}

struct ConversationSearchView: View {
    let source: ConversationSearchSource
    let hostName: String
    let archivedOnly: Bool
    let open: (String) -> Void

    private enum Content: Equatable { case idle, pending, ready(more: Bool), unsupported, failed }
    private struct Hit: Identifiable {
        let entry: ConversationSearchEntry
        let snippet: String?
        var id: String { entry.id }
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dismiss) private var dismiss
    /// 外壳以淡入页打开时由它收起（淡出），否则照常 dismiss。
    @Environment(\.closeSearch) private var closeSearch
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var entries: [ConversationSearchEntry]?
    @State private var loadIssue: String?
    @State private var attempt = 0
    /// What the host's message search found, as it said it.
    @State private var found: [(id: String, snippet: String)] = []
    @State private var hitsQuery = ""
    @State private var content = Content.idle
    @State private var restoreTarget: ConversationSearchEntry?
    @State private var restoreIssue: String?
    @State private var restoring = false
    /// The main conversation with Pallas: its segments stay out of the list, but it is searched as one conversation,
    /// listed under its current (or newest) segment, which opens it.
    @State private var mainIDs: Set<String> = []
    @State private var mainEntryID: String?
    /// When each segment last had a message.
    @State private var mainDates: [String: Date] = [:]

    private var trimmed: String { String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)) }
    private var terms: [String] {
        var out: [String] = []
        for term in trimmed.split(whereSeparator: \.isWhitespace).map(String.init) where !out.contains(where: { $0.compare(term, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }) {
            out.append(term)
        }
        return out
    }
    private var current: String? {
        switch source {
        case .host(let host): host.sessionID
        }
    }

    private func close() {
        if let closeSearch { closeSearch() } else { dismiss() }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ChatIcon(label: String(localized: "返回"), symbol: "arrow.left") { close() }
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(ChatColors.muted)
                    TextField(archivedOnly ? "已归档" : "搜索对话", text: $query).scaledFont(15)
                        .textFieldStyle(.plain).focused($focused).submitLabel(.search).onSubmit { focused = false }
                        .autocorrectionDisabled().accessibilityIdentifier("conversationSearchField")
                    if !query.isEmpty {
                        Button { query = ""; focused = true } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(ChatColors.muted)
                        }.buttonStyle(.plain).accessibilityLabel("清除")
                    }
                }.padding(.horizontal, 13).padding(.vertical, 6).frame(minHeight: 44).chatCapsule()
            }.foregroundStyle(ChatColors.ink).padding(.horizontal, 12).padding(.vertical, 6)
            results
        }
        .background(ChatColors.page.ignoresSafeArea())
        .task(id: attempt) { await load() }
        .task(id: "\(trimmed)/\(attempt)") { await searchContent(trimmed) }
        .onAppear { if !archivedOnly { focused = true } }
        .sheet(item: $restoreTarget) { entry in restoreSheet(entry) }
    }

    /// A hit in any segment of the main conversation is a hit in the main conversation.
    private var hits: [(id: String, snippet: String)] { found.map { (mainIDs.contains($0.id) ? mainEntryID ?? $0.id : $0.id, $0.snippet) } }


    // MARK: Results

    @ViewBuilder private var results: some View {
        if entries == nil, let loadIssue {
            notice("wifi.exclamationmark", String(localized: "对话列表加载失败"), loadIssue, action: (String(localized: "重试"), { self.loadIssue = nil; attempt += 1 }))
        } else if trimmed.isEmpty && !archivedOnly {
            notice("magnifyingglass", String(localized: "搜索「") + hostName + String(localized: "」上的对话"),
                   content == .unsupported ? String(localized: "按标题查找，含已归档的对话") : String(localized: "按标题和内容查找，含已归档的对话"))
        } else if let entries {
            let (active, archived) = derive(entries)
            if archivedOnly && trimmed.isEmpty && archived.isEmpty {
                notice("archivebox", String(localized: "已归档"), String(localized: "还没有对话"))
            } else if active.isEmpty && archived.isEmpty {
                if content == .pending { footer.padding(.top, 12); Spacer() }
                else {
                    ScrollView {
                        notice("magnifyingglass", String(localized: "没有相关对话"), nil)
                        footer.frame(maxWidth: .infinity)
                    }.scrollDismissesKeyboard(.interactively)
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(active) { hit in
                            row(hit)
                        }
                        if !archived.isEmpty {
                            Text("已归档").font(.caption.weight(.medium)).foregroundStyle(ChatColors.muted)
                                .padding(.horizontal, 12).padding(.top, 18).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
                            ForEach(archived) { row($0) }
                        }
                        footer
                    }.padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 24)
                }.scrollDismissesKeyboard(.interactively)
            }
        } else {
            notice("hourglass", String(localized: "正在加载对话…"), nil)
        }
    }

    @ViewBuilder private var footer: some View {
        switch content {
        case .pending:
            HStack(spacing: 8) { ProgressView().controlSize(.mini); Text("正在搜索消息内容…") }
                .font(.caption).foregroundStyle(ChatColors.muted).padding(.horizontal, 12).padding(.top, 14)
        case .unsupported:
            Text("这台设备仅支持按标题搜索").font(.caption).foregroundStyle(ChatColors.muted).padding(.horizontal, 12).padding(.top, 14)
        case .failed:
            HStack(spacing: 8) {
                Text("内容搜索失败，仅显示标题匹配")
                Button("重试") { attempt += 1 }.font(.caption.weight(.medium))
            }.font(.caption).foregroundStyle(ChatColors.muted).padding(.horizontal, 12).padding(.top, 14)
        default: EmptyView()
        }
    }

    private func notice(_ symbol: String, _ title: String, _ body: String?, action: (String, () -> Void)? = nil) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 28)).foregroundStyle(ChatColors.muted).padding(.bottom, 4)
            Text(verbatim: title).font(.headline).foregroundStyle(ChatColors.ink).multilineTextAlignment(.center)
            if let body { Text(body).font(.subheadline).foregroundStyle(ChatColors.muted).multilineTextAlignment(.center) }
            if let action { Button(action.0, action: action.1).padding(.top, 4) }
            Spacer(minLength: 0)
        }.padding(.horizontal, 32).padding(.top, 56).frame(maxWidth: .infinity)
    }

    private func row(_ hit: Hit) -> some View {
        let entry = hit.entry
        let on = entry.id == current
        let date = Self.dateLabel(entry.updated)
        let excerpt = hit.snippet.flatMap { $0.isEmpty ? nil : Self.excerpt($0, terms: terms) }
        let spoken: [String?] = [entry.title, entry.running ? String(localized: "正在运行") : nil, entry.archived ? String(localized: "已归档") : nil, date, excerpt]
        return Button {
            if entry.archived { restoreIssue = nil; restoreTarget = entry } else { pick(entry.id) }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(Self.highlight(entry.title, terms: terms)).scaledFont(15, weight: on ? .semibold : .medium)
                        .foregroundStyle(entry.archived ? ChatColors.muted : ChatColors.ink).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if entry.running { DrawerBusyDot() }
                    if !typeSize.isAccessibilitySize { Text(date).font(.caption2.monospacedDigit()).foregroundStyle(ChatColors.muted) }
                }
                if typeSize.isAccessibilitySize { Text(date).font(.caption2.monospacedDigit()).foregroundStyle(ChatColors.muted) }
                if let folder = entry.folder {
                    HStack(spacing: 4) {
                        Image(systemName: "folder").scaledFont(11)
                        Text(Self.highlight(folder, terms: terms)).lineLimit(1)
                    }.font(.caption).foregroundStyle(ChatColors.muted)
                }
                if let excerpt {
                    Text(Self.highlight(excerpt, terms: terms)).scaledFont(13).foregroundStyle(ChatColors.muted).lineLimit(2)
                }
            }
            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 11).frame(maxWidth: .infinity, alignment: .leading)
            .background(DrawerRowFill(on: on).padding(.horizontal, -DrawerGrid.edge))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken.compactMap { $0 }.joined(separator: String(localized: "，")))
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("searchResult-" + entry.id)
    }


    private func restoreSheet(_ entry: ConversationSearchEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: entry.title).font(.headline).foregroundStyle(ChatColors.ink).lineLimit(2)
            Text("已归档的对话需先恢复，才能打开").font(.subheadline).foregroundStyle(ChatColors.muted)
            Button { restore(entry) } label: {
                HStack {
                    if restoring { ProgressView() } else { Image(systemName: "tray.and.arrow.up") }
                    Text("恢复并打开")
                    Spacer()
                }.padding(.horizontal, 16).frame(minHeight: 48).foregroundStyle(ChatColors.ink)
                    .background(ChatColors.chip, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }.buttonStyle(.plain).disabled(restoring).padding(.top, 6)
            if let restoreIssue { Text(restoreIssue).font(.footnote).foregroundStyle(DrawerPalette.danger) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20).padding(.top, 28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ChatColors.page.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: Data

    private func load() async {
        switch source {
        case .host(let host):
            do {
                let all = try await HostSessionRow.list(host)
                let rows = all.filter { !$0.subagent && !$0.unlisted && !$0.blank }
                // 本机's segments as the main conversation keeps them; another device's as it said when switched to.
                let mains = all.filter { host.usesEmbeddedEngine ? PAKernel.isSegment($0.id) : HostSessionRow.deviceMains.contains($0.id) }
                let newest = mains.max { $0.updated < $1.updated }
                let current = host.usesEmbeddedEngine ? PAKernel.storedCurrent.flatMap { id in mains.contains { $0.id == id } ? id : nil } : nil
                let stream = try await host.stream("workspace/follow", args: [:])
                defer { stream.cancel() }
                let frame = try await stream.next()
                guard frame["type"] as? String == "baseline",
                      let ids = (frame["value"] as? Object)?["archivedSessionIds"] as? [String] else { throw HostError(String(localized: "设备未提供归档状态。")) }
                let archived = Set(ids)
                let folders = Set(rows.map { Self.folderLabel($0.cwd) })
                entries = rows.map { row in
                    ConversationSearchEntry(id: row.id, title: row.title, updated: row.updatedDate, running: row.running,
                                            archived: archived.contains(row.id), folder: folders.count > 1 ? Self.folderLabel(row.cwd) : nil)
                }
                mainIDs = Set(mains.map(\.id))
                mainDates = Dictionary(mains.map { ($0.id, $0.updatedDate) }, uniquingKeysWith: { first, _ in first })
                mainEntryID = current ?? newest?.id
                if !archivedOnly, let id = mainEntryID {
                    entries?.append(ConversationSearchEntry(id: id, title: String(localized: "主对话"), updated: newest?.updatedDate ?? Date(),
                                                            running: mains.contains(where: \.running), archived: false, folder: nil))
                }
                loadIssue = nil
            } catch {
                if !Task.isCancelled { loadIssue = HostError.explain(error) }
            }
        }
    }

    private func searchContent(_ text: String) async {
        guard case .host(let host) = source else { return }
        guard !text.isEmpty else { if content != .unsupported { content = .idle }; found = []; return }
        guard content != .unsupported else { return }
        content = .pending
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        do {
            let reply = try await host.call("session/search", ["query": text])
            guard let items = reply["items"] as? [Object] else { throw HostError(String(localized: "设备未返回搜索结果。")) }
            try Task.checkCancellation()
            found = items.compactMap { item in (item["sessionId"] as? String).map { (id: $0, snippet: item["snippet"] as? String ?? "") } }
            hitsQuery = text
            content = .ready(more: reply["hasMore"] as? Bool == true)
        } catch {
            guard !Task.isCancelled else { return }
            let reason = (error as? HostError).map { [$0.message, $0.detail ?? "", $0.code ?? ""].joined(separator: " ") } ?? error.localizedDescription
            content = reason.localizedCaseInsensitiveContains("disabled") ? .unsupported : .failed
        }
    }

    private func contains(_ text: String, _ term: String) -> Bool {
        text.range(of: term, options: [.caseInsensitive, .widthInsensitive]) != nil
    }

    /// Title matches (newest first), then the host's content-only hits in its order; archived apart.
    private func derive(_ all: [ConversationSearchEntry]) -> (active: [Hit], archived: [Hit]) {
        let words = terms
        if archivedOnly && words.isEmpty {
            return ([], all.filter(\.archived).sorted { $0.updated > $1.updated }.map { Hit(entry: $0, snippet: nil) })
        }
        guard !words.isEmpty else { return ([], []) }
        var snippets: [String: String] = [:]
        if Self.sameQuery(hitsQuery, trimmed) {
            for hit in hits where snippets[hit.id] == nil { snippets[hit.id] = Self.plainSnippet(hit.snippet) }
        }
        func section(_ members: [ConversationSearchEntry]) -> [Hit] {
            let byTitle = members.filter { entry in
                let haystack = entry.title + "\n" + (entry.folder ?? "")
                return words.allSatisfy { contains(haystack, $0) }
            }.sorted { $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated }
            let included = Set(byTitle.map(\.id))
            let byID = Dictionary(members.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            // The host ranks by its own tokens, so "1+1" can put a hit on "1" first; whole-phrase hits go ahead, host order otherwise.
            let phrase = words.joined(separator: " ")
            let order = hits.enumerated().sorted { a, b in
                let x = snippets[a.element.id].map { contains($0, phrase) } ?? false
                let y = snippets[b.element.id].map { contains($0, phrase) } ?? false
                return x != y ? x : a.offset < b.offset
            }.map(\.element.id)
            var seen = included
            let byContent = order.compactMap { id -> ConversationSearchEntry? in
                guard snippets[id] != nil, let entry = byID[id], seen.insert(id).inserted else { return nil }
                return entry
            }
            return (byTitle + byContent).map { Hit(entry: $0, snippet: snippets[$0.id]) }
        }
        let archived = section(all.filter(\.archived))
        return (archivedOnly ? [] : section(all.filter { !$0.archived }), archived)
    }

    private func pick(_ id: String) {
        open(id)
        close()
    }

    private func restore(_ entry: ConversationSearchEntry) {
        guard !restoring else { return }
        guard case .host(let host) = source else {
            restoreTarget = nil; pick(entry.id); return
        }
        restoring = true; restoreIssue = nil
        Task {
            defer { restoring = false }
            do {
                try await host.setArchived(false, session: entry.id)
                restoreTarget = nil
                pick(entry.id)
            } catch { restoreIssue = String(localized: "没能恢复，稍后再试") }
        }
    }

    // MARK: Formatting

    static func sameQuery(_ a: String, _ b: String) -> Bool {
        func key(_ text: String) -> String { text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        return key(a) == key(b)
    }

    /// Last path segment of a session's working directory.
    static func folderLabel(_ cwd: String?) -> String? {
        guard let cwd, !cwd.isEmpty else { return nil }
        let trimmed = cwd.replacingOccurrences(of: #"[/\\]+$"#, with: "", options: .regularExpression)
        if trimmed.isEmpty { return "/" }
        return trimmed.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? trimmed
    }

    /// The time today, 昨天, M月d日 this year, else yyyy/M/d.
    static func dateLabel(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let diff = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        if diff <= 0 { return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0) }
        if diff == 1 { return String(localized: "昨天") }
        if parts.year == calendar.component(.year, from: now) { return String(localized: "\(parts.month ?? 0)月\(parts.day ?? 0)日") }
        return "\(parts.year ?? 0)/\(parts.month ?? 0)/\(parts.day ?? 0)"
    }

    /// The host centres its match about 80 characters in; start a little before the first one.
    /// The host's excerpt is index text: Markdown marks kept and a space put around every CJK punctuation mark.
    static func plainSnippet(_ text: String) -> String {
        var out = text
        let rules: [(String, String)] = [
            (#"```[A-Za-z0-9_+-]*"#, " "),                     // code fences, with their language tag
            (#"\[([^\]]*)\]\(<?[^)>]*>?\)"#, "$1"),          // [label](<path>) → label
            (#"\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)*\|?"#, " "), // table rules |---|---:|
            (#"(\*\*|__|`)"#, ""),                            // bold and inline code marks
            (#"(^|\s)#{1,6}\s+"#, "$1"),                       // headings
            (#"\s+([，。、；：？！）」』】》,.;:?!)])"#, "$1"),    // no space before closing punctuation
            (#"([（「『【《(])\s+"#, "$1"),                      // nor after opening
            (#"(\p{Han})\s+(?=\p{Han})"#, "$1"),               // nor between two Han characters
            (#"([，。、；：？！])\s+"#, "$1"),                    // nor after CJK punctuation
            (#"\s*\|\s*"#, " · "),                              // table cells
            (#"(·\s*){2,}"#, "· "),
            (#"\s{2,}"#, " "),
        ]
        for (pattern, template) in rules {
            out = out.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return out.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "·")))
            .replacingOccurrences(of: #"^·\s*"#, with: "", options: .regularExpression)
    }

    static func excerpt(_ text: String, terms: [String]) -> String {
        let first = terms.compactMap { text.range(of: $0, options: [.caseInsensitive, .widthInsensitive])?.lowerBound }.min()
        guard let first, text.distance(from: text.startIndex, to: first) > 15 else { return text }
        var cut = text.index(first, offsetBy: -14)
        if let space = text[cut..<first].firstIndex(of: " "), text.distance(from: cut, to: space) <= 8 { cut = text.index(after: space) }
        return "…" + text[cut...]
    }

    static func highlight(_ text: String, terms: [String]) -> AttributedString {
        var output = AttributedString(text)
        for term in terms where !term.isEmpty {
            var start = text.startIndex
            while start < text.endIndex,
                  let found = text.range(of: term, options: [.caseInsensitive, .widthInsensitive], range: start..<text.endIndex) {
                if let range = Range(found, in: output) {
                    output[range].foregroundColor = .accentColor
                    output[range].inlinePresentationIntent = .stronglyEmphasized
                }
                start = found.upperBound
            }
        }
        return output
    }
}

// MARK: - 永久删除

enum HostDeletion {
    /// Deletes one by one; a refusal of one conversation leaves the rest going, anything else stops the batch.
    @MainActor static func remove(_ rows: [HostSessionRow], from host: Harness, scope: String,
                                  progress: ((Int) -> Void)? = nil) async -> (deleted: Set<String>, failures: [String]) {
        var deleted = Set<String>()
        var failures: [String] = []
        for (index, row) in rows.enumerated() {
            defer { progress?(index + 1) }
            do {
                try await host.deleteSession(row.id)
                deleted.insert(row.id)
            } catch {
                failures.append("「" + row.title + "」" + error.localizedDescription)
                if !["session-active", "session-related", "writer-held", "not-found"].contains((error as? HostError)?.code ?? "") {
                    let remaining = rows.count - index - 1
                    if remaining > 0 { failures.append(String(localized: "剩余 \(remaining) 个对话未删除。")) }
                    break
                }
            }
        }
        if !deleted.isEmpty {
            try? HostReadHistory.forgetDeleted(deleted, scope: scope)
            ConversationIndex.shared.remove(deleted, scope: scope)
        }
        return (deleted, failures)
    }
}
