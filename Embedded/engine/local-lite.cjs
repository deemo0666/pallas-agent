// The model on this phone (本机模型): llama.cpp's server, which the app runs on loopback with a model it
// downloaded (App/LocalModel.swift), as the route `on-device`. Two things differ from every other route:
//
// 1. What a request carries. A 4B model reads about 300 tokens a second on an iPhone 17 Pro, and the full
//    system prompt with every tool is about 17K tokens: a minute before the first word. A request to this
//    route gets a short system prompt of its own (prompts/local-lite.cjs) with the person's memory, a few
//    tools, and the conversation without the skill catalog and the session facts those tools do not need.
//    Only the request changes: the conversation keeps the full prompt, so another model picks up from it as
//    before. The prompt and tools stay the same from one request to the next, so llama.cpp reuses what it
//    already read and only reads the new messages.
// 2. Its window. llama.cpp runs with 32K tokens, too small for the engine's own compaction (it keeps 64K of
//    room by default), so the app declares a larger window to the engine and the history is cut here instead.
// 3. What the server already read. It keeps one conversation's tokens, and none after the app starts it again
//    (each time the app comes back to the screen). A request it has to read from the start ("cold") carries
//    at most `HISTORY` tokens of history, so the first answer after coming back does not wait on a long
//    conversation; the requests after it keep that cut and only add what is new, until the window is full and
//    the history is cut back to `HISTORY` again.
//
// Before each request the app is asked to make sure the server runs (it starts the model on demand and
// stops it when the app leaves the screen, where iOS gives no GPU time). Its error, in the interface
// language, becomes the request's error.
const { randomUUID } = require('node:crypto');
const P = require('./prompts/local-lite.cjs');
const M = require('./prompts/memory.cjs');
const { estimateMessage, estimateText } = require('./compaction-fit.cjs');

const ROUTE = 'on-device';
// The context llama.cpp runs with (App/LocalModel.swift), and what is kept for the answer and its thinking.
const WINDOW = 32768;
const OUTPUT = 6144;
// The history a request carries when the server reads it from the start, and after a cut (estimated tokens;
// on the iPad the 1.7B model read about 1.7 real tokens per estimated one in a mixed Chinese/English chat).
const HISTORY = 1500;
// The tools this route offers: the ones that need no long instructions and fit what a small model does well.
const TOOLS = new Set(['memory', 'memory_search', 'apple_calendar', 'apple_contacts', 'compose_message',
  'run_shortcut', 'web_search', 'web_fetch', 'read']);
// Runtime-context sections that still apply with these tools.
const CONTEXT = new Set(['ios:assistant-name']);
// Messages this route never sends: the skill catalog and the reminders beside the person's message name tools, cards and
// helpers it does not have, and "the model changed" only confuses a small model.
const LEFT_OUT = new Set(['skill-catalog', 'model-selection', 'pallas-handoff', 'pallas-card', 'pallas-learning']);
// Notes the engine adds after the person's message (session facts, the time, what is still under way). A small model
// answers whatever comes last (on the iPad the 1.7B replied 「Time confirmed: …」 to 你好), so these go before it. A kind
// that is new here has to go into one of these two sets: taken for a turn of its own, it would be answered in the
// person's place, and a cut would start at it and drop their words (local-lite-e2e.mjs checks both).
const NOTES = new Set(['runtime-context', 'time-context', 'pallas-progress', 'pallas-unfinished']);
// How long a model may take to load before the request gives up (a 3.5 GB model loads in a few seconds).
const START_LIMIT = 180000;
const CONTEXT_HEAD = '<system-reminder>\nThe following information describes your current session:\n\n';

/** Requests this module made itself, which its listener passes on as they are. */
const mine = new WeakSet();
/** Per conversation: the id of the first message still sent after a cut. */
const cuts = new Map();
/** The conversation the server read last, and the server's start it read it in (the app's `epoch`). */
let warm = { session: undefined, epoch: undefined };

const textOf = message => (typeof message?.content === 'string' ? message.content
  : (message?.content ?? []).filter(block => block?.type === 'text').map(block => block.text).join(''));

