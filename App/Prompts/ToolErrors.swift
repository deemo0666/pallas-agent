import Foundation

/// What a tool this app runs tells the model when it fails, and what the person reads for the same
/// failure, side by side, one code per case.
///
/// - The model always gets `code: English sentence`, whatever the interface language: the code says
///   which case it was, the sentence what to do next. The engine's own tools write their errors the
///   same way (`Embedded/engine/*.cjs`).
/// - The chat shows the person's sentence for the code (`person`), in the interface language, under
///   出错原因. A code with no entry here shows what the model got.
/// - `subject` is data both need and nobody translates: the step on the screen, a device's name, a
///   file. It goes after the sentence.
///
/// Add a code here when you add one to a tool. Model-facing wording for whole tools and prompts lives
/// in `Embedded/engine/prompts/` and the other files of `App/Prompts/`.
enum ToolErrors {
    /// The line for the engine: `code: English`, then the subject, then any guidance the error carries
    /// for the model (a stopped navigation's next step).
    static func line(_ error: Error, fallback: String) -> String {
        if error is CancellationError { return fallback.replacingOccurrences(of: "_failed", with: "_cancelled") + ": " + "The request was cancelled; nothing more was done." }
        let host = error as? HostError
        let code = host?.code ?? fallback
        var text = code + ": " + (model(code) ?? model(fallback) ?? internalFailure)
        if let subject = host?.subject, !subject.isEmpty { text += " (" + subject + ")" }
        if let host, host.internalDetail, let detail = host.detail, !detail.isEmpty { text += "\n" + detail }
        return text
    }

