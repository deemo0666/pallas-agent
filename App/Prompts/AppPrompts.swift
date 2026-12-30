import Foundation

/// What the app itself sends a model outside a tool's reply: sentences it puts in the chat as the
/// person's message, and the image check of a 第三方接入 model. Those in the chat are in the person's
/// language, since they show there as theirs.
///
/// Elsewhere in this folder: ToolErrors (what tools say when they fail), AppleModelPrompts (Apple's
/// on-device model), and the prompt files of features this build may not have.
/// The engine's prompts: Embedded/engine/prompts/ (index.cjs lists them).
enum AppPrompts {
    static let registrationPending = "Registration was not confirmed within eight seconds."
    static let closedMessageForm = "The user closed the form without sending."
    static let savedMailDraft = "The user saved the email as a draft; it was not sent."
    static var continueChat: String { String(localized: "继续") }

    // MARK: Sent as the person's message

    static func reply(_ text: String, quoting excerpt: String?) -> String {
        guard let excerpt else { return text }
        let lines = excerpt.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines)
        let quoted = lines.map { "> " + $0 }.joined(separator: "\n")
        return text.isEmpty ? quoted : quoted + "\n\n" + text
    }

    /// A message `reply(_:quoting:)` wrote, taken apart: what it quotes and the person's own words. Nil for any other.
    static func replyParts(in text: String) -> (quote: String, words: String)? {
        guard text.hasPrefix(">") else { return nil }
        let lines = text.components(separatedBy: "\n")
        let quoted = lines.prefix { $0.hasPrefix("> ") || $0 == ">" }
        guard !quoted.isEmpty, lines.count > quoted.count + 1, lines[quoted.count].isEmpty else { return nil }
        let words = lines[(quoted.count + 1)...].joined(separator: "\n")
        guard words.contains(where: { !$0.isWhitespace }) else { return nil }
        return (quoted.map { String($0.dropFirst($0 == ">" ? 1 : 2)) }.joined(separator: "\n"), words)
    }


    /// 带回主对话: a side conversation's reply, put into the main conversation as the person's message.
    /// Marked like an interactive app's message, so the chat can show it as a card (`sideChatNote(in:)`).
    static func bringBack(title: String, reply: String) -> String {
        sideChatOpen + title.replacingOccurrences(of: "\"", with: "'") + "\">\n"
            + String(localized: "从对话「\(title)」带回：") + "\n\n" + reply + "\n" + sideChatClose
    }
    static let sideChatOpen = "<side-chat title=\"", sideChatClose = "</side-chat>"

    /// The title and the text of a message `bringBack` wrote, or nil for any other message.
    static func sideChatNote(in text: String) -> (title: String, text: String)? {
        guard text.hasPrefix(sideChatOpen), text.hasSuffix(sideChatClose),
              let titleEnd = text.range(of: "\">\n", range: text.index(text.startIndex, offsetBy: sideChatOpen.count)..<text.endIndex) else { return nil }
        let title = String(text[text.index(text.startIndex, offsetBy: sideChatOpen.count)..<titleEnd.lowerBound])
        var body = String(text[titleEnd.upperBound..<text.index(text.endIndex, offsetBy: -sideChatClose.count)])
        // `bringBack` writes a lead line for the model, a blank line, then the reply: the card shows the reply.
        if let gap = body.range(of: "\n\n") { body = String(body[gap.upperBound...]) }
        return (title, body.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// A conversation picked up again in a new chat, with its transcript attached (conversation.md).
    static var continueFromAttachment: String { String(localized: "接着附件里这段对话聊：") }


    // MARK: The image check of a 第三方接入 model

    /// The answer exists only in the picture: five random digits.
    static let imageProbe = "Read the five digits. Reply only with the digits."
    static let imageProbeInstructions = "Read the supplied test image."
}


// The Bonjour service catalog is returned by lan_services.types.
extension BonjourCatalog {
    static let entries: [Entry] = {
        var entries: [Entry] = []
        entries.append(.init(type: "_ictrl._tcp", category: "remote-control", summary: "Remote-control services (iControl and similar)", browseOnly: false))
        return entries + rest
    }()

    private static let rest: [Entry] = [
        .init(type: "_remoted._tcp", category: "apple-devices", summary: "Apple remote device services", browseOnly: false),
        .init(type: "_hap._tcp", category: "smart-home", summary: "HomeKit accessories on IP", browseOnly: false),
        .init(type: "_matter._tcp", category: "smart-home", summary: "Commissioned Matter devices", browseOnly: false),
        .init(type: "_matterc._udp", category: "smart-home", summary: "Matter devices waiting to be commissioned", browseOnly: true),
        .init(type: "_hue._tcp", category: "smart-home", summary: "Philips Hue bridges", browseOnly: false),
        .init(type: "_airplay._tcp", category: "media", summary: "AirPlay receivers (Apple TV, smart TVs, speakers)", browseOnly: false),
        .init(type: "_googlecast._tcp", category: "media", summary: "Google Cast devices", browseOnly: false),
        .init(type: "_raop._tcp", category: "media", summary: "AirPlay audio receivers", browseOnly: false),
        .init(type: "_spotify-connect._tcp", category: "media", summary: "Spotify Connect speakers", browseOnly: false),
        .init(type: "_daap._tcp", category: "media", summary: "Shared music libraries (DAAP)", browseOnly: false),
        .init(type: "_dpap._tcp", category: "media", summary: "Shared photo libraries (DPAP)", browseOnly: false),
        .init(type: "_companion-link._tcp", category: "media", summary: "Apple devices offering Companion Link (remote, handoff)", browseOnly: false),
        .init(type: "_ipp._tcp", category: "printing", summary: "IPP printers", browseOnly: false),
        .init(type: "_ipps._tcp", category: "printing", summary: "IPP printers over TLS", browseOnly: false),
        .init(type: "_printer._tcp", category: "printing", summary: "LPD printers", browseOnly: false),
        .init(type: "_uscan._tcp", category: "printing", summary: "eSCL scanners", browseOnly: false),
        .init(type: "_scanner._tcp", category: "printing", summary: "Network scanners", browseOnly: false),
        .init(type: "_smb._tcp", category: "file-sharing", summary: "SMB file shares (Windows, macOS, NAS)", browseOnly: false),
        .init(type: "_afpovertcp._tcp", category: "file-sharing", summary: "AFP file shares", browseOnly: false),
        .init(type: "_nfs._tcp", category: "file-sharing", summary: "NFS exports", browseOnly: false),
        .init(type: "_webdav._tcp", category: "file-sharing", summary: "WebDAV servers", browseOnly: false),
        .init(type: "_http._tcp", category: "general", summary: "Web servers and device admin pages", browseOnly: false),
        .init(type: "_https._tcp", category: "general", summary: "Web servers over TLS", browseOnly: false),
        .init(type: "_ssh._tcp", category: "general", summary: "SSH servers", browseOnly: false),
        .init(type: "_sftp-ssh._tcp", category: "general", summary: "SFTP servers", browseOnly: false),
        .init(type: "_workstation._tcp", category: "general", summary: "Computers announcing themselves on the network", browseOnly: false),
    ]
}
