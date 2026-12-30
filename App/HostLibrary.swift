import CoreImage
import SwiftUI
import UniformTypeIdentifiers
import AVFoundation
import PhotosUI
import VisionKit

/// The camera, reading QR codes while [on]; a code read stops it until it is on again.
private struct PairScanner: UIViewControllerRepresentable {
    let on: Bool
    let receive: (String) -> Void
    final class Delegate: NSObject, DataScannerViewControllerDelegate {
        var receive: (String) -> Void
        init(_ receive: @escaping (String) -> Void) { self.receive = receive }
        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let item) in addedItems {
                if let value = item.payloadStringValue { receive(value); break }
            }
        }
    }
    func makeCoordinator() -> Delegate { Delegate(receive) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isGuidanceEnabled: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }
    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.receive = receive
        if on { try? scanner.startScanning() } else { scanner.stopScanning() }
    }
}

/// What the chat is talking to now, for the card at the top of 我的设备 / SSH 主机 (nil while on this phone).
struct ActiveRemoteHost {
    let name: String
    /// SSH: the host's address, for 「已连接 · SSH …」. A paired Mac's status leaves it out.
    var address: String?
    /// The computer is a paired Mac, not a manual SSH host.
    var paired = false
    var connected = true
    /// Overrides the status line (连接中…, a failure).
    var status: String?
    /// The saved manual SSH host (`HostProfile.id`).
    var profileID: UUID?
    /// The paired Mac's device id.
    var peerID: String?

    var statusLine: String {
        if let status { return status }
        guard connected else { return String(localized: "未连接") }
        guard !paired, peerID == nil, let address, !address.isEmpty else { return String(localized: "已连接") }
        return String(localized: "已连接 · SSH ") + address
    }
}

/// 「信任这台主机？」: trust on first use, with the fingerprint to compare.
@MainActor
final class HostKeyPrompt: Identifiable {
    let id = UUID()
    let name: String
    let address: String
    let key: SSHHostKey
    let remember: Bool
    let previous: String
    var action: String { !remember ? String(localized: "仅本次测试") : previous.isEmpty ? String(localized: "信任并记住") : String(localized: "更新并记住指纹") }
    private var completion: ((Bool) -> Void)?

    init(name: String, address: String, key: SSHHostKey, remember: Bool = true, previous: String = "", decide: @escaping (Bool) -> Void) {
        self.name = name
        self.address = address
        self.remember = remember
        self.previous = previous
        self.key = key
        self.completion = decide
    }

    func decide(_ trusted: Bool) {
        let pending = completion
        completion = nil
        pending?(trusted)
    }

    /// Manual actions probe before sending credentials. The authenticated second
    /// connection still checks the exact accepted key, even if the host changes meanwhile.
    static func verify(_ profile: HostProfile, remember: Bool, stored: Binding<Data>,
                       prompt: Binding<HostKeyPrompt?>) async throws -> HostProfile? {
        guard profile.kind == .ssh else { return profile }
        let key = try await SSHTunnel.hostKey(profile)
        try Task.checkCancellation()
        if remember && key.fingerprint == profile.fingerprint { return profile }
        let trusted = await withCheckedContinuation { done in
            prompt.wrappedValue = HostKeyPrompt(name: profile.name.isEmpty ? profile.address : profile.name,
                address: "\(profile.address):\(profile.port)", key: key, remember: remember, previous: profile.fingerprint == key.fingerprint ? "" : profile.fingerprint) {
                done.resume(returning: $0)
            }
        }
        guard trusted else { return nil }
        if remember { stored.wrappedValue = try HostVault.remember(key, for: profile, in: stored.wrappedValue) }
        var target = profile
        target.fingerprint = key.fingerprint
        target.hostKeyType = key.type
        return target
    }

    var message: String {
        let identity = String(localized: "「\(name)」（\(address)）")
        let comparison = previous.isEmpty ? String(localized: "请核对主机指纹") : String(localized: "主机指纹已变化，连接已暂停。请在电脑上核实后再继续。\n\n已信任：\(previous)\n当前")
        let effect = remember ? String(localized: "确认后立即记住此指纹。") : String(localized: "仅用于本次测试；保存主机后才会记住此指纹。")
        return "\(identity)\n\n\(comparison)\n\(key.type)  \(key.fingerprint)\n\n\(effect)"
    }
}

extension View {
    func hostKeyPrompt(_ prompt: Binding<HostKeyPrompt?>) -> some View {
        sheet(item: prompt) { request in
            VStack(alignment: .leading, spacing: 16) {
                Text(request.previous.isEmpty ? "信任这台主机？" : "主机指纹已变化").font(.headline)
                ScrollView { Text(request.message).frame(maxWidth: .infinity, alignment: .leading) }
                HStack {
                    Button("取消", role: .cancel) { request.decide(false); prompt.wrappedValue = nil }
                    Spacer()
                    Button(request.action) { request.decide(true); prompt.wrappedValue = nil }
                        .prominentButton()
                }
            }
            .padding()
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .desktopSheet(width: 520, height: 285)
            .onDisappear { request.decide(false) }
        }
    }
}

