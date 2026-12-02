// Every prompt this app adds to the on-phone DSH engine lives in this folder, one file per tool or
// feature, so it can be read and changed in one place. Logic files require their prompt file and keep
// no model-facing sentences of their own: tool descriptions, system sections, results and errors.
//
//   full-auto.cjs          全自动: no questions; with phone control, saved sign-ins and codes handled on the phone
//   iphone-files.cjs       iphone_files: authorized Files folders
//   mac-task.cjs           mac_task: a task run on the person's computer
//   claude-desktop.cjs     claude_sessions, claude_desktop: sessions in the Claude desktop app on the person's computer
//   lan.cjs                lan_services: Bonjour services on the local network
//   shortcuts.cjs          run_shortcut: the person's shortcuts in the Shortcuts app
//   apple-data.cjs         apple_calendar, apple_contacts, compose_message, email, apple_photos: calendar,
//                          reminders, contacts, texts, email and saving images or videos into Photos
//   browser.cjs            browser_open, browser_read, browser_click, browser_type, browser_back, browser_run_js:
//                          the app's own web browser (the Mac app's words for its browser, with tabs and
//                          results of only what changed, are kept in the Mac app)
//   memory.cjs             persistent memory rules, the memory tool, its results and errors
//   task-notes.cjs         task_notes: each scheduled task's own notes on how to run it, its results and errors
//   scheduled-tasks.cjs    what to tell the person when setting up a long scheduled task on this phone
//   plugin-market.cjs      plugin_market: plugins the person can add when no tool does the job
//   web-search.cjs         what the search model is asked (OpenAI or Claude), and every search error the chat model reads
//   dream.cjs              the background memory review (dreaming)
//   persona.cjs            who the model is: the owner's assistant, not a coding agent (replaces the stock
//                          web profile's personaPrefix; see the system-prompt row in account-default.yml)
//   surface.cjs            where the person talks to you (Pallas Agent on this device)
//
// The app's own model-facing text is in App/Prompts/: ToolErrors.swift (what the tools the app runs say
// when they fail, as `code: English`, and what the person reads for each code), AppleModelPrompts.swift,
// AppPrompts.swift and the files of the features this build has.
//
// Not here: the DSH engine's own prompts (its @deepseek-ai packages) and Embedded/patches, which
// change upstream code (ios-session-query.diff PROMPT_TEXT,
// ios-llm-first-event.diff, ios-tool-arguments.diff: the error for tool arguments that were not valid
// JSON). Page names the prompts send the person to, and what this device is called,
// come from the app in the interface language (../ui-names.cjs); never write an interface label into a prompt.
module.exports = {
  fullAuto: require('./full-auto.cjs'),
  iphoneFiles: require('./iphone-files.cjs'),
  macTask: require('./mac-task.cjs'),
  claudeDesktop: require('./claude-desktop.cjs'),
  lan: require('./lan.cjs'),
  shortcuts: require('./shortcuts.cjs'),
  appleData: require('./apple-data.cjs'),
  browser: require('./browser.cjs'),
  memory: require('./memory.cjs'),
  taskNotes: require('./task-notes.cjs'),
  scheduledTasks: require('./scheduled-tasks.cjs'),
  pluginMarket: require('./plugin-market.cjs'),
  webSearch: require('./web-search.cjs'),
  dream: require('./dream.cjs'),
  persona: require('./persona.cjs'),
  surface: require('./surface.cjs'),
};
