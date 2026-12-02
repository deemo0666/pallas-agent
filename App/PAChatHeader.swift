import CoreText
import SwiftUI

/// The chat's top bar. Two floating glass buttons (the conversation list, and 任务 with how many things wait on you);
/// between them, in the main conversation, Pallas's portrait with its name and one line of what it is doing or what
/// waits on you; in a side conversation, its title. The title is plain text with a chevron, not a capsule.
struct PAChatHeader<Trailing: View>: View {
    /// The main conversation: the portrait and the status line.
    let main: Bool
    let title: String
    var incognito = false
    /// The line under the portrait (main), or under the title while connecting or replying (side).
    var status: String?
    var statusTone: Color?
    var busy = false
    /// Main, while Pallas works: what each thing it is doing is at, one at a time, every 4 seconds, with 「+n」 for the
    /// others. Takes the place of [status].
    var live: [String] = []
    var mood: PallasMood = .idle
    var cue: ManulMoment.Cue?
    /// Things that wait on you (approvals, questions): the number on the 任务 button.
    var waiting = 0
    let menu: () -> Void
    let titleTap: () -> Void
    let titleLabel: String
    var openTasks: (() -> Void)?
    /// Pallas's page: the portrait and the line under it open it (main).
    var openActivity: (() -> Void)?
    /// The title's menu (对话详情, 文件, 导出, 模型); without one the title does [titleTap].
    var titleMenu: TitleMenu?
    /// A title menu of the conversation's own, in place of [titleMenu] (a device group's: its groups, name, devices).
    var customMenu: AnyView?
    @ViewBuilder var trailing: () -> Trailing

    struct TitleMenu {
        let details: () -> Void
        let files: () -> Void
        let export: () -> Void
        /// The model in use, and what opens the model sheet.
        let model: String
        let chooseModel: () -> Void
        /// While Pallas replies: stops it. Here and not on the composer, whose key only ever sends.
        var stop: (() -> Void)?
    }
    @Environment(\.sidebarDocked) private var docked

    var body: some View {
        ZStack(alignment: .top) {
            HStack(alignment: .top, spacing: 8) {
                PAGlassButton(symbol: docked != nil ? "sidebar.left" : "line.3.horizontal",
                              label: docked == true ? String(localized: "收起侧栏") : docked == false ? String(localized: "显示侧栏") : String(localized: "对话列表"),
                              action: menu)
                Spacer(minLength: 0)
                trailing()
                if let openTasks {
                    PAGlassButton(symbol: "checklist", label: String(localized: "任务"), action: openTasks)
                        .overlay(alignment: .topTrailing) {
                            if waiting > 0 {
                                Text(verbatim: "\(waiting)").font(.caption2.weight(.bold)).monospacedDigit()
                                    .foregroundStyle(ChatColors.onPrimary)
                                    .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                                    .background(SettingsStyle.warning, in: Capsule())
                                    .offset(x: 3, y: -3)
                                    .accessibilityHidden(true)
                            }
                        }
                        .accessibilityValue(waiting > 0 ? String(localized: "\(waiting) 件等你") : "")
                        .accessibilityIdentifier("headerTasks")
                }
            }
            center.padding(.horizontal, 60)
        }
        .foregroundStyle(ChatColors.ink)
        .padding(.horizontal, 16).padding(.top, main ? 0 : 4).padding(.bottom, 6)
    }

    @ViewBuilder private var center: some View {
        if main {
            let portrait: CGFloat = 46, ring: CGFloat = 2, inset: CGFloat = 8
            VStack(spacing: 0) {
                Button { (openActivity ?? openTasks ?? titleTap)() } label: {
                    PallasAvatar(mood: mood, size: portrait, lively: true, cue: cue).padding(ring)
                }.buttonStyle(.pressable)
                    .accessibilityLabel(String(localized: "Pallas 的主页"))
                    .accessibilityIdentifier("pallasPortrait")
                // The name starts where the cat's fur starts and runs on to the right; the portrait stays centred.
                // Capped so a long name stays clear of the 任务 button on a narrow phone.
                titleControl {
                    HStack(spacing: 4) {
                        Text(verbatim: title).font(.headline).lineLimit(1).frame(maxWidth: 110, alignment: .leading)
                        Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(ChatColors.muted.opacity(0.7))
                    }.padding(.horizontal, inset).frame(minHeight: 26).contentShape(Rectangle())
                }
                .fixedSize()
                .alignmentGuide(.leading) { $0[.leading] + inset + Self.inkStart(title) - ring - PallasAvatar.furInset(portrait) }
                .frame(width: portrait + 2 * ring, alignment: .leading)
                // What it is doing, on a small pill of its own (as under Muse's character): solid, lightly shadowed, so
                // the messages scrolling under the bar never show through the words. Its place stays when there is
                // nothing to say, so the header is one height whether Pallas is starting, working or resting.
                Group {
                    if !live.isEmpty { livePill(action: openActivity ?? openTasks ?? titleTap) }
                    else if let status { statusPill(status, tone: statusTone, busy: busy, action: openActivity ?? openTasks ?? titleTap) }
                    else { Color.clear.frame(height: 28).accessibilityHidden(true) }
                }.padding(.top, 2)
            }
        } else {
            VStack(spacing: 0) {
                titleControl {
                    HStack(spacing: 6) {
                        if incognito { PallasAvatar(size: 26, shades: true) }
                        Text(verbatim: title).font(.headline).lineLimit(1)
                        if incognito { IncognitoTag() }
                        Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(ChatColors.muted.opacity(0.7))
                    }.padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
                }
                // The same pill as the main conversation's, under the title; a tap opens 对话详情. Its place stays.
                Group {
                    if !live.isEmpty { livePill(action: titleTap) }
                    else if let status { statusPill(status, tone: statusTone, busy: busy, action: titleTap) }
                    else { Color.clear.frame(height: 28).accessibilityHidden(true) }
                }.padding(.top, -6)
            }
        }
    }

