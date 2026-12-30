import Foundation
import SwiftUI

struct LocalTurn: Identifiable, Codable {
    var id = UUID()
    let outgoing: Bool
    var text: String
    var transcript: String?
    var thinking: String?
    var steps: [ChatStep]?
    var images: [HostImage]?
}

struct ConversationFolder: Identifiable, Codable {
    var id = UUID()
    var name: String
    var symbol: String?
    var color: String?
    var collapsed: Bool?
}