    /// The person's sentence for a tool result that is an error line (`code: …`) or an error envelope
    /// (`{"error": {"code": …}}`) with a known code; nil otherwise.
    static func personText(for result: String) -> String? {
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        var code: String?
        if trimmed.hasPrefix("{"), let object = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] {
            code = (object["error"] as? [String: Any])?["code"] as? String
        } else if let match = trimmed.firstMatch(of: /^(?:Error: )?([a-z][a-z0-9_]{2,60}):?(?:\s|$)/) {
            code = String(match.1)
        }
        guard let code else { return nil }
        let subject = trimmed.firstMatch(of: /\(([^()\n]{1,300})\)$/).map { String($0.1) } ?? ""
        return person(code, subject)
    }


    static let internalFailure = "The request could not be completed."
    static let cancellation = "The request was cancelled."

    // MARK: - The model's sentences

    static let awaitingDecision = "The owner has not answered. Stop this turn without retrying. Their decision will resume this request."

    static func model(_ code: String) -> String? {
        switch code {
        case "approval_pending": awaitingDecision
        // iphone_files
        case "folder_access_denied": "Access to that folder was lost. Ask the person to choose the folder again with + in the chat."
        case "folder_not_directory": "That is not a folder. Ask the person to choose a folder."
        case "folder_not_granted": "Use a folder id returned by the folders action; this one is not granted, was revoked or is ambiguous."
        case "folder_invalid_path": "Use a path relative to the granted folder, without symbolic links; list the folder again if it changed."
        case "folder_invalid_action": "Unknown file action. Use one of the actions the tool lists."
        case "folder_invalid_arguments": "Check the action, the relative path and the paging fields."
        case "folder_provider_error": "The app that provides this folder did not answer. Try again later or ask the person to open that app once."
        case "folder_invalid_offset": "That page offset is not valid. Start again from the first page."
        case "folder_not_file": "That is not a regular file."
        case "folder_invalid_workspace": "The workspace folder moved. List the files again."
        case "folder_file_too_large": "That file is larger than 200 MB and cannot be copied into the workspace."
        case "folder_read_failed": "The file could not be read."


        // claude_sessions, claude_desktop
        case "claude_invalid_arguments": "The message is empty or longer than 20,000 characters."
        case "claude_unknown_kind": "Unknown request kind. Use catalog or send."
        case "claude_invalid_action": "Unknown action. Use continue, new_session or new_project."
        case "claude_missing_folder": "new_session needs the project folder (cwd)."
        case "claude_needs_paired_host": "Claude on the computer needs a computer paired by QR code. Tell the person to pair it under My Devices first."
        case "claude_bridge_unavailable": "The Pallas pairing service on the computer needs an update before it can reach the Claude desktop app."
        case "claude_not_installed": "The Claude Code command line was not found on this computer."
        case "claude_session_not_found": "There is no such Claude session on the computer. List the sessions again."
        case "claude_invalid_project_name": "Project names may use only letters, digits, spaces and . _ -"
        case "claude_project_exists": "That project folder already exists. Pick another name or continue in it."
        case "claude_invalid_folder": "There is no such project folder on the computer."
        case "claude_local_disabled": "Connecting to local Claude sessions is off on the computer; the person can turn it on there."
        case "claude_denied": "The person did not allow it; nothing was done on the computer."
        case "claude_confirm_timeout": "Nobody answered in time; nothing was done on the computer."
        case "claude_confirm_unavailable": "Pallas Agent is not in front and notifications are off, so the person could not be asked; nothing was done."
        case "claude_desktop_failed": "Claude could not run on the computer."
        case "claude_connection_lost": "The connection to the computer was lost. Try again."

        // browser_*
        case "browser_invalid_url": "Only full http:// or https:// addresses can be opened."
        case "browser_load_failed": "The page did not load."
        case "browser_timeout": "The page took more than 20 seconds to load. Read it to see what loaded."
        case "browser_no_page": "No page is open. Open one with browser_open first."
        case "browser_no_history": "There is no previous page to go back to."
        case "browser_element_missing": "No element on the current page has that number or selector. Read the page again and use a number from that result."
        case "browser_not_field": "That element is not a text field or list. Pick a field from elements."
        case "browser_option_missing": "That list has no option with this text or value. Read the page to see its options."
        case "browser_script_failed": "The script threw an error."
        case "browser_failed": "The browser could not do this."

        // mac_task
        case "mac_no_host": "No computer has been connected yet. Tell the person to connect one under My Devices."
        case "mac_host_unknown": "No connected computer has that name. The connected computers are in parentheses."
        case "mac_host_ambiguous": "More than one computer is connected; name the one to use. The connected computers are in parentheses."
        case "mac_invalid_arguments": "The task is empty or longer than 20,000 characters."
        case "mac_too_many_files": "Send at most 12 files at once."
        case "mac_file_no_path": "A file to send has no path."
        case "mac_file_missing": "A file to send was not found."
        case "mac_file_outside": "Only files in Pallas Agent's own folder can be sent."
        case "mac_host_untrusted": "This computer's identity has not been checked yet. Tell the person to connect it once under My Devices."
        case "mac_denied": "The person did not allow it; nothing was done on the computer."
        case "mac_confirm_timeout": "Nobody answered in time; nothing was done on the computer."
        case "mac_confirm_unavailable": "Pallas Agent is not in front and notifications are off, so the person could not be asked; nothing was done."
        case "mac_unreachable": "The computer could not be reached. It may be off, asleep, or its Pallas service is not running."
        case "mac_upload_failed": "A file could not be sent to the computer."
        case "mac_needs_answer": "The computer's conversation is waiting for an answer from the person. Tell them to answer it in that computer's conversation."
        case "mac_task_failed": "The task on the computer failed."

        default: nil
        }
    }

    // MARK: - The person's sentences

    static func person(_ code: String, _ s: String) -> String? {
        switch code {
        case "approval_pending": String(localized: "等你确认")
        // Codes shared by several tools that answer with `{"error": {"code", "message"}}` (calendar,
        // contacts, messages, email, the local network, shortcuts, phone calls); their message is
        // already English for the model.
        case "invalid_args": String(localized: "调用参数不对，AI 会改了再试。")
        case "authorization_denied": String(localized: "Pallas Agent 没有这项权限，可以在系统设置里打开。")
        case "denied", "declined": String(localized: "你没有允许，什么都没改。")
        case "confirm_timeout": String(localized: "等了太久没有回答，什么都没做。")
        case "confirm_unavailable": String(localized: "Pallas Agent 不在前台，通知也没打开，没法问你。")
        case "not_connected", "auth_failed": String(localized: "这个账号还没连接或需要重新登录，请在设置 › 连接器里连接。")
        case "not_available", "connector_off", "not_allowed", "forbidden": String(localized: "这个功能现在用不了。")
        case "timeout", "no_callback", "folder_request_timeout", "mac_task_timeout": String(localized: "等了太久没有回答，什么都没做。")
        case "mac_task_too_many_files": String(localized: "一次最多发送 12 个文件。")
        case "mac_task_image_unavailable", "plugin_market_unavailable": String(localized: "这个功能现在用不了。")
        case "internal_error", "save_failed", "send_failed", "mail_failed", "shortcut_failed": String(localized: "这一步没有完成。")
        case "not_found": String(localized: "没有找到。")
        case "photos_outside": String(localized: "只能把 Pallas Agent 文件夹里的文件存到照片。")
        case "photos_file_missing": String(localized: "找不到要存的文件。")
        case "photos_unsupported": String(localized: "照片只能存图片和视频。")
        case "photos_save_failed": String(localized: "照片没有收下这些文件，什么都没存。")
        case "not_declared": String(localized: "这个局域网服务类型不在 Pallas Agent 的声明里。")
        case "cancelled", "folder_request_cancelled", "folder_read_cancelled", "mac_task_cancelled", "claude_desktop_cancelled", "lan_request_cancelled", "shortcut_request_cancelled", "apple_data_cancelled", "lan_cancelled", "shortcut_cancelled": String(localized: "已取消。")
        case "folder_access_denied": String(localized: "文件夹授权已失效，请从聊天的＋重新选择。")
        case "folder_not_directory": String(localized: "请选择文件夹。")
        case "folder_not_granted": String(localized: "请用 folders 返回的目录 ID；目录可能未授权、已撤销或同名。")
        case "folder_invalid_path": String(localized: "需要授权目录内的相对路径。")
        case "folder_invalid_action": String(localized: "未知的文件操作。")
        case "folder_invalid_arguments": String(localized: "请检查操作、相对路径及分页参数。")
        case "folder_provider_error": String(localized: "文件提供方未回应。")
        case "folder_invalid_offset": String(localized: "页码无效。")
        case "folder_not_file": String(localized: "请选择普通文件。")
        case "folder_invalid_workspace": String(localized: "文件夹路径已变化。")
        case "folder_file_too_large": String(localized: "文件超过 200 MB，无法复制到工作区。")
        case "folder_read_failed": String(localized: "没能读取这个文件。")


        case "claude_invalid_arguments": String(localized: "任务内容为空或过长。")
        case "claude_unknown_kind", "claude_invalid_action": String(localized: "这一步没有完成。")
        case "claude_missing_folder": String(localized: "电脑上没有这个项目文件夹。")
        case "claude_needs_paired_host": String(localized: "Mac 上的 Claude 需要扫码配对的电脑，先在「我的设备」里扫码连接。")
        case "claude_bridge_unavailable": String(localized: "电脑上的 Pallas 配对服务需要更新，才能连接 Claude 桌面版。")
        case "claude_not_installed": String(localized: "这台电脑上没有找到 Claude Code 命令行。")
        case "claude_session_not_found": String(localized: "电脑上没有这个 Claude 会话。")
        case "claude_invalid_project_name": String(localized: "项目名只能用字母、数字、空格和 . _ -。")
        case "claude_project_exists": String(localized: "这个项目文件夹已经存在。")
        case "claude_invalid_folder": String(localized: "电脑上没有这个项目文件夹。")
        case "claude_local_disabled": String(localized: "请在设置中开启「连接本机 Claude 会话」。")
        case "claude_denied", "mac_denied": String(localized: "没有得到允许，电脑上什么都没做。")
        case "claude_confirm_timeout", "mac_confirm_timeout": String(localized: "等了太久没有回答，电脑上什么都没做。")
        case "claude_confirm_unavailable", "mac_confirm_unavailable": String(localized: "Pallas Agent 不在前台，通知也没打开，没法问你。")
        case "claude_desktop_failed": String(localized: "Claude 没能在电脑上运行。")
        case "claude_desktop_timeout": String(localized: "等了太久没有回答，电脑上什么都没做。")
        case "claude_connection_lost": String(localized: "与电脑的连接中断了，请重试。")

        case "browser_invalid_url": String(localized: "只能打开 http 或 https 网址。")
        case "browser_load_failed": String(localized: "网页没有打开。")
        case "browser_timeout": String(localized: "网页加载超时。")
        case "browser_no_page": String(localized: "浏览器还没有打开网页。")
        case "browser_no_history": String(localized: "没有上一页。")
        case "browser_element_missing": String(localized: "网页上没找到这个元素。")
        case "browser_not_field", "browser_option_missing": String(localized: "这个元素填不了这段内容。")
        case "browser_script_failed": String(localized: "网页脚本出错了。")
        case "browser_failed": String(localized: "浏览器没能完成这一步。")
        case "browser_cancelled": String(localized: "已取消。")


        case "mac_no_host": String(localized: "还没有连接过电脑，先在「我的设备」里连接一次。")
        case "mac_host_unknown": String(localized: "没找到这个名字的电脑。连接过的电脑：") + s
        case "mac_host_ambiguous": String(localized: "连接过多台电脑，请说明用哪一台：") + s
        case "mac_invalid_arguments": String(localized: "任务内容为空或过长。")
        case "mac_too_many_files": String(localized: "一次最多发送 12 个文件。")
        case "mac_file_no_path": String(localized: "要发送的文件没有路径。")
        case "mac_file_missing": String(localized: "找不到要发送的文件：") + s
        case "mac_file_outside": String(localized: "只能发送 Pallas Agent 文件夹里的文件：") + s
        case "mac_host_untrusted": String(localized: "这台电脑还没有核对过身份，先在「我的设备」里连接一次。")
        case "mac_unreachable": String(localized: "电脑没有接受连接。确认电脑开着、电脑上的服务在运行。")
        case "mac_upload_failed": String(localized: "文件没能传到电脑：") + s
        case "mac_needs_answer": String(localized: "电脑那边有问题要问你，请切换到这台电脑，在它的对话里回答。")
        case "mac_task_failed": String(localized: "电脑上的任务没有完成。")

        default: nil
        }
    }
}

