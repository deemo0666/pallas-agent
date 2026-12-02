// Library › 能力 › 插件里每个已安装第三方插件的一行。

import SwiftUI

/// One row per installed third-party plugin, under 插件 in Library › 能力 (after the 插件 row itself).
/// The page that shows them loads `installed`: with no plugin installed there is no card to carry a task.
#if os(iOS)
struct PluginFeatureCards: View {
    let host: Harness?
    @ObservedObject var installed: InstalledPlugins

    var body: some View {
        if let store = installed.store {
            ForEach(installed.bundles) { bundle in
                PluginFeatureCard(title: bundle.title, symbol: "blocks", host: host) {
                    HostPluginBundleDetail(store: store, name: bundle.name)
                }.accessibilityIdentifier("pluginCard-" + bundle.name)
            }
        }
    }
}
#endif

/// The plugins installed on the host (not DSH 官方), for their cards; a plugin installed meanwhile
/// shows up the next time Library opens.
@MainActor
final class InstalledPlugins: ObservableObject {
    @Published private(set) var bundles: [HostPluginBundle] = []
    private(set) var store: HostPluginStore?

    func load(_ host: Harness?) async {
        guard let host else { store = nil; bundles = []; return }
        if store?.host !== host { store = HostPluginStore(host: host); bundles = [] }
        guard let store else { return }
        await store.refresh()
        guard !Task.isCancelled, self.store === store else { return }
        update(from: store)
    }

    func update(from store: HostPluginStore) {
        guard let entries = store.bundles else { return }
        self.store = store
        bundles = entries.filter { $0.group == .installed }
    }
}

#if os(iOS)
private struct PluginFeatureCard<Destination: View>: View {
    let title: String
    let symbol: String
    let host: Harness?
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        SettingsDivider()
        NavigationLink(destination: destination) {
            SettingsRowLabel(symbol: symbol, title: title).padding(.horizontal, 16)
        }.buttonStyle(SettingsRowStyle()).disabled(host == nil).accessibilityLabel(title)
    }
}

#endif
