// Dreaming: a pass that reads the conversations since the last pass and the two memory files, and
// has the default chat model say what should change — duplicates merged, the newer of two
// contradicting entries kept, past plans moved to the past or dropped, lasting facts that were
// never written down added. Each entry of the answer also says which group it belongs in; that goes
// to memories/entries.json for the app's pages (memory.cjs), never into the two files.
//
// The answer holds the changes, not the files. Until 2026-12-22 it was both files written out again:
// for full files some 8,700 tokens, three minutes on a model running on the person's own Mac, so a pass
// ran into its time limit or, when it did not, was thrown away whole because one file came out over its
// limit — every hour, with the model held all the while.
//
// Safety: what the answer does not mention stays as it is. A new entry that must not be stored is left
// out, and so are the additions a full file has no room for; the rest of the answer counts. The changed
// files go to temporary files first and then replace the real ones; a failed pass changes nothing.
// Before every replacement the current files are kept in memories/backup, which 「恢复上一版」 puts back.
// memories/state.json remembers how far the passes have read, and what the last failure was.
//
// Time: a pass is stopped when the model says nothing for a while or it takes too long altogether
// (LIMITS). On the Mac, where the model may be one on the same machine that answers one request at a
// time, it also gives way as soon as a conversation starts working. After failures in a row the
// automatic passes come further and further apart (waitAfter).
//
// The native host asks for a pass over the command pipe: {"memoryDream": "<id>", "mode": "auto"}
// when the app comes to the front (switch on, a day since the last pass), "now" for 立即整理,
// "restore" for 恢复上一版. The engine answers {"memoryDreamReply": "<id>", "status": …}.
const fs = require('node:fs');
const path = require('node:path');
const memory = require('./memory.cjs');
const P = require('./prompts/dream.cjs');
let L;

/** Bytes of conversation one pass reads; what does not fit waits for the next pass. */
const BUDGET = 48 * 1024;
/** Room for the changes, a first sorting of every entry included, and for a model that reasons first (some 4,000 tokens for one on this Mac). */
const OUTPUT_TOKENS = 16000;
/**
 * How long a call may take, ms. [total]: the whole pass; [summary]: writing the paragraphs the memory pages
 * open with; [stall]: either one without a word from the model (it may be loading, or answering someone
 * else first); [yields]: give way to a conversation that starts working.
 * The iPhone app stops waiting for a pass after 200 seconds (App/MemoryPage.swift) and for the paragraphs after
 * 120, and iOS takes its background time back on its own. The Mac app waits for the paragraphs longer than this.
 */
const LIMITS = {
  phone: { total: 180000, summary: 90000, stall: 180000, yields: false },
  mac: { total: 600000, summary: 600000, stall: 180000, yields: true },
};
/** How often a running call is looked at, ms. */
const LOOK_MS = 500;
const HOUR = 3600000;

/** Whether a conversation is working right now. */
const working = agents => Boolean(agents?.list().some(agent => agent.status === 'running'));

/**
 * () → whether a conversation has started working since. One that was working already does not count until it
 * has finished and starts again: a page opened while a long task runs still gets its paragraphs.
 */
function startsWorking(agents) {
  const ids = () => (agents?.list() ?? []).filter(agent => agent.status === 'running').map(agent => agent.id);
  let already = new Set(ids());
  return () => {
    const now = ids();
    const started = now.some(id => !already.has(id));
    already = new Set(now.filter(id => already.has(id)));
    return started;
  };
}

/** How long an automatic pass waits after [failures] in a row: an hour, two, four, eight, then twelve. */
function waitAfter(failures) {
  return failures > 0 ? Math.min(HOUR * 2 ** (failures - 1), 12 * HOUR) : 0;
}
/** Characters kept from one message. */
const MESSAGE_CAP = 1600;

function readJSON(file, fallback) {
  try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return fallback; }
}

function clip(text, cap = MESSAGE_CAP) {
  const chars = Array.from(text.trim());
  return chars.length > cap ? chars.slice(0, cap).join('') + '…' : chars.join('');
}

function textOf(content) {
  return (Array.isArray(content) ? content : []).filter(part => part?.type === 'text').map(part => part.text).join('').trim();
}

const isPersonMessage = event => event?.type === 'user/message' && ['user', 'user-rpc'].includes(event.data?.source?.kind);

// Device groups are not in Pallas Core, which keeps this.
let groupSaid = () => undefined;

/**
 * The person's messages and the assistant's last reply of each turn, after [after] (ms). Of a device
 * group's record only the person's own lines are theirs (what the other devices' assistants said is
 * not), each once however often the record repeats it. Nothing when the person said nothing. [asked]: takes the
 * person's messages as {n, seq, text}, which are then numbered in the lines too.
 */
function excerpt(events, after = 0, asked) {
  const lines = [];
  const finals = new Map();
  const heard = new Set();
  const person = (seq, text) => {
    const number = asked && asked.push({ n: asked.length + 1, seq, text });
    lines.push({ seq, text: P.line('user', clip(text), number) });
  };
  for (const event of events) {
    if (event.time !== undefined && event.time <= after) continue;
    const data = event.data ?? {};
    if (isPersonMessage(event)) {
      const text = textOf(data.content);
      const group = text ? groupSaid(text) : undefined;
      if (group) {
        for (const said of group) {
          if (heard.has(said)) continue;
          heard.add(said);
          person(event.seq, said);
        }
      } else if (text) person(event.seq, text);
    } else if (event.type === 'assistant/message') {
      const text = textOf(data.message?.content);
      if (text) finals.set(data.turn ?? event.seq, { seq: event.seq, text: P.line('assistant', clip(text)) });
    }
  }
  if (lines.length === 0) return [];
  return [...lines, ...finals.values()].sort((a, b) => a.seq - b.seq).map(line => line.text);
}

