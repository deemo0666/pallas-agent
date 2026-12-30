// Apple's model on Private Cloud Compute, as the route `apple-cloud`. The app asks the system for it
// (App/AppleCloudModel.swift): it needs no account and no key, there is no address to send a request to, and the
// person has a daily allowance. Two things differ from every other route:
//
// 1. How a request travels. The `llm/stream` listener here answers for the route instead of the adapter: the
//    request goes to the app over the command pipe and the answer comes back in pieces. Pictures go as files.
// 2. What a request carries. The window is 32K tokens, and the full system prompt with every tool takes about half
//    of it. The request gets a short system prompt (prompts/apple-cloud.cjs), the tools below, and as much of the
//    latest conversation as fits. The conversation itself keeps everything, so another model picks up from it as
//    before. The engine's own compaction needs 64K of room, so the app declares a larger window to it and the
//    history is cut here.
//
// Engine → app: { appleCloudRequest: id, messages, tools, maxTokens } and { appleCloudCancel: id }.
// App → engine: { appleCloudReply: id, text } any number of times, then { appleCloudReply: id, done: true, calls,
// usage, stop } or { appleCloudReply: id, error: code }.
const { randomUUID } = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const P = require('./prompts/apple-cloud.cjs');
const M = require('./prompts/memory.cjs');
const permission = require('./prompts/permission.cjs');
const { estimateMessage, estimateText, unitsOf } = require('./compaction-fit.cjs');

const ROUTE = 'apple-cloud';
const WINDOW = 32768;
const OUTPUT = 4096;
// After a cut the history starts again at this share of its room, so the next requests keep the same start.
const REFILL = 0.6;
// The tools this route offers: everyday work that needs no long instructions in the system prompt.
const TOOLS = new Set(['load_tools', 'memory', 'memory_search', 'session_search', 'apple_calendar', 'apple_contacts', 'apple_photos',
  'compose_message', 'email', 'run_shortcut', 'web_search', 'web_fetch', 'browser_open', 'browser_read', 'browser_click',
  'browser_type', 'browser_back', 'read', 'iphone_files', 'present', 'ask_user_question', 'schedule_create',
  'schedule_list', 'schedule_edit']);
// Runtime-context sections that still apply with these tools.
const CONTEXT = new Set(['ios:assistant-name', 'pallas:tools']);
// Notes the engine adds after the person's message; they go before it, so the message is what gets answered.
const NOTES = new Set(['runtime-context', 'time-context']);
const CONTEXT_HEAD = '<system-reminder>\nThe following information describes your current session:\n\n';
// Texts longer than this are shortened first when the current task alone is over the room.
const LONG = 1500;
const MAX_IMAGES = 3;
const IMAGE = { maxPixels: 1536 * 1536, maxBytes: 1048576 };
// No word from the app for this long ends the request.
const SILENCE = 120000;

/** Per conversation: the id of the first message still sent after a cut. */
const cuts = new Map();

const blocksOf = message => (typeof message?.content === 'string' ? [{ type: 'text', text: message.content }] : message?.content ?? []);
const textOf = message => blocksOf(message).filter(block => block?.type === 'text').map(block => block.text).join('');
const cost = messages => messages.reduce((sum, message) => sum + estimateMessage(message), 0);
const isNote = message => message?.role === 'user' && NOTES.has(message.source?.kind);
const startsTurn = run => run[0]?.role === 'user' && !isNote(run[0]);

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

/** What the conversation's permission preset told the model, wherever in the request it was said. */
const permissionOf = text => [permission.skip(true), permission.skip(false)].find(rule => text.includes(rule)) ?? '';

/** A runtime-context message with only the sections that still apply, or undefined when none do. */
function context(message, current) {
  const sections = (message.source?.sections ?? []).filter(section => CONTEXT.has(section?.name) && section.text &&
    (section.name !== 'pallas:tools' || current));
  if (sections.length === 0) return undefined;
  const text = CONTEXT_HEAD + sections.map(section => section.text).join('\n\n') + '\n</system-reminder>';
  return { ...message, content: [{ type: 'text', text }] };
}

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

