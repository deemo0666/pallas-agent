// The browser_* tools. The native app drives its WKWebView and replies over the engine pipe.
const nativeReply = require('./native-tool-reply.cjs');
const { randomUUID } = require('node:crypto');
const P = require('./prompts/browser.cjs');

// The engine build calls a fixed set of registration hooks (Embedded/patches); these tools ride on
// the lan_services one, so install() must run after lan.cjs's.
const HOOK = Symbol.for('dsh.ios.lanTool');
// The app gives a page 20 s to load and a click up to 15 s more for what it opens; on a sign-in page
// it waits up to 10 minutes for the person to close the browser.
const LIMIT_MS = 11 * 60 * 1000;

const text = { type: 'string' };
// `desktop`: only the Mac app's browser has it (tabs, importing a site's sign-in from Chrome). Its words come from
// the Mac app (bridge `prompt`). `macOwn`: both apps have it, each built its own way: the iPhone app's words are
// in prompts/browser.cjs, and the Mac app offers it only with words of its own.
const TOOLS = [
  { name: 'browser_open', action: 'open', prompt: P.open, parameters: { url: { ...text, required: true }, new_tab: { type: 'boolean', desktop: true } } },
  { name: 'browser_read', action: 'read', prompt: P.read, parameters: {} },
  { name: 'browser_click', action: 'click', prompt: P.click, parameters: { element: { type: 'integer' }, selector: text } },
  { name: 'browser_type', action: 'type', prompt: P.type,
    parameters: { element: { type: 'integer' }, selector: text, text: { ...text, required: true }, submit: { type: 'boolean' } } },
  { name: 'browser_back', action: 'back', prompt: P.back, parameters: {} },
  { name: 'browser_run_js', action: 'script', prompt: P.script, parameters: { script: { ...text, required: true } } },
  { name: 'browser_tabs', action: 'tabs', prompt: null, desktop: true, parameters: { switch: { type: 'integer' }, close: { type: 'integer' } } },
  { name: 'browser_import_chrome', action: 'importChrome', prompt: null, desktop: true, parameters: { site: { ...text, required: true } } },
  { name: 'browser_upload', action: 'upload', prompt: P.upload, macOwn: true,
    parameters: { element: { type: 'integer' }, selector: text, files: { type: 'array', items: text, required: true } } },
];

// Models fill unused fields with blanks ("", 0, false); the app reads an absent field as "not given".
// An empty text is a real value for browser_type (clearing a field), so only drop it elsewhere.
function clean(args, keep) {
  const out = {};
  for (const [key, value] of Object.entries(args ?? {})) {
    if (key !== keep && (value === '' || value === 0 || value === false)) continue;
    if (value === null || value === undefined) continue;
    out[key] = value;
  }
  return out;
}

/**
 * `desktop`: the Mac app, whose browser is a window of its own and has tabs. `prompt`: the app's own words for
 * its browser, which answers differently from the iPhone app's (the Mac app's
 * own prompt file): `section(lookUp)`, the system section, and `tools[name]` {description,
 * params}, in place of prompts/browser.cjs.
 */
exports.bridge = function bridge(send, { desktop = false, prompt = null } = {}) {
  const pending = new Map();
  function register(ctx, defineTool) {
    ctx.systemPrompt.section({
      name: 'tool:browser',
      order: ctx.systemPrompt.getSectionOrder('TOOL_READ'),
      // web_search is admitted per step (only while a search provider can serve the step's route).
      text: ({scope, toolSet}) => {
        if (!TOOLS.some(tool => ctx.tools.get(tool.name, scope, toolSet))) return '';
        const lookUp = P.lookUp({ search: !!ctx.tools.get('web_search', scope, toolSet), fetch: !!ctx.tools.get('web_fetch', scope, toolSet) });
        return (prompt?.section ?? P.system)(lookUp);
      },
    });
    for (const tool of TOOLS) {
      if (tool.desktop && !desktop) continue;
      const words = prompt?.tools?.[tool.name];
      const description = words?.description ?? (desktop && tool.macOwn ? null : tool.prompt?.description);
      // A tool the Mac app gave no words for, when it needs them, is left out.
      if (!description) continue;
      const parameters = {};
      for (const [key, { desktop: desktopOnly, ...schema }] of Object.entries(tool.parameters)) {
        if (!desktopOnly || desktop) parameters[key] = { ...schema, description: words?.params?.[key] ?? tool.prompt?.params?.[key] };
      }
      ctx.tools.register(defineTool({
        name: tool.name,
        description,
        parameters,
        output: { schema: { type: 'string' }, render: (_args, value) => [{type: 'text', text: value}] },
        async execute(args, exec) {
          const id = randomUUID();
          exec.signal?.throwIfAborted();
          return new Promise((resolve, reject) => {
            const abort = () => cancel(P.cancelled);
            const timer = setTimeout(() => cancel(P.timedOut), LIMIT_MS);
            function cancel(code) {
              try { send({ browserCancel: id }); } catch {}
              finish(new Error(code));
            }
            function finish(error, value) {
              clearTimeout(timer);
              exec.signal?.removeEventListener('abort', abort);
              pending.delete(id);
              if (error) reject(error); else resolve(value);
            }
            pending.set(id, finish);
            exec.signal?.addEventListener('abort', abort, {once: true});
            try {
              send({ browserRequest: id, action: tool.action, args: clean(args, tool.action === 'type' ? 'text' : undefined) });
            } catch (error) { finish(error); }
          });
        },
      }));
    }
  }
  function receive(reply) {
    if (typeof reply?.browserReply !== 'string') return;
    nativeReply.finish(pending.get(reply.browserReply), reply);
  }
  return { register, receive };
};

exports.install = function install(send) {
  const { register, receive } = exports.bridge(send);
  const previous = globalThis[HOOK];
  globalThis[HOOK] = (ctx, defineTool) => {
    previous?.(ctx, defineTool);
    register(ctx, defineTool);
  };
  return message => receive(message);
};