let looseEnds;

// What the review's answer says after an entry's text (prompts/dream.cjs): the group it belongs in,
// "[in: skill/Vinted]", and where it comes from, "[from: U2, C1]".
const FROM = /\s*\[from:([^\]]*)\]\s*$/i;
const IN = /\s*\[in:([^\]]*)\]\s*$/i;
/** A label copied from the front of an entry, which the answer should not carry. */
const COPIED = /^\(?[UM]\d+\)?[ \t]+(?=\[\d{4}-\d{2}-\d{2}\])/;

/**
 * One entry of the answer without what follows its text, the labels it named ([from], when it named any)
 * and the group it gave ([where], as written). The two may come in either order.
 */
function cited(entry) {
  let text = entry.replace(COPIED, '');
  let from, where;
  for (let found = true; found;) {
    found = false;
    const source = FROM.exec(text);
    if (source) {
      from ??= source[1].split(/[\s,，、;；]+/).map(label => label.toUpperCase()).filter(Boolean);
      text = text.slice(0, source.index).trimEnd();
      found = true;
    }
    const group = IN.exec(text);
    if (group) {
      where ??= group[1].trim();
      text = text.slice(0, group.index).trimEnd();
      found = true;
    }
  }
  return { entry: text, ...(from ? { from } : {}), ...(where ? { where } : {}) };
}

const alike = memory.alike;
/** A new entry this much like something the person took out as wrong is not written. */
const REJECTED_ALIKE = 0.8;

const PREFIX = { user: 'U', memory: 'M' };
const FILES = ['user', 'memory'];
/** Where the next entry of an answer begins when its "§" is missing. */
const NEXT = /\n(?=(?:\([UM]\d+\)[ \t]*)?\[\d{4}-\d{2}-\d{2}\])/i;
const DATED = /^\[\d{4}-\d{2}-\d{2}\]\s*\S/;

/** The entries of [old] ({user, memory}) by the label the review sees: U1 → {target, entry, text}. */
function labelsOf(old) {
  const result = {};
  for (const target of FILES) old[target].forEach((entry, index) => { result[PREFIX[target] + (index + 1)] = { target, entry, text: memory.body(entry) }; });
  return result;
}

/** The labels written in a part of the answer: "U7, M3" → ['U7', 'M3']. */
const labelsIn = text => (String(text ?? '').match(/\b[UMN]\d+/gi) ?? []).map(label => label.toUpperCase());

function part(answer, tag) {
  return new RegExp(`<${tag}>([\\s\\S]*?)</${tag}>`, 'i').exec(answer)?.[1];
}

/**
 * Both files after the changes: [edits] ({target, entry, replaces}) take the place of the first entry they
 * replace, or go to the end; the labels in [removed] go; everything else stays where it is.
 */
function compose(old, edits, removed) {
  const gone = new Set([...removed, ...edits.flatMap(edit => edit.replaces)]);
  const files = { user: [], memory: [] };
  const written = new Set();
  for (const target of FILES) {
    old[target].forEach((entry, index) => {
      const label = PREFIX[target] + (index + 1);
      if (!gone.has(label)) files[target].push(entry);
      for (const edit of edits) {
        if (edit.target !== target || written.has(edit) || !edit.replaces.includes(label)) continue;
        written.add(edit);
        files[target].push(edit.entry);
      }
    });
  }
  for (const edit of edits) if (!written.has(edit)) files[edit.target].push(edit.entry);
  return files;
}

const over = (rooms, room) => memory.used(rooms[room]) - memory.ROOMS[room].limit;

function unique(sources) {
  const seen = new Set();
  return sources.filter(source => { const key = JSON.stringify(source); return seen.has(key) ? false : (seen.add(key), true); });
}

/**
 * Where each entry of the rewritten files comes from. [old]: {user, memory} entries before the pass,
 * in the order they were labelled; [next]: the same after it; [named]: {user, memory} → entry text →
 * labels its line cited; [known]: sources.json before the pass; [gathered]: what the pass read.
 *
 * An unchanged entry keeps what it had. A new or reworded one takes the sources of the entries it
 * names and of the conversations it names (and of any reaction the pass read). One that names nothing
 * usable takes every source it could have: all the conversations of the pass and every entry that
 * went away in it. An entry that went away unnamed also leaves its sources with the new entry that
 * reads most like it. So forgetting a conversation still takes what was learned from it after the
 * review has reworded that: more may be forgotten than strictly needed, not less.
 */
