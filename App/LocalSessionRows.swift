import SwiftUI

// MARK: - Drawer chrome shared by the host and local lists

/// What a row shows at its end: one marker at most.
enum DrawerMarker: Equatable {
    case pending(String), running, unread

    var spoken: String {
        switch self {
        case .pending(let text): text
        case .running: String(localized: "正在运行")
        case .unread: String(localized: "未读")
        }
    }
}

enum DrawerPalette {
    static let warning = ChatColors.adaptive(0x936123, 0xe6bd7c)
    static let danger = ChatColors.adaptive(0xb3261e, 0xf2b8b5)
    static let pill = ChatColors.adaptive(0x446caa, 0xa1baf3)
    static let onPill = ChatColors.adaptive(0xffffff, 0x172335)
}

/// One grid for everything in the drawer: marks (icons, faces, the check while choosing) stand in a column with its
/// middle at 42, words start at 68, and what follows them (time, dot, +) ends on one line at the right.
enum DrawerGrid {
    static let edge: CGFloat = 16, mark: CGFloat = 44, words: CGFloat = 68, end: CGFloat = 30, row: CGFloat = 48
}

/// An icon in the drawer's icon column.
struct DrawerMark: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(ChatColors.ink)
            .frame(width: DrawerGrid.mark, height: DrawerGrid.mark).contentShape(Rectangle()).accessibilityHidden(true)
    }
}

/// One line on the drawer's grid.
struct DrawerLine<Mark: View, Words: View, End: View>: View {
    var height = DrawerGrid.row
    @ViewBuilder var mark: () -> Mark
    @ViewBuilder var words: () -> Words
    @ViewBuilder var end: () -> End

    var body: some View {
        HStack(spacing: 0) {
            mark().frame(width: DrawerGrid.mark).padding(.trailing, DrawerGrid.words - DrawerGrid.mark - 20)
            words().frame(maxWidth: .infinity, alignment: .leading)
            end()
        }
        .padding(.leading, 20).padding(.trailing, DrawerGrid.edge)
        .foregroundStyle(ChatColors.ink).frame(minHeight: height).contentShape(Rectangle())
    }
}

/// Nothing follows the words: they still end on the grid's line.
struct DrawerNoEnd: View {
    var body: some View { Color.clear.frame(width: DrawerGrid.end - DrawerGrid.edge, height: 1) }
}

extension DrawerLine where End == DrawerNoEnd {
    init(height: CGFloat = DrawerGrid.row, @ViewBuilder mark: @escaping () -> Mark, @ViewBuilder words: @escaping () -> Words) {
        self.init(height: height, mark: mark, words: words) { DrawerNoEnd() }
    }
}

/// The dot at a line's end (at work, unread), its middle under the + of the section titles.
struct DrawerDot: View {
    let busy: Bool
    var body: some View {
        Group { if busy { DrawerBusyDot() } else { Circle().fill(ChatColors.ink.opacity(0.55)).frame(width: 7, height: 7) } }
            .frame(width: 16)
    }
}

/// A pressed line of the drawer takes the open conversation's fill, lighter.
struct DrawerRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(DrawerRowFill(on: configuration.isPressed).opacity(0.6))
    }
}

extension View {
    /// A whole-width row of the drawer's list that draws itself: no inset, fill or separator from the list.
    func drawerListRow() -> some View {
        listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
    }
}

/// A small, faint section label on the rows' text line (置顶, 今天 …).
struct DrawerEyebrow: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.footnote.weight(.semibold)).foregroundStyle(ChatColors.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .listRowInsets(EdgeInsets(top: 10, leading: DrawerGrid.words, bottom: 4, trailing: DrawerGrid.end))
            .listRowSeparator(.hidden).listRowBackground(Color.clear)
    }
}

/// The title over the drawer's side chats: 对话, then a + that starts one; held down, it offers 无痕对话 as well. The
/// list's own settings (order, 已归档) are in the title's long-press menu. The same while the engine starts, when it does
/// nothing yet ([live] false), so the column does not change.
struct DrawerSideChatsHeader: View {
    var incognito: (() -> Void)?
    /// 新对话: a + as 房间 has its +.
    var newChat: (() -> Void)?
    var live = true

