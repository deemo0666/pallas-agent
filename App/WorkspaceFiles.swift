import SwiftUI

// MARK: - 文件

private struct WorkspaceEntry: Identifiable, Equatable {
    let name: String
    let directory: Bool
    let size: Int?
    var id: String { name }
}

private struct WorkspaceHit: Identifiable {
    let path: String
    let directory: Bool
    var id: String { path }
}

/// 文件 on its own page.
struct WorkspaceBrowserPage: View {
    @ObservedObject var chat: Conversation
    let host: Harness
    var body: some View {
        List { WorkspaceBrowserRows(chat: chat, host: host) }
            .groupedList().scrollContentBackground(.hidden).background(ChatColors.canvas.ignoresSafeArea())
    }
}

/// The workspace one folder at a time: a name search, path capsules, rows with
/// size and time, folder and file counts; a file opens its preview.
struct WorkspaceBrowserRows: View {
    @ObservedObject var chat: Conversation
    let host: Harness
    @State private var path = ""
    @State private var entries: [WorkspaceEntry]?
    @State private var truncated = false
    @State private var times: [String: Date] = [:]
    @State private var failure: String?
    @State private var missing = false
    @State private var query = ""
    @State private var results: [WorkspaceHit]?
    @State private var searchFailure: String?
    @State private var attempt = 0
    @State private var copied: String?

    private var root: String { chat.workspace }
    private var searchingFiles: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    private func child(_ name: String) -> String { path.isEmpty ? name : path + "/" + name }
    private func absolute(_ relative: String) -> String {
        if relative.hasPrefix("/") || root.isEmpty { return relative }
        return relative.isEmpty ? root : (root.hasSuffix("/") ? root : root + "/") + relative
    }