function trace({ old, next, named, known, gathered }) {
  const labelled = {};
  for (const [target, prefix] of [['user', 'U'], ['memory', 'M']]) {
    old[target].forEach((entry, index) => { labelled[prefix + (index + 1)] = { target, text: memory.body(entry) }; });
  }
  const before = { user: new Set(old.user.map(memory.body)), memory: new Set(old.memory.map(memory.body)) };
  const after = { user: new Set(next.user.map(memory.body)), memory: new Set(next.memory.map(memory.body)) };
  const had = entry => known[entry.target]?.[entry.text] ?? [];
  const reactions = gathered.sources.filter(source => source.reaction);
  const result = { user: {}, memory: {} };
  const rewritten = [];
  const namedLabels = new Set();
  for (const target of ['user', 'memory']) {
    for (const text of after[target]) {
      const from = (named[target]?.[text] ?? []).filter(label => labelled[label] || Object.hasOwn(gathered.labels ?? {}, label));
      for (const label of from) if (labelled[label]) namedLabels.add(label);
      if (before[target].has(text)) { result[target][text] = known[target]?.[text] ?? []; continue; }
      rewritten.push({ target, text, declared: from.length > 0 });
      result[target][text] = from.flatMap(label => (labelled[label] ? had(labelled[label]) : [gathered.labels[label]].filter(Boolean)));
      if (from.length) result[target][text].push(...reactions);
    }
  }
  const gone = Object.entries(labelled).filter(([label, entry]) => !after[entry.target].has(entry.text) && !namedLabels.has(label)).map(([, entry]) => entry);
  for (const entry of rewritten) {
    if (!entry.declared) result[entry.target][entry.text] = [...gone.flatMap(had), ...gathered.sources];
  }
  for (const entry of gone) {
    const sources = had(entry);
    if (!sources.length) continue;
    let best, score = 0.5;
    for (const candidate of rewritten) {
      const value = alike(entry.text, candidate.text);
      if (value >= score) { best = candidate; score = value; }
    }
    if (best) result[best.target][best.text].push(...sources);
  }
  for (const target of ['user', 'memory']) for (const text of Object.keys(result[target])) result[target][text] = unique(result[target][text]);
  return result;
}

/**
 * What the pages show about each entry after a pass (memory.cjs entries.json). [placed]: {user, memory} →
 * entry text → the group its line gave; [notes]: entries.json before the pass; [at]: now, ms.
 *
 * An unchanged entry keeps its record and takes the group the review gave it. A new or reworded one that
 * names a conversation, or names nothing, was heard in this pass and is new to the person. One made only
 * of older entries keeps the first of their groups and origins, and is not news.
 */
function annotate({ old, next, named, placed, notes, at }) {
  const labelled = {};
  for (const [target, prefix] of [['user', 'U'], ['memory', 'M']]) {
    old[target].forEach((entry, index) => { labelled[prefix + (index + 1)] = notes[target]?.[memory.body(entry)]; });
  }
  const result = { user: {}, memory: {}, rejected: notes.rejected ?? [], summary: notes.summary };
  for (const target of ['user', 'memory']) {
    const before = new Set(old[target].map(memory.body));
    for (const text of next[target].map(memory.body)) {
      const where = placed?.[target]?.[text];
      if (before.has(text)) { result[target][text] = memory.placed(notes[target]?.[text] ?? {}, where); continue; }
      const from = named?.[target]?.[text] ?? [];
      const parents = from.map(label => labelled[label]).filter(Boolean);
      const heard = from.length === 0 || from.some(label => /^C\d+$/.test(label));
      const parent = parents.find(record => memory.GROUPS[target].includes(record.group));
      const origin = heard ? 'heard' : parents.find(record => record.origin)?.origin;
      result[target][text] = {
        ...memory.placed({}, where ?? (parent ? { group: parent.group, topic: parent.topic } : undefined)),
        ...(origin ? { origin } : {}), ...(heard ? { fresh: true } : {}), at,
      };
    }
  }
  return result;
}

function day(ms) {
  return memory.today(new Date(ms));
}

const SYSTEM = P.system(memory.ROOMS);
/** What the review is told now. */
let system = () => SYSTEM;

class Dreamer {
  constructor(store, home, { now = () => Date.now(), limits = LIMITS.mac } = {}) {
    this.store = store;
    this.home = home;
    this.now = now;
    this.limits = limits;
    this.stateFile = path.join(store.dir, 'state.json');
    this.backupDir = path.join(store.dir, 'backup');
    this.running = undefined;
    /** Who is told what the person said they still mean to do; set where there is a task list. */
    this.loose = undefined;
    /** Goes up whenever the person forgets something (memory.cjs erase): a pass that began before writes nothing. */
    this.generation = 0;
  }

  state() {
    return readJSON(this.stateFile, undefined);
  }

  saveState(state) {
    memory.writeAtomic(this.stateFile, JSON.stringify(state));
  }

  /** The first time memory runs, passes start from now: older conversations are not reviewed. */
  ensureState() {
    if (this.state()) return;
    try { this.saveState({ since: this.now(), seen: {} }); } catch {}
  }

