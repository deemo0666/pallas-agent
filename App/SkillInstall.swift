// 本机技能安装：从链接（GitHub、任意 https 上的压缩包或 SKILL.md）、文件（压缩包、文件夹、SKILL.md）
// 或直接给的文字里找出技能，装进本机引擎的用户技能目录（Application Support/DSH/skills）。引擎自己盯着
// 这个目录，装好后所有工作区都能用，不用重启。
//
// 引擎只收开头写对了的 SKILL.md：名字全是小写字母、数字和短横线，有说明，YAML 没有错；别的它一声不吭地
// 跳过。网上的技能常常不是这样，所以装之前由 SkillCard 照引擎的规矩改好开头，正文不动。

import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum SkillInstall {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// One skill folder found in a download, still in the scratch folder.
    struct Found: Identifiable, Equatable {
        let card: SkillCard
        let folder: URL
        let installed: Bool
        var name: String { card.name }
        var description: String { card.description }
        var id: String { name }
    }

    /// A download unpacked into a scratch folder; remove it with `discard` when done.
    struct Staged: Equatable, Identifiable {
        let scratch: URL
        var id: URL { scratch }
        let found: [Found]
        let source: String

        func discard() { try? FileManager.default.removeItem(at: scratch) }
    }

    // MARK: Sources

    struct GitHubSource: Equatable {
        let owner: String
        let repo: String
        let ref: String?
        let path: String
    }

    /// `https://github.com/o/r`, `…/tree/<ref>/<path>`, `…/blob/<ref>/<path>/SKILL.md`, the same file's raw address (the
    /// files beside it belong to the skill), or `o/r[/path]`.
    static func gitHub(_ raw: String) -> GitHubSource? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://"] where text.lowercased().hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)) }
        if text.lowercased().hasPrefix("www.") { text = String(text.dropFirst(4)) }
        if text.lowercased().hasPrefix("raw.githubusercontent.com/") {
            var parts = text.split(separator: "/").dropFirst().map(String.init)
            guard parts.count >= 4, parts.last?.caseInsensitiveCompare("SKILL.md") == .orderedSame else { return nil }
            if parts[2] == "refs", parts.count >= 6 { parts.removeSubrange(2...3) }
            text = "github.com/" + ([parts[0], parts[1], "blob"] + parts[2...]).joined(separator: "/")
        }
        let explicit = text.lowercased().hasPrefix("github.com/")
        if explicit { text = String(text.dropFirst("github.com/".count)) }
        else if text.contains(".") && text.split(separator: "/").first?.contains(".") == true { return nil }
        text = String(text.split(separator: "#").first ?? "").split(separator: "?").first.map(String.init) ?? ""
        var parts = text.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let owner = parts.removeFirst()
        var repo = parts.removeFirst()
        if repo.hasSuffix(".git") { repo = String(repo.dropLast(4)) }
        guard !owner.isEmpty, !repo.isEmpty, owner.unicodeScalars.allSatisfy(allowed.contains), repo.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        var ref: String?
        if let kind = parts.first, ["tree", "blob"].contains(kind), parts.count >= 2 {
            ref = parts[1]
            parts.removeFirst(2)
        } else if explicit, !parts.isEmpty {
            return nil
        }
        if parts.last?.caseInsensitiveCompare("SKILL.md") == .orderedSame { parts.removeLast() }
        let decoded = parts.compactMap(\.removingPercentEncoding)
        guard decoded.count == parts.count, decoded.allSatisfy({ part in
            !part.isEmpty && part != "." && part != ".." && !part.contains("/") && !part.contains("\\") && !part.contains("\0")
        }) else { return nil }
        return GitHubSource(owner: owner, repo: repo, ref: ref, path: decoded.joined(separator: "/"))
    }

    /// What the person pasted or Pallas was given: a link, or the text of a SKILL.md itself.
    static func stage(_ raw: String, root: URL) async throws -> Staged {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains(where: \.isNewline) {
            if let source = gitHub(text) { return try await stage(gitHub: source, root: root) }
            if let url = URL(string: text.contains("://") ? text : "https://" + text), url.scheme?.lowercased() == "https", url.host()?.contains(".") == true {
                return try await stage(web: url, root: root)
            }
            throw Failure(message: String(localized: "没认出技能的链接。"))
        }
        return try stage(text: text, fallback: "", source: String(localized: "粘贴的内容"), root: root)
    }

    /// Any other address: an archive, a SKILL.md, or a page that names one GitHub repository.
    static func stage(web url: URL, root: URL) async throws -> Staged {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await BoundedHTTP.data(for: URLRequest(url: url, timeoutInterval: 60), limit: PluginArchive.maxArchive, followHTTPSRedirects: true)
        } catch BoundedTransferError.tooLarge {
            throw Failure(message: String(localized: "压缩包超过 64 MB。"))
        } catch {
            throw Failure(message: String(localized: "没能打开这个链接，请稍后重试。"))
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure(message: String(localized: "这个链接打不开了。检查后再试。")) }
        let label = (url.host() ?? "") + url.path(percentEncoded: false)
        if PluginArchive.format(of: data) != nil {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".archive")
            try data.write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            return try await Task.detached(priority: .userInitiated) { try stage(archive: file, source: label, root: root) }.value
        }
        guard data.count <= SkillCard.maxText, let text = String(data: data, encoding: .utf8) else { throw Failure(message: String(localized: "这里没有找到技能。换一个链接或文件试试。")) }
        let page = response.mimeType == "text/html" || text.range(of: #"^\s*<(!doctype|html|\?xml)"#, options: [.regularExpression, .caseInsensitive]) != nil
        guard page else { return try stage(text: text, fallback: url.deletingPathExtension().lastPathComponent, source: label, root: root) }
        guard let source = onlyRepository(in: text) else { throw Failure(message: String(localized: "这是一个网页，里面没有技能文件。换成技能自己的链接试试。")) }
        return try await stage(gitHub: source, root: root)
    }

    /// The one GitHub repository a page about a skill links to, at the folder it names; nil when it names none or several.
    nonisolated static func onlyRepository(in page: String) -> GitHubSource? {
        let links = Set(page.matches(of: /https:\/\/github\.com\/[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+(?:\/(?:tree|blob)\/[A-Za-z0-9_.\/-]+)?/).map { String($0.output) })
        let sources = links.compactMap { gitHub($0) }
        guard Set(sources.map { ($0.owner + "/" + $0.repo).lowercased() }).count == 1 else { return nil }
        return sources.max { $0.path.count < $1.path.count }
    }

    /// A SKILL.md by itself.
    nonisolated static func stage(text: String, fallback: String, source: String, root: URL) throws -> Staged {
        guard let card = SkillCard(text, fallback: fallback) else { throw Failure(message: String(localized: "这里没有找到技能。换一个链接或文件试试。")) }
        let scratch = try makeScratch()
        let folder = scratch.appendingPathComponent(card.name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try card.text.write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        return Staged(scratch: scratch, found: [Found(card: card, folder: folder, installed: names(in: root).contains(card.name))], source: source)
    }

    /// A picked or named file: an archive, a folder with skills in it, or a SKILL.md.
    nonisolated static func stage(file url: URL, root: URL) throws -> Staged {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        if isDirectory(url) {
            let scratch = try makeScratch(), copy = scratch.appendingPathComponent(url.lastPathComponent, isDirectory: true)
            do { try copyFolder(url, to: copy); return try list(copy, scratch: scratch, source: url.lastPathComponent, root: root) }
            catch { try? FileManager.default.removeItem(at: scratch); throw error }
        }
        if ["md", "markdown", "txt"].contains(url.pathExtension.lowercased()) {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= SkillCard.maxText, let text = try? String(contentsOf: url, encoding: .utf8) else { throw Failure(message: String(localized: "没能读取这个文件。")) }
            let own = url.deletingPathExtension().lastPathComponent
            return try stage(text: text, fallback: own.caseInsensitiveCompare("SKILL") == .orderedSame ? url.deletingLastPathComponent().lastPathComponent : own,
                             source: url.lastPathComponent, root: root)
        }
        return try stage(archive: url, source: url.lastPathComponent, root: root)
    }

    /// Downloads the repository snapshot and lists the skills under the link's folder.
    static func stage(gitHub source: GitHubSource, root: URL) async throws -> Staged {
        let ref = source.ref?.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "HEAD"
        guard let url = URL(string: "https://codeload.github.com/\(source.owner)/\(source.repo)/tar.gz/\(ref)") else {
            throw Failure(message: String(localized: "无法识别这个 GitHub 链接。"))
        }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await BoundedHTTP.data(for: URLRequest(url: url, timeoutInterval: 60),
                                                          limit: PluginArchive.maxArchive, followHTTPSRedirects: true)
        } catch BoundedTransferError.tooLarge {
            throw Failure(message: String(localized: "压缩包超过 64 MB。"))
        } catch {
            throw Failure(message: String(localized: "暂时连不上 GitHub，请稍后重试。"))
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw Failure(message: String(localized: "GitHub 上找不到这个地址。检查链接后再试。")) }
        guard status == 200 else { throw Failure(message: String(localized: "暂时连不上 GitHub，请稍后重试。")) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tgz")
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let name = source.owner + "/" + source.repo + (source.path.isEmpty ? "" : "/" + source.path)
        return try await Task.detached(priority: .userInitiated) {
            try stage(archive: file, subpath: source.path, source: name, root: root)
        }.value
    }

    /// Unpacks a ZIP / tgz / tar (a `.skill` file is a ZIP) and lists the skills in it.
    /// `subpath` is looked up below the archive's single top folder when there is one (GitHub's `repo-sha/`).
    nonisolated static func stage(archive: URL, subpath: String = "", source: String, root: URL) throws -> Staged {
        let fm = FileManager.default
        // `extract` makes the folder itself.
        let scratch = try makeScratch()
        try fm.removeItem(at: scratch)
        try PluginArchive.extract(archive, into: scratch, skipLinks: true)
        do {
            var base = scratch
            let tops = try visible(scratch)
            if !subpath.isEmpty, tops.count == 1, isDirectory(tops[0]), !fm.fileExists(atPath: scratch.appendingPathComponent(subpath).path) {
                base = tops[0]
            }
            if !subpath.isEmpty {
                base = base.appendingPathComponent(subpath, isDirectory: true).standardizedFileURL
                guard base.path.hasPrefix(scratch.standardizedFileURL.path + "/"), isDirectory(base) else {
                    throw Failure(message: String(localized: "这个链接里没有「\(subpath)」这个文件夹。"))
                }
            }
            return try list(base, scratch: scratch, source: source, root: root)
        } catch {
            try? fm.removeItem(at: scratch)
            throw error
        }
    }

    nonisolated private static func list(_ base: URL, scratch: URL, source: String, root: URL) throws -> Staged {
        let taken = names(in: root)
        var found: [Found] = []
        for folder in skillFolders(in: base) {
            // A repository's own top folder is `name-<commit>`: the source says the name better.
            let fallback = folder.standardizedFileURL == base.standardizedFileURL ? source.split(separator: "/").last.map(String.init) ?? "" : folder.lastPathComponent
            guard let file = skillFile(in: folder), let text = try? String(contentsOf: file, encoding: .utf8),
                  let card = SkillCard(text, fallback: fallback), !found.contains(where: { $0.name == card.name }) else { continue }
            found.append(Found(card: card, folder: folder, installed: taken.contains(card.name)))
        }
        guard !found.isEmpty else { throw Failure(message: String(localized: "这里没有找到技能。换一个链接或文件试试。")) }
        return Staged(scratch: scratch, found: found.sorted { $0.name < $1.name }, source: source)
    }

    /// Copies the chosen skills into the user skill root, each with a SKILL.md the engine takes, replacing a skill of the same name.
    nonisolated static func install(_ skills: [Found], in root: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for skill in skills {
            let target = folder(of: skill.name, in: root) ?? root.appendingPathComponent(skill.name, isDirectory: true)
            let incoming = root.appendingPathComponent(".install-" + UUID().uuidString, isDirectory: true)
            defer { try? fm.removeItem(at: incoming) }
            try fm.copyItem(at: skill.folder, to: incoming)
            try write(skill.card, in: incoming)
            if fm.fileExists(atPath: target.path) {
                _ = try fm.replaceItemAt(target, withItemAt: incoming)
            } else {
                try fm.moveItem(at: incoming, to: target)
            }
        }
        Task { @MainActor in FeatureUse.note("skill_added") }
    }

    /// The names of the skills in [root], as the engine knows them.
    nonisolated static func names(in root: URL) -> [String] { installed(in: root).map(\.card.name).sorted() }

    nonisolated static func folder(of name: String, in root: URL) -> URL? { installed(in: root).first { $0.card.name == name }?.folder }

    /// Skills put here before 2026-12-28 kept the opening they came with, and the engine passed over many without a word.
    nonisolated static func repair(_ root: URL) {
        for (folder, card) in installed(in: root) where card.changed { try? write(card, in: folder) }
    }

    nonisolated private static func installed(in root: URL) -> [(folder: URL, card: SkillCard)] {
        ((try? visible(root)) ?? []).filter(isDirectory).compactMap { folder in
            guard let file = skillFile(in: folder), let text = try? String(contentsOf: file, encoding: .utf8),
                  let card = SkillCard(text, fallback: folder.lastPathComponent) else { return nil }
            return (folder, card)
        }
    }

    nonisolated private static func write(_ card: SkillCard, in folder: URL) throws {
        let right = folder.appendingPathComponent("SKILL.md")
        if let file = skillFile(in: folder), file.lastPathComponent != "SKILL.md" { try FileManager.default.removeItem(at: file) }
        else if !card.changed { return }
        try card.text.write(to: right, atomically: true, encoding: .utf8)
    }

    /// The installed folder a skill's reported path (`…/skills/<name>/SKILL.md`) belongs to, if it is ours.
    static func installedFolder(forSkillPath path: String?, root: URL?) -> URL? {
        guard let path, let root else { return nil }
        func plain(_ value: String) -> String { value.hasPrefix("/private/") ? String(value.dropFirst("/private".count)) : value }
        let prefix = plain(root.path).hasSuffix("/") ? plain(root.path) : plain(root.path) + "/"
        let reported = plain(path)
        guard reported.hasPrefix(prefix) else { return nil }
        guard let first = reported.dropFirst(prefix.count).split(separator: "/").first, first != "..", !first.hasPrefix(".") else { return nil }
        return root.appendingPathComponent(String(first), isDirectory: true)
    }

    static func remove(_ folder: URL) throws {
        try FileManager.default.removeItem(at: folder)
    }

    // MARK: Helpers

    /// Folders holding SKILL.md: `base` itself, or each one below it, not looking inside a skill. Repositories also keep them
    /// in `.claude/skills` and the like.
    nonisolated static func skillFolders(in base: URL) -> [URL] {
        if skillFile(in: base) != nil { return [base] }
        var result: [URL] = []
        var queue = [(base, 0)]
        while !queue.isEmpty {
            let (folder, depth) = queue.removeFirst()
            let children = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            for child in children.sorted(by: { $0.path > $1.path }) where isDirectory(child) && ![".git", "__MACOSX", "node_modules"].contains(child.lastPathComponent) {
                if skillFile(in: child) != nil { result.append(child) }
                else if depth < 4 { queue.append((child, depth + 1)) }
            }
        }
        return result
    }

    /// The folder's SKILL.md, however its name is written; the engine wants the capitals.
    nonisolated private static func skillFile(in folder: URL) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        guard let name = names.first(where: { $0 == "SKILL.md" }) ?? names.first(where: { $0.caseInsensitiveCompare("SKILL.md") == .orderedSame }) else { return nil }
        return folder.appendingPathComponent(name)
    }

    nonisolated private static func makeScratch() throws -> URL {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("DSHSkillUnpack", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        return scratch
    }

    /// A folder as an archive would bring it: no links, and no more than one may unpack to.
    nonisolated private static func copyFolder(_ from: URL, to copy: URL) throws {
        let fm = FileManager.default, keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        try fm.createDirectory(at: copy, withIntermediateDirectories: true)
        var folders = [(from, copy)], entries = 0, bytes = 0
        while let (source, target) = folders.popLast() {
            for child in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: keys) {
                let values = try child.resourceValues(forKeys: Set(keys)), place = target.appendingPathComponent(child.lastPathComponent)
                if values.isSymbolicLink == true || [".git", "node_modules"].contains(child.lastPathComponent) { continue }
                entries += 1; bytes += values.fileSize ?? 0
                guard entries <= PluginArchive.maxEntries, bytes <= PluginArchive.maxUnpacked else { throw Failure(message: String(localized: "这个文件夹太大了。")) }
                if values.isDirectory == true { try fm.createDirectory(at: place, withIntermediateDirectories: true); folders.append((child, place)) }
                else if values.isRegularFile == true { try fm.copyItem(at: child, to: place) }
            }
        }
    }

    nonisolated private static func visible(_ folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { !$0.lastPathComponent.hasPrefix(".") && $0.lastPathComponent != "__MACOSX" }
    }

    nonisolated private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
}

