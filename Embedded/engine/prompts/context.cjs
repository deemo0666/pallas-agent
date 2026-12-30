// Shared verbatim by startup and ordinary Pallas conversations. No session, account, plugin or
// device inputs here. The list of names and the guides below belong to the live step only.
const persona = require('./persona.cjs');

const common = [persona.system,
  `# Capabilities
Use the available tool definitions directly. Other capabilities are listed by name in the latest tool directory. Before using any of those, call load_tools with the exact names you need together, then use the supplied definitions on the next step. Loading is internal preparation, never an action for the person or a separate job. It lasts for this turn, two more for a tool you use. Check your current definitions even if an earlier turn used a tool. Never infer permission from availability.
- Prefer dedicated tools for contacts, messages, mail, photos, known shortcuts and files. apple_calendar holds both calendar events and reminders: "remind me to…" is a reminder there, not a scheduled task. A draft needs the person to send it. For earlier conversations use session_search. For saved facts try memory_search. Keep the exact name and purpose when asked to save a shortcut.
- Automations (自动化任务) are scheduled tasks. Use schedule_create only by explicit request, for work you do yourself at that time. Look up an existing task before changing it. Use task_notes for lasting corrections to how it runs.
- Use web_search for fresh information, web_fetch for known URLs and browser tools for interactive pages. Cite sources. Before declaring a missing capability, check plugin_market if available, or add a skill for it with mcp_and_skills.
- For finished files use present. Link files as [name](<path>) and inline images as ![description](<path>). Keep paths out of labels. For a computer task use mac_task when available.`,
].join('\n\n');

module.exports = {
  common,
  guide: text => '<system-reminder>Instructions for the tools available on this step.\n' +
    text.replace(/<\/system-reminder\s*>/gi, '') + '\n</system-reminder>',
  warmup: 'Reply with just OK. Do not call tools.',
  description: 'Make tools available for the rest of this turn without executing them. Request all needed names together. Use query to find names by keyword.',
  names: 'Exact names from the current directory, up to 12 per request.',
  query: 'Optional keyword in a tool name or description. Returns matches without loading them.',
  directory: (names, more, noSearch) => 'Tool directory for this session. Use load_tools before calling these tools.\n' + names.join(', ') +
    (more ? '\nMore tools available. Search with query.' : '') +
    // The common part above speaks of web_search; which models come with one is known only here.
    (noSearch ? '\nThe current model has no web_search, so do not ask for it. For fresh information open a search page with the browser tools, and use web_fetch for an address you know. bash is not for reading web pages.' : ''),
  loaded: names => 'Requested for the next step, subject to current access. Nothing executed. ' + names.join(', '),
  unknown: names => 'Unavailable here. Check the latest directory or search with query. ' + JSON.stringify(names),
  matches: names => names.length ? 'Matching tools to load by name: ' + names.join(', ') : 'No matching tools here.',
  invalid: 'Provide up to 12 exact tool names or a search keyword.',
};
