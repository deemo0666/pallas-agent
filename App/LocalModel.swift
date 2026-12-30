import CryptoKit
import Darwin
import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 本机模型

/// A model this app downloads and runs on the device itself (本机模型). llama.cpp's server
/// (LlamaServer.framework, built by `python3 Embedded/llama.py`) serves it on loopback while the app is
/// on screen, and the engine reaches it as the route `on-device`, with a short prompt and a few tools of its
/// own (Embedded/engine/local-lite.cjs). Both models were the best of their size in the 12-05 bench.
struct LocalModelSpec: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let file: String
    let url: URL
    let bytes: Int64
    let sha256: String
    /// Memory beyond the weights at a 32K context with 8-bit KV, and the total with the weights read into
    /// ordinary memory (measured on a Mac, 12-05; Liquid's iPhone numbers agree within 0.2 GB).
    let working: Int64
    let total: Int64

    static let all: [LocalModelSpec] = [
        LocalModelSpec(id: "spark-x2.6-4b", name: "Spark X2.6 4B", file: "Spark-X2.6-4B-Q4_K_M.gguf",
                       url: URL(string: "https://huggingface.co/XHToken/Spark-X2.6-4B-GGUF/resolve/main/Spark-X2.6-4B-Q4_K_M.gguf")!,
                       bytes: 3_543_441_312, sha256: "91cb2811aebb47ac916aa619d27d4cdd7f4143106b7917accb8ead4cd7f5cbd9",
                       working: 1_110 << 20, total: 4_485 << 20),
        LocalModelSpec(id: "spark-x2.6-1.7b", name: "Spark X2.6 1.7B", file: "Spark-X2.6-1.7B-Q8_0.gguf",
                       url: URL(string: "https://huggingface.co/XHToken/Spark-X2.6-1.7B-GGUF/resolve/main/Spark-X2.6-1.7B-Q8_0.gguf")!,
                       bytes: 1_820_113_440, sha256: "8d96279c95ae2be111576f3f599880598be0922efee15069b4d7e4dd96ef6ed4",
                       working: 925 << 20, total: 2_662 << 20),
    ]

    static func named(_ id: String) -> LocalModelSpec? { all.first { $0.id == id } }
}

/// The downloaded models, in Application Support (kept out of backups), and the downloads under way.
@MainActor @Observable
final class LocalModels {
    static let shared = LocalModels()

    enum Phase: Equatable {
        case absent
        case downloading(Double)
        case verifying
        case ready
        case failed(String)
    }

    private(set) var phases: [String: Phase] = [:]
    /// Raised when a model becomes ready or is removed: the shell then writes the engine's route again.
    private(set) var revision = 0
    @ObservationIgnored private var resumeData: [String: Data] = [:]
    @ObservationIgnored private lazy var downloads = LocalModelDownloads()

    nonisolated static let folder: URL = URL.applicationSupportDirectory.appending(path: "LocalModels", directoryHint: .isDirectory)
    nonisolated static func path(_ spec: LocalModelSpec) -> URL { folder.appending(path: spec.file) }

    /// Pallas Core can be built without llama.cpp's server: such an app offers no model to download. The simulator has
    /// none either and shows the page all the same.
    #if targetEnvironment(simulator)
    nonisolated static let hasServer = true
    #else
    nonisolated static let hasServer = Bundle.main.privateFrameworksURL.map {
        FileManager.default.fileExists(atPath: $0.appending(path: "LlamaServer.framework").path)
    } ?? false
    #endif

    private init() {
        for spec in LocalModelSpec.all {
            phases[spec.id] = FileManager.default.fileExists(atPath: Self.path(spec).path) ? .ready : .absent
        }
        // Downloads keep going while the app is away; their tasks come back with the session.
        downloads.restore { [weak self] running in
            for (id, fraction) in running where self?.phases[id] != .ready { self?.phases[id] = .downloading(fraction) }
        }
    }

