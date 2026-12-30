import CryptoKit
import SwiftUI

/// This phone's sort order for one host's conversations. Pins live
/// on the host (`workspace/pinSession`); [legacyPins] are the ones this phone
/// kept before, moved to the host once.
@MainActor
final class HostFolderLibrary: ObservableObject {
    private struct Layout: Codable {
        var folders: [ConversationFolder] = []
        var membership: [String: UUID] = [:]
        var pinned = Set<String>()
        var byCreation = false
    }

    @Published private var layout = Layout()
    @Published var issue: String?
    private let key: String
    private let defaults: UserDefaults

    init(scope: String, defaults: UserDefaults = .standard) {
        key = Self.key(scope)
        self.defaults = defaults
        do { layout = try read() } catch { issue = String(localized: "无法读取这台设备的对话整理记录。") }
    }

    private static func key(_ scope: String) -> String {
        "host-session-layout-" + Data(SHA256.hash(data: Data(scope.utf8))).base64EncodedString()
    }
    static func forget(_ scope: String) {
        let key = key(scope)
        UserDefaults.standard.removeObject(forKey: key)
        UserDefaults.standard.removeObject(forKey: key + ".damaged")
    }

    var byCreation: Bool { layout.byCreation }
    var legacyPins: Set<String> { layout.pinned }

    private func read() throws -> Layout {
        guard let data = defaults.data(forKey: key) else { return Layout() }
        return try JSONDecoder().decode(Layout.self, from: data)
    }

    private func write(_ change: (inout Layout) throws -> Void) throws {
        var updated: Layout
        do { updated = try read() }
        catch {
            if let original = defaults.data(forKey: key), defaults.data(forKey: key + ".damaged") == nil {
                defaults.set(original, forKey: key + ".damaged")
            }
            updated = layout
        }
        try change(&updated)
        defaults.set(try JSONEncoder().encode(updated), forKey: key)
        layout = updated
        issue = nil
    }

    private func update(_ change: (inout Layout) throws -> Void) {
        do { try write(change) } catch { issue = error.localizedDescription }
    }

    func setPinned(_ ids: Set<String>, _ pinned: Bool) {
        update { if pinned { $0.pinned.formUnion(ids) } else { $0.pinned.subtract(ids) } }
    }

    func forgetDeleted(_ ids: Set<String>) throws {
        try write {
            $0.pinned.subtract(ids)
            for id in ids { $0.membership.removeValue(forKey: id) }
        }
    }

    func sortByCreation(_ value: Bool) { update { $0.byCreation = value } }
}
