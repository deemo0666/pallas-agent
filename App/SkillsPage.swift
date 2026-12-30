import SwiftUI

/// One `skills/list` row.
struct HostSkill: Identifiable, Hashable {
    let name: String
    let description: String
    let usage: String?
    let path: String?
    let manualOnly: Bool
    var id: String { name }

    init(_ metadata: Object) throws {
        guard let name = metadata["name"] as? String, !name.isEmpty,
              name.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let description = metadata["description"] as? String else { throw HostError(String(localized: "没能读取技能。请稍后重试。")) }
        self.name = name
        self.description = description
        usage = metadata["whenToUse"] as? String
        path = metadata["path"] as? String
        manualOnly = metadata["modelInvocable"] as? Bool == false
    }

    func workspacePath(in root: String) -> String? {
        guard let path, root.hasPrefix("/"), path.hasPrefix("/") else { return nil }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let relative = String(path.dropFirst(prefix.count))
        return relative.isEmpty || relative.split(separator: "/").contains("..") ? nil : relative
    }

    /// The whole SKILL.md: this phone's own files are the app's to read, another computer's only in the open folder.
    @MainActor func content(on host: Harness, workspace: String) async throws -> String? {
        if host.usesEmbeddedEngine {
            guard let path else { return nil }
            return try await Task.detached { try String(contentsOfFile: path, encoding: .utf8) }.value
        }
        guard let file = workspacePath(in: workspace) else { return nil }
        return try await host.rpc("workspaceFiles/read", args: ["workspaceFileScopeId": host.sessionID, "path": file, "range": ["offset": 1]])["text"] as? String
    }
}

/// 扩展 › 技能: the ones added here first, then those that came with Pallas or with a plugin.
struct SkillsPage: View {
    let host: Harness
    let chat: Conversation
    let backToChat: () -> Void
    @State private var skills: [HostSkill]?
    @State private var issue: String?
    @State private var adding = false

    /// Where skills are added: only this phone's engine has a folder the app can write to.
    private var root: URL? { host.localEngineHome?.appending(path: "skills", directoryHint: .isDirectory) }
    private func folder(_ skill: HostSkill) -> URL? { SkillInstall.installedFolder(forSkillPath: skill.path, root: root) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let skills {
                    let own = skills.filter { folder($0) != nil }, others = skills.filter { folder($0) == nil }
                    if own.isEmpty {
                        if root != nil {
                            HostEmptyState(symbol: "bolt", title: String(localized: "还没有添加技能"), action: (String(localized: "添加技能"), { adding = true }))
                        } else if others.isEmpty { HostEmptyState(symbol: "bolt", title: String(localized: "还没有技能")) }
                    } else { card(String(localized: "已添加"), own) }
                    if !others.isEmpty { card(own.isEmpty && root == nil ? nil : String(localized: "自带"), others) }
                } else if let issue {
                    OfflineMessage(symbol: "exclamationmark.triangle", title: String(localized: "没能读取技能。请稍后重试。"), detail: issue) { Task { await load() } }
                } else { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 36) }
            }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 28).frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .settingsPage(String(localized: "技能"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            if root != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { adding = true } label: { LineGlyph(name: "plus", size: 20) }
                        .accessibilityLabel("添加技能").accessibilityIdentifier("hostSkillInstall")
                }
            }
        }
        .sheet(isPresented: $adding) {
            if let root { SkillInstallSheet(root: root) { Task { await settle() } } }
        }
        .refreshable { await load() }
        .task {
            if let root { await Task.detached(priority: .userInitiated) { SkillInstall.repair(root) }.value }
            await load()
        }
    }

    private func card(_ title: String?, _ skills: [HostSkill]) -> some View {
        SettingsCard(title: title) {
            ForEach(Array(skills.enumerated()), id: \.element.id) { index, skill in
                if index > 0 { SettingsDivider(inset: 16) }
                NavigationLink {
                    SkillDetailPage(host: host, chat: chat, skill: skill, folder: folder(skill), backToChat: backToChat) { Task { await settle() } }
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: skill.name).foregroundStyle(ChatColors.ink)
                            Text(verbatim: skill.description).font(.caption).foregroundStyle(ChatColors.muted).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(ChatColors.muted.opacity(0.6))
                    }.padding(.horizontal, 16).padding(.vertical, 5).frame(minHeight: SettingsStyle.rowHeight).contentShape(Rectangle())
                }.buttonStyle(SettingsRowStyle()).accessibilityIdentifier("hostSkill-" + skill.name)
            }
        }
    }

    private func load() async {
        do {
            let data = try await host.call("skills/list", ["sessionId": host.sessionID])
            guard let items = data["skills"] as? [Object] ?? data["items"] as? [Object] else { throw HostError(String(localized: "没能读取技能。请稍后重试。")) }
            skills = try items.map(HostSkill.init); issue = nil
        } catch { if !Task.isCancelled { issue = HostError.explain(error) } }
    }

    /// The engine notices the folder change on its own; give its watcher a moment before asking.
    private func settle() async {
        for delay in [0.6, 1.5] {
            try? await Task.sleep(for: .seconds(delay))
            await load()
        }
    }
}