    var body: some View {
        DrawerSectionTitle(symbol: "bubble.left.and.bubble.right", title: String(localized: "drawer.chats", defaultValue: "对话")) {
            if let newChat {
                Group {
                    if let incognito {
                        Menu {
                            Button(action: newChat) { Label("新对话", systemImage: "plus.bubble") }
                            Button(action: incognito) { Label("无痕对话", systemImage: "eye.slash") }.accessibilityIdentifier("drawerNewIncognito")
                        } label: { DrawerMark(symbol: "plus") } primaryAction: { newChat() }
                    } else { Button(action: newChat) { DrawerMark(symbol: "plus") } }
                }.buttonStyle(.plain).accessibilityLabel("新对话").accessibilityIdentifier("newDrawerConversation")
            }
        }.allowsHitTesting(live)
    }
}

/// The drawer's side chats as it last showed them (`DrawerFace`), drawn while the engine starts: the same title,
/// rows and times as the live list, which takes over when it arrives.
struct DrawerFaceRows: View {
    let face: DrawerFace
    let current: String?
    let incognito: Bool
    /// 房间, above the title in the same list, as in the live one.
    var lead: AnyView? = nil
    let open: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            List {
                if let lead { lead.drawerListRow() }
                DrawerSideChatsHeader(incognito: incognito ? {} : nil, newChat: {}, live: false).drawerListRow()
                if !face.pinned.isEmpty {
                    DrawerEyebrow(String(localized: "置顶"))
                    rows(face.pinned)
                    if !face.rest.isEmpty { DrawerPinnedEnd() }
                }
                rows(face.rest)
            }
            .listStyle(.plain).scrollContentBackground(.hidden).environment(\.defaultMinListRowHeight, 1)
        }
    }

    private func rows(_ list: [DrawerFace.Row]) -> some View {
        ForEach(list, id: \.id) { row in
            Button { open(row.id) } label: {
                DrawerSessionLabel(title: row.title, current: row.id == current, time: ConversationSearchView.dateLabel(row.updated))
            }
            .foregroundStyle(ChatColors.ink)
            .listRowInsets(EdgeInsets(top: 0, leading: DrawerGrid.words, bottom: 0, trailing: DrawerGrid.end))
            .listRowSeparator(.hidden)
            .listRowBackground(DrawerRowFill(on: row.id == current))
            .accessibilityIdentifier("hostSession-" + row.id)
        }
    }
}

/// 「无痕」: a small dashed tag, on a 无痕旁聊's row and in its title.
struct IncognitoTag: View {
    var body: some View {
        Text("无痕").font(.caption.weight(.semibold)).foregroundStyle(ChatColors.muted)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(ChatColors.muted.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
            .fixedSize()
    }
}

/// 「不进记忆 · 一天不用就删除」: what 无痕旁聊 promises, in one quiet line.
struct IncognitoNote: View {
    var body: some View {
        Label("不进记忆 · 一天不用就删除", systemImage: "eye.slash").font(.footnote).foregroundStyle(ChatColors.muted)
    }
}

/// Where 置顶 ends and the rest begins.
struct DrawerPinnedEnd: View {
    var body: some View {
        Rectangle().fill(ChatColors.ink.opacity(0.09)).frame(height: 1).padding(.leading, DrawerGrid.words).padding(.trailing, DrawerGrid.end).padding(.vertical, 8)
            .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
            .accessibilityHidden(true)
    }
}

/// The breathing dot of a conversation that is working.
struct DrawerBusyDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false
    var body: some View {
        Circle().fill(.tint).frame(width: 7, height: 7).opacity(dim ? 0.35 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { dim = true }
            }
            .accessibilityHidden(true)
    }
}

/// The soft fill behind the open (or chosen) conversation.
struct DrawerRowFill: View {
    let on: Bool
    var body: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(on ? ChatColors.selected : Color.clear)
            .padding(.horizontal, DrawerGrid.edge)
    }
}

