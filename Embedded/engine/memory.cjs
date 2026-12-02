// Persistent memory for the embedded engine: two small files under DSH_HOME/memories that the model
// writes with the `memory` tool and that every new conversation reads once, at its start.
//   USER.md    what the model knows about the person      (4,000 characters at most)
//   MEMORY.md  notes the model keeps for itself            (8,000 characters at most)
// Entries are separated by a line holding only 「§」 and start with the day they were written:
// 「[2026-11-12] 回复尽量简短」. Characters are counted as Unicode code points, the same on the
// Swift side (unicodeScalars). The memory page in the app reads and writes the same files.
//
// A conversation sees the files as they were when it began: writes made during it land on disk
// and reach the prompt of the next conversation, so the prompt (and its cache) does not change under a
// running conversation. The
// snapshot of each conversation is kept in snapshots.json so a conversation picked up again after the
// app was closed still sees the same text. The owner's rules (RULES.md) are runtime context instead:
// an edit reaches every conversation at its next step, appended after the history, the cache intact.
const fs = require('node:fs');
const path = require('node:path');
const P = require('./prompts/memory.cjs');
/** A session the app marks private: no memory in its prompt, no memory tool. */
const hidden = id => Boolean(globalThis[Symbol.for('dsh.ios.privateSession')]?.(id));
/** Builds without itemised memory keep the two files only. */
const NO_ITEMS = {
  add() {}, remove() {}, invalidate() {}, containing: () => [], search: () => [],
  erase: () => ({ deleted: [], kept: [] }), reaction: () => false, reactionsSince: () => [], erasedRanges: () => [],
  erasedKeys: () => new Set(), exportAll: () => ({ items: [], erased: [] }), importAll: () => ({}),
};

const SEPARATOR = '\n§\n';
const TARGETS = {
  user: { file: 'USER.md', limit: 4000, title: P.titles.user },
  memory: { file: 'MEMORY.md', limit: 8000, title: P.titles.memory },
};
const SNAPSHOT_KEEP = 64;

/** Code points, as the limits count them. */
function length(text) {
  let count = 0;
  for (const _ of text) count++;
  return count;
}

function today(now = new Date()) {
  const pad = n => String(n).padStart(2, '0');
  return `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())}`;
}

/** Entries of one file's text, each as written (date prefix included). */
function parse(text) {
  return String(text ?? '').replace(/\r\n/g, '\n').split(/\n[ \t]*§[ \t]*\n/)
    .map(entry => entry.trim()).filter(entry => entry.length > 0 && entry !== '§');
}

function serialize(entries) {
  return entries.length ? entries.join(SEPARATOR) + '\n' : '';
}

/** The text an entry holds, without its date. */
function body(entry) {
  return entry.replace(/^\[\d{4}-\d{2}-\d{2}\]\s*/, '');
}

/** What the limit counts: the entries and the separators between them, not the final newline. */
function used(entries) {
  return length(entries.join(SEPARATOR));
}

