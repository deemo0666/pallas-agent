// Hands one task to DSH on a computer the user saved in Remote Hosts. The native host owns the SSH
// connection, the question to the person and the remote conversation; only the task, the files to
// send, the reply and workspace paths of fetched files cross these pipes.
const { randomUUID } = require('node:crypto');
const P = require('./prompts/mac-task.cjs');
/** The task ledger, when this build has one: a mac_task is open work until its reply comes. */
const ledger = () => globalThis[Symbol.for('dsh.ios.taskLedger')];
/** How long work stays counted after a 子任务's turn or another device's reply: its result starts a turn a moment later. */
const SETTLE_MS = 3000;
/**
 * Whether a computer or device task sent from [session] answers at once and brings its result later, as a message
 * (handoff.cjs: the main conversation stays free to talk). Everywhere else the turn waits for the result.
 */
function handedOff(session) {
  return false;
}

// Images the person attached to this conversation, one list per message, oldest first.
function attachedImages(session) {
  const messages = [];
  for (const event of session?.snapshotEvents?.() ?? []) {
    if (event?.type !== 'agent/inbox/spliced') continue;
    for (const message of event.data?.inserted ?? []) {
      const images = (message?.content ?? []).filter(block => block?.type === 'image' && block.attachment?.attachmentId).map(block => block.attachment);
      if (images.length) messages.push(images);
    }
  }
  return messages;
}

// The conversation's approval policy: "never" under 跳过权限, "ask" otherwise.
const approvalPolicy = session => require('./permission.cjs').permissionOf(session) === 'skip' ? 'never' : 'ask';

exports.approvalPolicy = approvalPolicy;

exports.bridge = function bridge(send, { desktop = false } = {}) {
  const pending = new Map();
  // Whether the person saved a confirmed computer; until the app says so, the tool is not offered.
  let hasHost = false;
  // Sessions with an open turn, and tasks sent to another device whose result comes later, so the app keeps running in
  // the background until they end.
  const open = new Set(), leaving = new Map();
  let reported = 0;
  const report = () => { if (open.size !== reported) { reported = open.size; send({ turnsActive: reported }); } };
  function hold(id) { clearTimeout(leaving.get(id)); leaving.delete(id); open.add(id); report(); }
  /** [later]: its result is about to start a turn; until then the app must not take the work as over. */
  function release(id, later = false) {
    clearTimeout(leaving.get(id));
    if (later && open.has(id)) { const timer = setTimeout(() => release(id), SETTLE_MS); timer.unref?.(); leaving.set(id, timer); return; }
    leaving.delete(id);
    if (open.delete(id)) report();
  }
  if (!desktop) globalThis[Symbol.for('dsh.ios.openWork')] = { hold, release };
  function register(ctx, defineTool) {
    if (!desktop) {
      ctx.on('session/event', (session, event) => {
        if (event?.type === 'turn/start') hold(session.id);
        else if (event?.type === 'turn/end') release(session.id, session.header?.origin === 'subagent');
      });
      ctx.on('agent/disposed', ({agent}) => { if (!leaving.has(agent?.session?.id)) release(agent?.session?.id); });
    }
    ctx.systemPrompt.section({
      name: 'tool:mac_task',
      order: ctx.systemPrompt.getSectionOrder('TOOL_READ'),
      text: ({scope}) => !hasHost ? (desktop ? '' : P.noHost) :
        ctx.tools.get('mac_task', scope) ? (desktop ? P.desktop : P.system) : '',
    });
    ctx.tools.register(defineTool({
      name: 'mac_task',
      description: P.description(desktop),
      parameters: {
        task: { type: 'string', required: true, description: P.params.task },
        host: { type: 'string', description: P.params.host },
        images: { type: 'string', enum: ['none', 'latest', 'all'], description: P.params.images },
        files: { type: 'array', items: { type: 'string' }, description: P.params.files },
      },
      output: { schema: { type: 'string' }, render: (_args, value) => [{type: 'text', text: value}] },
      async execute(args, exec) {
        if (!hasHost) throw new Error(P.notConnected);
        const id = randomUUID();
        exec.signal?.throwIfAborted();
        // Only the engine can supply a session's directory. The model supplies file paths within it.
        const session = exec.agent?.session;
        const workspace = desktop ? (session?.header?.cwd ?? ctx.workingDirectory.defaultDirectory) : undefined;
        const outgoing = [];
        if (args.images === 'latest' || args.images === 'all') {
          const attachments = ctx.get('attachments');
          const messages = attachedImages(exec.agent?.session);
          const chosen = args.images === 'all' ? messages.flat() : (messages.at(-1) ?? []);
          for (const image of chosen) {
            const path = attachments?.imageHostPath?.(image);
            if (!path) throw new Error(P.noImage);
            outgoing.push({ path, name: image.name || `${String(image.attachmentId).slice(7, 19)}.${String(image.mediaType).split('/')[1] || 'jpg'}` });
          }
        }
        for (const path of Array.isArray(args.files) ? args.files : []) {
          if (typeof path === 'string' && path.trim()) outgoing.push({ workspacePath: path.trim() });
        }
        if (outgoing.length > 12) throw new Error(P.tooMany);
        const row = 'computer:' + id;
        // In the main conversation the call returns once the task is out; `returned` says it has.
        const later = handedOff(session);
        let returned = false, stopped = false;
        return new Promise((resolve, reject) => {
          const abort = () => cancel(P.cancelled);
          const timer = setTimeout(() => cancel(P.timedOut), 30 * 60000);
          function cancel(code) {
            try { send({ macCancel: id }); } catch {}
            finish(new Error(code));
          }
          function finish(error, value) {
            clearTimeout(timer);
            exec.signal?.removeEventListener('abort', abort);
            pending.delete(id);
            const task = ledger()?.find?.(row);
            ledger()?.finish(row, !error ? 'done' : error.message === P.cancelled ? 'cancelled' : 'failed');
            if (error) reject(error); else resolve(value);
          }
          pending.set(id, finish);
          exec.signal?.addEventListener('abort', abort, {once: true});
          ledger()?.start({ id: row, kind: 'computer', title: String(args.task ?? ''), source: session?.id,
            ...(typeof args.host === 'string' && args.host ? { device: args.host } : {}) },
            { stop: () => { stopped = true; cancel(P.cancelled); } });
          try {
            send({ macRequest: id, task: String(args.task ?? ''), approval: approvalPolicy(session),
              permission: require('./permission.cjs').permissionOf(session),
              ...(session ? { sessionId: session.id, callId: exec.callId } : {}),
              ...(workspace ? { workspace } : {}),
              ...(typeof args.host === 'string' && args.host ? { host: args.host } : {}),
              ...(outgoing.length ? { files: outgoing } : {}) });
          } catch (error) { return finish(error); }
        });
      }
    }), {when: () => hasHost});
  }
  function receive(reply) {
    if (!reply || typeof reply !== 'object') return;
    if (typeof reply.macHosts === 'number') hasHost = reply.macHosts > 0;
    pending.get(reply.macReply)?.(reply.error ? new Error(reply.error) : null, reply.value);
  }
  return { register, receive };
};

exports.install = function install(send) {
  const { register, receive } = exports.bridge(send);
  globalThis[Symbol.for('dsh.ios.macTool')] = register;
  return message => receive(message);
};
