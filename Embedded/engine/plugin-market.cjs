// The plugin_market tool: finds plugins in the plugin market (dshfind's index, the same one the app's
// 插件市场 reads) so the model can point the owner at one when none of its tools can do a job. It only
// searches: each result carries a dshlocal://market/<name> link, which opens the app's 添加插件 page,
// where the owner sees the plugin and installs it (or is told it cannot run on this device).
const P = require('./prompts/plugin-market.cjs');

const INDEX = 'https://api.dshfind.com/market/dsh-index.json';
const TTL_MS = 60 * 60 * 1000;
const LIMIT = 8;
// Plugins that only change the DSH web interface; the app leaves them out of its market too (HostMarketCatalog).
const WEB_CATEGORIES = new Set(['ui', 'skin', 'skins', 'theme', 'themes', 'client', 'clients', 'web', 'webui', 'web-ui']);
const WEB_NAME = /(?:client-ui|web-ui|webui|(?:^|[-/])(?:themes?|skins?)(?:-|$))/;

let cache; // { at, plugins }

// Plugins checked to run in the on-device engine (PluginPolicy.worksOnDevice in the app). On iOS
// the rest need a computer — they start processes or call a desktop service — so they are not offered.
const ON_DEVICE = new Set();


function localized(value) {
  if (typeof value === 'string') return value;
  if (!value || typeof value !== 'object') return '';
  const lang = String(process.env.LANG || '').toLowerCase();
  const pick = lang.startsWith('zh') ? ['zh', 'zh-CN', 'zh-Hans', 'en'] : ['en', 'zh', 'zh-CN'];
  for (const key of pick) if (typeof value[key] === 'string' && value[key].trim()) return value[key];
  return Object.values(value).find(item => typeof item === 'string' && item.trim()) || '';
}

/** The market's plugins the app could show, newest index at most an hour old. */
async function catalog(signal) {
  if (cache && Date.now() - cache.at < TTL_MS) return cache.plugins;
  const response = await fetch(INDEX, { signal, headers: { accept: 'application/json' } });
  if (!response.ok) throw new Error(P.httpError(response.status));
  const root = await response.json();
  if (root?.format !== 1 || !Array.isArray(root.plugins)) throw new Error(P.invalidIndex);
  const seen = new Set();
  const plugins = [];
  for (const row of root.plugins) {
    const name = typeof row?.name === 'string' ? row.name : '';
    if (!name || seen.has(name)) continue;
    seen.add(name);
    const meta = row.metadata && typeof row.metadata === 'object' ? row.metadata : {};
    const category = typeof meta.category === 'string' ? meta.category.toLowerCase() : '';
    if (WEB_CATEGORIES.has(category) || WEB_NAME.test(name)) continue;
    const title = localized(row.title) || name;
    const summary = localized(row.description);
    const keywords = Array.isArray(meta.keywords) ? meta.keywords.filter(word => typeof word === 'string') : [];
    const author = typeof row.author === 'string' ? row.author : '';
    const source = Array.isArray(row.versions) ? row.versions.find(entry => entry?.source)?.source : undefined;
    plugins.push({
      name, title, summary, author,
      registry: typeof source?.registry === 'string' && source.registry.startsWith('https://') ? source.registry : undefined,
      featured: Array.isArray(meta.labels) && meta.labels.includes('featured'),
      stars: Number(meta.sortKeys?.stars) || 0,
      head: `${name}\n${title}`.toLowerCase(),
      body: [summary, author, ...keywords].join('\n').toLowerCase(),
    });
  }
  cache = { at: Date.now(), plugins };
  return plugins;
}

