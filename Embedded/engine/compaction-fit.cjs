// Compaction that still works when a conversation moves to a model with a smaller context window.
//
// On 2026-12-02 the iPad's 私聊 group conversation had run on Claude Sonnet (1M tokens) and was 474K tokens
// long by Claude's count when the device's default model, which group turns follow, became GPT-6.2-Sol (272K).
// From then on every turn failed with CONTEXT_WINDOW_EXCEEDED and the device stopped answering in the group:
//
// 1. Before a request goes to another model, the engine compacts if the history is over that model's threshold
//    (dsh-compaction-basic, `agent/request`). Without the new model's own count it prices text at four characters
//    per token, and Chinese is closer to one per character: it saw about half of the 343K tokens GPT counted, under
//    the 206K threshold, and let the request go.
// 2. The request overflowed (GPT answered, with usage over the window, which pi-ai reports as an overflow). The
//    overflow recovery then asked the same model to summarise the whole history in one request: the same 343K
//    tokens, which overflowed again, so the turn failed. Every later turn did the same.
//
// This module fixes the second step, so the first turn after such a switch recovers by itself. A summary request
// (purpose `compaction`) that does not fit the model it goes to is split: the oldest messages are summarised first,
// and each next request carries the summary so far ahead of the next messages, which the engine's summary
// instruction already merges. The last request's answer is the summary the engine receives. A request that still
// overflows (the estimate below was low) is retried with fewer messages. The engine then retries the turn on the
// compacted history.
//
// The compaction service sits inside each agent preset's isolated group, out of reach of the app's modules, so the
// first step stays as it is: the first request after the switch still overflows once before the recovery runs.
const P = require('./prompts/compaction.cjs');

// Tokens per character, chosen to be no lower than what the models count. Measured on the 私聊 session:
// 149K CJK characters, 433K other characters (text, JSON, paths), 70K characters of tool schemas and 48
// screenshots came to 343,485 tokens on GPT-6.2-Sol and about 474K on Claude Sonnet 5.5. These weights give
// 468K for that request.
const CJK_TOKENS_PER_CHAR = 1.5;
const OTHER_CHARS_PER_TOKEN = 3;
const IMAGE_TOKENS = 1600;
const MESSAGE_OVERHEAD = 8;
const BLOCK_OVERHEAD = 4;
// A summary request fills at most this share of the input the model has room for.
const FILL = 0.9;
// Summarising more parts than this would keep the turn waiting too long: the oldest messages are left out.
const MAX_PARTS = 12;
// A part that overflows is retried with fewer messages, at most this many times per summary.
const MAX_OVERFLOW_RETRIES = 6;
// Room kept in each later part for the summary so far, when planning how many parts there will be.
const SUMMARY_ALLOWANCE = 8192;
// Text blocks shorter than this are never cut.
const MIN_CUT_CHARS = 1000;
const OVERFLOW = 'CONTEXT_WINDOW_EXCEEDED';

const CJK = /[\u1100-\u11ff\u2e80-\u9fff\ua960-\ua97f\uac00-\ud7ff\uf900-\ufaff\ufe30-\ufe4f\uff00-\uffef]/g;

function estimateText(text) {
  if (typeof text !== 'string' || text.length === 0) return 0;
  const cjk = text.match(CJK)?.length ?? 0;
  return Math.ceil(cjk * CJK_TOKENS_PER_CHAR + (text.length - cjk) / OTHER_CHARS_PER_TOKEN);
}

function estimateBlock(block) {
  switch (block?.type) {
    case 'text':
    case 'reasoning': return BLOCK_OVERHEAD + estimateText(block.text);
    case 'tool-call': return BLOCK_OVERHEAD + estimateText(block.name) + estimateText(block.arguments);
    case 'image': return BLOCK_OVERHEAD + IMAGE_TOKENS;
    default: return BLOCK_OVERHEAD + estimateText(JSON.stringify(block) ?? '');
  }
}

/** Tokens a model-visible message costs in a request, estimated on the high side. */
function estimateMessage(message) {
  if (!message) return 0;
  const content = message.content;
  if (typeof content === 'string') return MESSAGE_OVERHEAD + estimateText(content);
  return MESSAGE_OVERHEAD + (Array.isArray(content) ? content.reduce((sum, block) => sum + estimateBlock(block), 0) : 0);
}

const estimateMessages = messages => messages.reduce((sum, message) => sum + estimateMessage(message), 0);
const estimateTools = tools => (Array.isArray(tools) && tools.length ? estimateText(JSON.stringify(tools)) : 0);

