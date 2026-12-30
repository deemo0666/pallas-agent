'use strict';
// The agent loop calls select after resolving scope restrictions and per-step "when" checks, before
// cloning schemas. The exact same restricted view is used for execution, including after an approval.
const P = require('./prompts/context.cjs');
const persona = require('./prompts/persona.cjs');
const cloud = require('./apple-cloud.cjs');
const local = require('./local-lite.cjs');
const mcp = require('./mcp-tool.cjs');
const { createHash } = require('node:crypto');
const { AsyncLocalStorage } = require('node:async_hooks');

const LOADER = 'load_tools';
// There from the first step on; the rest is loaded by name. These are what a phone in daily use called most for their
// size (December 2026). Leaving a tool out is not free: loading it takes a step, and a changed tool list loses the
// provider's cache of all that follows. On an iPhone 15 (2026-12-23, DeepSeek V4.1 Flash, 28 everyday requests, twice)
// the first real step came after 1.7 s with all 63 tools, 2.9 s with five resident and 1.6 s with these, and these
// need half the tokens of all 63.
const BASE = [LOADER, 'bash', 'browser_back', 'browser_click', 'browser_open', 'browser_read', 'browser_run_js', 'browser_type',
  'edit', 'glob', 'grep', 'iphone_files', 'job_output', 'present', 'read', 'read_image', 'session_search', 'skill',
  'subagent_fork', 'tasks', 'todo_write', 'web_fetch', 'web_search', 'write',
];
// What the last turns used stays: most follow-ups go on with the same thing, and a tool list that does not change
// keeps the conversation in the provider's cache.
const KEPT_TURNS = 2;
// Offered by activate() alone.
const NOT_KEPT = new Set([LOADER, 'card_set']);
// A host can supply its own public prompt, resident schemas, guide groups and per-step activations.
// Startup and real conversations must always use the same profile.
const ios = { base: BASE, identity: persona.system, common: P.common };
const cacheKey = common => 'pallas-' + createHash('sha256').update(common).digest('hex').slice(0, 24);
const warming = new AsyncLocalStorage();

/** The tools called in the last [KEPT_TURNS] turns before the one under way, from the log: also after a restart. */
function recentlyUsed(session, turn) {
  const events = session?.snapshotEvents?.() ?? [], names = new Set();
  let turns = 0;
  for (let i = events.length; i--;) {
    const { type, data } = events[i];
    if (type === 'tool/call' && !NOT_KEPT.has(data?.name)) names.add(data.name);
    else if (type === 'turn/start' && !(turns === 0 && data?.turn === turn) && ++turns === KEPT_TURNS) break;
  }
  return names;
}

// Guides with multiple entry points. Single-tool sections use the tool's own name.
const guides = {
  'tool:apple_data': ['apple_calendar', 'apple_contacts', 'apple_photos', 'compose_message', 'email'],
  'tool:jobs': ['bash', 'job_list', 'job_kill', 'job_output'],
  'tool:session-query': ['session_search', 'session_event_read', 'session_event_search', 'session_trace', 'session_event_trace'],
  'pallas:scheduled_tasks': ['schedule_create', 'schedule_edit'],
  'pallas:task_notes': ['task_notes', 'schedule_create', 'schedule_edit'],
};

