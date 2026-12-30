import Combine
import SwiftUI
import WebKit

/// Opens a page in the in-app browser, as an environment value that compares equal from one pass to the next. A
/// bare closure there never does: every view that read it (the chat screen, each message bubble, each step row) was
/// built again whenever anything above wrote the environment, which the shell does each time the conversation
/// announces a change, some 20 times a second while Pallas works.
struct ChatBrowserAction: Equatable {
    fileprivate let opener: ChatBrowserOpener
    func callAsFunction(_ url: URL) { opener.open(url) }
    static func == (a: Self, b: Self) -> Bool { a.opener === b.opener }
}

/// What a `ChatBrowserAction` does; the page that owns it keeps one for its life and sets `open` on each pass.
final class ChatBrowserOpener {
    var open: (URL) -> Void = { _ in }
    var action: ChatBrowserAction { ChatBrowserAction(opener: self) }
}

private enum ChatBrowserKey: EnvironmentKey {
    static let defaultValue: ChatBrowserAction? = nil
}

extension EnvironmentValues {
    var showChatBrowser: ChatBrowserAction? {
        get { self[ChatBrowserKey.self] }
        set { self[ChatBrowserKey.self] = newValue }
    }
}

private struct BrowserSurface: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct BrowserView: View {
    let initialURL: URL?
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var browser = BrowserTools.shared
    private var web: WKWebView { browser.web }
    @State private var started = false
    @State private var sheet: BrowserSheet?
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compact: Bool { sizeClass == .compact }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Button { dismiss() } label: { Label("完成", systemImage: "xmark") }
                    .browserIcon()
                if compact {
                    BrowserTabPickerButton(tab: browser.selected, count: browser.tabs.count) { sheet = .tabs }
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal) {
                            HStack(spacing: 4) {
                                ForEach(browser.tabs) { tab in
                                    BrowserTabRow(tab: tab, selected: tab === browser.selected, compact: true,
                                                  select: { browser.select(tab) }, close: { browser.close(tab) })
                                        .id(tab.id)
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                        .onChange(of: browser.selected.id, initial: true) { _, id in proxy.scrollTo(id) }
                    }
                    .disabled(!browser.canChangeTabs)
                }
                Button { browser.newTab() } label: { Label("新标签页", systemImage: "plus") }
                    .browserIcon().disabled(!browser.canChangeTabs)
                Button { sheet = .cookies } label: { Label("导入 Cookie", systemImage: "square.and.arrow.down") }
                    .browserIcon()
            }
            .padding(.horizontal, 6)
            Divider()
            BrowserTabContent(tab: browser.selected, browser: browser, compact: compact, showingSheet: sheet != nil)
                .id(browser.selected.id)
        }
        .foregroundStyle(ChatColors.ink)
        .background(ChatColors.page.ignoresSafeArea())
        .onAppear {
            browser.browserAppeared()
            guard !started else { return }
            started = true
            if let initialURL { browser.openLink(initialURL) }
        }
        .onDisappear { browser.browserClosed() }
        .sheet(item: $sheet) { which in
            switch which {
            case .tabs:
                NavigationStack {
                    SettingsList {
                        ForEach(browser.tabs) { tab in
                            BrowserTabRow(tab: tab, selected: tab === browser.selected, compact: false, select: {
                                if tab === browser.selected || browser.canChangeTabs { browser.select(tab); sheet = nil }
                            }, close: { browser.close(tab) }).disabled(!browser.canChangeTabs)
                        }
                    }
                    .navigationTitle("标签页")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("完成") { sheet = nil } }
                        ToolbarItem(placement: .primaryAction) {
                            Button { browser.newTab(); sheet = nil } label: { Label("新标签页", systemImage: "plus") }
                                .disabled(!browser.canChangeTabs)
                        }
                    }
                }
                .presentationDetents([.medium, .large])
            case .cookies:
                BrowserCookieImport(store: web.configuration.websiteDataStore.httpCookieStore, currentHost: web.url?.host?.lowercased()) { site in
                    if web.url?.host?.lowercased() == site, browser.canChangeTabs || browser.signInPending { web.reload() }
                }
            }
        }
    }
}

/// 浏览器 among what Pallas can use: the pages that are open, a new one, and what a search on the web goes through.
struct BrowserPlacePage: View {
    /// Whose web search; nil while the host is not connected.
    let host: Harness?
    @ObservedObject private var browser = BrowserTools.shared
    @State private var showing = false
    /// Bumped when a tab goes somewhere, which the list of tabs does not announce.
    @State private var revision = 0
    /// A tab with nothing on it takes no row: 新标签页 opens it.
    private var pages: [BrowserTab] { browser.tabs.filter { $0.url != nil || $0.loading } }