  /** Session logs written to since the last pass, oldest first. */
  changedSessions(state) {
    const root = path.join(this.home, 'sessions');
    const since = state.since ?? 0;
    const found = [];
    let places = [];
    try { places = fs.readdirSync(root); } catch { return found; }
    for (const place of places) {
      let ids = [];
      try { ids = fs.readdirSync(path.join(root, place)); } catch { continue; }
      for (const id of ids) {
        if (!id.startsWith('session-')) continue;
        let mtime = 0;
        try {
          for (const name of fs.readdirSync(path.join(root, place, id))) {
            if (name.startsWith('session.')) mtime = Math.max(mtime, fs.statSync(path.join(root, place, id, name)).mtimeMs);
          }
        } catch { continue; }
        const after = Math.max(since, state.seen?.[id] ?? 0);
        if (mtime > after) found.push({ id, mtime, after });
      }
    }
    return found.sort((a, b) => a.mtime - b.mtime);
  }

  /** Conversation text for one pass, within the budget, and the state to save if the pass succeeds. */
  async gather(sessionQuery, state) {
    const parts = [];
    const sources = [];
    const seen = { ...(state.seen ?? {}) };
    let reactionRevision = state.reactionRevision || 0;
    for (const row of this.reactions?.(reactionRevision) ?? []) {
      reactionRevision = row.revision;
      if (!row.emoji || globalThis[Symbol.for('dsh.ios.privateSession')]?.(row.session) ||
          this.erased?.(row.session)?.some(r=>r.from<=row.seq && r.to>=row.seq)) continue;
      let read;
      try { read = await sessionQuery.readSession(row.session); } catch { continue; }
      const event = read?.events?.find(e=>e.seq===row.seq);
      if (!event || !['user/message','assistant/message'].includes(event.type)) continue;
      const value = event.data?.message || event.data || {};
      const content = textOf(value.content || value.blocks);
      if (!content) continue;
      parts.push(require('./prompts/memory.cjs').reaction(row.emoji,clip(content,220)));
      sources.push({session:row.session,from:row.seq,to:row.seq,reaction:true});
    }
    let used = Buffer.byteLength(parts.join('\n'));
    let through = state.through ?? state.since ?? 0;
    let left = 0;
    /** The conversations of this pass by the label the answer cites them with: C1 → its source. */
    const labels = {};
    /** What the person said in each of them, by the same label. */
    const messages = {};
    const changed = this.changedSessions(state);
    for (const [index, candidate] of changed.entries()) {
      let read;
      try { read = await sessionQuery.readSession(candidate.id); } catch { continue; }
      if (read.session?.parentSession) { seen[candidate.id] = candidate.mtime; continue; }
      // Conversations the app marks private never reach memory.
      if (globalThis[Symbol.for('dsh.ios.privateSession')]?.(candidate.id)) { seen[candidate.id] = candidate.mtime; continue; }
      // Only what the person said, and the replies to it, is learned from: a conversation the person never
      // spoke in (an automation's own run, a task handed over by another device, an ongoing task's checks)
      // makes no memory.
      if (!read.events.some(isPersonMessage)) { seen[candidate.id] = candidate.mtime; continue; }
      const lastTime = read.events.at(-1)?.time ?? candidate.mtime;
      // What the person had forgotten is never read again.
      const ranges = this.erased?.(candidate.id) ?? [];
      const kept = ranges.length ? read.events.filter(event => !ranges.some(range => event.seq >= range.from && event.seq <= range.to)) : read.events;
      let asked;
      const lines = excerpt(kept, candidate.after, asked);
      if (lines.length === 0) { seen[candidate.id] = Math.max(candidate.mtime, lastTime); continue; }
      const label = `C${Object.keys(labels).length + 1}`;
      let text = P.conversation(day(lastTime), lines, label);
      const bytes = Buffer.byteLength(text);
      if (used + bytes > BUDGET) {
        if (parts.length > 0) { left = changed.length - index; break; }
        text = Buffer.from(text).subarray(0, BUDGET).toString('utf8').replace(/�$/, '') + '\n…';
      }
      parts.push(text);
      used += Buffer.byteLength(text);
      // A source is a conversation whose text this pass actually read (not one skipped or left for later).
      const fresh = kept.filter(event => event.time === undefined || event.time > candidate.after).map(event => event.seq).filter(Number.isFinite);
      labels[label] = fresh.length ? { session: candidate.id, from: Math.min(...fresh), to: Math.max(...fresh) } : undefined;
      if (labels[label]) sources.push(labels[label]);
      messages[label] = { session: candidate.id, said: kept.filter(event => isPersonMessage(event) && (event.time === undefined || event.time > candidate.after))
        .map(event => ({ seq: event.seq, time: event.time ?? lastTime, text: textOf(event.data?.content) })) };
      seen[candidate.id] = Math.max(candidate.mtime, lastTime);
      through = Math.max(through, lastTime);
    }
    return { transcript: parts.join('\n\n'), conversations: parts.length, left, sources, labels, messages, next: { ...state, seen, through, reactionRevision } };
  }

