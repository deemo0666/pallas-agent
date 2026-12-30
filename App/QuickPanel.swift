import SwiftUI

/// Stored by raw value in `quickEntries` / `quickOrder`: keep the raw values.
/// 远程主机, 插件, 设置 come first; unknown stored values are skipped.
enum QuickEntry: String, CaseIterable, Identifiable {
    case hosts, plugins, settings, settingsSearch, features, browser, share, terminal, workspace
    static let enabledKey = "quickEntries", orderKey = "quickOrder"
    static let defaultEnabled = "plugins,settings"
    var id: Self { self }
    var title: String {
        switch self {
        case .plugins: String(localized: "插件")
        case .settings: String(localized: "设置")
        case .settingsSearch: String(localized: "搜索设置")
        case .features: String(localized: "资料库")
        case .browser: String(localized: "内置浏览器")
        case .hosts: String(localized: "我的设备")
        case .share: String(localized: "分享与恢复")
        case .terminal: String(localized: "终端")
        case .workspace: String(localized: "文件")
        }
    }
    var symbol: String {
        switch self {
        case .plugins: "puzzlepiece.extension"
        case .settings: "gearshape"
        case .settingsSearch: "magnifyingglass"
        case .features: "circle.grid.3x3"
        case .browser: "globe"
        case .hosts: "network"
        case .share: "square.and.arrow.up"
        case .terminal: "terminal"
        case .workspace: "folder"
        }
    }
    var needsHost: Bool { self == .plugins || self == .terminal || self == .workspace }

    static func order(_ stored: String) -> [Self] {
        var seen = Set<Self>()
        return (stored.split(separator: ",").compactMap { Self(rawValue: String($0)) } + allCases).filter { seen.insert($0).inserted }
    }
    static func enabled(_ stored: String) -> Set<Self> {
        Set(stored.split(separator: ",").compactMap { Self(rawValue: String($0)) })
    }
}

/// 显示的入口: which entries the quick panel lists, and their order.
struct QuickPanelSettings: View {
    @AppStorage(QuickEntry.enabledKey) private var enabled = QuickEntry.defaultEnabled
    @AppStorage(QuickEntry.orderKey) private var order = ""
    @State private var editMode = EditMode.inactive

    var body: some View {
        List {
            Section {
                ForEach(QuickEntry.order(order), content: row).onMove { indices, target in
                    var entries = QuickEntry.order(order)
                    entries.move(fromOffsets: indices, toOffset: target)
                    saveOrder(entries)
                }
            }.listRowBackground(ChatColors.chip)
        }
        .toolbar { Button(editMode.isEditing ? "完成排序" : "排序") { editMode = editMode.isEditing ? .inactive : .active } }
        .environment(\.editMode, $editMode)
        .settingsPage(String(localized: "显示的入口"))
    }

    private func row(_ entry: QuickEntry) -> some View {
        Toggle(isOn: Binding(get: { QuickEntry.enabled(enabled).contains(entry) }, set: { on in
            var chosen = QuickEntry.enabled(enabled)
            if on { chosen.insert(entry) } else { chosen.remove(entry) }
            enabled = QuickEntry.allCases.filter(chosen.contains).map(\.rawValue).joined(separator: ",")
        })) { Label(entry.title, systemImage: entry.symbol) }
            .accessibilityIdentifier("quickEntry-" + entry.rawValue)
    }

    private func saveOrder(_ entries: [QuickEntry]) {
        order = entries.map(\.rawValue).joined(separator: ",")
    }
}

struct QuickPanel: View {
    let title: String?
    let hostName: String
    let workspace: String
    let model: String
    let host: Harness?
    let choose: (QuickEntry) -> Void
    let changeModel: () -> Void
    let close: () -> Void
    let expand: () -> Void
    @AppStorage(QuickEntry.enabledKey) private var enabled = QuickEntry.defaultEnabled
    @AppStorage(QuickEntry.orderKey) private var order = ""
    private var entries: [QuickEntry] {
        let list = QuickEntry.order(order).filter(QuickEntry.enabled(enabled).contains)
        return list
            .filter { $0 != .terminal || host.map(EmbeddedEngine.shared.hasTerminal) ?? true }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title == nil ? "快捷入口" : "对话面板").font(.headline)
                Spacer()
                if title != nil { Button(action: expand) { Image(systemName: "arrow.up.left.and.arrow.down.right") }.accessibilityLabel("完整对话信息") }
                Button(action: close) { Image(systemName: "xmark").frame(width: 36, height: 36) }.accessibilityLabel("关闭快捷面板").keyboardShortcut(.cancelAction)
            }
            if let title {
                ScrollView { QuickSessionInfo(title: title, hostName: hostName, workspace: workspace, model: model, chooseModel: changeModel) }
            }
            if entries.isEmpty {
                Button("设置快捷入口") { choose(.settings) }
            }
            if title != nil { Spacer(minLength: 0) }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(entries) { entry in
                        Button { choose(entry) } label: {
                            HStack(spacing: 13) {
                                Image(systemName: entry.symbol).frame(width: 20)
                                Text(entry.title); Spacer()
                                if entry.needsHost && host == nil { Text("需先连接").font(.caption) }
                                else { Image(systemName: "chevron.right").font(.caption) }
                            }.frame(minHeight: 46).padding(.horizontal, 12).contentShape(Rectangle())
                        }.disabled(entry.needsHost && host == nil)
                            .accessibilityIdentifier("quickAction-" + entry.rawValue)
                    }
                }.background(ChatColors.chip, in: RoundedRectangle(cornerRadius: 14))
            }.frame(maxHeight: title == nil ? .infinity : min(190, CGFloat(entries.count) * 46))
        }.buttonStyle(.pressable).padding(16).foregroundStyle(ChatColors.ink)
        .accessibilityAction(.escape, close)
    }
}

struct QuickSessionInfo: View {
    let title: String, hostName: String, workspace: String, model: String
    let chooseModel: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            Divider()
            LabeledContent("设备", value: hostName)
            if !workspace.isEmpty { LabeledContent("文件夹", value: workspace) }
            Button(action: chooseModel) {
                HStack {
                    Text("模型"); Spacer()
                    Text(model.isEmpty ? String(localized: "选择模型") : model)
                    Image(systemName: "chevron.right").font(.caption)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("切换模型").accessibilityValue(model)

        }.font(.subheadline).chatCard()
    }
}

// MARK: - 界面

/// 界面: sending with a hardware keyboard.
struct InterfaceSettings: View {
    @AppStorage("hardwareEnterSends") private var enterSends = false

    @AppStorage(QuickEntry.enabledKey) private var enabled = QuickEntry.defaultEnabled
    @AppStorage(QuickEntry.orderKey) private var order = ""
    private var chosen: String {
        let entries = QuickEntry.order(order).filter(QuickEntry.enabled(enabled).contains)
        return entries.isEmpty ? String(localized: "没有选择") : entries.map(\.title).joined(separator: String(localized: "、"))
    }

    var body: some View {
        List {
            Section("对话") {
                SettingsToggleRow(title: String(localized: "外接键盘按 Enter 发送"), isOn: $enterSends)
                    .accessibilityIdentifier("hardwareEnterSends")
            }.listRowBackground(ChatColors.chip)
            Section("快捷入口") {
                NavigationLink { QuickPanelSettings() } label: {
                    SettingsRowLabel(title: String(localized: "显示的入口"), subtitle: chosen, chevron: false)
                }.accessibilityIdentifier("quickPanelItems")
            }.listRowBackground(ChatColors.chip)
        }.settingsPage(String(localized: "界面"))
    }
}
