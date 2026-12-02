import Darwin
import Foundation
import UIKit

/// A stream of whole command frames. Replies and state changes share one FIFO writer.
final class EngineCommandPipe: Sendable {
    let pipe = Pipe()
    private let queue = DispatchQueue(label: "Pallas.engine.commands")

    init() { _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) }

    func send(_ bytes: Data, onFailure: (@MainActor @Sendable () -> Void)? = nil) {
        queue.async { [pipe] in
            do { try pipe.fileHandleForWriting.write(contentsOf: bytes) }
            catch { if let onFailure { Task { @MainActor in onFailure() } } }
        }
    }

    func write(_ bytes: Data) async throws {
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
            queue.async { [pipe] in
                reply.resume(with: Result { try pipe.fileHandleForWriting.write(contentsOf: bytes) })
            }
        }
    }
}

@MainActor
final class EmbeddedEngine {
    struct Endpoint: Equatable {
        let address: String
        let token: String

        /// `http://127.0.0.1:<port>/?token=…`, the only shape the engine reports.
        init?(url raw: String?) {
            guard let raw, let url = URLComponents(string: raw),
                  url.scheme == "http", url.host == "127.0.0.1", url.user == nil, url.password == nil,
                  let port = url.port, url.path == "/", let token = url.queryItems?.first(where: { $0.name == "token" })?.value,
                  !token.isEmpty else { return nil }
            address = "http://127.0.0.1:\(port)"
            self.token = token
        }
    }

    static let shared = EmbeddedEngine()
    private static var bootstrap: URL? {
        Bundle.main.url(forResource: "start", withExtension: "cjs", subdirectory: "DSHEngine")
    }
    static var available: Bool { bootstrap != nil }
    /// 设置 › 本机引擎. Off: the app neither starts nor connects to it.
    nonisolated static let enabledKey = "embeddedEngineEnabled"
    static var enabled: Bool { available && UserDefaults.standard.object(forKey: enabledKey) as? Bool != false }

    /// What every failure that only a fresh process gets past tells the person to do.
    nonisolated static var reopenAdvice: String { String(localized: "请关掉 Pallas Agent 再重新打开。") }
    private static let stoppedError = HostError(String(localized: "本机已停止运行。") + reopenAdvice, code: "engine_stopped")
    private static let probe = URLSession(configuration: .ephemeral)

    // NodeMobile supports a single runtime for the lifetime of a process.
    private var launch: Task<Endpoint, Error>?
    private var starting: CheckedContinuation<Endpoint, Error>?
    private var moving: CheckedContinuation<Endpoint, Error>?
    private var moveGeneration = UUID()
    private var relistening: Task<Endpoint, Error>?
    #if DEBUG && !targetEnvironment(simulator)
    private var fixtureStart: Task<UInt16, Error>?
    private var fixtureReply: AsyncStream<UInt16>.Continuation?
    #endif
    /// Held for the process's life: the engine reads its end, and a released `Pipe` closes both.
    private var commands: EngineCommandPipe?
    private var hostWatch: NSObjectProtocol?
    /// The count of confirmed computers the engine last heard, so unrelated defaults changes stay quiet.
    private var toldMacHosts: Int?
    private var toldClaudeHosts: Int?
    private var toldPeerDevices: Int?
    private var lastHostProfilesData: Data?
    // Include queued main-actor requests when a turn ends during cancellation.
    private var phoneRequests: [UUID: Int] = [:]
    private var endingPhoneTurns = Set<UUID>()
    /// Each turn's request the host is answering now, so a key-step question can hold it open.
    private var answeringPhone: [UUID: String] = [:]
    /// Where the engine listens now; the listener can move (`relisten`).
    private(set) var endpoint: Endpoint?
    /// When `endpoint` was last confirmed listening (initial bind, relisten, or HEAD probe).
    private var lastVerified: Date?
    /// The runtime ended; only a fresh app process can start it again.
    private(set) var stopped = false
    /// The one launch this process gets reported an error or timed out: asking again repeats it.
    private(set) var startFailed = false
    /// The launch failed only by taking too long; the engine reporting where it listens still recovers it.
    private var timedOut = false
    /// Posted when a launch that had timed out reports where it listens after all.
    static let lateStart = Notification.Name("EmbeddedEngine.lateStart")
    /// Trying again cannot work until the app is reopened, so nothing should offer a retry.
    var needsRelaunch: Bool { stopped || startFailed }

