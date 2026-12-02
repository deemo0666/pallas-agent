#if os(iOS)
import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

/// A mail service the person signs in to with its own page (OAuth with PKCE, no client secret on the phone).
enum MailProvider: String, Codable, CaseIterable, Identifiable {
    case google, microsoft
    var id: String { rawValue }

    /// Gmail is off for now: gmail.readonly is a Google restricted scope, and offering it to everyone needs a paid
    /// security assessment every year. Its code stays; put `.google` back here to turn it on again.
    static let allCases: [MailProvider] = [/* .google, */ .microsoft]

    /// The `account` a tool call names: gmail or outlook (the service names work too).
    init?(account: String) {
        switch account.lowercased() {
        case "gmail", "google": self = .google
        case "outlook", "microsoft", "hotmail": self = .microsoft
        default: return nil
        }
    }

    var account: String { self == .google ? "gmail" : "outlook" }
    var connector: ConnectorID { self == .google ? .gmail : .outlook }

    /// From Info.plist, filled from the PALLAS_GOOGLE_CLIENT_ID / PALLAS_MICROSOFT_CLIENT_ID build settings.
    var clientID: String? {
        let key = self == .google ? "PallasGoogleClientID" : "PallasMicrosoftClientID"
        let value = (Bundle.main.object(forInfoDictionaryKey: key) as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        return value.isEmpty || value.hasPrefix("$(") ? nil : value
    }

    /// Google's iOS clients answer on the reversed client ID; Microsoft's on msauth.<bundle id>.
    var callbackScheme: String? {
        guard let clientID else { return nil }
        switch self {
        case .google: return clientID.split(separator: ".").reversed().joined(separator: ".")
        case .microsoft: return "msauth." + (Bundle.main.bundleIdentifier ?? "")
        }
    }

    var redirect: String? {
        guard let scheme = callbackScheme else { return nil }
        return self == .google ? scheme + ":/oauth2redirect" : scheme + "://auth"
    }

    fileprivate var authorizeURL: String {
        self == .google ? "https://accounts.google.com/o/oauth2/v2/auth" : "https://login.microsoftonline.com/common/oauth2/v2.0/authorize"
    }

    fileprivate var tokenURL: String {
        self == .google ? "https://oauth2.googleapis.com/token" : "https://login.microsoftonline.com/common/oauth2/v2.0/token"
    }

    /// Read and send. Nothing that deletes, moves or changes settings.
    fileprivate var scopes: String {
        switch self {
        case .google: "openid email https://www.googleapis.com/auth/gmail.readonly https://www.googleapis.com/auth/gmail.send"
        case .microsoft: "openid email offline_access User.Read Mail.Read Mail.Send"
        }
    }
}

/// Signed-in mail accounts and the mail calls the `email` tool makes. Tokens stay in the keychain.
@MainActor
final class MailAccounts: NSObject, ObservableObject {
    static let shared = MailAccounts()

    struct Account: Codable, Equatable { let address: String }

    private struct Credential: Codable {
        var access: String
        var refresh: String?
        var expiry: Date
        var address: String
    }

    @Published private(set) var accounts: [MailProvider: Account] = [:]
    @Published private(set) var signingIn: MailProvider?

    private let http = URLSession(configuration: .ephemeral, delegate: RedirectPolicy(), delegateQueue: nil)
    private var session: ASWebAuthenticationSession?
    private var refreshing: [MailProvider: Task<Credential, Error>] = [:]
    private var generations: [MailProvider: Int] = [:]

    override private init() {
        super.init()
        for provider in MailProvider.allCases {
            if let saved = Self.load(provider) { accounts[provider] = Account(address: saved.address) }
        }
    }

    func account(_ provider: MailProvider) -> Account? { accounts[provider] }

    private static func vaultKey(_ provider: MailProvider) -> String { "mail." + provider.rawValue }

    private static func load(_ provider: MailProvider) -> Credential? {
        guard let text = try? Vault.read(vaultKey(provider)), !text.isEmpty else { return nil }
        return try? JSONDecoder().decode(Credential.self, from: Data(text.utf8))
    }

