// MCP 服务器的网页登录，以及对话里的 `mcp_and_skills` 要 App 做的那一半。
//
// 登录本身在引擎里（Embedded/engine/mcp-login.cjs）：它登记自己、等网页回到 127.0.0.1 的临时端口、换令牌、存进钥匙串，
// 到期自己换。App 只负责把登录页给人看：`ASWebAuthenticationSession` 打开网页，引擎收到回跳后把网页转到
// `dshlocal://mcp-signin`，登录窗随之关闭。这里只管本机引擎；别的设备的服务器在那台设备上登录。
//
// 管道上的话见 Embedded/engine/mcp-servers.cjs（ownMcp…）和 mcp-tool.cjs（abilities…）。

import AuthenticationServices
import UIKit

@MainActor
final class McpSignIn: NSObject, ObservableObject {
    static let shared = McpSignIn()
    static let callbackScheme = "dshlocal"
    /// The device's own servers, as the engine calls their owner (mcp-login.cjs DEVICE).
    private static let device = "mac"

    /// Goes up when a server or its sign-in stands otherwise.
    @Published private(set) var revision = 0

    private struct Page { let url: URL; let owner: String; let name: String }
    private var waiting: [String: CheckedContinuation<Object, Error>] = [:]
    private var session: ASWebAuthenticationSession?
    private var showing: Page?
    /// A page that came while the app was not in front: a sign-in window cannot open then.
    private var held: Page?
    private var keepAlive = UIBackgroundTaskIdentifier.invalid

