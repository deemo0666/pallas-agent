// The app_guide tool: what this app can do and where it is in it. The app knows (App/Prompts/AppGuidePrompts.swift): its
// own names for its pages, in the language of its interface, and what is set up right now. Here is only the question.
const { randomUUID } = require('node:crypto');
const nativeReply = require('./native-tool-reply.cjs');
const P = require('./prompts/app-guide.cjs');

const HOOK = Symbol.for('dsh.ios.lanTool');
const WAIT_MS = 10000;

exports.create = function create(send, waitMs = WAIT_MS) {
  const pending = new Map();
  function register(ctx, defineTool) {
    ctx.tools.register(defineTool({
      name: 'app_guide',
      description: P.description,
      parameters: {},
      isConcurrencySafe: () => true,
      output: { schema: { type: 'string' }, render: (_args, value) => [{ type: 'text', text: value }] },
      execute(_args, exec) {
        exec.signal?.throwIfAborted();
        const id = randomUUID();
        return new Promise((resolve, reject) => {
          const end = reply => {
            if (!pending.delete(id)) return;
            clearTimeout(timer);
            exec.signal?.removeEventListener('abort', stop);
            nativeReply.finish((error, value) => error ? reject(error) : resolve(value), reply);
          };
          const stop = () => end({ error: P.cancelled }), timer = setTimeout(() => end({ error: P.timedOut }), waitMs);
          pending.set(id, end);
          exec.signal?.addEventListener('abort', stop, { once: true });
          try { send({ appGuideRequest: id }); } catch { end({ error: P.timedOut }); }
        });
      },
    }));
  }
  return { register, reply: message => { if (typeof message?.appGuideReply === 'string') pending.get(message.appGuideReply)?.(message); } };
};

exports.install = function install(send) {
  const guide = exports.create(send), previous = globalThis[HOOK];
  globalThis[HOOK] = (ctx, defineTool) => { previous?.(ctx, defineTool); guide.register(ctx, defineTool); };
  return guide.reply;
};