  /**
   * What the answer changes: [edits] {target, entry, replaces}, the labels [removed], and per target and entry
   * text what each written entry [named] as its sources and where it is [placed]; or an error. [old]: {user,
   * memory} entries as the review saw them; [rejected]: what the person took out as wrong.
   */
  parseAnswer(answer, old, rejected = []) {
    if (part(answer, 'user') === undefined || part(answer, 'memory') === undefined) return { error: 'answer_format' };
    const labelled = labelsOf(old);
    const removed = new Set(labelsIn(part(answer, 'remove')).filter(label => labelled[label]));
    const edits = [];
    const named = { user: {}, memory: {} };
    const placed = { user: {}, memory: {} };
    let refused = 0;
    for (const target of FILES) {
      for (const { entry: written, from, where } of memory.parse(part(answer, target)).flatMap(text => text.split(NEXT)).map(cited)) {
        // A part with nothing in it that says so ("(none)") is no entry.
        if (!written || (!DATED.test(written) && !from && !where)) continue;
        const entry = DATED.test(written) ? written : `[${memory.today(new Date(this.now()))}] ${written}`;
        const text = memory.body(entry);
        const group = memory.place(target, where);
        const replaces = (from ?? []).filter(label => labelled[label]);
        const same = Object.keys(labelled).find(label => labelled[label].target === target && labelled[label].text === text);
        if (!same && (memory.refusal(text) || rejected.some(row => alike(row.text, text) >= REJECTED_ALIKE))) { refused++; continue; }
        if (from) named[target][text] = [...new Set([...(named[target][text] ?? []), ...from])];
        if (group) placed[target][text] = group;
        // Written out though nothing about it changed: it stays, and takes in the others it names.
        if (same) {
          for (const label of replaces) if (label !== same) removed.add(label);
          removed.delete(same);
          continue;
        }
        const twin = edits.find(edit => edit.target === target && memory.body(edit.entry) === text);
        if (twin) twin.replaces = [...new Set([...twin.replaces, ...replaces])];
        else edits.push({ target, entry, replaces });
      }
    }
    for (const line of (part(answer, 'place') ?? '').split('\n')) {
      const match = /^\W*([UM]\d+)\W+(.*)$/i.exec(line.trim());
      const entry = match && labelled[match[1].toUpperCase()];
      const group = entry && memory.place(entry.target, match[2].replace(/^in:\s*/i, '').replace(/\]\s*$/, ''));
      if (group) placed[entry.target][entry.text] = group;
    }
    return { edits, removed, named, placed, refused };
  }

  /**
   * Makes the changes fit: for a file that would go over its limit, or the entries on how to be with the person,
   * which are counted apart (memory.cjs ROOMS), the model is asked once which entries to take out ([ask]: (system,
   * input) → text), and those go in its order only until the rest fits. What still has no room is left out,
   * additions first. [notes]: entries.json before the pass. Returns the files and how many changes were left out.
   */
  async fit(change, old, ask, notes) {
    const { removed } = change;
    let { edits } = change;
    const drop = edit => { edits = edits.filter(other => other !== edit); };
    /** The files as they would be, with every entry in the room its group puts it in once saved. */
    const now = () => {
      const files = compose(old, edits, removed);
      const records = annotate({ old, next: files, named: change.named, placed: change.placed, notes, at: 0 });
      return { files, rooms: memory.rooms(files, records), roomOf: (target, entry) => memory.roomOf(target, records[target][memory.body(entry)]) };
    };
    for (const room of Object.keys(memory.ROOMS)) {
      const { files, rooms, roomOf } = now();
      if (over(rooms, room) <= 0) continue;
      const kept = new Map();
      for (const target of FILES) {
        old[target].forEach((entry, index) => { if (files[target].includes(entry) && roomOf(target, entry) === room) kept.set(PREFIX[target] + (index + 1), entry); });
      }
      const added = new Map(edits.filter(edit => roomOf(edit.target, edit.entry) === room).map((edit, index) => [`N${index + 1}`, edit]));
      const { title, limit } = memory.ROOMS[room];
      const rows = [...kept, ...[...added].map(([label, edit]) => [label, edit.entry])]
        .map(([label, entry]) => P.trim.entry(label, memory.length(entry), entry));
      const answer = await ask(P.trim.system, P.trim.input({ title, used: memory.used(rooms[room]), limit, entries: rows }));
      for (const label of labelsIn(part(answer, 'remove') ?? answer)) {
        if (over(now().rooms, room) <= 0) break;
        if (kept.has(label)) removed.add(label);
        const edit = added.get(label);
        if (!edit) continue;
        for (const replaced of edit.replaces) removed.add(replaced);
        drop(edit);
      }
    }
    let leftOut = 0;
    for (;;) {
      const { files, rooms, roomOf } = now();
      const inRoom = room => edits.filter(edit => roomOf(edit.target, edit.entry) === room);
      // Where nothing of this pass is left to leave out, it was over its limit before.
      const room = Object.keys(memory.ROOMS).find(name => over(rooms, name) > 0 && inRoom(name).length);
      if (!room) return { files, leftOut };
      const own = inRoom(room);
      drop(own.findLast(edit => edit.replaces.length === 0) ?? own.at(-1));
      leftOut++;
    }
  }

  /** Writes both files ([files]: their text): temporary copies, then the backup, then the replacement. */
  replace(files) {
    const temps = {};
    for (const target of ['user', 'memory']) {
      const temp = this.store.file(target) + '.dream';
      memory.writeAtomic(temp, files[target]);
      temps[target] = temp;
      // Read back what landed on disk before anything is replaced. What may be stored was checked entry by entry.
      if (fs.readFileSync(temp, 'utf8') === files[target]) continue;
      for (const t of Object.values(temps)) fs.rmSync(t, { force: true });
      throw new Error('not written');
    }
    fs.mkdirSync(this.backupDir, { recursive: true, mode: 0o700 });
    for (const target of ['user', 'memory']) {
      const current = this.store.file(target);
      memory.writeAtomic(path.join(this.backupDir, memory.TARGETS[target].file), fs.existsSync(current) ? fs.readFileSync(current, 'utf8') : '');
    }
    // What the pages knew about the entries that are about to go, for 恢复上一版.
    try { memory.writeAtomic(path.join(this.backupDir, 'entries.json'), JSON.stringify(this.store.notes())); } catch {}
    for (const target of ['user', 'memory']) fs.renameSync(temps[target], this.store.file(target));
  }

  /** Puts back the files as they were before the last pass. */
  restore() {
    const files = {};
    for (const target of ['user', 'memory']) {
      const backup = path.join(this.backupDir, memory.TARGETS[target].file);
      if (!fs.existsSync(backup)) return { status: 'skipped', reason: 'no_backup' };
      files[target] = fs.readFileSync(backup, 'utf8');
    }
    for (const target of ['user', 'memory']) memory.writeAtomic(this.store.file(target), files[target]);
    for (const target of ['user', 'memory']) fs.rmSync(path.join(this.backupDir, memory.TARGETS[target].file), { force: true });
    // The entries are back as they were, and so is what the pages knew about them; what the person took out
    // as wrong since then stays out.
    try {
      const kept = readJSON(path.join(this.backupDir, 'entries.json'), undefined);
      const wrong = this.store.notes().rejected;
      for (const row of wrong) {
        if (!memory.TARGETS[row.target]) continue;
        const entries = this.store.entries(row.target);
        const keep = entries.filter(entry => memory.body(entry) !== row.text);
        if (keep.length !== entries.length) this.store.write(row.target, keep);
      }
      if (kept) this.store.saveNotes({ ...kept, rejected: [...(kept.rejected ?? []).filter(row => !wrong.some(own => own.text === row.text)), ...wrong] });
      fs.rmSync(path.join(this.backupDir, 'entries.json'), { force: true });
    } catch {}
    const state = this.state() ?? {};
    this.saveState({ ...state, restoredAt: this.now() });
    return { status: 'restored' };
  }

  /**
   * One pass. [services]: { sessionQuery, agents, complete(system, input, signal, route, heard) → text },
   * where heard() is called whenever something arrives from the model.
   * mode "auto" needs new conversations, nobody else working and enough time since a failure; "now" runs on what
   * there is.
   */
  async run(mode, services, signal) {
    if (this.running) return { status: 'skipped', reason: 'already_running' };
    this.running = this.pass(mode, services, signal).finally(() => { this.running = undefined; });
    return this.running;
  }

  async pass(mode, { sessionQuery, agents, complete }, signal) {
    const started = this.now();
    if (!this.store.settings().enabled) return { status: 'skipped', reason: 'memory_off' };
    if (mode === 'auto' && !this.store.settings().autoDream) return { status: 'skipped', reason: 'auto_off' };
    const generation = this.generation;
    const busy = () => working(agents);
    if (busy()) return { status: 'skipped', reason: 'busy' };
    if (!sessionQuery || !complete) return { status: 'failed', reason: 'engine_not_ready' };
    this.ensureState();
    const state = this.state() ?? { since: this.now(), seen: {} };
    const since = this.now() - (state.lastFailedAt ?? 0);
    if (mode === 'auto' && since >= 0 && since < waitAfter(state.failures ?? 0)) return { status: 'skipped', reason: 'waiting' };
    const watch = this.watch(signal, busy);
    const gathered = await this.gather(sessionQuery, state);
    if (signal?.aborted) return this.failed(state, 'aborted');
    if (mode === 'auto' && gathered.conversations === 0) {
      this.saveState({ ...gathered.next, lastCheckAt: this.now() });
      try { this.loose?.took(); } catch {}
      return { status: 'skipped', reason: 'no_new_conversations' };
    }
    const today = memory.today(new Date(this.now()));
    const current = target => this.store.entries(target).join(memory.SEPARATOR);
    const old = { user: this.store.entries('user'), memory: this.store.entries('memory') };
    const before = { user: old.user.join(memory.SEPARATOR), memory: old.memory.join(memory.SEPARATOR) };
    const notes = this.store.notes();
    const sizes = Object.fromEntries(Object.entries(memory.rooms(old, notes)).map(([room, entries]) => [room, memory.used(entries)]));
    const where = record => (record?.group ? record.group + (record.topic ? '/' + record.topic : '') : undefined);
    const labelled = (target, prefix) => old[target]
      .map((entry, index) => P.entry(prefix + (index + 1), entry, where(notes[target][memory.body(entry)]))).join(memory.SEPARATOR);
    let loose;
    try { loose = this.loose?.before(); } catch {}
    let input = P.input({ today, room: P.room(sizes, memory.ROOMS), user: labelled('user', 'U'), memory: labelled('memory', 'M'), transcript: gathered.transcript,
      removed: notes.rejected.length ? P.removed(notes.rejected.map(row => row.text)) : '' }) + (loose ? '\n\n' + L.reviewInput(loose) : '');
    let rules = system() + (loose ? '\n\n' + L.review : '');
    const ask = (system, text) => watch.during((stop, heard) => complete(system, text, stop, undefined, heard));
    /** Why what the model said may no longer be used, or undefined. */
    const outdated = () => {
      if (signal?.aborted) return this.failed(state, 'aborted');
      const settings = this.store.settings();
      if (!settings.enabled) return { status: 'skipped', reason: 'memory_off' };
      if (mode === 'auto' && !settings.autoDream) return { status: 'skipped', reason: 'auto_off' };
      // The files changed meanwhile, or the person forgot something this pass may have read.
      if (this.generation !== generation || Object.entries(before).some(([target, text]) => current(target) !== text)) {
        return this.failed(state, 'memory_changed');
      }
      return undefined;
    };
    let answer;
    try {
      answer = await ask(rules, input);
    } catch (error) {
      return this.stopped(state, error);
    }
    let stop = outdated();
    if (stop) return stop;
    // What the person took out as wrong while the model was answering counts too.
    const parsed = this.parseAnswer(String(answer ?? ''), old, this.store.notes().rejected);
    if (parsed.error) return this.failed(state, parsed.error, `${String(answer ?? '').length} characters`);
    let fitted;
    try {
      fitted = await this.fit(parsed, old, async (system, text) => {
        // Without an answer here the changes are still good: what has no room is left out.
        try { return String(await ask(system, text) ?? ''); } catch (error) { if (error?.stopped && error.stopped !== 'timeout') throw error; return ''; }
      }, notes);
    } catch (error) {
      return this.stopped(state, error);
    }
    stop = outdated();
    if (stop) return stop;
    try {
      const files = { user: memory.serialize(fitted.files.user), memory: memory.serialize(fitted.files.memory) };
      // Nothing changed: the copy 恢复上一版 puts back stays the one from before the last change.
      if (FILES.some(target => fitted.files[target].join(memory.SEPARATOR) !== before[target])) this.replace(files);
    } catch (error) {
      return this.failed(state, 'write_failed', String(error?.message ?? error).slice(0, 120));
    }
    // Where the rewritten entries come from, so forgetting a conversation still takes what was learned from it.
    const next = { user: this.store.entries('user'), memory: this.store.entries('memory') };
    try {
      const known = this.store.sources?.();
      if (known) this.store.saveSources(trace({ old, next, named: parsed.named, known, gathered }));
    } catch {}
    // What the pages show about them: their groups, and which are news. Read again: the person may have kept
    // a new entry, or the pages' paragraphs may have been written, while the model was answering.
    try {
      this.store.saveNotes(annotate({ old, next, named: parsed.named, placed: parsed.placed, notes: this.store.notes(), at: this.now() }));
    } catch {}
    if (loose) try { this.loose.took(looseEnds(String(answer ?? ''), gathered.messages, loose.held)); } catch {}
    this.saveState({ ...gathered.next, lastRunAt: this.now(), lastResult: 'done', lastError: undefined, lastErrorDetail: undefined, failures: undefined,
      lastDurationMs: this.now() - started, lastLeftOut: fitted.leftOut + parsed.refused || undefined });
    return { status: 'done', conversations: gathered.conversations, left: gathered.left };
  }

  /**
   * The time of a pass, or of a call of its own: during(call) runs one model call, call(signal, heard), and throws {stopped: reason} when it
   * has to end first: "timeout" (LIMITS), "busy" (a conversation started working) or "aborted" (whoever asked for
   * the pass took it back). [total]: other than a pass's.
   */
  watch(signal, busy, total = this.limits.total) {
    const { stall, yields, look = LOOK_MS } = this.limits;
    const end = Date.now() + total;
    const during = async call => {
      const controller = new AbortController();
      let last = Date.now();
      let give;
      const ended = new Promise((_, reject) => { give = reason => { reject(Object.assign(new Error(reason), { stopped: reason })); controller.abort(); }; });
      const aborted = () => give('aborted');
      if (signal?.aborted) aborted();
      signal?.addEventListener('abort', aborted, { once: true });
      const timer = setInterval(() => {
        if (yields && busy()) give('busy');
        else if (Date.now() >= end || Date.now() - last >= stall) give('timeout');
      }, look);
      try {
        return await Promise.race([ended, controller.signal.aborted ? ended : call(controller.signal, () => { last = Date.now(); })]);
      } finally {
        clearInterval(timer);
        signal?.removeEventListener('abort', aborted);
      }
    };
    return { during };
  }

  /** The result of a pass whose model call ended with [error]. */
  stopped(state, error) {
    // The person's conversation goes first; the next pass reads the same again.
    if (error?.stopped === 'busy') return { status: 'skipped', reason: 'busy' };
    if (error?.stopped) return this.failed(state, error.stopped);
    return this.failed(state, 'model_failed', String(error?.code ?? error?.message ?? error).slice(0, 120));
  }

  /** Nothing was written. What says nothing about the next pass (taken back, edited meanwhile) does not count as a failure in a row. */
  failed(state, reason, detail) {
    const counts = !['aborted', 'memory_changed'].includes(reason);
    try {
      this.saveState({ ...state, lastFailedAt: this.now(), lastResult: 'failed', lastError: reason, lastErrorDetail: detail,
        failures: (state.failures ?? 0) + (counts ? 1 : 0) || undefined });
    } catch {}
    return { status: 'failed', reason, ...(detail ? { detail } : {}) };
  }
}