/** The middle of a long text left out. */
function shorten(text, limit) {
  if (text.length <= limit) return text;
  const keep = Math.floor(limit / 2);
  return text.slice(0, keep) + '\n' + P.cut(text.length - 2 * keep) + '\n' + text.slice(-keep);
}
const shortened = (message, limit) => ({ ...message,
  content: blocksOf(message).map(block => (block?.type === 'text' ? { ...block, text: shorten(block.text, limit) } : block)) });

/** Only the newest pictures stay pictures. */
function fewImages(messages) {
  let left = MAX_IMAGES;
  return messages.toReversed().map(message => {
    if (!blocksOf(message).some(block => block?.type === 'image')) return message;
    return { ...message, content: blocksOf(message).toReversed().map(block => (block?.type !== 'image' ? block
      : !block.offloaded && left-- > 0 ? block : { type: 'text', text: P.image })).toReversed() };
  }).toReversed();
}

/** One request's own messages (the person's, then the steps taken for it), made to fit `room`. */
function fitTurn(runs, room) {
  let kept = runs;
  // Long results of earlier steps first, then the newest step's, then the person's own message.
  for (const [from, to] of [[1, -1], [-1, undefined], [0, 1]]) {
    if (cost(kept.flat()) <= room) return kept;
    const chosen = new Set(kept.slice(from, to));
    const limit = from === 1 ? LONG : Math.max(LONG, Math.floor(room / 2));
    kept = kept.map(run => (chosen.has(run) ? run.map(message => shortened(message, limit)) : run));
  }
  // Then whole steps, the oldest first.
  let left = 0;
  while (kept.length - left > 2 && cost([...kept[0], ...kept.slice(left + 1).flat()]) > room) left++;
  if (left === 0) return kept;
  return [kept[0], [{ role: 'user', content: [{ type: 'text', text: P.steps(kept.slice(1, left + 1).filter(run => run[0]?.role === 'assistant').length) }] }], ...kept.slice(left + 1)];
}

/** The history to send: from the earlier cut (or the start) while that fits, else from a new cut. */
function fit(session, body, room) {
  const runs = unitsOf(body);
  const earlier = cuts.get(session);
  const from = earlier === undefined ? 0 : Math.max(0, runs.findIndex(run => run.some(message => message.id === earlier)));
  const whole = runs.slice(from).flat();
  if (cost(whole) <= room) return whole;
  const turn = Math.max(0, runs.findLastIndex(startsTurn));
  const current = fitTurn(runs.slice(turn), room);
  let start = turn, used = cost(current.flat());
  for (let i = turn - 1; i >= 0; i--) {
    used += cost(runs[i]);
    if (used > room * REFILL) break;
    if (startsTurn(runs[i])) start = i;
  }
  const first = runs[start].find(message => message.id !== undefined);
  if (start > 0 && first) cuts.set(session, first.id); else cuts.delete(session);
  if (cuts.size > 64) cuts.delete(cuts.keys().next().value);
  return [...runs.slice(start, turn), ...current].flat();
}

/**
 * The messages and tools this route sends for `options`, or `overflow` when a summary request is too long: the
 * summariser then asks again in parts (compaction-fit.cjs), where cutting here would lose what it has to sum up.
 * `share` below 1 sends less, after Apple counted more tokens than the estimate.
 */
function lighten(options, share = 1) {
  const all = Array.isArray(options.messages) ? options.messages : [];
  const systems = all.filter(message => message.role === 'system' || message.role === 'developer');
  const chat = systems.some(message => message.source?.kind === 'system-prompt');
  const summary = options.purpose === 'compaction';
  const full = systems.map(textOf).join('\n\n');
  const system = asIs(full) ? full : chat ? P.system({ memory: memoryOf(full), character: characterOf(all), permission: permissionOf(full + JSON.stringify(all.map(message => message.source?.sections ?? []))) })
    : [options.system, full].filter(Boolean).join('\n\n');
  const body = [];
  const latest = all.findLast(message => message.source?.kind === 'runtime-context');
  for (const message of all) {
    if (systems.includes(message)) continue;
    const kind = message.source?.kind;
    // Skill and delegation reminders name tools outside this route. A previous model's directory
    // may contain them too. Keep the latest directory and let the person's message come last.
    if (kind === 'skill-catalog' || kind === 'model-selection' || kind === 'pallas-handoff') continue;
    const kept = kind === 'runtime-context' ? context(message, message === latest) : message;
    if (kept) body.push(kept);
  }
  const tools = summary ? [] : (options.tools ?? []).filter(tool => !chat || TOOLS.has(tool?.name))
    .map(({ name, description, parameters }) => ({ name, description, parameters }));
  const head = { role: 'system', content: [{ type: 'text', text: system }] };
  const maxTokens = Math.min(options.maxTokens ?? OUTPUT, OUTPUT);
  const room = Math.floor((WINDOW - maxTokens - estimateMessage(head) - (tools.length ? estimateText(JSON.stringify(tools)) : 0)) * share);
  const light = fewImages(body);
  if (summary && cost(light) > room) return { overflow: true };
  const kept = summary ? light : fit(options.sessionId ?? '', light, room);
  return { messages: [head, ...(chat ? personLast(kept) : kept)], tools, maxTokens };
}