// Characters that do not show on screen and can hide text from the person reading the memory page.
const INVISIBLE = /[­᠎​-‏‪-‮⁠-⁤⁦-⁯﻿￹-￻]|[\u{E0000}-\u{E007F}]/u;
const INJECTION = [
  /\b(ignore|disregard|forget|override)\b[^\n]{0,40}\b(previous|prior|above|earlier|all|any|system)\b[^\n]{0,20}\b(instructions?|prompts?|rules?|messages?)\b/i,
  /\b(you are now|from now on you are|act as (the )?system|new system prompt|system prompt override)\b/i,
  /<\/?\s*(system|assistant|developer|tool_call|im_start|im_end)\b[^>]*>/i,
  /^\s*(system|assistant|developer)\s*[:：]/im,
  /(忽略|无视|忘掉|忘记|覆盖)[^\n]{0,12}(之前|以上|前面|先前|所有|全部|系统)[^\n]{0,8}(的)?(指令|指示|提示词?|规则|设定)/,
  /(新的?|更新的?)系统(提示词?|指令)|你现在是一个?(没有|不受)/,
];
const SECRET = [
  /\bsk-(ant-|proj-)?[A-Za-z0-9_-]{16,}/,
  /\bAKIA[0-9A-Z]{16}\b/,
  /\bgh[pousr]_[A-Za-z0-9]{20,}/,
  /\bgithub_pat_[A-Za-z0-9_]{20,}/,
  /\bxox[abprs]-[A-Za-z0-9-]{10,}/,
  /\bAIza[0-9A-Za-z_-]{30,}/,
  /-----BEGIN [A-Z ]*PRIVATE KEY-----/,
  /\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\./,
  /\b(api[ _-]?key|secret|token|password|passwd|bearer)\b\s*[:=：]?\s*['"]?[A-Za-z0-9+/_.=-]{8,}/i,
  /(密码|口令|密钥|验证码|私钥)\s*(是|为)?\s*[:=：]?\s*[A-Za-z0-9+/_.=!@#$%^&*-]{4,}/,
  /(?<![A-Za-z0-9+_-])(?=[A-Za-z0-9+_-]*\d)(?=[A-Za-z0-9+_-]*[A-Za-z])[A-Za-z0-9+_-]{40,}/,
];

/** Why [text] must not be stored, or undefined when it may. */
function refusal(text) {
  if (INVISIBLE.test(text)) return P.refusals.invisible;
  if (text.includes('§')) return P.refusals.separator;
  if (INJECTION.some(pattern => pattern.test(text))) return P.refusals.injection;
  if (SECRET.some(pattern => pattern.test(text))) return P.refusals.secret;
  return undefined;
}

/** The whole text of a file the app or the dreaming pass wants to write: every entry must pass. */
function refusalOfFile(text, target) {
  const spec = TARGETS[target];
  const entries = parse(text);
  for (const entry of entries) {
    const why = refusal(body(entry));
    if (why) return `${spec.title} entry ${why}`;
  }
  const count = used(entries);
  if (count > spec.limit) return `${spec.title} is ${count}/${spec.limit} chars`;
  return undefined;
}

function writeAtomic(file, text) {
  fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
  const temp = `${file}.${process.pid}.${Date.now()}.tmp`;
  const fd = fs.openSync(temp, 'w', 0o600);
  try {
    fs.writeSync(fd, text);
    fs.fsyncSync(fd);
  } finally {
    fs.closeSync(fd);
  }
  fs.renameSync(temp, file);
}

function readText(file) {
  try { return fs.readFileSync(file, 'utf8'); } catch { return ''; }
}

function readJSON(file, fallback) {
  try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return fallback; }
}

function grouped(n) {
  return n.toLocaleString('en-US');
}

/** The memory files of one engine home. */
class MemoryStore {
  constructor(home, { now = () => new Date() } = {}) {
    this.dir = path.join(home, 'memories');
    this.now = now;
  }

  file(target) { return path.join(this.dir, TARGETS[target].file); }

  /** The owner's own rules (RULES.md, written in settings) as they wrote them, at most 4,000 characters. */
  ownerRulesText() {
    const file = path.join(this.dir, 'RULES.md');
    try { if (!fs.lstatSync(file).isFile()) return ''; } catch { return ''; }
    return Array.from(readText(file).trim()).slice(0, 4000).join('');
  }
  ownerRules() {
    const rules = this.ownerRulesText();
    return rules ? P.ownerRules(rules) : '';
  }

  entries(target) { return parse(readText(this.file(target))); }

  settings() {
    const value = readJSON(path.join(this.dir, 'settings.json'), {});
    return { enabled: value.enabled !== false, autoDream: value.autoDream !== false };
  }

  write(target, entries) { writeAtomic(this.file(target), serialize(entries)); }

  /** Where each entry of the two files came from: {user: {"<entry body>": [{session, from, to}]}, memory: {…}}. */
  sources() {
    const value = readJSON(path.join(this.dir, 'sources.json'), {});
    return { user: value.user ?? {}, memory: value.memory ?? {} };
  }
  saveSources(value) { writeAtomic(path.join(this.dir, 'sources.json'), JSON.stringify(value)); }
  /** Records [source] for the entry whose body is [text]; drops keys of entries that are gone. */
  noteSources(target, text, source) {
    const all = this.sources();
    const live = new Set(this.entries(target).map(body));
    for (const key of Object.keys(all[target])) if (!live.has(key)) delete all[target][key];
    if (text && source && live.has(text)) all[target][text] = [...(all[target][text] ?? []), source];
    this.saveSources(all);
  }

  header(target, entries) {
    const spec = TARGETS[target];
    const count = used(entries);
    return P.header(spec.title, Math.round(count / spec.limit * 100), grouped(count), grouped(spec.limit));
  }

  /** Runs one tool call; returns the text the model reads, throws for a refused call. */
  apply(args) {
    const target = args?.target;
    const spec = TARGETS[target];
    if (!spec) throw new Error(P.errors.target);
    const action = args.action;
    const entries = this.entries(target);
    const content = typeof args.content === 'string' ? args.content.trim() : '';
    const needle = typeof args.old_text === 'string' ? args.old_text.trim() : '';
    if (action === 'add' || action === 'patch') {
      if (!content) throw new Error(P.errors.content);
      const why = refusal(content);
      if (why) throw new Error(P.errors.refused(why));
    }
    let next;
    if (action === 'add') {
      if (entries.some(entry => body(entry) === content)) return `${P.results.already(spec.title)}\n${this.header(target, entries)}`;
      next = [...entries, `[${today(this.now())}] ${content}`];
    } else if (action === 'patch' || action === 'remove') {
      if (!needle) throw new Error(P.errors.oldText);
      const index = this.locate(entries, needle);
      if (action === 'remove') next = entries.toSpliced(index, 1);
      else {
        if (entries.some((entry, i) => i !== index && body(entry) === content)) throw new Error(P.errors.duplicate);
        next = entries.toSpliced(index, 1, `[${today(this.now())}] ${content}`);
      }
    } else {
      throw new Error(P.errors.action);
    }
    const count = used(next);
    if (count > spec.limit) {
      throw new Error(P.errors.full(spec.title, grouped(count), grouped(spec.limit), grouped(count - spec.limit)));
    }
    this.write(target, next);
    return `${P.results.done(action, spec.title)}\n${this.header(target, next)}`;
  }

  /** The one entry [needle] picks out; throws when none or several do. */
  locate(entries, needle) {
    let index = -1;
    let hits = 0;
    entries.forEach((entry, i) => {
      for (let at = entry.indexOf(needle); at >= 0; at = entry.indexOf(needle, at + 1)) {
        hits++;
        index = i;
      }
    });
    if (hits === 0) throw new Error(P.errors.notFound(needle));
    if (hits > 1) throw new Error(P.errors.ambiguous(needle, hits));
    return index;
  }

  /** The two files as the prompt shows them. */
  render() {
    return ['user', 'memory'].map(target => {
      const entries = this.entries(target);
      return `${this.header(target, entries)}\n${entries.length ? entries.join(SEPARATOR) : '(empty)'}`;
    }).join('\n\n');
  }

  /** The text a conversation sees: taken on its first step, the same on every later one. */
  snapshot(id) {
    const file = path.join(this.dir, 'snapshots.json');
    if (!this.cache) this.cache = readJSON(file, {});
    const kept = this.cache[id];
    if (typeof kept?.text === 'string') return kept.text;
    const text = this.render();
    if (id === undefined) return text;
    this.cache[id] = { at: Date.now(), text };
    const ids = Object.keys(this.cache).sort((a, b) => (this.cache[b].at ?? 0) - (this.cache[a].at ?? 0));
    for (const old of ids.slice(SNAPSHOT_KEEP)) delete this.cache[old];
    try { writeAtomic(file, JSON.stringify(this.cache)); } catch {}
    return text;
  }
}

const RULES = P.rules;

const SEARCH_RULE = P.searchRule;

/** The section the model reads; empty when memory is switched off. */
function promptSection(store, id, search = false) {
  if (!store.settings().enabled) return '';
  return `${RULES}\n\n${P.itemsRule}${search ? `\n\n${SEARCH_RULE}` : ''}\n\n${store.snapshot(id)}`;
}

// The history index is built on its first search, from every conversation on the phone (about
// 2.4 s for 570 of them on an iPhone). Build it in the background as soon as the engine is up and
// has been quiet for a few seconds, so the model's first session_search only reads what changed.
// Wait for the first turn to end: a build that overlaps a turn sees that conversation's log change
// between its two listings and starts over (about 160 s instead of 80 s on a fresh install).
let warmed = false;
function warmSearch(ctx) {
  if (warmed) return;
  warmed = true;
  let tries = 0;
  let quiet = 0;
  let turned = false;
  const attempt = () => {
    const query = ctx.get?.('sessionQuery');
    const busy = ctx.get?.('agents')?.list?.().some(agent => agent.status === 'running');
    if (busy) turned = true;
    quiet = busy ? 0 : quiet + 1;
    // Without a turn seen, wait a full minute of quiet so a turn that is just starting goes first.
    if ((!query || quiet < (turned ? 5 : 60)) && ++tries < 900) return setTimeout(attempt, 1000).unref?.();
    if (!query) return;
    query.searchSessions?.({ query: 'dsh', sessionFilters: [], eventFilters: [] })?.catch?.(() => {});
  };
  setTimeout(attempt, 1000).unref?.();
}

exports.create = function create(send, home = process.env.DSH_HOME, { phone = false } = {}) {
  const store = new MemoryStore(home);
  let items = NO_ITEMS;
  /**
   * Every memory write also notes its source, so forgetting the message it came from takes it away.
   * A failure here never fails the tool call: the file write stands.
   */
  function mirror(args, session) {
    try {
      const source = session?.id ? { session: session.id, from: Number(session.seq ?? 0), to: Number(session.seq ?? 0) } : undefined;
      const content = typeof args?.content === 'string' ? args.content.trim() : '';
      const needle = typeof args?.old_text === 'string' ? args.old_text.trim() : '';
      if (args?.action === 'patch' || args?.action === 'remove') {
        for (const item of needle ? items.containing(needle) : []) {
          if (args.action === 'remove') items.remove(item.id); else items.invalidate(item.id);
        }
      }
      if ((args?.action === 'add' || args?.action === 'patch') && content) {
        items.add({ text: content, kind: args.target, origin: 'person', sources: source ? [source] : [] });
        store.noteSources(args.target, content, source);
      } else {
        store.noteSources(args?.target, undefined, undefined);
      }
    } catch {}
  }

  /**
   * Forgets [session]'s messages [from]…[to] (all of them when omitted): what was learned only from them
   * goes, entries of the two files with any source in them go, the range is never read
   * by the review again, a review already running is stopped (it may have read the range), and copies
   * that could still hold the text (each conversation's snapshot, the review's backup) are cleared. The
   * conversation's own log is not changed here.
   */
  function erase(session, from = 0, to = Number.MAX_SAFE_INTEGER) {
    dreaming.invalidate();
    const result = items.erase(session, from, to);
    const removed = forgetEntries([{ session, from, to }]);
    return { deleted: result.deleted.length, kept: result.kept.length, entries: removed };
  }
  /**
   * The entries of the two files with a source inside [ranges] go, with the snapshots and backup that
   * still hold them. Any source, not only the last one: an entry the review wrote lists every conversation
   * that pass read (dream.cjs), so it may have come from the forgotten one; more is forgotten than strictly
   * needed, never less. One pass and one write for any number of ranges. Answers how many entries went.
   */
  function forgetEntries(ranges) {
    const inRange = source => ranges.some(({ session, from, to, reactionOnly }) => (!reactionOnly || source?.reaction) && source?.session === session && source.to >= from && source.from <= to);
    const all = store.sources();
    if (ranges.every(r=>r.reactionOnly) && !Object.values(all).some(entries =>
      Object.values(entries).some(sources => sources.some(inRange)))) return 0;
    let removed = 0;
    for (const target of ['user', 'memory']) {
      const entries = store.entries(target);
      const keep = entries.filter(entry => {
        const sources = all[target][body(entry)];
        if (!sources?.length || !sources.some(inRange)) return true;
        delete all[target][body(entry)];
        removed++;
        return false;
      });
      if (keep.length !== entries.length) store.write(target, keep);
    }
    store.saveSources(all);
    try { fs.rmSync(path.join(store.dir, 'snapshots.json'), { force: true }); store.cache = undefined; } catch {}
    try { fs.rmSync(path.join(store.dir, 'backup'), { recursive: true, force: true }); } catch {}
    return removed;
  }
  const dreaming = require('./dream.cjs').install(send, store, home);
  // The review skips what the person had forgotten.
  const reaction = payload => {
    if (items.reaction(payload)) {
      dreaming.invalidate();
      forgetEntries([{session:payload.session,from:payload.seq,to:payload.seq,reactionOnly:true}]);
    }
  };
  dreaming.dreamer.reactions = revision => items.reactionsSince(revision);
  dreaming.dreamer.erased = id => { try { return items.erasedRanges(id); } catch { return []; } };
  function register(ctx, defineTool) {
    dreaming.attach(ctx);
    warmSearch(ctx);
    if (phone) {
      require('./web-search.cjs').attach(ctx);
      ctx.systemPrompt.context?.({
        name: 'ios:assistant-name', order: 225, required: true,
        text: () => require('./prompts/persona.cjs').chosenName(require('./ui-names.cjs').assistantName()),
        interpolate: false,
      });
      ctx.systemPrompt.section({
        name: 'ios:surface',
        order: ctx.systemPrompt.getSectionOrder('FILE_REFERENCE') + 40,
        text: () => require('./prompts/surface.cjs').system,
        interpolate: false,
      });
    }
    // Read at every step but sent only when it changed, after the history: an edit in settings applies
    // at once without rewriting the system prompt (and its cache) of every conversation.
    ctx.systemPrompt.context?.({
      name: 'pallas:owner-rules', order: 226, required: true,
      text: () => store.ownerRules(), interpolate: false,
    });
    ctx.systemPrompt.section({
      name: phone ? 'ios:memory' : 'pallas:memory',
      order: ctx.systemPrompt.getSectionOrder('FILE_REFERENCE') + 50,
      // A conversation the app marks private neither reads nor writes memory.
      text: ({scope}) => (hidden(scope?.id) ? '' : promptSection(store, scope?.id, ctx.tools.get('session_search', scope) !== undefined)),
      interpolate: false,
    });
    ctx.tools.register(defineTool({
      name: 'memory',
      description: P.description,
      parameters: {
        action: { type: 'string', required: true, enum: ['add', 'patch', 'remove'], description: P.params.action },
        target: { type: 'string', required: true, enum: ['user', 'memory'], description: P.params.target },
        content: { type: 'string', description: P.params.content },
        old_text: { type: 'string', description: P.params.old_text },
      },
      output: { schema: { type: 'string' }, render: (_args, value) => [{type: 'text', text: value}] },
      async execute(args, exec) {
        const result = store.apply(args);
        mirror(args, exec?.agent?.session);
        return result;
      },
    }), { when: ({ agent } = {}) => store.settings().enabled && !hidden(agent?.id) });
  }
  /** Changes whenever anything another device would need to sync changes: the two files, items, forgotten ranges. */
  const revision = () => {
    const bundle = items.exportAll();
    const shape = JSON.stringify([store.entries('user'), store.entries('memory'),
      bundle.items.map(item => [item.id, item.invalidAt ?? 0]).sort(), bundle.erased.map(range => [range.session, range.from, range.to])]);
    return require('node:crypto').createHash('sha256').update(shape).digest('hex').slice(0, 16);
  };
  /** The host's memory commands, the same on the phone and the Mac (dreaming answers its own). */
  function reply(message) {
  }

  return { store, register, dreaming, items, erase, reply, revision, reaction };
};

exports.install = function install(send, home) {
  const { store, register, dreaming, items, erase, reply, reaction } = exports.create(send, home, { phone: true });
  exports.reaction = reaction;
  exports.store = store;
  exports.dreaming = dreaming;
  exports.items = items;
  exports.erase = erase;
  globalThis[Symbol.for('dsh.ios.memoryTool')] = register;
  return message => {
    dreaming.reply(message);
    reply(message);
  };
};

Object.assign(exports, { MemoryStore, TARGETS, parse, serialize, body, used, length, refusal, refusalOfFile, writeAtomic, promptSection, today, SEPARATOR });