    func phase(_ spec: LocalModelSpec) -> Phase { phases[spec.id] ?? .absent }
    var ready: [LocalModelSpec] { LocalModelSpec.all.filter { phases[$0.id] == .ready } }

    func download(_ spec: LocalModelSpec) {
        switch phase(spec) {
        case .downloading, .verifying, .ready: return
        default: break
        }
        let free = (try? URL.applicationSupportDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? .max
        guard free > spec.bytes + (512 << 20) else {
            phases[spec.id] = .failed(String(localized: "空间不够，还需要 \(ByteCountFormatter.string(fromByteCount: spec.bytes + (512 << 20) - free, countStyle: .file))"))
            return
        }
        phases[spec.id] = .downloading(0)
        FeatureUse.note("local_model")
        downloads.start(spec, resume: resumeData.removeValue(forKey: spec.id))
    }

    func cancel(_ spec: LocalModelSpec) {
        downloads.cancel(spec)
        resumeData[spec.id] = nil
        phases[spec.id] = .absent
    }

    func delete(_ spec: LocalModelSpec) async {
        await LocalModelServer.shared.unload(spec.id)
        try? FileManager.default.removeItem(at: Self.path(spec))
        phases[spec.id] = .absent
        revision += 1
    }

    // Called by the download delegate.
    func progressed(_ id: String, _ fraction: Double) {
        if case .downloading = phases[id] { phases[id] = .downloading(fraction) }
    }

    func failed(_ id: String, _ error: Error, resume: Data?) {
        if let resume { resumeData[id] = resume }
        guard phases[id] != .absent else { return }  // cancelled
        phases[id] = .failed(error.localizedDescription)
    }

    /// The finished file, already moved out of the download's temporary place: checked, then kept.
    func downloaded(_ id: String, at file: URL) {
        guard let spec = LocalModelSpec.named(id) else { return }
        phases[id] = .verifying
        Task.detached(priority: .utility) {
            let good = Self.digest(of: file) == spec.sha256
            await MainActor.run {
                if good {
                    var target = Self.path(spec)
                    try? FileManager.default.removeItem(at: target)
                    do {
                        try FileManager.default.moveItem(at: file, to: target)
                        var values = URLResourceValues()
                        values.isExcludedFromBackup = true
                        try? target.setResourceValues(values)
                        self.phases[id] = .ready
                        self.revision += 1
                    } catch {
                        self.phases[id] = .failed(error.localizedDescription)
                    }
                } else {
                    try? FileManager.default.removeItem(at: file)
                    self.phases[id] = .failed(String(localized: "下载的文件不完整，请重新下载"))
                }
            }
        }
    }

    nonisolated private static func digest(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try? handle.read(upToCount: 8 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// The background URL session the downloads run in: a 3.5 GB file keeps downloading after the person leaves
/// the app, and its events arrive when the app next creates the session.
private final class LocalModelDownloads: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    /// The share last passed on, per model: progress goes to the page in steps of half a percent.
    private var reported: [String: Double] = [:]
    private let lock = NSLock()
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: (Bundle.main.bundleIdentifier ?? "pallas") + ".local-models")
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    func restore(_ found: @escaping @MainActor ([String: Double]) -> Void) {
        session.getAllTasks { tasks in
            var running: [String: Double] = [:]
            for task in tasks where task.state == .running {
                if let id = task.taskDescription { running[id] = task.progress.fractionCompleted }
            }
            Task { @MainActor in found(running) }
        }
    }

    func start(_ spec: LocalModelSpec, resume: Data?) {
        lock.withLock { reported[spec.id] = nil }
        let task = resume.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: spec.url)
        task.taskDescription = spec.id
        task.countOfBytesClientExpectsToReceive = spec.bytes
        task.resume()
    }

    func cancel(_ spec: LocalModelSpec) {
        session.getAllTasks { tasks in tasks.filter { $0.taskDescription == spec.id }.forEach { $0.cancel() } }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = downloadTask.taskDescription, let spec = LocalModelSpec.named(id) else { return }
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : spec.bytes
        let fraction = min(1, Double(totalBytesWritten) / Double(total))
        let due = lock.withLock {
            guard fraction - (reported[id] ?? -1) >= 0.005 else { return false }
            reported[id] = fraction
            return true
        }
        if due { Task { @MainActor in LocalModels.shared.progressed(id, fraction) } }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription else { return }
        if let status = (downloadTask.response as? HTTPURLResponse)?.statusCode, status != 200 {
            let error = HostError(String(localized: "下载失败（\(status)）"), code: "local_model_download")
            Task { @MainActor in LocalModels.shared.failed(id, error, resume: nil) }
            return
        }
        // The file at `location` is gone once this returns: move it now.
        let kept = LocalModels.folder.appending(path: id + ".download")
        do {
            try FileManager.default.createDirectory(at: LocalModels.folder, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: kept)
            try FileManager.default.moveItem(at: location, to: kept)
            Task { @MainActor in LocalModels.shared.downloaded(id, at: kept) }
        } catch {
            Task { @MainActor in LocalModels.shared.failed(id, error, resume: nil) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let id = task.taskDescription else { return }
        let resume = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        Task { @MainActor in LocalModels.shared.failed(id, error, resume: resume) }
    }
}

// MARK: - The server

/// llama.cpp's server for one model at a time, on its own thread inside the app. Started when the engine asks
/// before a request to the route (`localModelRequest`), stopped when the app leaves the screen (iOS gives no GPU
/// time in the background, and the memory is better given back) or another model is wanted.
@MainActor
final class LocalModelServer {
    static let shared = LocalModelServer()
    nonisolated static let route = "on-device"
    nonisolated static let keyRef = "PALLAS_ON_DEVICE_KEY"
    /// The context llama.cpp runs with; local-lite.cjs cuts the history to it.
    static let contextTokens = 32768

    private typealias Serve = @convention(c) (Int32, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32
    private typealias Stop = @convention(c) () -> Void
    private var entry: (serve: Serve, stop: Stop)?

    /// Loopback only; the key keeps other apps on the device from using the model.
    private(set) var port: Int
    let key: String
    private var loaded: String?
    private var ready = false
    private var running = false
    private var exits: [CheckedContinuation<Void, Never>] = []
    private var lastExit: Int32 = 0
    private var queue: Task<String?, Never>?
    /// Counts the server's starts; each one begins with nothing read (the engine sends a short history then).
    private(set) var epoch = 0

    private init() {
        let defaults = UserDefaults.standard
        port = defaults.integer(forKey: "localModelPort") > 0 ? defaults.integer(forKey: "localModelPort") : 47_811
        if let saved = defaults.string(forKey: "localModelKey"), saved.count >= 32 { key = saved }
        else {
            key = (0..<24).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
            defaults.set(key, forKey: "localModelKey")
        }
        #if canImport(UIKit)
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await LocalModelServer.shared.stop() }
        }
        center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await LocalModelServer.shared.stop() }
        }
        #endif
    }