    var runningAddress: String? { endpoint?.address }

    /// The on-phone engine has no PTY backend (its shell is the Linux guest, one command at a time), so terminals exist only on computers.
    func hasTerminal(_ host: Harness) -> Bool { !owns(host) }

    func owns(_ host: Harness) -> Bool {
        guard let runningAddress, let endpoint = URL(string: runningAddress) else { return false }
        return host.origin.scheme == endpoint.scheme && host.origin.host == endpoint.host && host.origin.port == endpoint.port
    }

    func start() async throws -> Endpoint {
        if let launch {
            _ = try await launch.value
            guard !stopped, let endpoint else { throw Self.stoppedError }
            return endpoint
        }
        guard let script = Self.bootstrap, let frameworks = Bundle.main.privateFrameworksURL else {
            throw HostError(String(localized: "这个安装包不完整，请重新安装 Pallas Agent。"))
        }
        let fm = FileManager.default
        let home = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let docs = try fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let reports = Pipe(), orders = EngineCommandPipe()
        // Node's net.Socket owns and closes the descriptor it receives; close Swift's read end so
        // writers observe EPIPE immediately if Node exits or closes its command socket.
        let nodeCommandFD = dup(orders.pipe.fileHandleForReading.fileDescriptor)
        guard nodeCommandFD >= 0 else { throw POSIXError(.EMFILE) }
        try? orders.pipe.fileHandleForReading.close()
        #if APP_STORE
        setenv("DSH_IOS_APP_STORE", "1", 1)
        #else
        unsetenv("DSH_IOS_APP_STORE")
        #endif
        let args = ["node", "--jitless", "--expose-internals", script.path,
                    home.appendingPathComponent("DSH").path, docs.appendingPathComponent("workspace").path,
                    String(reports.fileHandleForWriting.fileDescriptor), String(nodeCommandFD),
                    Self.phoneEngineState, Self.uiNames,
                    UIApplication.shared.applicationState == .background ? "no" : "yes"]
        let launch = Task { () throws -> Endpoint in
            try await withCheckedThrowingContinuation { continuation in
                starting = continuation
                Self.read(reports.fileHandleForReading) { line in
                    DispatchQueue.main.async { MainActor.assumeIsolated { EmbeddedEngine.shared.receive(line) } }
                }
                Thread.detachNewThread {
                    guard let node = dlopen(frameworks.appendingPathComponent("NodeMobile.framework/NodeMobile").path, RTLD_NOW | RTLD_LOCAL),
                          let symbol = dlsym(node, "node_start") else {
                        Darwin.close(nodeCommandFD)
                        try? orders.pipe.fileHandleForReading.close()
                        try? reports.fileHandleForWriting.close()
                        return
                    }
                    typealias Start = @convention(c) (Int32, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32
                    let start = unsafeBitCast(symbol, to: Start.self)
                    let strings = args.map { strdup($0) }
                    defer { strings.forEach { free($0) } }
                    var argv = strings + [nil]
                    _ = start(Int32(args.count), &argv)
                    // Release queued writers and wake the report reader when the runtime exits.
                    try? orders.pipe.fileHandleForReading.close()
                    try? reports.fileHandleForWriting.close()
                }
                commands = orders
                assistantNameChanged(PallasName.current)
                toldPeerDevices = nil
                macHostsChanged()
                fullAutoChanged()
                hostWatch = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { EmbeddedEngine.shared.macHostsChanged() }
                }
                Task {
                    await Self.sleepWhileRunning(Self.startTimeout) { starting == nil }
                    guard let pending = starting else { return }
                    starting = nil
                    startFailed = true
                    timedOut = true
                    pending.resume(throwing: HostError(String(localized: "启动用了太久。") + Self.reopenAdvice, code: "engine_timeout"))
                }
            }
        }
        self.launch = launch
        Log.engine.notice("engine starting")
        return try await launch.value
    }