@MainActor
enum HostVault {
    static func remember(_ key: SSHHostKey, for target: HostProfile, in stored: Data) throws -> Data {
        var hosts = try JSONDecoder().decode([HostProfile].self, from: stored)
        guard let index = hosts.firstIndex(where: { $0.id == target.id && $0.kind == .ssh &&
            $0.address == target.address && $0.port == target.port && $0.fingerprint == target.fingerprint }) else {
            throw HostError(String(localized: "主机记录已变化，请重新打开后再确认指纹。"), code: "ssh/trust-record-changed")
        }
        hosts[index].fingerprint = key.fingerprint
        hosts[index].hostKeyType = key.type
        return try JSONEncoder().encode(hosts)
    }

    static func secrets(_ id: UUID) throws -> (secret: String, passphrase: String, token: String) {
        (try Vault.read(id.uuidString), try Vault.read(id.uuidString + "/pass"), try Vault.read(id.uuidString + "/token"))
    }

    static func save(_ profile: HostProfile, secret: String, passphrase: String, token: String, into stored: inout Data) throws {
        var hosts = try profiles(in: stored)
        if let index = hosts.firstIndex(where: { $0.id == profile.id }) { hosts[index] = profile }
        else { hosts.append(profile) }
        let next = try JSONEncoder().encode(hosts)
        try writeSecrets(profile.id, secret: secret, passphrase: passphrase, token: token)
        stored = next
    }

    static func forget(_ profile: HostProfile, from stored: inout Data) throws {
        let next = try JSONEncoder().encode(profiles(in: stored).filter { $0.id != profile.id })
        try writeSecrets(profile.id, secret: "", passphrase: "", token: "")
        stored = next
        HostReadHistory.forget(profile.id.uuidString)
    }

    private static func profiles(in data: Data) throws -> [HostProfile] {
        data.isEmpty ? [] : try JSONDecoder().decode([HostProfile].self, from: data)
    }

    private static func writeSecrets(_ id: UUID, secret: String, passphrase: String, token: String) throws {
        let old = try secrets(id)
        let items = [("", secret, old.secret), ("/pass", passphrase, old.passphrase), ("/token", token, old.token)]
        var written: [(suffix: String, previous: String)] = []
        do {
            for (suffix, value, previous) in items where value != previous {
                try Vault.save(value, account: id.uuidString + suffix)
                written.append((suffix, previous))
            }
        } catch {
            for (suffix, previous) in written.reversed() { try? Vault.save(previous, account: id.uuidString + suffix) }
            throw error
        }
    }
}

/// 我的设备: on iOS full builds shows the unified devices list (Mac, iPhone, iPad) and scanner;
/// on OpenCore shows SSH 主机.
struct HostLibrary: View {
    let connected: (HostProfile, SSHTunnel) -> Void
    let active: ActiveRemoteHost?
    let switchToPhone: (() -> Void)?
    /// 由外壳推入：已经在根导航栈里，用系统的返回。
    let pushed: Bool
    let scanned: (ScannedCode) -> Void
    let forgotten: (HostProfile) -> Void

    init(connected: @escaping (HostProfile, SSHTunnel) -> Void,
         active: ActiveRemoteHost? = nil, switchToPhone: (() -> Void)? = nil, pushed: Bool = false,
         scanned: @escaping (ScannedCode) -> Void = { _ in }, forgotten: @escaping (HostProfile) -> Void = { _ in }) {
        self.connected = connected; self.active = active; self.switchToPhone = switchToPhone
        self.pushed = pushed; self.scanned = scanned; self.forgotten = forgotten
    }

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SSHHostsPage(connected: connected, active: active, switchToPhone: switchToPhone,
                     pushed: pushed, forgotten: forgotten)
    }

}

// MARK: - 手动 SSH 主机（设置 › 通用 › SSH 主机）

struct SSHHostsPage: View {
    let connected: (HostProfile, SSHTunnel) -> Void
    let active: ActiveRemoteHost?
    let switchToPhone: (() -> Void)?
    let pushed: Bool
    let forgotten: (HostProfile) -> Void

    init(connected: @escaping (HostProfile, SSHTunnel) -> Void,
         active: ActiveRemoteHost? = nil, switchToPhone: (() -> Void)? = nil, pushed: Bool = true,
         forgotten: @escaping (HostProfile) -> Void = { _ in }) {
        self.connected = connected; self.active = active; self.switchToPhone = switchToPhone
        self.pushed = pushed; self.forgotten = forgotten
    }