/// A SKILL.md with an opening the engine takes (`dsh-skill-filesystem`): what it says of itself, and the text to install.
struct SkillCard: Equatable {
    static let maxText = 1024 * 1024
    let name: String
    let description: String
    let text: String
    /// The opening had to be written anew.
    let changed: Bool

    /// Nil for a text that says nothing. [fallback]: the name of its folder or file, for one without a name of its own.
    init?(_ raw: String, fallback: String) {
        let lines = raw.replacingOccurrences(of: "\u{FEFF}", with: "").replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var opening: [String] = [], body = lines[...]
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { ["---", "..."].contains($0.trimmingCharacters(in: .whitespaces)) }) {
            opening = Array(lines[1..<end]); body = lines[(end + 1)...]
        }
        let said = Self.values(opening)
        let words = body.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let heading = words.first { $0.hasPrefix("#") }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) }
        let first = words.first { !$0.hasPrefix("#") && !$0.hasPrefix("```") && !$0.hasPrefix("<") }.map { String($0.prefix(300)) }
        guard let description = said["description"] ?? first ?? heading, !description.isEmpty else { return nil }
        let given = said["name"]
        name = [given, fallback, heading].lazy.compactMap { $0 }.map(Self.slug).first { !$0.isEmpty } ?? "skill"
        self.description = description
        let fits = given == name && said["description"] != nil && lines.first == "---" && Self.readsAsYAML(opening)
        guard !fits else { text = raw; changed = false; return }
        var head = ["name: " + Self.quoted(name), "description: " + Self.quoted(description)]
        for key in ["whenToUse", "license"] { if let value = said[key] { head.append(key + ": " + Self.quoted(value)) } }
        for (key, flipped) in [("disable-model-invocation", ["disableModelInvocation"]), ("user-invocable", ["userInvocable"])] {
            if let value = ([key] + flipped).lazy.compactMap({ said[$0]?.lowercased() }).first {
                head.append(key + ": " + (["true", "yes", "on", "1"].contains(value) ? "true" : "false"))
            }
        }
        text = (["---"] + head + ["---"] + body).joined(separator: "\n")
        changed = true
    }

    /// The engine's `SKILL_NAME`: lower-case Latin letters and digits, joined by single hyphens. Other scripts are spelled out.
    static func slug(_ name: String) -> String {
        let latin = name.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? name
        let marks = latin.lowercased().unicodeScalars.map { ("a"..."z").contains($0) || ("0"..."9").contains($0) ? Character($0) : "-" }
        return String(String(marks).split(separator: "-").joined(separator: "-").prefix(64)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    private static func quoted(_ value: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }

    /// The opening's own lines, `key: value`, with what is folded or goes on in the lines below in one.
    private static func values(_ opening: [String]) -> [String: String] {
        var result: [String: String] = [:], key: String?, parts: [String] = []
        func close() {
            guard let name = key else { return }
            var value = parts.filter { !$0.isEmpty }.joined(separator: " ")
            if value.count >= 2, let mark = value.first, "\"'".contains(mark), value.last == mark {
                value = String(value.dropFirst().dropLast())
                value = mark == "'" ? value.replacingOccurrences(of: "''", with: "'") : value.replacingOccurrences(of: "\\\"", with: "\"")
            }
            if !value.isEmpty, result[name] == nil { result[name] = value }
        }
        for line in opening {
            if let start = line.firstMatch(of: /^([A-Za-z][A-Za-z0-9_-]*):(?:\s+(.*))?$/) {
                close()
                key = String(start.1)
                let value = (start.2.map(String.init) ?? "").trimmingCharacters(in: .whitespaces)
                parts = value.wholeMatch(of: /[>|][+-]?[0-9]?/) == nil ? [value] : []
            } else if line.first?.isWhitespace == true { parts.append(line.trimmingCharacters(in: .whitespaces)) }
        }
        close()
        return result
    }

    /// Only shapes that are surely YAML and that the engine takes; anything else is written anew.
    private static func readsAsYAML(_ opening: [String]) -> Bool {
        var keys: Set<String> = [], block = false
        for line in opening {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if line.hasPrefix("\t") { return false }
            if line.first?.isWhitespace == true, block { continue }
            guard let start = line.firstMatch(of: /^(\s*)(?:- )?([A-Za-z][A-Za-z0-9_-]*):(?:\s+(.*))?$/) else {
                guard line.first?.isWhitespace == true, trimmed.hasPrefix("- "), plain(String(trimmed.dropFirst(2))) else { return false }
                continue
            }
            let key = String(start.2), value = (start.3.map(String.init) ?? "").trimmingCharacters(in: .whitespaces)
            if start.1.isEmpty {
                guard keys.insert(key).inserted, !["disableModelInvocation", "modelInvocable", "userInvocable"].contains(key) else { return false }
                if ["disable-model-invocation", "user-invocable"].contains(key), !["true", "false"].contains(value) { return false }
                block = value.wholeMatch(of: /[>|][+-]?/) != nil
                if block { continue }
            }
            guard value.isEmpty || plain(value) else { return false }
            // Bare, these are a number or a truth to YAML, and the engine wants words.
            if start.1.isEmpty, ["name", "description"].contains(key), Double(value) != nil || ["true", "false", "null", "~"].contains(value.lowercased()) { return false }
        }
        return true
    }

    private static func plain(_ value: String) -> Bool {
        guard let first = value.first else { return true }
        if first == "\"" { return value.wholeMatch(of: /"(?:[^"\\]|\\["\\\/nt])*"/) != nil }
        if first == "'" { return value.wholeMatch(of: /'(?:[^']|\'\')*'/) != nil }
        return !"&*!|>%@`#,[]{}?-:".contains(first) && !value.contains(": ") && !value.contains(" #") && !value.hasSuffix(":")
    }
}

