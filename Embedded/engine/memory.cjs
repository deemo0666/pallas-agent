// Persistent memory for the embedded engine: two small files under DSH_HOME/memories that the model
// writes with the `memory` tool and that every new conversation reads once, at its start.
//   USER.md    what the model knows about the person      (4,000 characters at most)
//   MEMORY.md  notes the model keeps for itself            (8,000 characters at most)
// Entries on how to be with the person (group "manner", 相处经验 on Pallas's page) stand in either file and are counted
// apart from both: 2,000 characters together, so they and what is known about the person do not push each other out.
// Entries are separated by a line holding only 「§」 and start with the day they were written:
// 「[2026-11-12] 回复尽量简短」. Characters are counted as Unicode code points, the same on the
// Swift side (unicodeScalars). The memory page in the app reads and writes the same files.
//
// A conversation sees the files as they were when it began: writes made during it land on disk
// and reach the prompt of the next conversation, so the prompt (and its cache) does not change under a
// running conversation. The
// snapshot of each conversation is kept in snapshots.json so a conversation picked up again after the
// app was closed still sees the same text. Pallas's character (SOUL.md, the person's own words) is runtime
// context instead: an edit reaches every conversation at its next step, appended after the history, the cache intact.
//
// entries.json holds what the app's pages show about an entry beyond its text, by the entry's text:
// the group it sits in (关于你's 身边的人, 学会的's topics), who put it there (the person asked, the
// review heard it, the person typed it), and whether the person has yet to see it (新记下的). It also
// holds the review's few sentences about the person and what the person took out as wrong, which the
// review never writes back. The model never reads this file; only the engine writes it.
const fs = require('node:fs');
const path = require('node:path');
const P = require('./prompts/memory.cjs');
const persona = require('./prompts/persona.cjs');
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
/** What has a size of its own: each file without its entries on how to be with the person, and those of both together. */
const ROOMS = { ...TARGETS, manner: { limit: 2000, title: P.titles.manner } };
const SNAPSHOT_KEEP = 64;
/** Where an entry sits on the pages: its group, and for a skill the topic ("skill/Vinted"). */
const GROUPS = {
  user: ['self', 'people', 'matters', 'things', 'accounts', 'habits', 'manner'],
  memory: ['manner', 'skill', 'note'],
};
/** How many of the things the person took out as wrong are remembered. */
const REJECTED_KEEP = 60;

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