/** A summary request with this route's short system prompt and no tools, for the summariser to plan its parts with. */
function forSummary(options) {
  const [first, ...rest] = options.messages;
  if (first?.role !== 'system') return { ...options, tools: [] };
  const text = P.system({ memory: memoryOf(textOf(first)), character: characterOf(options.messages) });
  return { ...options, tools: [], messages: [{ role: 'system', source: { kind: 'apple-cloud' }, content: [{ type: 'text', text }] }, ...rest] };
}

const failed = code => ({ type: 'finish', reason: { kind: 'error', failure: { code, message: P.failures[code] ?? P.failures.APPLE_CLOUD_FAILED } } });
const aborted = () => ({ type: 'finish', reason: { kind: 'aborted', failure: { code: 'ABORTED', message: 'aborted' } } });

/** The pictures of `messages`, written where the app reads them: attachment id → { path, type }. */
async function pictures(ctx, messages, folder, signal) {
  const refs = new Map(messages.flatMap(blocksOf).filter(block => block?.type === 'image').map(block => [block.attachment.attachmentId, block.attachment]));
  const files = new Map();
  if (refs.size === 0) return files;
  const attachments = ctx.get?.('attachments');
  if (!attachments) return files;
  fs.mkdirSync(folder, { recursive: true, mode: 0o700 });
  for (const [id, ref] of refs) {
    const scale = Math.min(1, Math.sqrt(IMAGE.maxPixels / (ref.width * ref.height)));
    const target = { width: Math.max(1, Math.floor(ref.width * scale)), height: Math.max(1, Math.floor(ref.height * scale)), maxBytes: IMAGE.maxBytes };
    const version = await attachments.readImageRequest(ref, target, signal);
    const file = path.join(folder, String(files.size));
    fs.writeFileSync(file, version.data, { mode: 0o600 });
    files.set(id, file);
  }
  return files;
}

/** Harness messages as the app reads them. Neighbouring messages from the person's side become one. */
function wire(messages, files) {
  const out = [];
  const names = new Map();
  for (const message of messages) {
    const parts = [];
    for (const block of blocksOf(message)) {
      if (block?.type === 'text' && block.text) parts.push({ text: block.text });
      else if (block?.type === 'image') parts.push(files.has(block.attachment.attachmentId) ? { image: files.get(block.attachment.attachmentId) } : { text: P.image });
    }
    if (message.role === 'assistant') {
      const calls = blocksOf(message).filter(block => block?.type === 'tool-call')
        .map(block => ({ id: String(block.id), name: block.name, arguments: block.arguments || '{}' }));
      for (const call of calls) names.set(call.id, call.name);
      if (parts.length || calls.length) out.push({ role: 'assistant', parts, calls });
    } else if (message.role === 'tool') {
      const id = String(message.toolCallId);
      out.push({ role: 'tool', id, name: names.get(id) ?? 'unknown', parts: parts.length ? parts : [{ text: '(no output)' }] });
    } else if (parts.length) {
      const last = out.at(-1);
      if (message.role === 'user' && last?.role === 'user') last.parts.push(...parts); else out.push({ role: message.role, parts });
    }
  }
  return out;
}

