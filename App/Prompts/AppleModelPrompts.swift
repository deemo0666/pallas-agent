import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Everything this app asks Apple's on-device model (AppleModel.swift), in one place. Titles of
/// conversations come from the engine instead (Embedded/engine/apple-model.cjs). The
/// on-device probe measures these same words, so run it after a change.
enum AppleModelPrompts {
    // MARK: The one line of a finished task's notification

    static let summaryInstructions = """
    You write the one line a lock-screen notification shows when an assistant has finished a task. \
    Say what was done or found, keeping the one most important number, date or name. \
    Write in the language of the assistant's reply. At most 30 characters in Chinese, or 8 words in English. \
    Output plain text only, starting straight with the summary and omitting trailing punctuation.
    """
    static let summaryInput = "The assistant's reply:\n\n"


    // MARK: Starter ideas on the empty chat

    /// `examples`: "chip|request" lines in the interface language, to set the style.
    static func starterIdeas(examples: [String], language: String) -> String {
        let name = Locale(identifier: "en").localizedString(forIdentifier: language) ?? "Simplified Chinese"
        return """
        You write four short starter requests for a personal assistant app on the user's iPhone. \
        The assistant can add calendar events and reminders, run timed or daily tasks, read and organize \
        files in folders the user authorized, open and operate apps on the phone, search the web, check \
        the weather, and run tasks on the user's paired computer.
        Make each idea fit the moment you are given (time of day, weekday, month). At most two may lean on \
        the recent conversation titles, and only on an everyday interest such as cooking, travel, sports, \
        reading or learning, named in general words. They show on screen where others may see them, so never \
        mention a person, family member or who something is for, a place name, phone number, address, \
        account, work document, money, bills, health, or relationships. Four different kinds.
        Reply with exactly four lines and nothing else, each as: kind|chip|request
        kind is one of: calendar, reminder, folder, app, web, weather, computer
        chip: a short label of 2 to 5 words (at most 10 characters in Chinese, Japanese or Korean)
        request: the whole request in one sentence, as the user would type it (at most 30 characters in Chinese, Japanese or Korean)
        Write chip and request in \(name). The style, in that language (do not repeat these):
        \(examples.joined(separator: "\n"))
        """
    }
}


#if canImport(FoundationModels)
extension StarterIdeas {
    @available(iOS 26.0, *)
    @Generable
    enum Kind: String, CaseIterable {
        case calendar, reminder, folder, app, web, weather, computer
    }

    @available(iOS 26.0, *)
    @Generable
    struct Idea {
        var kind: Kind
        @Guide(description: "The whole request in one specific sentence, in the requested language, as the user would type it")
        var request: String
        @Guide(description: "That request shortened to a few words, keeping what is specific about it; never just the kind")
        var chip: String
    }

    @available(iOS 26.0, *)
    @Generable
    struct IdeaSet {
        @Guide(description: "Four ideas of different kinds", .count(4))
        var ideas: [Idea]
    }

}
#endif

extension AppleModelPrompts {
    static func starterInput(moment: String, topics: [String]) -> String {
        var lines = ["Now: \(moment)"]
        if !topics.isEmpty { lines.append("Recent conversation titles (themes only): " + topics.joined(separator: "; ")) }
        return lines.joined(separator: "\n")
    }
}