    var baseURL: String { "http://127.0.0.1:\(port)/v1" }

    /// The engine's request before it talks to the model: nil once `id` is loaded, else what to tell the person.
    func ensure(_ id: String) async -> String? {
        let previous = queue
        let task = Task { () -> String? in
            _ = await previous?.value
            return await self.load(id)
        }
        queue = task
        return await task.value
    }

    func unload(_ id: String) async {
        if loaded == id { await stop() }
    }

    private func load(_ id: String) async -> String? {
        #if canImport(UIKit)
        guard UIApplication.shared.applicationState != .background else {
            return String(localized: "本机模型只能在 Pallas 开着的时候用，打开 App 再发一次。")
        }
        #endif
        guard let spec = LocalModelSpec.named(id) else { return String(localized: "没有这个本机模型。") }
        guard LocalModels.shared.phase(spec) == .ready else {
            return String(localized: "「\(spec.name)」还没下载，去设置 › 模型 › 本机模型下载。")
        }
        if loaded == id && ready && running { return nil }
        await stop()
        if let refusal = memoryRefusal(spec) { return refusal }
        do {
            try await start(spec)
            return nil
        } catch {
            await stop()
            return error.localizedDescription
        }
    }

    /// iPhones map the weights and pay only for the rest; the iPad's Metal buffers wire the mapped weights, and
    /// its reported limit (8 GB on an iPad Pro M4) is about 1.8 GB more than it lets an app use (probe of 12-05).
    private func memoryRefusal(_ spec: LocalModelSpec) -> String? {
        let reported = Int64(os_proc_available_memory())
        guard reported > 0 else { return nil }  // no figure (a Mac): let it try
        var available = reported
        var need = spec.working
        #if canImport(UIKit)
        if UIDevice.current.userInterfaceIdiom == .pad {
            available -= 1_792 << 20
            need = spec.total
        }
        #endif
        guard available < need + (384 << 20) else { return nil }
        return String(localized: "内存不够运行「\(spec.name)」，关掉其他 App 再试，或者换小一点的模型。")
    }