/** The memory section's snapshot in the full system prompt, or '' (memory off, or a private conversation). */
function memoryOf(prompt) {
  const at = prompt.indexOf(M.rules);
  if (at < 0) return '';
  let rest = prompt.slice(at + M.rules.length);
  for (const rule of [M.itemsRule, M.searchRule]) if (rest.startsWith('\n\n' + rule)) rest = rest.slice(2 + rule.length);
  rest = rest.replace(/^\s+/, '');
  const end = rest.search(/\n\n# /);
  return (end < 0 ? rest : rest.slice(0, end)).trim();
}

/**
 * Pallas's character (memory.cjs) as the newest snapshot of the session's facts has it. It goes into the system prompt
 * here: a snapshot is sent once, near where the conversation starts, and that is the part this route cuts off first.
 */
const characterOf = messages => messages.findLast(message => message.source?.kind === 'runtime-context')
  ?.source.sections?.find(section => section?.name === 'pallas:owner-rules')?.text || undefined;
/** Whether what the model is told stands as it is. */
let asIs = () => false;

/** A runtime-context message with only the sections that still apply, or undefined when none do. */
function context(message) {
  const sections = (message.source?.sections ?? []).filter(section => CONTEXT.has(section?.name) && section.text);
  if (sections.length === 0) return undefined;
  const text = CONTEXT_HEAD + sections.map(section => section.text).join('\n\n') + '\n</system-reminder>';
  return { ...message, content: [{ type: 'text', text }] };
}

/** Runs of messages that can be left out together: a tool call and its result are never split. */
function units(messages) {
  const runs = [];
  let open = 0;
  for (const message of messages) {
    if (open === 0 || runs.length === 0) runs.push([]);
    runs.at(-1).push(message);
    if (message?.role === 'assistant' && Array.isArray(message.content)) open += message.content.filter(block => block?.type === 'tool-call').length;
    else if (message?.role === 'tool') open = Math.max(0, open - 1);
  }
  return runs;
}

const cost = messages => messages.reduce((sum, message) => sum + estimateMessage(message), 0);
const isNote = message => message?.role === 'user' && NOTES.has(message.source?.kind);
const startsTurn = run => run[0]?.role === 'user' && !isNote(run[0]);

/** The same messages with each message from the person moved after the notes that follow it. */
function personLast(messages) {
  const out = [];
  let held;
  for (const message of messages) {
    if (isNote(message)) { out.push(message); continue; }
    if (held) { out.push(held); held = undefined; }
    if (message?.role === 'user') held = message; else out.push(message);
  }
  if (held) out.push(held);
  return out;
}

/**
 * The history to send: from the earlier cut (or the start) while that fits — `HISTORY` when the server reads
 * it from the start, the room otherwise — else from a new cut.
 */
function fit(session, body, room, cold) {
  const runs = units(body);
  const earlier = cuts.get(session);
  const from = earlier === undefined ? 0 : runs.findIndex(run => run.some(message => message.id !== undefined && message.id === earlier));
  if (from >= 0) {
    const kept = runs.slice(from).flat();
    if (cost(kept) <= (cold ? HISTORY : room)) return kept;
  }
  // Keep the newest runs within HISTORY, starting at a message from the person; the newest run always goes,
  // even alone over the room (llama.cpp then says the request is too long).
  let start = runs.length - 1;
  let used = cost(runs[start] ?? []);
  for (let i = runs.length - 2; i >= 0; i--) {
    const next = used + cost(runs[i]);
    if (next > HISTORY) break;
    used = next;
    start = i;
  }
  while (start < runs.length - 1 && !startsTurn(runs[start])) start++;
  const kept = runs.slice(Math.max(0, start)).flat();
  const first = kept.find(message => message.id !== undefined);
  if (start > 0 && first) cuts.set(session, first.id); else cuts.delete(session);
  if (cuts.size > 64) cuts.delete(cuts.keys().next().value);
  return kept;
}

/** The request this route gets in place of `options`; `cold` when the server reads it from the start. */
function lighten(options, cold = true) {
  const messages = Array.isArray(options.messages) ? options.messages : [];
  const full = messages.findLast(message => message.role === 'system' && message.source?.kind === 'system-prompt')
    ?? messages.find(message => message.role === 'system');
  const memory = memoryOf(textOf(full));
  const body = [];
  for (const message of messages) {
    if (message.role === 'system' || message.role === 'developer') continue;
    const kind = message.source?.kind;
    if (LEFT_OUT.has(kind)) continue;
    if (kind === 'runtime-context') {
      const kept = context(message);
      if (kept) body.push(kept);
      continue;
    }
    body.push(message);
  }
  const tools = (options.tools ?? []).filter(tool => TOOLS.has(tool?.name));
  const head = { role: 'system', id: 'local-lite', source: { kind: 'system-prompt' },
    content: [{ type: 'text', text: asIs(textOf(full)) ? textOf(full) : P.system({ memory, character: characterOf(messages) }) }] };
  const fixed = estimateMessage(head) + (tools.length ? estimateText(JSON.stringify(tools)) : 0);
  const room = WINDOW - OUTPUT - fixed;
  // In order first, then cut: the newest run is always sent, and it has to be the person's message, not a note behind it.
  const kept = fit(options.sessionId ?? '', personLast(body), room, cold);
  const { toolHistory: _history, ...rest } = options;
  return { ...rest, messages: [head, ...kept], tools };
}

/** A failed request, the way the engine reports one an adapter could not make. */
const failed = message => ({ type: 'finish', reason: { kind: 'error', failure: { code: 'LOCAL_MODEL_UNAVAILABLE', message } } });

exports.install = function install(send) {
  const pending = new Map();

  /** Asks the app to have `model` loaded; resolves to `{ epoch }` (the server's start) or `{ error }`. */
  function ensure(model, signal) {
    if (typeof send !== 'function') return Promise.resolve({});
    const id = randomUUID();
    return new Promise(resolve => {
      const done = answer => {
        clearTimeout(timer);
        signal?.removeEventListener?.('abort', stop);
        pending.delete(id);
        resolve(answer);
      };
      const stop = () => done({});
      const timer = setTimeout(() => done({}), START_LIMIT);
      pending.set(id, done);
      signal?.addEventListener?.('abort', stop, { once: true });
      try { send({ localModelRequest: id, model: String(model ?? '') }); } catch { done({}); }
    });
  }

  function listener() {
    return function lite(options, next) {
      if (options?.provider !== ROUTE || mine.has(options)) return next();
      const llm = typeof this?.stream === 'function' ? this : undefined;
      if (!llm) return next();
      return (async function* () {
        const { error, epoch } = await ensure(options.model, options.signal);
        if (typeof error === 'string' && error) { yield failed(error); return; }
        // Requests with a system prompt of their own (titles, summaries, the memory review) go as they are,
        // and leave the server holding their tokens instead of a conversation's.
        if (!options.messages?.some(message => message.source?.kind === 'system-prompt')) {
          warm = { session: undefined, epoch };
          yield* next();
          return;
        }
        const session = options.sessionId ?? '';
        const cold = epoch === undefined || warm.epoch !== epoch || warm.session !== session;
        const light = lighten(options, cold);
        warm = { session, epoch };
        mine.add(light);
        yield* llm.stream(light);
      })();
    };
  }

  const hook = Symbol.for('dsh.ios.memoryTool');
  const previous = globalThis[hook];
  globalThis[hook] = (ctx, defineTool) => {
    previous?.(ctx, defineTool);
    ctx.on?.('llm/stream', listener());
  };

  /** The app's answer to a localModelRequest. */
  return function reply(message) {
    if (typeof message?.localModelReply !== 'string') return false;
    pending.get(message.localModelReply)?.({ error: typeof message.error === 'string' ? message.error : undefined,
      epoch: message.epoch === undefined ? undefined : String(message.epoch) });
    return true;
  };
};

exports.lighten = lighten;
exports.memoryOf = memoryOf;
exports.ROUTE = ROUTE;
exports.TOOLS = TOOLS;
