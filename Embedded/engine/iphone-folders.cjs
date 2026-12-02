// The native host resolves the user's bookmarks. Only tool arguments and results cross the pipe.
const { randomUUID } = require('node:crypto');
const P = require('./prompts/iphone-files.cjs');

exports.bridge = function bridge(send, { desktop = false, folderPath } = {}) {
  const pending = new Map();
  const name = desktop ? 'authorized_files' : 'iphone_files';
  const actions = ['folders', 'list', 'open'];
  // [{name, path}] of the folders the app holds open, from its `folders` line.
  let open = [];
  async function request(args, signal) {
    const id = randomUUID();
    signal?.throwIfAborted();
    return new Promise((resolve, reject) => {
      const abort = () => cancel(P.cancelled);
      const timer = setTimeout(() => cancel(P.timedOut), 120000);
      function cancel(code) {
        if (desktop) { try { send({ folderCancel: id }); } catch {} }
        finish(new Error(code));
      }
      function finish(error, value) {
        if (!pending.delete(id)) return;
        clearTimeout(timer);
        signal?.removeEventListener('abort', abort);
        if (error) reject(error); else resolve(value);
      }
      pending.set(id, finish);
      signal?.addEventListener('abort', abort, { once: true });
      try { send({ folderRequest: id, args }); }
      catch (error) { finish(error); }
    });
  }

  function register(ctx, defineTool) {
    // Folder names and paths are the person's own text: never read as {{variables}}, and kept out of the
    // system prompt (runtime context instead), so adding a folder does not rewrite the cached prompt.
    ctx.systemPrompt.section({
      name: 'tool:' + name,
      order: ctx.systemPrompt.getSectionOrder('TOOL_READ'),
      text: ({scope}) => ctx.tools.get(name, scope) ? (desktop ? P.desktop : P.system(open.length > 0)) : '',
      interpolate: false,
    });
    if (!desktop) ctx.systemPrompt.context?.({
      // Next to the working directory (100).
      name: 'iphone_files:folders', order: 105, required: true, interpolate: false,
      text: ({scope}) => ctx.tools.get(name, scope) ? P.folders(open) : '',
    });
    ctx.tools.register(defineTool({
      name,
      description: desktop ? P.desktopDescription : P.description,
      parameters: {
        action: { type: 'string', required: true, enum: actions, description: P.params.action },
        folder: { type: 'string', description: P.params.folder },
        path: { type: 'string', description: P.params.path },
        offset: { type: 'integer', description: P.params.offset },
      },
      output: { schema: { type: 'string' }, render: (_args, value) => [{type: 'text', text: value}] },
      async execute(args, exec) {
        if (!actions.includes(args?.action)) throw new Error(P.invalid);
        const value = await request(args, exec.signal);
        if (!folderPath || args.action !== 'folders') return value;
        return JSON.stringify(JSON.parse(value).map(folder => ({ ...folder, path: folderPath(folder.id) })));
      }
    }));
  }
  function receive(reply) {
    if (!reply || typeof reply !== 'object') return;
    if (!desktop && Array.isArray(reply.folders)) {
      open = reply.folders.filter(f => f && typeof f.path === 'string' && typeof f.name === 'string');
      globalThis[Symbol.for('dsh.local.workspace')]?.setFolders(open.map(f => f.path));
      return;
    }
    pending.get(reply.folderReply)?.(reply.error ? new Error(reply.error) : null, reply.value);
  }
  return { register, receive, request };
};

exports.install = function install(send) {
  const folders = exports.bridge(send);
  globalThis[Symbol.for('dsh.ios.folderTool')] = (ctx, defineTool) => {
    globalThis[Symbol.for('dsh.ios.appleModelContext')]?.(ctx);
    folders.register(ctx, defineTool);
  };
  return message => folders.receive(message);
};