// ---------------------------------------------------------------------------------------------------------------
// Summary requests that do not fit

const collect = async stream => { const chunks = []; for await (const chunk of stream) chunks.push(chunk); return chunks; };
const finishOf = chunks => chunks.findLast(chunk => chunk?.type === 'finish')?.reason;
const overflowed = reason => reason?.kind === 'error' && reason.failure?.code === OVERFLOW;

/** Prompt tokens the provider reported for a request, when it answered at all. */
function reportedInput(chunks) {
  const usage = chunks.findLast(chunk => chunk?.type === 'usage')?.usage;
  if (!usage) return undefined;
  const total = (usage.inputTokens ?? 0) + (usage.cacheReadTokens ?? 0) + (usage.cacheWriteTokens ?? 0);
  return total > 0 ? total : undefined;
}

function textOf(chunks) {
  const parts = new Map();
  for (const chunk of chunks) {
    if (chunk?.type === 'text-delta') parts.set(chunk.index, (parts.get(chunk.index) ?? '') + chunk.text);
    else if (chunk?.type === 'block-end' && chunk.block?.type === 'text') parts.set(chunk.index, chunk.block.text);
  }
  return [...parts.values()].join('').trim();
}

/**
 * The messages cut into runs that can be summarised apart: each starts where every tool call before it has its
 * result, so no request carries a call without its result or a result without its call.
 */
function unitsOf(messages) {
  const units = [];
  let open = 0;
  for (const message of messages) {
    if (open === 0 || units.length === 0) units.push([]);
    units.at(-1).push(message);
    if (message?.role === 'assistant' && Array.isArray(message.content)) open += message.content.filter(block => block?.type === 'tool-call').length;
    else if (message?.role === 'tool') open = Math.max(0, open - 1);
  }
  return units;
}

const isCheckpoint = unit => unit[0]?.source?.kind === 'compact-checkpoint';

/** Messages small enough for [room] tokens: the middle of the longest texts goes first, then images. */
function shrink(messages, room) {
  const copy = messages.map(message => (Array.isArray(message?.content) ? { ...message, content: message.content.map(block => ({ ...block })) } : message));
  const texts = copy.flatMap(message => (Array.isArray(message?.content) ? message.content : [])).filter(block => block.type === 'text' && typeof block.text === 'string');
  while (estimateMessages(copy) > room) {
    const longest = texts.reduce((best, block) => (block.text.length > (best?.text.length ?? 0) ? block : best), undefined);
    if (!longest || longest.text.length < MIN_CUT_CHARS) break;
    const keep = Math.floor(longest.text.length / 4);
    const cut = longest.text.length - 2 * keep;
    longest.text = longest.text.slice(0, keep) + '\n' + P.cut(cut) + '\n' + longest.text.slice(-keep);
  }
  for (const message of copy) {
    if (estimateMessages(copy) <= room) break;
    if (!Array.isArray(message?.content)) continue;
    message.content = message.content.map(block => (block.type === 'image' ? { type: 'text', text: P.image } : block));
  }
  return copy;
}

/**
 * Summarises [units] in as many requests as it takes, each within [limit] tokens, and yields the chunks of the
 * last one (or of a request that failed for another reason, for the summariser to report).
 */