// Calendar, contacts and mail also return these codes to paired hosts.
extension AppleData.Failure {
    static var unknownTool: Self { .init("invalid_args", "Unknown tool.") }
    static var denied: Self { .init("denied", "The user did not allow this; nothing was changed. Do not try again another way.") }
    static var confirmTimeout: Self { .init("approval_pending", ToolErrors.awaitingDecision) }
    static var confirmUnavailable: Self { .init("confirm_unavailable", "Pallas Agent is not in front and notifications are off, so the user could not be asked; nothing was changed.") }
    static var computerNotAllowed: Self { .init("not_allowed", "This tool is not offered to computers.") }
    static var invalidMailProvider: Self { .init("invalid_args", "account must be gmail or outlook.") }
    static var noMailAccount: Self { .init("not_connected", "No mail account is connected. Ask the user to connect Gmail or Outlook in Pallas Agent → Settings → Connectors.") }
    static var chooseMailAccount: Self { .init("invalid_args", "Several accounts are connected; pass account (gmail or outlook).") }
    static var missingMessageID: Self { .init("invalid_args", "Pass id from a search result.") }
    static var missingBody: Self { .init("invalid_args", "Pass body.") }
    static var invalidMailHeader: Self { .init("invalid_args", "Mail headers must be single-line values. Each recipient must name one mailbox.") }
    static var missingMailRecipient: Self { .init("invalid_args", "Pass to, or reply_to with a message id.") }
    static var unknownMailAction: Self { .init("invalid_args", "action must be accounts, search, read or send.") }
    static var unknownCalendarAction: Self { .init("invalid_args", "Unknown action. Use one of: add_event, find_events, add_reminder, list_reminders, complete_reminder.") }
    static var remindersDenied: Self { .init("authorization_denied", "The user did not allow Reminders access.") }
    static var missingTitle: Self { .init("invalid_args", "Pass title.") }
    static var missingStart: Self { .init("invalid_args", "Pass start, local time YYYY-MM-DDTHH:MM.") }
    static var invalidEnd: Self { .init("invalid_args", "end is before start.") }
    static var noCalendar: Self { .init("not_available", "There is no default calendar to add events to on this device.") }
    static var invalidDateOrder: Self { .init("invalid_args", "to must be after from.") }
    static var dateRangeTooLong: Self { .init("invalid_args", "The range can be at most 62 days.") }
    static var noReminderList: Self { .init("not_available", "There is no default Reminders list on this device.") }
    static var missingReminderID: Self { .init("invalid_args", "Pass id from list_reminders.") }
    static var unknownReminder: Self { .init("not_found", "No reminder has this id; call list_reminders again.") }
    static var contactsDenied: Self { .init("authorization_denied", "The user did not allow Contacts access.") }
    static var missingContactQuery: Self { .init("invalid_args", "Pass query: a name, phone number or email.") }
    static var missingRecipient: Self { .init("invalid_args", "Pass to: at least one recipient.") }
    static var smsUnavailable: Self { .init("not_available", "This iPhone cannot send text messages.") }
    static var systemMailUnavailable: Self { .init("not_available", "No email account is set up in the Mail app on this iPhone.") }
    static var invalidMessageKind: Self { .init("invalid_args", "kind must be sms or email.") }
    static var formNeedsForeground: Self { .init("not_available", "Pallas Agent is not in front, so the form cannot open. Ask the user to open Pallas Agent and try again.") }
    static var missingEmailAddress: Self { .init("invalid_args", "Pass to: at least one email address.") }
    static func invalidTime(_ name: String) -> Self {
        .init("invalid_args", "\(name) must be local time YYYY-MM-DDTHH:MM or a day YYYY-MM-DD.")
    }
    static func calendarPermission(reading: Bool) -> Self {
        .init("authorization_denied", reading ? "The user did not allow reading the calendar." : "The user did not allow adding to the calendar.")
    }
    static func missingList(_ name: String, available: [String]) -> Self {
        .init("not_found", "No Reminders list is called \(name). Lists: " + available.joined(separator: ", "))
    }
    static var unknownPhotosAction: Self { .init("invalid_args", "action must be save.") }
    static var missingPhotoPaths: Self { .init("invalid_args", "Pass paths: the image or video files to save.") }
    static var tooManyPhotos: Self { .init("invalid_args", "Save at most 20 files in one call.") }
    static func photoOutside(_ path: String) -> Self {
        .init("photos_outside", "Only files in the workspace or the chat attachments can be saved; open a file from an authorized folder into the workspace with iphone_files first. Nothing was saved. (\(path))")
    }
    static func photoMissing(_ path: String) -> Self {
        .init("photos_file_missing", "No file at this path; check it names one image or video file. Nothing was saved. (\(path))")
    }
    static func photoUnsupported(_ path: String) -> Self {
        .init("photos_unsupported", "Photos takes only images (jpg, png, heic, gif…) and videos (mp4, mov, m4v). Nothing was saved. (\(path))")
    }
    static var photoSaveFailed: Self {
        .init("photos_save_failed", "Photos did not accept the files, so nothing was saved; a file may be damaged or in a format Photos cannot read.")
    }
    static var saveFailed: Self { .init("save_failed", "The change could not be saved.") }
    static var sendFailed: Self { .init("send_failed", "The message could not be sent.") }
    static func connectorOff(_ connector: String, computer: Bool) -> Self {
        .init("connector_off", computer
            ? "The iPhone owner has not shared \(connector) with computers. They can turn it on in Pallas Agent → Settings → Connectors."
            : "The user turned off \(connector) for the AI in Settings → Connectors. Tell them; do not use another way.")
    }
    static func permission(_ service: String) -> Self {
        #if os(macOS)
        let path = "System Settings › Privacy & Security › \(service)"
        #else
        let path = "Settings › Apps › Pallas Agent › \(service)"
        #endif
        return .init("authorization_denied", "\(service) access is off. The user can allow Pallas Agent in \(path).")
    }
    static func mailDisconnected(_ provider: String) -> Self {
        .init("not_connected", "Connect \(provider) in Settings › Connectors and try again.")
    }
    static func mailAuthentication(_ provider: String) -> Self {
        .init("auth_failed", "Sign-in to \(provider) failed.")
    }
    static func mailResponse(_ provider: String, status: Int) -> Self {
        .init(status == 404 ? "not_found" : status == 403 ? "forbidden" : "mail_failed", "\(provider) returned HTTP \(status).")
    }
}