/// One skill: what it is for, what it says, using it and taking it away.
struct SkillDetailPage: View {
    let host: Harness
    let chat: Conversation
    let skill: HostSkill
    /// Its folder when it was added here; the others stay.
    let folder: URL?
    let backToChat: () -> Void
    let removed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var content: String?
    @State private var confirmingRemoval = false
    @State private var issue: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: skill.description)
                        if let usage = skill.usage { Text(verbatim: usage).foregroundStyle(ChatColors.muted) }
                        if skill.manualOnly { Text("仅手动调用").font(.footnote).foregroundStyle(ChatColors.muted) }
                    }.textSelection(.enabled).padding(16).frame(maxWidth: .infinity, alignment: .leading)
                }
                SettingsCard {
                    Button(action: use) { SettingsRowLabel(symbol: "text", title: String(localized: "在对话里用"), chevron: false).padding(.horizontal, 16) }
                        .buttonStyle(SettingsRowStyle()).accessibilityIdentifier("hostSkillUse")
                    SettingsDivider()
                    Button(action: useApart) { SettingsRowLabel(symbol: "plus", title: String(localized: "新对话里用"), chevron: false).padding(.horizontal, 16) }
                        .buttonStyle(SettingsRowStyle())
                }
                if let content {
                    SettingsCard(title: "SKILL.md") {
                        Text(verbatim: content).font(.footnote.monospaced()).textSelection(.enabled)
                            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if folder != nil {
                    SettingsCard {
                        Button { confirmingRemoval = true } label: {
                            SettingsRowLabel(symbol: "trash", title: String(localized: "删除技能"), danger: true, chevron: false).padding(.horizontal, 16)
                        }.buttonStyle(SettingsRowStyle()).accessibilityIdentifier("hostSkillRemove")
                    }
                }
                if let issue { Text(issue).font(.subheadline).foregroundStyle(.red).padding(.horizontal, 4) }
            }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 28).frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .settingsPage(skill.name)
        .navigationBarTitleDisplayMode(.large)
        .task { content = try? await skill.content(on: host, workspace: chat.workspace) }
        .confirmationDialog(String(localized: "删除技能「\(skill.name)」？"), isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                guard let folder else { return }
                do { try SkillInstall.remove(folder); removed(); dismiss() } catch { issue = error.localizedDescription }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func use() {
        guard chat.connection === host else { return }
        let command = "/" + skill.name + " "
        if chat.draft == "/" + skill.name { chat.draft = command }
        else if !chat.draft.hasPrefix(command) { chat.draft = command + chat.draft }
        backToChat()
    }

    private func useApart() {
        backToChat()
        Task { if chat.connection === host { await chat.openSession(nil, initialDraft: "/" + skill.name + " ") } }
    }
}
