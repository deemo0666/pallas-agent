import SwiftUI

/// What Pallas can use, each with one page of its own: an icon each in the bar on Pallas's page. Where that page cannot
/// be opened (Pallas Core, another device, 本机运行 off) they are listed in 设置 instead (`AbilityRows`).
enum Ability: String, Hashable, CaseIterable {
    case browser, devices
    case extensions

    var title: String {
        switch self {
        case .browser: String(localized: "浏览器")
        case .devices: String(localized: "我的设备")
        case .extensions: String(localized: "扩展")
        }
    }

    var symbol: String {
        switch self {
        case .browser: "globe"
        case .devices: "desktop"
        case .extensions: "blocks"
        }
    }

    /// The ones this device has: a Mac's own screen is not phone control's.
    static var offered: [Ability] {
        return allCases
    }

}

/// The rows of 它能用什么. [page] makes the page behind a row: the shell has what those pages need.
struct AbilityRows: View {
    let host: Harness?
    /// Off where the page around it has the title.
    var titled = true
    let page: (Ability) -> AnyView
    @Environment(\.scenePhase) private var scenePhase
    /// Bumped on the way back from a page, whose switches the values here are read from.
    @State private var revision = 0
    @State private var opened: Ability?

    var body: some View {
        let _ = revision
        VStack(alignment: .leading, spacing: 0) {
            if titled {
                Text("它能用什么").font(.footnote.weight(.semibold)).foregroundStyle(ChatColors.muted)
                    .padding(.horizontal, 16).padding(.bottom, 8).accessibilityAddTraits(.isHeader)
            }
            SettingsCard {
                row(.browser); SettingsDivider()
                row(.devices); SettingsDivider()
                row(.extensions)
            }
        }
        .navigationDestination(item: $opened) { page($0) }
        .onChange(of: opened) { _, now in if now == nil { revision += 1 } }
        .onChange(of: scenePhase) { _, now in if now == .active { revision += 1 } }
    }

    private func row(_ ability: Ability, _ value: String? = nil, _ color: Color? = nil) -> some View {
        Button { opened = ability } label: {
            SettingsRowLabel(symbol: ability.symbol, title: ability.title, value: value, valueColor: color).padding(.horizontal, 16)
        }.buttonStyle(SettingsRowStyle()).accessibilityLabel(ability.title).accessibilityValue(value ?? "")
            .accessibilityIdentifier("ability-" + ability.rawValue)
    }


}

/// 扩展: what is added to Pallas by hand. Plugins, skills and the AI team, where the host has it.
struct ExtensionsPage<Page: View>: View {
    let host: Harness?
    /// Whose AI team; nil when the host cannot have one.
    let bots: DSBotInbox?
    @ViewBuilder let panel: (HostPanel) -> Page
    @StateObject private var installed = InstalledPlugins()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SettingsCard {
                    row(.bundles, "blocks"); SettingsDivider()
                    row(.skills, "bolt")
                    if let bots { BotFeatureCard(inbox: bots) { SettingsDivider(); row(.bots, "bot") } }
                }
                if !installed.bundles.isEmpty {
                    SettingsCard(title: String(localized: "已安装的插件")) { PluginFeatureCards(host: host, installed: installed) }
                }
            }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 28).frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .settingsPage(String(localized: "扩展"))
        .task(id: host.map(ObjectIdentifier.init)) { await installed.load(host) }
    }

    private func row(_ kind: HostPanel, _ symbol: String) -> some View {
        NavigationLink { panel(kind) } label: {
            SettingsRowLabel(symbol: symbol, title: kind.rawValue.localized).padding(.horizontal, 16)
        }.buttonStyle(SettingsRowStyle()).disabled(host == nil).accessibilityIdentifier("library-" + kind.rawValue)
    }
}

private struct BotFeatureCard<Card: View>: View {
    @ObservedObject var inbox: DSBotInbox
    @ViewBuilder let card: () -> Card
    var body: some View { if inbox.available != false { card() } }
}
