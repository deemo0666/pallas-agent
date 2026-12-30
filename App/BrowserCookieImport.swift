import SwiftUI
import WebKit
import UniformTypeIdentifiers

/// A user-selected Netscape cookies.txt export. Only the chosen host receives cookies.
struct BrowserCookieFile {
    struct Entry {
        let host: String
        let includesSubdomains: Bool
        let path: String
        let secure: Bool
        let httpOnly: Bool
        let expires: Date?
        let name: String
        let value: String

        func matches(_ site: String) -> Bool {
            host == site || (includesSubdomains && site.hasSuffix("." + host))
        }

        func cookie(for site: String, keepExpiry: Bool) -> HTTPCookie? {
            guard matches(site), expires.map({ $0 > Date() }) ?? true,
                  let origin = URL(string: (secure ? "https://" : "http://") + site) else { return nil }
            // An origin without a Domain attribute makes this a host-only cookie, including when the file
            // allowed subdomains. Importing into one site must never grant a sibling site the same login.
            var properties: [HTTPCookiePropertyKey: Any] = [.originURL: origin, .name: name, .value: value, .path: path]
            if secure { properties[.secure] = "TRUE" }
            if httpOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            if keepExpiry, let expires { properties[.expires] = expires }
            return HTTPCookie(properties: properties)
        }
    }

    let filename: String
    let entries: [Entry]

    func sites(including current: String?) -> [String] {
        var sites = Set(entries.map(\.host))
        if let current, entries.contains(where: { $0.matches(current) }) { sites.insert(current) }
        return sites.sorted()
    }

    func cookies(for site: String, keepExpiry: Bool) -> [HTTPCookie] {
        // After narrowing the domain, preserve the most specific source for a matching name and path.
        var chosen: [String: Entry] = [:]
        for entry in entries where entry.matches(site) {
            let key = entry.path + "\t" + entry.name
            if (chosen[key]?.host.count ?? 0) <= entry.host.count { chosen[key] = entry }
        }
        return chosen.values.compactMap { $0.cookie(for: site, keepExpiry: keepExpiry) }
    }

    @MainActor func install(in store: WKHTTPCookieStore, for site: String, keepExpiry: Bool) async throws {
        let cookies = cookies(for: site, keepExpiry: keepExpiry)
        guard !cookies.isEmpty else { throw ImportError.empty }
        for cookie in cookies { await store.setCookie(cookie) }
        // The setter has no error result. Verify the target site's cookies before reporting success.
        let stored = await store.allCookies()
        let byKey = Dictionary(stored.filter { $0.domain == site }.map { ($0.path + "\t" + $0.name, $0) },
                               uniquingKeysWith: { _, last in last })
        for cookie in cookies {
            guard let saved = byKey[cookie.path + "\t" + cookie.name], saved.value == cookie.value,
                  saved.isSecure == cookie.isSecure, saved.isHTTPOnly == cookie.isHTTPOnly,
                  saved.isSessionOnly == cookie.isSessionOnly else { throw ImportError.incomplete }
        }
    }