/**
 * A model call on the default chat model, as the title plugin makes its own. [maxTokens] covers the model's
 * thinking too; with [whole], an answer that reached it is refused: code "cut_off", what came in `text`.
 */
function completer(ctx, { maxTokens = OUTPUT_TOKENS, purpose = 'memory-dream', temperature, whole = false } = {}) {
  /**
   * [chosen]: a route to use instead of the default chat model (the conversation's own, for its summary);
   * [heard]: called whenever something arrives.
   */
  return async (system, input, signal, chosen, heard) => {
    const llm = ctx.get('llm');
    const selection = chosen?.provider && chosen?.model ? chosen : ctx.get('agentDefaultModel')?.currentSelection();
    if (!llm || !selection?.provider || !selection?.model) throw Object.assign(new Error('no default model'), { code: 'no_model' });
    const { BlockAssembler, createUserMessage } = await import('@deepseek-ai/dsh-llm');
    // The least reasoning the route offers is enough, as the title plugin does for its own call.
    const call = await llm.prepareCall({ provider: selection.provider, model: selection.model, maxTokens }, signal,
      (controls, model) => {
        const effort = model.reasoning?.efforts[0]?.id;
        // Reasoning routes manage sampling themselves. Only opt in for structured calls.
        if (effort !== undefined) return { ...controls, reasoningEffort: effort };
        return temperature === undefined ? controls : { ...controls, temperature };
      });
    const assembler = new BlockAssembler();
    const messages = [createUserMessage({ content: [{ type: 'text', text: input }], source: { kind: `dsh-local-${purpose}` } })];
    for await (const chunk of call.stream({ ...call.config, messages, system, purpose, signal })) {
      heard?.();
      assembler.push(chunk);
    }
    const finish = assembler.finish;
    if (finish?.kind === 'error' || finish?.kind === 'aborted') throw Object.assign(new Error(finish.failure?.message ?? finish.kind), { code: finish.failure?.code ?? finish.kind });
    const text = assembler.blocks().filter(block => block.type === 'text').map(block => block.text).join('');
    if (whole && finish?.kind === 'max-tokens') throw Object.assign(new Error('answer cut off'), { code: 'cut_off', text });
    return text;
  };
}