    var body: some View {
        let _ = revision
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !pages.isEmpty {
                    SettingsCard(title: String(localized: "标签页")) {
                        ForEach(pages) { tab in
                            if tab !== pages.first { SettingsDivider() }
                            let host = tab.url?.host()
                            Button { show(tab) } label: {
                                SettingsRowLabel(symbol: "globe", title: tab.name, subtitle: host == tab.name ? nil : host).lineLimit(1).padding(.horizontal, 16)
                            }.buttonStyle(SettingsRowStyle()).disabled(!browser.canChangeTabs && tab !== browser.selected)
                                .accessibilityIdentifier("browserOpenPage")
                        }
                    }
                }
                SettingsCard {
                    Button { show(nil) } label: {
                        SettingsRowLabel(symbol: "plus", title: String(localized: "新标签页"), chevron: false).padding(.horizontal, 16)
                    }.buttonStyle(SettingsRowStyle()).disabled(!browser.canChangeTabs).accessibilityIdentifier("browserNewTab")
                }
                SettingsCard {
                    NavigationLink {
                        if let host { HostWebSearchPage(host: host) } else { OfflineFeaturePage(title: String(localized: "上网搜索")) }
                    } label: {
                        SettingsRowLabel(symbol: "search", title: String(localized: "上网搜索")).padding(.horizontal, 16)
                    }.buttonStyle(SettingsRowStyle()).accessibilityIdentifier("browserSearch")
                }
            }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 28).frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .settingsPage(String(localized: "浏览器"))
        .onReceive(Publishers.MergeMany(browser.tabs.map(\.objectWillChange))) { _ in revision += 1 }
        .fullScreenCover(isPresented: $showing) { BrowserView(initialURL: nil) }
    }

    /// Opens [tab], or a page with nothing on it: the one there is, else a new one.
    private func show(_ tab: BrowserTab?) {
        if let tab { browser.select(tab) }
        else if let empty = browser.tabs.first(where: { $0.url == nil && !$0.loading }) { browser.select(empty) }
        else { browser.newTab() }
        showing = true
    }
}

private enum BrowserSheet: Int, Identifiable {
    case tabs, cookies
    var id: Self { self }
}

private extension View {
    func browserIcon() -> some View {
        labelStyle(.iconOnly).buttonStyle(BrowserIconStyle())
    }
}

private struct BrowserIconStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.55 : 1) : 0.35)
    }
}

private struct BrowserTabPickerButton: View {
    @ObservedObject var tab: BrowserTab
    let count: Int
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 7) {
                Text(verbatim: String(count)).font(.caption.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 4).frame(minWidth: 20, minHeight: 20)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(ChatColors.muted, lineWidth: 1.3))
                Text(verbatim: tab.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(ChatColors.muted)
            }.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("标签页") + Text(verbatim: " · \(tab.name)"))
        .accessibilityIdentifier("browserPageTitle")
    }
}

private struct BrowserTabRow: View {
    @ObservedObject var tab: BrowserTab
    let selected: Bool
    let compact: Bool
    let select: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: select) {
                HStack(spacing: 8) {
                    Image(systemName: selected ? "globe" : "doc").foregroundStyle(selected ? Color.accentColor : ChatColors.muted)
                    Text(verbatim: tab.name).font(.subheadline.weight(selected ? .semibold : .regular)).lineLimit(1)
                }
                .padding(.leading, 10).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier(selected ? "browserPageTitle" : "browserTab")
            Button(action: close) { Label("关闭标签页", systemImage: "xmark").font(.caption).frame(width: 44, height: 44) }
                .labelStyle(.iconOnly).foregroundStyle(ChatColors.muted)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: compact ? 200 : .infinity)
        .background(selected && compact ? ChatColors.chip : Color.clear, in: RoundedRectangle(cornerRadius: 9))
    }
}