    private func store(_ credential: Credential?, _ provider: MailProvider) throws {
        let text = try credential.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) } ?? ""
        try Vault.save(text, account: Self.vaultKey(provider))
        accounts[provider] = credential.map { Account(address: $0.address) }
    }

    // MARK: Signing in

    /// Opens the service's sign-in page. Returns a short message on failure, nil on success or when the page was closed.
    func signIn(_ provider: MailProvider) async -> String? {
        guard let clientID = provider.clientID, let redirect = provider.redirect, let scheme = provider.callbackScheme else {
            return String(localized: "这个版本没有配置 \(provider.connector.title) 登录。")
        }
        signingIn = provider
        defer { signingIn = nil; session = nil }
        do {
            let verifier = Self.random()
            let state = Self.random()
            var url = URLComponents(string: provider.authorizeURL)!
            var items: [URLQueryItem] = [
                .init(name: "client_id", value: clientID), .init(name: "redirect_uri", value: redirect),
                .init(name: "response_type", value: "code"), .init(name: "scope", value: provider.scopes),
                .init(name: "state", value: state), .init(name: "code_challenge_method", value: "S256"),
                .init(name: "code_challenge", value: Self.base64url(Data(SHA256.hash(data: Data(verifier.utf8))))),
            ]
            if provider == .google { items += [.init(name: "access_type", value: "offline"), .init(name: "prompt", value: "consent")] }
            else { items.append(.init(name: "prompt", value: "select_account")) }
            url.queryItems = items
            let back = try await browse(url.url!, scheme: scheme)
            let query = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
            guard value("state") == state else { throw HostError(String(localized: "登录页返回的结果对不上，请重试。")) }
            if let error = value("error") {
                return error == "access_denied" ? nil : String(localized: "登录没有完成：") + (value("error_description") ?? error)
            }
            guard let code = value("code") else { throw HostError(String(localized: "登录页没有返回授权。")) }
            let token = try await tokenRequest(provider, [
                "grant_type": "authorization_code", "code": code, "client_id": clientID,
                "redirect_uri": redirect, "code_verifier": verifier, "scope": provider.scopes,
            ])
            var credential = try credential(token, provider, previous: nil)
            if credential.address.isEmpty { credential.address = try await address(provider, access: credential.access) }
            try store(credential, provider)
            return nil
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Forgets the tokens here and, for Google, revokes them there.
    func signOut(_ provider: MailProvider) async {
        generations[provider, default: 0] += 1
        refreshing.removeValue(forKey: provider)?.cancel()
        let saved = Self.load(provider)
        try? store(nil, provider)
        if provider == .google, let token = saved?.refresh ?? saved?.access {
            var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke")!)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(Self.form(["token": token]).utf8)
            _ = try? await http.data(for: request)
        }
    }

    private func browse(_ url: URL, scheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            func finish(_ result: Result<URL, Error>) {
                guard !resumed else { return }
                resumed = true
                continuation.resume(with: result)
            }
            let web = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { url, error in
                DispatchQueue.main.async {
                    if let url { finish(.success(url)) } else { finish(.failure(error ?? CancellationError())) }
                }
            }
            web.presentationContextProvider = self
            web.prefersEphemeralWebBrowserSession = false
            session = web
            if !web.start() { finish(.failure(HostError(String(localized: "没能打开登录页。")))) }
        }
    }

    private func tokenRequest(_ provider: MailProvider, _ fields: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: provider.tokenURL)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.form(fields).utf8)
        let (data, response) = try await http.data(for: request)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (response as? HTTPURLResponse)?.statusCode == 200, object["access_token"] is String else {
            throw AppleData.Failure.mailAuthentication(provider.account)
        }
        return object
    }

    private func credential(_ token: [String: Any], _ provider: MailProvider, previous: Credential?) throws -> Credential {
        let access = token["access_token"] as? String ?? ""
        let seconds = (token["expires_in"] as? Double) ?? Double(token["expires_in"] as? String ?? "") ?? 3600
        var address = previous?.address ?? ""
        if address.isEmpty, let id = token["id_token"] as? String { address = Self.claims(id)["email"] as? String ?? "" }
        return Credential(access: access, refresh: token["refresh_token"] as? String ?? previous?.refresh,
                          expiry: Date().addingTimeInterval(seconds), address: address)
    }

    private func address(_ provider: MailProvider, access: String) async throws -> String {
        let url = provider == .google ? "https://gmail.googleapis.com/gmail/v1/users/me/profile" : "https://graph.microsoft.com/v1.0/me"
        var request = URLRequest(url: URL(string: url)!)
        request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
        let (data, _) = try await http.data(for: request)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return object["emailAddress"] as? String ?? object["mail"] as? String ?? object["userPrincipalName"] as? String ?? ""
    }

    private func accessToken(_ provider: MailProvider, forceRefresh: Bool = false) async throws -> String {
        guard let saved = Self.load(provider) else {
            throw AppleData.Failure.mailDisconnected(provider.account)
        }
        if !forceRefresh, saved.expiry.timeIntervalSinceNow > 60 { return saved.access }
        if let running = refreshing[provider] { return try await running.value.access }
        let generation = generations[provider, default: 0]
        let task = Task { () throws -> Credential in
            guard let refresh = saved.refresh, let clientID = provider.clientID else {
                throw AppleData.Failure.mailDisconnected(provider.account)
            }
            var fields = ["grant_type": "refresh_token", "refresh_token": refresh, "client_id": clientID]
            if provider == .microsoft { fields["scope"] = provider.scopes }
            let token: [String: Any]
            do { token = try await tokenRequest(provider, fields) } catch {
                throw AppleData.Failure.mailDisconnected(provider.account)
            }
            guard !Task.isCancelled, self.generations[provider, default: 0] == generation, self.accounts[provider] != nil else {
                throw AppleData.Failure.mailDisconnected(provider.account)
            }
            let next = try credential(token, provider, previous: saved)
            try store(next, provider)
            return next
        }
        refreshing[provider] = task
        defer { if refreshing[provider] == task { refreshing[provider] = nil } }
        return try await task.value.access
    }

    // MARK: Mail calls

    private func call(_ provider: MailProvider, _ method: String, _ url: URL, json: Any? = nil,
                      headers: [String: String] = [:], retried: Bool = false) async throws -> [String: Any] {
        let token = try await accessToken(provider, forceRefresh: retried)
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        let (data, response) = try await http.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401, !retried { return try await call(provider, method, url, json: json, headers: headers, retried: true) }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(status) else {
            throw AppleData.Failure.mailResponse(provider.account, status: status)
        }
        return object
    }

    private static func pathPart(_ id: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~")
        return id.addingPercentEncoding(withAllowedCharacters: allowed) ?? id
    }

    private static let bodyLimit = 20_000

    func search(_ provider: MailProvider, query: String?, limit: Int) async throws -> [String: Any] {
        let limit = min(max(limit, 1), 20)
        switch provider {
        case .google:
            var url = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages")!
            url.queryItems = [.init(name: "maxResults", value: String(limit))] + (query.map { [.init(name: "q", value: $0)] } ?? [])
            let list = try await call(provider, "GET", url.url!)
            let ids = (list["messages"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            var rows: [[String: Any]] = []
            for id in ids {
                var one = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages/" + Self.pathPart(id))!
                one.queryItems = [.init(name: "format", value: "metadata")] + ["From", "To", "Subject", "Date"].map { .init(name: "metadataHeaders", value: $0) }
                let message = try await call(provider, "GET", one.url!)
                let headers = Self.gmailHeaders(message["payload"] as? [String: Any])
                rows.append(["id": id, "from": headers["from"] ?? "", "subject": headers["subject"] ?? "", "date": headers["date"] ?? "",
                             "snippet": message["snippet"] as? String ?? "",
                             "unread": (message["labelIds"] as? [String] ?? []).contains("UNREAD")])
            }
            return ["account": provider.account, "messages": rows]
        case .microsoft:
            var url = URLComponents(string: "https://graph.microsoft.com/v1.0/me/messages")!
            var items: [URLQueryItem] = [.init(name: "$top", value: String(limit)),
                                         .init(name: "$select", value: "id,subject,from,receivedDateTime,bodyPreview,isRead")]
            if let query, !query.isEmpty { items.append(.init(name: "$search", value: "\"" + query.replacingOccurrences(of: "\"", with: " ") + "\"")) }
            else { items.append(.init(name: "$orderby", value: "receivedDateTime desc")) }
            url.queryItems = items
            let list = try await call(provider, "GET", url.url!)
            let rows: [[String: Any]] = (list["value"] as? [[String: Any]] ?? []).map { message in
                ["id": message["id"] as? String ?? "", "from": Self.graphAddress(message["from"]), "subject": message["subject"] as? String ?? "",
                 "date": message["receivedDateTime"] as? String ?? "", "snippet": message["bodyPreview"] as? String ?? "",
                 "unread": !(message["isRead"] as? Bool ?? true)]
            }
            return ["account": provider.account, "messages": rows]
        }
    }

    func read(_ provider: MailProvider, id: String) async throws -> [String: Any] {
        switch provider {
        case .google:
            var url = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages/" + Self.pathPart(id))!
            url.queryItems = [.init(name: "format", value: "full")]
            let message = try await call(provider, "GET", url.url!)
            let payload = message["payload"] as? [String: Any]
            let headers = Self.gmailHeaders(payload)
            return ["account": provider.account, "id": id, "thread_id": message["threadId"] as? String ?? "",
                    "from": headers["from"] ?? "", "to": headers["to"] ?? "", "cc": headers["cc"] ?? "",
                    "subject": headers["subject"] ?? "", "date": headers["date"] ?? "",
                    "body": Self.clip(Self.gmailBody(payload) ?? message["snippet"] as? String ?? "")]
        case .microsoft:
            var url = URLComponents(string: "https://graph.microsoft.com/v1.0/me/messages/" + Self.pathPart(id))!
            url.queryItems = [.init(name: "$select", value: "subject,from,toRecipients,ccRecipients,receivedDateTime,body")]
            let message = try await call(provider, "GET", url.url!, headers: ["Prefer": "outlook.body-content-type=\"text\""])
            func list(_ key: String) -> String { (message[key] as? [Any] ?? []).map(Self.graphAddress).joined(separator: ", ") }
            return ["account": provider.account, "id": id, "from": Self.graphAddress(message["from"]), "to": list("toRecipients"),
                    "cc": list("ccRecipients"), "subject": message["subject"] as? String ?? "",
                    "date": message["receivedDateTime"] as? String ?? "",
                    "body": Self.clip((message["body"] as? [String: Any])?["content"] as? String ?? "")]
        }
    }

    struct Envelope {
        let to: [String], cc: [String], subject: String, bodyPreview: String

        init(to: [String], cc: [String], subject: String, body: String = "") throws {
            guard !to.isEmpty else { throw AppleData.Failure.missingEmailAddress }
            self.to = try to.flatMap(Self.mailboxes)
            self.cc = try cc.flatMap(Self.mailboxes)
            self.subject = try Self.header(subject)
            let collapsed = body.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
            self.bodyPreview = collapsed.count <= 140 ? collapsed : String(collapsed.prefix(139)) + "…"
        }

        static func header(_ value: String) throws -> String {
            let line = value.replacingOccurrences(of: "\t", with: " ")
            guard line.unicodeScalars.allSatisfy({
                !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
            }) else { throw AppleData.Failure.invalidMailHeader }
            return line
        }

        /// Gmail metadata may retain a folded line or report its line ending as LF.
        static func receivedHeader(_ value: String) throws -> String {
            try header(value.replacingOccurrences(of: #"\r?\n[ \t]+"#, with: " ", options: .regularExpression))
        }

        private static func mailboxes(_ value: String) throws -> [String] {
            let input = try header(value)
            var values: [String] = [], field = "", quoted = false, escaped = false
            for character in input {
                if character == ",", !quoted {
                    values.append(try mailbox(field))
                    field = ""
                } else {
                    field.append(character)
                    if escaped { escaped = false }
                    else if quoted && character == "\\" { escaped = true }
                    else if character == "\"" { quoted.toggle() }
                }
            }
            guard !quoted else { throw AppleData.Failure.invalidMailHeader }
            values.append(try mailbox(field))
            return values
        }

        private static func mailbox(_ value: String) throws -> String {
            var address = value.trimmingCharacters(in: .whitespaces)
            // The confirmation and both providers use only the actual mailbox from a display name.
            // Skip a quoted display name before locating the address, which may itself have a quoted local part.
            if address.last == ">", let name = address.range(of: #"^(?:[^"<>]|"(?:[^"\\]|\\.)*")*<"#, options: .regularExpression) {
                address = String(address[name.upperBound..<address.index(before: address.endIndex)])
            }
            let atom = #"[^\s()<>,;:\\"@\[\]]+"#
            let local = #"(?:\"(?:[^\"\\]|\\.)+\"|"# + atom + ")"
            guard address.range(of: "^" + local + "@" + atom + "$", options: .regularExpression) != nil else {
                throw AppleData.Failure.invalidMailHeader
            }
            return address
        }

        func confirmation(from address: String) -> String {
            let separator = String(localized: "、")
            let recipients = to.joined(separator: separator)
            var step = String(localized: "用 \(address) 发邮件给 \(recipients)：\(subject)")
            if !cc.isEmpty {
                let copied = cc.joined(separator: separator)
                step += "\n" + String(localized: "抄送：\(copied)")
            }
            if !bodyPreview.isEmpty {
                step += "\n" + bodyPreview
            }
            return step
        }

        static func threadHeaders(_ headers: [String: String]) throws -> [String] {
            guard let id = headers["message-id"] else { return [] }
            let identifier = try receivedHeader(id).trimmingCharacters(in: .whitespaces)
            let references = try headers["references"].map(receivedHeader) ?? ""
            var lines = ["In-Reply-To: " + identifier], line = "References:"
            for token in (references + " " + identifier).split(separator: " ") {
                if line.utf8.count + 1 + token.utf8.count > 78, line != "References:" {
                    lines.append(line)
                    line = ""
                }
                line += " " + token
            }
            return lines + [line]
        }
    }

    func send(_ provider: MailProvider, to: [String], cc: [String], subject: String?, body: String, replyTo: String?,
              confirm: (Envelope) async throws -> Void) async throws -> [String: Any] {
        let sender = account(provider)
        return try await Self.deliver(provider, to: to, cc: cc, subject: subject, body: body, replyTo: replyTo,
            request: { method, url, json in
                guard self.account(provider) == sender else { throw AppleData.Failure.mailDisconnected(provider.account) }
                return try await self.call(provider, method, url, json: json)
            }, confirm: confirm)
    }

    static func deliver(_ provider: MailProvider, to: [String], cc: [String], subject: String?, body: String, replyTo: String?,
                        request: (String, URL, [String: Any]?) async throws -> [String: Any],
                        confirm: (Envelope) async throws -> Void) async throws -> [String: Any] {
        var recipients = to, title = subject ?? ""
        func useReplySubject(_ original: String?) {
            if title.isEmpty, let original { title = original.lowercased().hasPrefix("re:") ? original : "Re: " + original }
        }
        switch provider {
        case .google:
            var threadID: String?, extra: [String] = []
            if let replyTo {
                var url = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages/" + Self.pathPart(replyTo))!
                url.queryItems = [.init(name: "format", value: "metadata")] + ["From", "Reply-To", "Subject", "Message-ID", "References"].map { .init(name: "metadataHeaders", value: $0) }
                let original = try await request("GET", url.url!, nil)
                let headers = Self.gmailHeaders(original["payload"] as? [String: Any])
                threadID = original["threadId"] as? String
                if recipients.isEmpty, let sender = headers["reply-to"] ?? headers["from"] {
                    recipients = [try Envelope.receivedHeader(sender)]
                }
                if title.isEmpty { useReplySubject(try headers["subject"].map(Envelope.receivedHeader)) }
                extra = try Envelope.threadHeaders(headers)
            }
            let envelope = try Envelope(to: recipients, cc: cc, subject: title, body: body)
            try await confirm(envelope)
            var lines = ["To: " + envelope.to.joined(separator: ", ")]
            if !envelope.cc.isEmpty { lines.append("Cc: " + envelope.cc.joined(separator: ", ")) }
            lines += ["Subject: =?UTF-8?B?" + Data(envelope.subject.utf8).base64EncodedString() + "?=", "MIME-Version: 1.0",
                      "Content-Type: text/plain; charset=UTF-8", "Content-Transfer-Encoding: base64"] + extra
            let raw = lines.joined(separator: "\r\n") + "\r\n\r\n" + Data(body.utf8).base64EncodedString(options: .lineLength76Characters)
            var json: [String: Any] = ["raw": Self.base64url(Data(raw.utf8))]
            if let threadID { json["threadId"] = threadID }
            let sent = try await request("POST", URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages/send")!, json)
            return ["result": "sent", "account": provider.account, "id": sent["id"] as? String ?? ""]
        case .microsoft:
            let base = "https://graph.microsoft.com/v1.0/me/"
            let originalURL = replyTo.map { base + "messages/" + Self.pathPart($0) }
            if let originalURL {
                var url = URLComponents(string: originalURL)!
                url.queryItems = [.init(name: "$select", value: "subject,from,replyTo")]
                let message = try await request("GET", url.url!, nil)
                useReplySubject(message["subject"] as? String)
                if recipients.isEmpty {
                    let reply = message["replyTo"] as? [[String: Any]] ?? []
                    let from = (message["from"] as? [String: Any]).map { [$0] } ?? []
                    recipients = try (reply.isEmpty ? from : reply).map {
                        guard let address = ($0["emailAddress"] as? [String: Any])?["address"] as? String else {
                            throw AppleData.Failure.invalidMailHeader
                        }
                        return address
                    }
                }
            }
            let envelope = try Envelope(to: recipients, cc: cc, subject: title, body: body)
            try await confirm(envelope)
            func graph(_ list: [String]) -> [[String: Any]] { list.map { ["emailAddress": ["address": $0]] } }
            var message: [String: Any] = ["subject": envelope.subject, "toRecipients": graph(envelope.to), "ccRecipients": graph(envelope.cc)]
            if let originalURL {
                _ = try await request("POST", URL(string: originalURL + "/reply")!, ["comment": body, "message": message])
            } else {
                message["body"] = ["contentType": "Text", "content": body]
                _ = try await request("POST", URL(string: base + "sendMail")!, ["message": message, "saveToSentItems": true])
            }
            return ["result": "sent", "account": provider.account]
        }
    }

    // MARK: Parsing

    private static func gmailHeaders(_ payload: [String: Any]?) -> [String: String] {
        var out: [String: String] = [:]
        for header in payload?["headers"] as? [[String: Any]] ?? [] {
            if let name = header["name"] as? String, let value = header["value"] as? String { out[name.lowercased()] = value }
        }
        return out
    }

    /// The text/plain part, else the text/html part without tags.
    private static func gmailBody(_ payload: [String: Any]?) -> String? {
        var plain: String?, html: String?
        func walk(_ part: [String: Any]) {
            let type = (part["mimeType"] as? String ?? "").lowercased()
            if let data = (part["body"] as? [String: Any])?["data"] as? String, let bytes = decode(data) {
                let text = String(decoding: bytes, as: UTF8.self)
                if type == "text/plain", plain == nil { plain = text } else if type == "text/html", html == nil { html = text }
            }
            for child in part["parts"] as? [[String: Any]] ?? [] { walk(child) }
        }
        if let payload { walk(payload) }
        return plain ?? html.map(stripTags)
    }

    private static func stripTags(_ html: String) -> String {
        var text = html.replacingOccurrences(of: #"(?is)<(script|style)[^>]*>.*?</\1>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)<br\s*/?>|</p>|</div>|</tr>"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        for (entity, char) in ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'"] {
            text = text.replacingOccurrences(of: entity, with: char)
        }
        return text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
    }

    private static func graphAddress(_ value: Any?) -> String {
        guard let address = (value as? [String: Any])?["emailAddress"] as? [String: Any] else { return "" }
        let name = address["name"] as? String ?? "", mail = address["address"] as? String ?? ""
        return name.isEmpty || name == mail ? mail : "\(name) <\(mail)>"
    }

    private static func clip(_ text: String) -> String {
        text.count > bodyLimit ? String(text.prefix(bodyLimit)) + "\n[… cut at \(bodyLimit) characters]" : text
    }

    // MARK: Encoding

    private static func random() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64url(Data(bytes))
    }

    private static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func decode(_ text: String) -> Data? {
        var base = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base.count % 4 != 0 { base += "=" }
        return Data(base64Encoded: base)
    }

    /// The payload of a token that came straight from the token endpoint over TLS; only its email is read.
    private static func claims(_ jwt: String) -> [String: Any] {
        let parts = jwt.split(separator: ".")
        guard parts.count > 1, let data = decode(String(parts[1])) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private static func form(_ fields: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.sorted().joined(separator: "&")
    }
}

extension MailAccounts: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
            return scene?.keyWindow ?? scene?.windows.first ?? ASPresentationAnchor()
        }
    }
}
#endif
