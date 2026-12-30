// mcp_and_skills (../mcp-tool.cjs): what the model reads about MCP servers and skills added from the chat, and what the
// cards say. The iPhone and the Mac app say the same but for whose they are and where a skill comes from. See index.cjs.
const servers = list => list.length ? list.map(s => `- ${s.name}: ${states[s.state] || s.state}${s.tools?.length ? ', tools: ' + s.tools.slice(0, 40).join(', ') : ''}${s.error ? ' (' + s.error + ')' : ''}`).join('\n') : 'none';
const states = { connected: 'connected', connecting: 'still connecting', reconnecting: 'connection lost, trying again', failed: 'could not connect', disabled: 'switched off',
  needed: 'waiting for the person to sign in', waiting: 'its sign-in page is open in front of the person' };

/** `description`, `kind`, `skillName`, `skillAddress`, `path` and `text` (where a skill can come from besides a link), `more` (the
 *  heading of skills that can be added), `errors`: what differs. */
const texts = own => ({
  description: own.description,
  params: {
    action: 'list; add; sign_in (open the server’s sign-in page again); remove.',
    kind: own.kind,
    name: 'For a server: the service’s name in Latin letters, digits, - and _, such as kling. For a skill: ' + own.skillName,
    url: 'To add a server: its https address, exactly as the person gave it. One that needs a key is added by the person on the MCP page: never ask for a key in the chat.' + own.skillAddress,
    path: own.path, text: own.text,
  },
  cancelled: 'abilities_cancelled: The person stopped this.',
  timedOut: 'abilities_timeout: Pallas did not answer in time. List the servers and skills to see how they stand.',
  errors: {
    'mcp-name': 'The name may have Latin letters, digits, - and _ only, at most 32.',
    'mcp-taken': 'There is already a server of that name. List them, or choose another name.',
    'mcp-full': 'There are too many servers already. Remove one first.',
    'mcp-address': 'The address has to begin with https:// or http://.',
    'mcp-gone': 'There is no server of that name. List them first.',
    'mcp-kept': 'That server came with the app and cannot be removed.',
    'mcp-unsupported': 'MCP servers are not available in this conversation.',
    'mcp-login-unsupported': 'This server does not let Pallas sign in by itself. If the service gives out a key, the person can add the server with that key on the MCP page.',
    'mcp-login-refused': 'The sign-in was turned down on the server’s page. Nothing is connected; ask the person before opening it again.',
    'mcp-login-timeout': 'Nobody finished the sign-in in time. Say so; sign_in opens the page again when the person is ready.',
    'mcp-login-cancelled': 'The person closed the sign-in. Do not open it again unless they ask.',
    'mcp-login-failed': 'The sign-in did not go through. Say so; sign_in tries once more when the person wants to.',
    ...own.errors,
  },
  list: ({ servers: has, skills, more }) => 'MCP servers:\n' + servers(has) + (skills ? '\n\nSkills:\n' + (skills.map(s => '- ' + s).join('\n') || 'none') : '')
    + (more ? '\n\n' + own.more + ':\n' + (more.map(s => `- ${s.name}: ${s.about}`).join('\n') || 'none') : ''),
  added: s => s.state === 'connected' ? `${s.signedIn ? 'The person signed in on the server’s page, and ' : ''}${s.name} is connected. Its tools are there from your next step on: ${s.tools.join(', ') || 'none'}.`
    : `${s.name} is added, but ${states[s.state] ? 'it stands so: ' + states[s.state] : 'not connected'}${s.error ? ' (' + s.error + ')' : ''}. Tell the person how it stands; do not say it works.`,
  removed: name => `${name} is removed.`,
  given: own.given,
  // The first line is the card's title.
  confirm: ({ action, kind, name, url }) => action === 'remove'
    ? { zh: `移除${kind === 'skill' ? '技能' : ' MCP'}「${name}」？`, en: `Remove the ${kind === 'skill' ? 'skill' : 'MCP server'} “${name}”?` }
    : kind === 'skill' ? { zh: `添加技能${name ? `「${name}」` : ''}？${url ? '\n' + url : ''}`, en: `Add ${name ? `the skill “${name}”` : 'this skill'}?${url ? '\n' + url : ''}` }
    : { zh: `添加 MCP「${name}」？\n${url}\n要登录时会打开它的登录页。`, en: `Add the MCP server “${name}”?\n${url}\nIf it wants a sign-in, its page opens.` },
});

module.exports = {
  phone: texts({
    description: 'The MCP servers and skills you have on this device. Call it when the person asks you to connect, add, authorize, list or remove one, instead of sending them to a settings page. Add a skill of your own accord too, when the work needs know-how you lack or the person wants something done the same way every time: find one with web_search and read its SKILL.md first, or write one yourself. Leave one that wants secrets or does more than it says. It does all of it, the sign-in on the server’s page included: no plugin, configuration file, script or request of your own is needed. Do it here yourself instead of handing it to a helper: the person is at the card and the sign-in.',
    kind: 'mcp for an MCP server, skill for a skill. Not needed to list.',
    skillName: 'its name; to add one, only if its link holds several.',
    skillAddress: ' To add a skill from the web: any https link to it: a GitHub repository or folder, a SKILL.md, a ZIP, tgz or .skill file.',
    path: 'To add a skill from files: the folder, SKILL.md or archive in the workspace.',
    text: 'To add a skill you wrote: the whole SKILL.md. Its frontmatter has name (lower-case Latin letters, digits, hyphens) and description (what it does and when to use it); then the steps.',
    errors: {
      'skill-unknown': 'There is no skill of that name to do this with. List them first.',
      'skill-link': 'Give where the skill comes from: url, path or text.',
      'skill-outside': 'There is no such file in the workspace. Give a path inside it.',
      'skill-several': 'There are several skills there. Take the one the work needs, or ask the person which, and add it by its name from the same place:',
      'skill-failed': 'Nothing was installed.',
    },
    given: name => `The skill ${name} is installed on this device. It is in your list of skills from the next message on.`,
  }),
  mac: texts({
    description: 'Your own abilities: the MCP servers you can use and, for a member of a room, your skills. Call it when the person asks you to connect, add, authorize, list or remove one, instead of sending them to a settings page. It does all of it, the sign-in in the browser included: no plugin, configuration file, script or request of your own is needed. Do it here yourself instead of handing it to a helper: the person is at the card and the sign-in. What a member adds is that member’s alone, with its own account.',
    kind: 'mcp for an MCP server, skill for one of this Mac’s skills (list names them). Not needed to list.',
    skillName: 'its exact name.',
    skillAddress: ' One that runs from a command on this Mac is added by the person on that page too.',
    more: 'Skills of this Mac that can be added',
    errors: {
      'skill-unknown': 'There is no skill of that name that you could be given. List them first.',
      'skill-main': 'In this conversation skills are installed for the whole Mac, on the skills page or through a trial box.',
    },
    given: name => `The skill ${name} is yours now. Load it with the skill tool when its work comes up.`,
  }),
};