    /// The endpoint, answering: the engine started if it has not been, and made to listen again
    /// when iOS took its listener away while the app was suspended.
    func reachable(knownDead: Bool = false) async throws -> Endpoint {
        let endpoint = try await start()
        if knownDead {
            lastVerified = nil
            Log.engine.error("engine already probed dead at \(Self.port(endpoint), privacy: .public); asking it to listen again")
            return try await relisten()
        }
        if let lastVerified, Date().timeIntervalSince(lastVerified) < 10 { return endpoint }
        if await Self.answers(endpoint) {
            lastVerified = Date()
            return endpoint
        }
        lastVerified = nil
        Log.engine.error("engine not answering at \(Self.port(endpoint), privacy: .public); asking it to listen again")
        return try await relisten()
    }

    /// Seconds of running time a launch gets before it counts as failed. Debug builds take
    /// `DSH_ENGINE_START_TIMEOUT` to test a launch that reports after timing out.
    private static var startTimeout: Int {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["DSH_ENGINE_START_TIMEOUT"], let value = Int(raw), value > 0 { return value }
        #endif
        return 90
    }

    /// Waits until the process has run for `seconds`, or `done` turns true. Time iOS kept the app
    /// suspended does not count (a prewarm or background task frozen mid-start would otherwise time
    /// out the moment it is resumed), and no system clock leaves that time out: steps one second long
    /// count at most two.
    private static func sleepWhileRunning(_ seconds: Int, until done: () -> Bool) async {
        let clock = ContinuousClock()
        var ran = Duration.zero, last = clock.now
        while ran < .seconds(seconds), !done() {
            try? await Task.sleep(for: .seconds(1))
            let now = clock.now
            ran += min(now - last, .seconds(2))
            last = now
        }
    }

    private static func port(_ endpoint: Endpoint) -> String { String(endpoint.address.split(separator: ":").last ?? "-") }