/** [phone]: whether this engine runs inside the iPhone app (LIMITS). */
exports.install = function install(send, store, home, { phone = false } = {}) {
  const dreamer = new Dreamer(store, home, { limits: phone ? LIMITS.phone : LIMITS.mac });
  dreamer.ensureState();
  let ctx;
  const running = new Set();
  const attach = value => { ctx = value; };
  const abort = () => { for (const controller of running) controller.abort(); };
  /** Something was forgotten: a pass under way writes nothing (whoever started it), and one asked for here stops. */
  const invalidate = () => { dreamer.generation++; abort(); };
  let summary;
  const receive = order => {
    // The new conversation's examples, when the device has no on-device model: one short call on
    // the default chat model. The host checks what comes back; an empty value keeps its own.
    if (typeof order?.starterIdeas === 'string') {
      const id = order.starterIdeas;
      const controller = new AbortController();
      const timer = setTimeout(() => controller.abort(), 30000);
      Promise.resolve()
        .then(() => {
          if (!ctx) throw new Error('engine not ready');
          return completer(ctx, { maxTokens: 800, purpose: 'starter-ideas' })(String(order.system ?? ''), String(order.input ?? ''), controller.signal);
        })
        .then(value => value, () => '')
        .then(value => { clearTimeout(timer); send({ starterIdeasReply: id, value: String(value ?? '') }); });
      return;
    }
    if (typeof order?.memorySummary === 'string') {
      if (summary) summary.receive(order);
      else send({ memorySummaryReply: order.memorySummary, status: 'skipped', reason: 'unavailable' });
      return;
    }
    if (typeof order?.memoryDream !== 'string') return;
    const id = order.memoryDream;
    const answer = result => send({ memoryDreamReply: id, ...Object.fromEntries(Object.entries(result).map(([k, v]) => [k, String(v)])) });
    if (order.mode === 'abort') {
      abort();
      answer({ status: 'aborted' });
      return;
    }
    if (order.mode === 'restore') {
      if (dreamer.running) { answer({ status: 'skipped', reason: 'already_running' }); return; }
      try { answer(dreamer.restore()); } catch (error) { answer({ status: 'failed', reason: 'restore_failed' }); }
      return;
    }
    const controller = new AbortController();
    running.add(controller);
    dreamer.run(order.mode === 'now' ? 'now' : 'auto', {
      sessionQuery: ctx?.get('sessionQuery'),
      agents: ctx?.get('agents'),
      complete: ctx ? completer(ctx) : undefined,
    }, controller.signal)
      .catch(error => ({ status: 'failed', reason: 'error', detail: String(error?.message ?? error).slice(0, 120) }))
      .then(result => {
        running.delete(controller);
        answer(result);
        // The entries were rewritten: so are the paragraphs about them.
        if (result.status === 'done') summary?.refresh();
      });
  };
  const reply = order => receive(order);
  return { attach, reply, receive, abort, invalidate, dreamer, summary };
};

Object.assign(exports, { Dreamer, excerpt, looseEnds, trace, annotate, cited, compose, waitAfter, startsWorking, SYSTEM, system: () => system(), BUDGET, LIMITS, completer });