/** Which of ROOMS an entry of [target] counts in; [record] is what entries.json holds about it. */
const roomOf = (target, record) => (record?.group === 'manner' ? 'manner' : target);
/** The entries of [files] ({user, memory}) by the room they count in; [records]: {user, memory} → entry text → record. */
function rooms(files, records) {
  const result = { user: [], memory: [], manner: [] };
  for (const target of ['user', 'memory']) for (const entry of files[target]) result[roomOf(target, records?.[target]?.[body(entry)])].push(entry);
  return result;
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

/** How alike two entries read, 0…1, by the pairs of characters they share. */
function alike(a, b) {
  const pairs = text => { const chars = Array.from(text.replace(/\s+/g, '')); return new Set(chars.slice(1).map((c, i) => chars[i] + c)); };
  const x = pairs(a), y = pairs(b);
  if (x.size === 0 || y.size === 0) return 0;
  let shared = 0;
  for (const pair of x) if (y.has(pair)) shared++;
  return shared / (x.size + y.size - shared);
}

/** "people" or "skill/Vinted" as {group, topic}; undefined when [value] names no group of [target]. */
function place(target, value) {
  if (typeof value !== 'string') return undefined;
  const [first, ...rest] = value.trim().split('/');
  const group = first.trim().toLowerCase();
  if (!GROUPS[target]?.includes(group)) return undefined;
  const topic = Array.from(rest.join('/').replace(/\s+/g, ' ').trim()).slice(0, 40).join('');
  return group === 'skill' && topic && !refusal(topic) ? { group, topic } : { group };
}

/** The pages' paragraphs as entries.json holds them (memory-summary.cjs), or nothing for what is no such record. */
function summaryOf(value) {
  if (!value || typeof value !== 'object' || typeof value.language !== 'string' || typeof value.basis !== 'string') return undefined;
  const text = key => (typeof value[key] === 'string' ? value[key] : '');
  const pages = ['about', 'character', 'learned'];
  const bases = Object.fromEntries(pages.filter(page => typeof value.bases?.[page] === 'string').map(page => [page, value.bases[page]]));
  return { language: value.language, basis: value.basis, bases, at: Number(value.at) || 0, ...Object.fromEntries(pages.map(page => [page, text(page)])) };
}

/** What entries.json holds, from whatever [value] was read: maps of records, the pages' paragraphs, the rejected list. */
function notesOf(value) {
  const records = map => Object.fromEntries(Object.entries(map && typeof map === 'object' && !Array.isArray(map) ? map : {})
    .filter(([, record]) => record && typeof record === 'object' && !Array.isArray(record)));
  return {
    user: records(value?.user), memory: records(value?.memory),
    summary: summaryOf(value?.summary),
    rejected: (Array.isArray(value?.rejected) ? value.rejected : []).filter(row => typeof row?.text === 'string' && row.text),
  };
}

/** [record] moved to [where] ({group, topic}); a group without a topic drops the old one. */
function placed(record, where) {
  if (!where) return record;
  const { topic: _, ...rest } = record;
  return { ...rest, group: where.group, ...(where.topic ? { topic: where.topic } : {}) };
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

  /** A file only the person writes, on Pallas's page, as they wrote it: at most 4,000 characters. */
  personWrote(name) {
    const file = path.join(this.dir, name);
    try { if (!fs.lstatSync(file).isFile()) return ''; } catch { return ''; }
    return Array.from(readText(file).trim()).slice(0, 4000).join('');
  }
  /** What the person wants of Pallas in their own words, or '': its character, or the rules from before there was one. */
  ownerText() { return this.personWrote('SOUL.md') || this.personWrote('RULES.md'); }
  /** Pallas's character as every conversation is told it: the person's, or the usual one with any older rules. */
  character() {
    const own = this.personWrote('SOUL.md'), rules = own ? '' : this.personWrote('RULES.md');
    if (own) return persona.own(own);
    return rules ? persona.character + '\n\n' + P.ownerRules(rules) : persona.character;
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

  /**
   * entries.json: {user: {"<entry body>": {group, topic, origin, fresh, at}}, memory: {…}, rejected: [{target, text, at}],
   * summary: {language, basis, bases, at, about, character, learned}} (the pages' paragraphs, memory-summary.cjs).
   */
  notes() { return notesOf(readJSON(path.join(this.dir, 'entries.json'), {})); }
  /** Saves [value], without the records of entries that are no longer in the files. */
  saveNotes(value) {
    const next = { user: {}, memory: {}, rejected: (value.rejected ?? []).slice(-REJECTED_KEEP) };
    for (const target of ['user', 'memory']) {
      const live = new Set(this.entries(target).map(body));
      for (const [text, record] of Object.entries(value[target] ?? {})) if (live.has(text)) next[target][text] = record;
    }
    const summary = summaryOf(value.summary);
    if (summary && (this.entries('user').length || this.entries('memory').length)) next.summary = summary;
    writeAtomic(path.join(this.dir, 'entries.json'), JSON.stringify(next));
  }
  /**
   * The entry [text] was written by the person's wish: asked for in a conversation ([origin] "said", new to
   * them until they have seen it) or typed in the app ("typed"). It keeps the place of the entry it replaces
   * ([was]) unless [group] names one, and something like it that was taken out as wrong may come back.
   */
  wrote(target, text, { origin, was, group } = {}) {
    const all = this.notes();
    if (text !== undefined) {
      const old = (was !== undefined ? all[target][was] : undefined) ?? all[target][text] ?? {};
      const kept = old.group ? { group: old.group, ...(old.topic ? { topic: old.topic } : {}) } : {};
      all[target][text] = { ...placed(kept, place(target, group)), origin, ...(origin === 'said' ? { fresh: true } : {}), at: this.now().getTime() };
      all.rejected = all.rejected.filter(row => alike(row.text, text) < 0.6);
    }
    this.saveNotes(all);
  }
  /** The person has seen the entry [text]: it is no longer new. */
  seen(target, text) {
    const all = this.notes();
    if (all[target][text]) delete all[target][text].fresh;
    this.saveNotes(all);
  }
  /** The person said [text] is wrong: the review never writes it back (dream.cjs). */
  rejected(target, text) {
    const all = this.notes();
    delete all[target][text];
    all.rejected = [...all.rejected.filter(row => row.text !== text), { target, text, at: this.now().getTime() }];
    this.saveNotes(all);
  }

  /** The entries of both files by the room they count in. */
  rooms() { return rooms({ user: this.entries('user'), memory: this.entries('memory') }, this.notes()); }
  /** How full [room] is with [entries] in it. */
  header(room, entries) {
    const spec = ROOMS[room];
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
    const notes = this.notes();
    const content = typeof args.content === 'string' ? args.content.trim() : '';
    const needle = typeof args.old_text === 'string' ? args.old_text.trim() : '';
    if (action === 'add' || action === 'patch') {
      if (!content) throw new Error(P.errors.content);
      const why = refusal(content);
      if (why) throw new Error(P.errors.refused(why));
    }
    let next;
    let was;
    if (action === 'add') {
      if (entries.some(entry => body(entry) === content)) {
        const room = roomOf(target, notes[target][content]);
        return `${P.results.already(spec.title)}\n${this.header(room, this.rooms()[room])}`;
      }
      next = [...entries, `[${today(this.now())}] ${content}`];
    } else if (action === 'patch' || action === 'remove') {
      if (!needle) throw new Error(P.errors.oldText);
      const index = this.locate(entries, needle);
      was = body(entries[index]);
      if (action === 'remove') next = entries.toSpliced(index, 1);
      else {
        if (entries.some((entry, i) => i !== index && body(entry) === content)) throw new Error(P.errors.duplicate);
        next = entries.toSpliced(index, 1, `[${today(this.now())}] ${content}`);
      }
    } else {
      throw new Error(P.errors.action);
    }
    // The room it counts in goes by the group it will be filed under (`wrote`). Taking an entry out always fits.
    const record = action === 'remove' ? notes[target][was] : placed(notes[target][was] ?? {}, place(target, args.group));
    const room = roomOf(target, record);
    const files = { user: this.entries('user'), memory: this.entries('memory'), [target]: next };
    const inRoom = rooms(files, { ...notes, [target]: { ...notes[target], ...(action !== 'remove' && { [content]: record }) } })[room];
    const { title, limit } = ROOMS[room], count = used(inRoom);
    if (action !== 'remove' && count > limit) throw new Error(P.errors.full(title, grouped(count), grouped(limit), grouped(count - limit)));
    this.write(target, next);
    // What the pages show about it; a failure here never fails the call: the file write stands.
    try { this.wrote(target, action === 'remove' ? undefined : content, { origin: 'said', was, group: args.group }); } catch {}
    return `${P.results.done(action, spec.title)}\n${this.header(room, inRoom)}`;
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
    const own = this.rooms();
    return ['user', 'memory'].map(target => {
      const entries = this.entries(target);
      return `${this.header(target, own[target])}\n${entries.length ? entries.join(SEPARATOR) : '(empty)'}`;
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
    try { store.saveNotes(store.notes()); } catch {}
    dropCopies();
    return removed;
  }
  /** Copies that could still hold a forgotten entry: each conversation's snapshot and the review's backup. */
  function dropCopies() {
    try { fs.rmSync(path.join(store.dir, 'snapshots.json'), { force: true }); store.cache = undefined; } catch {}
    try { fs.rmSync(path.join(store.dir, 'backup'), { recursive: true, force: true }); } catch {}
  }
  /**
   * The person said the entry [text] is wrong (不对，忘掉): it leaves its file with the items that say it and
   * the copies that hold it, a review under way writes nothing, and no later review writes it back.
   * Answers whether the entry was there.
   */
  function deny(target, text) {
    dreaming.invalidate();
    const entries = store.entries(target);
    const keep = entries.filter(entry => body(entry) !== text);
    if (keep.length !== entries.length) store.write(target, keep);
    try { for (const item of items.containing(text)) items.remove(item.id); } catch {}
    store.rejected(target, text);
    store.noteSources(target, undefined, undefined);
    dropCopies();
    return keep.length !== entries.length;
  }
  const dreaming = require('./dream.cjs').install(send, store, home, { phone });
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
        text: () => persona.chosenName(require('./ui-names.cjs').assistantName()),
        interpolate: false,
      });
      ctx.systemPrompt.section({
        name: 'ios:surface',
        order: ctx.systemPrompt.getSectionOrder('FILE_REFERENCE') + 40,
        text: () => require('./prompts/surface.cjs').system,
        interpolate: false,
      });
    }
    // Read at every step but sent only when it changed, after the history: an edit on Pallas's page applies
    // at once without rewriting the system prompt (and its cache) of every conversation. The name is older than
    // the character: conversations already under way know it.
    ctx.systemPrompt.context?.({
      name: 'pallas:owner-rules', order: 226, required: true,
      text: () => store.character(), interpolate: false,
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
        group: { type: 'string', description: P.params.group },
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

  return { store, register, dreaming, items, erase, deny, reply, revision, reaction };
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

Object.assign(exports, { MemoryStore, TARGETS, ROOMS, GROUPS, roomOf, rooms, parse, serialize, body, used, length, refusal, refusalOfFile, writeAtomic, promptSection, today, alike, place, placed, SEPARATOR });