    /// Fast non-blocking TCP connect check on loopback so an iOS-reclaimed listener fails in
    /// milliseconds instead of waiting for URLSession's full HTTP timeout.
    nonisolated private static func loopbackAccepts(port: UInt16, timeoutMs: Int32 = 250) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var one: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        guard flags >= 0, Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return false }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
        let rc = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard Darwin.poll(&pfd, 1, timeoutMs) > 0 else { return false }
        var soError: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        return Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0 && soError == 0
    }

    /// Whether anything answers HTTP at `endpoint`: any status counts.
    static func answers(_ endpoint: Endpoint) async -> Bool {
        guard let url = URL(string: endpoint.address + "/") else { return false }
        if let port = url.port, port > 0, port <= Int(UInt16.max) {
            let open = await Task.detached(priority: .userInitiated) {
                Self.loopbackAccepts(port: UInt16(port))
            }.value
            guard open else { return false }
        }
        var request = URLRequest(url: url, timeoutInterval: 1.0)
        request.httpMethod = "HEAD"
        return (try? await probe.data(for: request))?.1 is HTTPURLResponse
    }

    private static var deviceName: String { DeviceKind.name }

    /// The pages the engine's prompts send the person to, named as this interface shows them (`ui-names.cjs`).
    private static var uiNames: String {
        let path = { (steps: [String]) in steps.joined(separator: " → ") }
        // 插件 sits in 资料库 › 能力; the drawer has no 插件 button of its own.
        let plugins = [String(localized: "资料库"), String(localized: "能力"), String(localized: "插件")]
        let names = ["remoteHost": String(localized: "我的设备"), "authorizedFolders": String(localized: "授权文件夹"),
                     "pluginMarket": path(plugins + [String(localized: "插件市场")]),
                     "importPlugin": path(plugins + [String(localized: "添加插件")]),
                     "phoneControl": path([String(localized: "设置"), String(localized: "手机操控")]),
                     // Not a page: the title-menu item the model must not choose when it operates this app.
                     "stopReplying": String(localized: "停止回复"),
                     // Not a page: what the prompts call this device ("this iPad"). Not translated.
                     "device": Self.deviceName, "assistantName": PallasName.current]
        guard let data = try? JSONSerialization.data(withJSONObject: names) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private static var phoneEngineState: String { "off" }


    func assistantNameChanged(_ name: String) {
        guard !stopped, let commands,
              let data = try? JSONSerialization.data(withJSONObject: ["assistantName": name]) else { return }
        commands.send(data + Data("\n".utf8))
    }

    /// Tells the engine which conversations are 全自动.
    func fullAutoChanged() {
        guard !stopped, let commands else { return }
        commands.send(Data(FullAuto.shared.engineLine.utf8))
    }


    /// Tells a running engine whether Pallas Agent is on screen: with phone control on, 自动化任务 that
    /// come due wait for it (Embedded/engine/schedule-hold.cjs).
    func frontChanged(_ front: Bool) {
        if !front { lastVerified = nil }
        guard !stopped, let commands else { return }
        commands.send(Data(("{\"appFront\":\"" + (front ? "yes" : "no") + "\"}\n").utf8))
    }

    /// Tells a running engine how many saved computers have a confirmed key, so it offers `mac_task` / `claude_desktop` only when one can answer.
    func macHostsChanged(force: Bool = false) {
        guard !stopped, let commands else { return }
        let raw = UserDefaults.standard.data(forKey: "hostProfiles")
        let profilesChanged = force || raw != lastHostProfilesData || toldMacHosts == nil
        let devices = 0
        if devices != toldPeerDevices {
            toldPeerDevices = devices
            commands.send(Data("{\"peerDevices\":\(devices)}\n".utf8))
        }
        guard profilesChanged else { return }
        lastHostProfilesData = raw
        let saved = raw.flatMap { try? JSONDecoder().decode([HostProfile].self, from: $0) } ?? []
        let confirmed = saved.filter { !$0.fingerprint.isEmpty }
        let count = confirmed.count
        let pairedCount = confirmed.filter { $0.kind == .paired }.count
        if pairedCount != toldClaudeHosts {
            toldClaudeHosts = pairedCount
            commands.send(Data("{\"claudeHosts\":\(pairedCount)}\n".utf8))
        }
        guard count != toldMacHosts else { return }
        toldMacHosts = count
        commands.send(Data("{\"macHosts\":\(count)}\n".utf8))
    }

    /// Tells a running engine which authorized Files folders are open to its file tools, and where.
    func foldersChanged() {
        Task {
            let rows = await AuthorizedFolders.shared.holdAll()
            guard !stopped, let commands,
                  let bytes = try? JSONSerialization.data(withJSONObject: ["folders": rows], options: [.withoutEscapingSlashes]) else { return }
            commands.send(bytes + Data("\n".utf8))
        }
    }

    /// Asks the engine for a memory pass (`auto`, `now`) or to put back the files before the last one
    /// (`restore`); it answers with a `memoryDreamReply` line. False when no engine is running.
    func memoryDream(_ id: String, mode: String) -> Bool {
        guard !stopped, endpoint != nil, let commands,
              let bytes = try? JSONSerialization.data(withJSONObject: ["memoryDream": id, "mode": mode]) else { return false }
        commands.send(bytes + Data("\n".utf8)) { MemoryDream.shared.finish(id, ["status": "failed", "reason": "engine_not_running"]) }
        return true
    }

    /// Sends one command line to a running engine (the main conversation's and 无痕旁聊's requests).
    /// False when no engine is running; [onFailure] runs when the line could not be written.
    func command(_ object: [String: Any], onFailure: (@MainActor @Sendable () -> Void)? = nil) -> Bool {
        guard !stopped, endpoint != nil, let commands,
              let bytes = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return false }
        commands.send(bytes + Data("\n".utf8), onFailure: onFailure)
        return true
    }

    /// Asks the engine's default chat model for the new conversation's examples; it answers with a
    /// `starterIdeasReply` line. False when no engine is running.
    func starterIdeas(_ id: String, system: String, input: String) -> Bool {
        guard !stopped, endpoint != nil, let commands,
              let bytes = try? JSONSerialization.data(withJSONObject: ["starterIdeas": id, "system": system, "input": input]) else { return false }
        commands.send(bytes + Data("\n".utf8)) { StarterIdeas.shared.engineAnswered(id, "") }
        return true
    }

    /// The person is deciding on a key step of this turn: the engine keeps waiting for its answer.
    func holdPhoneRequest(_ owner: UUID) {
        guard !stopped, let commands, let request = answeringPhone[owner] else { return }
        commands.send(Data(("{\"calculatorWait\":\"" + request + "\"}\n").utf8))
    }

    /// Has the engine listen again (same port when free) and returns where it listens now.
    func relisten() async throws -> Endpoint {
        if let relistening { return try await relistening.value }
        let task = Task { () throws -> Endpoint in
            guard !stopped, let commands else {
                Log.engine.error("relisten refused: runtime has ended")
                throw Self.stoppedError
            }
            return try await withCheckedThrowingContinuation { continuation in
                let generation = UUID()
                moveGeneration = generation
                moving = continuation
                commands.send(Data("relisten\n".utf8)) { self.runtimeEnded("engine command pipe closed") }
                Task {
                    await Self.sleepWhileRunning(10) { generation != moveGeneration || moving == nil }
                    guard generation == moveGeneration, let pending = moving else { return }
                    moving = nil
                    Log.engine.error("relisten timed out")
                    pending.resume(throwing: HostError(String(localized: "本机没有回应，请再试一次。"), code: "engine_timeout"))
                }
            }
        }
        relistening = task
        defer { relistening = nil }
        return try await task.value
    }

    #if DEBUG && !targetEnvironment(simulator)
    /// Asks the local Node runtime for the loopback port it actually bound.
    func claudeOAuthFixturePort() async throws -> UInt16 {
        if let fixtureStart { return try await fixtureStart.value }
        let task = Task { () throws -> UInt16 in
            _ = try await start()
            guard !stopped, let commands else { throw Self.stoppedError }
            let (ports, receiver) = AsyncStream<UInt16>.makeStream()
            fixtureReply = receiver
            let timeout = Task {
                do { try await Task.sleep(for: .seconds(25)) } catch { return }
                receiver.finish()
            }
            defer {
                timeout.cancel()
                receiver.finish()
                fixtureReply = nil
            }
            try await commands.write(Data("claude-oauth-fixture\n".utf8))
            for await port in ports { return port }
            throw HostError(String(localized: "连接失败"))
        }
        fixtureStart = task
        defer { fixtureStart = nil }
        return try await task.value
    }
    #endif

    /// The runtime ended, or the engine's fatal handler took its services down (`engineFailed`): only a
    /// fresh app process can start it again.
    private func runtimeEnded(_ reason: String) {
        guard !stopped else { return }
        Log.engine.fault("\(reason, privacy: .public)")
        TurnKeepAlive.shared.update(0)
        stopped = true
        #if DEBUG && !targetEnvironment(simulator)
        fixtureReply?.finish()
        #endif
        starting?.resume(throwing: HostError(String(localized: "没能启动。") + Self.reopenAdvice, code: "engine_stopped")); starting = nil
        moving?.resume(throwing: Self.stoppedError); moving = nil
    }

    /// One line the engine reported; nil at end of file, when the runtime has ended.
    private func receive(_ line: String?) {
        guard let line else { return runtimeEnded("engine runtime ended") }
        let data = Data(line.utf8)
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        #if APP_STORE
        if let id = object["modelConsent"] as? String, let origin = object["origin"] as? String, let commands {
            Task {
                let allowed = await StoreDataConsent.model(origin)
                if let bytes = try? JSONSerialization.data(withJSONObject: ["modelConsentReply": id, "allowed": allowed]) {
                    commands.send(bytes + Data([10]))
                }
            }
            return
        }
        #endif
        if let count = object["turnsActive"] as? Int {
            TurnKeepAlive.shared.update(count)
            if count == 0 { DueTasks.shared.turnsEnded() }
            return
        }
        #if DEBUG && !targetEnvironment(simulator)
        if let reply = object["claudeOAuthFixture"] as? String {
            if let port = UInt16(reply), port > 0 { fixtureReply?.yield(port) }
            fixtureReply?.finish()
            return
        }
        #endif
        if let session = object["appleModelSummary"] as? String, let value = object["value"] as? String {
            AppleModelSummaries.shared.note(value, session: session)
            return
        }
        if let task = object["taskWaiting"] as? String {
            DueTasks.shared.waiting(task: task, session: object["session"] as? String)
            return
        }
        if object["folderRequest"] != nil, let commands {
            struct FolderEnvelope: Decodable { let folderRequest: UUID }
            if let envelope = try? JSONDecoder().decode(FolderEnvelope.self, from: data) {
                Task {
                    var reply = ["folderReply": envelope.folderRequest.uuidString.lowercased()]
                    do {
                        let request = try JSONDecoder().decode(FolderRequest.self, from: data)
                        let workspace = URL.documentsDirectory.appending(path: "workspace", directoryHint: .isDirectory)
                        reply["value"] = try await AuthorizedFolders.shared.perform(request.args, workspace: workspace)
                    } catch is DecodingError {
                        reply["error"] = ToolErrors.line(HostError("", code: "folder_invalid_arguments"), fallback: "folder_invalid_arguments")
                    } catch {
                        reply["error"] = ToolErrors.line(error, fallback: "folder_read_failed")
                    }
                    do {
                        var bytes = try JSONEncoder().encode(reply)
                        bytes.append(10)
                        try await commands.write(bytes)
                    } catch { /* The engine closed its pipe; the calling tool has ended. */ }
                }
            }
            return
        }
        if object["appleModelRequest"] != nil, let request = try? JSONDecoder().decode(AppleModel.Request.self, from: data), let commands {
            Task {
                let reply = await AppleModel.reply(to: request)
                do {
                    var bytes = try JSONEncoder().encode(reply)
                    bytes.append(10)
                    try await commands.write(bytes)
                } catch { /* The engine closed its pipe; it names the conversation itself. */ }
            }
            return
        }
        if object["lanRequest"] != nil, let request = try? JSONDecoder().decode(LanServices.Request.self, from: data), let commands {
            Task {
                let value = await LanServices.shared.perform(request.args)
                do {
                    var bytes = try JSONEncoder().encode(["lanReply": request.lanRequest.uuidString.lowercased(), "value": value])
                    bytes.append(10)
                    try await commands.write(bytes)
                } catch { /* The engine closed its pipe; the calling tool has ended. */ }
            }
            return
        }
        if object["shortcutRequest"] != nil, let request = try? JSONDecoder().decode(ShortcutRunner.Request.self, from: data), let commands {
            Task {
                let value = await ShortcutRunner.shared.perform(request)
                do {
                    var bytes = try JSONEncoder().encode(["shortcutReply": request.shortcutRequest.uuidString.lowercased(), "value": value])
                    bytes.append(10)
                    try await commands.write(bytes)
                } catch { /* The engine closed its pipe; the calling tool has ended. */ }
            }
            return
        }
        if object["appleDataCancel"] != nil, let cancel = try? JSONDecoder().decode(AppleData.Cancel.self, from: data) {
            AppleData.shared.cancel(cancel.appleDataCancel)
            return
        }
        if object["appleDataRequest"] != nil, let request = try? JSONDecoder().decode(AppleData.Request.self, from: data), let commands {
            Task {
                let value = await AppleData.shared.perform(request)
                do {
                    var bytes = try JSONEncoder().encode(["appleDataReply": request.appleDataRequest.uuidString.lowercased(), "value": value])
                    bytes.append(10)
                    try await commands.write(bytes)
                } catch { /* The engine closed its pipe; the calling tool has ended. */ }
            }
            return
        }
        if object["browserCancel"] != nil, let cancel = try? JSONDecoder().decode(BrowserTools.Cancel.self, from: data) {
            BrowserTools.shared.cancel(cancel.browserCancel)
            return
        }
        if object["browserRequest"] != nil, let request = try? JSONDecoder().decode(BrowserTools.Request.self, from: data), let commands {
            Task {
                let result = await BrowserTools.shared.handle(request)
                var reply = ["browserReply": request.browserRequest.uuidString.lowercased()]
                if let error = result.error { reply["error"] = error } else { reply["value"] = result.value ?? "" }
                do {
                    var bytes = try JSONEncoder().encode(reply)
                    bytes.append(10)
                    try await commands.write(bytes)
                } catch { /* The engine closed its pipe; the calling tool has ended. */ }
            }
            return
        }
        if object["shortcutCancel"] != nil, let cancel = try? JSONDecoder().decode(ShortcutRunner.Cancel.self, from: data) {
            ShortcutRunner.shared.cancel(cancel.shortcutCancel)
            return
        }
        if object["claudeCancel"] != nil, let cancel = try? JSONDecoder().decode(ClaudeDesktop.Cancel.self, from: data) {
            ClaudeDesktop.shared.cancel(cancel.claudeCancel)
            return
        }
        if object["claudeRequest"] != nil, let request = try? JSONDecoder().decode(ClaudeDesktop.Request.self, from: data), let commands {
            Task {
                var reply = ["claudeReply": request.claudeRequest.uuidString.lowercased()]
                do { reply["value"] = try await ClaudeDesktop.shared.run(request) }
                catch { reply["error"] = ToolErrors.line(error, fallback: "claude_desktop_failed") }
                do {
                    var bytes = try JSONEncoder().encode(reply)
                    bytes.append(10)
                    try await commands.write(bytes)
                } catch { /* The engine closed its pipe; the calling tool has ended. */ }
            }
            return
        }
        if object["macCancel"] != nil, let cancel = try? JSONDecoder().decode(MacTask.Cancel.self, from: data) {
            MacTask.shared.cancel(cancel.macCancel)
            return
        }
        if object["macRequest"] != nil, let request = try? JSONDecoder().decode(MacTask.Request.self, from: data), let commands {
            Task {
                var reply = ["macReply": request.macRequest.uuidString.lowercased()]
                do { reply["value"] = try await MacTask.shared.run(request) }
                catch { reply["error"] = ToolErrors.line(error, fallback: "mac_task_failed") }
                do {
                    var bytes = try JSONEncoder().encode(reply)
                    bytes.append(10)
                    try await commands.write(bytes)
                } catch { /* The engine closed its pipe; the calling tool has ended. */ }
            }
            return
        }
        let row = object.compactMapValues { $0 as? String }
        if let id = row["starterIdeasReply"] {
            StarterIdeas.shared.engineAnswered(id, row["value"] ?? "")
            return
        }
        if let id = row["memoryDreamReply"] {
            MemoryDream.shared.finish(id, row)
            return
        }
        if let reported = Endpoint(url: row["url"]) {
            let before = endpoint.map(Self.port) ?? "-"
            Log.engine.notice("engine listening at \(Self.port(reported), privacy: .public) (was \(before, privacy: .public))")
            endpoint = reported
            lastVerified = Date()
            starting?.resume(returning: reported); starting = nil
            if timedOut, !stopped {
                Log.engine.notice("engine started after its launch timed out; recovered")
                timedOut = false
                startFailed = false
                launch = Task { reported }
                NotificationCenter.default.post(name: Self.lateStart, object: nil)
            }
            foldersChanged()
            MemoryDream.shared.engineReady()
            moving?.resume(returning: reported); moving = nil
        } else if let code = row["error"] {
            Log.engine.error("engine start failed: \(code, privacy: .public)")
            // The code stays in the log and on the error; the person reads what to do next.
            if starting != nil { startFailed = true }
            starting?.resume(throwing: HostError(String(localized: "没能启动。") + Self.reopenAdvice, code: code)); starting = nil
        } else if let reason = row["engineFailed"] {
            runtimeEnded("engine runtime ended: " + reason)
        } else if let warning = row["engineWarning"] {
            Log.engine.error("engine warning: \(warning, privacy: .public) \(row["module"] ?? "-", privacy: .public)")
        } else if let state = row["relisten"] {
            Log.engine.error("relisten failed: \(state, privacy: .public) \(row["code"] ?? "-", privacy: .public)")
            moving?.resume(throwing: HostError(String(localized: "没能恢复连接，请再试一次。"), code: "engine_relisten")); moving = nil
        }
    }

    /// Reads `handle` line by line on a thread of its own; nil once the writer has closed it.
    nonisolated private static func read(_ handle: FileHandle, deliver: @escaping @Sendable (String?) -> Void) {
        Thread.detachNewThread {
            let fd = handle.fileDescriptor
            var buffer = Data()
            var scratch = [UInt8](repeating: 0, count: 16384)
            defer { try? handle.close() }
            while true {
                let count = Darwin.read(fd, &scratch, scratch.count)
                if count < 0 {
                    if errno == EINTR { continue }
                    deliver(nil)
                    return
                }
                if count == 0 {
                    deliver(nil)
                    return
                }
                autoreleasepool {
                    buffer.append(contentsOf: scratch[0..<count])
                    while let end = buffer.firstIndex(of: 0x0A) {
                        deliver(String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self))
                        buffer.removeSubrange(buffer.startIndex...end)
                    }
                }
            }
        }
    }
}