    @Environment(\.dismiss) private var dismiss
    @AppStorage("hostProfiles") private var stored = Data()
    @AppStorage("restoreHost") private var restoreHost = true
    @State private var editing: HostProfile?
    @State private var connecting: UUID?
    @State private var connectionTask: Task<Void, Never>?
    @State private var connectionError: HostError?
    @State private var issue: String?
    @State private var prompt: HostKeyPrompt?
    @State private var launchPrompt: SSHLaunchPrompt?

    private var sshHosts: [HostProfile] { HostProfileCache.decode(stored).filter { $0.kind == .ssh } }

    var body: some View {
        if pushed { page } else { NavigationStack { page } }
    }

    private var page: some View {
        List {
            if let active, active.profileID != nil { activeCard(active) }
            if let issue { Text(issue).font(.footnote).foregroundStyle(DrawerPalette.danger).listRowBackground(ChatColors.chip) }
            Section {
                ForEach(sshHosts) { profile in
                    HStack(spacing: 12) {
                        Button { use(profile) } label: { hostRow(profile) }.buttonStyle(.plain)
                        Button { editing = profile } label: { Image(systemName: "gearshape").foregroundStyle(ChatColors.muted) }
                            .buttonStyle(.borderless).accessibilityLabel("编辑")
                    }
                }
                Button { editing = HostProfile() } label: {
                    settingsRow("plus", String(localized: "添加 SSH 主机"))
                }.accessibilityIdentifier("addSSHHost")
            }.listRowBackground(ChatColors.chip)
            if !sshHosts.isEmpty {
                Section {
                    Toggle("启动时连接上次使用的设备", isOn: $restoreHost)
                }.listRowBackground(ChatColors.chip)
            }
        }
        .foregroundStyle(ChatColors.ink)
        .scrollContentBackground(.hidden).background(ChatColors.page.ignoresSafeArea())
        .disabled(connecting != nil)
        .overlay {
            if connecting != nil {
                VStack(spacing: 16) {
                    ProgressView().controlSize(.large)
                    Button("取消", role: .cancel) { cancelConnection() }
                }.padding().background(ChatColors.chip, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .navigationTitle("SSH 主机")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            if !pushed {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { cancelConnection(); dismiss() } }
            }
        }
        .navigationDestination(item: $editing) { profile in
            SSHHostForm(profile: profile) { saved, isNew in
                editing = nil
                if isNew && active == nil, let saved { use(saved) }
                if saved == nil { forgotten(profile) }
            }
        }
        .hostKeyPrompt($prompt)
        .sshLaunchPrompt($launchPrompt)
        .remoteConnectionAlert($connectionError)
        .onDisappear { cancelConnection() }
        .desktopSheet(width: 660, height: 480)
    }

    private func activeCard(_ active: ActiveRemoteHost) -> some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "terminal")
                    .foregroundStyle(ChatColors.adaptive(0x337e72, 0x92cbb8))
                    .frame(width: 40, height: 40).background(Color.teal.opacity(0.18), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text("对话正在「\(active.name)」上").font(.headline).lineLimit(1)
                    HStack(spacing: 6) {
                        Circle().fill(active.connected ? Color(red: 0.48, green: 0.76, blue: 0.64) : ChatColors.muted).frame(width: 7, height: 7)
                        Text(active.statusLine).font(.caption).foregroundStyle(ChatColors.muted).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if let switchToPhone {
                    Button("切回本机") { switchToPhone(); dismiss() }.buttonStyle(.borderless).font(.subheadline.weight(.medium))
                        .accessibilityIdentifier("switchToPhone")
                }
            }.padding(.vertical, 6).accessibilityElement(children: .contain)
        }.listRowBackground(ChatColors.chip)
    }

    private func settingsRow(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16, weight: .medium)).foregroundStyle(.tint).frame(width: 28)
            Text(title).foregroundStyle(ChatColors.ink)
            Spacer(minLength: 0)
        }.contentShape(Rectangle())
    }

    private func hostRow(_ profile: HostProfile) -> some View {
        let current = active?.profileID == profile.id
        return HStack(spacing: 12) {
            Image(systemName: "terminal").foregroundStyle(ChatColors.muted).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: profile.name.isEmpty ? profile.address : profile.name).foregroundStyle(ChatColors.ink).lineLimit(1)
                Text(verbatim: profile.address).font(.caption).foregroundStyle(ChatColors.muted).lineLimit(1)
            }
            Spacer(minLength: 4)
            if current, let active {
                HStack(spacing: 5) {
                    Circle().fill(active.connected ? Color(red: 0.48, green: 0.76, blue: 0.64) : ChatColors.muted).frame(width: 7, height: 7)
                    Text(active.connected ? "对话在这里" : "未连接").font(.caption)
                }.foregroundStyle(ChatColors.muted)
            }
        }.contentShape(Rectangle()).accessibilityElement(children: .combine).accessibilityAddTraits(current ? .isSelected : [])
    }

    private func use(_ profile: HostProfile) {
        if active?.profileID == profile.id, active?.connected == true { dismiss(); return }
        guard connecting == nil else { return }
        connecting = profile.id; issue = nil
        connectionTask = Task {
            defer { if !Task.isCancelled { connecting = nil; connectionTask = nil } }
            do {
                guard let target = try await HostKeyPrompt.verify(profile, remember: true, stored: $stored, prompt: $prompt) else { return }
                try Task.checkCancellation()
                let secrets = try HostVault.secrets(target.id)
                let tunnel = try await SSHTunnel.open(target, secret: secrets.secret, passphrase: secrets.passphrase, token: secrets.token,
                                                      ask: SSHLaunchPrompt.asker($launchPrompt))
                guard !Task.isCancelled else { await tunnel.close(); return }
                connected(target, tunnel)
                dismiss()
            } catch { if !Task.isCancelled { connectionError = SSHFailure.explain(error, at: .connect) } }
        }
    }

    private func cancelConnection() {
        connectionTask?.cancel()
        connectionTask = nil
        connecting = nil
        prompt?.decide(false)
        prompt = nil
        launchPrompt?.decide(false)
        launchPrompt = nil
    }
}