/// 「安装技能」：链接、粘贴的内容或文件 → 勾选 → 装进本机。
struct SkillInstallSheet: View {
    let root: URL
    /// Skills 添加插件 already found in a link or file: the sheet opens on picking them.
    var initial: SkillInstall.Staged? = nil
    let installed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var picking = false
    @State private var working = false
    @State private var staged: SkillInstall.Staged?
    @State private var chosen: Set<String> = []
    @State private var issue: String?

    private static let fileTypes: [UTType] = [.folder, .zip, .gzip, .plainText, UTType(filenameExtension: "md"), UTType(filenameExtension: "tgz"),
                                              UTType(filenameExtension: "tar"), UTType(filenameExtension: "skill"), .data].compactMap { $0 }

    var body: some View {
        NavigationStack {
            SettingsForm {
                if let staged {
                    Section(staged.source) {
                        ForEach(staged.found) { skill in
                            Button { toggle(skill.name) } label: {
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(verbatim: "/" + skill.name).font(.headline)
                                        Text(skill.description).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                                        if skill.installed { Text("已安装，会被替换").font(.caption).foregroundStyle(.orange) }
                                    }
                                    Spacer()
                                    Image(systemName: chosen.contains(skill.name) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(chosen.contains(skill.name) ? Color.accentColor : .secondary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("skillInstallPick-" + skill.name)
                        }
                    }
                    Section {
                        if working { ProgressView() }
                        else {
                            Button(String(localized: "安装 \(chosen.count) 个技能")) { install(staged) }
                                .disabled(chosen.isEmpty).accessibilityIdentifier("skillInstallConfirm")
                            Button("换一个来源") { reset() }
                        }
                    }
                } else {
                    Section {
                        TextField("链接或 SKILL.md 的内容", text: $link, axis: .vertical).lineLimit(1...8)
                            .noAutomaticCapitalization().autocorrectionDisabled()
                            .accessibilityIdentifier("skillInstallLink")
                        Button("查找技能", action: lookUp)
                            .disabled(working || link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).accessibilityIdentifier("skillInstallLookUp")
                        if PlatformPasteboard.hasText {
                            Button("从剪贴板读取") { if let value = PlatformPasteboard.text { link = value; lookUp() } }.disabled(working)
                        }
                    }
                    Section {
                        Button { picking = true } label: { Label("选择文件或文件夹", systemImage: "doc") }.disabled(working).accessibilityIdentifier("skillInstallFile")
                    }
                    if working { Section { ProgressView() } }
                }
                if let issue { Section { Text(issue).foregroundStyle(.red).accessibilityIdentifier("skillInstallIssue") } }
            }
            .navigationTitle("添加技能").inlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(working) } }
            .fileImporter(isPresented: $picking, allowedContentTypes: Self.fileTypes) { picked in
                switch picked {
                case .success(let url): unpack(url)
                case .failure(let error): if (error as NSError).code != NSUserCancelledError { issue = String(localized: "没能读取这个文件。") }
                }
            }
        }
        .desktopSheet(width: 520, height: 400)
        .interactiveDismissDisabled(working)
        .onDisappear { staged?.discard() }
        .onAppear { if let initial, staged == nil { show(initial) } }
    }

