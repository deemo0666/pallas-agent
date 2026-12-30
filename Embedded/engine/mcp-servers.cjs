// The MCP servers of this device and their sign-ins (mcp-login.cjs), as the app's MCP page and the `mcp_and_skills` tool
// (mcp-tool.cjs) work with them, on the iPhone and on the Mac. The engine's own MCP manager runs them (settings row
// `mcp-manager`); what a member of a room on the Mac has to itself is run apart and comes in through `members`
// (the Mac app’s member-mcp.mjs). Over the pipe, for the owner named (DEVICE for the device's own):
//   {"ownMcp":"<id>","op","owner",…}  →  {"ownMcpReply":"<id>","ok":true,…} | {"ownMcpReply":"<id>","error","detail"}
//   {"ownMcpOpen":"<page>","owner","name"}    a sign-in page to show to the person
//   {"ownMcpShut":true,"owner","name"}        nobody waits for that page any more
//   {"ownMcpChanged":true}                    a server or its sign-in stands otherwise now
'use strict';
const { DEVICE, createMcpLogin } = require('./mcp-login.cjs');

const NS = 'mcp-manager';
const NAME = /^[A-Za-z0-9_-]{1,32}$/;
/** What a page stored for a server's headers or a command's environment, and what goes with it (App/McpServers.swift, mcp.cjs on the Mac). */
const STORED = /\$\{credential:(MCP_[A-Za-z0-9_]+)\}/g;
const fail = code => Object.assign(new Error(code), { code });

/** The credentials an entry's headers and environment point at. */
function refsOf(entry) {
  const values = [...Object.values(entry?.headers || {}), ...Object.values(entry?.env || {})];
  return [...new Set(values.flatMap(value => typeof value === 'string' ? [...value.matchAll(STORED)].map(match => match[1]) : []))];
}
/** A server as it stands: the connection's state, or 'needed' or 'waiting' for its sign-in. */
function stand({ status, login, tools = [], ...more }) {
  // A connection can stand while the service turns every call away: the sign-in comes first.
  const state = ['waiting', 'needed'].includes(login) && status?.state !== 'disabled' ? login : status?.state || 'connecting';
  return { ...more, status, login, tools, state, error: state === 'failed' || state === 'reconnecting' ? String(status?.lastError || '').slice(0, 300) : '' };
}

/**
 * `members(login)`: what a host has besides, {servers(owner), forget(owner)}. `servers` answers with the operations below
 * for the servers of `owner`. `finish` and `loopback`: see loopback.cjs.
 */
function create(send, { members, finish, loopback } = {}) {
  let context, telling;
  const tell = () => { telling ||= setTimeout(() => { telling = undefined; send({ ownMcpChanged: true }); }, 100); };
  const login = createMcpLogin({ finish, loopback, changed: tell,
    open: (url, who) => send({ ownMcpOpen: url, ...who }), shut: who => send({ ownMcpShut: true, ...who }) });
  globalThis[Symbol.for('dsh.pallas.mcpTransport')] = login.transport;
  const service = name => { try { return context?.get(name); } catch { return undefined; } };
  const manager = () => service('mcpManager');
  /** The names of a server's tools, as the server calls them. */
  const named = (scope, name) => [...context.tools.view(scope).visible.keys()].filter(tool => tool.startsWith('mcp__' + name + '__')).map(tool => tool.slice(name.length + 7));

  /** One change of the settings against their present revision; a conflict reads again and tries once more. */
  async function mutate(build) {
    for (let attempt = 0; ; attempt++) {
      const settings = service('settings'), space = settings?.describe().find(row => row.ns === NS);
      if (!space) throw fail('mcp-unsupported');
      const ops = build(space);
      if (!ops.length) return;
      try { return await settings.mutate(NS, ops, space.revision); }
      catch (error) { if (error.name !== 'SettingsConflictError' || attempt) throw error; }
    }
  }
  const entry = name => { const found = manager()?.entries?.()[name]; if (!found) throw fail('mcp-gone'); return found; };
  /** The device's own servers. The pages change these in the settings themselves; `remove` then ends the sign-in alone. */
  const own = {
    async list() {
      const rows = {};
      for (const { name, status } of manager()?.list() || []) rows[name] = stand({ status, login: await login.state(DEVICE, name), tools: named(undefined, name) });
      return rows;
    },
    async put(name, value) {
      await mutate(space => {
        if (space.value?.servers?.[name]) throw fail('mcp-taken');
        return [{ op: 'set', path: ['servers', name], value }];
      });
    },
    async remove(name) {
      let refs = [];
      await mutate(space => {
        const mine = space.user?.servers?.[name];
        if (!mine && space.value?.servers?.[name]) throw fail('mcp-kept');
        refs = refsOf(mine);
        return mine ? [{ op: 'unset', path: ['servers', name] }] : [];
      });
      for (const ref of refs) await service('credentials')?.unset(ref).catch(() => {});
      await login.forget(DEVICE, name);
    },
    restart: async name => { entry(name); await manager().restart(name); },
    login: async name => { await signIn(DEVICE, name, entry(name)); await manager().restart(name); },
    cancel: async name => { login.cancel(DEVICE, name); },
  };
  async function signIn(owner, name, { transport, url }) {
    if (transport === 'stdio' || !/^https?:/i.test(url || '')) throw fail('mcp-login-unsupported');
    await login.signIn(owner, name, url);
  }

  const others = members?.({ login, signIn, stand, named, tell });
  /** The operations on `owner`'s servers. */
  function servers(owner) {
    const found = owner === DEVICE ? own : others?.servers(owner);
    if (!context || !found) throw fail('mcp-unsupported');
    return found;
  }
  /** What the app may ask for, each with the fields it takes. */
  const ops = {
    list: async (all) => ({ servers: await all.list() }), put: (all, { name, entry }) => all.put(name, entry), enable: (all, { name, on }) => all.enable(name, on === true),
    remove: (all, { name }) => all.remove(name), restart: (all, { name }) => all.restart(name), login: (all, { name }) => all.login(name), cancel: (all, { name }) => all.cancel(name),
  };

  function register(ctx) {
    context = ctx;
    ctx.inject(['credentials'], inner => { login.attach(inner.credentials); });
  }
  function receive(message) {
    // Back from another app, where the person may have been for a code: iOS can have taken the socket the page comes back to.
    if (message.appFront === 'yes') void login.reopen();
    if (typeof message.ownMcp !== 'string') return;
    const reply = body => send({ ownMcpReply: message.ownMcp, ...body });
    Promise.resolve().then(() => {
      if (message.op === 'forget' && others) return others.forget(message.owner);
      if (!Object.hasOwn(ops, message.op)) throw fail('mcp-unsupported');
      return ops[message.op](servers(message.owner), message);
    }).then(result => reply({ ok: true, ...result }), error => reply({ error: error.code || 'mcp-failed', detail: String(error.message || '').slice(0, 300) }));
  }
  return { register, receive, servers, members: others };
}
module.exports = { DEVICE, NAME, create, refsOf };