// MARK: - 添加 SSH 主机 / 编辑主机

/// One SSH host: 基本信息, 登录方式 (密码 | 私钥), DSH (the running `dsh web`'s
/// port and launch token), 主机指纹 (confirmed on first connect), 删除这台主机,
/// then 测试连接 and 保存.
struct SSHHostForm: View {
    let isNew: Bool
    /// The saved profile (and whether it is new), or nil after 删除这台主机.
    let finished: (HostProfile?, Bool) -> Void

    @AppStorage("hostProfiles") private var stored = Data()
    @State private var config: HostProfile
    @State private var portText: String
    @State private var usesKey = false
    @State private var password = ""
    @State private var privateKey = ""
    @State private var passphrase = ""
    @State private var token = ""
    @State private var harnessPortText: String
    @State private var startsDSH: Bool
    @State private var launchCommand: String
    @State private var workingDirectory: String
    @State private var launchPrompt: SSHLaunchPrompt?
    @State private var reveal = false
    @State private var keyFor: String
    @State private var errors: [Field: String] = [:]
    @State private var formError: String?
    @State private var note: String?
    @State private var testing = false
    @State private var testTask: Task<Void, Never>?
    @State private var testError: HostError?
    @State private var result: (ok: Bool, text: String)?
    @State private var saving = false
    @State private var importing = false
    private struct FormValues: Equatable {
        let profile: HostProfile
        let fields: [String]
        let usesKey: Bool
        let startsDSH: Bool
    }
    @State private var original: FormValues?
    private var values: FormValues {
        FormValues(profile: config, fields: [portText, harnessPortText, password, privateKey, passphrase, token, launchCommand, workingDirectory],
                   usesKey: usesKey, startsDSH: startsDSH)
    }
    private var savedProfile: HostProfile? {
        (try? JSONDecoder().decode([HostProfile].self, from: stored))?.first { $0.id == config.id }
    }
    private func matchesSaved(_ target: HostProfile) -> Bool {
        guard let saved = savedProfile else { return false }
        return saved.address == target.address && saved.port == target.port
    }
    @State private var removing = false
    @State private var prompt: HostKeyPrompt?

    private enum Field { case host, user, port, password, key }

    init(profile: HostProfile, finished: @escaping (HostProfile?, Bool) -> Void) {
        self.finished = finished
        isNew = profile.address.isEmpty
        _config = State(initialValue: profile)
        _portText = State(initialValue: String(profile.port))
        _harnessPortText = State(initialValue: String(profile.harnessPort))
        _startsDSH = State(initialValue: profile.launchCommand != nil)
        _launchCommand = State(initialValue: profile.launchCommand ?? SSHLaunch.defaultCommand)
        _workingDirectory = State(initialValue: profile.workingDirectory ?? "")
        _keyFor = State(initialValue: profile.fingerprint.isEmpty ? "" : profile.address + ":" + String(profile.port))
    }

    private var address: String { config.address.trimmingCharacters(in: .whitespacesAndNewlines) + ":" + portText.trimmingCharacters(in: .whitespaces) }
    private var displayedTrust: HostProfile? {
        if let saved = savedProfile, !saved.fingerprint.isEmpty,
           saved.address + ":" + String(saved.port) == address { return saved }
        return !config.fingerprint.isEmpty && keyFor == address ? config : nil
    }