private struct BrowserTabContent: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject var browser: BrowserTools
    let compact: Bool
    let showingSheet: Bool
    @State private var address = ""
    @State private var invalid = false
    @FocusState private var editing: Bool

    private var controlTint: Color? {
        browser.personInControl ? .orange : browser.agentWorking ? .accentColor : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if !compact { navigation; Divider() }
            if let error = tab.loadError {
                HStack {
                    Text(verbatim: error).font(.callout)
                    if let target = tab.retryURL, BrowserRoute.accepts(target) {
                        Button("重试") { tab.web.load(URLRequest(url: target)) }
                    }
                }.padding(10)
            }
            if tab.loading { ProgressView(value: tab.progress).progressViewStyle(.linear) }
            BrowserSurface(web: tab.web)
                .opacity(tab.url == nil && !tab.loading ? 0 : 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay { if browser.agentWorking { Color.clear.contentShape(Rectangle()).onTapGesture { browser.takeOver() } } }
                .overlay {
                    if let tint = controlTint { Rectangle().strokeBorder(tint, lineWidth: 3).allowsHitTesting(false) }
                }
                .overlay(alignment: .bottom) {
                    if browser.personInControl || browser.agentWorking {
                        AgentControls(browser: browser).padding(.bottom, 12)
                    }
                }
                .animation(Motion.std(Motion.quick), value: controlTint)
            if compact { Divider(); navigation }
        }
        .task(id: showingSheet) {
            guard !showingSheet else { return }
            address = tab.web.url?.absoluteString ?? ""
            // Wait for the cover or tab list to finish its transition before focusing the empty field.
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled, !showingSheet, tab.web.url == nil, !tab.web.isLoading { editing = true }
        }
        .onChange(of: tab.url) { _, url in if !editing { address = url?.absoluteString ?? "" } }
        .onChange(of: editing) { _, focused in if !focused { address = tab.web.url?.absoluteString ?? "" } }
        .onChange(of: showingSheet) { _, shown in if shown { editing = false } }
        .alert("请输入有效的 HTTP 或 HTTPS 地址", isPresented: $invalid) { Button("好") {} }
    }

    private var navigation: some View {
        HStack(spacing: 0) {
            Button { editing = false; tab.web.goBack() } label: { Label("后退", systemImage: "arrow.backward") }
                .browserIcon().disabled(!tab.canGoBack)
            Button { editing = false; tab.web.goForward() } label: { Label("前进", systemImage: "arrow.forward") }
                .browserIcon().disabled(!tab.canGoForward)
            HStack(spacing: 6) {
                Image(systemName: tab.url?.scheme == "https" && !editing ? "lock.fill" : "globe")
                    .font(.caption).foregroundStyle(ChatColors.muted).accessibilityHidden(true)
                TextField("网址", text: $address).focused($editing).textFieldStyle(.plain).font(.subheadline)
                    .keyboardType(.URL).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().submitLabel(.go).onSubmit(open)
                if editing || (tab.url == nil && !tab.loading) {
                    Button(action: open) { Label("打开", systemImage: "arrow.right.circle.fill") }
                        .browserIcon().foregroundStyle(Color.accentColor)
                } else if tab.loading {
                    Button { tab.web.stopLoading() } label: { Label("停止加载", systemImage: "xmark") }.browserIcon()
                } else {
                    Button { tab.web.reload() } label: { Label("刷新", systemImage: "arrow.clockwise") }.browserIcon()
                }
            }
            .padding(.leading, 12)
            .background(ChatColors.chip, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(editing ? Color.accentColor : ChatColors.line, lineWidth: 1).allowsHitTesting(false) }
        }.padding(.horizontal, 6).padding(.vertical, 4)
    }

    private func open() {
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, let target = URL(string: input.contains("://") ? input : "https://" + input),
              BrowserRoute.accepts(target) else { invalid = true; return }
        editing = false
        tab.retryURL = target
        tab.web.load(URLRequest(url: target))
    }
}

/// The page a turn's browser steps ended on, from the last step's result (`{url, title, …}`).
struct BrowserPage: Equatable {
    let url: URL
    let title: String

    @MainActor static func last(in steps: [ChatStep]) -> (BrowserPage, anchor: String)? {
        let browserSteps = steps.filter { $0.name.hasPrefix("browser_") }
        guard let first = browserSteps.first else { return nil }
        for step in browserSteps.reversed() where step.state == "ok" {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(step.result.utf8))) as? [String: Any],
                  let raw = object["url"] as? String, let url = URL(string: raw), BrowserRoute.accepts(url) else { continue }
            return (BrowserPage(url: url, title: object["title"] as? String ?? ""), first.id)
        }
        // Nothing read yet (the first page is still loading, or waiting on a sign-in).
        guard let url = BrowserTools.shared.web.url ?? browserSteps.lazy.compactMap(\.openedPageArgument).first else { return nil }
        return (BrowserPage(url: url, title: BrowserTools.shared.web.title ?? ""), first.id)
    }
}

/// The browser under a reply that used it: the page it is on, one tap to open it. The last card shows
/// the page as last drawn and who has it.
struct BrowserCard: View {
    let page: BrowserPage
    var latest = false
    @ObservedObject private var browser = BrowserTools.shared
    @State private var pulse = false
    @Environment(\.showChatBrowser) private var showBrowser