    private func symbols() throws -> (serve: Serve, stop: Stop) {
        if let entry { return entry }
        guard let frameworks = Bundle.main.privateFrameworksURL,
              let handle = dlopen(frameworks.appending(path: "LlamaServer.framework/LlamaServer").path, RTLD_NOW | RTLD_LOCAL),
              let serve = dlsym(handle, "pallas_llama_serve"), let stop = dlsym(handle, "pallas_llama_stop") else {
            throw HostError(String(localized: "这个版本没有带本机模型的运行库。"), code: "local_model_runtime")
        }
        let found = (serve: unsafeBitCast(serve, to: Serve.self), stop: unsafeBitCast(stop, to: Stop.self))
        entry = found
        return found
    }

    private static let log = URL.cachesDirectory.appending(path: "local-model.log")

    private func start(_ spec: LocalModelSpec) async throws {
        let entry = try symbols()
        // The run before stays next to it (the app leaving the screen ends a run, and that one is often the question).
        let previous = Self.log.deletingPathExtension().appendingPathExtension("1.log")
        try? FileManager.default.removeItem(at: previous)
        try? FileManager.default.moveItem(at: Self.log, to: previous)
        let arguments = ["llama-server", "-m", LocalModels.path(spec).path, "--alias", spec.id,
                         "--host", "127.0.0.1", "--port", String(port), "--api-key", key,
                         "-c", String(Self.contextTokens), "-np", "1", "-ngl", "99", "-fa", "on",
                         "-ctk", "q8_0", "-ctv", "q8_0", "--cache-ram", "0", "--jinja", "--reasoning", "on",
                         "--no-webui", "--temp", "1.0", "--top-p", "0.95", "--top-k", "0", "--min-p", "0",
                         "--log-file", Self.log.path]
        running = true
        ready = false
        loaded = spec.id
        let serve = entry.serve
        let thread = Thread {
            var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
            let code = argv.withUnsafeMutableBufferPointer { serve(Int32(arguments.count), $0.baseAddress) }
            argv.forEach { free($0) }
            Task { @MainActor in LocalModelServer.shared.exited(code) }
        }
        thread.name = "LlamaServer"
        thread.stackSize = 16 << 20
        thread.qualityOfService = .userInitiated
        thread.start()
        // /health answers 503 while the model loads and 200 once it is ready.
        let health = URL(string: "http://127.0.0.1:\(port)/health")!
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline {
            guard running else { break }
            var request = URLRequest(url: health)
            request.timeoutInterval = 2
            if let (_, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                ready = true
                epoch += 1
                return
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw HostError(String(localized: "本机模型没能启动，请再试一次。"), code: "local_model_start")
    }

    private func exited(_ code: Int32) {
        running = false
        ready = false
        loaded = nil
        lastExit = code
        let waiting = exits
        exits.removeAll()
        waiting.forEach { $0.resume() }
    }

    /// Stops the server and waits for its thread to end. Its stop handler is set only once the model has
    /// loaded (pallas_llama.cpp), so a server still loading is stopped right after it gets there.
    func stop() async {
        guard running else { return }
        if !ready {
            let deadline = Date().addingTimeInterval(120)
            while running && !ready && Date() < deadline { try? await Task.sleep(for: .milliseconds(100)) }
            // Still loading after two minutes: stopping now could call a handler that is not there yet.
            guard running, ready else { return }
        }
        entry?.stop()
        await withCheckedContinuation { exits.append($0) }
    }
}

// MARK: - The engine's route

/// The route `on-device` in the engine's `llm-pi-ai` settings: present while a model is downloaded.
@MainActor
enum LocalModelChannel {
    private static let namespace = "llm-pi-ai"
    private static var pushed: [ObjectIdentifier: String] = [:]

    nonisolated static func owns(route id: String, profile: Object?) -> Bool {
        id == LocalModelServer.route && profile?["apiKeyEnv"] as? String == LocalModelServer.keyRef
    }

    /// The window declared to the engine is larger than llama.cpp's: the engine's compaction needs room it
    /// does not have at 32K, and local-lite.cjs cuts each request to fit instead.
    static func profile(_ models: [LocalModelSpec], baseURL: String) -> Object {
        ["displayName": String(localized: "本机模型"), "api": "openai-completions", "baseURL": baseURL,
         "apiKeyEnv": LocalModelServer.keyRef, "reasoning": "off",
         // llama.cpp ignores reasoning_effort for Spark (it thought 400 tokens at "low" and at "none"); only the
         // chat template's enable_thinking turns thinking on or off. Off by default: on the iPad the 1.7B model
         // writes 40 tokens a second, so a few hundred tokens of thinking cost every reply 5–10 s.
         "compat": ["supportsStore": false, "supportsDeveloperRole": false, "thinkingFormat": "qwen-chat-template",
                    "maxTokensField": "max_tokens"] as Object,
         "models": models.map { spec in
             ["id": spec.id, "name": spec.name, "contextWindow": 262_144, "maxTokens": 6144, "input": ["text"],
              "reasoningEfforts": ["off": "off", "high": "high"]] as Object
         }]
    }

    @discardableResult
    static func sync(to host: Harness, described cachedDescribed: Object? = nil) async throws -> Bool {
        let described: Object
        if let cachedDescribed { described = cachedDescribed }
        else { described = try await host.rpc("settings/describe", args: [:]) }
        guard described["writable"] as? Bool == true,
              let section = (described["namespaces"] as? [Object])?.first(where: { $0["ns"] as? String == namespace }),
              let revision = section["revision"] as? Int else { return false }
        let route = LocalModelServer.route
        let current = ((section["value"] as? Object)?["providers"] as? Object)?[route] as? Object
        let id = ObjectIdentifier(host)
        let server = LocalModelServer.shared
        let models = LocalModels.shared.ready
        if !models.isEmpty {
            if pushed[id] != server.key {
                _ = try await host.rpcValue("credentials/set", args: ["ref": LocalModelServer.keyRef, "value": server.key])
                pushed[id] = server.key
            }
            let desired = profile(models, baseURL: server.baseURL)
            if let current, desired.allSatisfy({ field, value in (current[field] as? NSObject)?.isEqual(value) == true }) { return false }
            _ = try await host.rpcValue("settings/mutate", args: ["ns": namespace, "expectedRevision": revision,
                                                                  "ops": [["op": "set", "path": ["providers", route], "value": desired]]])
            return true
        } else {
            pushed[id] = nil
            guard owns(route: route, profile: current) else { return false }
            _ = try await host.rpcValue("settings/mutate", args: ["ns": namespace, "expectedRevision": revision,
                                                                  "ops": [["op": "unset", "path": ["providers", route]]]])
            _ = try? await host.rpcValue("credentials/unset", args: ["ref": LocalModelServer.keyRef])
            return true
        }
    }
}