    override init() {
        super.init()
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                guard let page = Self.shared.held else { return }
                Self.shared.held = nil
                Self.shared.show(page)
            }
        }
    }

    // MARK: What the page asks

    /// How each server's sign-in stands: `needed`, `waiting`, `done`, or empty for one that wants none.
    func logins() async -> [String: String] {
        guard let servers = try? await ask("list")["servers"] as? Object else { return [:] }
        return servers.compactMapValues { ($0 as? Object)?["login"] as? String }
    }

    /// Returns once the person is through and the server is connected again. Closing the page is no error.
    func signIn(_ name: String) async throws {
        do { _ = try await ask("login", name: name, seconds: 11 * 60) }
        catch let error as HostError where error.code == "mcp_login_cancelled" {}
    }

    /// Ends the sign-in, here and at the service.
    func forget(_ name: String) async { _ = try? await ask("remove", name: name) }

    private func ask(_ op: String, name: String = "", seconds: Double = 40) async throws -> Object {
        let id = UUID().uuidString.lowercased()
        return try await withCheckedThrowingContinuation { continuation in
            waiting[id] = continuation
            let gone: @MainActor @Sendable () -> Void = { [weak self] in self?.answer(id, ["error": "engine_no_reply"]) }
            guard EmbeddedEngine.shared.command(["ownMcp": id, "op": op, "owner": Self.device, "name": name], onFailure: gone) else { return gone() }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                gone()
            }
        }
    }

    private func answer(_ id: String, _ reply: Object) {
        guard let continuation = waiting.removeValue(forKey: id) else { return }
        guard let raw = reply["error"] as? String else { return continuation.resume(returning: reply) }
        let code = raw.replacingOccurrences(of: "-", with: "_")
        continuation.resume(throwing: HostError(ToolErrors.person(code, "") ?? String(localized: "没有连上，请重试。"), code: code,
                                                detail: reply["detail"] as? String, internalDetail: true))
    }

    // MARK: What the engine says

    /// True when the line was for this.
    func engineSaid(_ line: Object) -> Bool {
        if let id = line["ownMcpReply"] as? String { answer(id, line); return true }
        if line["ownMcpChanged"] != nil { revision += 1; return true }
        guard let owner = line["owner"] as? String, let name = line["name"] as? String else { return false }
        if let address = line["ownMcpOpen"] as? String {
            guard let url = URL(string: address) else { return true }
            show(Page(url: url, owner: owner, name: name))
            return true
        }
        if line["ownMcpShut"] != nil {
            if held?.name == name { held = nil }
            if showing?.name == name { close() }
            return true
        }
        return false
    }

    private func show(_ page: Page) {
        // One sign-in at a time: the engine is told that the one before is given up.
        if let before = showing { close(); giveUp(before) }
        guard UIApplication.shared.applicationState == .active else { held = page; return }
        showing = page
        let web = ASWebAuthenticationSession(url: page.url, callbackURLScheme: Self.callbackScheme) { [weak self] _, error in
            Task { @MainActor in
                guard let self, self.showing?.url == page.url else { return }
                self.close()
                // Back with an address is the engine's answer that it has what it needs; anything else is the person closing the page.
                if error != nil { self.giveUp(page) }
            }
        }
        web.presentationContextProvider = self
        session = web
        // A code from another app: iOS leaves an app that is put away a while, and the engine listens for the page's return.
        keepAlive = UIApplication.shared.beginBackgroundTask(withName: "mcp-sign-in") { [weak self] in MainActor.assumeIsolated { self?.rest() } }
        if !web.start() { close(); giveUp(page) }
    }

    private func giveUp(_ page: Page) {
        _ = EmbeddedEngine.shared.command(["ownMcp": UUID().uuidString.lowercased(), "op": "cancel", "owner": page.owner, "name": page.name])
    }

    private func close() {
        showing = nil
        session?.cancel(); session = nil
        rest()
    }

    private func rest() {
        guard keepAlive != .invalid else { return }
        UIApplication.shared.endBackgroundTask(keepAlive)
        keepAlive = .invalid
    }

    // MARK: Skills from the chat

    /// The skills' part of `mcp_and_skills`: lists them, installs one from a link, from files in the workspace or from the
    /// text Pallas wrote, removes one that was added.
    static func skills(_ request: Object, root: URL = AppProfile.engineHome.appending(path: "skills", directoryHint: .isDirectory),
                       workspace: URL = URL.documentsDirectory.appending(path: "workspace", directoryHint: .isDirectory)) async -> Object {
        func failed(_ code: String, _ detail: String = "") -> Object { ["error": code, "detail": detail] }
        func given(_ key: String) -> String { (request[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let name = given("name")
        switch request["action"] as? String {
        case "list":
            return ["skills": await Task.detached { SkillInstall.repair(root); return SkillInstall.names(in: root) }.value]
        case "remove":
            guard let folder = SkillInstall.folder(of: name, in: root) else { return failed("skill-unknown") }
            do { try SkillInstall.remove(folder) } catch { return failed("skill-failed") }
            return ["name": name]
        default:
            do {
                let staged: SkillInstall.Staged
                if !given("text").isEmpty {
                    staged = try SkillInstall.stage(text: given("text"), fallback: name, source: name, root: root)
                } else if !given("path").isEmpty {
                    guard let file = workspaceFile(given("path"), in: workspace) else { return failed("skill-outside") }
                    staged = try await Task.detached(priority: .userInitiated) { try SkillInstall.stage(file: file, root: root) }.value
                } else if !given("url").isEmpty, !given("url").contains(where: \.isNewline) {
                    staged = try await SkillInstall.stage(given("url"), root: root)
                } else { return failed("skill-link") }
                defer { staged.discard() }
                guard let skill = staged.found.count == 1 ? staged.found[0] : staged.found.first(where: { $0.name == name || $0.name == SkillCard.slug(name) }) else {
                    return failed("skill-several", staged.found.prefix(40).map(\.name).joined(separator: ", "))
                }
                try await Task.detached(priority: .userInitiated) { try SkillInstall.install([skill], in: root) }.value
                return ["name": skill.name]
            } catch { return failed("skill-failed", error.localizedDescription) }
        }
    }

    /// A path as the tools name it, in the workspace or by its full address there; nil outside it, also through a link.
    static func workspaceFile(_ path: String, in workspace: URL) -> URL? {
        let inside = path.range(of: "/Documents/workspace/").map { String(path[$0.upperBound...]) } ?? (path.hasPrefix("/") ? nil : path)
        let root = workspace.resolvingSymlinksInPath().standardizedFileURL
        let file = (inside.map { root.appending(path: $0) } ?? URL(filePath: path)).resolvingSymlinksInPath().standardizedFileURL
        guard file.path.hasPrefix(root.path + "/"), FileManager.default.fileExists(atPath: file.path) else { return nil }
        return file
    }
}

extension McpSignIn: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
            return scene?.keyWindow ?? scene?.windows.first ?? ASPresentationAnchor()
        }
    }
}
