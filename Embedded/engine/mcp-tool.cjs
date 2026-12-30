// mcp_and_skills: a conversation adds MCP servers and skills when the person asks for that in the chat, after a card. On
// the iPhone and in the person's own conversations on the Mac that is for the device (mcp-servers.cjs); on the Mac a
// member of a room adds to itself alone. The servers are this engine's business; the skills are files the app looks after:
//   {"abilitiesRequest":"<id>","owner","action":"list"|"add"|"remove","name","url"[,"path","text"]}
//     →  {"abilitiesReply":"<id>","value":"<JSON>"}: {"skills":[…],"more":[{"name","about"}]} for list, {"name"} for add,
//        {"error","detail"} when it did not work
//   {"abilitiesCancel":"<id>"}
'use strict';
const { randomUUID } = require('node:crypto');
const { NAME: SERVER } = require('./mcp-servers.cjs');
const prompts = require('./prompts/mcp-tool.cjs');

// Conversations that load tools on demand see only the name, so it says what it is for.
const NAME = 'mcp_and_skills';
// A sign-in waits for the person on its page, for as long as loopback.cjs does.
const LIMIT_MS = 11 * 60 * 1000, SKILL_MS = 2 * 60 * 1000;
const POLL_MS = 500, SETTLE_MS = 20000;
const fail = (code, detail) => Object.assign(new Error(code), { code, detail });
const words = value => String(value ?? '').trim();

/** Whether a message of the person's is about MCP: a model that saw only the tool's name went another way (2026-12-25). */
const asked = message => ['user', 'user-rpc'].includes(message.source?.kind) && !!message.content?.some(block => block.type === 'text' && /\bmcp\b/i.test(block.text));

/** The same for skills, where a conversation adds them itself (the iPhone). */
const askedSkill = message => ['user', 'user-rpc'].includes(message.source?.kind) && !!message.content?.some(block => block.type === 'text' && /\bskills?\b|技能|スキル|스킬/i.test(block.text));

/**
 * `servers(owner)`: mcp-servers.cjs. `ownerOf(agent)`: whose servers and skills a conversation changes, undefined for one
 * without the tool. `on`: 'phone' or 'mac'. `skips(agent)`: the person has turned such questions off there.
 */