    /// How far in from its box the title's first letter is drawn at the headline size (P's stem starts 1.7 pt in), so
    /// the letter itself, not its box, lines up with the cat.
    private static func inkStart(_ title: String) -> CGFloat {
        #if canImport(UIKit)
        guard let first = title.first else { return 0 }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(first),
                                                                       attributes: [.font: UIFont.preferredFont(forTextStyle: .headline)]))
        let ink = CTLineGetImageBounds(line, nil)
        return ink.isNull ? 0 : max(0, ink.minX)
        #else
        return 0
        #endif
    }

    /// The title: a menu when there is one (对话详情, 文件, 导出, then 模型 with the model in use), else a button.
    @ViewBuilder private func titleControl<Label: View>(@ViewBuilder _ label: () -> Label) -> some View {
        if let titleMenu {
            Menu {
                Button(action: titleMenu.details) { SwiftUI.Label("对话详情", systemImage: "info.circle") }
                Button(action: titleMenu.files) { SwiftUI.Label("文件", systemImage: "folder") }
                Button(action: titleMenu.export) { SwiftUI.Label("导出", systemImage: "square.and.arrow.up") }
                Divider()
                Button(action: titleMenu.chooseModel) {
                    SwiftUI.Label {
                        Text("模型")
                        Text(verbatim: titleMenu.model)
                    } icon: { Image(systemName: "sparkles") }
                }.accessibilityIdentifier("titleMenuModel")
                if let stop = titleMenu.stop {
                    Divider()
                    Button(role: .destructive, action: stop) { SwiftUI.Label("停止回复", systemImage: "stop.circle") }
                        .accessibilityIdentifier("titleMenuStop")
                }
            } label: { label() }
                .buttonStyle(.pressable).foregroundStyle(ChatColors.ink)
                .accessibilityLabel(titleLabel).accessibilityIdentifier("chatTitle")
        } else if let customMenu {
            Menu { customMenu } label: { label() }
                .buttonStyle(.pressable).foregroundStyle(ChatColors.ink)
                .accessibilityLabel(titleLabel).accessibilityIdentifier("chatTitle")
        } else {
            Button(action: titleTap) { label() }
                .buttonStyle(.pressable).accessibilityLabel(titleLabel).accessibilityIdentifier("chatTitle")
        }
    }

    /// The pill's live words: one thing at a time, changing every 4 seconds with a cross-fade.
    private func livePill(action: @escaping () -> Void) -> some View {
        TimelineView(.periodic(from: .now, by: 4)) { context in
            let index = Int(context.date.timeIntervalSinceReferenceDate / 4) % live.count
            statusPill(live[index], tone: SettingsStyle.ok, busy: true, more: live.count - 1) {
                action()
            }
                .id(live[index]).transition(.opacity)
        }
        .animation(Motion.reduced ? nil : Motion.std(Motion.standard), value: live)
    }

    /// A small capsule: a dot in [tone] (breathing while busy), the words on one line, 「还有 n 件」 for what else is going
    /// on. Amber all over while something waits on you: the state that most needs to be seen.
    private func statusPill(_ text: String, tone: Color?, busy: Bool, more: Int = 0, action: @escaping () -> Void) -> some View {
        let warning = tone == SettingsStyle.warning
        return Button(action: action) {
            HStack(spacing: 7) {
                if let tone { Circle().fill(tone).frame(width: 7, height: 7).breathing(busy) }
                Text(verbatim: text).font(.footnote.weight(warning ? .semibold : .medium))
                    .foregroundStyle(warning ? SettingsStyle.warning : ChatColors.ink).lineLimit(1).truncationMode(.tail)
                if more > 0 {
                    Text("还有 \(more) 件").font(.caption).foregroundStyle(ChatColors.muted).lineLimit(1).fixedSize()
                }
            }
            .padding(.horizontal, 12).frame(height: 28)
            .background {
                Capsule().fill(ChatColors.chip)
                    .overlay(Capsule().fill(SettingsStyle.warning.opacity(warning ? 0.14 : 0)))
                    .shadow(color: .black.opacity(0.07), radius: 6, y: 2)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.pressable).accessibilityIdentifier("chatStatus")
        .accessibilityLabel(text).accessibilityValue(more > 0 ? String(localized: "还有 \(more) 件") : "")
        .accessibilityHint(main ? String(localized: "Pallas 的主页") : String(localized: "对话详情"))
    }

}

/// A 44 pt floating glass circle with one symbol, as the settings page's back button.
struct PAGlassButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .regular))
                .frame(width: 44, height: 44).glass(Circle())
        }.buttonStyle(.pressable).foregroundStyle(ChatColors.ink).accessibilityLabel(label)
    }
}

/// The 30 pt icon tile of a task row; tinted when it carries a state.
struct TaskTile: View {
    let symbol: String
    let tone: Color?
    var body: some View {
        Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
            .foregroundStyle(tone ?? ChatColors.ink)
            .frame(width: 30, height: 30)
            .background((tone ?? ChatColors.ink).opacity(tone == nil ? 0 : 0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .background(tone == nil ? ChatColors.tile : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A message's day and time: 今天 / 昨天 / the date, then the time.
enum ChatTime {
    static func when(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return String(localized: "今天") + " " + time }
        if calendar.isDateInYesterday(date) { return String(localized: "昨天") + " " + time }
        return date.formatted(.dateTime.month().day()) + " " + time
    }
}