extension LanError {
    static var unknownAction: Self { .init("invalid_args", "Unknown action. Use one of: types, browse, resolve, connect, advertise, list, stop.") }
    static var missingType: Self { .init("invalid_args", "Pass type, for example _http._tcp. Call types to see the declared ones.") }
    static var badType: Self { .init("invalid_args", "type must look like _name._tcp or _name._udp (letters, digits and -).") }
    static var undeclaredType: Self { .init("not_declared", "Pallas can only use its declared Bonjour types. Call types for the list.") }
    static func typeNotDeclared(_ type: String) -> Self {
        .init("not_declared", "iOS lets this app use only the Bonjour types it declares; \(type) is not one of them. Call types for the list.")
    }
    static func tcpRequired(_ type: String) -> Self {
        .init("invalid_args", "Only TCP services can be resolved, connected or advertised; \(type) is UDP and can only be browsed.")
    }
    static var badTimeout: Self { .init("invalid_args", "timeout must be more than 0 and at most 60 seconds.") }
    static var badPort: Self { .init("invalid_args", "port must be 1–65535.") }
    static var unknownCategory: Self { .init("invalid_args", "Unknown category. Use one of: " + BonjourCatalog.categories.joined(separator: ", ") + ".") }
    static var conflictingTarget: Self { .init("invalid_args", "Pass either name or host and port, not both.") }
    static var blockedHost: Self { .init("not_allowed", "Connecting to loopback, unspecified, or link-local metadata addresses is not allowed.") }
    static var missingPort: Self { .init("invalid_args", "host and port go together.") }
    static var noPeerLink: Self { .init("not_available", "No peer-to-peer (AWDL) link has been seen yet. Browse first.") }
    static var missingTarget: Self { .init("invalid_args", "Pass name (a service from browse) or host and port.") }
    static func serviceNotSeen(_ name: String) -> Self {
        .init("invalid_args", "\(name) has not been seen by a browse in this app run. Browse first or pass type.")
    }
    static func peerNotSeen(_ name: String) -> Self {
        .init("not_available", "\(name) has not been seen on a peer-to-peer (AWDL) link. Browse with p2p_only first.")
    }
    static func tooManyItems(_ maximum: Int) -> Self {
        .init("not_available", "At most \(maximum) forwards and advertisements can be open. Stop one first.")
    }
    static var advertiseOnAllLinks: Self { .init("invalid_args", "advertise has no p2p_only: a published service is offered on every link.") }
    static var badServiceName: Self { .init("invalid_args", "name must be 1–63 bytes.") }
    static var badTXT: Self { .init("invalid_args", "Each txt entry is key=value, key printable ASCII without =, at most 255 bytes.") }
    static func duplicateTXT(_ key: String) -> Self {
        .init("invalid_args", "txt has \(key) twice.")
    }
    static func guestUnavailable(_ serverPort: UInt16) -> Self {
        .init("not_available", "Linux is not running, or it refused the forward. Start the server with bash first (listening on 0.0.0.0:\(serverPort)), then advertise.")
    }
    static func unknownItem(_ id: String) -> Self {
        .init("invalid_args", "No open item \(id). Call list for the ids.")
    }
    static var missingItem: Self { .init("invalid_args", "Pass id, or all: true.") }
    static var listenerStartFailed: Self { .init("not_available", "The listener could not start.") }
    static var listenerFailed: Self { .init("not_available", "The listener failed.") }
    static var listenerTimeout: Self { .init("not_available", "The listener did not start within 10 seconds.") }
    static var unconfirmed: Self { .init("not_available", "Bonjour did not confirm the advertisement.") }
    static var macPermission: Self { .init("authorization_denied", "macOS denied local network access. Ask the user to allow Pallas Agent under System Settings › Privacy & Security › Local Network, then try again.") }
    static var iosPermission: Self { .init("authorization_denied", "iOS denied local network access. Ask the user to allow Pallas Agent under Settings › Privacy & Security › Local Network, then try again.") }
    static var browseFailed: Self { .init("not_available", "Browsing failed.") }
    static var missingPath: Self { .init("not_available", "The connection opened without a path.") }
    static var connectionFailed: Self { .init("not_available", "The connection failed.") }
    static func connectionTimeout(_ seconds: Int) -> Self {
        .init("not_available", "No connection within \(seconds) seconds.")
    }
}