/// One conversation row: the title (bold when it is the open one), then 待确认 / a breathing dot / an unread dot. A check slides in
/// in the icon column while choosing.
struct DrawerSessionLabel: View {
    let title: String
    var current = false
    var selection: Bool?
    var pinned = false
    var marker: DrawerMarker?
    var indent: CGFloat = 0
    /// Shown on the right when there is no status to show.
    var time: String? = nil
    /// 无痕旁聊: the dashed 「无痕」 tag after the title.
    var incognito = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Very large text: the title takes two lines and the time goes under it.
        let large = typeSize.isAccessibilitySize
        let shown = marker == nil && selection == nil ? time.map { Text(verbatim: $0).font(.footnote).foregroundStyle(ChatColors.muted) } : nil
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: title).font(.body.weight(current && selection == nil ? .semibold : .regular))
                        .foregroundStyle(ChatColors.ink).lineLimit(large ? 2 : 1)
                    if incognito { IncognitoTag() }
                }
                if large { shown }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, large ? 8 : 0)
            if pinned {
                Image(systemName: "pin.fill").font(.system(size: 11)).foregroundStyle(ChatColors.muted)
                    .padding(.leading, 8).accessibilityHidden(true)
            }
            switch marker {
            case .pending(let text):
                Text(text).font(.footnote.weight(.medium)).foregroundStyle(SettingsStyle.warning).padding(.leading, 10)
            case .running: DrawerDot(busy: true).padding(.leading, 10)
            case .unread: DrawerDot(busy: false).padding(.leading, 10)
            case nil: if !large { shown?.padding(.leading, 10) }
            }
        }
        .padding(.leading, indent).frame(minHeight: DrawerGrid.row).contentShape(Rectangle())
        .overlay(alignment: .leading) {
            if let selected = selection { DrawerCheck(on: selected).offset(x: 42 - DrawerGrid.words - 10) }
        }
    }

    static func spoken(_ title: String, marker: DrawerMarker?, pinned: Bool) -> String {
        ([title, marker?.spoken, pinned ? String(localized: "已置顶") : nil] as [String?]).compactMap { $0 }.joined(separator: String(localized: "，"))
    }
}

/// The 20pt ring before a title while choosing; filled with ink once chosen.
struct DrawerCheck: View {
    let on: Bool
    var body: some View {
        ZStack {
            if on {
                Circle().fill(ChatColors.ink)
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(ChatColors.sidebar)
            } else {
                Circle().strokeBorder(ChatColors.muted.opacity(0.55), lineWidth: 1.5)
            }
        }.frame(width: 20, height: 20).accessibilityHidden(true)
    }
}

/// While choosing: 全选 · 已选 N 个 · 完成.
struct DrawerSelectionHeader: View {
    let count: Int
    let allSelected: Bool
    let canSelectAll: Bool
    let toggleAll: () -> Void
    let done: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { selectButton; Spacer(minLength: 0); selectionTitle; Spacer(minLength: 0); doneButton }.fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 4) { selectionTitle; HStack { selectButton; Spacer(); doneButton } }
        }.frame(maxWidth: .infinity).padding(.horizontal, 10).padding(.vertical, 4)
    }
    private var selectionTitle: some View {
        Text(count == 0 ? "选择对话" : "已选 \(count) 个").font(.subheadline.weight(.semibold)).monospacedDigit()
            .foregroundStyle(ChatColors.ink).accessibilityAddTraits(.updatesFrequently)
    }
    private var selectButton: some View {
        Button(allSelected ? "取消全选" : "全选", action: toggleAll).font(.subheadline.weight(.medium))
            .disabled(!canSelectAll).padding(.horizontal, 8).frame(minHeight: 44)
    }
    private var doneButton: some View {
        Button(action: done) {
            Text("完成").font(.subheadline.weight(.semibold)).padding(.horizontal, 16).frame(minHeight: 44)
                .foregroundStyle(DrawerPalette.onPill).background(DrawerPalette.pill, in: Capsule())
        }.buttonStyle(.plain)
    }
}

/// While choosing: 置顶 · 归档 · 删除, icon over label.
struct DrawerSelectionBar: View {
    let any: Bool
    let allPinned: Bool
    var canPin = true
    var canArchive = true
    var canDelete = true
    let pin: () -> Void
    let archive: () -> Void
    var delete: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            key(allPinned ? "pin.slash" : "pin", allPinned ? String(localized: "取消置顶") : String(localized: "置顶"), any && canPin, pin)
            key("archivebox", String(localized: "归档"), any && canArchive, archive)
            if let delete { key("trash", String(localized: "删除"), any && canDelete, delete, destructive: true) }
        }.padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 8)
    }

    private func key(_ symbol: String, _ label: String, _ enabled: Bool, _ action: @escaping () -> Void, destructive: Bool = false) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: 19))
                Text(label).scaledFont(11).lineLimit(1).minimumScaleFactor(0.5)
            }.frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
                .foregroundStyle(destructive ? DrawerPalette.danger : ChatColors.ink)
        }.buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.38).accessibilityLabel(label)
    }
}

/// A brief notice over the drawer's bottom edge, with 撤销 when it can be undone.
struct DrawerNotice: Identifiable {
    let id = UUID()
    let text: String
    var undo: (() -> Void)?
}

