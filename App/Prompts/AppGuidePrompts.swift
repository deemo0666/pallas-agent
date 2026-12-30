import Foundation

/// What the model reads when it asks what this app can do and where something is (`app_guide`, Embedded/engine/app-guide.cjs).
/// Pages and buttons by the names on screen, in the interface's language; the settings are the ones 搜索设置 knows
/// (`SettingsSpot`), so a page that moves there moves here too. English around them, as in every prompt.
@MainActor
enum AppGuidePrompts {
    /// One thing the app has: its name on screen, the way there, what it is for and how it stands now.
    private struct Thing {
        let name: String
        let path: [String]
        let what: String
        var now: String?
        var line: String { "- \(name) (\(path.joined(separator: " → "))): \(what)" + (now.map { " Now: \($0)." } ?? "") }
    }

    static func text() -> String {
        """
        What Pallas Agent on this \(DeviceKind.name) has, by the names on the person's screen. "→" is the way there. Answer their question from it in a sentence or two, in their words; never read this list out. Say the way and stop there: what a page looks like, or how its controls work, is not here, so do not describe it. If something is not here and none of your tools does it, say that you do not know of it in this app.

        ## What it can do
        \(things.map(\.line).joined(separator: "\n"))

        ## Buttons of the main conversation
        \(buttons.joined(separator: "\n"))

        ## Outside the app
        \(outside.joined(separator: "\n"))

        ## Settings
        \(SettingsSpot.all.filter { $0.target != .guide }.map { "- " + way($0) }.joined(separator: "\n"))
        \(String(localized: "小教程")) shows the person the main things in three short steps. They open it under \(SettingsSpot.place(.guide)).
        """
    }

    /// The way to a setting. 搜索设置 calls Pallas's page 「Pallas」; here it has the one name used above.
    static func way(_ spot: SettingsSpot) -> String {
        let path = spot.path.first == "Pallas" ? page + spot.path.dropFirst() : spot.path
        return (path + [spot.title]).joined(separator: " → ")
    }

    private static let drawer = String(localized: "对话列表")
    private static let page = [String(localized: "设置"), String(localized: "能力")]

    private static var things: [Thing] {
        var all: [Thing] = []
        all.append(Thing(name: Ability.devices.title, path: page, what: "connect their Mac, or a server over SSH, and work on it from here."))
        let mail = MailAccounts.shared.accounts.count
        all += [
            Thing(name: Ability.browser.title, path: page, what: "your own web browser; they can open it too, and sign in where you need it."),
            Thing(name: Ability.extensions.title, path: page, what: "plugins and skills. Manage MCP servers and their sign-ins in Settings › Permissions › MCP. Skills are added there from a link, pasted text, a file or a folder. You can also add, sign in to and remove MCP servers, and add skills from a link or the workspace or write them yourself, in the chat."),
            Thing(name: String(localized: "日历与邮箱"), path: [String(localized: "设置"), String(localized: "权限")], what: "calendar, reminders, contacts, and mail accounts you may read and send from.",
                  now: mail == 0 ? "no mail account connected" : "\(mail) mail account\(mail == 1 ? "" : "s") connected"),
            Thing(name: String(localized: "自动化"), path: [String(localized: "任务")], what: "work you do by yourself at a set time. They write what they want at the foot of its list, or ask you in the chat. Its page shows what each run found, turns it off and on again, and takes what they want done differently."),
            Thing(name: String(localized: "资料库"), path: [drawer], what: "the files you made for them."),
        ]
        all.append(Thing(name: String(localized: "权限"), path: [String(localized: "设置")],
                         what: "what goes ahead without asking them, one choice for every conversation. Under \(String(localized: "自动允许")) two switches let commands, and paying, deleting and signing in, go ahead as well.",
                         now: "commands \(PermissionSettings.autoCommands ? "on" : "off"), paying, deleting and signing in \(PermissionSettings.autoSerious ? "on" : "off")"))
        return all
    }


    private static var outside: [String] {
        var controls = [String(localized: "问 Pallas")]
        var widgets = [String(localized: "最近一件事")]
        if #available(iOS 26, *) { widgets.append(String(localized: "问 Pallas")) }
        return ["- Widgets for the Home Screen and the Lock Screen, added as any other app's: \(widgets.joined(separator: ", ")).",
                "- Controls for Control Center: \(controls.joined(separator: ", ")).",
                "- Siri and the Shortcuts app: by the app's name, ask it to do something (in the main conversation unless another is chosen), begin a new conversation, open one, or hear the latest result.",
                "- What is under way shows on the Lock Screen while it runs."]
    }

    private static var buttons: [String] {
        var all = ["- Top left, three lines: \(drawer), with \(String(localized: "资料库")) and \(String(localized: "设置")) at its foot."]
        all += ["- Top right, a checklist: \(String(localized: "任务")), with what waits on them, what is under way, and what has not begun (kept for later, stopped, or suggested by you), each with a button to begin. A field at its foot takes something for you to do, now or later. Beside it \(String(localized: "自动化")) and what is finished, which can be searched. A task's page shows how it was done and its whole result, and takes what they want changed.",
                "- + in the message field: send pictures, videos, files or a photo they take."]
        if VoiceRecorder.supported {
            all.append("- The microphone in the message field: a tap writes down what they say. Held down, it changes the field to \(String(localized: "按住说话")).")
        }
        all += ["- A message held down: \(String(localized: "回复")), \(String(localized: "复制")), \(String(localized: "选择文字")), \(String(localized: "分享")) and more. Swiped to the right: reply to it."]
        return all
    }
}