function create(send, { servers, ownerOf, on, skips = () => false }) {
  const P = prompts[on], pending = new Map();
  // Where a skill can come from here besides a link: files in the workspace, or its text.
  const own = on === 'phone' ? ['path', 'text'] : [];

  /** The app's part: the skills. */
  function skills(owner, action, fields, signal) {
    const id = randomUUID();
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => { send({ abilitiesCancel: id }); finish(new Error(P.timedOut)); }, SKILL_MS);
      const abort = () => { send({ abilitiesCancel: id }); finish(new Error(P.cancelled)); };
      function finish(error, value) {
        clearTimeout(timer); signal?.removeEventListener('abort', abort); pending.delete(id);
        if (error) reject(error); else resolve(value);
      }
      pending.set(id, finish); signal?.addEventListener('abort', abort, { once: true });
      send({ abilitiesRequest: id, owner, action, ...fields });
    }).then(value => {
      const done = JSON.parse(value);
      if (done.error) throw fail(String(done.error), done.detail);
      return done;
    });
  }

  /** Waits until the server is connected, wants a sign-in or has failed. */
  async function settled(all, name, signal) {
    for (const until = Date.now() + SETTLE_MS; ;) {
      signal?.throwIfAborted();
      const now = (await all.list())[name];
      if (!now) throw fail('mcp-gone');
      if (!['connecting', 'reconnecting'].includes(now.state) || Date.now() > until) return { name, ...now };
      await new Promise(resolve => setTimeout(resolve, POLL_MS));
    }
  }
  function address(url) {
    try { const read = new URL(url); if (['http:', 'https:'].includes(read.protocol) && read.hostname) return read.href; } catch { /* refused below */ }
    throw fail('mcp-address');
  }
  async function work(owner, { action, kind = 'mcp', name, url, path, text }, signal) {
    if (kind === 'skill' && action !== 'list') {
      const done = await skills(owner, action === 'remove' ? 'remove' : 'add', { name, url, ...path && { path }, ...text && { text } }, signal);
      return action === 'remove' ? P.removed(name) : P.given(done.name || name);
    }
    const all = servers(owner);
    if (action === 'list') {
      const has = Object.entries(await all.list()).map(([name, row]) => ({ name, ...row }));
      return P.list({ servers: has, ...await skills(owner, 'list', {}, signal) });
    }
    if (action === 'remove') {
      if (!(await all.list())[name]) throw fail('mcp-gone');
      await all.remove(name);
      return P.removed(name);
    }
    if (action === 'add') {
      if (!SERVER.test(name)) throw fail('mcp-name');
      await all.put(name, { transport: 'streamable-http', url: address(url), headers: {}, enabled: true });
    }
    let now = await settled(all, name, signal);
    if (now.state === 'needed' || action === 'sign_in' && now.state !== 'connected') {
      const stop = () => { all.cancel(name).catch(() => {}); };
      signal?.addEventListener('abort', stop, { once: true });
      try { await all.login(name); } finally { signal?.removeEventListener('abort', stop); }
      now = { ...await settled(all, name, signal), signedIn: true };
    }
    return P.added(now);
  }
  async function execute(args, exec) {
    exec.signal?.throwIfAborted();
    const wanted = { ...args, name: words(args.name), url: words(args.url) };
    for (const key of ['path', 'text']) wanted[key] = own.includes(key) ? words(args[key]) : '';
    try {
      const from = wanted.url || wanted.path || wanted.text;
      if (own.length && wanted.kind === 'skill' && wanted.action === 'add' && !from) throw fail('skill-link');
      if (!wanted.name && wanted.action !== 'list' && !(wanted.kind === 'skill' && from)) throw fail(wanted.kind === 'skill' ? 'skill-unknown' : 'mcp-gone');
      return await work(ownerOf(exec.agent), wanted, exec.signal);
    } catch (error) {
      if (!error.code || error.name === 'AbortError') throw error;
      const code = String(error.code);
      throw new Error(code.replaceAll('-', '_') + ': ' + (P.errors[code] || '') + (error.detail ? (P.errors[code] ? ' ' : '') + error.detail : ''));
    }
  }

  function register(ctx, defineTool) {
    ctx.tools.register(defineTool({
      name: NAME, description: P.description, timeoutMs: LIMIT_MS + 5000,
      parameters: {
        action: { type: 'string', required: true, enum: ['list', 'add', 'sign_in', 'remove'], description: P.params.action },
        kind: { type: 'string', enum: ['mcp', 'skill'], description: P.params.kind },
        name: { type: 'string', description: P.params.name },
        url: { type: 'string', description: P.params.url },
        ...Object.fromEntries(own.map(key => [key, { type: 'string', description: P.params[key] }])),
      },
      output: { schema: { type: 'string' }, render: (_, value) => [{ type: 'text', text: value }] },
      execute,
    }), { when: ({ agent } = {}) => !!ownerOf(agent) });
    ctx.on('tools/pre-execute', async (exec, next) => {
      const decision = await next();
      if (exec.name !== NAME || decision.kind !== 'allow' || !['add', 'remove'].includes(exec.arguments?.action) || await skips(exec.agent)) return decision;
      const { action, kind = 'mcp', name, url, path, text } = exec.arguments, from = words(url || (own.length ? path || text : '')).slice(0, 300);
      const displayReason = P.confirm({ action, kind, name: words(name).slice(0, 60), url: from });
      return { kind: 'ask', reason: displayReason.en, displayReason };
    });
  }
  function receive(message) {
    const finish = pending.get(message.abilitiesReply);
    if (finish) finish(message.error ? new Error(message.error) : undefined, message.value);
  }
  return { register, receive, execute };
}
/** On the iPhone: the device's servers and the tool for them, through the memory hook. `mayAdd(agent)`: whose conversations have it. */
function install(send, mayAdd) {
  const { DEVICE, create: createServers } = require('./mcp-servers.cjs');
  const servers = createServers(send, { finish: 'dshlocal://mcp-signin' });
  const tool = create(send, { servers: servers.servers, on: 'phone', skips: agent => require('./permission.cjs').permissionOf(agent?.session) === 'skip', ownerOf: agent => agent?.session?.id && mayAdd(agent) ? DEVICE : undefined });
  const hook = Symbol.for('dsh.ios.memoryTool'), previous = globalThis[hook];
  globalThis[hook] = (ctx, defineTool) => { previous?.(ctx, defineTool); servers.register(ctx); tool.register(ctx, defineTool); };
  return message => { servers.receive(message); tool.receive(message); };
}
module.exports = { NAME, asked, askedSkill, create, install };