    private func toggle(_ name: String) {
        if chosen.contains(name) { chosen.remove(name) } else { chosen.insert(name) }
    }

    private func reset() {
        staged?.discard(); staged = nil; chosen = []; issue = nil
    }

    private func show(_ result: SkillInstall.Staged) {
        staged = result
        // A link to one skill, or a file holding one: chosen already. A whole collection: the person picks.
        chosen = result.found.count == 1 ? [result.found[0].name] : []
    }

    private func lookUp() {
        guard !working else { return }
        working = true; issue = nil
        Task {
            defer { working = false }
            do { show(try await SkillInstall.stage(link, root: root)) }
            catch { issue = error.localizedDescription }
        }
    }

    private func unpack(_ url: URL) {
        working = true; issue = nil
        Task {
            defer { working = false }
            do {
                show(try await Task.detached(priority: .userInitiated) {
                    try SkillInstall.stage(file: url, root: root)
                }.value)
            } catch { issue = error.localizedDescription }
        }
    }

    private func install(_ staged: SkillInstall.Staged) {
        let picked = staged.found.filter { chosen.contains($0.name) }
        working = true; issue = nil
        Task {
            defer { working = false }
            do {
                try await Task.detached(priority: .userInitiated) { try SkillInstall.install(picked, in: root) }.value
                installed()
                dismiss()
            } catch { issue = error.localizedDescription }
        }
    }
}