/** Plugins matching any of the words, those matching more (and in the name or title) first. */
function search(plugins, query, limit = LIMIT) {
  const terms = [...new Set(String(query).toLowerCase().split(/[\s,，、;；|/]+/).filter(term => term.length > 0))].slice(0, 12);
  if (!terms.length) return [];
  // Latin words match at the start of a word ("track" finds "tracking", "package" not "packager"'s
  // neighbours mid-word); other scripts, written without spaces, match anywhere.
  const matchers = terms.map(term => /^[a-z0-9._-]+$/.test(term)
    ? (text => new RegExp('(?:^|[^a-z0-9])' + term.replace(/[.]/g, '\\.') + '(?![a-z0-9])', 'i').test(text) || new RegExp('(?:^|[^a-z0-9])' + term.replace(/[.]/g, '\\.') + '[a-z]{0,3}(?![a-z0-9])').test(text))
    : (text => text.includes(term)));
  const scored = [];
  for (const plugin of plugins) {
    let hits = 0, weight = 0;
    for (const matches of matchers) {
      if (matches(plugin.head)) { hits++; weight += 2; }
      else if (matches(plugin.body)) { hits++; weight += 1; }
    }
    // Every word found counts most; where it was found breaks ties.
    if (hits) scored.push({ plugin, score: hits * 10 + weight });
  }
  scored.sort((a, b) => b.score - a.score || Number(b.plugin.featured) - Number(a.plugin.featured) || b.plugin.stars - a.plugin.stars);
  return scored.slice(0, limit).map(({ plugin }) => plugin);
}

/** The result row the model sees. */
function row(plugin) {
  return {
    name: plugin.name,
    title: plugin.title,
    summary: plugin.summary.length > 240 ? plugin.summary.slice(0, 239) + '…' : plugin.summary,
    author: plugin.author || undefined,
    link: 'dshlocal://market/' + encodeURIComponent(plugin.name),
  };
}

// The app's own rule (PluginPolicy.refusal): plugins that change an interface cannot be installed in Pallas Agent.
function changesInterface(manifest) {
  return manifest?.dshGo !== undefined || manifest?.dsh?.client !== undefined || manifest?.exports?.['./client'] !== undefined;
}

const verdicts = new Map(); // name → true (installable), false (refused)

/** Whether the app would install `plugin`, from its latest package.json; unknown counts as yes (the install page checks again). */
async function installable(plugin, signal) {
  if (verdicts.has(plugin.name)) return verdicts.get(plugin.name);
  const base = (plugin.registry || 'https://registry.npmjs.org').replace(/\/+$/, '');
  try {
    const response = await fetch(`${base}/${plugin.name.replace('/', '%2F')}/latest`,
      { signal: AbortSignal.any([signal ?? new AbortController().signal, AbortSignal.timeout(8000)]), headers: { accept: 'application/json' } });
    if (!response.ok) return true;
    const verdict = !changesInterface(await response.json());
    verdicts.set(plugin.name, verdict);
    return verdict;
  } catch (error) {
    if (signal?.aborted) throw error;
    return true;
  }
}

/** The best matches the app can install, up to `limit`. */
async function find(plugins, query, signal, limit = LIMIT, onDevice = process.platform === 'ios') {
  const candidates = search(onDevice ? plugins.filter(plugin => ON_DEVICE.has(plugin.name)) : plugins, query, limit * 3);
  const allowed = await Promise.all(candidates.map(plugin => installable(plugin, signal)));
  return candidates.filter((_, index) => allowed[index]).slice(0, limit).map(row);
}

function register(ctx, defineTool) {
  // On this device only plugins checked to run here are offered; with none, every search would come back empty.
  if (process.platform === 'ios' && ON_DEVICE.size === 0) return;
  ctx.systemPrompt.section({
    name: 'tool:plugin_market',
    order: ctx.systemPrompt.getSectionOrder('TOOL_READ'),
    text: ({ scope }) => ctx.tools.get('plugin_market', scope) ? P.system : '',
  });
  ctx.tools.register(defineTool({
    name: 'plugin_market',
    description: P.description,
    parameters: {
      query: { type: 'string', required: true, description: P.params.query },
    },
    output: { schema: { type: 'string' }, render: (_args, value) => [{ type: 'text', text: value }] },
    async execute(args, exec) {
      exec.signal?.throwIfAborted();
      const query = String(args?.query ?? '').trim().slice(0, 300);
      if (!query) throw new Error(P.emptyQuery);
      const results = await find(await catalog(exec.signal), query, exec.signal);
      return JSON.stringify({ tool: 'plugin_market', ok: true, query, results });
    },
  }));
}

exports.search = (plugins, query, limit) => search(plugins, query, limit).map(row);
exports.install = function install() {
  const hook = Symbol.for('dsh.ios.memoryTool');
  const previous = globalThis[hook];
  globalThis[hook] = (ctx, defineTool) => {
    previous?.(ctx, defineTool);
    register(ctx, defineTool);
  };
};
