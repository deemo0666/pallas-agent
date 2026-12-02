import Foundation
import Network

// Bonjour (mDNS / DNS-SD) for the app and for the model. Programs in the Linux guest and the
// engine only have plain sockets, and iOS lets no app send multicast without an entitlement
// Apple grants on request, so the app does the Bonjour work with Network.framework and hands
// out plain TCP on loopback: 127.0.0.1:<port> for the engine, 10.0.2.2:<port> inside Linux.

/// The service types this build may browse and publish. iOS accepts only those in Info.plist
/// `NSBonjourServices`; `entries` describes each for the model.
enum BonjourCatalog {
    struct Entry { let type: String; let category: String; let summary: String; let browseOnly: Bool }

    /// Computers running the Pallas Agent pairing plugin (`Tools/HostPairing/advertise.js`).
    static let pallasHost = "_pallas-host._tcp"


    static var categories: [String] { Array(Set(entries.map(\.category))).sorted() + ["other"] }

    /// What Info.plist declares, in its order.
    static var declared: [String] {
        ((Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String]) ?? []).map(normalize)
    }

    static func normalize(_ type: String) -> String {
        var text = type.trimmingCharacters(in: .whitespaces).lowercased()
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// `_name._tcp` or `_name._udp`, name 1–62 letters, digits or `-`, not starting or ending with `-`.
    static func wellFormed(_ type: String) -> Bool {
        type.range(of: #"^_[a-z0-9]([a-z0-9-]{0,60}[a-z0-9])?\._(tcp|udp)$"#, options: .regularExpression) != nil
    }

    static func entry(_ type: String) -> Entry? { entries.first { $0.type == type } }
}

/// A failure the model reads: a fixed code and an English sentence that says what to do next.
struct LanError: Error {
    let code: String
    let message: String
    init(_ code: String, _ message: String) { self.code = code; self.message = message }
}

/// One service a browse saw.
struct LanService: Sendable {
    let name: String
    let type: String
    let domain: String
    let txt: [String: String]
    let interfaces: [NWInterface]
    let endpoint: NWEndpoint
}

enum LanBrowse {
    static func isPeerToPeer(_ interface: NWInterface) -> Bool {
        interface.name.hasPrefix("awdl") || interface.name.hasPrefix("llw")
    }

    static func describe(_ interface: NWInterface) -> [String: Any] {
        let kind: String
        switch interface.type {
        case .wifi: kind = "wifi"
        case .wiredEthernet: kind = "wired"
        case .cellular: kind = "cellular"
        case .loopback: kind = "loopback"
        case .other: kind = "other"
        @unknown default: kind = "unknown"
        }
        return ["name": interface.name, "type": kind, "peer_to_peer": isPeerToPeer(interface)]
    }

    /// Why Network.framework refused, as the model's error code.
    static func refusal(_ error: NWError, path: NWPath? = nil) -> LanError? {
        var denied = path?.unsatisfiedReason == .localNetworkDenied
        if case .dns(let code) = error, code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) {
            denied = true
        }
        guard denied else { return nil }
        #if os(macOS)
        return LanError.macPermission
        #else
        return LanError.iosPermission
        #endif
    }

    /// Everything seen on `type` within `seconds`, sorted by name.
    static func browse(type: String, domain: String = "local.", seconds: Double, peerToPeerOnly: Bool = false) async throws -> (services: [LanService], warning: String?) {
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: domain), using: parameters)
        let once = Once<(services: [LanService], warning: String?)>()
        var warning: String?
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                once.set(continuation)
                browser.stateUpdateHandler = { state in
                    switch state {
                    case .failed(let error):
                        once.finish(.failure(refusal(error) ?? LanError.browseFailed))
                        browser.cancel()
                    case .waiting(let error):
                        if let denied = refusal(error) { once.finish(.failure(denied)); browser.cancel() }
                        else { warning = "browser reported: \(error.debugDescription)" }
                    default: break
                    }
                }
                browser.start(queue: LanQueue.queue)
                LanQueue.queue.asyncAfter(deadline: .now() + seconds) {
                    let services = browser.browseResults.compactMap { result -> LanService? in
                        guard case let .service(name, type, domain, _) = result.endpoint else { return nil }
                        var txt: [String: String] = [:]
                        if case let .bonjour(record) = result.metadata {
                            for (key, entry) in record.dictionary { txt[key] = entry }
                        }
                        let interfaces = Array(result.interfaces)
                        if peerToPeerOnly && !interfaces.contains(where: isPeerToPeer) { return nil }
                        return LanService(name: name, type: type, domain: domain, txt: txt, interfaces: interfaces, endpoint: result.endpoint)
                    }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                    once.finish(.success((services, warning)))
                    browser.cancel()
                }
            }
        } onCancel: {
            browser.cancel()
            once.finish(.failure(CancellationError()))
        }
    }

    /// TCP parameters for reaching a found service, pinned to `interface` when given.
    static func tcp(interface: NWInterface? = nil, ipv4: Bool = false) -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        if let interface { parameters.requiredInterface = interface }
        if ipv4, let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        return parameters
    }

    /// Connects once and reports the path, then closes again.
    static func connectOnce(to endpoint: NWEndpoint, parameters: NWParameters, seconds: Double) async throws -> NWPath {
        let connection = NWConnection(to: endpoint, using: parameters)
        let once = Once<NWPath>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                once.set(continuation)
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if let path = connection.currentPath { once.finish(.success(path)) }
                        else { once.finish(.failure(LanError.missingPath)) }
                        connection.cancel()
                    case .failed(let error):
                        once.finish(.failure(refusal(error, path: connection.currentPath) ?? LanError.connectionFailed))
                        connection.cancel()
                    case .waiting(let error):
                        if let denied = refusal(error, path: connection.currentPath) { once.finish(.failure(denied)); connection.cancel() }
                    default: break
                    }
                }
                connection.start(queue: LanQueue.queue)
                LanQueue.queue.asyncAfter(deadline: .now() + seconds) {
                    once.finish(.failure(LanError.connectionTimeout(Int(seconds))))
                    connection.cancel()
                }
            }
        } onCancel: {
            connection.cancel()
            once.finish(.failure(CancellationError()))
        }
    }

    static func describe(_ path: NWPath) -> [String: Any] {
        var out: [String: Any] = [:]
        if let remote = path.remoteEndpoint { out["remote"] = "\(remote)" }
        if let local = path.localEndpoint { out["local"] = "\(local)" }
        let used = path.availableInterfaces.first
        if let used { out["interface"] = used.name }
        out["uses_peer_to_peer"] = used.map(isPeerToPeer) ?? false
        out["interfaces"] = path.availableInterfaces.map(describe)
        return out
    }
}