function compose(assembly, { available, visual, apple, small }, active, render, profile) {
  const { base, identity, common } = profile;
  const sections = [], details = [], directory = [...available.keys()].filter(name =>
    !base.includes(name) && !(apple && name === 'apple_calendar'));
  if (visual && !available.has('visual')) directory.push('visual');
  directory.sort();
  const names = directory.slice(0, 96);
  if (names.length) assembly.contexts.push({
    name: 'pallas:tools', text: P.directory(names, directory.length > names.length, !apple && !available.has('web_search')), interpolate: false,
  });
  // These routes have a short system prompt of their own and only use the directory and their own allowlist.
  if (apple || small) return;
  const standard = assembly.sections.some(s => s.name === 'deployment:persona-prefix' && s.text === identity);
  for (const section of assembly.sections) {
    const { name, text } = section;
    if (!text) continue;
    // Replace only Pallas's own default. Keep custom identities, plan mode, plugin and policy sections.
    if (name === 'deployment:persona-prefix' && text === identity) {
      sections.push({ name, text: common, interpolate: false });
      continue;
    }
    if (standard && name === 'ui:deliverable-file-references') continue;
    const tool = name.startsWith('tool:') ? name.slice(5) : undefined;
    const groups = profile.guides && Object.hasOwn(profile.guides, name) ? profile.guides : guides;
    const group = Object.hasOwn(groups, name) ? groups[name] : undefined;
    if (group) {
      if (group.some(key => active.has(key) && base.includes(key))) sections.push(section);
      else if (group.some(key => active.has(key))) details.push(section);
    } else if (profile !== ios && name.startsWith('mcp:')) {
      const prefix = 'mcp__' + name.slice(4) + '__';
      if ([...active].some(key => key.startsWith(prefix))) details.push(section);
    } else if (name === 'tool:mac_task' && !available.has(tool)) {
      assembly.contexts.push(section); // computer setup changes independently of the cached system
    } else if (name === 'tool:browser') {
      // The provider already checks the scoped tool set.
      (base.includes('browser_open') ? sections : details).push(section);
    } else if (tool && !base.includes(tool) && (available.has(tool) || name === 'tool:iphone_files')) {
      if (active.has(tool)) details.push(section);
    } else {
      sections.push(section);
    }
  }
  // The snapshot is frozen per conversation and can be large. Keep it last, outside the shared
  // prefix and the runtime reminder, which the engine reissues whenever one of its facts changes.
  const memory = section => section.name === 'ios:memory' || section.name === 'pallas:memory';
  assembly.sections = sections.filter(s => !memory(s)).concat(sections.filter(memory));
  // Upstream sorts by name. Keep its deterministic order within each part, including on routes
  // that put all declarations ahead of the system prompt.
  assembly.tools = assembly.tools.filter(t => base.includes(t.name)).concat(assembly.tools.filter(t => !base.includes(t.name)));
  // Only this request needs these directions. Including them in a saved context snapshot would
  // re-send every earlier guide and every other runtime fact after each load and on the next turn.
  if (details.length) return {
    source: { kind: 'host-context', name: 'pallas:tool-guides' },
    content: [{ type: 'text', text: P.guide(render({ sections: details, variables: assembly.variables })) }],
  };
}

function load(step, { names = [], query = '' }) {
  const keyword = query.trim().toLowerCase();
  const wanted = [...new Set(names.map(n => n.trim()).filter(Boolean))];
  if (!step || wanted.length > 12 || (!keyword && !wanted.length)) return P.invalid;
  const { available, requested } = step;
  const found = [], missing = [], lines = [];
  for (const name of wanted) {
    if (available.has(name) || (name === 'visual' && step.visual)) {
      requested.add(name);
      found.push(name);
    } else missing.push(name.slice(0, 100));
  }
  if (found.length) lines.push(P.loaded(found));
  if (missing.length) lines.push(P.unknown(missing));
  if (keyword) {
    const words = keyword.split(/[\s_]+/).filter(Boolean);
    const matches = [...available.values()].filter(t => {
      const text = (t.name.replaceAll('_', ' ') + ' ' + t.description).toLowerCase();
      return words.every(word => text.includes(word));
    });
    lines.push(P.matches(matches.map(t => t.name).sort().slice(0, 24)));
  }
  return lines.join('\n');
}

function create(profile = ios) {
  const loaders = new WeakSet(), turns = new WeakMap(), steps = new WeakMap();

  function register(ctx, defineTool) {
    const loader = defineTool({
      name: LOADER, description: P.description,
      parameters: {
        names: { type: 'array', items: { type: 'string' }, description: P.names },
        query: { type: 'string', description: P.query },
      },
      output: { schema: { type: 'string' }, render: (_, value) => [{ type: 'text', text: value }] },
      async execute(args, exec) {
        exec.signal.throwIfAborted();
        return load(steps.get(exec.toolSet), args);
      },
    });
    loaders.add(loader);
    ctx.tools.register(loader);
  }

  function select(admitted, agent, turn, selection, messages) {
    const available = admitted.view(agent);
    // Presets without the loader (including a restricted child) retain native tool presentation.
    if (!loaders.has(available.get(LOADER))) return;
    const apple = profile === ios && selection.provider === cloud.ROUTE;
    if (apple) for (const name of available.keys()) if (!cloud.supportsTool(name)) available.delete(name);
    const small = profile === ios && selection.provider === local.ROUTE;
    if (small) for (const name of available.keys()) if (!local.TOOLS.has(name)) available.delete(name);
    let state = turns.get(agent);
    if (!state || state.turn !== turn || state.provider !== selection.provider || state.model !== selection.model) {
      state = { turn, provider: selection.provider, model: selection.model, requested: recentlyUsed(agent.session, turn) };
      turns.set(agent, state);
    }
    const { requested } = state;
    for (const message of messages) {
      if (message.source?.kind === 'schedule') requested.add('task_notes');
      if (message.content?.some(block => block.type === 'image')) requested.add('read_image');
      if (mcp.asked(message) || profile === ios && mcp.askedSkill(message)) requested.add(mcp.NAME);
    }
    profile.activate?.(available, requested, messages, agent);
    const active = new Set([...profile.base, ...requested].filter(name => available.has(name)));
    if (apple && available.has('apple_calendar')) active.add('apple_calendar');
    // The model on this phone has no loader: a handful of tools, the same in every request, so that it reads them once.
    if (small) for (const name of available.keys()) active.add(name);
    if ([...active].some(name => name.startsWith('browser_')) && available.has('web_search')) active.add('web_search');
    const toolSet = {
      dispose: () => admitted.dispose(),
      // Group setup can enumerate assignable names. Only view() supplies executable tools.
      catalog: scope => admitted.view(scope).keys(),
      view(scope) {
        const current = admitted.view(scope);
        for (const name of current.keys()) if (!active.has(name)) current.delete(name);
        return current;
      },
    };
    const step = { requested, available, apple, small };
    steps.set(toolSet, step);
    // Rebase on removals, including when resuming a session created before lazy loading. Otherwise
    // providers with in-history updates could keep sending previously declared, now absent schemas.
    const reset = agent.session.requestHeader()?.tools?.some(tool => !active.has(tool.name));
    return { toolSet, reset, compose(assembly, render) {
      return compose(assembly, step, active, render, profile);
    } };
  }
  return { register, select };
}