struct DrawerNoticeBar: View {
    @Binding var notice: DrawerNotice?
    var body: some View {
        if let current = notice {
            HStack(spacing: 12) {
                Text(current.text).font(.subheadline).foregroundStyle(ChatColors.page).lineLimit(2)
                Spacer(minLength: 0)
                if let undo = current.undo {
                    Button("撤销") { undo(); notice = nil }.font(.subheadline.weight(.semibold)).foregroundStyle(ChatColors.page)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(ChatColors.ink.opacity(0.92), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 10).padding(.bottom, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: current.id) {
                try? await Task.sleep(for: .seconds(4))
                if notice?.id == current.id { withAnimation { notice = nil } }
            }
        }
    }
}

/// An empty or failed list, a little above the middle.
struct DrawerEmptyView: View {
    let symbol: String
    let title: String
    var message: String?
    var action: (label: String, run: () -> Void)?

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 26, weight: .regular)).foregroundStyle(ChatColors.muted).padding(.bottom, 4)
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(ChatColors.ink).multilineTextAlignment(.center)
            if let message { Text(message).font(.footnote).foregroundStyle(ChatColors.muted).multilineTextAlignment(.center) }
            if let action { Button(action.label, action: action.run).font(.subheadline.weight(.medium)).padding(.top, 4) }
        }
        .frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.top, 48)
        .listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}

/// Loading: a few quiet placeholder rows on the same grid as the real ones.
struct DrawerSkeleton: View {
    @State private var dim = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Capsule().fill(ChatColors.wash.opacity(0.14)).frame(width: 28, height: 8).padding(.top, 19).padding(.bottom, 9)
            ForEach([0.72, 0.5, 0.64, 0.42, 0.58], id: \.self) { width in
                GeometryReader { box in
                    Capsule().fill(ChatColors.wash.opacity(0.14)).frame(width: box.size.width * width, height: 10)
                        .frame(maxHeight: .infinity, alignment: .center)
                }.frame(height: 44)
            }
        }
        .opacity(dim ? 0.55 : 1)
        .onAppear { withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { dim = true } }
        .accessibilityElement(children: .ignore).accessibilityLabel("正在加载对话…")
        .listRowInsets(EdgeInsets(top: 0, leading: DrawerGrid.words, bottom: 0, trailing: DrawerGrid.end))
        .listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}

/// A drawer section's title (房间, 对话): its mark, its name, and what the section offers (+) at the end.
struct DrawerSectionTitle<End: View>: View {
    let symbol: String
    let title: String
    @ViewBuilder let end: () -> End

    var body: some View {
        DrawerLine {
            DrawerMark(symbol: symbol)
        } words: {
            Text(verbatim: title).font(.body.weight(.semibold)).lineLimit(1).accessibilityAddTraits(.isHeader)
        } end: { end() }
        .padding(.top, 14)
    }
}

/// 「对话列表」: 排序 (applies at once), 已归档, 多选.
struct DrawerListSheet: View {
    enum Action { case archived, select }
    let byCreation: Bool
    let sort: (Bool) -> Void
    let pick: (Action) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        DrawerSheetFrame(title: String(localized: "对话列表")) {
            Section {
                Picker("排序", selection: Binding(get: { byCreation }, set: sort)) {
                    Text("最近活动").tag(false)
                    Text("创建时间").tag(true)
                }.pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            } header: { Text("排序").textCase(nil) }
            Section {
                row("archivebox", String(localized: "已归档"), .archived, chevron: true)
                row("checkmark.circle", String(localized: "多选"), .select)
            }.listRowBackground(ChatColors.chip)
        }.presentationDetents([.height(290), .large])
    }

    private func row(_ symbol: String, _ title: String, _ action: Action, chevron: Bool = false) -> some View {
        Button { pick(action); dismiss() } label: {
            HStack {
                Label(title, systemImage: symbol).foregroundStyle(ChatColors.ink)
                Spacer()
                if chevron { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(ChatColors.muted) }
            }.contentShape(Rectangle())
        }
    }
}

/// A sheet's title bar over a grouped list on the page colour.
struct DrawerSheetFrame<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.headline).foregroundStyle(ChatColors.ink).padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            SettingsList { content() }.foregroundStyle(ChatColors.ink)
        }.background(ChatColors.page.ignoresSafeArea()).presentationDragIndicator(.visible).presentationCornerRadius(28)
    }
}