    var body: some View {
        SettingsForm {
            Section("基本信息") {
                LabeledContent("名称") { TextField("比如：电脑、家里的 Mac", text: $config.name).multilineTextAlignment(.trailing) }
                field(.host) {
                    LabeledContent("主机") {
                        TextField("192.168.1.20 或 example.com", text: $config.address).urlKeyboard().font(.body.monospaced())
                            .multilineTextAlignment(.trailing)
                    }
                }
                field(.user) {
                    LabeledContent("用户名") { TextField("me", text: $config.username).font(.body.monospaced()).multilineTextAlignment(.trailing) }
                }
                field(.port) {
                    LabeledContent("端口") { TextField("22", text: $portText).numericKeyboard().font(.body.monospaced()).multilineTextAlignment(.trailing) }
                }
            }
            Section {
                Picker("登录方式", selection: $usesKey) {
                    Text("密码").tag(false)
                    Text("私钥").tag(true)
                }.pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                if usesKey {
                    field(.key) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("私钥")
                                Spacer()
                                Button("从文件导入") { importing = true }.buttonStyle(.borderless).font(.footnote)
                                Button("粘贴") { if let text = PlatformPasteboard.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { privateKey = text } }
                                    .buttonStyle(.borderless).font(.footnote)
                            }
                            TextField("-----BEGIN OPENSSH PRIVATE KEY-----\n…", text: $privateKey, axis: .vertical)
                                .lineLimit(3...6).font(.caption.monospaced())
                        }
                    }
                    SecureField("私钥密码（可选）", text: $passphrase)
                } else {
                    field(.password) {
                        HStack {
                            Group {
                                if reveal { TextField("密码", text: $password) } else { SecureField("密码", text: $password) }
                            }.textContentType(.password)
                            Button { reveal.toggle() } label: { Image(systemName: reveal ? "eye.slash" : "eye") }
                                .buttonStyle(.borderless).foregroundStyle(ChatColors.muted).accessibilityLabel(reveal ? "隐藏" : "显示")
                        }
                    }
                }
            } header: { Text("登录方式") }
            Section {
                Picker("启动方式", selection: $startsDSH) {
                    Text("连接已在运行的").tag(false)
                    Text("通过 SSH 启动").tag(true)
                }.pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets()).accessibilityIdentifier("sshLaunchMode")
                if startsDSH {
                    LabeledContent("启动命令") {
                        TextField(SSHLaunch.defaultCommand, text: $launchCommand).font(.body.monospaced()).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("工作目录") {
                        TextField("可选，比如 ~/code", text: $workingDirectory).font(.body.monospaced()).multilineTextAlignment(.trailing)
                    }
                } else {
                    LabeledContent("端口") { TextField("3080", text: $harnessPortText).numericKeyboard().font(.body.monospaced()).multilineTextAlignment(.trailing) }
                    SecureField("启动令牌", text: $token)
                }
            } header: { Text("Pallas 服务") }
            Section("主机指纹") {
                if let displayedTrust {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(displayedTrust.hostKeyType ?? "SHA256").font(.caption2.monospaced()).foregroundStyle(ChatColors.muted)
                            Text(verbatim: displayedTrust.fingerprint.hasPrefix("SHA256:") ? displayedTrust.fingerprint : "SHA256:" + displayedTrust.fingerprint)
                                .font(.caption.monospaced()).foregroundStyle(ChatColors.ink).textSelection(.enabled)
                        }
                        Spacer(minLength: 4)
                        Text(savedProfile.map { $0.address + ":" + String($0.port) == address && $0.fingerprint == displayedTrust.fingerprint } == true ? "已记住" : "保存主机后记住")
                            .font(.caption).foregroundStyle(ChatColors.muted)
                    }
                } else {
                    HStack(spacing: 12) {
                        Image(systemName: "touchid").foregroundStyle(ChatColors.muted)
                        Text("还没有确认")
                    }
                }
            }
            if testing || result?.ok == true {
                Section {
                    HStack(spacing: 10) {
                        if testing { ProgressView(); Text("正在测试") }
                        else if let result {
                            Image(systemName: result.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(result.ok ? Color.green : DrawerPalette.warning)
                            Text(result.text).font(.subheadline)
                        }
                    }
                }
            }
            if let note { Text(note).font(.footnote).foregroundStyle(ChatColors.muted) }
            if !isNew || SSHReports.shared.reports[config.id] != nil {
                Section { SSHConnectionSummary(profileID: config.id) }
            }
            if !isNew {
                Section {
                    Button(role: .destructive) { removing = true } label: { Label("删除这台主机", systemImage: "trash").frame(maxWidth: .infinity) }
                }
            }
        }
        .disabled(testing)
        .noAutomaticCapitalization().autocorrectionDisabled()
        .safeAreaInset(edge: .top) {
            if let formError { Text(formError).font(.callout).foregroundStyle(DrawerPalette.danger).padding(8).background(.regularMaterial) }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(isNew ? "添加 SSH 主机" : "编辑主机").inlineNavigationTitle()
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 12) {
                if testing {
                    Button("取消", role: .cancel) { cancelTest() }.buttonStyle(.bordered).frame(maxWidth: .infinity)
                } else {
                    Button { test() } label: {
                        Label("测试连接", systemImage: "bolt.horizontal").frame(maxWidth: .infinity, minHeight: 34)
                    }.buttonStyle(.bordered)
                }
                Button { save() } label: { Text("保存").frame(maxWidth: .infinity, minHeight: 34) }.prominentButton().disabled(testing)
            }.disabled(saving).padding(.horizontal, 16).padding(.vertical, 10).background(.bar)
        }
        .formKeyboard()
        .confirmFormExit(when: original.map { $0 != values } ?? false)
        .task { if original == nil { load(); original = values } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { picked in
            do {
                let url = try picked.get()
                let access = url.startAccessingSecurityScopedResource()
                guard access else { throw HostError(String(localized: "无法读取私钥文件。")) }
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max
                guard size <= 256 * 1024 else { throw HostError(String(localized: "无法读取私钥文件。")) }
                let text = try String(contentsOf: url, encoding: .utf8)
                guard SSHUserKey.looksLikePrivateKey(text) else { note = String(localized: "这不是私钥文件，请选不带 .pub 的那个（例如 id_ed25519、id_rsa、id_ecdsa）"); return }
                privateKey = text.trimmingCharacters(in: .whitespacesAndNewlines); errors[.key] = nil
                note = String(localized: "已导入私钥，原文件可以删掉了")
            } catch { note = String(localized: "没能读取：") + error.localizedDescription }
        }
        .alert("删除「\(config.name.isEmpty ? config.address : config.name)」？", isPresented: $removing) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                do { var copy = stored; try HostVault.forget(config, from: &copy); stored = copy; SSHReports.shared.forget(config.id); finished(nil, false) }
                catch { formError = error.localizedDescription }
            }
        } message: {
            Text("删除手机上的主机设置、密码和私钥，主机上的对话保留。")
        }
        .hostKeyPrompt($prompt)
        .sshLaunchPrompt($launchPrompt)
        .remoteConnectionAlert($testError)
        .onChange(of: result?.text) { _, _ in
            if let result, !result.ok { testError = HostError(String(localized: "连接测试失败"), detail: result.text) }
        }
        .onDisappear { cancelTest() }
    }

    private func cancelTest() {
        testTask?.cancel(); testTask = nil; testing = false
        prompt?.decide(false); prompt = nil
        launchPrompt?.decide(false); launchPrompt = nil
    }

    private func field<Content: View>(_ name: Field, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            content()
            if let error = errors[name] { Text(error).font(.caption).foregroundStyle(DrawerPalette.danger) }
        }
    }

    private func load() {
        guard !isNew else { return }
        do {
            let secrets = try HostVault.secrets(config.id)
            usesKey = secrets.secret.contains("PRIVATE KEY-----")
            if usesKey { privateKey = secrets.secret } else { password = secrets.secret }
            passphrase = secrets.passphrase; token = secrets.token
        } catch { formError = error.localizedDescription }
    }

    /// The profile as typed; nil (with the fields' problems shown) when incomplete.
    private func draft() -> HostProfile? {
        var next = config
        next.address = config.address.trimmingCharacters(in: .whitespacesAndNewlines)
        next.username = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
        var problems: [Field: String] = [:]
        if next.address.isEmpty { problems[.host] = String(localized: "填写主机地址（IP 或域名）") }
        if next.username.isEmpty { problems[.user] = String(localized: "填写登录用户名") }
        if let port = Int(portText.trimmingCharacters(in: .whitespaces)), (1...65535).contains(port) { next.port = port } else { problems[.port] = "1–65535" }
        if usesKey {
            if !SSHUserKey.looksLikePrivateKey(privateKey) { problems[.key] = String(localized: "粘贴私钥（以 -----BEGIN 开头的整段文本）") }
            else {
                do { _ = try SSHUserKey.parse(privateKey, passphrase: passphrase) }
                catch { problems[.key] = HostError.explain(error) }
            }
        } else if password.isEmpty { problems[.password] = String(localized: "填写 SSH 密码，或改用私钥") }
        if let port = Int(harnessPortText.trimmingCharacters(in: .whitespaces)), (1...65535).contains(port) { next.harnessPort = port }
        else if !startsDSH { formError = String(localized: "服务端口需要 1–65535") }
        next.launch = startsDSH ? .start(command: launchCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? SSHLaunch.defaultCommand : launchCommand.trimmingCharacters(in: .whitespacesAndNewlines),
                                         directory: workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines))
                                : .existing
        errors = problems
        guard problems.isEmpty, startsDSH || Int(harnessPortText.trimmingCharacters(in: .whitespaces)).map({ (1...65535).contains($0) }) == true else { return nil }
        formError = nil
        if next.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { next.name = next.address }
        if keyFor != next.address + ":" + String(next.port) { next.fingerprint = ""; next.hostKeyType = nil }
        if matchesSaved(next), let saved = savedProfile {
            next.fingerprint = saved.fingerprint
            next.hostKeyType = saved.hostKeyType
        }
        return next
    }

    private var secret: String { usesKey ? privateKey.trimmingCharacters(in: .whitespacesAndNewlines) : password }

    private func test() {
        guard let profile = draft() else { return }
        testing = true; result = nil; note = nil
        testTask = Task {
            defer { if !Task.isCancelled { testing = false; testTask = nil } }
            do {
                let remember = matchesSaved(profile)
                guard let target = try await HostKeyPrompt.verify(profile, remember: remember, stored: $stored, prompt: $prompt) else {
                    return
                }
                try Task.checkCancellation()
                config.fingerprint = target.fingerprint
                config.hostKeyType = target.hostKeyType
                keyFor = target.address + ":" + String(target.port)
                let trust = remember ? String(localized: "主机指纹已记住") : String(localized: "保存主机后将记住此指纹")
                let tunnel: SSHTunnel
                do { tunnel = try await SSHTunnel.open(target, secret: secret, passphrase: passphrase, token: token, ask: SSHLaunchPrompt.asker($launchPrompt)) }
                catch { if !Task.isCancelled { result = (false, HostError.explain(error)) }; return }
                defer { Task { await tunnel.close() } }
                try Task.checkCancellation()
                let endpoint = SSHReports.shared.reports[target.id]?.remoteEndpoint ?? String(localized: "端口 \(target.harnessPort)")
                do {
                    let harness = try Harness(address: tunnel.address)
                    defer { harness.close() }
                    try await harness.authenticate(token: tunnel.token, timeout: 10)
                    try Task.checkCancellation()
                    SSHReportRecorder.recordAuth(target.id, ok: true, detail: String(localized: "令牌有效"))
                    result = (true, String(localized: "SSH 已连接，\(trust)；服务认证成功（\(endpoint)）。"))
                } catch {
                    guard !Task.isCancelled else { return }
                    let detail = (error as? HostError)?.message ?? String(localized: "无法连接电脑上的 Pallas 服务。")
                    SSHReportRecorder.recordAuth(target.id, ok: false, detail: detail)
                    result = (false, String(localized: "SSH 已连接，\(trust)；服务认证失败：\(detail)（\(endpoint)）"))
                }
            } catch { if !Task.isCancelled { result = (false, HostError.explain(error)) } }
        }
    }

    private func save() {
        guard let profile = draft() else { return }
        saving = true
        defer { saving = false }
        do {
            var copy = stored
            try HostVault.save(profile, secret: secret, passphrase: usesKey ? passphrase : "", token: token, into: &copy)
            stored = copy
            finished(profile, isNew)
        } catch { formError = String(localized: "没能保存") }
    }


}