    static func parse(_ text: String, filename: String) throws -> Self {
        let now = Date()
        let entries = text.split(whereSeparator: \.isNewline).compactMap { row -> Entry? in
            let httpOnly = row.hasPrefix("#HttpOnly_")
            if row.hasPrefix("#") && !httpOnly { return nil }
            let columns = row.dropFirst(httpOnly ? "#HttpOnly_".count : 0).split(separator: "\t", omittingEmptySubsequences: false)
            guard columns.count == 7, ["TRUE", "FALSE"].contains(columns[1]), ["TRUE", "FALSE"].contains(columns[3]),
                  let seconds = Int64(columns[4]), seconds >= 0 else { return nil }
            let rawHost = columns[0].hasPrefix(".") ? columns[0].dropFirst() : columns[0]
            let host = rawHost.lowercased()
            guard !host.isEmpty, let origin = URL(string: "https://" + host),
                  origin.host == host, origin.path.isEmpty, origin.port == nil, origin.query == nil, origin.fragment == nil,
                  BrowserRoute.accepts(origin) else { return nil }
            let path = String(columns[2]), name = String(columns[5]), value = String(columns[6])
            guard path.hasPrefix("/"), !name.isEmpty, !name.contains("="),
                  [path, name, value].allSatisfy({ $0.rangeOfCharacter(from: .controlCharacters) == nil && !$0.contains(";") }) else { return nil }
            let expires = seconds == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(seconds))
            guard expires.map({ $0 > now }) ?? true else { return nil }
            let secure = columns[3] == "TRUE", subdomains = columns[1] == "TRUE"
            if name.hasPrefix("__Secure-") && !secure { return nil }
            if name.hasPrefix("__Host-") && (!secure || subdomains || path != "/") { return nil }
            if (name.hasPrefix("__Http-") || name.hasPrefix("__Host-Http-")) && (!secure || !httpOnly) { return nil }
            return Entry(host: host, includesSubdomains: subdomains, path: path, secure: secure, httpOnly: httpOnly,
                         expires: expires, name: name, value: value)
        }
        guard !entries.isEmpty else { throw ImportError.empty }
        return Self(filename: filename, entries: entries)
    }

    enum ImportError: LocalizedError {
        case large, empty, incomplete
        var errorDescription: String? {
            switch self {
            case .large: String(localized: "请选择 4 MB 以内的 Cookie 文件。")
            case .empty: String(localized: "文件中没有可导入的 Cookie。")
            case .incomplete: String(localized: "部分 Cookie 未能写入。")
            }
        }
    }

    static func read(_ url: URL) throws -> Self {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var failure: NSError?
        var result: Result<Self, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &failure) { file in
            result = Result {
                let limit = 4 * 1024 * 1024
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: limit + 1) ?? Data()
                guard data.count <= limit else { throw ImportError.large }
                guard let text = String(data: data, encoding: .utf8) else { throw ImportError.empty }
                return try parse(text, filename: url.lastPathComponent)
            }
        }
        if let result { return try result.get() }
        throw failure ?? CocoaError(.fileReadUnknown) as NSError
    }
}

struct BrowserCookieImport: View {
    let store: WKHTTPCookieStore
    let currentHost: String?
    let imported: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var reading = false
    @State private var saving = false
    @State private var file: BrowserCookieFile?
    @State private var sites: [String] = []
    @State private var site = ""
    @State private var keepExpiry = true
    @State private var issue: String?

    var body: some View {
        NavigationStack {
            SettingsForm {
                Button { picking = true } label: {
                    HStack {
                        Text("来源").foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "doc")
                        if let file { Text(verbatim: file.filename).lineLimit(1) }
                        else { Text("选择 cookies.txt 文件") }
                    }.contentShape(Rectangle())
                }
                .accessibilityIdentifier("browserCookieFile")
                if !sites.isEmpty {
                    Picker("仅导入到", selection: $site) {
                        ForEach(sites, id: \.self) { Text(verbatim: $0).tag($0) }
                    }
                }
                Toggle("保留原有效期", isOn: $keepExpiry)
                if let issue { Text(verbatim: issue).foregroundStyle(.red) }
                if reading || saving { ProgressView() }
            }
            .disabled(reading || saving)
            .navigationTitle("导入 Cookie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") { Task { await apply() } }.disabled(site.isEmpty || reading || saving)
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.plainText]) { result in
                switch result {
                case .success(let url): Task { await choose(url) }
                case .failure(let error):
                    if (error as NSError).code != NSUserCancelledError { issue = error.localizedDescription }
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .presentationDetents([.medium, .large])
    }

    @MainActor private func choose(_ url: URL) async {
        reading = true
        defer { reading = false }
        issue = nil
        file = nil
        site = ""
        sites = []
        do {
            let picked = try await Task.detached(priority: .userInitiated) { try BrowserCookieFile.read(url) }.value
            file = picked
            sites = picked.sites(including: currentHost)
            site = currentHost.flatMap { sites.contains($0) ? $0 : nil } ?? sites.first ?? ""
        } catch { issue = error.localizedDescription }
    }

    @MainActor private func apply() async {
        guard let file, !saving else { return }
        saving = true
        defer { saving = false }
        do {
            try await file.install(in: store, for: site, keepExpiry: keepExpiry)
            imported(site)
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}
