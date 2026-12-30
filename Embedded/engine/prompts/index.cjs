// Every prompt this app adds to the on-phone DSH engine lives in this folder, one file per tool or
// feature, so it can be read and changed in one place. Logic files require their prompt file and keep
// no model-facing sentences of their own: tool descriptions, system sections, results and errors.
//
//   permission.cjs         跳过权限: no questions in chat; the app asks on screen where the person kept one; with phone
//                          control, saved sign-ins and codes are handled on the phone
//   iphone-files.cjs       iphone_files: authorized Files folders
//   documents.cjs          read on a PDF: the text of its pages, and how each page is marked (documents.cjs)
//   video-input.cjs        a viewing copy in the current request, or the original file alone if export failed
//   media.cjs              media_analyze: local signal measurements, frames and native media requests
//   mac-task.cjs           mac_task: a task run on a saved SSH host
//   lan.cjs                lan_services: Bonjour services on the local network
//   app-guide.cjs          app_guide: what this app can do and where it is in it (the answer: App/Prompts/AppGuidePrompts.swift)
//   shortcuts.cjs          run_shortcut: the person's shortcuts in the Shortcuts app
//   apple-data.cjs         apple_calendar, apple_contacts, compose_message, email, apple_photos: calendar,
//                          reminders, contacts, texts, email and saving images or videos into Photos
//   browser.cjs            browser_open, browser_read, browser_click, browser_type, browser_back, browser_upload,
//                          browser_run_js: the app's own web browser (the Mac app's words for its browser, with
//                          tabs, results of only what changed, its own browser_upload and the Mac-only tools
//                          browser_tabs and browser_import_chrome, are kept in the Mac app)
//   memory.cjs             persistent memory rules, the memory tool, its results and errors
//   task-notes.cjs         task_notes: each scheduled task's own notes on how to run it, its results and errors
//   scheduled-tasks.cjs    what to tell the person when setting up a long scheduled task on this phone
//   plugin-market.cjs      plugin_market: plugins the person can add when no tool does the job
//   mcp-tool.cjs           mcp_and_skills: MCP servers and skills added from the chat, on the iPhone and in the Mac app
//   web-search.cjs         what the search model is asked (OpenAI or Claude), and every search error the chat model reads
//   dream.cjs              the background memory review (dreaming)
//   compaction.cjs         a summary request for a conversation too long for one request, done in parts
//                          (compaction-fit.cjs); the summary instruction itself is the engine's own
//   context.cjs            fixed public prefix, startup warmup, tool directory and load_tools
//   apple-cloud.cjs        the short system prompt of Apple's cloud model, and what stands in for history that
//                          does not fit its window (apple-cloud.cjs; Apple's on-device model: App/Prompts)
//   persona.cjs            who the model is: the owner's assistant, not a coding agent (replaces the stock
//                          web profile's personaPrefix; see the system-prompt row in account-default.yml)
//   local-lite.cjs         the whole system prompt of the model on this phone (本机模型), in place of the
//                          full one and most tools (local-lite.cjs, App/LocalModel.swift)
//   surface.cjs            where the person talks to you (Pallas Agent on this device)
//
// The app's own model-facing text is in App/Prompts/: ToolErrors.swift (what the tools the app runs say
// when they fail, as `code: English`, and what the person reads for each code), AppleModelPrompts.swift,
// AppPrompts.swift and the files of the features this build has.
//
// Not here: the DSH engine's own prompts (its @deepseek-ai packages) and Embedded/patches, which
// change upstream code (ios-session-query.diff PROMPT_TEXT,
// ios-llm-first-event.diff and ios-video-input.diff: request timeouts; ios-tool-arguments.diff: the error for tool arguments that were not valid
// JSON; goal-person-words.diff: what create_goal, the goal policy, each goal round and the closing message
// after a blocked goal say, and the person's own words shown with every round; ios-no-approval-rejects.diff: the
// approval-policy sentence for 跳过权限, which says approvals go through without a question). Page names the prompts
// send the person to, and what this device is called, come from the app in the interface language
// (../ui-names.cjs); never write an interface label into a prompt.
module.exports = {
  permission: require('./permission.cjs'),
  iphoneFiles: require('./iphone-files.cjs'),
  documents: require('./documents.cjs'),
  videoInput: require('./video-input.cjs'),
  media: require('./media.cjs'),
  macTask: require('./mac-task.cjs'),
  lan: require('./lan.cjs'),
  appGuide: require('./app-guide.cjs'),
  shortcuts: require('./shortcuts.cjs'),
  appleData: require('./apple-data.cjs'),
  browser: require('./browser.cjs'),
  memory: require('./memory.cjs'),
  taskNotes: require('./task-notes.cjs'),
  scheduledTasks: require('./scheduled-tasks.cjs'),
  pluginMarket: require('./plugin-market.cjs'),
  mcpTool: require('./mcp-tool.cjs'),
  webSearch: require('./web-search.cjs'),
  dream: require('./dream.cjs'),
  compaction: require('./compaction.cjs'),
  context: require('./context.cjs'),
  appleCloud: require('./apple-cloud.cjs'),
  persona: require('./persona.cjs'),
  localLite: require('./local-lite.cjs'),
  surface: require('./surface.cjs'),
};
