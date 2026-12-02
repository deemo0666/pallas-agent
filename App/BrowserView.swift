import SwiftUI
import WebKit

private enum ChatBrowserKey: EnvironmentKey {
    static let defaultValue: ((URL) -> Void)? = nil
}

extension EnvironmentValues {
    var showChatBrowser: ((URL) -> Void)? {
        get { self[ChatBrowserKey.self] }
        set { self[ChatBrowserKey.self] = newValue }
    }
}

#if os(macOS)
private struct BrowserSurface: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#else
private struct BrowserSurface: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#endif

struct BrowserView: View {
    let initialURL: URL?
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var browser = BrowserTools.shared
    private var web: WKWebView { browser.web }
    @State private var address = ""
    @State private var attempted: URL?
    @State private var url: URL?
    @State private var title = ""
    @State private var controls = false
    @State private var invalid = false
    @State private var back = false
    @State private var forward = false
    @State private var loading = false
    @State private var progress = 0.0
    @State private var started = false
    @FocusState private var editing: Bool

    private var controlTint: Color? {
        browser.personInControl ? .orange : browser.agentWorking ? .accentColor : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44)
                }.accessibilityLabel("完成")
                Button {
                    controls.toggle()
                    if controls { address = url?.absoluteString ?? address } else { editing = false }
                } label: {
                    VStack(spacing: 1) {
                        Text(verbatim: title.isEmpty ? (url?.host ?? String(localized: "查看浏览器")) : title)
                            .font(.subheadline.weight(.semibold)).lineLimit(1)
                        if let host = url?.host {
                            HStack(spacing: 3) {
                                if url?.scheme == "https" { Image(systemName: "lock.fill").font(.system(size: 9)) }
                                Text(verbatim: host).lineLimit(1)
                                Image(systemName: controls ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .semibold))
                            }.font(.caption).foregroundStyle(ChatColors.muted)
                        }
                    }.frame(maxWidth: .infinity).frame(minHeight: 44)
                }.accessibilityIdentifier("browserPageTitle").accessibilityHint("显示或收起地址栏和导航按钮")
                Button { if loading { web.stopLoading() } else { web.reload() } } label: {
                    Image(systemName: loading ? "xmark" : "arrow.clockwise").font(.system(size: 16, weight: .medium)).frame(width: 44, height: 44)
                }.accessibilityLabel(loading ? "停止加载" : "刷新").disabled(url == nil)
            }.padding(.horizontal, 4).foregroundStyle(ChatColors.ink).buttonStyle(.plain)
            if controls {
                HStack {
                    TextField("网址", text: $address).focused($editing)
                        #if os(iOS)
                        .keyboardType(.URL).textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled().submitLabel(.go).onSubmit(open)
                        .padding(.horizontal, 12).frame(minHeight: 40).background(ChatColors.chip, in: Capsule())
                    Button("打开", action: open).buttonStyle(.bordered)
                }.padding(.horizontal, 12).padding(.bottom, 8)
                if url != nil {
                    HStack(spacing: 20) {
                        Button { editing = false; web.goBack() } label: { Label("后退", systemImage: "chevron.backward").frame(minWidth: 44, minHeight: 44) }.disabled(!back)
                        Button { editing = false; web.goForward() } label: { Label("前进", systemImage: "chevron.forward").frame(minWidth: 44, minHeight: 44) }.disabled(!forward)
                        Spacer()
                        Button("收起") { editing = false; controls = false }
                    }.labelStyle(.iconOnly).padding(.horizontal, 16).padding(.bottom, 10)
                }
            }
            if let error = browser.loadError {
                VStack {
                    Text(error).font(.callout).foregroundStyle(ChatColors.ink)
                    if let target = attempted ?? initialURL ?? url {
                        Button("重试") { web.load(URLRequest(url: target)) }.frame(minHeight: 44)
                    }
                }.padding(10).onAppear { controls = true }
            }
            if loading { ProgressView(value: progress).progressViewStyle(.linear) }
            BrowserSurface(web: web).opacity(url == nil && !loading ? 0 : 1)
                // While Pallas works the page is for watching: a tap anywhere takes over.
                .overlay { if browser.agentWorking { Color.clear.contentShape(Rectangle()).onTapGesture { browser.takeOver() } } }
                .overlay {
                    if let tint = controlTint {
                        Rectangle().strokeBorder(tint, lineWidth: 3).allowsHitTesting(false).ignoresSafeArea(.container, edges: .bottom)
                    }
                }
                .overlay(alignment: .bottom) {
                    if browser.personInControl || browser.agentWorking { AgentControls(browser: browser).padding(.bottom, 12).transition(.move(edge: .bottom).combined(with: .opacity)) }
                }
                .animation(Motion.std(Motion.quick), value: controlTint)
                .ignoresSafeArea(.container, edges: .bottom)
        }
        .background(ChatColors.adaptive(0xf9fafb, 0x1c2129).ignoresSafeArea())
        .onAppear {
            browser.browserAppeared()
            guard !started else { return }
            started = true
            web.allowsBackForwardNavigationGestures = true
            if let initialURL, BrowserRoute.accepts(initialURL), initialURL != web.url { web.load(URLRequest(url: initialURL)) }
            // Nothing open yet: start at the address bar, ready to type.
            else if web.url == nil && !web.isLoading {
                controls = true
                // Focus once the cover has finished sliding in; set during the transition it is dropped.
                Task { try? await Task.sleep(for: .milliseconds(400)); editing = true }
            }
        }
        .onDisappear { browser.browserClosed() }
        .onReceive(web.publisher(for: \.url)) { value in url = value; if !editing, let value { address = value.absoluteString } }
        .onReceive(web.publisher(for: \.title)) { title = $0 ?? "" }
        .onReceive(web.publisher(for: \.canGoBack)) { back = $0 }
        .onReceive(web.publisher(for: \.canGoForward)) { forward = $0 }
        .onReceive(web.publisher(for: \.isLoading)) { loading = $0 }
        .onReceive(web.publisher(for: \.estimatedProgress)) { progress = $0 }
        .alert("请输入有效的 HTTP 或 HTTPS 地址", isPresented: $invalid) { Button("好") {} }
    }

    private func open() {
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, let target = URL(string: input.contains("://") ? input : "https://" + input),
              BrowserRoute.accepts(target) else { invalid = true; return }
        editing = false; controls = false; attempted = target
        web.load(URLRequest(url: target))
    }
}

/// The page a turn's browser steps ended on, from the last step's result (`{url, title, …}`).
struct BrowserPage: Equatable {
    let url: URL
    let title: String

    static func last(in steps: [ChatStep]) -> (BrowserPage, anchor: String)? {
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
        Button { showBrowser?(browser.web.url ?? page.url) } label: {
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
