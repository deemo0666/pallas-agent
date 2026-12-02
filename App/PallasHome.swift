import SwiftUI

/// The name Pallas goes by, which the person may change on its page (「Pallas」 until they do).
enum PallasName {
    static let key = "pallasName"
    static var current: String {
        let name = (UserDefaults.standard.string(forKey: key) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Pallas" : name
    }
}