// Let pi-ai decide whether a route supports caching. Replace only a key it already emits.
// Session headers, transport affinity, tool calls and replay identities remain session-specific.
function payload(system, transform, common = P.common) {
  if (!system?.startsWith(common)) return transform;
  return (body, model) => {
    const value = transform?.(body, model) ?? body;
    if (typeof value.prompt_cache_key === 'string') value.prompt_cache_key = cacheKey(common);
    return value;
  };
}

// No agent, working directory, live assembly, history or tool execution. Read only the
// shipped definitions from the preset scope. A plugin's directory never enters a warmup.
async function warm({ ctx, scope }, signal, profile, initial) {
  const route = ctx.get('agentDefaultModel')?.currentSelection();
  if (!route?.provider || !route.model || route.provider === cloud.ROUTE || route.provider === local.ROUTE) return;
  if (route.provider !== initial.provider || route.model !== initial.model) return;
  if (ctx.get('agentPresets')?.defaultId !== 'standard') return;
  const llm = ctx.get('llm');
  const { createUserMessage } = await import('@deepseek-ai/dsh-llm');
  const registry = ctx.get('tools'), web = ctx.get('web');
  // Mirror the checks of the conditional base tools without resolving any other tools (their
  // predicates may require a real agent, files or permissions).
  const offered = {
    web_fetch: () => web?.fetchReady(route.provider),
    web_search: () => web?.searchReady(route.provider),
  };
  const base = new Map();
  for (const name of [...profile.base].sort()) {
    if (Object.hasOwn(offered, name) && !await offered[name]()) continue;
    // Not every build has them all: bash needs the Linux machine.
    const tool = registry.get(name, scope);
    if (tool) base.set(name, tool);
  }
  const tools = registry.schemas(scope, { view: () => base });
  signal.throwIfAborted();
  const call = await llm.prepareCall({ ...route, maxTokens: 16 }, signal);
  const messages = [createUserMessage({ source: { kind: 'pallas-warmup' }, content: [{ type: 'text', text: P.warmup }] })];
  signal.throwIfAborted();
  for await (const chunk of call.stream({ ...call.config, purpose: 'pallas-warmup', sessionId: cacheKey(profile.common),
    system: profile.common, tools, messages, signal })) {
    if (chunk.type === 'finish' || signal.aborted) break;
  }
}

// Start once after the listener is ready. A real turn wins even during model preparation.
function install(profile = ios) {
  const context = create(profile);
  let preset, started = false;
  const controller = new AbortController();
  globalThis[Symbol.for('dsh.ios.context')] = {
    select: context.select, payload: (system, transform) => payload(system, transform, profile.common),
    mounted(ctx, id, scope) {
      if (id === 'standard' && !started) preset = { ctx, scope };
    },
  };
  const hook = Symbol.for('dsh.ios.memoryTool'), previous = globalThis[hook];
  globalThis[hook] = (current, defineTool) => {
    previous?.(current, defineTool);
    context.register(current, defineTool);
    current.on('session/event', (_, event) => {
      if (event.type === 'turn/start' && !controller.signal.aborted) controller.abort();
    });
  };
  return function ready() {
    if (started) return;
    started = true;
    const target = preset;
    preset = undefined;
    if (!target || controller.signal.aborted) return;
    // A newly added account or model must not inherit a pending request from startup.
    let initial;
    try { initial = target.ctx.get('agentDefaultModel')?.currentSelection(); } catch { return; }
    if (!initial?.provider || !initial.model) return;
    setTimeout(() => {
      if (controller.signal.aborted) return;
      const signal = AbortSignal.any([controller.signal, AbortSignal.timeout(10000)]);
      warming.run(true, () => warm(target, signal, profile, initial)).catch(() => {});
    }, 750).unref();
  };
}

module.exports = { create, install, payload, isWarming: () => warming.getStore() === true };
