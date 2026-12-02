import WebKit

@MainActor
final class BrowserTools: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    static let shared = BrowserTools()
    /// A phone-sized frame, so pages lay out and report visible elements while the browser is not on screen.
    let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    @Published private(set) var loadError: String?
    private var navigation: WKNavigation?
    private var waiter: CheckedContinuation<Void, Error>?
    private var timer: Task<Void, Never>?

    override init() {
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
    }

    // MARK: - The browser_* tools (Embedded/engine/browser.cjs)

    struct Request: Decodable, Sendable {
        struct Args: Decodable, Sendable {
            let url: String?
            let element: Int?
            let selector: String?
            let text: String?
            let submit: Bool?
            let script: String?
        }
        let browserRequest: UUID
        let action: String
        let args: Args
    }
    struct Cancel: Decodable { let browserCancel: UUID }

    private var running: [UUID: Task<String, Error>] = [:]
    private var tail: Task<Void, Never>?

    /// A sign-in page is waiting for the person; they open the browser themselves when they want to.
    @Published private(set) var signInPending = false
    /// Asks the chat to stop its turn (停止 in the browser).
    @Published private(set) var stopRequest: UUID?
    /// The chat's turn is running (set by the chat).
    @Published var turnRunning = false { didSet { if turnRunning && !oldValue { usedInTurn = false } } }
    /// The model used the browser in the running turn.
    @Published private(set) var usedInTurn = false
    /// The person has the browser: the model's next step waits until they hand it back.
    @Published private(set) var personInControl = false
    /// The page as last drawn, for the card in the chat.
    @Published private(set) var preview: PlatformImage?
    /// Whether the browser page is on screen.
    private(set) var onScreen = false
    private var releaseWaiter: CheckedContinuation<Void, Error>?
    /// The person used the browser since the model last read it: its next step reads the page instead.
    private var personTouched = false
    /// Sign-in pages already shown to the person; one comes back only after a page without a password field.
    private var handedOver: Set<String> = []

    var agentWorking: Bool { turnRunning && usedInTurn && !personInControl }

    func browserAppeared() { onScreen = true }
    func browserClosed() {
        onScreen = false
        // Closing the browser hands it back, except on a sign-in page: that waits for 登录好了.
        if personInControl, !signInPending { handBack() }
        Task { await refreshPreview() }
    }

    func takeOver() {
        personInControl = true
        personTouched = true
    }

    func handBack() {
        personInControl = false
        signInPending = false
        releaseWaiter?.resume()
        releaseWaiter = nil
    }

    func stopTurn() {
        if personInControl { handBack() }
        stopRequest = UUID()
    }

    /// While the person has the browser, waits until they hand it back (at most ten minutes).
    private func waitForPerson() async throws {
        guard personInControl else { return }
        let timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(600))
            if !Task.isCancelled, let self, self.personInControl { self.handBack() }
        }
        defer { timeout.cancel() }
        try await withCheckedThrowingContinuation { continuation in releaseWaiter = continuation }
    }

    /// On a sign-in page: waits until the person has signed in, in the browser they open from the chat.
    private func handOver() async throws {
        takeOver()
        signInPending = true
        defer { signInPending = false }
        try await waitForPerson()
    }

    private func refreshPreview() async {
        guard web.url != nil, web.bounds.width > 0 else { return }
        preview = try? await web.takeSnapshot(configuration: nil)
    }

    /// One request at a time: there is one page. Returns the page JSON, or the error line for the engine.
    func handle(_ request: Request) async -> (value: String?, error: String?) {
        let id = request.browserRequest
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            try Task.checkCancellation()
            self.usedInTurn = true
            try await self.waitForPerson()
            // The person used the page since the model last read it: its numbers and plan may be stale,
            // so show it the page as they left it instead of doing the step.
            if self.personTouched {
                self.personTouched = false
                let page = try await self.snapshot(marked: true)
                await self.refreshPreview()
                return page
            }
            let value = try await self.perform(request.action, request.args)
            await self.refreshPreview()
            return value
        }
        running[id] = task
        tail = Task { _ = try? await task.value }
        defer { running[id] = nil }
        do { return (try await task.value, nil) }
        catch { return (nil, ToolErrors.line(error, fallback: "browser_failed")) }
    }

    func cancel(_ id: UUID) {
        guard let task = running[id] else { return }
        task.cancel()
        releaseWaiter?.resume(throwing: CancellationError())
        releaseWaiter = nil
        if waiter != nil {
            web.stopLoading()
            finish(throwing: CancellationError())
        }
    }

    private func perform(_ action: String, _ args: Request.Args) async throws -> String {
        switch action {
        case "open":
            guard let url = URL(string: (args.url ?? "").trimmingCharacters(in: .whitespacesAndNewlines)), BrowserRoute.accepts(url)
            else { throw HostError("", code: "browser_invalid_url") }
            try await load { web.load(URLRequest(url: url)) }
        case "back":
            guard web.canGoBack else { throw HostError("", code: "browser_no_history") }
            try await load { web.goBack() }
        case "read":
            break
        case "click":
            try requirePage()
            let outcome = try await pageScript(Self.clickScript, ["n": args.element ?? 0, "selector": args.selector ?? ""])
            try check(outcome)
            try await settle()
        case "type":
            try requirePage()
            let outcome = try await pageScript(Self.typeScript, ["n": args.element ?? 0, "selector": args.selector ?? "",
                                                                 "text": args.text ?? "", "submit": args.submit ?? false])
            try check(outcome)
            if args.submit == true { try await settle() }
        case "script":
            try requirePage()
            do {
                let result = try await web.callAsyncJavaScript(args.script ?? "", arguments: [:], in: nil, contentWorld: .page)
                return String(Self.describe(result).prefix(16000))
            } catch { throw Self.scriptError(error) }
        default:
            throw HostError("", code: "browser_failed")
        }
        return try await snapshot()
    }

    private func requirePage() throws {
        if web.url == nil { throw HostError("", code: "browser_no_page") }
    }

    private func check(_ outcome: String) throws {
        switch outcome {
        case "ok": return
        case "missing": throw HostError("", code: "browser_element_missing")
        case "not_field": throw HostError("", code: "browser_not_field")
        case "option": throw HostError("", code: "browser_option_missing")
        default: throw HostError("", code: "browser_failed")
        }
    }

    /// Runs one of the scripts below in the app's own content world, where the page cannot change them.
    private func pageScript(_ body: String, _ arguments: [String: Any]) async throws -> String {
        do { return try await web.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: .defaultClient) as? String ?? "" }
        catch { throw Self.scriptError(error) }
    }

    /// After a click or a submit: wait for a page it starts loading, then a moment for scripts to draw.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(400))
        let deadline = ContinuousClock.now + .seconds(15)
        while web.isLoading, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(200)) }
        try await Task.sleep(for: .milliseconds(300))
    }

    /// The page as JSON. On a sign-in page not yet shown, hands the browser to the person first and
    /// returns the page they leave. `marked`: the person had the browser (`handed_over`).
    private func snapshot(marked: Bool = false) async throws -> String {
        try requirePage()
        var object = try await pageObject()
        let signIn = object.removeValue(forKey: "signIn") as? Bool == true
        let key = web.url.map { ($0.host ?? "") + $0.path } ?? ""
        if !signIn { handedOver.removeAll() }
        if signIn, !handedOver.contains(key) {
            // A password field: the person signs in themselves, where AutoFill offers their saved passwords.
            handedOver.insert(key)
            try await handOver()
            personTouched = false
            try await settle()
            object = try await pageObject()
            if object.removeValue(forKey: "signIn") as? Bool != true { handedOver.removeAll() }
            object["handed_over"] = true
        } else if marked {
            object["handed_over"] = true
        }
        return Self.encode(object) ?? "{}"
    }

    private func pageObject() async throws -> [String: Any] {
        let page = try await pageScript(Self.snapshotScript, [:])
        guard let object = (try? JSONSerialization.jsonObject(with: Data(page.utf8))) as? [String: Any] else { throw HostError("", code: "browser_failed") }
        return object
    }

    private static func encode(_ object: [String: Any]) -> String? {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) }
    }

    private func load(_ start: () -> WKNavigation?) async throws {
        do { try await navigate(start) }
        catch let error as HostError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw HostError("", code: "browser_load_failed", subject: error.localizedDescription) }
    }

    private static func scriptError(_ error: Error) -> Error {
        let issue = error as NSError
        let message = issue.userInfo["WKJavaScriptExceptionMessage"] as? String ?? issue.localizedDescription
        return HostError("", code: "browser_script_failed", subject: String(message.prefix(300)))
    }

    private static func describe(_ value: Any?) -> String {
        guard let value, !(value is NSNull) else { return "" }
        if let text = value as? String { return text }
        if JSONSerialization.isValidJSONObject(value), let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) {
            return String(decoding: data, as: UTF8.self)
        }
        return String(describing: value)
    }

    /// Numbers the visible links, buttons and fields (`data-pallas-n`) and returns the page as JSON.
    private static let snapshotScript = #"""
    document.querySelectorAll('[data-pallas-n]').forEach(e => e.removeAttribute('data-pallas-n'));
    const clip = (s, k) => (s || '').replace(/\s+/g, ' ').trim().slice(0, k);
    const nodes = document.querySelectorAll('a[href], button, input:not([type=hidden]), select, textarea, summary, [role=button], [role=link], [role=checkbox], [role=radio], [role=switch], [role=tab], [role=menuitem], [role=option], [role=combobox], [role=textbox], [contenteditable=""], [contenteditable=true]');
    const elements = [];
    for (const e of nodes) {
      if (elements.length >= 200) break;
      const r = e.getBoundingClientRect();
      if (!r.width || !r.height) continue;
      const st = getComputedStyle(e);
      if (st.visibility === 'hidden' || st.display === 'none' || e.closest('[aria-hidden=true]')) continue;
      const tag = e.tagName.toLowerCase();
      let kind = tag === 'a' ? 'link' : tag === 'input' ? 'input:' + (e.type || 'text') : (e.getAttribute('role') || tag);
      if (e.isContentEditable && tag !== 'input' && tag !== 'textarea') kind = 'editable';
      const label = clip(e.getAttribute('aria-label') || (e.labels && e.labels[0] && e.labels[0].innerText)
        || (tag === 'input' || tag === 'select' || tag === 'textarea' ? '' : e.innerText)
        || e.getAttribute('placeholder') || e.getAttribute('title') || e.querySelector?.('img[alt]')?.alt || e.getAttribute('name'), 120);
      const item = { n: elements.length + 1, kind, label };
      if (tag === 'a') item.href = clip(e.getAttribute('href'), 160);
      if (tag === 'input' && (e.type === 'checkbox' || e.type === 'radio')) item.checked = e.checked;
      else if (tag === 'input' && e.type === 'password') { if (e.value) item.value = '(filled)'; }
      else if (tag === 'select') { item.value = clip(e.selectedOptions[0]?.text, 80); item.options = [...e.options].slice(0, 30).map(o => clip(o.text, 60)); }
      else if ((tag === 'input' || tag === 'textarea') && e.value) item.value = clip(e.value, 200);
      if (e.disabled) item.disabled = true;
      e.setAttribute('data-pallas-n', String(item.n));
      elements.push(item);
    }
    const all = (document.body ? document.body.innerText : '').replace(/[ \t]+\n/g, '\n').replace(/\n{3,}/g, '\n\n').trim();
    const page = { url: location.href, title: document.title, text: all.slice(0, 12000), elements };
    if ([...document.querySelectorAll('input[type=password]')].some(e => !e.value && e.getBoundingClientRect().width > 0 && getComputedStyle(e).visibility !== 'hidden')) page.signIn = true;
    if (all.length > 12000) page.truncated = true;
    return JSON.stringify(page);
    """#

    private static let findScript = #"""
    const e = n ? document.querySelector('[data-pallas-n="' + n + '"]') : (selector ? document.querySelector(selector) : null);
    """#

    private static let clickScript = findScript + #"""
    if (!e) return 'missing';
    e.scrollIntoView({ block: 'center' });
    if (e.focus) e.focus();
    e.click();
    return 'ok';
    """#

    private static let typeScript = findScript + #"""
    if (!e) return 'missing';
    const tag = e.tagName.toLowerCase();
    e.scrollIntoView({ block: 'center' });
    e.focus();
    if (tag === 'input' || tag === 'textarea') {
      const proto = tag === 'input' ? HTMLInputElement.prototype : HTMLTextAreaElement.prototype;
      Object.getOwnPropertyDescriptor(proto, 'value').set.call(e, text);
      e.dispatchEvent(new Event('input', { bubbles: true }));
      e.dispatchEvent(new Event('change', { bubbles: true }));
    } else if (tag === 'select') {
      const o = [...e.options].find(o => o.text.trim() === text.trim() || o.value === text);
      if (!o) return 'option';
      e.value = o.value;
      e.dispatchEvent(new Event('input', { bubbles: true }));
      e.dispatchEvent(new Event('change', { bubbles: true }));
    } else if (e.isContentEditable) {
      e.textContent = text;
      e.dispatchEvent(new InputEvent('input', { bubbles: true }));
    } else return 'not_field';
    if (submit) {
      if (e.form) { if (e.form.requestSubmit) e.form.requestSubmit(); else e.form.submit(); }
      else for (const type of ['keydown', 'keypress', 'keyup'])
        e.dispatchEvent(new KeyboardEvent(type, { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true }));
    }
    return 'ok';
    """#

    private func navigate(_ start: () -> WKNavigation?) async throws {
        finish(throwing: CancellationError())
        try await withCheckedThrowingContinuation { continuation in
            waiter = continuation
            navigation = start()
            guard navigation != nil else { finish(throwing: HostError("", code: "browser_no_page")); return }
            timer = Task {
                try? await Task.sleep(for: .seconds(20))
                if !Task.isCancelled { finish(throwing: HostError("", code: "browser_timeout")) }
            }
        }
    }
    private func finish(throwing error: Error? = nil) {
        timer?.cancel()
        timer = nil
        navigation = nil
        if let error { waiter?.resume(throwing: error) } else { waiter?.resume() }
        waiter = nil
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url, BrowserRoute.accepts(url) else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(throwing: HostError("", code: "browser_load_failed"))
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil, action.navigationType == .linkActivated,
           let url = action.request.url, BrowserRoute.accepts(url) { webView.load(action.request) }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loadError = nil
    }
    private func report(_ error: Error, navigation: WKNavigation?) {
        let issue = error as NSError
        if !(issue.domain == NSURLErrorDomain && issue.code == NSURLErrorCancelled) {
            loadError = error.localizedDescription
        }
        if self.navigation === navigation { finish(throwing: error) }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if self.navigation === navigation { finish() }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        report(error, navigation: navigation)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        report(error, navigation: navigation)
    }
}