extension ShortcutRunner.Outcome {
    static var runFailed: Self { .failure(code: "shortcut_failed", message: "The shortcut did not run.") }
    static var cancelled: Self { .failure(code: "cancelled", message: "The tool call was cancelled.") }
    static var stopped: Self { .failure(code: "cancelled", message: "The person stopped the shortcut.") }
    static var missingName: Self { .failure(code: "invalid_args", message: "Pass name, the shortcut's exact name.") }
    static var unavailable: Self { .failure(code: "not_available", message: "The Shortcuts app is not installed.") }
    static var needsForeground: Self { .failure(code: "not_available", message: "Pallas Agent must be on screen to open the Shortcuts app; ask the person to open it and try again.") }
    static var invalidLink: Self { .failure(code: "invalid_args", message: "The name or input could not be put in a link.") }
    static var superseded: Self { .failure(code: "cancelled", message: "Another shortcut was started.") }
    static var timeout: Self { .failure(code: "timeout", message: "The shortcut did not finish within 10 minutes.") }
    static var openFailed: Self { .failure(code: "not_available", message: "The Shortcuts app did not open.") }
    static var noCallback: Self { .failure(code: "no_callback", message: "The person came back to Pallas Agent before the shortcut reported back; it may still be running or may have stopped.") }
}