    var body: some View {
        Button { showBrowser?(live ? (browser.web.url ?? page.url) : page.url) } label: {
            VStack(spacing: 0) {
                if latest, let preview = browser.preview {
                    Image(platformImage: preview).resizable().scaledToFill()
                        .frame(maxWidth: .infinity).frame(height: 200, alignment: .top).clipped()
                    Divider().overlay(ChatColors.line)
                }
                HStack(spacing: 12) {
                    Image(systemName: "safari").font(.system(size: 22, weight: .regular)).foregroundStyle(Color.accentColor)
                        .frame(width: 40, height: 40).background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: title).font(.subheadline.weight(.semibold)).foregroundStyle(ChatColors.ink).lineLimit(1)
                        if live { status } else { Text(verbatim: host).font(.footnote).foregroundStyle(ChatColors.muted).lineLimit(1) }
                    }
                    Spacer(minLength: 8)
                    if latest && browser.signInPending { Text("去登录").font(.subheadline.weight(.semibold)).foregroundStyle(Color.orange) }
                    else if !live { Text("打开浏览器").font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor) }
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(ChatColors.muted)
                }.padding(.horizontal, 14).padding(.vertical, 10)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
            .background(ChatColors.chip.opacity(0.92), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(liveTint ?? ChatColors.line, lineWidth: liveTint == nil ? 0.55 : 2))
            .accessibilityIdentifier("browserCard")
    }

    private var liveTint: Color? {
        guard latest else { return nil }
        return browser.personInControl ? .orange : browser.agentWorking ? .accentColor : nil
    }

    /// The latest card follows the browser; older ones keep the page their turn ended on.
    private var shownURL: URL { latest ? (browser.web.url ?? page.url) : page.url }
    private var title: String {
        let live = latest ? (browser.web.title ?? "") : ""
        let text = live.isEmpty ? page.title : live
        return text.isEmpty ? host : text
    }
    private var host: String { shownURL.host ?? shownURL.absoluteString }

    private var live: Bool { latest && (browser.personInControl || browser.agentWorking) }

    /// In place of the address while someone is using the browser.
    @ViewBuilder private var status: some View {
        HStack(spacing: 5) {
            if browser.personInControl {
                Image(systemName: browser.signInPending ? "key.fill" : "hand.raised.fill").font(.system(size: 10))
                Text(browser.signInPending ? "需要你登录" : "你在操作")
            } else {
                Circle().frame(width: 6, height: 6).scaleEffect(pulse ? 1.4 : 0.8).opacity(pulse ? 0.5 : 1)
                    .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: pulse)
                    .onAppear { pulse = true }
                Text("Pallas 正在操作")
            }
        }.font(.footnote.weight(.semibold)).foregroundStyle(browser.personInControl ? Color.orange : Color.accentColor).lineLimit(1)
    }
}


/// Who has the browser, floating over the page: 「Pallas 正在操作」 with 接管 and stop, or
/// 「你在操作」 with 交还给 Pallas.
private struct AgentControls: View {
    @ObservedObject var browser: BrowserTools
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 10) {
            if browser.personInControl {
                Image(systemName: browser.signInPending ? "key.fill" : "hand.raised.fill").font(.system(size: 15)).foregroundStyle(Color.orange)
                Text(browser.signInPending ? "需要你登录" : "你在操作").font(.subheadline.weight(.semibold)).foregroundStyle(ChatColors.ink).fixedSize()
                Button { browser.handBack() } label: {
                    Text(browser.signInPending ? "登录好了" : "交还给 Pallas").font(.subheadline.weight(.semibold)).foregroundStyle(.white).fixedSize()
                        .padding(.horizontal, 14).frame(minHeight: 36).background(Color.orange, in: Capsule())
                }.accessibilityIdentifier("browserHandBack")
            } else {
                Circle().fill(Color.accentColor).frame(width: 8, height: 8)
                    .scaleEffect(pulse ? 1.35 : 0.85).opacity(pulse ? 0.55 : 1)
                    .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: pulse)
                    .onAppear { pulse = true }
                Text("Pallas 正在操作").font(.subheadline.weight(.semibold)).foregroundStyle(ChatColors.ink).fixedSize()
                Button { browser.takeOver() } label: {
                    Text("接管").font(.subheadline.weight(.semibold)).foregroundStyle(ChatColors.onAccent).fixedSize()
                        .padding(.horizontal, 16).frame(minHeight: 36).background(Color.accentColor, in: Capsule())
                }.accessibilityIdentifier("browserTakeOver")
                Button { browser.stopTurn() } label: {
                    Image(systemName: "stop.fill").font(.system(size: 13)).foregroundStyle(ChatColors.ink)
                        .frame(width: 36, height: 36).background(ChatColors.chip, in: Circle())
                }.accessibilityLabel("停止本轮").accessibilityIdentifier("browserStop")
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(ChatColors.line, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
    }
}