    var body: some View {
        Section {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(ChatColors.muted)
                TextField("搜索文件", text: $query).noAutomaticCapitalization().autocorrectionDisabled().submitLabel(.search)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(ChatColors.muted) }
                        .buttonStyle(.plain).accessibilityLabel("清除")
                }
            }
            if !searchingFiles {
                ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        crumb(String(localized: "文件夹"), target: "")
                        let parts = path.split(separator: "/").map(String.init)
                        ForEach(parts.indices, id: \.self) { i in
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(ChatColors.muted)
                            crumb(parts[i], target: parts[...i].joined(separator: "/")).id(i)
                        }
                    }
                }.onChange(of: path, initial: true) { _, path in
                    let count = path.split(separator: "/").count
                    if count > 0 { reader.scrollTo(count - 1, anchor: .trailing) }
                }
                }
            }
        }.listRowBackground(ChatColors.chip)
        .task(id: "\(host.sessionID)|\(root)|\(path)|\(attempt)") { await list() }
        .task(id: query) { await searchFiles() }
        if let copied {
            Section { Text(String(localized: "已复制 ") + copied).font(.callout) }.listRowBackground(Color.clear)
                .task(id: copied) {
                    do { try await Task.sleep(for: .seconds(2)); self.copied = nil } catch {}
                }
        }
        if searchingFiles { searchSection } else { folderSection }
    }

    private func crumb(_ title: String, target: String) -> some View {
        let current = target == path
        return Button { path = target } label: {
            Text(verbatim: title).font(.subheadline).lineLimit(1)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background((current ? Color.accentColor : ChatColors.muted).opacity(current ? 0.16 : 0.1), in: Capsule())
                .foregroundStyle(current ? Color.accentColor : ChatColors.ink)
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var folderSection: some View {
        if let failure {
            Section {
                HostEmptyState(symbol: "folder.badge.questionmark", title: String(localized: "打不开这个文件夹"), message: failure,
                               action: missing ? (String(localized: "回到上一级"), { path = path.split(separator: "/").dropLast().joined(separator: "/") }) : (String(localized: "重试"), { attempt += 1 }))
            }.listRowBackground(Color.clear)
        } else if let entries {
            if entries.isEmpty {
                Section { HostEmptyState(symbol: "folder", title: String(localized: "空文件夹")) }.listRowBackground(Color.clear)
            } else {
                let folders = entries.filter(\.directory).count, files = entries.count - folders
                Section {
                    ForEach(entries) { entry in entryRow(entry) }
                } footer: {
                    Text([folders > 0 ? String(localized: "\(folders) 个文件夹") : nil, files > 0 ? String(localized: "\(files) 个文件") : nil,
                          truncated ? String(localized: "只列出了前 \(entries.count) 项") : nil].compactMap { $0 }.joined(separator: String(localized: "，")))
                }.listRowBackground(ChatColors.chip)
            }
        } else {
            Section { ProgressView().frame(maxWidth: .infinity) }.listRowBackground(Color.clear)
        }
    }

    private func rowLabel(name: String, directory: Bool, line: String, mono: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: directory ? "folder.fill" : WorkspaceFilePreview.symbol(for: name))
                .foregroundStyle(directory ? Color.accentColor : ChatColors.muted).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name).foregroundStyle(ChatColors.ink).lineLimit(2)
                if !line.isEmpty {
                    Text(verbatim: line).font(mono ? .caption.monospaced() : .caption.monospacedDigit()).foregroundStyle(ChatColors.muted)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            if directory { Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(ChatColors.muted) }
        }.contentShape(Rectangle())
    }

    /// A file's row: an .html file of this phone's workspace opens as an app, where its scripts run; any
    /// other file opens its preview.
    @ViewBuilder private func fileLink<Content: View>(_ relative: String, @ViewBuilder label: @escaping () -> Content) -> some View {
        NavigationLink { WorkspaceFilePreview(host: host, path: relative) } label: { label() }
    }

    @ViewBuilder private func entryRow(_ entry: WorkspaceEntry) -> some View {
        let relative = child(entry.name)
        let line = [entry.size.map(HostPanelFormat.bytes), times[entry.name].map { HostPanelFormat.fileTime($0) }].compactMap { $0 }.joined(separator: " · ")
        Group {
            if entry.directory {
                Button { path = relative } label: { rowLabel(name: entry.name, directory: true, line: line) }.buttonStyle(.plain)
            } else {
                fileLink(relative) { rowLabel(name: entry.name, directory: false, line: line) }
            }
        }.accessibilityIdentifier(entry.name)
        .contextMenu {
            if entry.directory { Button("打开") { path = relative } }
            Button("复制路径") { copy(absolute(relative)) }
        }
    }

    @ViewBuilder private var searchSection: some View {
        if let searchFailure {
            Section { HostEmptyState(symbol: "magnifyingglass", title: String(localized: "没能搜索"), message: searchFailure) }.listRowBackground(Color.clear)
        } else if let results {
            if results.isEmpty {
                Section { HostEmptyState(symbol: "magnifyingglass", title: String(localized: "没有找到")) }.listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(results) { hit in
                        let trimmed = hit.path.hasSuffix("/") ? String(hit.path.dropLast()) : hit.path
                        let name = (trimmed as NSString).lastPathComponent, parent = (trimmed as NSString).deletingLastPathComponent
                        Group {
                            if hit.directory {
                                Button { query = ""; path = trimmed } label: { rowLabel(name: name, directory: true, line: parent, mono: true) }.buttonStyle(.plain)
                            } else {
                                fileLink(trimmed) { rowLabel(name: name, directory: false, line: parent, mono: true) }
                            }
                        }.contextMenu { Button("复制路径") { copy(absolute(trimmed)) } }
                    }
                }.listRowBackground(ChatColors.chip)
            }
        } else {
            Section { ProgressView().frame(maxWidth: .infinity) }.listRowBackground(Color.clear)
        }
    }

    private func copy(_ text: String) {
        PlatformPasteboard.copy(text)
        #if os(iOS)
        ActionNotice.show(String(localized: "已复制"))
        #else
        copied = (text as NSString).lastPathComponent
        #endif
    }

    private func list() async {
        failure = nil; missing = false; entries = nil; times = [:]
        do {
            let data = try await host.rpc("workspaceFiles/list", args: ["workspaceFileScopeId": host.sessionID, "path": path.isEmpty ? "." : path])
            try Task.checkCancellation()
            let found = (data["entries"] as? [Object] ?? []).compactMap { item -> WorkspaceEntry? in
                guard let name = item["name"] as? String, !name.isEmpty else { return nil }
                return WorkspaceEntry(name: name, directory: item["type"] as? String == "directory", size: (item["size"] as? NSNumber)?.intValue)
            }
            let sorted = found.sorted { $0.directory != $1.directory ? $0.directory : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            entries = sorted
            truncated = data["truncated"] as? Bool == true
            // Modified times arrive a few at a time.
            let files = Array(sorted.filter { !$0.directory }.prefix(120))
            var start = 0
            while start < files.count {
                try Task.checkCancellation()
                let chunk = files[start..<min(start + 6, files.count)]
                start += 6
                let session = host.sessionID
                let dates = await withTaskGroup(of: (String, Date?).self) { group in
                    for entry in chunk {
                        let path = child(entry.name)
                        group.addTask {
                            let stat = try? await host.rpc("workspaceFiles/stat", args: ["workspaceFileScopeId": session, "path": path])
                            return (entry.name, (stat?["version"] as? String).flatMap(HostPanelFormat.modified(fromVersion:)))
                        }
                    }
                    var found: [String: Date] = [:]
                    for await (name, date) in group { found[name] = date }
                    return found
                }
                try Task.checkCancellation()
                times.merge(dates) { _, new in new }
            }
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            let code = (error as? HostError)?.code
            missing = code == "workspace-file/not-found" && !path.isEmpty
            failure = code == "workspace-file/not-found" ? String(localized: "这个文件夹已经不在了") : code == "workspace-file/outside-workspace" ? String(localized: "不在这个文件夹里") : error.localizedDescription
        }
    }

    private func searchFiles() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        results = nil; searchFailure = nil
        guard !text.isEmpty else { return }
        do {
            try await Task.sleep(for: .milliseconds(250))
            let value = try await host.rpcValue("fileReferences/list", args: ["agentId": host.sessionID, "query": text])
            try Task.checkCancellation()
            results = (value as? [Object] ?? []).compactMap { item in
                guard let path = item["path"] as? String, !path.isEmpty else { return nil }
                return WorkspaceHit(path: path, directory: item["kind"] as? String == "directory")
            }
        } catch is CancellationError {
        } catch { if !Task.isCancelled { searchFailure = error.localizedDescription } }
    }
}

/// A file of the workspace browser: the shared preview page (`FilePreviewPage`).
struct WorkspaceFilePreview: View {
    let host: Harness
    let path: String

    var body: some View { FilePreviewPage(source: .workspace(host, path: path, scope: nil)) }

    static func symbol(for name: String) -> String { FileKind(name: name).symbol }

    /// A small CSV/TSV as rows of cells; nil when it is not a plain table.
    nonisolated static func table(_ text: String, separator: Character) -> [[String]]? {
        var rows: [[String]] = [], row: [String] = [], field = ""
        var quoted = false, index = text.startIndex
        while index < text.endIndex {
            let ch = text[index]
            index = text.index(after: index)
            if ch == "\"" && (quoted || field.isEmpty) {
                if quoted && index < text.endIndex && text[index] == "\"" { field.append(ch); index = text.index(after: index) }
                else { quoted.toggle() }
            } else if !quoted && ch == separator { row.append(field); field = "" }
            else if !quoted && ch.isNewline { row.append(field); rows.append(row); row = []; field = "" }
            else { field.append(ch) }
        }
        if !row.isEmpty || !field.isEmpty { row.append(field); rows.append(row) }
        guard let width = rows.first?.count, width > 1 else { return nil }
        return rows
    }
}
