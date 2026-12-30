const { randomUUID } = require('node:crypto');
const fs = require('node:fs/promises');
const path = require('node:path');
const P = require('./prompts/media.cjs');
const native = require('./media-native.cjs');

// Follow only file receipts actually attached to this conversation. A path quoted by another
// member or in a web page cannot name a file from another conversation's attachment store.
async function source(ctx, agent, folder, name) {
  if (typeof name !== 'string' || !name || name.includes('\0') || name.split('/').includes('..') ||
      !/\.(?:mp[34]|m4[av]|mov|wav|aac|aiff?|caf|flac|webm|mkv|ogg)$/i.test(name)) throw new Error(P.path);
  const physical = globalThis[Symbol.for('dsh.local.workspace')]?.physical ?? (x => x);
  const root = await fs.realpath(physical(folder));
  const candidate = path.resolve(physical(folder), physical(name));
  const info = await fs.lstat(candidate);
  if (!info.isFile()) throw new Error(P.path);
  const real = await fs.realpath(candidate);
  const relative = path.relative(root, real);
  if (info.nlink === 1 && !relative.startsWith('../') && !path.isAbsolute(relative) &&
      !relative.startsWith('.attachments/')) return real;

  const attachments = ctx.get('attachments');
  for (const event of agent.session.snapshotEvents?.() || []) {
    if (event.type !== 'user/message' || !['user', 'user-rpc'].includes(event.data.source?.kind)) continue;
    for (const block of event.data.content || []) {
      if (block.type !== 'file' || !block.attachment) continue;
      const stored = attachments?.fileHostPath?.(block.attachment);
      if (!stored) continue;
      const stat = await fs.stat(stored).catch(() => null);
      if (stat?.isFile() && stat.dev === info.dev && stat.ino === info.ino) return stored;
    }
  }
  throw new Error(P.path);
}

const image = { type: 'object', additionalProperties: false, properties: Object.fromEntries(
  Object.entries({ attachmentId: 'string', mediaType: 'string', width: 'integer', height: 'integer', bytes: 'integer' })
    .map(([key, type]) => [key, { type, required: true }])) };

exports.register = function register(ctx, defineTool, decode, folderOf = agent => agent.session.header?.cwd || process.cwd()) {
  ctx.systemPrompt.section({ name: 'tool:media_analyze', order: ctx.systemPrompt.getSectionOrder('TOOL_READ'),
    text: ({ scope }) => ctx.tools.get('media_analyze', scope) ? P.system : '' });
  ctx.tools.register(defineTool({
    name: 'media_analyze', description: P.description, timeoutMs: 210000,
    parameters: {
      path: { type: 'string', required: true, description: P.params.path },
      start: { type: 'number', description: P.params.start },
      seconds: { type: 'number', description: P.params.seconds },
      question: { type: 'string', description: P.params.question },
      local_only: { type: 'boolean', description: P.params.local_only },
    },
    output: {
      schema: { type: 'object', additionalProperties: false, properties: {
        report: { type: 'string', required: true },
        frames: { type: 'array', required: true, items: { type: 'object', additionalProperties: false,
          properties: { at: { type: 'number', required: true }, image: { ...image, required: true } } } },
      } },
      render: (_, result) => [{ type: 'text', text: result.report }, ...result.frames.flatMap(frame => [
        { type: 'text', text: P.frame(frame.at) }, { type: 'image', attachment: frame.image },
      ])],
    },
    async execute(args, { agent, signal }) {
      signal.throwIfAborted();
      const { start = 0, seconds = 20, question } = args;
      if (!Number.isFinite(start) || start < 0 || !Number.isFinite(seconds) || seconds < 0.1 || seconds > 60) throw new Error(P.range);
      const folder = folderOf(agent);
      const checked = () => source(ctx, agent, folder, args.path).catch(() => { throw new Error(P.path); });
      const file = await checked();
      const auth = args.local_only ? null : await native.keyFor(ctx, agent).catch(() => null);
      const config = agent.session.requestHeader?.()?.config ?? agent.options;
      let info;
      try { info = await ctx.get('llm')?.resolveModelInfo(config?.provider, config?.model, signal); } catch {}
      signal.throwIfAborted();
      const store = ctx.get('attachments');
      const canSee = store?.saveImage && info?.inputModalities?.includes('image');
      let clip;
      try {
        clip = await decode({ path: file, start, seconds, frames: canSee ? 6 : 0, audio: true, native: !!auth }, signal);
      } catch {
        signal.throwIfAborted();
        throw new Error(P.unreadable);
      }
      signal.throwIfAborted();
      let reading;
      if (auth) {
        const timeout = AbortSignal.any([signal, AbortSignal.timeout(120000)]);
        try {
          reading = await native.analyze(auth, clip, typeof question === 'string' ? question.slice(0, 1500) : '', async options => {
            if (await checked() !== file) throw new Error(P.path);
            return decode({ ...options, path: file, audio: false, native: false }, timeout);
          }, timeout);
        } catch { signal.throwIfAborted(); reading = { failed: true }; }
      }
      const frames = [];
      if (canSee) for (const { at, jpeg } of clip.frames) {
        signal.throwIfAborted();
        const { attachmentId, mediaType, width, height, bytes } = await store.saveImage({ data: Buffer.from(jpeg, 'base64'), mediaType: 'image/jpeg' });
        frames.push({ at, image: { attachmentId, mediaType, width, height, bytes } });
      }
      return { report: P.report(clip, reading), frames };
    },
  }));
};

// iOS shares the lan tool registration hook. Only paths cross the host pipe. A request is
// released after reading the temporary result, including cancellation, failure and timeout.
exports.install = function install(send) {
  const pending = new Map(), hook = Symbol.for('dsh.ios.lanTool'), previous = globalThis[hook];
  async function decode(request, signal) {
    const id = randomUUID();
    const timeout = AbortSignal.any([signal, AbortSignal.timeout(45000)]);
    const abort = () => pending.get(id)?.(null);
    try {
      timeout.throwIfAborted();
      const reply = await new Promise(resolve => {
        pending.set(id, resolve);
        timeout.addEventListener('abort', abort, { once: true });
        send({ mediaRequest: id, ...request });
      });
      timeout.throwIfAborted();
      if (!reply?.path) throw new Error(reply?.error || P.unreadable);
      return JSON.parse(await fs.readFile(reply.path, { encoding: 'utf8', signal: timeout }));
    } finally {
      pending.delete(id);
      timeout.removeEventListener('abort', abort);
      send({ mediaDone: id });
    }
  }
  globalThis[hook] = (ctx, defineTool) => { previous?.(ctx, defineTool); exports.register(ctx, defineTool, decode); };
  return message => pending.get(message?.mediaReply)?.(message);
};