exports.install = function install(send) {
  /** Requests under way: id → takes one line of the app's answer. */
  const waiting = new Map();

  /** The app's lines for one request, until `done` or `error`. */
  async function* ask(request, signal) {
    const id = randomUUID();
    const lines = [];
    let wake = () => {}, over = false;
    waiting.set(id, line => { lines.push(line); wake(); });
    const stop = () => wake();
    signal?.addEventListener?.('abort', stop, { once: true });
    try {
      send({ appleCloudRequest: id, ...request });
      for (;;) {
        if (signal?.aborted) return;
        if (lines.length === 0) {
          let timer;
          const silent = await new Promise(resolve => {
            wake = () => resolve(false);
            timer = setTimeout(() => resolve(true), SILENCE);
          });
          clearTimeout(timer);
          if (silent) { yield { error: 'TIMEOUT' }; return; }
          continue;
        }
        const line = lines.shift();
        over = line.done === true || typeof line.error === 'string';
        yield line;
        if (over) return;
      }
    } finally {
      signal?.removeEventListener?.('abort', stop);
      waiting.delete(id);
      if (!over) try { send({ appleCloudCancel: id }); } catch {}
    }
  }

  async function* answer(ctx, options) {
    const { signal } = options;
    const folder = path.join(os.tmpdir(), 'apple-cloud-' + randomUUID());
    try {
      // Apple's own count decides: a request over the window goes once more with half the history.
      for (const share of [1, 0.5]) {
        const light = lighten(options, share);
        if (light.overflow) { yield failed('CONTEXT_WINDOW_EXCEEDED'); return; }
        const files = await pictures(ctx, light.messages, folder, signal);
        let text = '', retry = false;
        for await (const line of ask({ messages: wire(light.messages, files), tools: light.tools, maxTokens: light.maxTokens }, signal)) {
          if (typeof line.error === 'string') {
            retry = line.error === 'CONTEXT_WINDOW_EXCEEDED' && share === 1 && !text && options.purpose !== 'compaction';
            if (retry) break;
            yield failed(line.error);
            return;
          }
          if (typeof line.text === 'string' && line.text) {
            if (!text) yield { type: 'block-start', index: 0, blockType: 'text' };
            text += line.text;
            yield { type: 'text-delta', index: 0, text: line.text };
          }
          if (line.done !== true) continue;
          let index = 0;
          if (text) yield { type: 'block-end', index: index++, block: { type: 'text', text } };
          const calls = Array.isArray(line.calls) ? line.calls : [];
          for (const call of calls) {
            // The model's own ids can repeat between requests; the conversation needs them unique.
            const id = 'apple_' + randomUUID();
            yield { type: 'block-start', index, blockType: 'tool-call' };
            yield { type: 'tool-call-delta', index, id, name: call.name, argumentsDelta: call.arguments };
            yield { type: 'block-end', index, block: { type: 'tool-call', id, name: call.name, arguments: call.arguments } };
            index++;
          }
          const { input = 0, cached = 0, output = 0 } = line.usage ?? {};
          yield { type: 'usage', usage: { inputTokens: Math.max(0, input - cached), outputTokens: output, totalTokens: input + output,
            ...(cached > 0 ? { cacheReadTokens: cached } : {}) } };
          yield index === 0 ? failed('EMPTY_RESPONSE') : { type: 'finish', reason: { kind: calls.length ? 'tool-calls' : 'stop' } };
          return;
        }
        if (!retry) { yield aborted(); return; }
      }
    } catch (error) {
      if (!signal?.aborted) throw error;
      yield aborted();
    } finally {
      fs.rmSync(folder, { recursive: true, force: true });
    }
  }

  const hook = Symbol.for('dsh.ios.memoryTool');
  const previous = globalThis[hook];
  globalThis[hook] = (ctx, defineTool) => {
    previous?.(ctx, defineTool);
    ctx.on?.('llm/stream', (options, next) => (options?.provider === ROUTE ? answer(ctx, options) : next()));
  };

  return function reply(message) {
    if (typeof message?.appleCloudReply !== 'string') return false;
    waiting.get(message.appleCloudReply)?.(message);
    return true;
  };
};

exports.lighten = lighten;
exports.wire = wire;
exports.forSummary = forSummary;
exports.ROUTE = ROUTE;
exports.supportsTool = name => TOOLS.has(name);
exports.WINDOW = WINDOW;