// MARK: - 全局扫一扫（设备配对、插件分享、我的二维码合一）

/// What a code leads to besides pairing: the shell opens it once the scanner is off the screen.
enum ScannedCode {
    case plugin(PluginAddRequest), replay(ReplayLink)

    /// A code that pairs devices, today's or the one the computer plugin showed until 12-10.
    static func pairs(_ url: URL) -> Bool { url.scheme == "dshlocal" && url.host == "peer" && url.path == "/pair" || outdated(url) }
    static func outdated(_ url: URL) -> Bool { url.scheme == "dshlocal" && url.host == "lan" && url.path == "/pair" }

    init?(_ code: String) {
        let url = URL(string: code)
        if let link = url.flatMap(ReplayLink.init) { self = .replay(link); return }
        guard let found = PluginShareCode.find(code) else { return nil }
        self = .plugin(PluginAddRequest(input: .found(found)))
    }
}

/// Unified QR scanner: pairs with a device (`dshlocal://peer/pair`), takes AI call setup links, and hands room
/// invitations, shared conversations and plugins to [found]; includes an inline「我的二维码」switcher so either device can
/// open the scanner.
struct UnifiedScannerSheet: View {
    /// A link that arrived from the system camera (`onOpenURL`): handled immediately without opening the camera.
    var code: String? = nil
    let found: (ScannedCode) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var working = false
    @State private var pairTask: Task<Void, Never>?
    @State private var error: String?
    @State private var link = ""
    @State private var pasting = false
    @State private var picking = false
    @State private var photo: PhotosPickerItem?
    @State private var camera = AVCaptureDevice.authorizationStatus(for: .video)
    @FocusState private var typing: Bool
    private static var unrecognized: String { String(localized: "无法识别这个二维码。") }

