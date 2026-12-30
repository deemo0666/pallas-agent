import Combine
import UniformTypeIdentifiers
import WebKit

@MainActor
final class BrowserTab: ObservableObject, Identifiable {
    let id = UUID()
    // Keep offscreen pages laid out for the browser tools as well.
    let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    @Published private(set) var url: URL?
    @Published private(set) var title = ""
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var loading = false
    @Published private(set) var progress = 0.0
    @Published var loadError: String?
    var retryURL: URL?

    var name: String { title.isEmpty ? (url?.host ?? String(localized: "新标签页")) : title }

    init() {
        web.allowsBackForwardNavigationGestures = true
        web.publisher(for: \.url).assign(to: &$url)
        web.publisher(for: \.title).map { $0 ?? "" }.assign(to: &$title)
        web.publisher(for: \.canGoBack).assign(to: &$canGoBack)
        web.publisher(for: \.canGoForward).assign(to: &$canGoForward)
        web.publisher(for: \.isLoading).assign(to: &$loading)
        web.publisher(for: \.estimatedProgress).assign(to: &$progress)
    }
}

@MainActor
final class BrowserTools: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    static let shared = BrowserTools()
    @Published private(set) var tabs: [BrowserTab]
    @Published private(set) var selected: BrowserTab
    var web: WKWebView { selected.web }
    private var navigation: WKNavigation?
    private var waiter: CheckedContinuation<Void, Error>?
    private var timer: Task<Void, Never>?

    override init() {
        let tab = BrowserTab()
        tabs = [tab]
        selected = tab
        super.init()
        configure(tab)
    }

    private func configure(_ tab: BrowserTab) {
        tab.web.navigationDelegate = self
        tab.web.uiDelegate = self
    }

    // A tool step can span a navigation, a script and a sign-in. Its page stays the same until it returns.
    var canChangeTabs: Bool { activeRequest == nil }

    func newTab() {
        guard canChangeTabs else { return }
        let tab = BrowserTab()
        configure(tab)
        tabs.append(tab)
        select(tab)
    }

    func select(_ tab: BrowserTab) {
        guard canChangeTabs, selected !== tab, tabs.contains(where: { $0 === tab }) else { return }
        if agentWorking { takeOver() }
        selected = tab
        preview = nil
    }

    /// A link opened from the chat or settings returns to its existing tab, preserving that page's history.
    func openLink(_ url: URL) {
        guard BrowserRoute.accepts(url), web.url != url else { return }
        if canChangeTabs, let existing = tabs.first(where: { $0.web.url == url }) {
            select(existing)
            return
        }
        if agentWorking { takeOver() }
        if canChangeTabs, web.url != nil || web.isLoading { newTab() }
        selected.retryURL = url
        web.load(URLRequest(url: url))
    }

    func close(_ tab: BrowserTab) {
        guard canChangeTabs, let at = tabs.firstIndex(where: { $0 === tab }) else { return }
        if tabs.count == 1 { newTab() }
        tabs.remove(at: at)
        if selected === tab { select(tabs[min(at, tabs.count - 1)]) }
        tab.web.navigationDelegate = nil
        tab.web.uiDelegate = nil
        tab.web.stopLoading()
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
            let files: [String]?
        }
        let browserRequest: UUID
        let action: String
        let args: Args
    }
    struct Cancel: Decodable { let browserCancel: UUID }

    private var running: [UUID: Task<String, Error>] = [:]
    private var tail: Task<Void, Never>?
    /// The request past the queue, doing its step now.
    @Published private var activeRequest: UUID?
    /// Ends the script under way (`javaScript`), as cancelled.
    private var stopScript: (() -> Void)?
    /// How long a model's script (browser_run_js) may run; the tool's description says so too.
    private static let scriptLimit: Duration = .seconds(60)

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
        let tab = selected
        guard web.url != nil, web.bounds.width > 0 else { return }
        let image = try? await tab.web.takeSnapshot(configuration: nil)
        if selected === tab { preview = image }
    }

    /// One request at a time: there is one page. Returns the page JSON, or the error line for the engine.
    func handle(_ request: Request) async -> (value: String?, error: String?) {
        let id = request.browserRequest
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            try Task.checkCancellation()
            self.activeRequest = id
            defer { if self.activeRequest == id { self.activeRequest = nil } }
            self.usedInTurn = true
            try await self.waitForPerson()
            // The person used the page since the model last read it: its numbers and plan may be stale,
            // so show it the page as they left it instead of doing the step.
            if self.personTouched {
                self.personTouched = false
                if self.web.url != nil {
                    let page = try await self.snapshot(marked: true)
                    await self.refreshPreview()
                    return page
                }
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
        // The person, a page load or a script is waited for only by the request under way; a queued one just drops out.
        guard id == activeRequest else { return }
        releaseWaiter?.resume(throwing: CancellationError())
        releaseWaiter = nil
        if waiter != nil {
            web.stopLoading()
            finish(throwing: CancellationError())
        }
        stopScript?()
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
            let result = try await javaScript(args.script ?? "", [:], world: .page, limit: Self.scriptLimit, timeoutCode: "browser_script_timeout")
            return String(Self.describe(result).prefix(16000))
        case "upload":
            try requirePage()
            try await upload(args.files ?? [], element: args.element ?? 0, selector: args.selector ?? "")
            // The page reads the files and draws their names or previews.
            try await Task.sleep(for: .milliseconds(700))
        default:
            throw HostError("", code: "browser_failed")
        }
        return try await snapshot()
    }

    // MARK: - Giving files to a page (browser_upload)

    /// A file for a page's file input, checked to lie in the workspace or the attachment store.
    struct UploadFile: Equatable {
        let url: URL
        let size: Int
        /// The MIME type the page sees; empty when the extension says nothing.
        let type: String
        let modified: Double
        /// The path as the model gave it, for error lines.
        let shown: String
    }

    static let uploadCountLimit = 10
    static let uploadByteLimit = 200 * 1024 * 1024
    /// One piece of a file on its way into the page: a multiple of 3, so every piece is whole base64.
    private static let uploadPiece = 3 * 1024 * 1024

    /// A path the model gave: `/root/workspace/…` (the Linux view), an absolute path, or one relative to the
    /// workspace. It has to be a regular file inside the workspace or the attachment store.
    nonisolated static func uploadFile(_ given: String, workspace: URL, attachments: URL) throws -> UploadFile {
        let alias = "/root/workspace"
        let url: URL
        if given == alias || given.hasPrefix(alias + "/") {
            url = workspace.appending(path: String(given.dropFirst(alias.count)))
        } else if given.hasPrefix("/") {
            url = URL(fileURLWithPath: given)
        } else {
            url = workspace.appending(path: given)
        }
        // Symlinks resolved on both sides (/var and /private/var name the same folder), for a missing file
        // through the deepest folder that exists, so it reads as missing and not as outside.
        let real = AppleData.resolved(url)
        let inside = [workspace, attachments].contains { root in
            let base = AppleData.resolved(root).path
            return real.path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
        }
        guard inside else { throw HostError("", code: "browser_upload_outside", subject: given) }
        let values = try? real.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
        guard values?.isRegularFile == true else { throw HostError("", code: "browser_upload_missing", subject: given) }
        return UploadFile(url: real, size: values?.fileSize ?? 0,
                          type: UTType(filenameExtension: real.pathExtension.lowercased())?.preferredMIMEType ?? "",
                          modified: ((values?.contentModificationDate ?? Date()).timeIntervalSince1970 * 1000).rounded(), shown: given)
    }

    /// Whether a file input's `accept` list takes the file: `.ext`, `type/*` or a full MIME type; an empty
    /// list takes anything.
    nonisolated static func accepts(_ accept: String, name: String, type: String) -> Bool {
        let wanted = accept.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !wanted.isEmpty else { return true }
        let name = name.lowercased(), type = type.lowercased()
        return wanted.contains { item in
            if item.hasPrefix(".") { return name.hasSuffix(item) }
            if item.hasSuffix("/*") { return type.hasPrefix(item.dropLast(1)) }
            return item == type
        }
    }

    /// Puts the files into the page's file input, as if the person had picked them, and tells the page.
    private func upload(_ paths: [String], element: Int, selector: String) async throws {
        let given = paths.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !given.isEmpty, given.count <= Self.uploadCountLimit else { throw HostError("", code: "browser_upload_count") }
        let files = try given.map {
            try Self.uploadFile($0, workspace: URL.documentsDirectory.appending(path: "workspace"),
                                attachments: AppProfile.engineHome.appending(path: "attachments"))
        }
        guard files.reduce(0, { $0 + $1.size }) <= Self.uploadByteLimit else { throw HostError("", code: "browser_upload_too_large") }

        let target: [String: Any] = ["n": element, "selector": selector]
        let found = try await pageScript(Self.uploadFindScript, target)
        guard let input = (try? JSONSerialization.jsonObject(with: Data(found.utf8))) as? [String: Any] else {
            throw HostError("", code: found == "not_file" ? "browser_not_file_input" : "browser_element_missing")
        }
        if files.count > 1, input["multiple"] as? Bool != true { throw HostError("", code: "browser_upload_one") }
        let accept = input["accept"] as? String ?? ""
        if let refused = files.first(where: { !Self.accepts(accept, name: $0.url.lastPathComponent, type: $0.type) }) {
            throw HostError("", code: "browser_upload_rejected", subject: refused.shown)
        }

        // The bytes go in piece by piece and wait in the app's own content world, out of the page's reach.
        let batch = UUID().uuidString
        do {
            for (index, file) in files.enumerated() {
                let handle = try FileHandle(forReadingFrom: file.url)
                defer { try? handle.close() }
                while let piece = try handle.read(upToCount: Self.uploadPiece), !piece.isEmpty {
                    try Task.checkCancellation()
                    _ = try await pageScript(Self.uploadPieceScript, ["batch": batch, "index": index, "data": piece.base64EncodedString()])
                }
            }
            let described = files.map { ["name": $0.url.lastPathComponent, "type": $0.type, "modified": $0.modified, "size": $0.size] as [String: Any] }
            var arguments = target
            arguments["batch"] = batch
            arguments["files"] = described
            let outcome = try await pageScript(Self.uploadSetScript, arguments)
            switch outcome {
            case "ok": return
            case "missing": throw HostError("", code: "browser_element_missing")
            case "not_file": throw HostError("", code: "browser_not_file_input")
            default: throw HostError("", code: "browser_upload_failed")
            }
        } catch {
            _ = try? await pageScript(Self.uploadDropScript, ["batch": batch])
            if error is HostError || error is CancellationError { throw error }
            throw HostError("", code: "browser_upload_failed")
        }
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
    /// They return at once; only a page whose own scripts hold its thread keeps them waiting.
    private func pageScript(_ body: String, _ arguments: [String: Any]) async throws -> String {
        try await javaScript(body, arguments, world: .defaultClient, limit: .seconds(20), timeoutCode: "browser_failed") as? String ?? ""
    }

    /// A script with a time limit, which `cancel(_:)` also ends. WebKit cannot stop a script, and one that never
    /// settles (a promise waiting for something that never comes) would hold every later browser call behind it:
    /// the call ends here and the script is left to the page.
    private func javaScript(_ body: String, _ arguments: [String: Any], world: WKContentWorld, limit: Duration,
                            timeoutCode: String) async throws -> Any? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Any?, Error>) in
            var settled = false
            var timer: Task<Void, Never>?
            let settle = { (result: Result<Any?, Error>) in
                guard !settled else { return }
                settled = true
                timer?.cancel()
                self.stopScript = nil
                continuation.resume(with: result)
            }
            stopScript = { settle(.failure(CancellationError())) }
            timer = Task { @MainActor in
                try? await Task.sleep(for: limit)
                if !Task.isCancelled { settle(.failure(HostError("", code: timeoutCode))) }
            }
            web.callAsyncJavaScript(body, arguments: arguments, in: nil, in: world) { result in
                switch result {
                case .success(let value): settle(.success(value))
                case .failure(let error): settle(.failure(Self.scriptError(error)))
                }
            }
        }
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
      const tag = e.tagName.toLowerCase();
      // A file input is listed even when the page hides it behind a button of its own.
      const file = tag === 'input' && e.type === 'file';
      if (!file) {
        const r = e.getBoundingClientRect();
        if (!r.width || !r.height) continue;
        const st = getComputedStyle(e);
        if (st.visibility === 'hidden' || st.display === 'none' || e.closest('[aria-hidden=true]')) continue;
      }
      let kind = tag === 'a' ? 'link' : tag === 'input' ? 'input:' + (e.type || 'text') : (e.getAttribute('role') || tag);
      if (e.isContentEditable && tag !== 'input' && tag !== 'textarea') kind = 'editable';
      const label = clip(e.getAttribute('aria-label') || (e.labels && e.labels[0] && e.labels[0].innerText)
        || (tag === 'input' || tag === 'select' || tag === 'textarea' ? '' : e.innerText)
        || e.getAttribute('placeholder') || e.getAttribute('title') || e.querySelector?.('img[alt]')?.alt || e.getAttribute('name'), 120);
      const item = { n: elements.length + 1, kind, label };
      if (tag === 'a') item.href = clip(e.getAttribute('href'), 160);
      if (file) {
        if (e.accept) item.accept = clip(e.accept, 200);
        if (e.multiple) item.multiple = true;
        if (e.files && e.files.length) item.files = [...e.files].slice(0, 10).map(f => clip(f.name, 80));
      } else if (tag === 'input' && (e.type === 'checkbox' || e.type === 'radio')) item.checked = e.checked;
      else if (tag === 'input' && e.type === 'password') { if (e.value) item.value = '(filled)'; }
      else if (tag === 'select') { item.value = clip(e.selectedOptions[0]?.text, 80); item.options = [...e.options].slice(0, 30).map(o => clip(o.text, 60)); }
      else if ((tag === 'input' || tag === 'textarea') && !file && e.value) item.value = clip(e.value, 200);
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

    /// What the file input takes, or why the element cannot take files.
    private static let uploadFindScript = findScript + #"""
    if (!e) return 'missing';
    if (e.tagName !== 'INPUT' || e.type !== 'file') return 'not_file';
    return JSON.stringify({ accept: e.accept || '', multiple: !!e.multiple });
    """#

    /// Keeps one piece of one file until the whole batch is in.
    private static let uploadPieceScript = #"""
    const store = globalThis.pallasUploads ??= {};
    const parts = (store[batch] ??= [])[index] ??= [];
    if (Uint8Array.fromBase64) parts.push(Uint8Array.fromBase64(data));
    else {
      const raw = atob(data), bytes = new Uint8Array(raw.length);
      for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
      parts.push(bytes);
    }
    return 'ok';
    """#

    /// Sets the input's files and fires the events a picker would.
    private static let uploadSetScript = findScript + #"""
    const parts = (globalThis.pallasUploads || {})[batch] || [];
    if (globalThis.pallasUploads) delete globalThis.pallasUploads[batch];
    if (!e) return 'missing';
    if (e.tagName !== 'INPUT' || e.type !== 'file') return 'not_file';
    const picked = new DataTransfer();
    files.forEach((f, i) => picked.items.add(new File(parts[i] || [], f.name, { type: f.type, lastModified: f.modified })));
    if (files.some((f, i) => picked.files[i]?.size !== f.size)) return 'incomplete';
    e.files = picked.files;
    e.dispatchEvent(new Event('input', { bubbles: true }));
    e.dispatchEvent(new Event('change', { bubbles: true }));
    return 'ok';
    """#

    private static let uploadDropScript = #"""
    if (globalThis.pallasUploads) delete globalThis.pallasUploads[batch];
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
        if webView === web { finish(throwing: HostError("", code: "browser_load_failed")) }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil, action.navigationType == .linkActivated,
           let url = action.request.url, BrowserRoute.accepts(url) {
            if onScreen, webView === web, canChangeTabs, !agentWorking, !personInControl {
                newTab()
                web.load(action.request)
            } else { webView.load(action.request) }
        }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        tabs.first { $0.web === webView }?.loadError = nil
    }
    private func report(_ error: Error, in webView: WKWebView, navigation: WKNavigation?) {
        let issue = error as NSError
        if !(issue.domain == NSURLErrorDomain && issue.code == NSURLErrorCancelled),
           let tab = tabs.first(where: { $0.web === webView }) {
            tab.retryURL = issue.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? webView.url ?? tab.retryURL
            tab.loadError = error.localizedDescription
        }
        if self.navigation === navigation { finish(throwing: error) }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if self.navigation === navigation { finish() }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        report(error, in: webView, navigation: navigation)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        report(error, in: webView, navigation: navigation)
    }
}