async function* summarizeInParts(llm, options, plan, mine, firstLimit) {
  const { head, instruction, fixed, output } = plan;
  let units = plan.units;
  let limit = firstLimit;
  // Too many parts: leave out the oldest messages, but keep earlier summaries, which hold the oldest facts.
  const perPart = Math.max(1, limit - fixed - Math.min(output, SUMMARY_ALLOWANCE));
  const keepTokens = perPart * MAX_PARTS;
  let kept = 0, from = units.length;
  while (from > 0 && (from === units.length || kept + estimateMessages(units[from - 1]) <= keepTokens)) kept += estimateMessages(units[--from]);
  const older = units.slice(0, from);
  const dropped = older.filter(unit => !isCheckpoint(unit)).reduce((sum, unit) => sum + unit.length, 0);
  if (dropped > 0) units = [...older.filter(isCheckpoint), [{ role: 'user', content: [{ type: 'text', text: P.dropped(dropped) }] }], ...units.slice(from)];
  let start = 0, summary, overflows = 0;
  for (;;) {
    options.signal?.throwIfAborted();
    const prior = summary === undefined ? [] : [{ role: 'user', content: [{ type: 'text', text: P.earlier(summary) }] }];
    const room = Math.max(limit - fixed - estimateMessages(prior), 1);
    let end = start, used = 0;
    while (end < units.length) {
      const cost = estimateMessages(units[end]);
      if (end > start && used + cost > room) break;
      used += cost;
      end++;
    }
    let messages = units.slice(start, end).flat();
    if (used > room) messages = shrink(messages, room);
    const sub = { ...options, messages: [...head, ...prior, ...messages, instruction], maxTokens: output };
    mine.add(sub);
    const chunks = await collect(llm.stream(sub));
    const reason = finishOf(chunks);
    if (overflowed(reason)) {
      if (++overflows > MAX_OVERFLOW_RETRIES) { yield* chunks; return; }
      const sent = fixed + estimateMessages(prior) + estimateMessages(messages);
      const real = reportedInput(chunks);
      const ratio = real !== undefined && real > sent ? real / sent : 2;
      limit = Math.floor(Math.min(limit, sent) / ratio * FILL);
      continue;
    }
    if (reason?.kind !== 'stop' || end >= units.length) { yield* chunks; return; }
    const text = textOf(chunks);
    if (!text) { yield* chunks; return; }
    summary = text;
    start = end;
  }
}

/**
 * `llm/stream` listener: a summary request is passed on as it is when it fits its model; otherwise, or when it
 * overflowed anyway, it is summarised in parts.
 */
function fitSummaries(ctx) {
  const mine = new WeakSet();
  return function fit(options, next) {
    const llm = typeof this?.stream === 'function' && typeof this?.resolveModelInfo === 'function' ? this : ctx.get?.('llm');
    if (options?.purpose !== 'compaction' || mine.has(options) || !llm || !Array.isArray(options.messages) || options.messages.length < 2) return next();
    return fitSummary(ctx, llm, options, next, mine);
  };
}

async function* fitSummary(ctx, llm, options, next, mine) {
  let info, window;
  try { info = await llm.resolveModelInfo(options.provider, options.model, options.signal); } catch {}
  window = info?.context?.contextWindow;
  // Apple's cloud model declares more than it has and gets its own short system prompt (apple-cloud.cjs).
  const cloud = require('./apple-cloud.cjs');
  if (options.provider === cloud.ROUTE) { options = cloud.forSummary(options); window = cloud.WINDOW; }
  if (!Number.isInteger(window) || window <= 0) { yield* next(); return; }
  // A summary rarely needs more than a quarter of the window; small windows keep room for the messages.
  const output = Math.min(options.maxTokens ?? info.defaultMaxTokens ?? Math.floor(window / 4), Math.floor(window / 4));
  const limit = Math.floor((window - output) * FILL);
  const head = options.messages[0]?.role === 'system' ? [options.messages[0]] : [];
  const instruction = options.messages.at(-1);
  const body = options.messages.slice(head.length, -1);
  const fixed = estimateMessages(head) + estimateMessage(instruction) + estimateTools(options.tools);
  const plan = { head, instruction, fixed, output, units: unitsOf(body) };
  const total = fixed + estimateMessages(body);
  let firstLimit = limit;
  if (total <= limit && (options.maxTokens ?? output) + total <= window) {
    const chunks = await collect(next());
    if (!overflowed(finishOf(chunks)) || body.length === 0) { yield* chunks; return; }
    const real = reportedInput(chunks);
    firstLimit = Math.floor(Math.min(limit, total) / (real !== undefined && real > total ? real / total : 2) * FILL);
    ctx.logger?.warn?.(`compaction summary overflowed ${options.provider}/${options.model} at ~${total} estimated tokens; summarising in parts`);
  } else {
    ctx.logger?.info?.(`compaction summary of ~${total} estimated tokens exceeds ${options.provider}/${options.model} (${window}); summarising in parts`);
  }
  yield* summarizeInParts(llm, options, plan, mine, firstLimit);
}

function register(ctx) {
  ctx.on?.('llm/stream', fitSummaries(ctx));
}

exports.estimateText = estimateText;
exports.estimateMessage = estimateMessage;
exports.unitsOf = unitsOf;
exports.fitSummaries = fitSummaries;
exports.register = register;
exports.install = function install() {
  const hook = Symbol.for('dsh.ios.memoryTool');
  const previous = globalThis[hook];
  globalThis[hook] = (ctx, defineTool) => {
    previous?.(ctx, defineTool);
    register(ctx);
  };
};