    private var ready: Bool { DataScannerViewController.isSupported && camera == .authorized }
    private var refused: Bool { camera == .denied || camera == .restricted }
    /// Nothing over the picture: a code held in front of the camera is read.
    private var looking: Bool { !working && !pasting && error == nil }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if ready, scenePhase == .active { PairScanner(on: looking) { handle($0) }.ignoresSafeArea() }
            if looking, ready {
                RoundedRectangle(cornerRadius: 36, style: .continuous).strokeBorder(.white.opacity(0.9), lineWidth: 3)
                    .frame(width: 250, height: 250).accessibilityHidden(true).transition(.opacity)
            }
            VStack(spacing: 0) {
                HStack {
                    key("xmark", String(localized: "关闭")) { pairTask?.cancel(); dismiss() }
                    Spacer()
                    if !working { key(pasting ? "qrcode.viewfinder" : "link", pasting ? String(localized: "扫码") : String(localized: "粘贴链接")) { error = nil; pasting.toggle(); typing = pasting } }
                }
                Spacer(minLength: 0)
                Group {
                    if looking, ready || camera == .notDetermined { ways } else { card }
                }.frame(maxWidth: 480)
            }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 12)
        }
        .animation(Motion.arrive, value: looking)
        .photosPicker(isPresented: $picking, selection: $photo, matching: .images)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self), let decoded = Self.decodeQR(data) else { pasting = false; error = Self.unrecognized; return }
                handle(decoded)
            }
        }
        .statusBarHidden(false)
        .onAppear {
            guard let code, pairTask == nil else { return }
            handle(code)
        }
        .onDisappear { pairTask?.cancel() }
        .task(id: scenePhase) {
            guard scenePhase == .active, code == nil else { return }
            if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .video)
            }
            camera = AVCaptureDevice.authorizationStatus(for: .video)
        }
    }

    /// A round key over the picture.
    private func key(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(.white)
                .frame(width: 44, height: 44).background(.ultraThinMaterial, in: Circle())
        }.buttonStyle(.pressable).environment(\.colorScheme, .dark).accessibilityLabel(label)
    }

    /// Other ways than the camera, at the thumb.
    private var ways: some View {
        HStack(spacing: 10) {
            way(String(localized: "相册"), "photo", id: "scannerPhoto") { picking = true }
        }.transition(.opacity)
    }

    private func way(_ label: String, _ symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: symbol).font(.callout.weight(.semibold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.8)
                .padding(.horizontal, 18).padding(.vertical, 6).frame(maxWidth: .infinity, minHeight: 50)
                .background(.ultraThinMaterial, in: Capsule())
        }.buttonStyle(.pressable).environment(\.colorScheme, .dark).accessibilityIdentifier(id)
    }

    /// Over the picture, as the app's own sheets: connecting, a link to paste, what went wrong, or a camera that cannot be used.
    private var card: some View {
        VStack(spacing: 14) {
            if working {
                ProgressView().controlSize(.large).padding(.vertical, 18)
            } else if pasting {
                SecureField("粘贴链接", text: $link).focused($typing)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go).onSubmit { handle(link) }
                    .padding(.horizontal, 16).frame(minHeight: 50).background(ChatColors.page, in: Capsule())
                    .accessibilityIdentifier("scannerLinkField")
                wide(String(localized: "读取"), prominent: true, off: link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) { handle(link) }
                if PlatformPasteboard.hasText {
                    wide(String(localized: "从剪贴板读取")) { if let text = PlatformPasteboard.text { link = text; handle(text) } }
                }
            } else {
                Text(error ?? (refused ? String(localized: "没有相机权限，扫不了码") : String(localized: "这台设备扫不了码，可以从相册选图")))
                    .font(.callout).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
                if ready { wide(String(localized: "重试"), prominent: true) { error = nil } }
                else if refused {
                    wide(String(localized: "打开设置"), prominent: true) { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                        .accessibilityIdentifier("cameraOpenSettings")
                }
                wide(String(localized: "相册"), prominent: !ready && !refused) { picking = true }.accessibilityIdentifier("scannerPhoto")
            }
        }
        .foregroundStyle(ChatColors.ink).padding(18).frame(maxWidth: .infinity)
        .background(ChatColors.raised, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .transition(.opacity.combined(with: .offset(y: 24)))
    }

    private func wide(_ label: String, prominent: Bool = false, off: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.callout.weight(.semibold)).foregroundStyle(prominent ? ChatColors.onPrimary : ChatColors.ink)
                .frame(maxWidth: .infinity, minHeight: 50).background(prominent ? ChatColors.primary : ChatColors.page, in: Capsule())
        }.buttonStyle(.pressable).disabled(off).opacity(off ? 0.4 : 1)
    }

    static func decodeQR(_ data: Data) -> String? {
        guard let image = CIImage(data: data),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else { return nil }
        return detector.features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString }.first
    }

    private func handle(_ raw: String) {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !working, !code.isEmpty else { return }
        pasting = false; typing = false; error = nil

        // 1. Device pairing (Mac, iPhone, iPad)

        let url = URL(string: code)
        if let url, ScannedCode.outdated(url) { error = String(localized: "这是旧版电脑端的配对码，请先更新电脑上的 Pallas。"); return }

        // 2. AI call cloud-number setup link

        // 3. A room invitation, a shared conversation, a plugin
        if let item = ScannedCode(code) { found(item) } else { error = Self.unrecognized }
    }
}