enum LanQueue { static let queue = DispatchQueue(label: "lan.bonjour") }

/// Resumes a continuation exactly once, whichever callback gets there first.
final class Once<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var early: Result<T, Error>?
    func set(_ continuation: CheckedContinuation<T, Error>) {
        lock.lock()
        if let early { lock.unlock(); continuation.resume(with: early); return }
        self.continuation = continuation
        lock.unlock()
    }
    func finish(_ result: Result<T, Error>) {
        lock.lock()
        guard early == nil else { lock.unlock(); return }
        early = result
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(with: result)
    }
}

// MARK: - Computers running the pairing plugin

/// A computer the pairing plugin publishes on this network.
struct PallasHost: Identifiable, Equatable {
    let name: String
    /// Its SSH host key fingerprint, as a pairing code carries it.
    let pin: String
    var id: String { pin }
}

enum PallasHostFinder {
    /// Computers that answer `_pallas-host._tcp` now. Empty when local network access is off.
    static func find(seconds: Double = 2) async -> [PallasHost] { await look(seconds: seconds).hosts }

    /// The same, and whether iOS refused the search because 本地网络 is off for this app.
    static func look(seconds: Double = 2) async -> (hosts: [PallasHost], denied: Bool) {
        let found: (services: [LanService], warning: String?)
        do { found = try await LanBrowse.browse(type: BonjourCatalog.pallasHost, seconds: seconds) }
        catch { return ([], (error as? LanError)?.code == "authorization_denied") }
        var seen = Set<String>()
        let hosts = found.services.compactMap { service -> PallasHost? in
            guard service.txt["v"] == "1", let pin = service.txt["pin"], !pin.isEmpty, seen.insert(pin).inserted else { return nil }
            return PallasHost(name: service.name, pin: pin)
        }
        return (hosts, false)
    }

    /// The IPv4 address and port where the computer with this host key answers now, if it is on this network.
    static func locate(pin: String, seconds: Double = 2.5) async -> (address: String, port: Int)? {
        guard let found = try? await LanBrowse.browse(type: BonjourCatalog.pallasHost, seconds: seconds) else { return nil }
        for service in found.services where service.txt["pin"] == pin {
            guard let path = try? await LanBrowse.connectOnce(to: service.endpoint, parameters: LanBrowse.tcp(ipv4: true), seconds: 4),
                  case let .hostPort(host, port)? = path.remoteEndpoint, case let .ipv4(address) = host else { continue }
            return (address.rawValue.map(String.init).joined(separator: "."), Int(port.rawValue))
        }
        return nil
    }
}
